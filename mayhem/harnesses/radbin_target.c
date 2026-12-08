// mayhem/harnesses/radbin_target.c -- upstream radbin (src/radbin/radbin_main.c, unchanged)
// with the crash hook from crash_hook.h. Behaves exactly like `radbin`; fuzzed as a file-input
// target (`radbin --dump @@`, `radbin --rdi --out:out.rdi @@`, `radbin --breakpad ...`).
#include "crash_hook.h"
#include "radbin/radbin_main.c"
#define MAYHEM_CRASH_HOOK_DEFINE 1
#include "crash_hook.h"
