///|
fn operand_writes_early(operand : Operand) -> Bool {
  operand.timing is Early && !(operand.role is Use)
}

///|
fn operand_reads_late(operand : Operand) -> Bool {
  operand.timing is Late && !(operand.role is Def)
}

///|
/// At a phase boundary, a pure definition can start a new lifetime at the
/// same point where we query the old value. Reads observe the phase entry.
fn live_on_phase_entry(
  value : VirtualReg,
  operands : ArrayView[Operand],
  timing : OperandTiming,
  point : ProgramPoint,
  segments : Array[AllocationSegment],
  segments_by_value : FixedArray[ValueSegments],
  block_order : Array[Int32],
) -> Bool {
  if segment_at(segments, segments_by_value, value, point, block_order) is None {
    return false
  }
  let mut defined = false
  for operand in operands {
    if operand.timing == timing && operand.vreg == value {
      if !(operand.role is Def) {
        return true
      }
      defined = true
    }
  }
  !defined
}

///|
fn operand_crosses_clobber(
  operand : Operand,
  operands : ArrayView[Operand],
  late : ProgramPoint,
  segments : Array[AllocationSegment],
  segments_by_value : FixedArray[ValueSegments],
  block_order : Array[Int32],
) -> Bool {
  match operand.timing {
    Late => operand_reads_late(operand)
    Early =>
      !(operand.role is Use) &&
      live_on_phase_entry(
        operand.vreg,
        operands,
        Late,
        late,
        segments,
        segments_by_value,
        block_order,
      )
  }
}

///|
fn[F : FunctionView] tied_write_destroys_live_input(
  function : F,
  block : Int32,
  index : Int32,
  operands : ArrayView[Operand],
  input : Operand,
  segments : Array[AllocationSegment],
  segments_by_value : FixedArray[ValueSegments],
  block_order : Array[Int32],
) -> Bool {
  if input.tie_id < 0 || !(input.role is Use) {
    return false
  }
  let mut writes = false
  for other in operands {
    if other.tie_id == input.tie_id &&
      other.vreg != input.vreg &&
      !(other.role is Use) {
      writes = true
      if other.timing is Early &&
        operands.any(op => operand_reads_late(op) && op.vreg == input.vreg) {
        return true
      }
    }
  }
  if !writes {
    return false
  }
  value_live_after_instruction(
    function,
    block,
    index,
    input.vreg,
    segments,
    segments_by_value,
    block_order,
  )
}

///|
fn[F : FunctionView] value_live_after_instruction(
  function : F,
  block : Int32,
  index : Int32,
  value : VirtualReg,
  segments : Array[AllocationSegment],
  segments_by_value : FixedArray[ValueSegments],
  block_order : Array[Int32],
) -> Bool {
  let next = index + 1
  let next_operands = if next < function.block_instruction_count(block) {
    function.instruction_operands(function.block_instruction_at(block, next))
  } else {
    []
  }
  live_on_phase_entry(
    value,
    next_operands,
    Early,
    operand_program_point(block, next, Early),
    segments,
    segments_by_value,
    block_order,
  )
}

///|
/// There is no edit position between Early and Late. A late read of a value
/// produced here must share the producer's location (and any explicit ties).
fn link_internal_reads(
  operands : ArrayView[Operand],
  forwarded : Array[Bool],
) -> ArrayView[Operand] {
  forwarded.clear()
  guard operands.any(operand_reads_late) && operands.any(operand_writes_early) else {
    return operands
  }
  let readers : Map[(Int32, RegClass), Array[Int32]] = Map([])
  for index, op in operands {
    if operand_reads_late(op) {
      let key = (op.vreg.id, op.vreg.class)
      match readers.get(key) {
        Some(indices) => indices.push(index)
        None => readers[key] = [index]
      }
    }
  }
  let mut groups : UnionFind? = None
  for producer, def in operands {
    if operand_writes_early(def) {
      guard readers.get((def.vreg.id, def.vreg.class)) is Some(indices) else {
        continue
      }
      if groups is None {
        groups = Some(UnionFind(operands.length()))
        forwarded.resize(operands.length(), false)
      }
      for reader in indices {
        groups.unwrap().union_into(reader, producer) |> ignore
        forwarded[reader] = true
      }
      // One reader now represents the whole group for later definitions.
      indices.truncate(1)
    }
  }
  guard groups is Some(links) else { return operands }
  let explicit : Map[Int32, Int32] = Map([])
  for index, operand in operands {
    if operand.tie_id >= 0 {
      match explicit.get(operand.tie_id) {
        Some(first) => links.union_into(index, first) |> ignore
        None => explicit[operand.tie_id] = index
      }
    }
  }
  let linked = operands.to_owned()
  for index, operand in operands {
    let root = links.find(index)
    if root != index || operand.tie_id >= 0 {
      linked[index] = { ..operand, tie_id: root, }
      linked[root] = { ..linked[root], tie_id: root, }
    }
  }
  linked[:]
}

///|
/// Constraints, selection and phase lifetimes of operands sharing one location.
priv struct OperandTie {
  mut constraint : OperandConstraint
  mut preserved_home : Location?
  mut location : Location?
  mut crosses_clobber : Bool
  mut phases : OperandPhases
}

///|
#valtype
#derive(Eq)
priv enum PhaseValue {
  Absent
  Present(VirtualReg)
}

///|
/// Reads and writes that must share one physical location. An untied operand
/// contributes one set of requirements and a tie combines those of its members.
#valtype
#derive(Eq)
priv struct OperandPhases {
  incoming : PhaseValue
  late : PhaseValue
  early_def : PhaseValue
  late_def : PhaseValue
  early_live_out : Bool
}

///|
fn OperandPhases::empty() -> OperandPhases {
  {
    incoming: Absent,
    late: Absent,
    early_def: Absent,
    late_def: Absent,
    early_live_out: false,
  }
}

///|
fn OperandPhases::with_operand(
  self : OperandPhases,
  op : Operand,
  forwarded : Bool,
) -> OperandPhases {
  {
    incoming: if !(op.role is Def) && !forwarded {
      Present(op.vreg)
    } else {
      self.incoming
    },
    late: if operand_reads_late(op) {
      Present(op.vreg)
    } else {
      self.late
    },
    early_def: if operand_writes_early(op) {
      Present(op.vreg)
    } else {
      self.early_def
    },
    late_def: if op.timing is Late && !(op.role is Use) {
      Present(op.vreg)
    } else {
      self.late_def
    },
    early_live_out: self.early_live_out,
  }
}

///|
fn different_values(a : PhaseValue, b : PhaseValue) -> Bool {
  a is Present(left) && b is Present(right) && left != right
}

///|
fn OperandPhases::reads_conflict(
  self : OperandPhases,
  other : OperandPhases,
) -> Bool {
  different_values(self.incoming, other.incoming) ||
  different_values(self.late, other.late) ||
  different_values(self.late, other.early_def)
}

///|
fn OperandPhases::interferes(
  self : OperandPhases,
  other : OperandPhases,
) -> Bool {
  // Sharing an incoming value does not make two simultaneous outputs interchangeable.
  self.reads_conflict(other) ||
  different_values(other.late, self.early_def) ||
  different_values(self.early_def, other.early_def) ||
  different_values(self.late_def, other.late_def) ||
  (self.early_live_out && different_values(self.early_def, other.late_def)) ||
  (other.early_live_out && different_values(other.early_def, self.late_def))
}
