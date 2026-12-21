///|
/// Count nested conditional bodies against the same fixed translation
/// allowance. Loops, explicit block scopes and exception regions remain
/// outside the bounded checked-leaf collection.
fn count_leaf_body(
  body : ReadOnlyArray[@types.Instruction],
  budget : Int32,
) -> Int32 {
  let mut remaining = budget
  for instruction in body[:] {
    if remaining <= 0 {
      return -1
    }
    remaining -= 1
    match instruction {
      If(_, yes, no) => {
        remaining = count_leaf_body(yes, remaining)
        if remaining < 0 {
          return -1
        }
        remaining = count_leaf_body(no, remaining)
        if remaining < 0 {
          return -1
        }
      }
      Block(_, _) | Loop(_, _) | TryTable(_, _, _) => return -1
      _ => ()
    }
  }
  remaining
}

///|
/// Test a local body before translating it, including for lazy promotion.
pub fn scalar_callee_candidate(
  module_ : @types.Module,
  index : Int32,
  include_void_leaves~ : Bool = false,
) -> Bool {
  let code = module_.codes[index]
  // Bound translation work structurally, then let the IR cost/effect model
  // decide eligibility. Do not maintain an opcode or integer-only whitelist.
  if code.locals.length() > 8 ||
    code.body.length() > (if include_void_leaves { 96 } else { 24 }) {
    return false
  }
  let ty = module_.validated_func_type_at(module_.funcs[index])
  // A size-normalizing helper, a retry wrapper and a bounded allocation
  // body can form a constant-size call chain. Never collect loops.
  let size_helper = include_void_leaves &&
    ty.params is [I32] &&
    ty.results is [I32] &&
    code.body.any(i => i is If(_, _, _)) &&
    count_leaf_body(code.body, 96) >= 0
  if code.body.length() > 24 && !size_helper {
    return false
  }
  let straight_line = (
      ty.results.length() == 1 || (include_void_leaves && ty.results.is_empty())
    ) &&
    !code.body.any(instruction => {
      instruction
      is (Block(_, _) | Loop(_, _) | If(_, _, _) | TryTable(_, _, _))
    })
  let guards_only = ty.results.is_empty() &&
    ty.params is [I32, I32, I32] &&
    code.body.any(instruction => instruction is If(_, _, _)) &&
    count_leaf_body(code.body, 16) >= 0
  let conditional_store = include_void_leaves &&
    ty.params is [I32] &&
    ty.results.is_empty() &&
    code.body is [.., If(_, _, _)] &&
    count_leaf_body(code.body, 24) >= 0
  straight_line || guards_only || conditional_store || size_helper
}

///|
/// Bounded leaf candidates from the validated module, using the ordinary
/// embedding/linker environment. The optimizer admits scalar/vector IR by cost
/// plus small GC reads and constructors. Semantic entry polls are preserved;
/// tuned memory leaves may also contain bounded linear-memory stores.
/// The formbt switch `include_void_leaves` also admits size helpers that
/// return an i32. Imports are excluded. Supply the local body mask only when
/// private table specialization cannot introduce additional inline targets.
pub fn TranslationContext::scalar_callees(
  self : TranslationContext,
  module_ : @types.Module,
  local_compile_mask? : Array[Bool],
  include_void_leaves~ : Bool = false,
  instruction_sources~ : Array[Array[@types.InstructionSource]] = [],
) -> Map[Int32, @milkir.Function] {
  let result : Map[Int32, @milkir.Function] = Map([])
  for index, code in module_.codes {
    // With call_ref or incomplete analysis the last-user entry is absent.
    if local_compile_mask is Some(mask) &&
      mask.get(index) == Some(false) &&
      self.last_inline_users.get(index) == Some(NO_INLINE_USER) {
      continue
    }
    if !scalar_callee_candidate(module_, index, include_void_leaves~) {
      continue
    }
    let ty = module_.validated_func_type_at(module_.funcs[index])
    let linked_index = self.func_base + self.num_imports + index
    result[linked_index] = translate_function_body(
      self,
      "scalar_callee_\{linked_index}",
      ty,
      code.locals,
      code.body,
      instruction_sources=instruction_sources.get(index).unwrap_or([]),
    )
  }
  result
}

///|
/// Consume the template only in module order, after all possible callers.
/// The optimizer may mutate the returned function.
pub fn TranslationContext::take_scalar_callee(
  self : TranslationContext,
  callees : Map[Int32, @milkir.Function],
  local_index : Int32,
) -> @milkir.Function? {
  guard self.last_inline_users.get(local_index) is Some(last) &&
    last < local_index else {
    return None
  }
  let index = self.func_base + self.num_imports + local_index
  let callee = callees.get(index)
  if callee is Some(_) {
    callees.remove(index)
  }
  callee
}
