///|
/// Slot size for the legacy/wide adapter, matching `GcSlot` in gc_heap.h.
/// Typed Store layouts use compact field widths instead. V128 occupies both
/// words; legacy scalar values occupy the low word and clear the high word.
const GC_SLOT_BYTES : Int32 = 16

///|
/// Embedding-owned identities required by WebAssembly semantic lowering.
///
/// Symbolic callees are resolved after emission. An instance-local embedding
/// can supply a mutable target slot for calls whose destination may change.
struct Environment {
  mutable_callee : ((Int32) -> Bool)?
  function_table_field : @native_types.EnvironmentField
  indirect_targets : IndirectTargetLayout?
  gc_heap_field : @native_types.EnvironmentField?
  ordinary_view_publication : Bool
  inline_heap : InlineHeapLayout?
  direct_struct_allocations : Bool
  direct_struct_sites : Map[Int32, Bool]
  offset_refs : (OffsetRefLayout, InlineHeapLayout)?
  heap_cast_pages : Int32?
  struct_views : StructViewLayout?
  array_views : ArrayViewLayout?
  mut array_projection_budget : Int32
  mut projection_budget : Int32
  projection_sites : InlineProjectionSites?
  checked_struct_sites : Map[Int32, Bool]
  debit_bound_counter : Bool
  exclusive_poll_controls : Bool
  safepoint_poll_layout : SafepointPollLayout?
  poll_budget_offset : Int32?
  gc_array_regions : Bool
  prepared_arrays : Bool
  expand_structs : Bool
  function_symbol : (Int32) -> @native_types.CodeSymbol
  memory_base_field : (Int32) -> @native_types.EnvironmentField
  global_cell_field : ((Int32) -> @native_types.EnvironmentField)?
  runtime_symbol : (@wasm_milkir.WasmRuntimeHelper) -> @native_types.ExternalSymbol
}

///|
/// Mutable callees use the current instance's native target table.
/// An explicit heap field selects the word-sized explicit-heap helper ABI.
/// It is mutable: each access must observe changes made by host callbacks.
/// Helpers resolve the actual object layout once. Omitting the heap field
/// retains the original helper ABI.
///
/// `gc_array_regions` is the compatibility spelling of the native memory-SSA
/// opt-in. It expands checked GC operations before generic optimization and
/// independently verifies every physical borrow across the final CFG.
/// `prepared_arrays` opts an embedding into the non-collecting try-array
/// helper ABI. Existing providers keep the collecting allocation ABI by default.
/// `ordinary_view_publication` promises that checked view helpers publish
/// only in ordinary mode and the mode cannot change while a view exists.
/// The allocation fault gate does not govern reads under that contract.
/// `exclusive_poll_controls` additionally promises that callback bindings and
/// countdown storage cannot change during guest-only code except at its polls.
/// Reentry/suspension expires that permission. The native seam can then create
/// independently budget-verified loop regions; other embeddings keep full polls.
/// `safepoint_poll_layout` supplies the controls-chain offsets for countdown polls.
/// With neither layout, each poll calls the embedding's CancelPoll helper.
/// When supplied, `poll_budget_offset` takes precedence and binds a nullable pointer to the current activation's
/// callback-free countdown. A null pointer always selects the runtime poll.
pub fn Environment::Environment(
  function_symbol : (Int32) -> @native_types.CodeSymbol,
  memory_base_field : (Int32) -> @native_types.EnvironmentField,
  function_table_field : @native_types.EnvironmentField,
  _table_base_field : (Int32) -> @native_types.EnvironmentField,
  _table_size_field : (Int32) -> @native_types.EnvironmentField,
  runtime_symbol : (@wasm_milkir.WasmRuntimeHelper) -> @native_types.ExternalSymbol,
  mutable_callee~ : ((Int32) -> Bool)? = None,
  indirect_targets~ : IndirectTargetLayout? = None,
  gc_heap_field~ : @native_types.EnvironmentField? = None,
  gc_array_regions~ : Bool = false,
  debit_bound_counter~ : Bool = false,
  exclusive_poll_controls~ : Bool = false,
  safepoint_poll_layout~ : SafepointPollLayout? = None,
  poll_budget_offset~ : Int32? = None,
  prepared_arrays~ : Bool = false,
  inline_heap~ : InlineHeapLayout? = None,
  offset_refs~ : OffsetRefLayout? = None,
  heap_cast_pages~ : Int32? = None,
  struct_views~ : StructViewLayout? = None,
  array_views~ : ArrayViewLayout? = None,
  ordinary_view_publication~ : Bool = false,
  global_cell_field~ : ((Int32) -> @native_types.EnvironmentField)? = None,
) -> Environment {
  {
    mutable_callee,
    function_table_field,
    indirect_targets,
    function_symbol,
    memory_base_field,
    global_cell_field,
    runtime_symbol,
    gc_heap_field,
    gc_array_regions,
    ordinary_view_publication,
    debit_bound_counter,
    exclusive_poll_controls,
    safepoint_poll_layout,
    poll_budget_offset,
    prepared_arrays,
    projection_budget: 8,
    projection_sites: None,
    checked_struct_sites: Map([]),
    expand_structs: true,
    inline_heap,
    direct_struct_allocations: true,
    direct_struct_sites: Map([]),
    // Projection needs the heap ABI even when allocation inlining is
    // disabled for this function by the allocation expansion budget.
    offset_refs: match (offset_refs, inline_heap) {
      (Some(offsets), Some(heap)) => Some((offsets, heap))
      _ => None
    },
    heap_cast_pages,
    struct_views,
    array_views,
    array_projection_budget: 8,
  }
}

///|
fn direct_call_contract(
  context : @adapter.InstructionContext,
  function_index : Int32,
  environment : Environment,
  result_types : Array[@native_types.ValueType],
  noncollecting~ : Bool = false,
  read_only~ : Bool = false,
) -> (@native_types.NativeCall, Array[@lowering.Value]) {
  let parameter_types : Array[@native_types.ValueType] = [
    Ptr64,
    ..context.operand_types(),
  ]
  let operands = context.environment()
  let target : @native_types.Callee = if environment.mutable_callee
    is Some(is_mutable) &&
    is_mutable(function_index) {
    let base = heap_load(
      context,
      operands[0],
      @layout.NativeLayoutField::NovaTargets.offset(),
      Ptr64,
    )
    operands.insert(0, heap_load(context, base, function_index * 8, Ptr64))
    Indirect
  } else {
    Internal((environment.function_symbol)(function_index))
  }
  operands.append(context.operands())
  (
    NativeCall(
      target,
      Signature(parameter_types, result_types),
      Internal,
      if noncollecting {
        CallBehavior(
          if read_only {
            Read
          } else {
            ReadWrite
          },
          may_trap=true,
          may_unwind=true,
          gc_safepoint=false,
          cancellation_safepoint=false,
        )
      } else {
        @native_types.CallBehavior::conservative()
      },
    ),
    operands,
  )
}

///|
fn lower_direct_call(
  context : @adapter.InstructionContext,
  function_index : Int32,
  environment : Environment,
  noncollecting~ : Bool,
  read_only~ : Bool,
) -> Unit {
  let (call, operands) = direct_call_contract(
    context,
    function_index,
    environment,
    context.result_types(),
    noncollecting~,
    read_only~,
  )
  context.finish_call(call, operands)
}

///|
fn lower_direct_tail_call(
  context : @adapter.InstructionContext,
  function_index : Int32,
  environment : Environment,
) -> Unit {
  let (call, operands) = direct_call_contract(
    context,
    function_index,
    environment,
    context.function_result_types(),
  )
  context.tail_call(call, operands)
}

///|
fn untag_callable_reference(
  context : @adapter.InstructionContext,
  reference : @lowering.Value,
  environment : Environment,
) -> @lowering.Value {
  let address = context.emit(GcRefAddress, [reference], [Ptr64])[0]
  let bits = context.emit(Convert(Bitcast(Ptr64, I64)), [address], [I64])[0]
  context.emit_call_without_roots(
    NativeCall(
      External((environment.runtime_symbol)(FuncRefCallTarget)),
      Signature([Ptr64, I64], [Ptr64]),
      Platform,
      CallBehavior(
        Read,
        may_trap=true,
        may_unwind=false,
        gc_safepoint=false,
        cancellation_safepoint=false,
      ),
    ),
    [context.environment()[0], bits],
    [Ptr64],
  )[0]
}

///|
fn indirect_reference_call_contract(
  context : @adapter.InstructionContext,
  result_types : Array[@native_types.ValueType],
  environment : Environment,
) -> (@native_types.NativeCall, Array[@lowering.Value]) {
  let source_operands = context.operands()
  let source_types = context.operand_types()
  let parameter_types : Array[@native_types.ValueType] = [Ptr64]
  for index in 1..<source_types.length() {
    parameter_types.push(source_types[index])
  }
  let operands : Array[@lowering.Value] = [
    untag_callable_reference(context, source_operands[0], environment),
  ]
  operands.append(context.environment())
  for index in 1..<source_operands.length() {
    operands.push(source_operands[index])
  }
  (
    NativeCall(
      Indirect,
      Signature(parameter_types, result_types),
      Internal,
      @native_types.CallBehavior::conservative(),
    ),
    operands,
  )
}

///|
fn lower_call_ref(
  context : @adapter.InstructionContext,
  environment : Environment,
) -> Unit {
  let (call, operands) = indirect_reference_call_contract(
    context,
    context.result_types(),
    environment,
  )
  context.finish_call(call, operands)
}

///|
fn lower_tail_call_ref(
  context : @adapter.InstructionContext,
  environment : Environment,
) -> Unit {
  let (call, operands) = indirect_reference_call_contract(
    context,
    context.function_result_types(),
    environment,
  )
  context.tail_call(call, operands)
}

///|
fn lower_i31_new(context : @adapter.InstructionContext) -> Unit {
  let source = context.operands()[0]
  let extended = context.emit(Convert(I64ExtendI32(Unsigned)), [source], [I64])[0]
  let shifted = context.emit(IntShiftImmediate(ShiftLeft, 1), [extended], [I64])[0]
  let tagged = context.emit(IntBinaryImmediate(Or, 1UL), [shifted], [I64])[0]
  context.finish_operation(GcRefFromBits, [tagged])
}

///|
fn lower_i31_get(context : @adapter.InstructionContext, signed : Bool) -> Unit {
  let source = context.operands()[0]
  let address = context.emit(GcRefAddress, [source], [Ptr64])[0]
  let bits = context.emit(Convert(Bitcast(Ptr64, I64)), [address], [I64])[0]
  let trap_block = context.create_block([])
  let decode_block = context.create_block([])
  context.branch_int_compare_immediate(
    Equal,
    bits,
    0UL,
    trap_block,
    [],
    decode_block,
    [],
  )
  context.switch_to_block(trap_block)
  context.set_trap_terminator(NullReference)
  context.switch_to_block(decode_block)
  let decoded = context.emit(IntShiftImmediate(UnsignedShiftRight, 1), [bits], [
      I64,
    ])[0]
  let truncated = context.emit(Convert(I32WrapI64), [decoded], [I32])[0]
  let result = if signed {
    let shifted = context.emit(IntShiftImmediate(ShiftLeft, 1), [truncated], [
        I32,
      ])[0]
    context.emit(IntShiftImmediate(SignedShiftRight, 1), [shifted], [I32])[0]
  } else {
    context.emit(IntBinaryImmediate(And, 0x7FFFFFFFUL), [truncated], [I32])[0]
  }
  context.forward_results([result])
}

///|
fn lower_get_function_reference(
  context : @adapter.InstructionContext,
  function_index : Int32,
  environment : Environment,
) -> Unit {
  let bits = context.emit_call_without_roots(
      NativeCall(
        External((environment.runtime_symbol)(FunctionReference)),
        Signature([Ptr64, I32], [I64]),
        Platform,
        CallBehavior(
          Read,
          may_trap=false,
          may_unwind=false,
          gc_safepoint=false,
          cancellation_safepoint=false,
        ),
      ),
      [context.environment()[0], i32_immediate(context, function_index)],
      [I64],
    )[0]
  context.finish_operation(GcRefFromBits, [bits])
}

///|
fn lower_indirect_call(
  context : @adapter.InstructionContext,
  type_index : Int32,
  table_index : Int32,
  environment : Environment,
  tail : Bool,
) -> Unit {
  let source_index = context.operands()[0]
  let index = if context.operand_types()[0] == I32 {
    context.emit_value(Convert(I64ExtendI32(Unsigned)), [source_index], I64)
  } else {
    source_index
  }
  let function_pointer = match environment.indirect_targets {
    Some(layout) if table_index == 0 =>
      exact_table_target(context, environment, layout, index, type_index)
    _ =>
      resolve_table_target(context, environment, index, type_index, table_index)
  }
  let source_operands = context.operands()
  let source_types = context.operand_types()
  let parameter_types : Array[@native_types.ValueType] = [Ptr64]
  let call_operands : Array[@lowering.Value] = [
    function_pointer,
    ..context.environment(),
  ]
  for index in 1..<source_operands.length() {
    parameter_types.push(source_types[index])
    call_operands.push(source_operands[index])
  }
  let result_types = if tail {
    context.function_result_types()
  } else {
    context.result_types()
  }
  let call = @native_types.NativeCall(
    Indirect,
    Signature(parameter_types, result_types),
    Internal,
    @native_types.CallBehavior::conservative(),
  )
  if tail {
    context.tail_call(call, call_operands)
  } else {
    context.finish_call(call, call_operands)
  }
}

///|
fn finish_runtime_call(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  operands : Array[@lowering.Value],
  parameter_types : Array[@native_types.ValueType],
  behavior : @native_types.CallBehavior,
) -> Unit {
  let helper = explicit_heap_helper(
    context, environment, helper, operands, parameter_types,
  )
  context.finish_call_without_roots(
    NativeCall(
      External((environment.runtime_symbol)(helper)),
      Signature(parameter_types, context.result_types()),
      Platform,
      behavior,
    ),
    operands,
  )
}

///|
fn i32_immediate(
  context : @adapter.InstructionContext,
  value : Int32,
) -> @lowering.Value {
  context.emit_value(I32Const(value.reinterpret_as_uint()), [], I32)
}

///|
fn bool_immediate(
  context : @adapter.InstructionContext,
  value : Bool,
) -> @lowering.Value {
  i32_immediate(context, if value { 1 } else { 0 })
}

///|
fn lower_ref_test(
  context : @adapter.InstructionContext,
  environment : Environment,
  type_index : Int32,
  nullable : Bool,
) -> Unit {
  let operands = context.environment()
  operands.append(context.operands())
  operands.push(i32_immediate(context, type_index))
  operands.push(bool_immediate(context, nullable))
  finish_runtime_call(
    context,
    environment,
    GcRefTest,
    operands,
    [Ptr64, GcRef64, I32, I32],
    CallBehavior(
      Read,
      may_trap=false,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
    ),
  )
}

///|
fn lower_ref_cast(
  context : @adapter.InstructionContext,
  environment : Environment,
  type_index : Int32,
  nullable : Bool,
) -> Unit {
  context.forward_results([
    emit_ref_cast(context, environment, type_index, nullable),
  ])
}

///|
fn emit_ref_cast(
  context : @adapter.InstructionContext,
  environment : Environment,
  type_index : Int32,
  nullable : Bool,
) -> @lowering.Value {
  context.emit_call_without_roots(
    NativeCall(
      External((environment.runtime_symbol)(GcRefCast)),
      Signature([Ptr64, GcRef64, I32, I32], [GcRef64]),
      Platform,
      CallBehavior(
        Read,
        may_trap=true,
        may_unwind=false,
        gc_safepoint=false,
        cancellation_safepoint=false,
      ),
    ),
    [
      context.environment()[0],
      context.operands()[0],
      i32_immediate(context, type_index),
      bool_immediate(context, nullable),
    ],
    [GcRef64],
  )[0]
}

///|
fn lower_array_len(
  context : @adapter.InstructionContext,
  environment : Environment,
) -> Unit {
  finish_runtime_call(
    context,
    environment,
    GcArrayLen,
    context.operands(),
    [GcRef64],
    CallBehavior(
      Read,
      may_trap=true,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
    ),
  )
}

///|
fn is_runtime_word_type(ty : @native_types.ValueType) -> Bool {
  ty != V128
}

///|
fn encode_runtime_word(
  context : @adapter.InstructionContext,
  value : @lowering.Value,
  ty : @native_types.ValueType,
) -> @lowering.Value {
  match ty {
    I32 => context.emit(Convert(I64ExtendI32(Unsigned)), [value], [I64])[0]
    I64 => value
    F32 => {
      let bits = context.emit(Convert(Bitcast(F32, I32)), [value], [I32])[0]
      context.emit(Convert(I64ExtendI32(Unsigned)), [bits], [I64])[0]
    }
    F64 => context.emit(Convert(Bitcast(F64, I64)), [value], [I64])[0]
    Ptr64 => context.emit(Convert(Bitcast(Ptr64, I64)), [value], [I64])[0]
    GcRef64 => {
      let address = context.emit(GcRefAddress, [value], [Ptr64])[0]
      context.emit(Convert(Bitcast(Ptr64, I64)), [address], [I64])[0]
    }
    V128 => abort("v128 is not a 64-bit runtime word")
  }
}

///|
fn finish_runtime_word(
  context : @adapter.InstructionContext,
  word : @lowering.Value,
) -> Unit {
  match context.result_types()[0] {
    I32 => context.finish_operation(Convert(I32WrapI64), [word])
    I64 => context.forward_results([word])
    F32 => {
      let bits = context.emit(Convert(I32WrapI64), [word], [I32])[0]
      context.finish_operation(Convert(Bitcast(I32, F32)), [bits])
    }
    F64 => context.finish_operation(Convert(Bitcast(I64, F64)), [word])
    Ptr64 => context.finish_operation(Convert(Bitcast(I64, Ptr64)), [word])
    GcRef64 => context.finish_operation(GcRefFromBits, [word])
    V128 => abort("v128 is not a 64-bit runtime word")
  }
}

///|
/// Call a runtime helper that returns nothing, without ending the operation.
///
/// The v128 paths need this: the helper moves the vector through scratch
/// memory, so the lowering has to keep going afterwards to load or store it.
fn emit_runtime_void_call(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  operands : Array[@lowering.Value],
  parameter_types : Array[@native_types.ValueType],
  memory : @native_types.MemoryEffect,
) -> Unit {
  context.emit_call_without_roots(
    NativeCall(
      External((environment.runtime_symbol)(helper)),
      Signature(parameter_types, []),
      Platform,
      CallBehavior(
        memory,
        may_trap=true,
        may_unwind=false,
        gc_safepoint=false,
        cancellation_safepoint=false,
      ),
    ),
    operands,
    [],
  )
  |> ignore
}

///|
fn emit_runtime_word_call(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  operands : Array[@lowering.Value],
  parameter_types : Array[@native_types.ValueType],
  memory : @native_types.MemoryEffect,
) -> @lowering.Value {
  let helper = explicit_heap_helper(
    context, environment, helper, operands, parameter_types,
  )
  context.emit_call_without_roots(
    NativeCall(
      External((environment.runtime_symbol)(helper)),
      Signature(parameter_types, [I64]),
      Platform,
      CallBehavior(
        memory,
        may_trap=true,
        may_unwind=false,
        gc_safepoint=false,
        cancellation_safepoint=false,
      ),
    ),
    operands,
    [I64],
  )[0]
}

///|
fn lower_aggregate_get(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  type_index : Int32,
  field_index : Int32?,
) -> String? {
  let source_operands = context.operands()
  let operands : Array[@lowering.Value] = [source_operands[0]]
  let parameter_types : Array[@native_types.ValueType] = [GcRef64, I32, I32]
  operands.push(i32_immediate(context, type_index))
  if field_index is Some(index) {
    operands.push(i32_immediate(context, index))
  } else {
    operands.push(source_operands[1])
  }
  if context.result_types()[0] is V128 {
    // The helper writes the vector into scratch rather than returning it.
    let scratch = emit_slot_scratch(context)
    operands.push(scratch)
    parameter_types.push(Ptr64)
    emit_runtime_void_call(
      context,
      environment,
      v128_helper(helper),
      operands,
      parameter_types,
      Read,
    )
    context.forward_results([load_v128(context, scratch)])
    return None
  }
  let word = emit_runtime_word_call(
    context,
    environment,
    helper,
    operands,
    parameter_types,
    Read,
  )
  finish_runtime_word(context, word)
  None
}

///|
/// V128 helper matching a word-sized GC helper.
fn v128_helper(
  helper : @wasm_milkir.WasmRuntimeHelper,
) -> @wasm_milkir.WasmRuntimeHelper {
  match helper {
    GcStructGet => GcStructGetV128
    GcStructSet => GcStructSetV128
    GcArrayGet => GcArrayGetV128
    GcArraySet => GcArraySetV128
    _ => helper
  }
}

///|
fn finish_packed_runtime_word(
  context : @adapter.InstructionContext,
  word : @lowering.Value,
  byte_width : Int32,
  signed : Bool,
) -> Unit {
  let narrowed = context.emit(Convert(I32WrapI64), [word], [I32])[0]
  if signed {
    let width : @native_types.AccessWidth = if byte_width == 1 {
      W8
    } else {
      W16
    }
    context.finish_operation(Convert(SignExtend(I32, width)), [narrowed])
  } else {
    let mask = context.emit(
        I32Const(if byte_width == 1 { 0xFFU } else { 0xFFFFU }),
        [],
        [I32],
      )[0]
    context.finish_operation(IntBinary(And), [narrowed, mask])
  }
}

///|
fn lower_packed_aggregate_get(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  type_index : Int32,
  field_index : Int32?,
  byte_width : Int32,
  signed : Bool,
) -> Unit {
  let source_operands = context.operands()
  let operands : Array[@lowering.Value] = [source_operands[0]]
  let parameter_types : Array[@native_types.ValueType] = [GcRef64, I32, I32]
  operands.push(i32_immediate(context, type_index))
  if field_index is Some(index) {
    operands.push(i32_immediate(context, index))
  } else {
    operands.push(source_operands[1])
  }
  let word = emit_runtime_word_call(
    context,
    environment,
    helper,
    operands,
    parameter_types,
    Read,
  )
  finish_packed_runtime_word(context, word, byte_width, signed)
}

///|
fn lower_aggregate_set(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  type_index : Int32,
  field_index : Int32?,
) -> String? {
  let source_operands = context.operands()
  let source_types = context.operand_types()
  let value_index = source_operands.length() - 1
  let is_vector = source_types[value_index] is V128
  // A vector goes through scratch memory; everything else is one word.
  let value = if is_vector {
    emit_v128_to_scratch(context, source_operands[value_index])
  } else {
    encode_runtime_word(
      context,
      source_operands[value_index],
      source_types[value_index],
    )
  }
  let operands : Array[@lowering.Value] = [source_operands[0]]
  let parameter_types : Array[@native_types.ValueType] = [GcRef64, I32]
  operands.push(i32_immediate(context, type_index))
  if field_index is Some(index) {
    operands.push(i32_immediate(context, index))
    parameter_types.push(I32)
  } else {
    operands.push(source_operands[1])
    parameter_types.push(I32)
  }
  operands.push(value)
  parameter_types.push(if is_vector { Ptr64 } else { I64 })
  finish_runtime_call(
    context,
    environment,
    if is_vector {
      v128_helper(helper)
    } else {
      helper
    },
    operands,
    parameter_types,
    CallBehavior(
      ReadWrite,
      may_trap=true,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
    ),
  )
  None
}

///|
fn lower_array_fill(
  context : @adapter.InstructionContext,
  environment : Environment,
) -> String? {
  let source_operands = context.operands()
  let source_types = context.operand_types()
  let is_vector = source_types[2] is V128
  let value = if is_vector {
    emit_v128_to_scratch(context, source_operands[2])
  } else {
    encode_runtime_word(context, source_operands[2], source_types[2])
  }
  finish_runtime_call(
    context,
    environment,
    if is_vector {
      GcArrayFillV128
    } else {
      GcArrayFill
    },
    [source_operands[0], source_operands[1], value, source_operands[3]],
    [GcRef64, I32, if is_vector { Ptr64 } else { I64 }, I32],
    CallBehavior(
      ReadWrite,
      may_trap=true,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
    ),
  )
  None
}

///|
fn lower_array_copy(
  context : @adapter.InstructionContext,
  environment : Environment,
) -> Unit {
  finish_runtime_call(
    context,
    environment,
    GcArrayCopy,
    context.operands(),
    [GcRef64, I32, GcRef64, I32, I32],
    CallBehavior(
      ReadWrite,
      may_trap=true,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
    ),
  )
}

///|
fn emit_gc_allocation(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  operands : Array[@lowering.Value],
  parameter_types : Array[@native_types.ValueType],
) -> @lowering.Value {
  context.emit_call(
    NativeCall(
      External((environment.runtime_symbol)(helper)),
      Signature(parameter_types, [I64]),
      Platform,
      CallBehavior(
        ReadWrite,
        may_trap=true,
        may_unwind=false,
        gc_safepoint=true,
        cancellation_safepoint=false,
      ),
    ),
    operands,
    [I64],
  )[0]
}

///|
fn lower_array_new(
  context : @adapter.InstructionContext,
  environment : Environment,
  type_index : Int32,
  use_default : Bool,
) -> String? {
  let source_operands = context.operands()
  let source_types = context.operand_types()
  let is_vector = !use_default && source_types[0] is V128
  let initial = if use_default {
    context.emit(I64Const(0UL), [], [I64])[0]
  } else if is_vector {
    emit_v128_to_scratch(context, source_operands[0])
  } else {
    encode_runtime_word(context, source_operands[0], source_types[0])
  }
  let length = if use_default { source_operands[0] } else { source_operands[1] }
  let operands = context.environment()
  operands.push(i32_immediate(context, type_index))
  operands.push(length)
  operands.push(initial)
  let parameter_types : Array[@native_types.ValueType] = [
    Ptr64,
    I32,
    I32,
    if is_vector {
      Ptr64
    } else {
      I64
    },
  ]
  if !environment.prepared_arrays {
    let word = emit_gc_allocation(
      context,
      environment,
      if is_vector {
        GcAllocArrayWideSlow
      } else {
        GcAllocArraySlow
      },
      operands,
      parameter_types,
    )
    finish_runtime_word(context, word)
    return None
  }
  let slow = context.create_block([])
  let join = context.create_block([I64])
  let fast = context.emit_call_without_roots(
      NativeCall(
        External(
          (environment.runtime_symbol)(
            if is_vector {
              GcTryArrayWide
            } else {
              GcTryArray
            },
          ),
        ),
        Signature(parameter_types, [I64]),
        Platform,
        CallBehavior(
          ReadWrite,
          may_trap=false,
          may_unwind=false,
          gc_safepoint=false,
          cancellation_safepoint=false,
        ),
      ),
      operands,
      [I64],
    )[0]
  context.branch(
    context.emit(IntCompareImmediate(NotEqual, 0UL), [fast], [I32])[0],
    join,
    [fast],
    slow,
    [],
  )
  context.switch_to_block(slow)
  let fallback = emit_gc_allocation(
    context,
    environment,
    if is_vector {
      GcAllocArrayWideSlow
    } else {
      GcAllocArraySlow
    },
    operands,
    parameter_types,
  )
  context.jump(join, [fallback])
  context.switch_to_block(join)
  let word = context.block_parameters(join)[0]
  finish_runtime_word(context, word)
  None
}

///|
fn lower_struct_new_default(
  context : @adapter.InstructionContext,
  environment : Environment,
  type_index : Int32,
) -> Unit {
  let operands = context.environment()
  operands.push(i32_immediate(context, type_index))
  operands.push(context.emit(NullPtr, [], [Ptr64])[0])
  operands.push(i32_immediate(context, 0))
  let word = emit_gc_allocation(
    context,
    environment,
    GcAllocStructSlow,
    operands,
    [Ptr64, I32, Ptr64, I32],
  )
  finish_runtime_word(context, word)
}

///|
fn lower_array_segment_new(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  type_index : Int32,
  segment_index : Int32,
) -> Unit {
  let operands = context.environment()
  operands.push(i32_immediate(context, type_index))
  operands.push(i32_immediate(context, segment_index))
  operands.append(context.operands())
  let word = emit_gc_allocation(context, environment, helper, operands, [
    Ptr64,
    I32,
    I32,
    I32,
    I32,
  ])
  finish_runtime_word(context, word)
}

///|
fn lower_array_segment_init(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  type_index : Int32,
  segment_index : Int32,
) -> Unit {
  let operands = context.environment()
  operands.push(i32_immediate(context, type_index))
  operands.push(i32_immediate(context, segment_index))
  operands.append(context.operands())
  finish_runtime_call(
    context,
    environment,
    helper,
    operands,
    [Ptr64, I32, I32, GcRef64, I32, I32, I32],
    CallBehavior(
      ReadWrite,
      may_trap=true,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
    ),
  )
}

///|
/// Reserve a 16-byte stack slot for one `GcSlot`.
///
/// A v128 is wider than the int64 runtime word every other value crosses the
/// GC ABI as, so vectors are passed and returned by address instead. That
/// keeps calls to plain word arguments and needs no 128-bit return
/// convention, which neither target's call lowering has.
fn emit_slot_scratch(context : @adapter.InstructionContext) -> @lowering.Value {
  let object = context.create_stack_object(GC_SLOT_BYTES, GC_SLOT_BYTES)
  context.emit(StackAddress(object), [], [Ptr64])[0]
}

///|
/// Store a v128 into a scratch slot and hand back the slot's address.
fn emit_v128_to_scratch(
  context : @adapter.InstructionContext,
  value : @lowering.Value,
) -> @lowering.Value {
  let address = emit_slot_scratch(context)
  store_v128(context, address, 0, value)
  address
}

///|
fn store_v128(
  context : @adapter.InstructionContext,
  address : @lowering.Value,
  offset : Int32,
  value : @lowering.Value,
) -> Unit {
  context.emit(
    Store(StoreSpec(W128, V128, offset.to_uint64(), Little, None)),
    [address, value],
    [],
  )
  |> ignore
}

///|
fn load_v128(
  context : @adapter.InstructionContext,
  address : @lowering.Value,
) -> @lowering.Value {
  context.emit(Load(LoadSpec(W128, None, V128, 0UL, Little, None)), [address], [
    V128,
  ])[0]
}

///|
/// Build a buffer of `GcSlot`s, so v128 members keep their upper half.
///
/// `emit_runtime_word_buffer` below packs one word per value and is what the
/// non-v128 paths use; this matches the C `GcSlot` layout instead.
fn emit_slot_buffer(
  context : @adapter.InstructionContext,
  values : Array[@lowering.Value],
  types : Array[@native_types.ValueType],
) -> @lowering.Value {
  if values.is_empty() {
    return context.emit(NullPtr, [], [Ptr64])[0]
  }
  let object = context.create_stack_object(
    values.length() * GC_SLOT_BYTES,
    GC_SLOT_BYTES,
  )
  let address = context.emit(StackAddress(object), [], [Ptr64])[0]
  for index, value in values {
    let base = index * GC_SLOT_BYTES
    if types[index] is V128 {
      store_v128(context, address, base, value)
    } else {
      // The high word stays zero, which is what a non-v128 slot must hold.
      let word = encode_runtime_word(context, value, types[index])
      context.emit(
        Store(StoreSpec(W64, I64, base.to_uint64(), Little, None)),
        [address, word],
        [],
      )
      |> ignore
      let zero = context.emit(I64Const(0UL), [], [I64])[0]
      context.emit(
        Store(StoreSpec(W64, I64, (base + 8).to_uint64(), Little, None)),
        [address, zero],
        [],
      )
      |> ignore
    }
  }
  address
}

///|
/// Pack values into a flat word buffer, spending two words on a v128.
///
/// Unlike `emit_slot_buffer` this does not pad every entry to a slot, because
/// the exception payload is indexed by word: the catch side walks the tag's
/// declared types and advances by two only where the tag says v128. Both
/// sides derive the layout from that one signature.
fn emit_payload_word_buffer(
  context : @adapter.InstructionContext,
  values : Array[@lowering.Value],
  types : Array[@native_types.ValueType],
) -> (@lowering.Value, Int32) {
  let mut words = 0
  for ty in types {
    words += if ty is V128 { 2 } else { 1 }
  }
  if words == 0 {
    return (context.emit(NullPtr, [], [Ptr64])[0], 0)
  }
  let object = context.create_stack_object(words * 8, 16)
  let address = context.emit(StackAddress(object), [], [Ptr64])[0]
  fn store_word(offset : Int32, word : @lowering.Value) {
    context.emit(
      Store(StoreSpec(W64, I64, offset.to_uint64(), Little, None)),
      [address, word],
      [],
    )
    |> ignore
  }

  let mut offset = 0
  for index, value in values {
    if types[index] is V128 {
      // Split into lanes rather than storing 16 bytes, so the buffer stays a
      // run of words and needs no alignment the caller has not promised.
      store_word(
        offset,
        context.emit(Vector(ExtractLane(I64x2, 0, None)), [value], [I64])[0],
      )
      store_word(
        offset + 8,
        context.emit(Vector(ExtractLane(I64x2, 1, None)), [value], [I64])[0],
      )
      offset += 16
    } else {
      store_word(offset, encode_runtime_word(context, value, types[index]))
      offset += 8
    }
  }
  (address, words)
}

///|
fn emit_runtime_word_buffer(
  context : @adapter.InstructionContext,
  values : Array[@lowering.Value],
  types : Array[@native_types.ValueType],
) -> @lowering.Value {
  if values.is_empty() {
    return context.emit(NullPtr, [], [Ptr64])[0]
  }
  let object = context.create_stack_object(values.length() * 8, 16)
  let address = context.emit(StackAddress(object), [], [Ptr64])[0]
  for index, value in values {
    let word = encode_runtime_word(context, value, types[index])
    context.emit(
      Store(StoreSpec(W64, I64, (index * 8).to_uint64(), Little, None)),
      [address, word],
      [],
    )
    |> ignore
  }
  address
}

///|
fn emit_fixed_allocation(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  type_index : Int32,
  fields~ : (Array[@lowering.Value], Array[@native_types.ValueType])? = None,
) -> @lowering.Value {
  let (values, types) = fields.unwrap_or_else(() => {
    (context.operands(), context.operand_types())
  })
  let mut has_vector = false
  for ty in types {
    if ty is V128 {
      has_vector = true
    }
  }
  // With a vector member the buffer has to be GcSlot-shaped, and the helper
  // that reads it has to agree; without one, the packed word buffer is both
  // smaller and what the existing fast paths already expect.
  let buffer = if has_vector {
    emit_slot_buffer(context, values, types)
  } else {
    emit_runtime_word_buffer(context, values, types)
  }
  let operands = context.environment()
  operands.push(i32_immediate(context, type_index))
  operands.push(buffer)
  operands.push(i32_immediate(context, values.length()))
  let word = emit_gc_allocation(
    context,
    environment,
    if has_vector {
      wide_allocation_helper(helper)
    } else {
      helper
    },
    operands,
    [Ptr64, I32, Ptr64, I32],
  )
  word
}

///|
fn lower_fixed_allocation(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  type_index : Int32,
) -> String? {
  finish_runtime_word(
    context,
    emit_fixed_allocation(context, environment, helper, type_index),
  )
  None
}

///|
/// GcSlot-shaped allocator matching a word-buffer allocator.
fn wide_allocation_helper(
  helper : @wasm_milkir.WasmRuntimeHelper,
) -> @wasm_milkir.WasmRuntimeHelper {
  match helper {
    GcAllocStructSlow => GcAllocStructWideSlow
    GcAllocArrayFromValuesSlow => GcAllocArrayFromSlotsSlow
    _ => helper
  }
}

///|
fn lower_spill_locals(
  context : @adapter.InstructionContext,
  environment : Environment,
) -> String? {
  let types = context.operand_types()
  for ty in types {
    if !is_runtime_word_type(ty) {
      // Spilled locals arrive already split into words -- the frontend's
      // `local_to_spill_words` gives a v128 two of them -- so a vector here
      // means that split was skipped, not that vectors cannot be spilled.
      return Some("spilled locals must reach the ABI already split into words")
    }
  }
  let values = context.operands()
  // Preserve restoration words separately from the precise GC root words.
  // Scalar spill values can have exactly the same bits as a reference.
  let words = values.copy()
  let word_types = types.copy()
  for index, ty in types {
    words.push(
      if ty == GcRef64 {
        values[index]
      } else {
        context.emit(I64Const(0UL), [], [I64])[0]
      },
    )
    word_types.push(if ty == GcRef64 { GcRef64 } else { I64 })
  }
  let buffer = emit_runtime_word_buffer(context, words, word_types)
  let operands = context.environment()
  operands.push(buffer)
  operands.push(i32_immediate(context, values.length()))
  finish_runtime_call(
    context,
    environment,
    ExceptionSpillLocals,
    operands,
    [Ptr64, Ptr64, I32],
    CallBehavior(
      ReadWrite,
      may_trap=false,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
    ),
  )
  None
}

///|
fn finish_noreturn_runtime_call(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  operands : Array[@lowering.Value],
  parameter_types : Array[@native_types.ValueType],
) -> Unit {
  context.noreturn_call(
    NativeCall(
      External((environment.runtime_symbol)(helper)),
      Signature(parameter_types, []),
      Platform,
      CallBehavior(
        ReadWrite,
        may_trap=true,
        may_unwind=false,
        gc_safepoint=false,
        cancellation_safepoint=false,
      ),
    ),
    operands,
  )
}

///|
fn lower_throw(
  context : @adapter.InstructionContext,
  environment : Environment,
  tag_index : Int32,
) -> String? {
  let types = context.operand_types()
  let values = context.operands()
  let operands = context.environment()
  operands.push(i32_immediate(context, tag_index))
  if values.is_empty() {
    finish_noreturn_runtime_call(
      context,
      environment,
      ExceptionThrowTag,
      operands,
      [Ptr64, I32],
    )
  } else {
    // `count` is the number of words, which is what the runtime copies and
    // what the catch side indexes; it exceeds the value count when the tag
    // carries a v128.
    let (buffer, words) = emit_payload_word_buffer(context, values, types)
    operands.push(buffer)
    operands.push(i32_immediate(context, words))
    finish_noreturn_runtime_call(
      context,
      environment,
      ExceptionThrow,
      operands,
      [Ptr64, I32, Ptr64, I32],
    )
  }
  None
}

///|
fn lower_throw_ref(
  context : @adapter.InstructionContext,
  environment : Environment,
) -> Unit {
  let operands = context.environment()
  operands.append(context.operands())
  finish_noreturn_runtime_call(
    context,
    environment,
    ExceptionThrowRef,
    operands,
    [Ptr64, GcRef64],
  )
}

///|
fn lower_delegate(
  context : @adapter.InstructionContext,
  environment : Environment,
  depth : Int32,
) -> Unit {
  let operands = context.environment()
  operands.push(i32_immediate(context, depth))
  finish_noreturn_runtime_call(
    context,
    environment,
    ExceptionDelegate,
    operands,
    [Ptr64, I32],
  )
}

///|
fn lower_exception_query(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  immediate : Int32?,
) -> Unit {
  let operands = context.environment()
  let parameter_types : Array[@native_types.ValueType] = [Ptr64]
  if immediate is Some(value) {
    operands.push(
      context.emit(I32Const(value.reinterpret_as_uint()), [], [I32])[0],
    )
    parameter_types.push(I32)
  }
  finish_runtime_call(
    context,
    environment,
    helper,
    operands,
    parameter_types,
    CallBehavior(
      Read,
      may_trap=false,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
    ),
  )
}

///|
fn lower_try_table_end(
  context : @adapter.InstructionContext,
  environment : Environment,
  handler_id : Int32,
) -> Unit {
  let operands = context.environment()
  operands.push(
    context.emit(I32Const(handler_id.reinterpret_as_uint()), [], [I32])[0],
  )
  finish_runtime_call(
    context,
    environment,
    ExceptionTryEnd,
    operands,
    [Ptr64, I32],
    CallBehavior(
      ReadWrite,
      may_trap=false,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
    ),
  )
}

///|
fn lower_try_table_begin(
  context : @adapter.InstructionContext,
  environment : Environment,
  handler_id : Int32,
) -> Unit {
  let operands = context.environment()
  operands.push(i32_immediate(context, handler_id))
  let buffer = context.emit_call_without_roots(
      NativeCall(
        External((environment.runtime_symbol)(ExceptionTryBegin)),
        Signature([Ptr64, I32], [Ptr64]),
        Platform,
        CallBehavior(
          ReadWrite,
          may_trap=true,
          may_unwind=false,
          gc_safepoint=false,
          cancellation_safepoint=false,
        ),
      ),
      operands,
      [Ptr64],
    )[0]
  finish_runtime_call(
    context,
    environment,
    ExceptionSigsetjmp,
    [buffer, i32_immediate(context, 0)],
    [Ptr64, I32],
    CallBehavior(
      ReadWrite,
      may_trap=false,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
      returns_twice=true,
    ),
  )
}

///|
fn lower_extension(
  context : @adapter.InstructionContext,
  extension : @milkir.ExtOp,
  environment : Environment,
  validation_context : @wasm_milkir.WasmValidationContext,
) -> String? {
  if decode_projection(extension) is Some(projection) {
    if environment.gc_heap_field is None {
      return Some("GC projection requires an explicit heap environment")
    }
    return lower_projection(
      context, environment, projection, validation_context,
    )
  }
  let opcode = match @wasm_milkir.decode(extension) {
    Some(opcode) => opcode
    None => return Some("Wasm extension changed after successful validation")
  }
  match opcode {
    SafepointPoll => {
      lower_safepoint_poll(context, environment)
      None
    }
    GetFuncRef(function_index) => {
      lower_get_function_reference(context, function_index, environment)
      None
    }
    ExecutableFuncRefEq(index) => {
      let reference = context.operands()[0]
      // Keep the original executable-target check, including null, Store owner
      // resolution and the missing-backend trap, before admitting an inline.
      let entry = untag_callable_reference(context, reference, environment)
      // A stable Store handle may be rebound even when this instance also
      // compiled the function. Only its own callable entry admits this body.
      let table = context.emit_value(
        EnvironmentField(environment.function_table_field, Mutable),
        context.environment(),
        Ptr64,
      )
      let local_entry = context.emit_value(
        Load(LoadSpec(W64, None, I64, index.to_uint64() << 3, Little, None)),
        [table],
        I64,
      )
      let entry_bits = context.emit_value(
        Convert(Bitcast(Ptr64, I64)),
        [entry],
        I64,
      )
      let same_entry = context.emit_value(
        IntCompare(Equal),
        [entry_bits, local_entry],
        I32,
      )
      let address = context.emit(GcRefAddress, [reference], [Ptr64])[0]
      let bits = context.emit(Convert(Bitcast(Ptr64, I64)), [address], [I64])[0]
      let address = context.emit(GcRefAddress, [context.operands()[1]], [Ptr64])[0]
      let expected = context.emit(Convert(Bitcast(Ptr64, I64)), [address], [I64])[0]
      let same_ref = context.emit_value(
        IntCompare(Equal),
        [bits, expected],
        I32,
      )
      context.finish_operation(IntBinary(And), [same_ref, same_entry])
      None
    }
    WasmCall(function_index) => {
      lower_direct_call(
        context,
        function_index,
        environment,
        noncollecting=validation_context.function_is_noncollecting(
          function_index,
        ),
        read_only=validation_context.function_is_readonly(function_index),
      )
      None
    }
    WasmCallIndirect(type_index, table_index) => {
      lower_indirect_call(context, type_index, table_index, environment, false)
      None
    }
    ReturnCallIndirect(type_index, table_index) => {
      lower_indirect_call(context, type_index, table_index, environment, true)
      None
    }
    ReturnCall(function_index) => {
      lower_direct_tail_call(context, function_index, environment)
      None
    }
    CallRef(_) => {
      lower_call_ref(context, environment)
      None
    }
    ReturnCallRef(_) => {
      lower_tail_call_ref(context, environment)
      None
    }
    I31New => {
      lower_i31_new(context)
      None
    }
    I31GetS => {
      lower_i31_get(context, true)
      None
    }
    I31GetU => {
      lower_i31_get(context, false)
      None
    }
    AnyConvertExtern | ExternConvertAny => {
      context.forward_results(context.operands())
      None
    }
    RefEq => {
      if environment.offset_refs is Some(_) {
        let left = canonical_reference_bits(context, context.operands()[0])
        let right = canonical_reference_bits(context, context.operands()[1])
        context.finish_operation(IntCompare(Equal), [left, right])
      } else {
        context.finish_operation(ReferenceCompare(Equal), context.operands())
      }
      None
    }
    RefTest(type_index, nullable) => {
      lower_ref_test(context, environment, type_index, nullable)
      None
    }
    RefCast(type_index, nullable) => {
      if type_index >= 0 &&
        type_index <= 0x1FFFFFFF &&
        environment.inline_heap is Some(heap_layout) &&
        environment.struct_views is Some(view_layout) &&
        environment.gc_heap_field is Some(heap_field) &&
        environment.heap_cast_pages is Some(pages_offset) {
        inline_exact_heap_cast(
          context,
          environment,
          heap_field,
          heap_layout,
          view_layout,
          pages_offset,
          context.operands()[0],
          type_index,
          nullable,
        )
      } else {
        lower_ref_cast(context, environment, type_index, nullable)
      }
      None
    }
    ArrayLen => {
      lower_array_len(context, environment)
      None
    }
    StructGet(type_index, field_index) =>
      lower_aggregate_get(
        context,
        environment,
        GcStructGet,
        type_index,
        Some(field_index),
      )
    StructGetS(type_index, field_index, byte_width) => {
      lower_packed_aggregate_get(
        context,
        environment,
        GcStructGet,
        type_index,
        Some(field_index),
        byte_width,
        true,
      )
      None
    }
    StructGetU(type_index, field_index, byte_width) => {
      lower_packed_aggregate_get(
        context,
        environment,
        GcStructGet,
        type_index,
        Some(field_index),
        byte_width,
        false,
      )
      None
    }
    StructSet(type_index, field_index) =>
      lower_aggregate_set(
        context,
        environment,
        GcStructSet,
        type_index,
        Some(field_index),
      )
    ArrayGet(type_index) =>
      lower_aggregate_get(context, environment, GcArrayGet, type_index, None)
    ArrayGetS(type_index, byte_width) => {
      lower_packed_aggregate_get(
        context,
        environment,
        GcArrayGet,
        type_index,
        None,
        byte_width,
        true,
      )
      None
    }
    ArrayGetU(type_index, byte_width) => {
      lower_packed_aggregate_get(
        context,
        environment,
        GcArrayGet,
        type_index,
        None,
        byte_width,
        false,
      )
      None
    }
    ArraySet(type_index) =>
      lower_aggregate_set(context, environment, GcArraySet, type_index, None)
    ArrayFill(_) => lower_array_fill(context, environment)
    ArrayCopy(_, _) => {
      lower_array_copy(context, environment)
      None
    }
    ArrayNew(type_index) =>
      lower_array_new(context, environment, type_index, false)
    ArrayNewDefault(type_index) =>
      lower_array_new(context, environment, type_index, true)
    StructNewDefault(type_index) => {
      if lower_fast_struct(
          context, environment, validation_context, type_index, true,
        ) {
        return None
      }
      lower_struct_new_default(context, environment, type_index)
      None
    }
    StructNew(type_index) => {
      if lower_fast_struct(
          context, environment, validation_context, type_index, false,
        ) {
        return None
      }
      lower_fixed_allocation(
        context,
        environment,
        GcAllocStructSlow,
        type_index,
      )
    }
    ArrayNewFixed(type_index, _) =>
      lower_fixed_allocation(
        context,
        environment,
        GcAllocArrayFromValuesSlow,
        type_index,
      )
    ArrayNewData(type_index, data_index) => {
      lower_array_segment_new(
        context,
        environment,
        GcArrayNewData,
        type_index,
        data_index,
      )
      None
    }
    ArrayNewElem(type_index, element_index) => {
      lower_array_segment_new(
        context,
        environment,
        GcArrayNewElem,
        type_index,
        element_index,
      )
      None
    }
    ArrayInitData(type_index, data_index) => {
      lower_array_segment_init(
        context,
        environment,
        GcArrayInitData,
        type_index,
        data_index,
      )
      None
    }
    ArrayInitElem(type_index, element_index) => {
      lower_array_segment_init(
        context,
        environment,
        GcArrayInitElem,
        type_index,
        element_index,
      )
      None
    }
    SpillLocalsForThrow(_) => lower_spill_locals(context, environment)
    Throw(tag_index) => lower_throw(context, environment, tag_index)
    ThrowRef => {
      lower_throw_ref(context, environment)
      None
    }
    Delegate(depth) => {
      lower_delegate(context, environment, depth)
      None
    }
    TryTableBegin(handler_id) => {
      lower_try_table_begin(context, environment, handler_id)
      None
    }
    TryTableEnd(handler_id) => {
      lower_try_table_end(context, environment, handler_id)
      None
    }
    ContNew(index) => {
      lower_cont_new(context, environment, index)
      None
    }
    ContBind(input, _) => {
      lower_cont_bind(context, environment, input)
      None
    }
    ContSuspend(tag) => {
      lower_cont_effect(context, environment, tag, false)
      None
    }
    ContSwitch(_, tag) => {
      lower_cont_effect(context, environment, tag, true)
      None
    }
    ContResume(_, inputs, handlers, exception_tag) => {
      lower_cont_resume(context, environment, inputs, handlers, exception_tag)
      None
    }
    GetExceptionRef => {
      finish_runtime_call(
        context,
        environment,
        ExceptionGetRef,
        context.environment(),
        [Ptr64],
        CallBehavior(
          ReadWrite,
          may_trap=true,
          may_unwind=false,
          gc_safepoint=false,
          cancellation_safepoint=false,
        ),
      )
      None
    }
    GetExceptionTag => {
      lower_exception_query(context, environment, ExceptionGetTag, None)
      None
    }
    GetExceptionValue(index) => {
      lower_exception_query(
        context,
        environment,
        ExceptionGetValue,
        Some(index),
      )
      None
    }
    GetExceptionValueCount => {
      lower_exception_query(context, environment, ExceptionGetValueCount, None)
      None
    }
    GetSpilledLocal(index) => {
      lower_exception_query(
        context,
        environment,
        ExceptionGetSpilledLocal,
        Some(index),
      )
      None
    }
  }
}

///|
/// Stream a WebAssembly MilkIR function into one target selector, verifying it
/// by default.
/// MilkIR parameter zero is the explicit embedding execution environment; its
/// legacy `i64` carrier is exposed to the native target as `ptr64`.
///
/// `verify_input=false` is reserved for compiler-owned IR that has already
/// crossed a checked boundary. Public callers should keep the default.
pub fn lower_to_sink(
  function : @milkir.Function,
  validation_context : @wasm_milkir.WasmValidationContext,
  environment : Environment,
  sink : @lowering.TargetSink,
  call_abi? : @lowering.CallAbiElaboration,
  verify_input~ : Bool = true,
  on_event~ : (@milkir_native.NativeLowerEvent) -> Unit = fn(_) { () },
) -> Unit raise @milkir_native.NativeLowerError {
  let features = if environment.gc_array_regions &&
    environment.gc_heap_field is Some(_) {
    prepare_memory_for_lowering(
      function,
      validation_context,
      verify_input~,
      on_event~,
      split_array_payload=environment.offset_refs is Some(_),
    ) catch {
      error =>
        raise @milkir_native.NativeLowerError::invalid_milkir(error.to_string())
    }
  } else {
    { heap: true, polls: false, }
  }
  let poll_cache = if features.polls &&
    environment.exclusive_poll_controls &&
    (
      environment.poll_budget_offset is Some(_) ||
      (
        environment.safepoint_poll_layout is Some(layout) &&
        layout.budget_offset >= 0
      )
    ) {
    prepare_poll_cache(
      function,
      prefer_bound_counter=environment.debit_bound_counter,
    ) catch {
      error =>
        raise @milkir_native.NativeLowerError::invalid_milkir(error.to_string())
    }
  } else {
    None
  }
  defer (if poll_cache is Some(edit) { (edit.restore)() })
  // A loop with its own SSA countdown can defer publication. Keep that
  // convention throughout the function so it cannot leave a stale register.
  let environment = if poll_cache is Some(_) && environment.debit_bound_counter {
    { ..environment, debit_bound_counter: false, }
  } else {
    environment
  }
  let cached_polls = match poll_cache {
    Some(edit) => edit.operations
    None => Map([])
  }
  let environment = if features.heap &&
    (
      environment.inline_heap is Some(_) ||
      environment.prepared_arrays ||
      environment.gc_heap_field is Some(_)
    ) {
    let (structs, arrays, shared_structs) = allocation_expansion_limits(
      function, validation_context,
    )
    let struct_views = structs && environment.struct_views is Some(_)
    let projection_sites = if struct_views ||
      (arrays && environment.array_views is Some(_)) ||
      environment.offset_refs is Some(_) {
      Some(
        inline_projection_sites(
          function,
          reserve_struct=struct_views,
          reuse_only=environment.offset_refs is Some(_),
        ),
      )
    } else {
      None
    }
    {
      ..environment,
      projection_budget: if !structs {
        0
      } else if projection_sites is Some({ reserved_struct: Some(_), .. }) {
        7
      } else {
        8
      },
      array_projection_budget: if arrays {
        8
      } else {
        0
      },
      projection_sites,
      expand_structs: shared_structs,
      direct_struct_allocations: structs,
      direct_struct_sites: if structs || environment.inline_heap is None {
        Map([])
      } else {
        hot_struct_expansion_sites(function, validation_context)
      },
      prepared_arrays: environment.prepared_arrays &&
      environment.gc_heap_field is Some(_) &&
      arrays,
    }
  } else {
    environment
  }
  let admission = if features.heap &&
    environment.inline_heap is Some(_) &&
    environment.offset_refs is Some(_) {
    let sites = if environment.direct_struct_allocations {
      let sites : Map[Int32, Bool] = Map([])
      for block in function.blocks {
        for id in function.block_instruction_ids(block) {
          if @wasm_milkir.decode_opcode(
              function.instruction_by_id(id).unwrap().opcode,
            )
            is Some(StructNew(_) | StructNewDefault(_)) {
            sites[id] = true
          }
        }
      }
      sites
    } else {
      environment.direct_struct_sites
    }
    prepare_allocation_admission(function, validation_context, sites) catch {
      error =>
        raise @milkir_native.NativeLowerError::invalid_milkir(error.to_string())
    }
  } else {
    None
  }
  defer (if admission is Some(edit) { (edit.restore)() })
  let admitted = match admission {
    Some(edit) => edit.operations
    None => Map([])
  }
  fn validate(view : @milkir.ExtensionInstView) -> String? {
    if !admitted.is_empty() &&
      decode_allocation_admission(view.op) is Some(operation) {
      let valid = match operation {
        Acquire(_) =>
          view.operand_types.is_empty() && view.result_types is [Ptr]
        New(type_, default_) => {
          guard validation_context.struct_fields(type_) is Some(fields) else {
            return Some("invalid allocation admission type")
          }
          let count = if default_ { 0 } else { fields.length() }
          view.result_types is [Ref] &&
          view.operand_types.length() == count + 1 &&
          view.operand_types[count] == Ptr &&
          (if default_ {
            fields.all(field => field.defaultable)
          } else {
            let mut valid = true
            for index, field in fields {
              let type_ = match field.storage {
                Packed8 | Packed16 => @milkir.Type::I32
                Value(type_) => type_
              }
              valid = valid && view.operand_types[index] == type_
            }
            valid
          })
        }
      }
      return if valid {
        None
      } else {
        Some("invalid allocation admission signature")
      }
    }
    if !cached_polls.is_empty() && decode_cached_poll(view.op) is Some(poll) {
      if (match poll {
          Step(true) =>
            view.operand_types.is_empty() && view.result_types is [I32]
          Step(false) =>
            view.operand_types is [I32] && view.result_types is [I32]
          Publish => view.operand_types is [I32] && view.result_types.is_empty()
        }) {
        return None
      }
      return Some("invalid cached poll signature")
    }
    validate_memory_extension(view, validation_context, function.results)
  }
  let environment = if features.heap &&
    environment.gc_array_regions &&
    environment.offset_refs is Some(_) &&
    environment.ordinary_view_publication {
    {
      ..environment,
      checked_struct_sites: checked_struct_projection_sites(function),
    }
  } else {
    environment
  }
  let cast_views = if features.heap {
    adjacent_cast_views(function, environment)
  } else {
    Map([])
  }
  let pending_view : Ref[(Int32, @lowering.Value)?] = Ref(None)
  fn lower(
    context : @adapter.InstructionContext,
    extension : @milkir.ExtOp,
  ) -> String? {
    if decode_allocation_admission(extension) is Some(operation) {
      if admitted.get(context.instruction_id()) != Some(operation) {
        return Some("unverified allocation admission")
      }
      match operation {
        Acquire(type_) =>
          lower_struct_admission(
            context, environment, validation_context, type_,
          )
        New(type_, default_) =>
          if !lower_fast_struct(
              context,
              environment,
              validation_context,
              type_,
              default_,
              admission=Some(context.operands().last().unwrap()),
            ) {
            return Some("admitted allocation lost its complete layout")
          }
      }
      return None
    }
    if decode_cached_poll(extension) is Some(poll) {
      if cached_polls.get(context.instruction_id()) != Some(poll) {
        return Some(
          "cached poll was not produced by the verified loop transformation",
        )
      }
      lower_cached_poll(context, poll, environment)
      return None
    }
    if pending_view.val is Some((projection, view)) {
      pending_view.val = None
      guard context.instruction_id() == projection &&
        decode_projection(extension) is Some(StructData(type_index)) &&
        struct_view_shape(validation_context, type_index)
        is Some((shape, fields)) else {
        return Some(
          "checked cast view was not consumed by its adjacent projection",
        )
      }
      lower_cast_view_use(context, environment, type_index, shape, fields, view)
      return None
    }
    if cast_views.get(context.instruction_id()) is Some(projection) &&
      @wasm_milkir.decode(extension) is Some(RefCast(type_index, false)) &&
      struct_view_shape(validation_context, type_index) is Some((shape, fields)) {
      let view = lower_cast_with_view(
        context, environment, type_index, shape, fields,
      )
      pending_view.val = Some((projection, view))
      return None
    }
    lower_extension(context, extension, environment, validation_context)
  }
  fn validate_global(data : @milkir.GlobalValueData) -> String? {
    validation_context.validate_global_value(data)
  }
  fn resolve_context_field(
    field : @milkir.ContextField,
  ) -> @native_types.EnvironmentField? {
    match @wasm_milkir.decode_memory_base_context_field(field) {
      Some(memory_index) => Some((environment.memory_base_field)(memory_index))
      None =>
        match
          (
            @wasm_milkir.decode_global_cell_context_field(field),
            environment.global_cell_field,
          ) {
          (Some(global_index), Some(resolve)) => Some(resolve(global_index))
          _ => None
        }
    }
  }
  @milkir_native.lower_dialect_to_sink(
    function,
    @wasm_milkir.WASM_DIALECT,
    validate,
    validate_global,
    [(0, Ptr64)],
    lower,
    resolve_context_field,
    sink,
    call_abi?,
    verify_input=verify_input ||
      !cached_polls.is_empty() ||
      !admitted.is_empty(),
    root_free_extension=op => {
      decode_cached_poll(op) is Some(Publish) ||
      decode_allocation_admission(op) is Some(Acquire(_)) ||
      (
        @wasm_milkir.decode(op) is Some(WasmCall(index)) &&
        validation_context.function_is_noncollecting(index)
      )
    },
    prefer_scoped_root_site=op => {
      decode_cached_poll(op) is Some(Step(_)) ||
      @wasm_milkir.decode(op) is Some(SafepointPoll) ||
      (op.effects is Some(effects) && !effects.invalidates_addresses)
    },
    on_event~,
  )
}

///|
fn explicit_heap_helper(
  context : @adapter.InstructionContext,
  environment : Environment,
  helper : @wasm_milkir.WasmRuntimeHelper,
  operands : Array[@lowering.Value],
  parameter_types : Array[@native_types.ValueType],
) -> @wasm_milkir.WasmRuntimeHelper {
  let field = match environment.gc_heap_field {
    Some(field) => field
    None => return helper
  }
  let next : @wasm_milkir.WasmRuntimeHelper = match helper {
    GcStructGet => GcStructGetHeap
    GcStructSet => GcStructSetHeap
    GcArrayGet => GcArrayGetHeap
    GcArraySet => GcArraySetHeap
    GcArrayLen => GcArrayLenHeap
    _ => return helper
  }
  let heap = context.emit(
      EnvironmentField(field, Mutable),
      context.environment(),
      [Ptr64],
    )[0]
  let reference = operands[0]
  if helper is GcArrayLen {
    operands.push(reference)
    parameter_types.push(GcRef64)
  }
  operands[0] = heap
  operands[1] = reference
  parameter_types[0] = Ptr64
  parameter_types[1] = GcRef64
  next
}
