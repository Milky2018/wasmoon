///|
priv struct CalleeAstSummary {
  mut remaining : Int32
  mut controls : Int32
  mut loops : Int32
  mut direct_calls : Int32
  mut indirect_calls : Int32
  mut ref_calls : Int32
}

///|
/// Walk bounded structured control flow before translating a candidate body.
/// Exception regions, tail calls, linear-memory resizing, nested loops, and
/// calls inside loops are excluded before building MilkIR.
fn scan_callee_body(
  body : ReadOnlyArray[@types.Instruction],
  num_imports : Int32,
  has_tables : Bool,
  in_loop : Bool,
  depth : Int32,
  summary : CalleeAstSummary,
) -> Bool {
  if depth > 6 {
    return false
  }
  for instruction in body[:] {
    if summary.remaining <= 0 {
      return false
    }
    summary.remaining -= 1
    match instruction {
      Block(_, nested) => {
        summary.controls += 1
        if summary.controls > 8 ||
          !scan_callee_body(
            nested,
            num_imports,
            has_tables,
            in_loop,
            depth + 1,
            summary,
          ) {
          return false
        }
      }
      If(_, yes, no) => {
        summary.controls += 1
        if summary.controls > 8 ||
          !scan_callee_body(
            yes,
            num_imports,
            has_tables,
            in_loop,
            depth + 1,
            summary,
          ) ||
          !scan_callee_body(
            no,
            num_imports,
            has_tables,
            in_loop,
            depth + 1,
            summary,
          ) {
          return false
        }
      }
      Loop(_, nested) => {
        if in_loop || summary.loops >= 1 {
          return false
        }
        summary.loops += 1
        summary.controls += 1
        if summary.controls > 8 ||
          !scan_callee_body(
            nested,
            num_imports,
            has_tables,
            true,
            depth + 1,
            summary,
          ) {
          return false
        }
      }
      Call(target) => {
        if in_loop || target < num_imports {
          return false
        }
        summary.direct_calls += 1
      }
      CallIndirect(_, _) => {
        if in_loop || !has_tables {
          return false
        }
        summary.indirect_calls += 1
      }
      CallRef(_) => {
        if in_loop {
          return false
        }
        summary.ref_calls += 1
      }
      TryTable(_, _, _)
      | Throw(_)
      | ThrowRef
      | ReturnCall(_)
      | ReturnCallIndirect(_, _)
      | ReturnCallRef(_)
      | MemoryGrow(_)
      | MemorySize(_) => return false
      _ => ()
    }
  }
  true
}

///|
/// Test a local body before translating it, including for lazy promotion.
pub fn scalar_callee_candidate(
  module_ : @types.Module,
  index : Int32,
  include_void_leaves~ : Bool = false,
) -> Bool {
  let code = module_.codes[index]
  let max_ops = if include_void_leaves { 96 } else { 80 }
  // Bound translation work structurally, then let the IR cost/effect model
  // decide eligibility. Do not maintain an opcode or integer-only whitelist.
  if code.locals.length() > 12 || code.body.length() > max_ops {
    return false
  }
  let ty = module_.validated_func_type_at(module_.funcs[index])
  if ty.results.length() > 1 {
    return false
  }
  let num_imports = @types.count_func_imports(module_.imports)
  let summary : CalleeAstSummary = {
    remaining: max_ops,
    controls: 0,
    loops: 0,
    direct_calls: 0,
    indirect_calls: 0,
    ref_calls: 0,
  }
  if !scan_callee_body(
      code.body,
      num_imports,
      !module_.tables.is_empty(),
      false,
      0,
      summary,
    ) {
    return false
  }
  let total_calls = summary.direct_calls +
    summary.indirect_calls +
    summary.ref_calls
  if total_calls == 0 {
    return true
  }
  if summary.loops > 0 {
    return false
  }
  if summary.indirect_calls > 0 {
    return summary.direct_calls == 0 &&
      summary.ref_calls == 0 &&
      summary.indirect_calls <= 2 &&
      ty.results.length() == 1 &&
      summary.controls == 0
  }
  if summary.ref_calls > 0 {
    return summary.direct_calls == 0 &&
      summary.ref_calls <= 2 &&
      ty.results.length() == 1 &&
      summary.controls <= 4
  }
  if include_void_leaves {
    summary.direct_calls <= 6
  } else {
    summary.direct_calls == 1 &&
    summary.controls == 0 &&
    code.body.length() <= 24
  }
}

///|
/// Bounded leaf candidates from the validated module, using the ordinary
/// embedding/linker environment. The optimizer admits scalar/vector IR by cost,
/// small GC reads and constructors, bounded multi-block acyclic helpers, and
/// short scalar/read-only single-loop leaves. Semantic polls are preserved.
/// The formbt switch `include_void_leaves` also admits fixed-size allocation
/// chains. Imports are excluded. Supply the local body mask only when private
/// table specialization cannot introduce additional inline targets.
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
