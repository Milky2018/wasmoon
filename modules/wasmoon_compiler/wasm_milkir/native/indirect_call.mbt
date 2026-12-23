///|
/// Live embedding offsets for a dense Store function registry. Table zero has
/// 16-byte entries with the function reference in the first word. A packed
/// slot joins a canonical type (high half) to a one-based code ordinal.
pub(all) struct IndirectTargetLayout {
  table_base : Int32
  table_size : Int32
  local_types : Int32
  local_count : Int32
  registry : Int32
  origin : Int32
  span : Int32
  positions : Int32
  pointers : Int32
  first_reference : UInt64
  pointer_limit : UInt64
}

///|
fn resolve_table_target(
  context : @milkir_native.InstructionContext,
  environment : Environment,
  index : @lowering.Value,
  type_index : Int32,
  table_index : Int32,
) -> @lowering.Value {
  context.emit_call_without_roots(
    NativeCall(
      External((environment.runtime_symbol)(TableCallTarget)),
      Signature([Ptr64, I32, I64, I32], [Ptr64]),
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
      i32_immediate(context, table_index),
      index,
      i32_immediate(context, type_index),
    ],
    [Ptr64],
  )[0]
}

///|
fn exact_table_target(
  context : @milkir_native.InstructionContext,
  environment : Environment,
  layout : IndirectTargetLayout,
  index : @lowering.Value,
  type_index : Int32,
) -> @lowering.Value {
  let slow = context.create_block([])
  let ready = context.create_block([Ptr64])
  let vmctx = context.environment()[0]
  let size = heap_load(context, vmctx, layout.table_size, I64)
  heap_cast_guard(context, UnsignedLessThan, index, size, slow)
  let base = heap_load(context, vmctx, layout.table_base, Ptr64)
  let value = heap_load(
    context,
    heap_index_wide(context, base, index, 4),
    0,
    I64,
  )
  let registry = heap_load(context, vmctx, layout.registry, Ptr64)
  view_guard_nonzero(context, registry, slow)
  let origin = heap_load(context, registry, layout.origin, I32)
  let origin = context.emit_value(
    Convert(I64ExtendI32(Unsigned)),
    [origin],
    I64,
  )
  let start = context.emit_value(
    IntBinaryImmediate(Add, layout.first_reference),
    [origin],
    I64,
  )
  let relative = context.emit_value(IntBinary(Sub), [value, start], I64)
  let span = heap_load(context, registry, layout.span, I32)
  let span = context.emit_value(Convert(I64ExtendI32(Unsigned)), [span], I64)
  heap_cast_guard(context, UnsignedLessThan, relative, span, slow)
  let positions = heap_load(context, registry, layout.positions, Ptr64)
  // The span check bounds relative to an unsigned 32-bit index.
  let slot = context.emit_value(Convert(I32WrapI64), [relative], I32)
  let packed = context.emit_value(
    LoadIndexed(LoadSpec(W32, None, I32, 0UL, Little, None), 2),
    [positions, slot],
    I32,
  )
  let identity = context.emit_value(
    IntShiftImmediate(UnsignedShiftRight, 16),
    [packed],
    I32,
  )
  view_guard_immediate(context, NotEqual, identity, 0x7fffUL, slow)
  let count = heap_load(context, vmctx, layout.local_count, I32)
  view_guard_immediate(
    context,
    UnsignedGreaterThan,
    count,
    type_index.to_uint64(),
    slow,
  )
  let types = heap_load(context, vmctx, layout.local_types, Ptr64)
  let expected = context.emit_value(
    Load(LoadSpec(W32, None, I32, type_index.to_uint64() << 2, Little, None)),
    [types],
    I32,
  )
  heap_cast_guard(context, Equal, identity, expected, slow)
  // Publication reserves the miss identity for every hole, so an admitted
  // slot necessarily has a nonzero ordinal into the current pointer array.
  let ordinal = context.emit_value(
    IntBinaryImmediate(And, 0xffffUL),
    [packed],
    I32,
  )
  let pointers = heap_load(context, registry, layout.pointers, Ptr64)
  let target = context.emit_value(
    LoadIndexed(LoadSpec(W64, None, I64, 0UL, Little, None), 3),
    [pointers, heap_add(context, ordinal, -1, I32)],
    I64,
  )
  let biased = context.emit_value(IntBinaryImmediate(Sub, 1UL), [target], I64)
  view_guard_immediate(
    context,
    UnsignedLessThan,
    biased,
    layout.pointer_limit - 1UL,
    slow,
  )
  let pointer = context.emit_value(
    Convert(Bitcast(I64, Ptr64)),
    [target],
    Ptr64,
  )
  context.jump(ready, [pointer])
  context.switch_to_block(slow)
  context.jump(ready, [
    resolve_table_target(context, environment, index, type_index, 0),
  ])
  context.switch_to_block(ready)
  context.block_parameters(ready)[0]
}
