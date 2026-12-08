// mayhem/harnesses/mdesk_fuzz.c -- libFuzzer harness for the Metadesk parser (src/mdesk), the
// text format raddbg reads its user/project config files (*.raddbg_user, *.raddbg_project) in.
// A unity TU like upstream's own src/metagen/metagen_main.c: base layer + mdesk, no main().
#define BUILD_TITLE "mdesk_fuzz"
#define BUILD_CONSOLE_INTERFACE 1
#define BASE_NOENTRY 1
#include "base/base_inc.h"
#include "mdesk/mdesk.h"
#include "base/base_inc.c"
#include "mdesk/mdesk.c"

// The OS/thread-context setup upstream's main() does before any layer runs
// (src/linux/base/linux_base.c), reduced to what the base + mdesk layers read.
int
LLVMFuzzerInitialize(int *argc, char ***argv)
{
  SystemInfo *info = &lnx_state.system_info;
  info->logical_processor_count = 1;
  info->page_size               = (U64)getpagesize();
  info->large_page_size         = MB(2);
  info->allocation_granularity  = info->page_size;
  info->physical_memory_size    = GB(1);
  lnx_state.process_info.pid    = (U32)getpid();
  TCTX *tctx = tctx_alloc();
  tctx_select(tctx);
  lnx_state.arena = arena_alloc();
  return 0;
}

// Each input gets a fresh arena that is released afterwards; scratch arenas are reset by
// scratch_end inside the parser. Nothing else is kept across inputs.
int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
  Arena *arena = arena_alloc();
  String8 text = str8_copy(arena, str8((U8 *)data, (U64)size));
  MD_ParseResult parse = md_parse_from_text(arena, str8_lit("fuzz.mdesk"), text);
  MD_Node *copy = md_tree_copy(arena, parse.root);
  String8 serialized = md_string_from_tree(arena, copy);
  String8List debug = md_debug_string_list_from_tree(arena, parse.root);
  (void)serialized; (void)debug;
  arena_release(arena);
  return 0;
}
