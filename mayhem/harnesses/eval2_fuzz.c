// mayhem/harnesses/eval2_fuzz.c -- libFuzzer harness for the eval2 expression engine (src/eval2):
// expression text -> parse -> IR compile -> bytecode -> interpret. The unity TU and the per-string
// pipeline (including the stub identifier/member/index/call resolutions) follow upstream's own
// driver, src/scratch/ryan_scratch.c + src/eval2/tests/eval2_tests.c; the fuzz input replaces the
// fixed test strings.
#define BUILD_TITLE "eval2_fuzz"
#define BUILD_CONSOLE_INTERFACE 1
#define BASE_NOENTRY 1
#include "base/base_inc.h"
#include "artifact_cache/artifact_cache.h"
#include "rdi/rdi_local.h"
#include "dbg_info/dbg_info.h"
#include "arch/arch_inc.h"
#include "eval2/eval2.h"
#include "base/base_inc.c"
#include "artifact_cache/artifact_cache.c"
#include "rdi/rdi_local.c"
#include "dbg_info/dbg_info.c"
#include "arch/arch_inc.c"
#include "eval2/eval2.c"

static E2_ConsTypeMap *fuzz_cons_types = 0;

// The OS/thread-context setup upstream's main() does (src/linux/base/linux_base.c), reduced to
// what the base + eval2 layers read. No layer init (ac_init/di_init) is run: eval2 does not use them.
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
  fuzz_cons_types = e2_cons_type_map_alloc();
  return 0;
}

// State: the constructed-type map is reset by e2_select_cons_type_map at the start of every input
// and all other allocations are in a scratch arena that is popped at the end.
int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
  e2_select_cons_type_map(fuzz_cons_types);
  Temp scratch = scratch_begin(0, 0);
  String8 text = str8_copy(scratch.arena, str8((U8 *)data, (U64)size));
  // An empty but well-formed address-space map (no spaces registered): a debugger session always
  // passes a map with a slot table, and e2_space_map_read hashes into it (`hash % slots_count`), so a
  // zeroed map would divide by zero on any memory read -- a harness artifact, not an eval2 bug.
  E2_SpaceMapNode *space_slots[1] = {0};
  E2_SpaceMap space_map_template = {space_slots, 1};
  
  // string -> expr
  E2_Expr *expr = &e2_expr_nil;
  {
    E2_ParseState state = {0};
    B32 identifier_is_type = 0;
    for(;;)
    {
      E2_Parse parse = e2_parse_from_string(scratch.arena, &state, identifier_is_type, E2_LangKind_CLike, text);
      identifier_is_type = 0;
      expr = parse.expr;
      if(parse.status == E2_ParseStatus_CheckIdentifierIsType)
      {
        identifier_is_type = identifier_is_type || str8_match(parse.identifier, str8_lit("int32"), 0);
        identifier_is_type = identifier_is_type || str8_match(parse.identifier, str8_lit("float32"), 0);
        identifier_is_type = identifier_is_type || str8_match(parse.identifier, str8_lit("float64"), 0);
      }
      if(e2_parse_status_is_terminal(parse.status)) { break; }
    }
  }
  
  // expr -> ir tree
  E2_IRNode *irtree = &e2_irnode_nil;
  {
    E2_IRNode *resolve_result = &e2_irnode_nil;
    E2_Val compile_time_eval_result = {0};
    E2_CompileState state = {0};
    for(;;)
    {
      E2_Compile compile = e2_compile_from_expr(scratch.arena, &state, resolve_result, compile_time_eval_result, expr);
      irtree = compile.irtree;
      resolve_result = &e2_irnode_nil;
      if(compile.status == E2_CompileStatus_MissedIdentifierResolution)
      {
        E2_IRNode *irnode = &e2_irnode_nil;
        if(str8_match(compile.identifier, str8_lit("float32"), 0))      { irnode = e2_irnode_type(scratch.arena, e2_type_key_basic(E2_TypeKind_F32)); }
        else if(str8_match(compile.identifier, str8_lit("float64"), 0)) { irnode = e2_irnode_type(scratch.arena, e2_type_key_basic(E2_TypeKind_F64)); }
        else if(str8_match(compile.identifier, str8_lit("int32"), 0))   { irnode = e2_irnode_type(scratch.arena, e2_type_key_basic(E2_TypeKind_S32)); }
        else if(str8_match(compile.identifier, str8_lit("int64"), 0))   { irnode = e2_irnode_type(scratch.arena, e2_type_key_basic(E2_TypeKind_S64)); }
        else                                                            { irnode = e2_irnode_const_u64_or_smaller(scratch.arena, 123); }
        resolve_result = irnode;
      }
      if(compile.status == E2_CompileStatus_MemberAccess) { resolve_result = e2_irnode_const_u64_or_smaller(scratch.arena, 456); }
      if(compile.status == E2_CompileStatus_IndexAccess)  { resolve_result = e2_irnode_const_u64_or_smaller(scratch.arena, 111); }
      if(compile.status == E2_CompileStatus_Call)         { resolve_result = e2_irnode_const_u64_or_smaller(scratch.arena, 123456); }
      if(compile.status == E2_CompileStatus_CompileTimeEval)
      {
        String8 bytecode = e2_bytecode_from_irnode(scratch.arena, irtree);
        E2_InterpState interp_state = {0};
        E2_SpaceMap space_map = space_map_template;
        E2_Interp interp = e2_interp_from_bytecode(scratch.arena, &interp_state, &space_map, bytecode);
        compile_time_eval_result = interp.val;
      }
      if(e2_compile_status_is_terminal(compile.status)) { break; }
    }
  }
  
  // ir tree -> bytecode -> value
  String8 bytecode = e2_bytecode_from_irnode(scratch.arena, irtree);
  {
    E2_InterpState state = {0};
    E2_SpaceMap space_map = space_map_template;
    for(;;)
    {
      E2_Interp interp = e2_interp_from_bytecode(scratch.arena, &state, &space_map, bytecode);
      if(e2_interp_status_is_terminal(interp.status)) { break; }
    }
  }
  String8 type_string = e2_string_from_type_key(scratch.arena, irtree->type_key);
  (void)type_string;
  scratch_end(scratch);
  return 0;
}
