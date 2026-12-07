///|
/// Size of the public entry sequence that acquires the bound countdown.
const COUNTDOWN_ENTRY : Int64 = 16L

///|
const INVALIDATE_COUNTDOWN : UInt32 = 0x1280000cU // movn w12, #0

///|
/// Opt-in internal calling convention. The embedding supplies the same bound
/// context in x0 on every participating edge, with exclusive guest access to
/// its countdown. The ABI must leave x12 and x13 out of argument/result
/// locations. Only targets already emitted with this convention may be accepted.
pub(all) struct CountdownCalls {
  binding_offset : Int32
  leaf : Bool
  accepts : (@native.CodeSymbol) -> Bool
}

///|
fn admit_countdown(
  function : @vcode.Function[AArch64Inst],
  allocation : @vcode.Allocation,
  calls : CountdownCalls,
) -> Bool {
  let mut has_counter = false
  let mut shared_edges = 0
  let mut ordinary_edges = 0
  for i in 0..<function.instruction_count() {
    match function.instruction(function.instruction_at(i).unwrap()).unwrap() {
      BranchBoundCounter(offset) => {
        if offset != calls.binding_offset || offset < -256 || offset >= 0 {
          return false
        }
        has_counter = true
      }
      InternalCall(target, _, _) =>
        if (calls.accepts)(target) {
          shared_edges += 1
        } else {
          ordinary_edges += 1
        }
      InternalCallIndirect(_, _) => ordinary_edges += 1
      ReturnsTwicePlatformCall(_, _) => return false
      _ => ()
    }
  }
  // Scan allocated homes, instruction operands and edge edits.
  // Ordinary calls invalidate the pair. Avoid paying for refills and larger
  // poll sites in callers with fewer than one sharing edge per two breaks.
  has_counter &&
  (calls.leaf || (shared_edges > 0 && shared_edges * 2 >= ordinary_edges)) &&
  @vcode.used_callee_saved_registers(function, allocation, r => {
    r.class is Int && (r.id == 12 || r.id == 13)
  }).is_empty()
}

///|
/// The backing word is authoritative at every trap, call and suspension.
/// Negative cache state requires rebinding. Zero can stay cached until reentry.
fn emit_bound_counter(
  buffer : CodeBuffer,
  function : @vcode.Function[AArch64Inst],
  allocation : @vcode.Allocation,
  frame : AArch64Frame,
  block : @vcode.Block,
  instruction : @vcode.Instruction,
  next_block : @vcode.Block?,
  context : @vcode.PhysicalReg,
  offset : Int32,
) -> Unit raise AArch64EmitError {
  // Standalone VCode can use the operation without joining the convention.
  // IP0 and IP1 are instruction-local scratch in that case.
  let shared = buffer.countdown_calls is Some(_)
  let budget = if shared { 12U } else { 17U }
  let address = if shared { 13U } else { 16U }
  let reload = buffer.new_label()
  let charge = buffer.new_label()
  let done = buffer.new_label()
  let due = buffer.new_label()
  let target = fn(index : Int32) -> @vcode.Block raise AArch64EmitError {
    threaded_branch_target(
      function,
      allocation,
      function.instruction_successor_at(instruction, index).unwrap().target,
    )
  }
  let done_block = target(1)
  let done_moves = resolve_edge_moves(function, allocation, block, 1)
  if shared {
    if done_moves.steps.is_empty() {
      buffer.emit_branch(done_block, 19, 0x34000000U | budget)
    } else {
      buffer.emit_label_branch(done, 19, 0x34000000U | budget)
    }
    buffer.emit_word(0x7100041fU | (budget << 5)) // cmp budget, #1
    buffer.emit_label_branch(reload, 19, 0x5400000dU) // b.le
  } else {
    buffer.emit_label_branch(reload, 26, AARCH64_BRANCH)
  }
  buffer.bind_label(charge)
  buffer.emit_word(0x51000400U | (budget << 5) | budget) // sub budget, budget, #1
  buffer.emit_word(0xb9000000U | (address << 5) | budget) // str budget, [address]
  buffer.bind_label(done)
  emit_resolved_moves(buffer, frame, done_moves)
  if next_block != Some(done_block) {
    buffer.emit_branch(done_block, 26, AARCH64_BRANCH)
  }
  buffer.cold_counters.push(fn(buffer) raise AArch64EmitError {
    buffer.bind_label(reload)
    emit_negative_scalar_load(
      buffer,
      0xf9400000U,
      context,
      int_physical(address.reinterpret_as_int()),
      offset.to_int64(),
    )
    buffer.emit_label_branch(due, 19, 0xb4000000U | address) // cbz address, due
    buffer.emit_word(0xb9400000U | (address << 5) | budget) // ldr budget, [address]
    buffer.emit_word(0x7100041fU | (budget << 5))
    buffer.emit_label_branch(charge, 19, 0x5400000cU) // b.gt
    buffer.emit_label_branch(done, 19, 0x54000001U) // b.ne
    buffer.bind_label(due)
    emit_edge_moves(buffer, function, allocation, frame, block, 0)
    buffer.emit_branch(target(0), 26, AARCH64_BRANCH)
  })
}
