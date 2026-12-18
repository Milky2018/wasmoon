///|
pub using @generic {type OptLevel}

///|
/// Run the generic MilkIR optimization pipeline on a function at `level`.
pub fn optimize_core_with_level(
  function : @milkir.Function,
  level : OptLevel,
) -> Bool {
  @generic.optimize_with_level(function, level).changed
}

///|
const SMALL_INLINE_LOOP_BLOCK_LIMIT : Int32 = 8

///|
/// Verify semantic Wasm before inlining and private-field promotion. Native
/// checked memory lowering and its general GVN/LICM run at the native seam;
/// there are no independent GC read/loop caches here. Immutable table targets
/// must be proven for the lifetime of every instance using the resulting code.
/// The table-zero argument is shorthand for a single entry in `immutable_tables`.
pub fn optimize_with_level(
  function : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
  level : @generic.OptLevel,
  expand_checked_leaves~ : Bool = false,
  specialize_bulk_memory? : (@milkir.Function) -> Bool,
  immutable_table_zero_targets? : Map[Int32, Int32],
  immutable_tables~ : Map[Int32, Map[Int32, Int32]] = Map([]),
  scalar_callees~ : Map[Int32, @milkir.Function] = Map([]),
  verify_ir~ : Bool = true,
) -> Bool raise @milkir.VerifyError {
  if verify_ir {
    @wasm_milkir.verify_function_with_context(function, context)
  }
  let immutable_tables = if immutable_table_zero_targets is Some(slots) &&
    !slots.is_empty() &&
    !immutable_tables.contains(0) {
    let tables = immutable_tables.copy()
    tables[0] = slots
    tables
  } else {
    immutable_tables
  }
  let optimize_calls = level is (O2 | O3)
  let scalar_budget = Ref(256)
  let calls_changed = (optimize_calls || expand_checked_leaves) &&
    !scalar_callees.is_empty() &&
    inline_calls(
      function,
      scalar_callees,
      context,
      optimize_calls,
      expand_checked_leaves,
      scalar_budget,
      verify_ir,
      private_table=t => immutable_tables.contains(t),
    )
  let fixed_size = optimize_calls &&
    expand_checked_leaves &&
    context.has_single_unshared_memory() &&
    !scalar_callees.is_empty() &&
    inline_fixed_allocation(function, scalar_callees, context, verify_ir)
  let generic_result = @generic.optimize_with_level(function, level)
  let bulk = optimize_calls &&
    specialize_bulk_memory is Some(specialize) &&
    specialize(function)
  let budget_before_table_calls = scalar_budget.val
  let direct = optimize_calls &&
    !immutable_tables.is_empty() &&
    specialize_constant_table_calls(
      function,
      context,
      immutable_tables,
      scalar_callees,
      scalar_budget,
      expand_checked_leaves,
      verify_ir~,
    )
  let optimize_bounds = optimize_calls && context.has_single_unshared_memory()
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
  let memory_changed = optimize_bounds &&
    expand_checked_leaves &&
    simplify_linear_accesses(function, context.memory32_min_bytes())
  let needs_cleanup = bulk ||
    direct ||
    bounds_changed ||
    memory_changed ||
    balanced ||
    fixed_size
  let changed = needs_cleanup || calls_changed || generic_result.changed
  if needs_cleanup {
    if verify_ir {
      @wasm_milkir.verify_function_with_context(function, context)
    }
    // A newly inlined body exposes expressions and loads to folding and GVN.
    let cleanup : @generic.OptLevel = if scalar_budget.val <
      budget_before_table_calls {
      O2
    } else {
      O1
    }
    @generic.optimize_with_level(function, cleanup) |> ignore
    if memory_changed {
      @generic.simplify_cfg(function) |> ignore
    }
  }
  // These passes need a struct allocation, a field read, or a guarded/hoistable
  // reference operation. Scalar functions need none of their loop analyses.
  if !optimize_calls ||
    !has_gc_or_reference_candidates(function, expand_checked_leaves) {
    return changed
  }
  let gc_changed = optimize_gc_structures(
    function, context, level, expand_checked_leaves, verify_ir,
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
  level : @generic.OptLevel,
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
    @generic.optimize_with_level(function, O1) |> ignore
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
    @generic.optimize_with_level(function, level) |> ignore
    if formbt_profile && eliminate_dead_formbt_values(function) {
      @generic.optimize_with_level(function, O1) |> ignore
      if verify_ir {
        @wasm_milkir.verify_function_with_context(function, context)
      }
    }
  }
  gc_changed
}

///|
priv struct ScalarLeaf {
  body : @milkir.Function
  cost : Int32
  kind : LeafKind
}

///|
fn scalar_leaf(
  index : Int32,
  callee : @milkir.Function,
  has_environment : Bool,
  context : @wasm_milkir.WasmValidationContext,
  expand : Bool,
  private_table~ : (Int32) -> Bool = _ => false,
  verify_ir~ : Bool = true,
) -> ScalarLeaf? raise @milkir.VerifyError {
  guard classify_leaf(callee, expand, private_table~) is Some((cost, kind)) &&
    (
      kind is ScalarLeafBody ||
      (has_environment && context.admits_function_body(index, callee))
    ) else {
    return None
  }
  if verify_ir {
    @wasm_milkir.verify_function_with_context(callee, context)
  }
  Some({ body: callee, cost, kind, })
}

///|
fn inline_calls(
  function : @milkir.Function,
  callees : Map[Int32, @milkir.Function],
  context : @wasm_milkir.WasmValidationContext,
  optimize_calls : Bool,
  expand_checked_leaves : Bool,
  scalar_budget : Ref[Int32],
  verify_ir : Bool,
  private_table~ : (Int32) -> Bool,
) -> Bool raise @milkir.VerifyError {
  // Validate the original call sites before any rewriting can merge or remove them.
  let scalar_templates : Map[Int32, ScalarLeaf] = Map([])
  let checked_templates : Map[Int32, (@milkir.Function, Int32)] = Map([])
  let seen : Set[Int32] = Set([])
  let mut has_constructor = false
  let has_environment = function.params is [(_, I64), ..]
  for block in function.blocks {
    for id in function.block_instruction_ids(block) {
      let inst = function.instruction_at(id)
      guard inst.opcode is Ext(ext, _) else { continue }
      let op = @wasm_milkir.decode(ext)
      if op is Some(StructNew(_)) {
        has_constructor = true
      }
      guard op is Some(WasmCall(index)) &&
        !seen.contains(index) &&
        callees.get(index) is Some(callee) else {
        continue
      }
      seen.insert(index)
      let checked_candidate = has_environment &&
        (
          inst.args.length() == 3 ||
          (expand_checked_leaves && optimize_calls && inst.args.length() == 1)
        ) &&
        callee.results.is_empty() &&
        context.admits_function_body(index, callee)
      if !optimize_calls && !checked_candidate {
        continue
      }
      if verify_ir {
        callee.verify()
      }
      if optimize_calls &&
        scalar_leaf(
          index,
          callee,
          has_environment,
          context,
          expand_checked_leaves,
          private_table~,
          verify_ir~,
        )
        is Some(leaf) {
        scalar_templates[index] = leaf
      } else if checked_candidate {
        let cost = checked_leaf_cost(
          callee,
          conditional_store=inst.args.length() == 1,
        )
        if cost >= 0 {
          if verify_ir {
            @wasm_milkir.verify_function_with_context(callee, context)
          }
          checked_templates[index] = (callee, cost)
        }
      }
    }
  }
  let fresh_sites : Set[Int32] = Set([])
  let fresh = has_constructor &&
    optimize_calls &&
    has_environment &&
    inline_fresh_closures(
      function, callees, context, scalar_templates, fresh_sites, expand_checked_leaves,
      verify_ir,
    )
  let guarded = optimize_calls &&
    inline_guarded_reference_calls(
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
  let mut scalar = !scalar_templates.is_empty() &&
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
      scalar = true
    }
  }
  let checked = !checked_templates.is_empty() &&
    inline_checked_leaf_calls(
      function, checked_templates, expand_checked_leaves,
    )
  if (fresh || guarded || checked) && verify_ir {
    @wasm_milkir.verify_function_with_context(function, context)
  }
  fresh || guarded || cfg_changed || scalar || checked
}
