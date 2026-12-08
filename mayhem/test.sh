#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# Known-answer tests over the committed fixtures (mayhem/fixtures, built from mayhem/tools/seed.c by
# mayhem/tools/make_seeds.sh), run with the normal-flag radbin/radlink that build.sh produced. Each
# check asserts on the tool's OUTPUT (symbol names in dumps/conversions, a PE image written), so a
# no-op program fails.
RB="$SRC/build/mayhem/test/radbin"
RL="$SRC/build/mayhem/test/radlink"
FX="$SRC/mayhem/fixtures"
for b in "$RB" "$RL"; do [ -x "$b" ] || { echo "missing $b -- run mayhem/build.sh" >&2; emit_ctrf radbin-radlink-kat 0 1; exit 1; }; done
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cd "$W"
passed=0; failed=0
check() { # <name> <command...>; the command must succeed
  local name="$1"; shift
  if "$@" >"$W/log" 2>&1; then passed=$((passed+1)); echo "PASS $name"; else failed=$((failed+1)); echo "FAIL $name"; tail -5 "$W/log"; fi
}
has() { grep -q -- "$2" "$1"; }

# radbin --dump on ELF/DWARF: the functions and the struct of seed.c appear in the DWARF dump.
"$RB" --dump "$FX/seed_elf" > elf.txt 2>&1
check elf-dump-format    has elf.txt 'ELF'
check elf-dump-func      has elf.txt 'add_points'
check elf-dump-struct    has elf.txt 'point'
# PDB -> RDI, then dump the RDI: procedures and the UDT survive the conversion.
"$RB" --rdi --deterministic --out:pdb.rdi "$FX/seed.pdb" > /dev/null 2>&1
check pdb-rdi-magic      sh -c 'head -c 6 pdb.rdi | grep -qa raddbg'
"$RB" --dump pdb.rdi > pdb_rdi.txt 2>&1
check pdb-rdi-proc       has pdb_rdi.txt 'add_points'
check pdb-rdi-proc2      has pdb_rdi.txt 'seed_main'
check pdb-rdi-udt        has pdb_rdi.txt 'point'
# ELF/DWARF -> RDI, then dump.
"$RB" --rdi --deterministic --out:elf.rdi "$FX/seed_elf" > /dev/null 2>&1
"$RB" --dump elf.rdi > elf_rdi.txt 2>&1
check elf-rdi-proc       has elf_rdi.txt 'add_points'
check elf-rdi-file       has elf_rdi.txt 'seed.c'
# Breakpad symbol file from the PDB.
"$RB" --breakpad --deterministic --out:seed.psym "$FX/seed.pdb" > /dev/null 2>&1
check breakpad-module    has seed.psym '^MODULE '
check breakpad-func      has seed.psym 'FUNC .*add_points'
# radlink: link the COFF object, and link an entry object against the archive.
cp "$FX/seed.obj" input.obj; cp "$FX/seed.lib" input.lib
"$RL" /rad_workers:1 /subsystem:console /entry:main /opt:ref /opt:icf /out:out.exe input.obj > link1.txt 2>&1
check link-obj-pe        sh -c 'head -c 2 out.exe | grep -q MZ && grep -qa "PE" out.exe'
check link-obj-log       has link1.txt 'out.exe" .* written'
"$RL" /rad_workers:1 /subsystem:console /entry:lib_entry /include:lib_entry /libpath:"$FX" /defaultlib:entry.lib /opt:ref /out:out2.exe input.lib > link2.txt 2>&1
check link-lib-pe        sh -c 'head -c 2 out2.exe | grep -q MZ'
check link-lib-log       has link2.txt 'out2.exe" .* written'
# The linked image's entry point is non-zero (AddressOfEntryPoint at PE optional header +16).
check link-entry         sh -c 'off=$(od -An -tu4 -j60 -N4 out.exe | tr -d " "); ep=$(od -An -tu4 -j$((off+40)) -N4 out.exe | tr -d " "); [ "$ep" -gt 0 ]'

cd "$SRC"
emit_ctrf radbin-radlink-kat "$passed" "$failed" 0
