#!/usr/bin/env bash
# Regenerates the committed seed corpora / test fixtures (run in the commit image, after build.sh).
# Not part of the build: the outputs are committed under mayhem/<target>/testsuite and mayhem/fixtures.
set -euo pipefail
cd "${SRC:-/mayhem}"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
RB=build/mayhem/test/radbin
clang -g -gdwarf-4 -O0 -c mayhem/tools/seed.c -o "$T/seed_elf.o"
clang -g -gdwarf-4 -O0 mayhem/tools/seed.c -o "$T/seed_elf"
clang -g -gdwarf-5 -O1 -c mayhem/tools/seed.c -o "$T/seed_elf_dw5.o"
clang --target=x86_64-pc-windows-msvc -g -gcodeview -O0 -fno-stack-protector -c mayhem/tools/seed.c -o "$T/seed.obj"
clang --target=x86_64-pc-windows-msvc -g -gcodeview -O1 -ffunction-sections -fdata-sections -fno-stack-protector -fcommon -c mayhem/tools/seed.c -o "$T/seed_comdat.obj"
lld-link /nologo /debug /entry:main /subsystem:console /nodefaultlib /out:"$T/seed.exe" /pdb:"$T/seed.pdb" "$T/seed.obj"
llvm-lib /out:"$T/seed.lib" "$T/seed.obj" "$T/seed_comdat.obj"
"$RB" --rdi --deterministic --out:"$T/seed_elf.rdi" "$T/seed_elf"
"$RB" --rdi --deterministic --out:"$T/seed_pdb.rdi" "$T/seed.pdb"
put() { mkdir -p "mayhem/$1/testsuite"; shift_target=$1; shift; for f in "$@"; do cp "$T/$f" "mayhem/$shift_target/testsuite/"; done; }
put radbin-dump-elf  seed_elf seed_elf.o seed_elf_dw5.o
put radbin-dump-rdi  seed_elf.rdi seed_pdb.rdi
put radbin-rdi-pdb   seed.pdb
put radbin-rdi-elf   seed_elf seed_elf.o
put radbin-breakpad  seed.pdb seed_elf
put radlink-obj      seed.obj seed_comdat.obj
put radlink-lib      seed.lib
mkdir -p mayhem/fixtures
cp "$T/seed_elf" "$T/seed.obj" "$T/seed.pdb" "$T/seed.lib" mayhem/fixtures/
clang --target=x86_64-pc-windows-msvc -O0 -fno-stack-protector -c mayhem/tools/lib_entry.c -o "$T/lib_entry.obj"
llvm-lib /out:mayhem/fixtures/entry.lib "$T/lib_entry.obj"   # radlink-lib's fixed entry object
