///|
/// Select short scalar load leaves reached repeatedly from loops. Nominate before
/// inlining, then require a surviving direct call and check both allocations.
/// Compile leaves first so forward and backward calls use the same proof.
/// A supplied compile mask has one entry per defined function.
pub fn NativeCompiler::countdown_compile_order(
  self : NativeCompiler,
  module_ : @types.Module,
  enabled~ : Bool,
  local_compile_mask~ : Array[Bool]? = None,
) -> Array[Int32]? {
  self.countdown_leaves.clear()
  self.countdown_callers.clear()
  self.countdown_entries.clear()
  let n = module_.codes.length()
  guard enabled && self.backend.target() is AArch64 else { return None }
  guard module_.types.all(ty => {
    ty.composite is Func(_) && ty.supertypes.is_empty()
  }) else {
    return None
  }
  let imports = @types.count_func_imports(module_.imports)
  let leaves : Set[Int32] = Set([])
  for i, code in module_.codes {
    if local_compile_mask is Some(mask) && !mask[i] {
      continue
    }
    if code.locals.is_empty() &&
      (
        code.body is [LocalGet(0), I32Load(_, _, _)] ||
        code.body
        is [LocalGet(0), I32Const(_), I32Sub | I32Add, I32Load(_, _, _)]
      ) {
      let ty = module_.validated_func_type_at(module_.funcs[i])
      if ty.params is [I32] && ty.results is [I32] {
        leaves.insert(imports + i)
      }
    }
  }
  guard !leaves.is_empty() else { return None }
  for i, code in module_.codes {
    if local_compile_mask is Some(mask) && !mask[i] {
      continue
    }
    let targets : Map[Int32, Int32] = Map([])
    fn visit(body : ReadOnlyArray[@types.Instruction], in_loop : Bool) -> Unit {
      for op in body[:] {
        match op {
          Block(_, nested) => visit(nested, in_loop)
          Loop(_, nested) => visit(nested, true)
          If(_, yes, no) => {
            visit(yes, in_loop)
            visit(no, in_loop)
          }
          Call(target) if in_loop && leaves.contains(target) =>
            targets[target] = targets.get(target).unwrap_or(0) + 1
          _ => ()
        }
      }
    }
    visit(code.body, false)
    for target, count in targets {
      if count >= 2 {
        self.countdown_callers.insert(imports + i)
        self.countdown_leaves.insert(target)
      }
    }
  }
  guard !self.countdown_leaves.is_empty() else { return None }
  let order = Array::makei(n, i => i)
  let first = order.filter(i => self.countdown_leaves.contains(i + imports))
  first.append(order.filter(i => !self.countdown_leaves.contains(i + imports)))
  Some(first)
}
