///|
/// Backward transfer for the volatile physical registers. A set bit below 32
/// denotes an X register; the upper half denotes the corresponding Q register.
#valtype
priv struct RegisterEffect {
  reads : UInt64
  writes : UInt64
}

///|
fn RegisterEffect::before(self : RegisterEffect, after : UInt64) -> UInt64 {
  self.reads | (after & self.writes.lnot())
}

///|
fn RegisterEffect::then(
  self : RegisterEffect,
  next : RegisterEffect,
) -> RegisterEffect {
  { reads: self.before(next.reads), writes: self.writes | next.writes, }
}

///|
fn volatile_bit(reg : @vcode.PhysicalReg, ty : @native.ValueType) -> UInt64 {
  guard is_allocatable(reg) else { return 0UL }
  match reg.class {
    Int if reg.id < 18 => 1UL << reg.id
    Int => 0UL
    // AAPCS64 preserves D8-D15 but not the high halves of Q8-Q15.
    _ if reg.id < 8 || reg.id > 15 || ty is V128 => 1UL << (32 + reg.id)
    _ => 0UL
  }
}

///|
fn location_bit(loc : @vcode.Location, ty : @native.ValueType) -> UInt64 {
  match loc {
    Register(reg) => volatile_bit(reg, ty)
    Stack(_) => 0UL
  }
}

///|
fn edit_effect(
  function : @vcode.Function[AArch64Inst],
  edits : ArrayView[@vcode.Edit],
) -> RegisterEffect {
  let mut reads = 0UL
  let mut writes = 0UL
  for edit in edits {
    let (value, from, to_) : (@vcode.Value, @vcode.Location, @vcode.Location) = match
      edit.kind {
      Spill(value~, reg~, slot~) => (value, Register(reg), Stack(slot))
      Reload(value~, slot~, reg~) => (value, Stack(slot), Register(reg))
      Move(value~, from~, to~) => (value, Register(from), Register(to))
      EdgeMove(value~, from~, to~, ..) => (value, from, to)
    }
    if from != to_ {
      reads = reads | location_bit(from, function.value_type(value).unwrap())
      writes = writes | location_bit(to_, V128)
    }
  }
  { reads, writes, }
}

///|
/// ABI materializations are parallel copies between ABI registers and value
/// homes. They bypass the individual operand assignments and instruction edits.
fn abi_register_effect(
  function : @vcode.Function[AArch64Inst],
  allocation : @vcode.Allocation,
  instruction : @vcode.Instruction,
  inst : AArch64Inst,
) -> RegisterEffect {
  let incoming = if is_function_input(inst) {
    function_input(inst)
  } else {
    incoming_call_result(inst)
  }
  if incoming is Some((ty, src, index)) {
    let reads = match src {
      CallRegister(reg) => volatile_bit(reg, ty)
      CallStack(_) => 0UL
    }
    return {
      reads,
      writes: location_bit(
        value_home(function, allocation, instruction, index),
        V128,
      ),
    }
  }
  let mut reads = 0UL
  for i in 0..<function.instruction_operand_count(instruction) {
    let value = function.instruction_operand_at(instruction, i).unwrap().value
    reads = reads |
      location_bit(
        allocation.value_location(value).unwrap(),
        function.value_type(value).unwrap(),
      )
  }
  let writes = match inst {
    OutgoingReg(_, reg) => volatile_bit(reg, V128)
    _ => 0UL
  }
  { reads, writes, }
}

///|
/// Compute block transfers once, including edge shuffles and spill edits.
/// Keep the suffix following each preserving call so loops need only iterate
/// the block masks, never rescan the instructions.
fn live_call_registers(
  function : @vcode.Function[AArch64Inst],
  allocation : @vcode.Allocation,
) -> Map[Int32, UInt64] {
  let empty : RegisterEffect = { reads: 0UL, writes: 0UL, }
  let blocks = function.block_count()
  let effects = Array::make(blocks, empty)
  let edges : Array[Array[(Int32, RegisterEffect)]] = Array::makei(blocks, _ => {
    []
  })
  let sites : Array[(Int32, Int32, RegisterEffect)] = []
  for block in 0..<blocks {
    let handle = function.layout_block_at(block).unwrap()
    for s in 0..<function.allocation_block_successor_count(block) {
      edges[block].push(
        (
          function.allocation_block_successor_at(block, s),
          edit_effect(function, allocation.edge_edits_at(handle, s)),
        ),
      )
    }
    let mut suffix = empty
    for i = function.allocation_block_instruction_count(block) - 1; i >= 0; {
      let id = function.allocation_block_instruction_at(block, i)
      let instruction = function.instruction_at(id).unwrap()
      let inst = function.instruction(instruction).unwrap()
      if is_abi_materialization(inst) {
        let same_group = if is_function_input(inst) {
          is_function_input
        } else if is_function_output(inst) {
          is_function_output
        } else {
          is_incoming_call_result
        }
        let mut group = empty
        let mut j = i
        while j >= 0 {
          let at = function
            .instruction_at(function.allocation_block_instruction_at(block, j))
            .unwrap()
          let kind = function.instruction(at).unwrap()
          guard same_group(kind) else { break }
          let one = abi_register_effect(function, allocation, at, kind)
          group = {
            reads: group.reads | one.reads,
            writes: group.writes | one.writes,
          }
          j -= 1
        }
        suffix = group.then(suffix)
        continue j
      }
      suffix = edit_effect(function, allocation.edits_at(instruction, After)).then(
        suffix,
      )
      if inst is PreserveLiveCall(_) {
        sites.push((id, block, suffix))
      }
      let mut reads = 0UL
      let mut writes = 0UL
      for reg in function.allocation_instruction_clobbers(id) {
        writes = writes | volatile_bit(reg, V128)
      }
      for index, operand in function.allocation_instruction_operands(id) {
        let loc = allocation.allocated_operand_location_at(id, index).unwrap()
        if loc.register() is Some(reg) {
          if !(operand.role is Def) {
            reads = reads |
              volatile_bit(
                reg,
                function.allocation_value_type_at(operand.vreg.id),
              )
          }
          if !(operand.role is Use) {
            writes = writes | volatile_bit(reg, V128)
          }
        }
      }
      suffix = RegisterEffect::{ reads, writes, }.then(suffix)
      suffix = edit_effect(function, allocation.edits_at(instruction, Before)).then(
        suffix,
      )
      continue i - 1
    }
    effects[block] = suffix
  }
  let live_in = Array::make(blocks, 0UL)
  let live_out = Array::make(blocks, 0UL)
  let mut changed = true
  while changed {
    changed = false
    for block = blocks - 1; block >= 0; block = block - 1 {
      let mut out = 0UL
      for (target, moves) in edges[block] {
        out = out | moves.before(live_in[target])
      }
      live_out[block] = out
      let input = effects[block].before(out)
      if input != live_in[block] {
        live_in[block] = input
        changed = true
      }
    }
  }
  let result = Map([])
  for (id, block, suffix) in sites {
    result[id] = suffix.before(live_out[block])
  }
  result
}

///|
fn call_save_size(mask : UInt64) -> Int32 {
  let ints = mask.to_uint().popcnt()
  (ints + 1) / 2 * 16 + (mask >> 32).popcnt() * 16
}

///|
/// Nest the call inside matching pushes and pops. SP is aligned at every
/// step and the frame pointer stays fixed while the runtime can suspend.
fn emit_preserving_call(
  buffer : CodeBuffer,
  mask : UInt64,
  target : @native.ExternalSymbol,
  argument : @vcode.PhysicalReg,
) -> Int32 {
  if mask == 0UL {
    emit_move(buffer, Ptr64, int_physical(0), argument)
    let offset = buffer.position()
    buffer.emit_word(0x94000000U)
    buffer.relocations.push(Relocation(offset, AArch64Call26, External(target)))
    return offset
  }
  let first = mask.ctz()
  let rest = mask & (mask - 1UL)
  let second = rest.ctz()
  let fp = first >= 32
  let pair = rest != 0UL && (second >= 32) == fp
  let (push, pop) = match (fp, pair) {
    (false, false) => (0xf81f0fe0U, 0xf84107e0U) // str/ldr X, 16-byte slot
    (true, false) => (0x3c9f0fe0U, 0x3cc107e0U) // str/ldr Q, 16-byte slot
    (false, true) => (0xa9bf03e0U, 0xa8c103e0U) // stp/ldp X, 16 bytes
    (true, true) => (0xadbf03e0U, 0xacc103e0U) // stp/ldp Q, 32 bytes
  }
  let fields = (first % 32).reinterpret_as_uint() |
    (if pair { (second % 32).reinterpret_as_uint() << 10 } else { 0U })
  buffer.emit_word(push | fields)
  let offset = emit_preserving_call(
    buffer,
    if pair {
      rest & (rest - 1UL)
    } else {
      rest
    },
    target,
    argument,
  )
  buffer.emit_word(pop | fields)
  offset
}
