///|
const SMALL_INLINE_LOOP_BLOCK_LIMIT : Int32 = 8

///|
/// Verify semantic Wasm before inlining and private-field promotion. Native
/// checked memory lowering and its general GVN/LICM run at the native seam;
/// there are no independent GC read/loop caches here. Immutable table targets
/// must be proven for the lifetime of every instance using the resulting code.
pub fn optimize(
  function : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
  expand_checked_leaves~ : Bool = false,
  specialize_bulk_memory? : (@milkir.Function) -> Bool,
  immutable_tables~ : Map[Int32, Map[Int32, Int32]] = Map([]),
  scalar_callees~ : Map[Int32, @milkir.Function] = Map([]),
  prepare_callee~ : (Int32) -> Unit = _ => (),
  verify_ir~ : Bool = true,
) -> Bool raise @milkir.VerifyError {
  if verify_ir {
    @wasm_milkir.verify_function_with_context(function, context)
  }
  let scalar_budget = Ref(256)
  let calls_changed = !scalar_callees.is_empty() &&
    inline_calls(
      function,
      scalar_callees,
      context,
      expand_checked_leaves,
      scalar_budget,
      verify_ir,
      private_table=t => immutable_tables.contains(t),
    )
  let fixed_size = expand_checked_leaves &&
    context.has_single_unshared_memory() &&
    !scalar_callees.is_empty() &&
    inline_fixed_allocation(function, scalar_callees, context, verify_ir)
  let generic_result = @generic.optimize(function)
  let bulk = specialize_bulk_memory is Some(specialize) && specialize(function)
  let budget_before_table_calls = scalar_budget.val
  let direct = !immutable_tables.is_empty() &&
    specialize_constant_table_calls(
      function,
      context,
      immutable_tables,
      scalar_callees,
      scalar_budget,
      expand_checked_leaves,
      prepare_callee~,
      verify_ir~,
    )
  let optimize_bounds = context.has_single_unshared_memory()
  let balanced = optimize_bounds &&
    expand_checked_leaves &&
    calls_changed &&
    ({
      let folded_pairs = fold_balanced_updates(function)
      let folded_increfs = fold_consecutive_increfs(function)
      folded_pairs || folded_increfs
    })
  let bounds_changed = optimize_bounds && optimize_counted_bounds(function)
  if bounds_changed || balanced {
    @generic.simplify_cfg(function) |> ignore
  }
  let linear_accesses : LinearAccessResult = if optimize_bounds {
    simplify_linear_accesses(
      function,
      context.memory32_min_bytes(),
      formbt_profile=expand_checked_leaves,
    )
  } else {
    { changed: false, needs_cleanup: false, needs_cfg_cleanup: false, }
  }
  let needs_cleanup = bulk ||
    direct ||
    bounds_changed ||
    linear_accesses.needs_cleanup ||
    balanced ||
    fixed_size
  let changed = needs_cleanup ||
    linear_accesses.changed ||
    calls_changed ||
    generic_result.changed
  if needs_cleanup {
    if verify_ir {
      @wasm_milkir.verify_function_with_context(function, context)
    }
    // A newly inlined body exposes expressions and loads to folding and GVN.
    if scalar_budget.val < budget_before_table_calls {
      @generic.optimize_acyclic(function) |> ignore
    } else {
      @generic.cleanup(function) |> ignore
    }
    if linear_accesses.needs_cfg_cleanup {
      @generic.simplify_cfg(function) |> ignore
    }
  } else if linear_accesses.changed && verify_ir {
    @wasm_milkir.verify_function_with_context(function, context)
  }
  // These passes need a struct allocation, a field read, or a guarded/hoistable
  // reference operation. Scalar functions need none of their loop analyses.
  if !has_gc_or_reference_candidates(function, expand_checked_leaves) {
    return changed
  }
  let gc_changed = optimize_gc_structures(
    function, context, expand_checked_leaves, verify_ir,
  )
  changed || gc_changed
}

///|
fn has_gc_or_reference_candidates(
  function : @milkir.Function,
  formbt_profile : Bool,
) -> Bool {
  function.blocks.any(block => {
    function
    .block_instruction_ids(block)
    .any(id => {
      guard function.instruction_at(id).opcode is Ext(ext, _) else {
        return false
      }
      match @wasm_milkir.decode(ext) {
        Some(
          StructNew(_)
          | StructGet(_, _)
          | ExecutableFuncRefEq(_)
          | GetFuncRef(_),
        ) => true
        Some(StructNewDefault(_) | StructSet(_, _)) => formbt_profile
        _ => false
      }
    })
  })
}

///|
fn optimize_gc_structures(
  function : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
  formbt_profile : Bool,
  verify_ir : Bool,
) -> Bool raise @milkir.VerifyError {
  let mut gc_changed = false
  if formbt_profile && fold_immutable_constructor_reads(function, context) {
    @generic.simplify_cfg(function) |> ignore
    eliminate_dead_formbt_values(function) |> ignore
    gc_changed = true
  }
  if promote_local_structs(function) {
    if verify_ir {
      @wasm_milkir.verify_function_with_context(function, context)
    }
    // Resolve the new field SSA before recognizing constructor-carried loops.
    @generic.canonicalize_aliases(function) |> ignore
    gc_changed = true
  }
  let reference_changed = specialize_reference_loops(function, context)
  if reference_changed {
    gc_changed = true
    if formbt_profile {
      @generic.simplify_cfg(function) |> ignore
    }
  }
  let constructor_changed = forward_constructor_fields(function, context)
  if constructor_changed {
    gc_changed = true
  }
  if (reference_changed || constructor_changed) &&
    promote_local_structs(function) {
    gc_changed = true
  }
  if formbt_profile && eliminate_dead_formbt_values(function) {
    gc_changed = true
  }
  if forward_loop_fields(function) {
    gc_changed = true
  }
  if formbt_profile && forward_block_struct_fields(function, context) {
    gc_changed = true
  }
  if gc_changed {
    if verify_ir {
      @wasm_milkir.verify_function_with_context(function, context)
    }
    @generic.optimize_acyclic(function) |> ignore
    if formbt_profile && eliminate_dead_formbt_values(function) && verify_ir {
      @wasm_milkir.verify_function_with_context(function, context)
    }
  }
  gc_changed
}

///|
priv struct ScalarLeaf {
  body : @milkir.Function
  cost : Int32
  kind : LeafKind
  traps_or_polls : Bool
  nested : Array[InlineStep]
}

///|
fn scalar_leaf(
  index : Int32,
  callee : @milkir.Function,
  has_environment : Bool,
  context : @wasm_milkir.WasmValidationContext,
  expand : Bool,
  private_table~ : (Int32) -> Bool = _ => false,
  allow_direct_wrapper~ : Bool = false,
  verify_ir~ : Bool = true,
) -> ScalarLeaf? raise @milkir.VerifyError {
  guard classify_leaf(callee, expand, private_table~, allow_direct_wrapper~)
    is Some((cost, kind, traps_or_polls)) &&
    !(kind is DirectWrapper(target~, ..) && target == index) &&
    (
      kind is ScalarLeafBody ||
      (has_environment && context.admits_function_body(index, callee))
    ) else {
    return None
  }
  if verify_ir {
    @wasm_milkir.verify_function_with_context(callee, context)
  }
  Some({ body: callee, cost, kind, traps_or_polls, nested: [], })
}

///|
fn inline_calls(
  function : @milkir.Function,
  callees : Map[Int32, @milkir.Function],
  context : @wasm_milkir.WasmValidationContext,
  expand_checked_leaves : Bool,
  scalar_budget : Ref[Int32],
  verify_ir : Bool,
  private_table~ : (Int32) -> Bool,
) -> Bool raise @milkir.VerifyError {
  // Validate the original call sites before any rewriting can merge or remove them.
  let scalar_templates : Map[Int32, ScalarLeaf] = Map([])
  let checked_templates : Map[Int32, (@milkir.Function, Int32)] = Map([])
  let structured_templates : Map[Int32, StructuredCallee] = Map([])
  let seen : Set[Int32] = Set([])
  let mut has_constructor = false
  let has_environment = function.params is [(_, I64), ..]
  fn classify_candidate(
    index : Int32,
    arity_hint : Int32?,
    depth : Int32,
  ) -> Unit raise @milkir.VerifyError {
    if seen.contains(index) {
      return
    }
    guard callees.get(index) is Some(callee) else { return }
    seen.insert(index)
    let arity = arity_hint.unwrap_or(
      if callee.params.is_empty() {
        0
      } else {
        callee.params.length() - 1
      },
    )
    let checked_candidate = has_environment &&
      (arity == 3 || (expand_checked_leaves && arity == 1)) &&
      callee.results.is_empty() &&
      context.admits_function_body(index, callee)
    if verify_ir {
      callee.verify()
    }
    if scalar_leaf(
        index,
        callee,
        has_environment,
        context,
        expand_checked_leaves,
        private_table~,
        allow_direct_wrapper=has_environment,
        verify_ir~,
      )
      is Some(leaf) {
      if leaf.kind is DirectWrapper(site~, target~, forwards_const~) {
        if depth < 2 {
          classify_candidate(target, None, depth + 1)
          // Attach thin wrappers atomically to non-trapping terminal targets so
          // uninlined or trapping callees never lose their physical stack frame.
          match scalar_templates.get(target) {
            Some(
              {
                body: inner_body,
                cost: inner_cost,
                kind: ScalarLeafBody,
                traps_or_polls: false,
                nested: inner_nested,
              },
            ) if leaf.cost + inner_cost <= 48 => {
              let steps = [{ site, index: target, body: inner_body, }]
              steps.append(inner_nested)
              scalar_templates[index] = {
                body: callee,
                cost: leaf.cost + inner_cost,
                kind: ScalarLeafBody,
                traps_or_polls: false,
                nested: steps,
              }
            }
            _ =>
              match structured_templates.get(target) {
                Some(
                  {
                    body: inner_body,
                    cost: inner_cost,
                    kind: inner_kind,
                    has_non_memory_trap: false,
                    wrapper_forwards_const: inner_const,
                    nested: inner_nested,
                  },
                ) if leaf.cost + inner_cost <= 60 => {
                  let steps = [{ site, index: target, body: inner_body, }]
                  steps.append(inner_nested)
                  structured_templates[index] = {
                    body: callee,
                    cost: leaf.cost + inner_cost,
                    kind: inner_kind,
                    has_non_memory_trap: false,
                    wrapper_forwards_const: forwards_const || inner_const,
                    nested: steps,
                  }
                }
                _ => ()
              }
          }
        }
      } else {
        scalar_templates[index] = leaf
      }
    } else if checked_candidate &&
      ({
        let cost = checked_leaf_cost(callee, conditional_store=arity == 1)
        if cost >= 0 {
          if verify_ir {
            @wasm_milkir.verify_function_with_context(callee, context)
          }
          checked_templates[index] = (callee, cost)
          true
        } else {
          false
        }
      }) {
      ()
    } else if has_environment &&
      context.admits_function_body(index, callee) &&
      classify_structured_callee(callee) is Some(structured) {
      if verify_ir {
        @wasm_milkir.verify_function_with_context(callee, context)
      }
      structured_templates[index] = structured
    }
  }
  for block in function.blocks {
    for id in function.block_instruction_ids(block) {
      let inst = function.instruction_at(id)
      guard inst.opcode is Ext(ext, _) else { continue }
      let op = @wasm_milkir.decode(ext)
      if op is Some(StructNew(_)) {
        has_constructor = true
      }
      if op is Some(WasmCall(index)) {
        classify_candidate(index, Some(inst.args.length()), 0)
      }
    }
  }
  let fresh_sites : Set[Int32] = Set([])
  let fresh = has_constructor &&
    has_environment &&
    inline_fresh_closures(
      function, callees, context, scalar_templates, fresh_sites, expand_checked_leaves,
      verify_ir,
    )
  let guarded = inline_guarded_reference_calls(
    function,
    callees,
    context,
    scalar_templates,
    expand_adapters=expand_checked_leaves,
    verify_ir~,
  )
  let cfg_changed = (guarded || !seen.is_empty()) &&
    function.blocks.length() > SMALL_INLINE_LOOP_BLOCK_LIMIT &&
    @generic.simplify_cfg(function).changed
  let scalar = !scalar_templates.is_empty() &&
    inline_leaf_calls(
      function,
      scalar_templates,
      context,
      expand_checked_leaves,
      scalar_budget,
      fresh_sites~,
      // Unrolled arithmetic can contain hundreds of short products.
      // Only the first direct-call pass may spend this allowance.
      product_limit=512,
    )
  if expand_checked_leaves && scalar && scalar_budget.val > 0 {
    fold_immutable_constructor_reads(function, context) |> ignore
    if inline_leaf_calls(
        function, scalar_templates, context, expand_checked_leaves, scalar_budget,
      ) {
      fold_immutable_constructor_reads(function, context) |> ignore
    }
  }
  let mut caller_summary = if !checked_templates.is_empty() ||
    !structured_templates.is_empty() {
    Some(CallerCfgSummary::build(function))
  } else {
    None
  }
  let checked = !checked_templates.is_empty() &&
    inline_checked_leaf_calls(
      function,
      checked_templates,
      expand_checked_leaves,
      caller_summary.unwrap().loops,
    )
  if checked && !structured_templates.is_empty() {
    caller_summary = Some(CallerCfgSummary::build(function))
  }
  let structured = !structured_templates.is_empty() &&
    inline_structured_calls(
      function,
      structured_templates,
      scalar_budget,
      caller_summary.unwrap(),
    )
  if structured {
    @generic.cleanup(function) |> ignore
    @generic.simplify_cfg(function) |> ignore
  }
  if (fresh || guarded || checked || structured) && verify_ir {
    @wasm_milkir.verify_function_with_context(function, context)
  }
  fresh || guarded || cfg_changed || scalar || checked || structured
}
