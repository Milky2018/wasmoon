///|
/// At a phase boundary, a pure definition can start a new lifetime at the
/// same point where we query the old value. Reads observe the phase entry.
fn live_on_phase_entry(
  value : VirtualReg,
  operands : ArrayView[Operand],
  timing : OperandTiming,
  point : ProgramPoint,
  segments : Array[AllocationSegment],
  segments_by_value : Array[Array[Int32]],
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
  segments_by_value : Array[Array[Int32]],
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
  segments_by_value : Array[Array[Int32]],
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
  segments_by_value : Array[Array[Int32]],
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
  let mut groups : @unionfind.UnionFind? = None
  for producer, def in operands {
    if def.timing is Early && !(def.role is Use) {
      for reader, use_ in operands {
        if operand_reads_late(use_) && use_.vreg == def.vreg {
          if groups is None {
            groups = Some(UnionFind(operands.length()))
            for _ in operands {
              forwarded.push(false)
            }
          }
          groups.unwrap().union_into(reader, producer) |> ignore
          forwarded[reader] = true
        }
      }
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
/// Values a tied location must hold at instruction entry, at its late read,
/// and after each phase writes its results.
priv struct TiedOperandPhases {
  mut incoming : VirtualReg?
  mut late : VirtualReg?
  mut early_def : VirtualReg?
  mut late_def : VirtualReg?
  mut early_live_out : Bool
}

///|
fn TiedOperandPhases::conflicts(
  self : TiedOperandPhases,
  other : Operand,
  forwarded : Bool,
) -> Bool {
  (
    self.incoming is Some(input) &&
    other.vreg != input &&
    !(other.role is Def) &&
    !forwarded
  ) ||
  (
    self.late is Some(value) &&
    other.vreg != value &&
    other.timing is Early &&
    !(other.role is Use)
  )
}

///|
fn TiedOperandPhases::interferes(
  self : TiedOperandPhases,
  other : TiedOperandPhases,
) -> Bool {
  fn different(a : VirtualReg?, b : VirtualReg?) -> Bool {
    a is Some(left) && b is Some(right) && left != right
  }
  // Sharing an incoming value does not make two simultaneous outputs interchangeable.
  different(self.incoming, other.incoming) ||
  different(self.late, other.early_def) ||
  different(other.late, self.early_def) ||
  different(self.early_def, other.early_def) ||
  different(self.late_def, other.late_def) ||
  (self.early_live_out && different(self.early_def, other.late_def)) ||
  (other.early_live_out && different(other.early_def, self.late_def))
}
