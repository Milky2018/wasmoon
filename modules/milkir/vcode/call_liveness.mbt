///|
/// Backward transfer for volatile physical registers across a single block or
/// suffix. A set bit below 32 denotes an integer register; the upper 32 bits
/// denote an FP/vector register.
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
#derive(Eq, Debug)
pub(all) enum AbiTransferGroupKind {
  FunctionInput
  FunctionOutput
  IncomingCallResult
}

///|
pub(all) enum AbiTransferRole {
  Incoming(
    ty~ : @native.ValueType,
    source~ : CallArgumentLocation,
    operand_index~ : Int32,
  )
  OutgoingReg(PhysicalReg)
  Other
}

///|
/// Compute live volatile physical-register bitmasks immediately after each
/// preserving call instruction using a whole-CFG backward dataflow fixed point.
pub fn[Inst] live_call_registers(
  function : Function[Inst],
  allocation : Allocation,
  volatile_bit : (PhysicalReg, @native.ValueType) -> UInt64,
  abi_group : (Inst) -> AbiTransferGroupKind?,
  abi_role : (Inst) -> AbiTransferRole,
  is_preserving_call : (Inst) -> Bool,
) -> Map[Int32, UInt64] {
  fn location_bit(loc : Location, ty : @native.ValueType) -> UInt64 {
    match loc {
      Register(reg) => volatile_bit(reg, ty)
      Stack(_) => 0UL
    }
  }
  fn single_edit_effect(edit : Edit) -> RegisterEffect {
    let (value, from, to_) : (Value, Location, Location) = match edit.kind {
      Spill(value~, reg~, slot~) => (value, Register(reg), Stack(slot))
      Reload(value~, slot~, reg~) => (value, Stack(slot), Register(reg))
      Move(value~, from~, to~) => (value, Register(from), Register(to))
      EdgeMove(value~, from~, to~, ..) => (value, from, to)
    }
    if from != to_ {
      {
        reads: location_bit(from, function.value_type(value).unwrap()),
        writes: location_bit(to_, V128),
      }
    } else {
      { reads: 0UL, writes: 0UL, }
    }
  }
  fn parallel_edit_effect(edits : ArrayView[Edit]) -> RegisterEffect {
    let mut reads = 0UL
    let mut writes = 0UL
    for edit in edits {
      let one = single_edit_effect(edit)
      reads = reads | one.reads
      writes = writes | one.writes
    }
    { reads, writes, }
  }
  fn sequential_edit_effect(edits : ArrayView[Edit]) -> RegisterEffect {
    let mut suffix : RegisterEffect = { reads: 0UL, writes: 0UL, }
    for i = edits.length() - 1; i >= 0; i = i - 1 {
      suffix = single_edit_effect(edits[i]).then(suffix)
    }
    suffix
  }
  fn abi_register_effect(
    instruction : Instruction,
    inst : Inst,
  ) -> RegisterEffect {
    match abi_role(inst) {
      Incoming(ty~, source~, operand_index~) => {
        let reads = match source {
          CallRegister(reg) => volatile_bit(reg, ty)
          CallStack(_) => 0UL
        }
        let value = function
          .instruction_operand_at(instruction, operand_index)
          .unwrap().value
        let home = allocation.value_location(value).unwrap()
        { reads, writes: location_bit(home, V128), }
      }
      role => {
        let mut reads = 0UL
        for i in 0..<function.instruction_operand_count(instruction) {
          let value = function.instruction_operand_at(instruction, i).unwrap().value
          reads = reads |
            location_bit(
              allocation.value_location(value).unwrap(),
              function.value_type(value).unwrap(),
            )
        }
        let writes = match role {
          OutgoingReg(reg) => volatile_bit(reg, V128)
          _ => 0UL
        }
        { reads, writes, }
      }
    }
  }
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
          parallel_edit_effect(allocation.edge_edits_at(handle, s)),
        ),
      )
    }
    let mut suffix = empty
    for i = function.allocation_block_instruction_count(block) - 1; i >= 0; {
      let id = function.allocation_block_instruction_at(block, i)
      let instruction = function.instruction_at(id).unwrap()
      let inst = function.instruction(instruction).unwrap()
      if abi_group(inst) is Some(group_kind) {
        let mut group = empty
        let mut j = i
        while j >= 0 {
          let at = function
            .instruction_at(function.allocation_block_instruction_at(block, j))
            .unwrap()
          let kind = function.instruction(at).unwrap()
          guard abi_group(kind) == Some(group_kind) else { break }
          let one = abi_register_effect(at, kind)
          group = {
            reads: group.reads | one.reads,
            writes: group.writes | one.writes,
          }
          j -= 1
        }
        suffix = group.then(suffix)
        continue j
      }
      suffix = sequential_edit_effect(allocation.edits_at(instruction, After)).then(
        suffix,
      )
      if is_preserving_call(inst) {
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
      suffix = sequential_edit_effect(allocation.edits_at(instruction, Before)).then(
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
