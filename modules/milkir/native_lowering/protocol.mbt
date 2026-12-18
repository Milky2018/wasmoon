///|
/// Opaque handles used only while one MilkIR function is streamed into a
/// target selector. They do not own an SSA graph.
#derive(Debug, Eq, Hash)
#valtype
pub(all) struct Value {
  id : Int32
}

///|
#derive(Debug, Eq, Hash)
#valtype
pub(all) struct Block {
  id : Int32
}

///|
#derive(Debug, Eq)
pub(all) struct InstructionMetadata {
  source : @native.SourceLocation?
  live_gc_roots : Array[Value]
  stack_map : @native.StackMapMetadata?
}

///|
pub fn InstructionMetadata::empty() -> InstructionMetadata {
  { source: None, live_gc_roots: [], stack_map: None, }
}

///|
pub fn InstructionMetadata::InstructionMetadata(
  source : @native.SourceLocation?,
  live_gc_roots : Array[Value],
  stack_map? : @native.StackMapMetadata,
) -> InstructionMetadata {
  { source, live_gc_roots: live_gc_roots.copy(), stack_map, }
}

///|
#derive(Debug, Eq)
pub(all) struct TerminatorMetadata {
  source : @native.SourceLocation?
  live_gc_roots : Array[Value]
}

///|
pub fn TerminatorMetadata::TerminatorMetadata(
  source : @native.SourceLocation?,
  live_gc_roots : Array[Value],
) -> TerminatorMetadata {
  { source, live_gc_roots: live_gc_roots.copy(), }
}

///|
#derive(Debug, Eq)
pub(all) struct SwitchCase {
  bits : UInt64
  target : Block
  arguments : Array[Value]
}

///|
#derive(Debug, Eq)
pub(all) enum Terminator {
  BranchBoundCounter(Value, Int32, Block, Block)
  Jump(Block, Array[Value])
  Branch(Value, Block, Array[Value], Block, Array[Value])
  BranchIntCompare(
    IntComparison,
    Value,
    Value,
    Block,
    Array[Value],
    Block,
    Array[Value],
  )
  BranchIntCompareImmediate(
    IntComparison,
    Value,
    UInt64,
    Block,
    Array[Value],
    Block,
    Array[Value],
  )
  BranchFloatCompare(
    FloatComparison,
    Value,
    Value,
    Block,
    Array[Value],
    Block,
    Array[Value],
  )
  BranchBitTest(Bool, Value, Value, Block, Array[Value], Block, Array[Value])
  BranchBitTestImmediate(
    Bool,
    Value,
    UInt64,
    Block,
    Array[Value],
    Block,
    Array[Value],
  )
  Switch(Value, Array[SwitchCase], Block, Array[Value])
  Return(Array[Value])
  TailCall(@native.NativeCall, Array[Value])
  NoReturnCall(@native.NativeCall, Array[Value])
  Trap(@native.TrapReason)
}

///|
pub(all) struct TargetSwitchCase {
  bits : UInt64
  target : Int32
  arguments : Array[Int32]
}

///|
pub(all) struct TargetTerminatorMetadata {
  source : @native.SourceLocation?
  live_gc_roots : Array[Int32]
}

///|
pub(all) enum TargetTerminator {
  BranchBoundCounter(Int32, Int32, Int32, Int32)
  Jump(Int32, Array[Int32])
  Branch(Int32, Int32, Array[Int32], Int32, Array[Int32])
  BranchIntCompare(
    IntComparison,
    Int32,
    Int32,
    Int32,
    Array[Int32],
    Int32,
    Array[Int32],
  )
  BranchIntCompareImmediate(
    IntComparison,
    Int32,
    UInt64,
    Int32,
    Array[Int32],
    Int32,
    Array[Int32],
  )
  BranchFloatCompare(
    FloatComparison,
    Int32,
    Int32,
    Int32,
    Array[Int32],
    Int32,
    Array[Int32],
  )
  BranchBitTest(Bool, Int32, Int32, Int32, Array[Int32], Int32, Array[Int32])
  BranchBitTestImmediate(
    Bool,
    Int32,
    UInt64,
    Int32,
    Array[Int32],
    Int32,
    Array[Int32],
  )
  Switch(Int32, Array[TargetSwitchCase], Int32, Array[Int32])
  Return(Array[Int32])
  TailCall(@native.NativeCall, Array[Int32])
  NoReturnCall(@native.NativeCall, Array[Int32])
  Trap(@native.TrapReason)
}

///|
/// Target-owned callbacks. Integer ids refer to target VCode values, blocks,
/// and stack-object requests; `DirectBuilder` is the only component that
/// exposes typed transient handles to legalization code.
struct TargetSink {
  borrows_emit_ids : Bool
  borrows_result_types : Bool
  supports_int_binary_immediate : (IntBinaryOp, @native.ValueType, UInt64) -> Bool
  supports_int_compare_immediate : (@native.ValueType, UInt64) -> Bool
  supports_bit_test_immediate : (@native.ValueType, UInt64) -> Bool
  supports_store_immediate : (@native.AccessWidth, UInt64) -> Bool
  supports_xor_rotate : Bool
  supports_multiply_accumulate : Bool
  supports_mul_low32 : Bool
  supports_bitfield_ops : Bool
  supports_shifted_add : Bool
  supports_shifted_add_immediate : Bool
  supports_unsigned_extend_add : Bool
  supports_indexed_memory : Bool
  supports_arbitrary_address_scale : Bool
  supports_i64_indexed_memory : Bool
  supports_wide_multiply : Bool
  supports_memory_pairs : Bool
  supports_and_not : Bool
  supports_int_neg : Bool
  supports_reference_compare_fusion : Bool
  supports_float_branch_compare : Bool
  supports_bit_test_branch : Bool
  supports_bit_test_select : Bool
  supports_vector_shift_immediate : Bool
  folds_unsigned_index_into_memory : Bool
  parameters : () -> Array[Int32]
  entry_block : () -> Int32
  create_block : (Array[@native.ValueType]) -> (Int32, Array[Int32])
  create_stack_object : (Int32, Int32) -> Int32
  switch_to_block : (Int32) -> Unit
  emit : (
    Int32,
    Operation,
    Array[Int32],
    Array[@native.ValueType],
    @native.SourceLocation?,
    Array[Int32],
    @native.StackMapMetadata?,
  ) -> Array[Int32]
  terminate : (Int32, TargetTerminator, TargetTerminatorMetadata) -> Unit
  finish : () -> Unit
}

///|
/// With `borrows_emit_ids`, the emit callback consumes operand and root IDs
/// synchronously. These arrays belong to the builder and are reused on its
/// next emit. By default each callback receives independent ID arrays.
/// A sink opting into `borrows_result_types` also consumes the result types
/// synchronously and must not mutate or retain them.
pub fn TargetSink::TargetSink(
  parameters : () -> Array[Int32],
  entry_block : () -> Int32,
  create_block : (Array[@native.ValueType]) -> (Int32, Array[Int32]),
  create_stack_object : (Int32, Int32) -> Int32,
  switch_to_block : (Int32) -> Unit,
  emit : (
    Int32,
    Operation,
    Array[Int32],
    Array[@native.ValueType],
    @native.SourceLocation?,
    Array[Int32],
    @native.StackMapMetadata?,
  ) -> Array[Int32],
  terminate : (Int32, TargetTerminator, TargetTerminatorMetadata) -> Unit,
  finish : () -> Unit,
  supports_xor_rotate~ : Bool = false,
  supports_multiply_accumulate~ : Bool = false,
  supports_mul_low32~ : Bool = false,
  supports_bitfield_ops~ : Bool = false,
  supports_shifted_add~ : Bool = false,
  supports_shifted_add_immediate~ : Bool = false,
  supports_unsigned_extend_add~ : Bool = false,
  supports_indexed_memory~ : Bool = false,
  supports_arbitrary_address_scale~ : Bool = false,
  supports_i64_indexed_memory~ : Bool = false,
  supports_wide_multiply~ : Bool = false,
  supports_memory_pairs~ : Bool = false,
  supports_and_not~ : Bool = false,
  supports_int_neg~ : Bool = false,
  supports_reference_compare_fusion~ : Bool = false,
  supports_float_branch_compare~ : Bool = false,
  supports_bit_test_branch~ : Bool = false,
  supports_bit_test_select~ : Bool = false,
  supports_vector_shift_immediate~ : Bool = false,
  borrows_emit_ids~ : Bool = false,
  borrows_result_types~ : Bool = false,
  folds_unsigned_index_into_memory~ : Bool = false,
  supports_store_immediate~ : (@native.AccessWidth, UInt64) -> Bool = fn(_, _) {
    false
  },
  supports_int_binary_immediate~ : (IntBinaryOp, @native.ValueType, UInt64) -> Bool = fn(
    _,
    _,
    _,
  ) {
    true
  },
  supports_int_compare_immediate~ : (@native.ValueType, UInt64) -> Bool = fn(
    _,
    _,
  ) {
    false
  },
  supports_bit_test_immediate? : (@native.ValueType, UInt64) -> Bool,
) -> TargetSink {
  let supports_bit_test_immediate = supports_bit_test_immediate.unwrap_or(fn(
    ty,
    bits,
  ) {
    supports_int_binary_immediate(And, ty, bits)
  })
  {
    borrows_emit_ids,
    borrows_result_types,
    supports_int_binary_immediate,
    supports_int_compare_immediate,
    supports_bit_test_immediate,
    supports_store_immediate,
    supports_xor_rotate,
    supports_multiply_accumulate,
    supports_mul_low32,
    supports_bitfield_ops,
    supports_shifted_add,
    supports_shifted_add_immediate,
    supports_unsigned_extend_add,
    supports_indexed_memory,
    supports_arbitrary_address_scale,
    supports_i64_indexed_memory,
    supports_wide_multiply,
    supports_memory_pairs,
    supports_and_not,
    supports_int_neg,
    supports_reference_compare_fusion,
    supports_float_branch_compare,
    supports_bit_test_branch,
    supports_bit_test_select,
    supports_vector_shift_immediate,
    folds_unsigned_index_into_memory,
    parameters,
    entry_block,
    create_block,
    create_stack_object,
    switch_to_block,
    emit,
    terminate,
    finish,
  }
}

///|
/// Whether XOR can consume a constant-rotated operand directly.
pub fn TargetSink::supports_xor_rotate(self : TargetSink) -> Bool {
  self.supports_xor_rotate
}

///|
pub fn TargetSink::supports_mul_low32(self : TargetSink) -> Bool {
  self.supports_mul_low32
}

///|
pub fn TargetSink::supports_multiply_accumulate(self : TargetSink) -> Bool {
  self.supports_multiply_accumulate
}

///|
pub fn TargetSink::supports_bitfield_ops(self : TargetSink) -> Bool {
  self.supports_bitfield_ops
}

///|
pub fn TargetSink::supports_shifted_add(self : TargetSink) -> Bool {
  self.supports_shifted_add
}

///|
pub fn TargetSink::supports_shifted_add_immediate(self : TargetSink) -> Bool {
  self.supports_shifted_add_immediate
}

///|
pub fn TargetSink::supports_unsigned_extend_add(self : TargetSink) -> Bool {
  self.supports_unsigned_extend_add
}

///|
pub fn TargetSink::supports_indexed_memory(self : TargetSink) -> Bool {
  self.supports_indexed_memory
}

///|
/// Whether the target computes both low and high halves of a widening integer
/// product in a single instruction.
pub fn TargetSink::supports_wide_multiply(self : TargetSink) -> Bool {
  self.supports_wide_multiply
}

///|
pub fn TargetSink::supports_memory_pairs(self : TargetSink) -> Bool {
  self.supports_memory_pairs
}

///|
/// Whether the target computes `a & ~b` in a single instruction (`andn`/`bic`).
pub fn TargetSink::supports_and_not(self : TargetSink) -> Bool {
  self.supports_and_not
}

///|
/// Whether an indexed memory operation consumes an unsigned 32-bit index
/// without materializing a separate extension and address addition.
pub fn TargetSink::folds_unsigned_index_into_memory(self : TargetSink) -> Bool {
  self.folds_unsigned_index_into_memory
}

///|
/// Whether a scalar comparison can consume this constant without materializing it.
pub fn TargetSink::supports_int_compare_immediate(
  self : TargetSink,
  ty : @native.ValueType,
  bits : UInt64,
) -> Bool {
  (self.supports_int_compare_immediate)(ty, bits)
}

///|
pub fn TargetSink::supports_store_immediate(
  self : TargetSink,
  width : @native.AccessWidth,
  bits : UInt64,
) -> Bool {
  (self.supports_store_immediate)(width, bits)
}

///|
pub fn TargetSink::supports_arbitrary_address_scale(self : TargetSink) -> Bool {
  self.supports_arbitrary_address_scale
}

///|
pub fn TargetSink::supports_i64_indexed_memory(self : TargetSink) -> Bool {
  self.supports_i64_indexed_memory
}

///|
pub fn TargetSink::supports_int_neg(self : TargetSink) -> Bool {
  self.supports_int_neg
}

///|
pub fn TargetSink::supports_reference_compare_fusion(self : TargetSink) -> Bool {
  self.supports_reference_compare_fusion
}

///|
pub fn TargetSink::supports_float_branch_compare(self : TargetSink) -> Bool {
  self.supports_float_branch_compare
}

///|
pub fn TargetSink::supports_bit_test_branch(self : TargetSink) -> Bool {
  self.supports_bit_test_branch
}

///|
pub fn TargetSink::supports_bit_test_select(self : TargetSink) -> Bool {
  self.supports_bit_test_select
}

///|
pub fn TargetSink::supports_bit_test_immediate(
  self : TargetSink,
  ty : @native.ValueType,
  bits : UInt64,
) -> Bool {
  (self.supports_bit_test_immediate)(ty, bits)
}

///|
pub fn TargetSink::supports_vector_shift_immediate(self : TargetSink) -> Bool {
  self.supports_vector_shift_immediate
}

///|
/// Streaming construction state. It tracks handle types and one pending
/// terminator, but never stores instructions, uses, CFG edges, or SSA
/// definitions.
struct DirectBuilder {
  sink : TargetSink
  parameter_values : Array[Value]
  value_types : Array[@native.ValueType]
  integer_constants : Array[Int64?]
  operand_ids : Array[Int32]
  root_ids : Array[Int32]
  scalar_result_types : Array[@native.ValueType]
  target_values : Array[Int32]
  block_parameters : Array[Array[Value]]
  target_blocks : Array[Int32]
  stack_objects : Array[@native.StackObject]
  call_abi : CallAbiElaboration?
  root_scope_capacity : Int32
  mut root_scope_object : @native.StackObject?
  mut scoped_frame_objects : (
    @native.StackObject,
    @native.StackObject,
    @native.StackObject,
  )?
  mut function_body_entry : Block
  mut function_root_frame : (Value, Value, Value, Value, Int32)?
  function_root_slots : Map[Int32, Int32]
  mut function_root_masks : Array[UInt64]?
  mut next_stack_map_id : Int32
  error : Ref[String?]
  mut current_block : Block
  mut pending_terminator : (TargetTerminator, TerminatorMetadata)?
}

///|
fn DirectBuilder::wrap_target_value(
  self : DirectBuilder,
  target_value : Int32,
  ty : @native.ValueType,
) -> Value {
  let value : Value = { id: self.value_types.length(), }
  self.value_types.push(ty)
  self.integer_constants.push(None)
  self.target_values.push(target_value)
  value
}

///|
pub fn DirectBuilder::new(
  parameter_types : Array[@native.ValueType],
  sink : TargetSink,
  call_abi? : CallAbiElaboration,
  root_scope_capacity~ : Int32 = 0,
) -> DirectBuilder {
  let builder = {
    sink,
    parameter_values: [],
    value_types: [],
    integer_constants: [],
    operand_ids: [],
    root_ids: [],
    scalar_result_types: [],
    target_values: [],
    block_parameters: [[]],
    target_blocks: [],
    stack_objects: [],
    call_abi,
    root_scope_capacity,
    root_scope_object: None,
    scoped_frame_objects: None,
    function_body_entry: { id: 0, },
    function_root_frame: None,
    function_root_slots: Map([]),
    function_root_masks: None,
    next_stack_map_id: 0,
    error: Ref(None),
    current_block: { id: (sink.entry_block)(), },
    pending_terminator: None,
  }
  let target_parameters = (sink.parameters)()
  if target_parameters.length() != parameter_types.length() {
    abort("native lowering target returned the wrong parameter count")
  }
  for index, ty in parameter_types {
    builder.parameter_values.push(
      builder.wrap_target_value(target_parameters[index], ty),
    )
  }
  builder.target_blocks.push(builder.current_block.id)
  builder.current_block = { id: 0, }
  builder
}

///|
/// Reserve one precise shadow frame before binding source entry edges. With
/// an inline link protocol, `entry_block` then names the body after its prologue.
/// Slots are filled where SSA values are defined; only liveness mask words
/// change at safepoints.
pub fn DirectBuilder::begin_function_roots(
  self : DirectBuilder,
  capacity : Int32,
) -> Unit {
  guard capacity > 0 &&
    self.call_abi is Some(abi) &&
    abi.function_frame is Some(frame) else {
    return
  }
  if self.function_root_frame is Some(_) {
    self.record_error("function root frame was already entered")
    return
  }
  guard self.parameter_values.get(frame.environment_parameter)
    is Some(environment) &&
    self.value_type(environment) == Some(Ptr64) else {
    self.record_error(
      "function root frame requires an execution environment parameter",
    )
    return
  }
  let header = self.create_stack_object(32, 16)
  let roots = self.create_stack_object(capacity * 8, 16)
  let mask = self.create_stack_object((capacity + 63) / 64 * 8, 8)
  let header_address = self.emit_raw(
      StackAddress(header),
      [],
      [Ptr64],
      InstructionMetadata::empty(),
    )[0]
  let roots_address = self.emit_raw(
      StackAddress(roots),
      [],
      [Ptr64],
      InstructionMetadata::empty(),
    )[0]
  let mask_address = self.emit_raw(
      StackAddress(mask),
      [],
      [Ptr64],
      InstructionMetadata::empty(),
    )[0]
  self.function_root_frame = Some(
    (environment, header_address, roots_address, mask_address, capacity),
  )
  // Initialize every mask word before publishing the frame. Source lowering
  // binds the body returned by entry_block after this optional prologue.
  self.update_function_roots([])
  self.publish_root_frame(
    environment, header_address, roots_address, mask_address, capacity, frame,
  )
  if frame.inline_layout is Some(_) {
    self.function_body_entry = self.current_block
  }
}

///|
pub fn DirectBuilder::define_function_root(
  self : DirectBuilder,
  value : Value,
) -> Unit {
  guard self.function_root_frame is Some((_, _, roots, _, capacity)) else {
    return
  }
  // Different SSA copies may share this native handle. Publish at every
  // binding site: a store on one sibling path does not dominate another.
  let slot = self.function_root_slots
    .get(value.id)
    .unwrap_or(self.function_root_slots.length())
  if slot >= capacity || self.value_type(value) != Some(GcRef64) {
    self.record_error("function root definition exceeds its admitted slot plan")
    return
  }
  self.function_root_slots[value.id] = slot
  self.emit_raw(
    Store(StoreSpec(W64, GcRef64, (slot * 8).to_uint64(), Little, None)),
    [roots, value],
    [],
    InstructionMetadata::empty(),
  )
  |> ignore
}

///|
fn DirectBuilder::update_function_roots(
  self : DirectBuilder,
  live : Array[Value],
) -> Unit {
  guard self.function_root_frame is Some((_, _, _, address, capacity)) else {
    return
  }
  let masks : Array[UInt64] = Array::make((capacity + 63) / 64, 0UL)
  for root in live {
    guard self.function_root_slots.get(root.id) is Some(slot) else {
      self.record_error(
        "safepoint root has no dominating function slot definition",
      )
      continue
    }
    masks[slot / 64] = masks[slot / 64] | (1UL << (slot % 64))
  }
  let preserve_mask = self.call_abi is Some(abi) &&
    abi.function_frame is Some(frame) &&
    frame.preserves_mask
  let previous = if preserve_mask { self.function_root_masks } else { None }
  let mut start = 0
  while start < masks.length() {
    let bits = masks[start]
    if previous is Some(words) && words[start] == bits {
      start += 1
      continue
    }
    let mut end = start + 1
    while end < masks.length() &&
          masks[end] == bits &&
          !(previous is Some(words) && words[end] == bits) {
      end += 1
    }
    self.write_root_mask_run(address, start, end, bits)
    start = end
  }
  if preserve_mask {
    self.function_root_masks = Some(masks)
  }
}

///|
/// Preserve every mask word, including clearing roots from unknown predecessor
/// paths. Repeated words use a bounded loop instead of multiplying target
/// instructions or allocator CFG cycles by frame capacity. No call or safepoint
/// can observe the partially written mask. Short runs retain straight-line stores.
fn DirectBuilder::write_root_mask_run(
  self : DirectBuilder,
  address : Value,
  start : Int32,
  end : Int32,
  bits : UInt64,
) -> Unit {
  if end - start <= 4 {
    let can_store_imm = (self.sink.supports_store_immediate)(W64, bits)
    for index in start..<end {
      let spec = StoreSpec(W64, I64, (index * 8).to_uint64(), Little, None)
      if can_store_imm {
        self.emit_raw(
          StoreImmediate(spec, bits),
          [address],
          [],
          InstructionMetadata::empty(),
        )
        |> ignore
      } else {
        let value = self.emit_raw(
            I64Const(bits),
            [],
            [I64],
            InstructionMetadata::empty(),
          )[0]
        self.emit_raw(
          Store(spec),
          [address, value],
          [],
          InstructionMetadata::empty(),
        )
        |> ignore
      }
    }
    return
  }
  self.emit_raw(
    StoreRepeated64(
      (start * 8).to_uint64(),
      (end - start).reinterpret_as_uint(),
      bits,
    ),
    [address],
    [],
    InstructionMetadata::empty(),
  )
  |> ignore
}

///|
fn DirectBuilder::leave_function_roots(self : DirectBuilder) -> Unit {
  guard self.function_root_frame is Some((environment, header, _, _, _)) &&
    self.call_abi is Some(abi) &&
    abi.function_frame is Some(frame) else {
    return
  }
  self.unlink_root_frame(environment, header, frame)
}

///|
pub fn DirectBuilder::parameters(self : DirectBuilder) -> Array[Value] {
  self.parameter_values.copy()
}

///|
pub fn DirectBuilder::entry_block(self : DirectBuilder) -> Block {
  self.function_body_entry
}

///|
pub fn DirectBuilder::create_block(
  self : DirectBuilder,
  parameter_types : Array[@native.ValueType],
) -> Block {
  let (target_block, target_parameters) = (self.sink.create_block)(
    parameter_types,
  )
  if target_parameters.length() != parameter_types.length() {
    abort("native lowering target returned the wrong block parameter count")
  }
  let block : Block = { id: self.block_parameters.length(), }
  let parameters = parameter_types.mapi((index, ty) => {
    self.wrap_target_value(target_parameters[index], ty)
  })
  self.block_parameters.push(parameters)
  self.target_blocks.push(target_block)
  block
}

///|
pub fn DirectBuilder::block_parameters(
  self : DirectBuilder,
  block : Block,
) -> Array[Value] {
  self.block_parameters[block.id].copy()
}

///|
fn DirectBuilder::flush_terminator(self : DirectBuilder) -> Unit {
  guard self.pending_terminator is Some((terminator, metadata)) else {
    abort("native lowering block has no terminator")
  }
  (self.sink.terminate)(self.target_blocks[self.current_block.id], terminator, {
    source: metadata.source,
    live_gc_roots: self.target_value_ids(metadata.live_gc_roots),
  })
  self.pending_terminator = None
}

///|
pub fn DirectBuilder::switch_to_block(
  self : DirectBuilder,
  block : Block,
) -> Unit {
  if block != self.current_block {
    self.function_root_masks = None
    self.flush_terminator()
    self.current_block = block
    (self.sink.switch_to_block)(self.target_blocks[block.id])
  }
}

///|
pub fn DirectBuilder::value_type(
  self : DirectBuilder,
  value : Value,
) -> @native.ValueType? {
  self.value_types.get(value.id)
}

///|
fn DirectBuilder::record_error(self : DirectBuilder, message : String) -> Unit {
  if self.error.val is None {
    self.error.val = Some(message)
  }
}

///|
fn DirectBuilder::emit_ids(
  self : DirectBuilder,
  values : ArrayView[Value],
  scratch : Array[Int32],
) -> Array[Int32] {
  if !self.sink.borrows_emit_ids {
    return values.map(value => self.target_values[value.id])
  }
  scratch.clear()
  for value in values {
    scratch.push(self.target_values[value.id])
  }
  scratch
}

///|
// Record the target IDs in emission order. Builder handles for one operation
// are consecutive even when the target assigns unrelated IDs.
fn DirectBuilder::emit_target(
  self : DirectBuilder,
  operation : Operation,
  operands : ArrayView[Value],
  result_types : Array[@native.ValueType],
  source : @native.SourceLocation?,
  roots : ArrayView[Value],
  stack_map : @native.StackMapMetadata?,
) -> Int32 {
  let target_results = (self.sink.emit)(
    self.target_blocks[self.current_block.id],
    operation,
    self.emit_ids(operands, self.operand_ids),
    result_types,
    source,
    self.emit_ids(roots, self.root_ids),
    stack_map,
  )
  if target_results.length() != result_types.length() {
    abort("native lowering target returned the wrong result count")
  }
  if stack_map is Some(stack_map) && stack_map.id >= self.next_stack_map_id {
    self.next_stack_map_id = stack_map.id + 1
  }
  let constant = match operation {
    I32Const(bits) => Some(bits.reinterpret_as_int().to_int64() & 0xFFFFFFFFL)
    I64Const(bits) => Some(bits.reinterpret_as_int64())
    Copy if operands is [source] => self.integer_constants[source.id]
    _ => None
  }
  let first = self.value_types.length()
  for index, ty in result_types {
    self.value_types.push(ty)
    self.integer_constants.push(constant)
    self.target_values.push(target_results[index])
  }
  first
}

///|
fn DirectBuilder::emit_raw(
  self : DirectBuilder,
  operation : Operation,
  operands : Array[Value],
  result_types : Array[@native.ValueType],
  metadata : InstructionMetadata,
) -> Array[Value] {
  let first = self.emit_target(
    operation,
    operands,
    result_types,
    metadata.source,
    metadata.live_gc_roots,
    metadata.stack_map,
  )
  Array::makei(result_types.length(), i => { id: first + i, })
}

///|
fn DirectBuilder::scalar_types(
  self : DirectBuilder,
  ty : @native.ValueType?,
) -> Array[@native.ValueType] {
  let types = if self.sink.borrows_result_types {
    self.scalar_result_types
  } else {
    []
  }
  types.clear()
  if ty is Some(ty) {
    types.push(ty)
  }
  types
}

///|
fn DirectBuilder::needs_canonicalization(
  self : DirectBuilder,
  operation : Operation,
) -> Bool {
  match operation {
    IntUnary(Neg) => !self.sink.supports_int_neg
    IntMultiplyAdd | IntMultiplySubtract =>
      !self.sink.supports_multiply_accumulate
    IntExtractBits(_, _) | IntLowBitsShiftLeft(_, _) =>
      !self.sink.supports_bitfield_ops
    IntAddUnsignedI32 => !self.sink.supports_unsigned_extend_add
    IntAddShiftedLeft(_) | IntAddShiftedRight(_) =>
      !self.sink.supports_shifted_add
    IntXorRotateRight(_) => !self.sink.supports_xor_rotate
    LoadIndexed(_, _) | StoreIndexed(_, _) => !self.sink.supports_indexed_memory
    StoreImmediate(spec, bits) =>
      !(self.sink.supports_store_immediate)(spec.width, bits)
    StoreIndexedImmediate(spec, _, bits) =>
      !self.sink.supports_indexed_memory ||
      !(self.sink.supports_store_immediate)(spec.width, bits)
    Vector(IntShiftImmediate(_, _, _)) =>
      !self.sink.supports_vector_shift_immediate
    IntBinaryImmediate(Mul | UnsignedRem, _) => true
    IntBitTestSelect(_) => !self.sink.supports_bit_test_select
    IntBitTestSelectImmediate(_, bits) =>
      !self.sink.supports_bit_test_select ||
      !(self.sink.supports_bit_test_immediate)(I32, bits & 0xFFFFFFFFUL) ||
      !(self.sink.supports_bit_test_immediate)(I64, bits)
    _ => false
  }
}

///|
/// Emit one result with source attribution and no explicit roots or stack map.
pub fn DirectBuilder::emit_value(
  self : DirectBuilder,
  operation : Operation,
  operands : ArrayView[Value],
  result_type : @native.ValueType,
  source : @native.SourceLocation?,
) -> Value {
  if self.needs_canonicalization(operation) {
    return self.emit_with_metadata(
        operation,
        operands.to_owned(),
        [result_type],
        InstructionMetadata(source, []),
      )[0]
  }
  if operation is Call(call) && self.call_abi is Some(abi) {
    return self.emit_call_with_abi(
        call,
        operands.to_owned(),
        [result_type],
        InstructionMetadata(source, []),
        abi,
      )[0]
  }
  {
    id: self.emit_target(
      operation,
      operands,
      self.scalar_types(Some(result_type)),
      source,
      [],
      None,
    ),
  }
}

///|
/// Emit an operation with no results, explicit roots, or stack map.
pub fn DirectBuilder::emit_effect(
  self : DirectBuilder,
  operation : Operation,
  operands : ArrayView[Value],
  source : @native.SourceLocation?,
) -> Unit {
  if self.needs_canonicalization(operation) {
    self.emit_with_metadata(
      operation,
      operands.to_owned(),
      [],
      InstructionMetadata(source, []),
    )
    |> ignore
    return
  }
  if operation is Call(call) && self.call_abi is Some(abi) {
    self.emit_call_with_abi(
      call,
      operands.to_owned(),
      [],
      InstructionMetadata(source, []),
      abi,
    )
    |> ignore
  } else {
    self.emit_target(
      operation,
      operands,
      self.scalar_types(None),
      source,
      [],
      None,
    )
    |> ignore
  }
}

///|
fn DirectBuilder::hidden_argument_root_count(
  self : DirectBuilder,
  call : @native.NativeCall,
  operands : Array[Value],
  abi : HiddenSafepointAbi,
) -> Int32? {
  match abi.argument_roots {
    Fixed(count) if count >= 0 => Some(count)
    Fixed(_) => None
    I32ConstantOperand(index) => {
      guard index >= 0 &&
        index < operands.length() &&
        self.value_types[operands[index].id] == I32 &&
        self.integer_constants[operands[index].id] is Some(count) &&
        count >= 0L &&
        count <= 2147483647L else {
        return None
      }
      Some(count.to_int())
    }
    AllocationOperands =>
      match call.signature.params {
        [Ptr64, I32, I32, I64] => Some(1)
        [Ptr64, I32, Ptr64, I32] =>
          self.hidden_argument_root_count(
            call,
            operands,
            HiddenSafepointAbi(abi.symbol, I32ConstantOperand(3)),
          )
        _ => None
      }
  }
}

///|
fn DirectBuilder::emit_call_with_abi(
  self : DirectBuilder,
  call : @native.NativeCall,
  operands : Array[Value],
  result_types : Array[@native.ValueType],
  metadata : InstructionMetadata,
  elaboration : CallAbiElaboration,
) -> Array[Value] {
  let mut lowered_call = call
  let lowered_operands = operands.copy()
  let mut lowered_metadata = metadata
  if elaboration.hidden_safepoint(call) is Some(hidden) {
    if call.protocol != Platform ||
      !call.behavior.gc_safepoint ||
      metadata.stack_map is Some(_) {
      self.record_error("hidden safepoint has an invalid call contract")
    } else {
      match self.hidden_argument_root_count(call, operands, hidden) {
        Some(argument_root_count) => {
          let stack_map_id = self.next_stack_map_id
          let id = self.emit_raw(
              I32Const(stack_map_id.reinterpret_as_uint()),
              [],
              [I32],
              InstructionMetadata::empty(),
            )[0]
          lowered_operands.push(id)
          let parameters = call.signature.params.copy()
          parameters.push(I32)
          if hidden.owner is Some(owner) {
            let owner_value = self.emit_raw(
                I32Const(owner.reinterpret_as_uint()),
                [],
                [I32],
                InstructionMetadata::empty(),
              )[0]
            lowered_operands.push(owner_value)
            parameters.push(I32)
          }
          lowered_call = NativeCall(
            call.callee,
            Signature(parameters, call.signature.results),
            call.protocol,
            call.behavior,
          )
          lowered_metadata = InstructionMetadata(
            metadata.source,
            metadata.live_gc_roots,
            stack_map=StackMapMetadata(stack_map_id, argument_root_count~),
          )
        }
        None =>
          self.record_error(
            "hidden safepoint root count is not a supported compile-time constant",
          )
      }
    }
  }
  let mut context : Value? = None
  let mut scoped_frame : (Value, Value, FunctionRootFrameAbi)? = None
  if self.function_root_frame is Some(_) {
    if call.behavior.returns_twice && !metadata.live_gc_roots.is_empty() {
      self.record_error("returns-twice calls cannot transport live SSA roots")
    }
    if call.behavior.gc_safepoint ||
      call.behavior.cancellation_safepoint ||
      !metadata.live_gc_roots.is_empty() {
      self.update_function_roots(metadata.live_gc_roots)
    }
    // The registered shadow frame owns these roots. Transporting them again
    // as SSA call operands forces redundant preservation and reloads. Keep
    // call-site/argument metadata; ordinary users still determine SSA liveness.
    lowered_metadata = { ..lowered_metadata, live_gc_roots: [], }
  } else if !metadata.live_gc_roots.is_empty() {
    if call.behavior.returns_twice {
      self.record_error("returns-twice calls cannot use a caller root scope")
    } else if elaboration.scoped_function_frame is Some(frame) &&
      metadata.live_gc_roots.length() <= self.root_scope_capacity {
      scoped_frame = self.enter_scoped_function_roots(
        frame,
        metadata.live_gc_roots,
      )
      lowered_metadata = { ..lowered_metadata, live_gc_roots: [], }
    } else if elaboration.root_scope is Some(scope) &&
      metadata.live_gc_roots.length() <= self.root_scope_capacity {
      if self.root_scope_object is None {
        self.root_scope_object = Some(
          self.create_stack_object(self.root_scope_capacity * 8, 16),
        )
      }
      guard self.root_scope_object is Some(object) else {
        abort("native lowering root-scope object was not created")
      }
      let context_index = match call.protocol {
        Internal => if call.callee is Indirect { 1 } else { 0 }
        Platform => 0
      }
      if context_index < 0 ||
        context_index >= operands.length() ||
        self.value_types[operands[context_index].id] != Ptr64 {
        self.record_error(
          "caller root scope requires a ptr64 execution environment",
        )
      } else {
        let environment = operands[context_index]
        context = Some(environment)
        let address = self.emit_raw(
            StackAddress(object),
            [],
            [Ptr64],
            InstructionMetadata::empty(),
          )[0]
        for index, root in metadata.live_gc_roots {
          self.emit_raw(
            Store(
              StoreSpec(W64, GcRef64, (index * 8).to_uint64(), Little, None),
            ),
            [address, root],
            [],
            InstructionMetadata::empty(),
          )
          |> ignore
        }
        let count = self.emit_raw(
            I32Const(metadata.live_gc_roots.length().reinterpret_as_uint()),
            [],
            [I32],
            InstructionMetadata::empty(),
          )[0]
        self.emit_raw(
          Call(root_scope_push_call(scope.push_symbol)),
          [environment, address, count],
          [],
          InstructionMetadata::empty(),
        )
        |> ignore
      }
    } else if elaboration.root_scope is None {
      self.record_error("live GC roots require a caller root-scope ABI")
    } else {
      self.record_error("live GC roots exceed the caller root-scope capacity")
    }
  }
  let results = self.emit_raw(
    Call(lowered_call),
    lowered_operands,
    result_types,
    lowered_metadata,
  )
  if call.behavior.returns_twice {
    // A rewind can resume after later code changed this same stack mask.
    self.function_root_masks = None
  }
  if scoped_frame is Some((environment, header, frame)) {
    self.unlink_root_frame(environment, header, frame)
  }
  if context is Some(environment) && elaboration.root_scope is Some(scope) {
    self.emit_raw(
      Call(root_scope_pop_call(scope.pop_symbol)),
      [environment],
      [],
      InstructionMetadata::empty(),
    )
    |> ignore
  }
  results
}

///|
pub fn DirectBuilder::emit_with_metadata(
  self : DirectBuilder,
  operation : Operation,
  operands : Array[Value],
  result_types : Array[@native.ValueType],
  metadata : InstructionMetadata,
) -> Array[Value] {
  if operation is IntUnary(Neg) &&
    !self.sink.supports_int_neg &&
    operands.length() == 1 &&
    result_types is [ty] &&
    ty is (I32 | I64) {
    let zero_op : Operation = if ty is I32 {
      I32Const(0U)
    } else {
      I64Const(0UL)
    }
    let zero = self.emit_raw(zero_op, [], [ty], InstructionMetadata::empty())[0]
    return self.emit_raw(IntBinary(Sub), [zero, operands[0]], [ty], metadata)
  }
  if operation is Vector(IntShiftImmediate(lane, shift_op, amount)) &&
    !self.sink.supports_vector_shift_immediate &&
    operands.length() == 1 &&
    result_types == [V128] {
    let count = self.emit_raw(
        I32Const(amount.reinterpret_as_uint()),
        [],
        [I32],
        InstructionMetadata::empty(),
      )[0]
    return self.emit_raw(
      Vector(IntShift(lane, shift_op)),
      [operands[0], count],
      [V128],
      metadata,
    )
  }
  if operation is StoreImmediate(spec, bits) &&
    !(self.sink.supports_store_immediate)(spec.width, bits) &&
    operands.length() == 1 {
    let const_op : Operation = if spec.value_type is I32 {
      I32Const(bits.to_uint())
    } else {
      I64Const(bits)
    }
    let val = self.emit_raw(
        const_op,
        [],
        [spec.value_type],
        InstructionMetadata::empty(),
      )[0]
    return self.emit_raw(
      Store(spec),
      [operands[0], val],
      result_types,
      metadata,
    )
  }
  if operation is StoreIndexedImmediate(spec, shift, bits) &&
    (
      !self.sink.supports_indexed_memory ||
      !(self.sink.supports_store_immediate)(spec.width, bits)
    ) &&
    operands.length() == 2 {
    let const_op : Operation = if spec.value_type is I32 {
      I32Const(bits.to_uint())
    } else {
      I64Const(bits)
    }
    let val = self.emit_raw(
        const_op,
        [],
        [spec.value_type],
        InstructionMetadata::empty(),
      )[0]
    return self.emit_with_metadata(
      StoreIndexed(spec, shift),
      [operands[0], operands[1], val],
      result_types,
      metadata,
    )
  }
  if operation is IntAndNot &&
    !self.sink.supports_and_not &&
    operands.length() == 2 &&
    result_types is [ty] &&
    ty is (I32 | I64) {
    let inverted = self.emit_raw(
        IntUnary(Not),
        [operands[1]],
        [ty],
        InstructionMetadata::empty(),
      )[0]
    return self.emit_raw(
      IntBinary(And),
      [operands[0], inverted],
      [ty],
      metadata,
    )
  }
  if operation is IntBitTestSelectImmediate(nonzero, bits) &&
    operands is [input, yes, no] &&
    result_types is [out_ty] &&
    out_ty is (I32 | I64 | Ptr64 | GcRef64) &&
    self.value_types[input.id] is (I32 | I64 as input_ty) &&
    self.value_types[yes.id] == out_ty &&
    self.value_types[no.id] == out_ty {
    let wrapped = if input_ty is I32 { bits & 0xFFFFFFFFUL } else { bits }
    if !self.sink.supports_bit_test_select {
      let masked = self.emit_and_mask(
          input,
          input_ty,
          wrapped,
          [input_ty],
          InstructionMetadata::empty(),
        )[0]
      let condition = self.emit_zero_compare(masked, input_ty, nonzero)
      return self.emit_raw(Select, [condition, yes, no], result_types, metadata)
    }
    if !(self.sink.supports_bit_test_immediate)(input_ty, wrapped) {
      let mask_op : Operation = if input_ty is I32 {
        I32Const(wrapped.to_uint())
      } else {
        I64Const(wrapped)
      }
      let mask_val = self.emit_raw(
          mask_op,
          [],
          [input_ty],
          InstructionMetadata::empty(),
        )[0]
      return self.emit_raw(
        IntBitTestSelect(nonzero),
        [input, mask_val, yes, no],
        result_types,
        metadata,
      )
    }
  }
  if operation is IntBitTestSelect(nonzero) &&
    !self.sink.supports_bit_test_select &&
    operands is [left, right, yes, no] &&
    result_types is [out_ty] &&
    out_ty is (I32 | I64 | Ptr64 | GcRef64) &&
    self.value_types[left.id] is (I32 | I64 as input_ty) &&
    self.value_types[right.id] == input_ty &&
    self.value_types[yes.id] == out_ty &&
    self.value_types[no.id] == out_ty {
    let masked = self.emit_raw(
        IntBinary(And),
        [left, right],
        [input_ty],
        InstructionMetadata::empty(),
      )[0]
    let condition = self.emit_zero_compare(masked, input_ty, nonzero)
    return self.emit_raw(Select, [condition, yes, no], result_types, metadata)
  }
  if operation is IntWideMultiply(signedness) &&
    !self.sink.supports_wide_multiply &&
    operands.length() == 2 &&
    result_types is [low_ty, high_ty] &&
    low_ty == high_ty &&
    low_ty is (I32 | I64) {
    let low = self.emit_raw(
        IntBinary(Mul),
        operands,
        [low_ty],
        InstructionMetadata::empty(),
      )[0]
    let high = self.emit_raw(
        IntHighMultiply(signedness),
        operands,
        [high_ty],
        metadata,
      )[0]
    return [low, high]
  }
  if operation is (IntMultiplyAdd | IntMultiplySubtract) &&
    !self.sink.supports_multiply_accumulate &&
    operands.length() == 3 &&
    result_types is [ty] &&
    ty is (I32 | I64) {
    let product = self.emit_raw(
        IntBinary(Mul),
        [operands[1], operands[2]],
        result_types,
        InstructionMetadata::empty(),
      )[0]
    return self.emit_raw(
      IntBinary(if operation is IntMultiplySubtract { Sub } else { Add }),
      [operands[0], product],
      result_types,
      metadata,
    )
  }
  if operation is IntExtractBits(start, field_bits) &&
    !self.sink.supports_bitfield_ops &&
    result_types is [ty] &&
    ty is (I32 | I64) {
    let shifted = self.emit_raw(
        IntShiftImmediate(UnsignedShiftRight, start),
        operands,
        result_types,
        InstructionMetadata::empty(),
      )[0]
    let mask = if field_bits == 64 {
      0xFFFFFFFFFFFFFFFFUL
    } else {
      (1UL << field_bits) - 1UL
    }
    return self.emit_and_mask(shifted, ty, mask, result_types, metadata)
  }
  if operation is IntLowBitsShiftLeft(field_bits, amount) &&
    !self.sink.supports_bitfield_ops &&
    result_types is [ty] &&
    ty is (I32 | I64) {
    let shifted = self.emit_raw(
        IntShiftImmediate(ShiftLeft, amount),
        operands,
        result_types,
        InstructionMetadata::empty(),
      )[0]
    let low_mask = if field_bits == 64 {
      0xFFFFFFFFFFFFFFFFUL
    } else {
      (1UL << field_bits) - 1UL
    }
    return self.emit_and_mask(
      shifted,
      ty,
      low_mask << amount,
      result_types,
      metadata,
    )
  }
  if operation is IntAddUnsignedI32 &&
    !self.sink.supports_unsigned_extend_add &&
    operands.length() == 2 &&
    result_types == [I64] {
    let wide = self.emit_raw(
        Convert(I64ExtendI32(Unsigned)),
        [operands[1]],
        [I64],
        InstructionMetadata::empty(),
      )[0]
    return self.emit_raw(IntBinary(Add), [operands[0], wide], [I64], metadata)
  }
  if operation is IntAddShiftedLeftImmediate(amount, disp) &&
    !self.sink.supports_shifted_add_immediate &&
    operands.length() == 2 &&
    result_types is [ty] &&
    ty is (I32 | I64) {
    let sum = if self.sink.supports_shifted_add {
      self.emit_raw(
        IntAddShiftedLeft(amount),
        operands,
        result_types,
        InstructionMetadata::empty(),
      )[0]
    } else {
      let shifted = self.emit_raw(
          IntShiftImmediate(ShiftLeft, amount),
          [operands[1]],
          result_types,
          InstructionMetadata::empty(),
        )[0]
      self.emit_raw(
        IntBinary(Add),
        [operands[0], shifted],
        result_types,
        InstructionMetadata::empty(),
      )[0]
    }
    let disp_bits = if ty is I32 {
      disp.reinterpret_as_uint().to_uint64()
    } else {
      disp.to_int64().reinterpret_as_uint64()
    }
    return self.emit_raw(
      IntBinaryImmediate(Add, disp_bits),
      [sum],
      result_types,
      metadata,
    )
  }
  if operation is (IntAddShiftedLeft(amount) | IntAddShiftedRight(amount)) &&
    !self.sink.supports_shifted_add &&
    operands.length() == 2 &&
    result_types is [ty] &&
    ty is (I32 | I64) {
    let shifted = self.emit_raw(
        IntShiftImmediate(
          if operation is IntAddShiftedRight(_) {
            UnsignedShiftRight
          } else {
            ShiftLeft
          },
          amount,
        ),
        [operands[1]],
        result_types,
        InstructionMetadata::empty(),
      )[0]
    return self.emit_raw(
      IntBinary(Add),
      [operands[0], shifted],
      result_types,
      metadata,
    )
  }
  if operation is IntXorRotateRight(amount) &&
    !self.sink.supports_xor_rotate &&
    operands.length() == 2 &&
    result_types is [ty] &&
    ty is (I32 | I64) {
    let rotated = if amount == 0 {
      operands[1]
    } else {
      self.emit_raw(
        IntShiftImmediate(RotateRight, amount),
        [operands[1]],
        result_types,
        InstructionMetadata::empty(),
      )[0]
    }
    return self.emit_raw(
      IntBinary(Xor),
      [operands[0], rotated],
      result_types,
      metadata,
    )
  }
  if operation is LoadIndexed(spec, shift) &&
    !self.sink.supports_indexed_memory &&
    operands.length() == 2 {
    let widened = if self.value_types[operands[1].id] == I64 {
      operands[1]
    } else {
      self.emit_raw(
        Convert(I64ExtendI32(Unsigned)),
        [operands[1]],
        [I64],
        InstructionMetadata::empty(),
      )[0]
    }
    let scaled = if shift == 0 {
      widened
    } else {
      self.emit_raw(
        IntShiftImmediate(ShiftLeft, shift),
        [widened],
        [I64],
        InstructionMetadata::empty(),
      )[0]
    }
    let address = self.emit_raw(
        PointerOffset,
        [operands[0], scaled],
        [Ptr64],
        InstructionMetadata::empty(),
      )[0]
    return self.emit_raw(Load(spec), [address], result_types, metadata)
  }
  if operation is StoreIndexed(spec, shift) &&
    !self.sink.supports_indexed_memory &&
    operands.length() == 3 {
    let widened = if self.value_types[operands[1].id] == I64 {
      operands[1]
    } else {
      self.emit_raw(
        Convert(I64ExtendI32(Unsigned)),
        [operands[1]],
        [I64],
        InstructionMetadata::empty(),
      )[0]
    }
    let scaled = if shift == 0 {
      widened
    } else {
      self.emit_raw(
        IntShiftImmediate(ShiftLeft, shift),
        [widened],
        [I64],
        InstructionMetadata::empty(),
      )[0]
    }
    let address = self.emit_raw(
        PointerOffset,
        [operands[0], scaled],
        [Ptr64],
        InstructionMetadata::empty(),
      )[0]
    return self.emit_raw(
      Store(spec),
      [address, operands[2]],
      result_types,
      metadata,
    )
  }
  if operation is IntBinaryImmediate(binary, bits) &&
    result_types is [ty] &&
    ty is (I32 | I64) {
    let wrapped = if ty is I32 { bits & 0xFFFFFFFFUL } else { bits }
    if binary is Mul && wrapped > 0UL && (wrapped & (wrapped - 1UL)) == 0UL {
      return self.emit_raw(
        IntShiftImmediate(ShiftLeft, wrapped.ctz()),
        operands,
        result_types,
        metadata,
      )
    }
    if binary is UnsignedRem &&
      wrapped > 1UL &&
      (wrapped & (wrapped - 1UL)) == 0UL {
      return self.emit_and_mask(
        operands[0],
        ty,
        wrapped - 1UL,
        result_types,
        metadata,
      )
    }
  }
  match (operation, self.call_abi) {
    (Call(call), Some(elaboration)) =>
      self.emit_call_with_abi(
        call, operands, result_types, metadata, elaboration,
      )
    _ => self.emit_raw(operation, operands, result_types, metadata)
  }
}

///|
fn DirectBuilder::emit_and_mask(
  self : DirectBuilder,
  operand : Value,
  ty : @native.ValueType,
  mask : UInt64,
  result_types : Array[@native.ValueType],
  metadata : InstructionMetadata,
) -> Array[Value] {
  let wrapped = if ty is I32 { mask & 0xFFFFFFFFUL } else { mask }
  if (self.sink.supports_int_binary_immediate)(And, ty, wrapped) {
    return self.emit_raw(
      IntBinaryImmediate(And, wrapped),
      [operand],
      result_types,
      metadata,
    )
  }
  let mask_op : Operation = if ty is I32 {
    I32Const(wrapped.to_uint())
  } else {
    I64Const(wrapped)
  }
  let mask_val = self.emit_raw(
      mask_op,
      [],
      [ty],
      InstructionMetadata(metadata.source, []),
    )[0]
  self.emit_raw(IntBinary(And), [operand, mask_val], result_types, metadata)
}

///|
fn DirectBuilder::emit_zero_compare(
  self : DirectBuilder,
  operand : Value,
  ty : @native.ValueType,
  nonzero : Bool,
) -> Value {
  let comparison : IntComparison = if nonzero { NotEqual } else { Equal }
  if (self.sink.supports_int_compare_immediate)(ty, 0UL) {
    return self.emit_raw(
        IntCompareImmediate(comparison, 0UL),
        [operand],
        [I32],
        InstructionMetadata::empty(),
      )[0]
  }
  let zero_op : Operation = if ty is I32 { I32Const(0U) } else { I64Const(0UL) }
  let zero = self.emit_raw(zero_op, [], [ty], InstructionMetadata::empty())[0]
  self.emit_raw(
    IntCompare(comparison),
    [operand, zero],
    [I32],
    InstructionMetadata::empty(),
  )[0]
}

///|
pub fn DirectBuilder::create_stack_object(
  self : DirectBuilder,
  size : Int32,
  alignment : Int32,
) -> @native.StackObject {
  let target_id = (self.sink.create_stack_object)(size, alignment)
  let object : @native.StackObject = { id: self.stack_objects.length(), }
  if target_id != object.id {
    abort("native lowering target returned a non-dense stack-object id")
  }
  self.stack_objects.push(object)
  object
}

///|
fn DirectBuilder::target_value_ids(
  self : DirectBuilder,
  values : Array[Value],
) -> Array[Int32] {
  values.map(value => self.target_values[value.id])
}

///|
/// Only read by the builder. The target receives its own mapped root list.
let empty_terminator_metadata : TerminatorMetadata = TerminatorMetadata(None, [])

///|
fn DirectBuilder::set_terminator(
  self : DirectBuilder,
  terminator : TargetTerminator,
  metadata~ : TerminatorMetadata = empty_terminator_metadata,
) -> Unit {
  if self.pending_terminator is Some(_) {
    abort("native lowering block has more than one terminator")
  }
  self.pending_terminator = Some((terminator, metadata))
}

///|
/// Debit the bound countdown, branching to due on a null binding or budget one.
/// The AArch64 target supports this terminator for an exclusively owned binding.
pub fn DirectBuilder::branch_bound_counter(
  self : DirectBuilder,
  context : Value,
  offset : Int32,
  due : Block,
  done : Block,
) -> Unit {
  self.set_terminator(
    BranchBoundCounter(
      self.target_values[context.id],
      offset,
      self.target_blocks[due.id],
      self.target_blocks[done.id],
    ),
  )
}

///|
pub fn DirectBuilder::jump(
  self : DirectBuilder,
  target : Block,
  arguments : Array[Value],
) -> Unit {
  self.set_terminator(
    Jump(self.target_blocks[target.id], self.target_value_ids(arguments)),
  )
}

///|
pub fn DirectBuilder::branch(
  self : DirectBuilder,
  condition : Value,
  true_target : Block,
  true_arguments : Array[Value],
  false_target : Block,
  false_arguments : Array[Value],
) -> Unit {
  self.set_terminator(
    Branch(
      self.target_values[condition.id],
      self.target_blocks[true_target.id],
      self.target_value_ids(true_arguments),
      self.target_blocks[false_target.id],
      self.target_value_ids(false_arguments),
    ),
  )
}

///|
pub fn DirectBuilder::branch_int_compare(
  self : DirectBuilder,
  comparison : IntComparison,
  left : Value,
  right : Value,
  true_target : Block,
  true_arguments : Array[Value],
  false_target : Block,
  false_arguments : Array[Value],
) -> Unit {
  self.set_terminator(
    BranchIntCompare(
      comparison,
      self.target_values[left.id],
      self.target_values[right.id],
      self.target_blocks[true_target.id],
      self.target_value_ids(true_arguments),
      self.target_blocks[false_target.id],
      self.target_value_ids(false_arguments),
    ),
  )
}

///|
pub fn DirectBuilder::branch_int_compare_immediate(
  self : DirectBuilder,
  comparison : IntComparison,
  input : Value,
  bits : UInt64,
  true_target : Block,
  true_arguments : Array[Value],
  false_target : Block,
  false_arguments : Array[Value],
) -> Unit {
  self.set_terminator(
    BranchIntCompareImmediate(
      comparison,
      self.target_values[input.id],
      bits,
      self.target_blocks[true_target.id],
      self.target_value_ids(true_arguments),
      self.target_blocks[false_target.id],
      self.target_value_ids(false_arguments),
    ),
  )
}

///|
pub fn DirectBuilder::branch_float_compare(
  self : DirectBuilder,
  comparison : FloatComparison,
  left : Value,
  right : Value,
  true_target : Block,
  true_arguments : Array[Value],
  false_target : Block,
  false_arguments : Array[Value],
) -> Unit {
  self.set_terminator(
    BranchFloatCompare(
      comparison,
      self.target_values[left.id],
      self.target_values[right.id],
      self.target_blocks[true_target.id],
      self.target_value_ids(true_arguments),
      self.target_blocks[false_target.id],
      self.target_value_ids(false_arguments),
    ),
  )
}

///|
pub fn DirectBuilder::branch_bit_test(
  self : DirectBuilder,
  nonzero : Bool,
  left : Value,
  right : Value,
  true_target : Block,
  true_arguments : Array[Value],
  false_target : Block,
  false_arguments : Array[Value],
) -> Unit {
  self.set_terminator(
    BranchBitTest(
      nonzero,
      self.target_values[left.id],
      self.target_values[right.id],
      self.target_blocks[true_target.id],
      self.target_value_ids(true_arguments),
      self.target_blocks[false_target.id],
      self.target_value_ids(false_arguments),
    ),
  )
}

///|
pub fn DirectBuilder::branch_bit_test_immediate(
  self : DirectBuilder,
  nonzero : Bool,
  input : Value,
  bits : UInt64,
  true_target : Block,
  true_arguments : Array[Value],
  false_target : Block,
  false_arguments : Array[Value],
) -> Unit {
  self.set_terminator(
    BranchBitTestImmediate(
      nonzero,
      self.target_values[input.id],
      bits,
      self.target_blocks[true_target.id],
      self.target_value_ids(true_arguments),
      self.target_blocks[false_target.id],
      self.target_value_ids(false_arguments),
    ),
  )
}

///|
pub fn DirectBuilder::switch(
  self : DirectBuilder,
  value : Value,
  cases : Array[(UInt64, Block, Array[Value])],
  default_target : Block,
  default_arguments : Array[Value],
) -> Unit {
  self.set_terminator(
    Switch(
      self.target_values[value.id],
      cases.map(case => {
        bits: case.0,
        target: self.target_blocks[case.1.id],
        arguments: self.target_value_ids(case.2),
      }),
      self.target_blocks[default_target.id],
      self.target_value_ids(default_arguments),
    ),
  )
}

///|
pub fn DirectBuilder::return_(
  self : DirectBuilder,
  values : Array[Value],
) -> Unit {
  self.leave_function_roots()
  self.set_terminator(Return(self.target_value_ids(values)))
}

///|
pub fn DirectBuilder::trap(
  self : DirectBuilder,
  reason : @native.TrapReason,
) -> Unit {
  self.set_terminator(Trap(reason))
}

///|
pub fn DirectBuilder::set_terminator_source(
  self : DirectBuilder,
  source : @native.SourceLocation,
) -> Unit {
  if self.pending_terminator is Some((terminator, metadata)) {
    self.pending_terminator = Some(
      (terminator, { ..metadata, source: Some(source), }),
    )
  }
}

///|
pub fn DirectBuilder::tail_call_with_metadata(
  self : DirectBuilder,
  call : @native.NativeCall,
  operands : Array[Value],
  metadata : TerminatorMetadata,
) -> Unit {
  self.leave_function_roots()
  self.set_terminator(
    TailCall(call, self.target_value_ids(operands)),
    metadata~,
  )
}

///|
pub fn DirectBuilder::noreturn_call_with_metadata(
  self : DirectBuilder,
  call : @native.NativeCall,
  operands : Array[Value],
  metadata : TerminatorMetadata,
) -> Unit {
  self.update_function_roots(metadata.live_gc_roots)
  self.set_terminator(
    NoReturnCall(call, self.target_value_ids(operands)),
    metadata~,
  )
}

///|
pub fn DirectBuilder::finish(
  self : DirectBuilder,
) -> Unit raise DirectLoweringError {
  self.flush_terminator()
  (self.sink.finish)()
  if self.error.val is Some(message) {
    raise InvalidCallAbi(message~)
  }
}

///|
/// Publish the precise live prefix only while a collecting call is active.
/// Storage and unwind markers use the existing function-frame protocol. Pure
/// paths have no published frame, root-definition stores or heap scope nodes.
fn DirectBuilder::enter_scoped_function_roots(
  self : DirectBuilder,
  frame : FunctionRootFrameAbi,
  live : Array[Value],
) -> (Value, Value, FunctionRootFrameAbi)? {
  guard self.parameter_values.get(frame.environment_parameter)
    is Some(environment) &&
    self.value_type(environment) == Some(Ptr64) else {
    self.record_error(
      "scoped function frame requires an execution environment parameter",
    )
    return None
  }
  if self.scoped_frame_objects is None {
    self.scoped_frame_objects = Some(
      (
        self.create_stack_object(32, 16),
        self.create_stack_object(self.root_scope_capacity * 8, 16),
        self.create_stack_object((self.root_scope_capacity + 63) / 64 * 8, 8),
      ),
    )
  }
  guard self.scoped_frame_objects
    is Some((header_object, roots_object, mask_object)) else {
    abort("scoped function-frame storage was not created")
  }
  let header = self.emit_raw(
      StackAddress(header_object),
      [],
      [Ptr64],
      InstructionMetadata::empty(),
    )[0]
  let roots = self.emit_raw(
      StackAddress(roots_object),
      [],
      [Ptr64],
      InstructionMetadata::empty(),
    )[0]
  let mask = self.emit_raw(
      StackAddress(mask_object),
      [],
      [Ptr64],
      InstructionMetadata::empty(),
    )[0]
  for index, root in live {
    self.emit_raw(
      Store(StoreSpec(W64, GcRef64, (index * 8).to_uint64(), Little, None)),
      [roots, root],
      [],
      InstructionMetadata::empty(),
    )
    |> ignore
  }
  let capacity = live.length()
  for index in 0..<((capacity + 63) / 64) {
    let remaining = capacity - index * 64
    let bits = if remaining >= 64 {
      0xFFFFFFFFFFFFFFFFUL
    } else {
      (1UL << remaining) - 1
    }
    self.write_root_mask_run(mask, index, index + 1, bits)
  }
  self.publish_root_frame(environment, header, roots, mask, capacity, frame)
  Some((environment, header, frame))
}

///|
fn DirectBuilder::unlink_root_frame(
  self : DirectBuilder,
  environment : Value,
  header : Value,
  frame : FunctionRootFrameAbi,
) -> Unit {
  let ready = frame.inline_layout.map(layout => {
    self.prepare_inline_frame_leave(environment, header, layout)
  })
  let call = @native.NativeCall(
    External(frame.leave_symbol),
    Signature([Ptr64, Ptr64], []),
    Platform,
    CallBehavior(
      ReadWrite,
      may_trap=true,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
    ),
  )
  self.emit_raw(
    Call(call),
    [environment, header],
    [],
    InstructionMetadata::empty(),
  )
  |> ignore
  if ready is Some(ready) {
    self.jump(ready, [])
    self.switch_to_block(ready)
  }
}

///|
fn DirectBuilder::publish_root_frame(
  self : DirectBuilder,
  environment : Value,
  header : Value,
  roots : Value,
  mask : Value,
  capacity : Int32,
  frame : FunctionRootFrameAbi,
) -> Unit {
  let count = self.emit_raw(
      I32Const(capacity.reinterpret_as_uint()),
      [],
      [I32],
      InstructionMetadata::empty(),
    )[0]
  let ready = frame.inline_layout.map(layout => {
    self.prepare_inline_frame_enter(
      environment, header, roots, mask, capacity, layout,
    )
  })
  let call = @native.NativeCall(
    External(frame.enter_symbol),
    Signature([Ptr64, Ptr64, Ptr64, Ptr64, I32], []),
    Platform,
    CallBehavior(
      ReadWrite,
      may_trap=true,
      may_unwind=false,
      gc_safepoint=false,
      cancellation_safepoint=false,
    ),
  )
  self.emit_raw(
    Call(call),
    [environment, header, roots, mask, count],
    [],
    InstructionMetadata::empty(),
  )
  |> ignore
  if ready is Some(ready) {
    self.jump(ready, [])
    self.switch_to_block(ready)
  }
}

///|
/// Whether this target consumes a binary constant without a register operand.
pub fn TargetSink::supports_int_binary_immediate(
  self : TargetSink,
  operation : IntBinaryOp,
  ty : @native.ValueType,
  bits : UInt64,
) -> Bool {
  (self.supports_int_binary_immediate)(operation, ty, bits)
}
