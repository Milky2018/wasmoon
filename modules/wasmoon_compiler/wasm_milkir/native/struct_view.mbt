///|
/// Optional embedding-owned admission hints, independent of allocation layout.
/// Both the complete runtime helper and checked non-verifier inline miss
/// resolution publish physical prefixes under the object's actual canonical
/// layout identity. Payload movement, retirement, rollback, type changes and
/// heap replacement invalidate affected hints; close clears them all. The
/// allocation-control word excludes runtime verification mode.
/// Entries are 32-byte non-root records; the existing borrow proof still limits
/// every resulting payload pointer to its physical address epoch.
pub(all) struct StructViewLayout {
  type_ids_offset : Int32
  type_count_offset : Int32
  struct_views : Int32
  view_reference : Int32
  view_identity : Int32
  view_fields : Int32
  view_shape : Int32
  view_payload : Int32
  view_bits : Int32
  registry_offset : Int32
  registry_parents : Int32
  registry_type_count : Int32
}

///|
priv struct StructViewQuery {
  type_index : Int32
  shape : UInt64
  fields : Int32
  exact_type : Bool
}

///|
fn view_guard_nonzero(
  context : @milkir_native.InstructionContext,
  pointer : @lowering.Value,
  slow : @lowering.Block,
) -> Unit {
  let next = context.create_block([])
  let bits = context.emit(Convert(Bitcast(Ptr64, I64)), [pointer], [I64])[0]
  context.branch_int_compare_immediate(NotEqual, bits, 0UL, next, [], slow, [])
  context.switch_to_block(next)
}

///|
fn view_guard_immediate(
  context : @milkir_native.InstructionContext,
  comparison : @lowering.IntComparison,
  value : @lowering.Value,
  bits : UInt64,
  slow : @lowering.Block,
) -> Unit {
  let next = context.create_block([])
  context.branch_int_compare_immediate(
    comparison,
    value,
    bits,
    next,
    [],
    slow,
    [],
  )
  context.switch_to_block(next)
}

///|
fn guard_immediate_subtype_parent(
  context : @milkir_native.InstructionContext,
  vmctx : @lowering.Value,
  layout : StructViewLayout,
  actual : @lowering.Value,
  target : @lowering.Value,
  admitted : @lowering.Block,
  slow : @lowering.Block,
) -> Unit {
  let registry = heap_load(context, vmctx, layout.registry_offset, Ptr64)
  view_guard_nonzero(context, registry, slow)
  let type_count = heap_load(context, registry, layout.registry_type_count, I32)
  heap_cast_guard(context, UnsignedLessThan, actual, type_count, slow)
  // The complete registry walk only matches a live identity. Parent sentinels
  // and out-of-range entries cannot admit a rebound local type.
  heap_cast_guard(context, UnsignedLessThan, target, type_count, slow)
  let parents = heap_load(context, registry, layout.registry_parents, Ptr64)
  view_guard_nonzero(context, parents, slow)
  let parent = heap_load(
    context,
    heap_index(context, parents, actual, 2),
    0,
    I32,
  )
  context.branch_int_compare(Equal, target, parent, admitted, [], slow, [])
}

///|
fn populate_struct_view_entry(
  context : @milkir_native.InstructionContext,
  entry : @lowering.Value,
  base_offset : Int32,
  layout : StructViewLayout,
  word : @lowering.Value,
  identity : @lowering.Value,
  fields : @lowering.Value,
  full_shape : @lowering.Value,
  payload : @lowering.Value,
) -> Unit {
  heap_store(context, entry, base_offset + layout.view_reference, word, I64)
  heap_store(context, entry, base_offset + layout.view_identity, identity, I32)
  heap_store(context, entry, base_offset + layout.view_fields, fields, I32)
  heap_store(context, entry, base_offset + layout.view_shape, full_shape, I64)
  heap_store(context, entry, base_offset + layout.view_payload, payload, Ptr64)
}

///|
/// Resolve a cold struct view miss directly from canonical identity pages and
/// immutable `GcTypeLayout` descriptors when runtime verification is inactive.
/// Only typed objects whose header identity matches their live runtime type
/// publish into `GcStructViewCache` (clamping cached field prefixes to 16);
/// every mismatch or transitive supertype falls back to the runtime helper.
fn populate_struct_view_on_miss(
  context : @milkir_native.InstructionContext,
  layout : StructViewLayout,
  heap_layout : InlineHeapLayout,
  pages_offset : Int32,
  heap : @lowering.Value,
  word : @lowering.Value,
  entry : @lowering.Value,
  query : StructViewQuery,
  resolved : @lowering.Block,
  slow : @lowering.Block,
) -> Unit {
  let control = heap_load(context, heap, heap_layout.allocation_control, Ptr64)
  view_guard_nonzero(context, control, slow)
  let enabled = context.emit(
      IntBinaryImmediate(And, 1UL),
      [heap_load(context, control, heap_layout.control_enabled, I32)],
      [I32],
    )[0]
  view_guard_immediate(context, Equal, enabled, 1UL, slow)
  let vmctx = context.environment()[0]
  view_guard_immediate(
    context,
    SignedGreaterThan,
    heap_load(context, vmctx, layout.type_count_offset, I32),
    query.type_index.to_uint64(),
    slow,
  )
  let ids = heap_load(context, vmctx, layout.type_ids_offset, Ptr64)
  view_guard_nonzero(context, ids, slow)
  let target = heap_load(context, ids, query.type_index * 4, I32)
  view_guard_immediate(context, SignedGreaterOrEqual, target, 0UL, slow)
  let slot_ptr = decode_canonical_identity_slot(
    context, heap, heap_layout, pages_offset, word, slow,
  )
  let offset = heap_load(context, slot_ptr, heap_layout.page_offsets, I32)
  view_guard_immediate(context, SignedGreaterOrEqual, offset, 0UL, slow)
  let actual = heap_load(context, slot_ptr, heap_layout.page_types, I32)
  let layout_cap = heap_load(context, heap, heap_layout.layout_capacity, I32)
  heap_cast_guard(context, UnsignedLessThan, actual, layout_cap, slow)
  let offset_wide = context.emit(Convert(I64ExtendI32(Unsigned)), [offset], [
      I64,
    ])[0]
  let heap_used = heap_load(context, heap, heap_layout.size, I64)
  heap_cast_guard(
    context,
    UnsignedLessOrEqual,
    heap_add(context, offset_wide, heap_layout.header_size, I64),
    heap_used,
    slow,
  )
  let data = heap_load(context, heap, heap_layout.data, Ptr64)
  view_guard_nonzero(context, data, slow)
  let header = context.emit(PointerOffset, [data, offset_wide], [Ptr64])[0]
  let kind_byte = context.emit(
      Load(
        LoadSpec(
          W8,
          Unsigned,
          I32,
          heap_layout.header_kind.to_int64().reinterpret_as_uint64(),
          Little,
          None,
        ),
      ),
      [header],
      [I32],
    )[0]
  view_guard_immediate(
    context,
    Equal,
    kind_byte,
    heap_layout.struct_kind.to_uint64(),
    slow,
  )
  let reserved = heap_load(context, header, heap_layout.header_reserved, I64)
  let actual_fields = context.emit(Convert(I32WrapI64), [reserved], [I32])[0]
  let encoded_actual = context.emit(
      Convert(I32WrapI64),
      [
        context.emit(IntShiftImmediate(UnsignedShiftRight, 32), [reserved], [
          I64,
        ])[0],
      ],
      [I32],
    )[0]
  heap_cast_guard(
    context,
    Equal,
    encoded_actual,
    heap_add(context, actual, 1, I32),
    slow,
  )
  let layouts = heap_load(context, heap, heap_layout.layouts, Ptr64)
  view_guard_nonzero(context, layouts, slow)
  let descriptor = heap_load(
    context,
    heap_index(context, layouts, actual, 3),
    0,
    Ptr64,
  )
  view_guard_nonzero(context, descriptor, slow)
  let desc_kind = heap_load(context, descriptor, heap_layout.layout_kind, I32)
  view_guard_immediate(
    context,
    Equal,
    desc_kind,
    heap_layout.struct_kind.to_uint64(),
    slow,
  )
  let desc_count = heap_load(context, descriptor, heap_layout.layout_count, I32)
  heap_cast_guard(context, Equal, desc_count, actual_fields, slow)
  view_guard_immediate(
    context,
    if query.exact_type {
      Equal
    } else {
      SignedGreaterOrEqual
    },
    actual_fields,
    query.fields.to_uint64(),
    slow,
  )
  let full_shape = heap_load(context, descriptor, heap_layout.layout_shape, I64)
  let prefix_shape = if query.exact_type || query.fields == 16 {
    full_shape
  } else {
    context.emit(
      IntBinaryImmediate(And, (1UL << (query.fields * 4)) - 1UL),
      [full_shape],
      [I64],
    )[0]
  }
  view_guard_immediate(context, Equal, prefix_shape, query.shape, slow)
  if query.exact_type {
    heap_cast_guard(context, Equal, actual, target, slow)
  } else {
    let publish = context.create_block([])
    let subtype = context.create_block([])
    context.branch_int_compare(Equal, actual, target, publish, [], subtype, [])
    context.switch_to_block(subtype)
    guard_immediate_subtype_parent(
      context, vmctx, layout, actual, target, publish, slow,
    )
    context.switch_to_block(publish)
  }
  let cached_fields = if query.exact_type {
    actual_fields
  } else {
    // `0 <= query.fields <= actual_fields <= INT32_MAX`, so `16 - actual_fields`
    // cannot underflow signed i32. Clamp to 16 with arithmetic shifts instead
    // of `Select` so read projections remain select-free.
    let diff = context.emit(
        IntBinary(Sub),
        [i32_immediate(context, 16), actual_fields],
        [I32],
      )[0]
    let mask = context.emit(IntShiftImmediate(SignedShiftRight, 31), [diff], [
        I32,
      ])[0]
    let delta = context.emit(IntBinary(And), [diff, mask], [I32])[0]
    context.emit(IntBinary(Add), [actual_fields, delta], [I32])[0]
  }
  let payload = context.emit(
      PointerOffset,
      [
        header,
        context.emit(I64Const(heap_layout.header_size.to_uint64()), [], [I64])[0],
      ],
      [Ptr64],
    )[0]
  populate_struct_view_entry(
    context,
    entry,
    layout.struct_views,
    layout,
    word,
    actual,
    cached_fields,
    full_shape,
    payload,
  )
  context.jump(resolved, [payload])
}

///|
/// Publish and consume a physical prefix under the object's actual identity.
/// Exact types and a current immediate-parent relation can use that prefix;
/// transitive relations retain the complete helper. No nominal result is cached.
/// Every miss and verifier mode keeps the trapping accessor and borrow epoch.
fn inline_cached_struct_projection(
  context : @milkir_native.InstructionContext,
  environment : Environment,
  layout : StructViewLayout,
  type_index : Int32,
  shape : UInt64,
  fields : Int32,
  exact_type~ : Bool,
) -> Unit {
  let slow = context.create_block([])
  let ready = context.create_block([Ptr64])
  let populate_on_miss = environment.inline_heap is Some(_) &&
    environment.heap_cast_pages is Some(_) &&
    environment.projection_budget >= 3 &&
    type_index >= 0
  let view = checked_cached_struct_view(
    context,
    environment,
    layout,
    type_index,
    shape,
    fields,
    slow,
    exact_type~,
    populate_on_miss~,
  )
  context.jump(ready, [view])
  context.switch_to_block(slow)
  let result = emit_struct_data(context, environment, type_index, shape, fields)
  context.jump(ready, [result])
  context.switch_to_block(ready)
  context.forward_results(context.block_parameters(ready))
}

///|
fn checked_cached_struct_view(
  context : @milkir_native.InstructionContext,
  environment : Environment,
  layout : StructViewLayout,
  type_index : Int32,
  shape : UInt64,
  fields : Int32,
  slow : @lowering.Block,
  exact_type~ : Bool,
  cast_exact~ : Bool = false,
  populate_on_miss~ : Bool = false,
) -> @lowering.Value {
  let query : StructViewQuery = { type_index, shape, fields, exact_type, }
  let heap = context.emit(
      EnvironmentField(environment.gc_heap_field.unwrap(), Mutable),
      context.environment(),
      [Ptr64],
    )[0]
  view_guard_nonzero(context, heap, slow)
  let ref_pointer = context.emit(GcRefAddress, context.operands(), [Ptr64])[0]
  view_guard_nonzero(context, ref_pointer, slow)
  let word = context.emit(Convert(Bitcast(Ptr64, I64)), [ref_pointer], [I64])[0]
  let slot = context.emit(
      IntBinaryImmediate(And, ((1UL << layout.view_bits) - 1UL) << 1),
      [word],
      [I64],
    )[0]
  let entry = heap_index_wide(context, heap, slot, 4)
  let base_offset = layout.struct_views
  let cached = heap_load(
    context,
    entry,
    base_offset + layout.view_reference,
    I64,
  )
  let matched = context.create_block([])
  let resolved = if populate_on_miss {
    let resolved = context.create_block([Ptr64])
    let miss = context.create_block([])
    context.branch_int_compare(Equal, cached, word, matched, [], miss, [])
    context.switch_to_block(miss)
    populate_struct_view_on_miss(
      context,
      layout,
      environment.inline_heap.unwrap(),
      environment.heap_cast_pages.unwrap(),
      heap,
      word,
      entry,
      query,
      resolved,
      slow,
    )
    Some(resolved)
  } else {
    context.branch_int_compare(Equal, cached, word, matched, [], slow, [])
    None
  }
  context.switch_to_block(matched)
  view_guard_immediate(
    context,
    if exact_type {
      Equal
    } else {
      UnsignedGreaterOrEqual
    },
    heap_load(context, entry, base_offset + layout.view_fields, I32),
    fields.to_uint64(),
    slow,
  )
  let actual_shape = heap_load(
    context,
    entry,
    base_offset + layout.view_shape,
    I64,
  )
  let prefix_shape = if exact_type || fields == 16 {
    actual_shape
  } else {
    context.emit(
      IntBinaryImmediate(And, (1UL << (fields * 4)) - 1UL),
      [actual_shape],
      [I64],
    )[0]
  }
  view_guard_immediate(context, Equal, prefix_shape, shape, slow)
  let vmctx = context.environment()[0]
  let ids = heap_load(context, vmctx, layout.type_ids_offset, Ptr64)
  let count = heap_load(context, vmctx, layout.type_count_offset, I32)
  view_guard_nonzero(context, ids, slow)
  view_guard_immediate(
    context,
    SignedGreaterThan,
    count,
    type_index.to_uint64(),
    slow,
  )
  let identity = heap_load(context, ids, type_index * 4, I32)
  let actual = heap_load(
    context,
    entry,
    base_offset + layout.view_identity,
    I32,
  )
  let admitted = context.create_block([])
  if exact_type {
    if cast_exact {
      // ref.cast consults the current registry even when the identities
      // match. A cleared registry or a rebound out-of-range ID must miss.
      let registry = heap_load(context, vmctx, layout.registry_offset, Ptr64)
      view_guard_nonzero(context, registry, slow)
      let type_count = heap_load(
        context,
        registry,
        layout.registry_type_count,
        I32,
      )
      let live = context.create_block([])
      context.branch_int_compare(
        UnsignedLessThan,
        identity,
        type_count,
        live,
        [],
        slow,
        [],
      )
      context.switch_to_block(live)
    }
    context.branch_int_compare(Equal, identity, actual, admitted, [], slow, [])
  } else {
    let subtype = context.create_block([])
    context.branch_int_compare(Equal, identity, actual, admitted, [], subtype, [])
    context.switch_to_block(subtype)
    guard_immediate_subtype_parent(
      context, vmctx, layout, actual, identity, admitted, slow,
    )
  }
  context.switch_to_block(admitted)
  let payload = heap_load(
    context,
    entry,
    base_offset + layout.view_payload,
    Ptr64,
  )
  if resolved is Some(join) {
    context.jump(join, [payload])
    context.switch_to_block(join)
    context.block_parameters(join)[0]
  } else {
    payload
  }
}

///|
fn emit_struct_data(
  context : @milkir_native.InstructionContext,
  environment : Environment,
  type_index : Int32,
  shape : UInt64,
  fields : Int32,
) -> @lowering.Value {
  context.emit_call_without_roots(
    NativeCall(
      External((environment.runtime_symbol)(GcStructData)),
      Signature([Ptr64, GcRef64, I32, I64, I32], [Ptr64]),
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
      context.emit(I64Const(shape), [], [I64])[0],
      i32_immediate(context, fields),
    ],
    [Ptr64],
  )[0]
}
