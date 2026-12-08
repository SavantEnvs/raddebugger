#!/usr/bin/env bash
#
# mayhem/build.sh -- build raddebugger's fuzz targets and the functional-test binaries.
#
# raddebugger is a unity build (one TU per program, upstream build.sh). Its generated sources
# (src/**/generated/*) are committed, so metagen is not run here (that would rewrite tracked files).
#   build/mayhem/radbin-afl    radbin  (PDB/PE/COFF/ELF/DWARF/RDI dumper + converter), AFL + ASan/UBSan
#   build/mayhem/radlink-afl   radlink (PE/COFF linker),                               AFL + ASan/UBSan
#   build/mayhem/mdesk_fuzz    Metadesk parser, libFuzzer (+ mdesk_fuzz-standalone)
#   build/mayhem/eval2_fuzz    eval2 expression parse/compile/interpret, libFuzzer (+ -standalone)
#   build/mayhem/test/{radbin,radlink}  normal-flag builds that mayhem/test.sh runs
# The radbin/radlink targets are upstream's own main TUs plus mayhem/harnesses/crash_hook.h, which
# makes crashes visible (upstream's signal handler otherwise _exit(1)s on SIGSEGV/SIGABRT).
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${AR:=llvm-ar}"
: "${AFL_CC:=afl-clang-fast}"
: "${STANDALONE_FUZZ_MAIN:=/opt/mayhem/StandaloneFuzzTargetMain.c}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
: "${SRC:=/mayhem}"
cd "$SRC"

OUT="$SRC/build/mayhem"      # /build/ is gitignored upstream
mkdir -p "$OUT/test" "$OUT/obj"

# Upstream's clang compile line (build.sh: cc_cflags_clang + cc_common), debug configuration
# (BUILD_DEBUG=1 keeps upstream's Asserts on, so a broken invariant traps).
UPSTREAM_FLAGS="-mcx16 -msse2 -I$SRC/src -I$SRC/local -D_GNU_SOURCE -D_USE_MATH_DEFINES -Dstrdup=_strdup -Dgnu_printf=printf \
 -DBUILD_DEBUG=1 -Wno-for-loop-analysis -Wno-incompatible-pointer-types-discards-qualifiers -Wno-initializer-overrides \
 -Wno-compare-distinct-pointer-types -Wno-single-bit-bitfield-constant-conversion -Wno-deprecated-declarations \
 -Wno-writable-strings -Wno-unknown-warning-option -Wno-deprecated-register -Wno-unused-local-typedef -Wno-missing-braces \
 -Wno-unused-function -Wno-unused-variable -Wno-unused-but-set-variable -Wno-unused-value"
# UBSan relaxations (the rest of UBSan and all of ASan stay on and halting):
#  - alignment: upstream reads every on-disk structure through casts at arbitrary file offsets
#    (e.g. pdb_parse.c `*(U32*)(data.str + off)`); x86-64 tolerates it and it fires on every valid
#    PDB/RDI, so leaving it on would make the targets unfuzzable.
#  - nonnull-attribute: upstream calls memcpy/memmove(dst, NULL, 0) for empty strings
#    (base_strings.c str8 copies) on every run; size-0 copies are benign.
#  - pointer-overflow: `ptr + 0` on a NULL empty-string base (base_strings.c:404) on every PDB input.
#  - function: radsort.h calls typed comparators through `int (*)(void *, void *)` (rdi_from_dwarf.c)
#    on every ELF/DWARF input; the ABI is identical.
UBSAN_RELAX="-fno-sanitize=alignment,nonnull-attribute,pointer-overflow,function"
LINK="-lpthread -lm -lrt -ldl -latomic"

# BLAKE3 assembly (upstream build.sh "Assemble BLAKE3"), linked by radbin and radlink.
for s in sse2 sse41 avx2 avx512; do
  $CC -c -g -o "$OUT/obj/blake3_${s}_x86-64_unix.o" "src/third_party/blake3/blake3_${s}_x86-64_unix.S"
done
rm -f "$OUT/obj/blake3.a"
$AR rcs "$OUT/obj/blake3.a" "$OUT"/obj/blake3_*_x86-64_unix.o

# LeakSanitizer off (SPEC §6.2 item 15).
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/harnesses/lsan_off.c -o "$OUT/obj/lsan_off.o"

# 1) radbin / radlink: AFL-instrumented, ASan+UBSan, DWARF 3. Upstream code is the whole TU, so
#    the project itself is instrumented. AFL targets are their own reproducers (no -standalone).
build_afl() { # <harness.c> <out>
  $AFL_CC $UPSTREAM_FLAGS -O1 $SANITIZER_FLAGS $UBSAN_RELAX $DEBUG_FLAGS -Imayhem/harnesses \
    -Wl,--start-group "$1" "$OUT/obj/lsan_off.o" "$OUT/obj/blake3.a" $LINK -Wl,--end-group -o "$2"
}
build_afl mayhem/harnesses/radbin_target.c  "$OUT/radbin-afl" &
build_afl mayhem/harnesses/radlink_target.c "$OUT/radlink-afl" &

# 2) Metadesk parser: libFuzzer + standalone reproducer.
$CC $UPSTREAM_FLAGS -O1 $SANITIZER_FLAGS $UBSAN_RELAX $DEBUG_FLAGS $LIB_FUZZING_ENGINE \
  mayhem/harnesses/mdesk_fuzz.c "$OUT/obj/lsan_off.o" $LINK -o "$OUT/mdesk_fuzz" &
$CC $UPSTREAM_FLAGS -O1 $SANITIZER_FLAGS $UBSAN_RELAX $DEBUG_FLAGS "$STANDALONE_FUZZ_MAIN" \
  mayhem/harnesses/mdesk_fuzz.c "$OUT/obj/lsan_off.o" $LINK -o "$OUT/mdesk_fuzz-standalone" &

# 2b) eval2 expression engine: libFuzzer + standalone reproducer.
$CC $UPSTREAM_FLAGS -O1 $SANITIZER_FLAGS $UBSAN_RELAX $DEBUG_FLAGS $LIB_FUZZING_ENGINE \
  mayhem/harnesses/eval2_fuzz.c "$OUT/obj/lsan_off.o" $LINK -o "$OUT/eval2_fuzz" &
$CC $UPSTREAM_FLAGS -O1 $SANITIZER_FLAGS $UBSAN_RELAX $DEBUG_FLAGS "$STANDALONE_FUZZ_MAIN" \
  mayhem/harnesses/eval2_fuzz.c "$OUT/obj/lsan_off.o" $LINK -o "$OUT/eval2_fuzz-standalone" &

# 3) Functional-test binaries: upstream's own radbin / radlink TUs with upstream's normal debug flags
#    (no sanitizers, no hook), for mayhem/test.sh.
$CC $UPSTREAM_FLAGS -O0 -g $COVERAGE_FLAGS -Wl,--start-group src/radbin/radbin_main.c "$OUT/obj/blake3.a" $LINK -Wl,--end-group -o "$OUT/test/radbin" &
$CC $UPSTREAM_FLAGS -O0 -g $COVERAGE_FLAGS -Wl,--start-group src/linker/lnk.c "$OUT/obj/blake3.a" $LINK -Wl,--end-group -o "$OUT/test/radlink" &

fail=0
for j in $(jobs -p); do wait "$j" || fail=1; done
[ "$fail" -eq 0 ] || { echo "build.sh: a build step failed" >&2; exit 1; }
ls -l "$OUT"
