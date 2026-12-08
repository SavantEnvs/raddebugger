// mayhem/harnesses/radlink_target.c -- upstream radlink (src/linker/lnk.c, unchanged) with the
// crash hook from crash_hook.h. Behaves exactly like `radlink`; fuzzed as a file-input target
// over the COFF object / library it links.
//
// Library-path wrapper: for a RELATIVE input that exists in the cwd, upstream lnk_find_first_file
// (src/linker/lnk_io.c) builds its path with str8_path_list_join_by_style(PathStyle_UnixAbsolute),
// which prepends "/" to getcwd()'s already-absolute result, so `input.lib` is opened as
// "//<cwd>/input.lib". Mayhem then cannot see the target open its input file and refuses to fuzz
// ("does not seem to use the file input"). radlink also treats any argument starting with '/'
// as a switch, so an absolute input path cannot be passed directly. The wrapper main() below
// rewrites each relative `*.lib` input that exists into `/libpath:<getcwd()>[/<subdir>]` plus a name that
// is not found relative to the cwd, so upstream's own library search opens exactly
// "<abs dir>/<name>". Everything else is passed through to upstream's main() unchanged.
#include "crash_hook.h"
#define main radlink_upstream_main
#include "linker/lnk.c"
#undef main
#define MAYHEM_CRASH_HOOK_DEFINE 1
#include "crash_hook.h"

#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <unistd.h>

int
main(int argc, char **argv)
{
  char **args = calloc((size_t)argc*2 + 1, sizeof(char *));
  int n = 0;
  for(int i = 0; i < argc; i += 1)
  {
    char *a = argv[i];
    size_t len = strlen(a);
    char cwd[PATH_MAX];
    if(i > 0 && a[0] != '/' && a[0] != '-' && a[0] != '@' && len > 4 &&
       strcasecmp(a + len - 4, ".lib") == 0 && access(a, F_OK) == 0 && getcwd(cwd, sizeof(cwd)) != 0)
    {
      // Touch the input by its exact argv path, as Mayhem's file-input check expects.
      int fd = open(a, O_RDONLY);
      if(fd >= 0) { char b[64]; ssize_t r = read(fd, b, sizeof(b)); (void)r; close(fd); }
      // Lexical join (no realpath): a staged input may be a symlink, and resolving it would
      // replace the name "<cwd>/input.lib" with the symlink target.
      const char *slash = strrchr(a, '/');
      const char *base = slash ? slash + 1 : a;
      size_t sub_len = slash ? (size_t)(slash - a) : 0;
      size_t cap = strlen(cwd) + sub_len + 16;
      char *libpath = malloc(cap);
      if(sub_len) { snprintf(libpath, cap, "/libpath:%s/%.*s", strcmp(cwd, "/") ? cwd : "", (int)sub_len, a); }
      else        { snprintf(libpath, cap, "/libpath:%s", cwd); }
      char *name = malloc(strlen(base) + 32);
      snprintf(name, strlen(base) + 32, "mayhem-not-in-cwd/%s", base);
      args[n++] = libpath;
      args[n++] = name;
    }
    else
    {
      args[n++] = a;
    }
  }
  args[n] = 0;
  return radlink_upstream_main(n, args);
}
