// mayhem/harnesses/crash_hook.h -- shared by the radbin/radlink file-input targets.
//
// Upstream's main() (src/linux/base/linux_base.c) installs lnx_signal_handler for
// SIGSEGV/SIGABRT/SIGILL/SIGFPE/SIGBUS/SIGTRAP/SIGQUIT, which prints a backtrace and
// _exit(1)s -- so a crash (or an ASan/UBSan abort, or a failed Assert -> __builtin_trap)
// would look like a clean "exit 1" to the fuzzer. This hook replaces that handler, from
// inside the program, before the tool's entry point runs: intentional page faults are
// still serviced by upstream's lnx_dispatch_memory_read_fault (compressed file maps);
// anything else restores the default disposition and re-raises, so the process dies by
// the signal and the fuzzer sees the crash.
//
// Mechanism: main_thread_base_entry_point() (src/base/base_entry_point.c) calls sock_init()
// when SOCKET_H is defined. Neither radbin nor radlink includes the socket layer, so we
// define SOCKET_H and provide sock_init() ourselves (MAYHEM_CRASH_HOOK_DEFINE, after the
// upstream TU is included). No upstream file is modified.
//
// EOF shim: upstream file_read() (src/linux/base/linux_base.c, ~l.909) loops `for(;left > 0;)`
// on pread() and only leaves on a negative return, so a read range past EOF (pread() == 0)
// spins forever. radbin sniffs magics with fixed-size reads at offset 0, so EVERY input shorter
// than a magic (e.g. a 1-byte file) hangs -- Mayhem's sanity check ("target did not terminate"
// on input 'A') then fails the whole run. The shim routes the TU's pread() calls through
// mayhem_pread(), which turns "0 bytes at EOF" into an EIO error, so file_read() returns the short
// count it already has (the caller sees the same zero-filled tail it would otherwise wait on).
#ifndef MAYHEM_CRASH_HOOK_H
#define MAYHEM_CRASH_HOOK_H
#include <errno.h>
#include <unistd.h>
#define SOCKET_H 1
static void sock_init(void);
static ssize_t mayhem_pread(int fd, void *buf, size_t count, off_t offset);
#define pread mayhem_pread
#endif

#ifdef MAYHEM_CRASH_HOOK_DEFINE
#undef pread
static ssize_t
mayhem_pread(int fd, void *buf, size_t count, off_t offset)
{
  ssize_t result = pread(fd, buf, count, offset);
  if(result == 0 && count > 0) { errno = EIO; return -1; }
  return result;
}

static void
mayhem_crash_handler(int sig, siginfo_t *info, void *ctx)
{
  if(lnx_dispatch_memory_read_fault(sig, info, ctx)) { return; }
  signal(sig, SIG_DFL);
  raise(sig);
}

static void
sock_init(void)
{
  struct sigaction handler = { .sa_sigaction = mayhem_crash_handler, .sa_flags = SA_SIGINFO, };
  sigemptyset(&handler.sa_mask);
  int sigs[] = { SIGILL, SIGTRAP, SIGABRT, SIGFPE, SIGBUS, SIGSEGV, SIGQUIT };
  for(int i = 0; i < (int)(sizeof(sigs)/sizeof(sigs[0])); i += 1)
  {
    sigaction(sigs[i], &handler, NULL);
  }
}
#endif
