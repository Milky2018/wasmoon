///|
fn resolve_edge_moves(
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  block : @vcode.Block,
  successor_index : Int32,
) -> @vcode.ResolvedMovePlan raise X64EmitError {
  @vcode.resolve_edge_moves(
    function,
    allocation,
    block,
    successor_index,
    int_transfer_scratch(),
    fp_transfer_scratch(),
  ) catch {
    error => raise InvalidParallelMove(cause=error)
  }
}

///|
fn emit_resolved_moves(
  buffer : CodeBuffer,
  frame : X64Frame,
  plan : @vcode.ResolvedMovePlan,
) -> Unit raise X64EmitError {
  @vcode.emit_resolved_moves(
    plan,
    buffer,
    frame,
    X64Frame::slot_offset,
    X64Frame::emergency_move_offset,
    emit_move,
    emit_stack_access,
    UnresolvedStackMove,
    MissingEmergencyMoveArea,
  )
}

///|
fn emit_edge_moves(
  buffer : CodeBuffer,
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  frame : X64Frame,
  block : @vcode.Block,
  successor_index : Int32,
) -> Unit raise X64EmitError {
  emit_resolved_moves(
    buffer,
    frame,
    resolve_edge_moves(function, allocation, block, successor_index),
  )
}

///|
fn threaded_branch_target(
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  target : @vcode.Block,
) -> @vcode.Block raise X64EmitError {
  @vcode.threaded_branch_target(
    function,
    allocation,
    target,
    Jump,
    int_transfer_scratch(),
    fp_transfer_scratch(),
  ) catch {
    error => raise InvalidParallelMove(cause=error)
  }
}

///|
// The caller emits CMP/TEST. Test its flags before edge moves can clobber them.
fn emit_conditional_edges(
  buffer : CodeBuffer,
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  frame : X64Frame,
  block : @vcode.Block,
  instruction : @vcode.Instruction,
  condition : X64Condition,
  next_block : @vcode.Block?,
) -> Unit raise X64EmitError {
  let layout = @vcode.plan_conditional_edges(
    function,
    allocation,
    block,
    instruction,
    next_block,
    Jump,
    int_transfer_scratch(),
    fp_transfer_scratch(),
    split_false_first=false,
  ) catch {
    error => raise InvalidParallelMove(cause=error)
  }
  let first_target = function.block_index(layout.first_target).unwrap()
  let second_target = function.block_index(layout.second_target).unwrap()
  let inverse = inverse_condition(condition)
  let first_condition = if layout.first_when_true { condition } else { inverse }
  let second_tail_max = layout.second_moves.steps.length() * 20 +
    (if layout.second_falls_through { 0 } else { 5 })
  if layout.direct_branch {
    buffer.x86_emit_jcc_rel32(
      raw_condition(first_condition),
      first_target,
      remaining_in_block_max=second_tail_max,
    )
  } else {
    let second_condition = if layout.first_when_true {
      inverse
    } else {
      condition
    }
    let opcode = x86_cond_to_jcc_opcode(raw_condition(second_condition))
    if layout.first_moves.steps.length() <= 6 {
      buffer.emit_byte(opcode - 0x10)
      let past_moves = buffer.position()
      buffer.emit_byte(0)
      emit_resolved_moves(buffer, frame, layout.first_moves)
      buffer.x86_emit_jmp_rel32(
        first_target,
        remaining_in_block_max=second_tail_max,
      )
      patch_relative_branch(
        buffer,
        past_moves,
        buffer.position(),
        8,
        next_instruction_offset=past_moves + 1,
      )
    } else {
      buffer.emit_byte(0x0F)
      buffer.emit_byte(opcode)
      let past_moves = buffer.position()
      emit_u32_le(buffer.encoder, 0)
      emit_resolved_moves(buffer, frame, layout.first_moves)
      buffer.x86_emit_jmp_rel32(
        first_target,
        remaining_in_block_max=second_tail_max,
      )
      patch_relative_branch(buffer, past_moves, buffer.position(), 32)
    }
  }
  emit_resolved_moves(buffer, frame, layout.second_moves)
  if !layout.second_falls_through {
    buffer.x86_emit_jmp_rel32(second_target, remaining_in_block_max=0)
  }
}

///|
fn emit_switch_compare(
  buffer : CodeBuffer,
  width : GprWidth,
  index : @vcode.PhysicalReg,
  bits : UInt64,
) -> Unit {
  if valid_int_compare_immediate(width, bits) {
    emit_int_compare_immediate(buffer, width, bits, index)
  } else {
    let scratch = @vcode.PhysicalReg(11, Int)
    emit_constant(buffer, width, scratch, bits)
    if width == W32 {
      buffer.encoder.x86_emit_gpr(Cmp, R32, index.id, scratch.id)
    } else {
      buffer.encoder.x86_emit_gpr(Cmp, R64, index.id, scratch.id)
    }
  }
}

///|
fn emit_switch_edges(
  buffer : CodeBuffer,
  function : @vcode.Function[X64Inst],
  allocation : @vcode.Allocation,
  frame : X64Frame,
  block : @vcode.Block,
  instruction : @vcode.Instruction,
  width : GprWidth,
  cases : Array[UInt64],
  index : @vcode.PhysicalReg,
) -> Unit raise X64EmitError {
  fn target(i : Int32) -> Int32 raise X64EmitError {
    let successor = function
      .instruction_successor_target(instruction, i)
      .unwrap()
    function
    .block_index(threaded_branch_target(function, allocation, successor))
    .unwrap()
  }
  fn jump(i : Int32) -> Unit raise X64EmitError {
    emit_edge_moves(buffer, function, allocation, frame, block, i)
    buffer.x86_emit_jmp_rel32(target(i))
  }
  // Wasm br_table supplies consecutive keys. Switches below twelve cases and
  // sparse keys use the direct comparison chain below.
  let dense = cases.length() >= 12 &&
    (for i, key in cases {
      if key != i.to_uint64() {
        break false
      }
    } nobreak {
      true
    })
  if dense {
    let default_index = cases.length()
    emit_switch_compare(buffer, width, index, default_index.to_uint64())
    let default_branch = if allocation
      .edge_edits_at(block, default_index)
      .is_empty() {
      buffer.x86_emit_jcc_rel32(RawHs, target(default_index))
      None
    } else {
      Some(buffer.emit_local_jcc(RawHs))
    }
    // Spill edits can put the index in r10. Copy it before loading the
    // table base into r11, and discard any stale upper bits of a W32 index.
    buffer.encoder.x86_emit_gpr(
      Mov,
      if width == W32 {
        R32
      } else {
        R64
      },
      10,
      index.id,
    )
    buffer.emit_byte(0x4C) // lea r11, [rip + disp32]
    buffer.emit_byte(0x8D)
    buffer.emit_byte(0x1D)
    let displacement = buffer.position()
    emit_u32_le(buffer.encoder, 0)
    buffer.encoder.x86_emit_movsxd_r64_m32_indexed(10, 11, 10, 2, 0)
    buffer.encoder.x86_emit_gpr(Add, R64, 11, 10)
    buffer.encoder.x86_emit_jmp_r64(11)
    let table = buffer.position()
    buffer.inline_data.push({
      offset: table,
      length: cases.length() * 4,
      width: 4,
    })
    buffer.patch_local_rel32(displacement, table)
    let stubs : Array[(Int32, Int32)] = []
    for i in 0..<cases.length() {
      let entry = buffer.position()
      emit_u32_le(buffer.encoder, 0)
      if allocation.edge_edits_at(block, i).is_empty() {
        buffer.add_x86_rel32_fixup(target(i), entry, table)
      } else {
        stubs.push((entry, i))
      }
    }
    for (entry, i) in stubs {
      patch_relative_branch(
        buffer,
        entry,
        buffer.position(),
        32,
        next_instruction_offset=table,
      )
      jump(i)
    }
    if default_branch is Some(branch) {
      buffer.patch_local_rel32(branch, buffer.position())
      jump(default_index)
    }
    return
  }
  let case_stubs : Array[(Int32, Int32)] = []
  for i, bits in cases {
    emit_switch_compare(buffer, width, index, bits)
    if allocation.edge_edits_at(block, i).is_empty() {
      buffer.x86_emit_jcc_rel32(RawEq, target(i))
    } else {
      case_stubs.push((buffer.emit_local_jcc(RawEq), i))
    }
  }
  jump(cases.length())
  for (branch, i) in case_stubs {
    buffer.patch_local_rel32(branch, buffer.position())
    jump(i)
  }
}
