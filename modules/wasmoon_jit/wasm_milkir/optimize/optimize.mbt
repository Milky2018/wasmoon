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
/// Verify semantic Wasm before inlining and private-field promotion. Native
/// checked memory lowering and its general GVN/LICM run at the native seam;
/// there are no independent GC read/loop caches here.
pub fn optimize_with_level(
  function : @milkir.Function,
  context : @wasm_milkir.WasmValidationContext,
  level : @generic.OptLevel,
  expand_checked_leaves~ : Bool = false,
  scalar_callees~ : Map[Int32, @milkir.Function] = Map([]),
) -> Bool raise @milkir.VerifyError {
  @wasm_milkir.verify_function_with_context(function, context)
  let optimize_calls = level is (O2 | O3)
  let guarded_changed = optimize_calls &&
    inline_guarded_reference_calls(function, scalar_callees, context)
  let scalar_changed = optimize_calls &&
    inline_leaf_calls(function, scalar_callees, context, expand_checked_leaves)
  let checked_changed = (expand_checked_leaves || optimize_calls) &&
    inline_checked_leaf_calls(
      function, scalar_callees, context, expand_checked_leaves,
    )
  if guarded_changed || checked_changed {
    @wasm_milkir.verify_function_with_context(function, context)
  }
  let generic_result = @generic.optimize_with_level(function, level)
  // These passes need a struct allocation, a field read, or a guarded
  // reference call. Scalar functions need none of their loop analyses.
  if !optimize_calls ||
    !function.blocks.any(block => {
      function
      .block_instruction_ids(block)
      .any(id => {
        @wasm_milkir.decode_opcode(
          function.instruction_by_id(id).unwrap().opcode,
        )
        is Some(StructNew(_) | StructGet(_, _) | ExecutableFuncRefEq)
      })
    }) {
    return guarded_changed ||
      scalar_changed ||
      checked_changed ||
      generic_result.changed
  }
  let local_changed = promote_local_structs(function)
  if local_changed {
    @wasm_milkir.verify_function_with_context(function, context)
    // Resolve the new field SSA before recognizing constructor-carried loops.
    @generic.optimize_with_level(function, O1) |> ignore
  }
  let reference_changed = specialize_reference_loops(function, context)
  let constructor_changed = forward_constructor_fields(function, context)
  let exposed_local_changed = if reference_changed || constructor_changed {
    promote_local_structs(function)
  } else {
    false
  }
  let loop_changed = forward_loop_fields(function)
  if reference_changed ||
    constructor_changed ||
    local_changed ||
    exposed_local_changed ||
    loop_changed {
    @wasm_milkir.verify_function_with_context(function, context)
    @generic.optimize_with_level(function, level) |> ignore
  }
  guarded_changed ||
  scalar_changed ||
  checked_changed ||
  generic_result.changed ||
  reference_changed ||
  constructor_changed ||
  local_changed ||
  exposed_local_changed ||
  loop_changed
}
