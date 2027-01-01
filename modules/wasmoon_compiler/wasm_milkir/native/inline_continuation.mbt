// All offsets are checked by static assertions in guest_continuation.c
// and fiber.c. Only a managed park can establish a borrowed activation link.
// Neither side may branch to the managed entry after consuming ownership.

///|
const BODY_STORAGE : Int32 = 0

///|
const BODY_OWNER : Int32 = 8

///|
const BODY_NEXT : Int32 = 16

///|
const BODY_REFERENCE : Int32 = 40

///|
const BODY_SLOT : Int32 = 48

///|
const BODY_MARKED : Int32 = 52

///|
const BODY_CONTEXT : Int32 = 56

///|
const BODY_FIBER : Int32 = 72

///|
const BODY_INPUT_COUNT : Int32 = 112

///|
const BODY_SUSPEND_OUTPUTS : Int32 = 144

///|
const BODY_SUSPEND_COUNT : Int32 = 152

///|
const BODY_PREVIOUS : Int32 = 160

///|
const BODY_RESUMER_CONTEXT : Int32 = 168

///|
const BODY_HANDLERS : Int32 = 176

///|
const BODY_HANDLER_COUNT : Int32 = 184

///|
const BODY_OUTPUTS : Int32 = 192

///|
const BODY_EPOCH : Int32 = 264

///|
const BODY_PARENT_EXECUTION : Int32 = 272

///|
const BODY_CHILD_EXECUTION : Int32 = 280

///|
const BODY_CONTROL : Int32 = 288

///|
const BODY_FIBER_SLOT : Int32 = 296

///|
const BODY_RESOURCE_SLOT : Int32 = 304

///|
const BODY_CHILD_ACTIVATION : Int32 = 312

///|
const BODY_ACTIVATION_SLOT : Int32 = 320

///|
const BODY_GUEST_SLOT : Int32 = 328

///|
const BODY_PARENT_ACTIVATION : Int32 = 336

///|
const BODY_PARENT_FIBER : Int32 = 344

///|
const BODY_DEBUG_SLOT : Int32 = 352

///|
const BODY_INLINE_ACTIVE : Int32 = 364

///|
const BODY_MATCHED : Int32 = 368

///|
const BODY_HEAP_SLOT : Int32 = 376

///|
const BODY_SWITCH_HEAP : Int32 = 392

///|
const CONTROL_CALLER_JIT : Int32 = 0

///|
const CONTROL_RESUMER : Int32 = 8

///|
const CONTROL_PARKED_JIT : Int32 = 16

///|
const CONTROL_SPARE_STACK : Int32 = 56

///|
const CONTROL_STATE : Int32 = 104

///|
const CONTROL_RESUME_VALUE : Int32 = 112

///|
const CONTROL_PARKED_ACTIVATION : Int32 = 136

///|
const STORAGE_BODIES : Int32 = 0

///|
const STORAGE_COUNT : Int32 = 8

///|
const STORAGE_GENERATION : Int32 = 20

///|
const STORAGE_LIVE : Int32 = 24

///|
const EXEC_SWITCH_BODY : Int32 = 128

///|
const EXEC_SWITCH_EPOCH : Int32 = 136

///|
const EXEC_DEBUG_CURRENT : Int32 = 152

///|
const EXEC_DEBUG_PREVIOUS : Int32 = 156

///|
const EXEC_DETACHED : Int32 = 160

///|
const CTX_CONTINUATION_ARENA : Int32 = -192

///|
const CTX_TAG_COUNT : Int32 = -12

///|
const CTX_TAGS : Int32 = -72

///|
fn switch_bits(
  c : @milkir_native.InstructionContext,
  ptr : @lowering.Value,
) -> @lowering.Value {
  c.emit_value(Convert(Bitcast(Ptr64, I64)), [ptr], I64)
}

///|
fn switch_tag(
  c : @milkir_native.InstructionContext,
  ctx : @lowering.Value,
  tag : @lowering.Value,
) -> @lowering.Value {
  let lookup = c.create_block([])
  let done = c.create_block([I32])
  c.branch_int_compare(
    UnsignedLessThan,
    tag,
    heap_load(c, ctx, CTX_TAG_COUNT, I32),
    lookup,
    [],
    done,
    [tag],
  )
  c.switch_to_block(lookup)
  let entry = heap_index(c, heap_load(c, ctx, CTX_TAGS, Ptr64), tag, 2)
  c.jump(done, [heap_load(c, entry, 0, I32)])
  c.switch_to_block(done)
  c.block_parameters(done)[0]
}

///|
/// Mirror the paired native_fiber_enter_guest / park_fiber transitions.
/// The resumer is still on its original stack and both activations share
/// poll controls. The raw transfer clobbers every allocatable register.
fn exchange_activation(
  c : @milkir_native.InstructionContext,
  ctx : @lowering.Value,
  body : @lowering.Value,
  parent : @lowering.Value,
  child : @lowering.Value,
  resuming~ : Bool,
) -> Unit {
  let zero = c.emit_value(I64Const(0UL), [], I64)
  let null = c.emit_value(NullPtr, [], Ptr64)
  let active = i32_immediate(c, if resuming { 1 } else { 0 })
  let parked = i32_immediate(c, if resuming { 0 } else { 1 })
  let control = heap_load(c, body, BODY_CONTROL, Ptr64)
  let current = heap_load(c, body, BODY_FIBER_SLOT, Ptr64)
  let resources = heap_load(c, body, BODY_RESOURCE_SLOT, Ptr64)
  let activation = heap_load(c, body, BODY_CHILD_ACTIVATION, Ptr64)
  let active_slot = heap_load(c, body, BODY_ACTIVATION_SLOT, Ptr64)
  let guest_slot = heap_load(c, body, BODY_GUEST_SLOT, Ptr64)
  let caller = heap_load(c, body, BODY_PARENT_FIBER, Ptr64)
  let debug = heap_load(c, body, BODY_DEBUG_SLOT, Ptr64)
  let fiber = heap_load(c, body, BODY_FIBER, Ptr64)
  let (source, target) = if resuming {
    (parent, child)
  } else {
    (child, parent)
  }
  if resuming {
    heap_store(
      c,
      body,
      BODY_PREVIOUS,
      heap_load(c, guest_slot, 0, Ptr64),
      Ptr64,
    )
    heap_store(c, body, BODY_NEXT, null, Ptr64)
    heap_store(
      c,
      resources,
      0,
      heap_index(c, body, i32_immediate(c, BODY_OWNER / 8), 3),
      Ptr64,
    )
    heap_store(c, control, CONTROL_RESUME_VALUE, zero, I64)
  } else {
    heap_store(c, resources, 0, null, Ptr64)
    heap_store(c, child, EXEC_SWITCH_EPOCH, zero, I64)
  }
  heap_store(c, body, BODY_OWNER, if resuming { caller } else { null }, Ptr64)
  heap_store(c, body, BODY_INLINE_ACTIVE, active, I32)
  heap_store(
    c,
    control,
    CONTROL_CALLER_JIT,
    if resuming {
      c.emit_value(I64Const(1UL), [], I64)
    } else {
      zero
    },
    I64,
  )
  heap_store(
    c,
    control,
    CONTROL_RESUMER,
    if resuming {
      caller
    } else {
      null
    },
    Ptr64,
  )
  heap_store(c, control, CONTROL_PARKED_JIT, parked, I32)
  heap_store(
    c,
    control,
    CONTROL_STATE,
    i32_immediate(c, if resuming { 1 } else { 2 }),
    I32,
  )
  heap_store(
    c,
    control,
    CONTROL_PARKED_ACTIVATION,
    if resuming {
      null
    } else {
      activation
    },
    Ptr64,
  )
  heap_store(
    c,
    child,
    EXEC_SWITCH_BODY,
    if resuming {
      body
    } else {
      null
    },
    Ptr64,
  )
  heap_store(c, child, EXEC_DETACHED, parked, I32)
  heap_store(
    c,
    child,
    if resuming {
      EXEC_DEBUG_PREVIOUS
    } else {
      EXEC_DEBUG_CURRENT
    },
    heap_load(c, debug, 0, I32),
    I32,
  )
  heap_store(
    c,
    debug,
    0,
    heap_load(
      c,
      child,
      if resuming {
        EXEC_DEBUG_CURRENT
      } else {
        EXEC_DEBUG_PREVIOUS
      },
      I32,
    ),
    I32,
  )
  heap_store(
    c,
    target,
    @layout.PollLayoutField::Controls.offset(),
    heap_load(c, source, @layout.PollLayoutField::Controls.offset(), Ptr64),
    Ptr64,
  )
  heap_store(c, source, @layout.PollLayoutField::Controls.offset(), null, Ptr64)
  heap_store(c, ctx, @layout.PollLayoutField::Execution.offset(), target, Ptr64)
  heap_store(
    c,
    active_slot,
    0,
    if resuming {
      activation
    } else {
      heap_load(c, body, BODY_PARENT_ACTIVATION, Ptr64)
    },
    Ptr64,
  )
  heap_store(
    c,
    guest_slot,
    0,
    if resuming {
      body
    } else {
      heap_load(c, body, BODY_PREVIOUS, Ptr64)
    },
    Ptr64,
  )
  heap_store(c, current, 0, if resuming { fiber } else { caller }, Ptr64)
  c.emit_call(
    NativeCall(
      StackExchange(resuming~),
      Signature([Ptr64], []),
      Platform,
      @native_types.CallBehavior::conservative(),
    ),
    [fiber],
    [],
  )
  |> ignore
}

///|
fn inline_resume(
  c : @milkir_native.InstructionContext,
  environment : Environment,
  reference : @lowering.Value,
  input : @lowering.Value,
  words : Int32,
  descriptors : @lowering.Value,
  handlers : Int32,
  output : @lowering.Value,
  slow : @lowering.Block,
  done : @lowering.Block,
) -> Unit {
  let ctx = c.environment()[0]
  let parent = heap_load(
    c,
    ctx,
    @layout.PollLayoutField::Execution.offset(),
    Ptr64,
  )
  view_guard_nonzero(c, parent, slow)
  let epoch = heap_load(c, parent, EXEC_SWITCH_EPOCH, I64)
  view_guard_immediate(c, NotEqual, epoch, 0UL, slow)
  let arena = heap_load(c, ctx, CTX_CONTINUATION_ARENA, Ptr64)
  view_guard_nonzero(c, arena, slow)
  let storage = heap_load(c, arena, 8, Ptr64)
  view_guard_nonzero(c, storage, slow)
  let bits = switch_bits(c, c.emit_value(GcRefAddress, [reference], Ptr64))
  let encoded = c.emit_value(
    IntBinaryImmediate(Xor, 0xffffffffffffffffUL),
    [bits],
    I64,
  )
  let high = c.emit_value(
    IntShiftImmediate(UnsignedShiftRight, 32),
    [encoded],
    I64,
  )
  let slot = c.emit_value(Convert(I32WrapI64), [high], I32)
  heap_cast_guard(
    c,
    UnsignedLessThan,
    slot,
    heap_load(c, storage, STORAGE_COUNT, I32),
    slow,
  )
  let body = heap_load(
    c,
    heap_index(c, heap_load(c, storage, STORAGE_BODIES, Ptr64), slot, 3),
    0,
    Ptr64,
  )
  view_guard_nonzero(c, body, slow)
  heap_cast_guard(c, Equal, bits, heap_load(c, body, BODY_REFERENCE, I64), slow)
  heap_cast_guard(c, Equal, epoch, heap_load(c, body, BODY_EPOCH, I64), slow)
  heap_cast_guard(
    c,
    Equal,
    switch_bits(c, parent),
    heap_load(c, body, BODY_PARENT_EXECUTION, I64),
    slow,
  )
  heap_cast_guard(
    c,
    Equal,
    switch_bits(c, ctx),
    heap_load(c, body, BODY_CONTEXT, I64),
    slow,
  )
  view_guard_immediate(
    c,
    Equal,
    heap_load(c, body, BODY_INPUT_COUNT, I32),
    0UL,
    slow,
  )
  view_guard_immediate(
    c,
    Equal,
    heap_load(c, body, BODY_SUSPEND_COUNT, I32),
    words.to_uint64(),
    slow,
  )
  // The epoch and parent checks must dominate every borrowed pointer load.
  for
    (slot_offset, expected) in [
      (BODY_ACTIVATION_SLOT, BODY_PARENT_ACTIVATION),
      (BODY_FIBER_SLOT, BODY_PARENT_FIBER),
      (BODY_HEAP_SLOT, BODY_SWITCH_HEAP),
    ] {
    heap_cast_guard(
      c,
      Equal,
      heap_load(c, heap_load(c, body, slot_offset, Ptr64), 0, I64),
      heap_load(c, body, expected, I64),
      slow,
    )
  }
  view_guard_immediate(
    c,
    Equal,
    heap_load(c, heap_load(c, body, BODY_RESOURCE_SLOT, Ptr64), 0, I64),
    0UL,
    slow,
  )
  let control = heap_load(c, body, BODY_CONTROL, Ptr64)
  view_guard_immediate(
    c,
    Equal,
    heap_load(c, control, CONTROL_PARKED_JIT, I32),
    1UL,
    slow,
  )
  view_guard_immediate(
    c,
    Equal,
    heap_load(c, control, CONTROL_STATE, I32),
    2UL,
    slow,
  )
  let child = heap_load(c, body, BODY_CHILD_EXECUTION, Ptr64)
  if words > 0 {
    let dest = heap_load(c, body, BODY_SUSPEND_OUTPUTS, Ptr64)
    for i in 0..<words {
      heap_store(c, dest, i * 8, heap_load(c, input, i * 8, I64), I64)
    }
  }
  heap_store(c, body, BODY_REFERENCE, c.emit_value(I64Const(0UL), [], I64), I64)
  let live = heap_load(c, storage, STORAGE_LIVE, I32)
  heap_store(
    c,
    storage,
    STORAGE_LIVE,
    c.emit_value(IntBinaryImmediate(Sub, 1UL), [live], I32),
    I32,
  )
  heap_store(c, body, BODY_RESUMER_CONTEXT, ctx, Ptr64)
  heap_store(c, body, BODY_HANDLERS, descriptors, Ptr64)
  heap_store(c, body, BODY_HANDLER_COUNT, i32_immediate(c, handlers), I32)
  heap_store(c, body, BODY_OUTPUTS, output, Ptr64)
  heap_store(c, body, BODY_MATCHED, i32_immediate(c, -1), I32)
  exchange_activation(c, ctx, body, parent, child, resuming=true)
  // A return, trap, host event or forwarded effect still belongs to the driver.
  let matched = heap_load(c, body, BODY_MATCHED, I32)
  let finish = c.create_block([])
  c.branch_int_compare_immediate(
    Equal,
    matched,
    0xffffffffUL,
    finish,
    [],
    done,
    [matched],
  )
  c.switch_to_block(finish)
  c.jump(
    done,
    continuation_call(c, environment, ContResumeFinish, [], [], [I32]),
  )
}

///|
fn inline_suspend(
  c : @milkir_native.InstructionContext,
  environment : Environment,
  tag : Int32,
  input : @lowering.Value,
  words : Int32,
  output : @lowering.Value,
  output_words : Int32,
  slow : @lowering.Block,
  done : @lowering.Block,
) -> Unit {
  let ctx = c.environment()[0]
  let child = heap_load(
    c,
    ctx,
    @layout.PollLayoutField::Execution.offset(),
    Ptr64,
  )
  view_guard_nonzero(c, child, slow)
  let body = heap_load(c, child, EXEC_SWITCH_BODY, Ptr64)
  view_guard_nonzero(c, body, slow)
  view_guard_immediate(
    c,
    Equal,
    heap_load(c, body, BODY_INLINE_ACTIVE, I32),
    1UL,
    slow,
  )
  heap_cast_guard(
    c,
    Equal,
    switch_bits(c, child),
    heap_load(c, body, BODY_CHILD_EXECUTION, I64),
    slow,
  )
  heap_cast_guard(
    c,
    Equal,
    switch_bits(c, ctx),
    heap_load(c, body, BODY_CONTEXT, I64),
    slow,
  )
  for
    (slot_offset, expected) in [
      (BODY_ACTIVATION_SLOT, BODY_CHILD_ACTIVATION),
      (BODY_FIBER_SLOT, BODY_FIBER),
    ] {
    heap_cast_guard(
      c,
      Equal,
      heap_load(c, heap_load(c, body, slot_offset, Ptr64), 0, I64),
      heap_load(c, body, expected, I64),
      slow,
    )
  }
  heap_cast_guard(
    c,
    Equal,
    switch_bits(c, body),
    heap_load(c, heap_load(c, body, BODY_GUEST_SLOT, Ptr64), 0, I64),
    slow,
  )
  let owner = heap_index(c, body, i32_immediate(c, BODY_OWNER / 8), 3)
  heap_cast_guard(
    c,
    Equal,
    switch_bits(c, owner),
    heap_load(c, heap_load(c, body, BODY_RESOURCE_SLOT, Ptr64), 0, I64),
    slow,
  )
  view_guard_immediate(
    c,
    Equal,
    heap_load(
      c,
      heap_load(c, body, BODY_CONTROL, Ptr64),
      CONTROL_SPARE_STACK,
      I64,
    ),
    0UL,
    slow,
  )
  let heap = heap_load(c, body, BODY_SWITCH_HEAP, I64)
  heap_cast_guard(
    c,
    Equal,
    heap,
    heap_load(c, heap_load(c, body, BODY_HEAP_SLOT, Ptr64), 0, I64),
    slow,
  )
  // With a matching heap the body registration traces the entire parked
  // activation. Heapless stacks still need the managed root checks.
  let ready = c.create_block([])
  let heapless = c.create_block([])
  c.branch_int_compare_immediate(Equal, heap, 0UL, heapless, [], ready, [])
  c.switch_to_block(heapless)
  // Exception reference, function frame chain and explicit root scopes.
  for offset in [16, 104, 112] {
    view_guard_immediate(c, Equal, heap_load(c, child, offset, I64), 0UL, slow)
  }
  // Exception payload, spilled locals and scratch root counts.
  for offset in [40, 56, 88] {
    view_guard_immediate(c, Equal, heap_load(c, child, offset, I32), 0UL, slow)
  }
  c.jump(ready, [])
  c.switch_to_block(ready)
  let storage = heap_load(c, body, BODY_STORAGE, Ptr64)
  let generation = heap_load(c, storage, STORAGE_GENERATION, I32)
  view_guard_immediate(c, UnsignedLessThan, generation, 0x7fffffffUL, slow)
  let effect = switch_tag(c, ctx, i32_immediate(c, tag))
  let count = heap_load(c, body, BODY_HANDLER_COUNT, I32)
  let scan = c.create_block([I32, Ptr64])
  c.jump(scan, [i32_immediate(c, 0), heap_load(c, body, BODY_HANDLERS, Ptr64)])
  c.switch_to_block(scan)
  let params = c.block_parameters(scan)
  let index = params[0]
  let descriptor = params[1]
  heap_cast_guard(c, UnsignedLessThan, index, count, slow)
  let next = c.create_block([])
  let check = c.create_block([])
  c.branch_int_compare_immediate(
    Equal,
    heap_load(c, descriptor, 8, I64),
    0UL,
    check,
    [],
    next,
    [],
  )
  c.switch_to_block(check)
  let found = c.create_block([])
  let candidate = switch_tag(c, ctx, heap_load(c, descriptor, 0, I32))
  c.branch_int_compare(Equal, candidate, effect, found, [], next, [])
  c.switch_to_block(next)
  c.jump(scan, [
    c.emit_value(IntBinaryImmediate(Add, 1UL), [index], I32),
    heap_index(c, descriptor, i32_immediate(c, 3), 3),
  ])
  c.switch_to_block(found)
  let region = heap_index(
    c,
    heap_load(c, body, BODY_OUTPUTS, Ptr64),
    heap_load(c, descriptor, 16, I32),
    3,
  )
  let slot = c.emit_value(
    Convert(I64ExtendI32(Unsigned)),
    [heap_load(c, body, BODY_SLOT, I32)],
    I64,
  )
  let wide = c.emit_value(Convert(I64ExtendI32(Unsigned)), [generation], I64)
  let low = c.emit_value(IntShiftImmediate(ShiftLeft, 1), [wide], I64)
  let encoded = c.emit_value(IntAddShiftedLeft(32), [low, slot], I64)
  let reference = c.emit_value(
    IntBinaryImmediate(Xor, 0xffffffffffffffffUL),
    [encoded],
    I64,
  )
  for i in 0..<words {
    heap_store(c, region, i * 8, heap_load(c, input, i * 8, I64), I64)
  }
  heap_store(c, region, words * 8, reference, I64)
  let live = heap_load(c, storage, STORAGE_LIVE, I32)
  heap_store(
    c,
    storage,
    STORAGE_GENERATION,
    c.emit_value(IntBinaryImmediate(Add, 1UL), [generation], I32),
    I32,
  )
  heap_store(
    c,
    storage,
    STORAGE_LIVE,
    c.emit_value(IntBinaryImmediate(Add, 1UL), [live], I32),
    I32,
  )
  heap_store(c, body, BODY_REFERENCE, reference, I64)
  heap_store(c, body, BODY_MARKED, i32_immediate(c, 0), I32)
  heap_store(c, body, BODY_SUSPEND_OUTPUTS, output, Ptr64)
  heap_store(c, body, BODY_SUSPEND_COUNT, i32_immediate(c, output_words), I32)
  heap_store(c, body, BODY_MATCHED, index, I32)
  exchange_activation(
    c,
    ctx,
    body,
    heap_load(c, body, BODY_PARENT_EXECUTION, Ptr64),
    child,
    resuming=false,
  )
  let finish = c.create_block([])
  c.branch_int_compare_immediate(
    Equal,
    heap_load(c, body, BODY_INLINE_ACTIVE, I32),
    1UL,
    done,
    [],
    finish,
    [],
  )
  c.switch_to_block(finish)
  continuation_call(c, environment, ContFinish, [], [], []) |> ignore
  c.jump(done, [])
}
