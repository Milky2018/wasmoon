///|
#derive(Eq, Debug)
pub struct ParallelMove {
  ty : ValueType
  from : Location
  to : Location
}

///|
pub fn ParallelMove::ParallelMove(
  ty : ValueType,
  from : Location,
  to : Location,
) -> ParallelMove {
  { ty, from, to, }
}

///|
#derive(Eq, Debug)
pub(all) enum ResolvedMoveStep {
  Transfer(ParallelMove)
  SpillScratchToEmergency(ty~ : ValueType, scratch~ : PhysicalReg)
  ReloadScratchFromEmergency(ty~ : ValueType, scratch~ : PhysicalReg)
}

///|
#derive(Eq, Debug)
pub struct ResolvedMovePlan {
  steps : Array[ResolvedMoveStep]
  requires_emergency : Bool
}

///|
pub fn ResolvedMovePlan::ResolvedMovePlan() -> ResolvedMovePlan {
  { steps: [], requires_emergency: false, }
}

///|
#derive(Eq, Debug)
pub suberror MoveResolveError {
  MissingScratch(class~ : RegClass)
  InvalidScratch(reg~ : PhysicalReg, expected~ : RegClass)
  NoSafeCycleScratch(class~ : RegClass)
  BrokenCycle
}

///|
pub impl Show for MoveResolveError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
fn move_bank(ty : ValueType) -> RegClass {
  reg_class_for_value_type(ty)
}

///|
#derive(Eq)
priv struct MoveDestination {
  location : Location
}

///|
impl Hash for MoveDestination with fn hash_combine(self, hasher) {
  match self.location {
    Register(reg) => hasher.combine(reg.id)
    Stack(slot) => hasher.combine(slot.id.lnot())
  }
}

///|
fn linearize_single_bank(
  moves : Array[ParallelMove],
  scratch : PhysicalReg,
) -> Array[ParallelMove] raise MoveResolveError {
  let scratch_location : Location = Register(scratch)
  for transfer in moves {
    if transfer.from == transfer.to {
      continue
    }
    if move_bank(transfer.ty) != scratch.class {
      raise InvalidScratch(reg=scratch, expected=move_bank(transfer.ty))
    }
    if transfer.from == scratch_location || transfer.to == scratch_location {
      raise NoSafeCycleScratch(class=scratch.class)
    }
  }
  // Small copies cost less to scan than to index.
  if moves.length() <= 8 {
    return linearize_by_scan(moves, scratch_location)
  }
  let writer : Map[MoveDestination, Int32] = Map([])
  let pending : Array[ParallelMove] = Array(capacity=moves.length())
  for transfer in moves {
    if transfer.from == transfer.to {
      continue
    }
    let key : MoveDestination = { location: transfer.to, }
    if writer.get(key) is Some(index) {
      // The dependency graph assumes one writer per destination.
      if pending[index] != transfer {
        return linearize_by_scan(moves, scratch_location)
      }
      continue
    }
    writer[key] = pending.length()
    pending.push(transfer)
  }
  let readers = FixedArray::make(pending.length(), 0)
  let next = FixedArray::make(pending.length(), -1)
  for i, transfer in pending {
    if writer.get({ location: transfer.from, }) is Some(j) {
      readers[j] += 1
      next[i] = j
    }
  }
  // Preserve the first ready move in input order, including newly freed ones.
  let ready : @priority_queue.PriorityQueue[Int32] = PriorityQueue([])
  for i, count in readers {
    if count == 0 {
      ready.push(-i)
    }
  }
  let result : Array[ParallelMove] = Array(capacity=pending.length())
  while ready.pop() is Some(priority) {
    let i = -priority
    result.push(pending[i])
    let j = next[i]
    if j >= 0 {
      readers[j] -= 1
      if readers[j] == 0 {
        ready.push(-j)
      }
    }
  }
  // Every remaining destination has a reader. Each move reads at most one
  // destination, so the remaining components are disjoint cycles.
  for first, count in readers {
    if count == 0 {
      continue
    }
    let mut last = first
    while next[last] != first {
      last = next[last]
    }
    result.push(
      ParallelMove(pending[last].ty, pending[first].to, scratch_location),
    )
    let mut i = first
    while i != last {
      readers[i] = 0
      result.push(pending[i])
      i = next[i]
    }
    readers[last] = 0
    result.push({ ..pending[last], from: scratch_location, })
  }
  result
}

///|
fn linearize_by_scan(
  moves : Array[ParallelMove],
  scratch_location : Location,
) -> Array[ParallelMove] raise MoveResolveError {
  let pending : Array[ParallelMove] = Array(capacity=moves.length())
  for transfer in moves {
    if transfer.from != transfer.to && !pending.contains(transfer) {
      pending.push(transfer)
    }
  }
  let result : Array[ParallelMove] = Array(capacity=pending.length())
  while !pending.is_empty() {
    match
      pending.search_by(transfer => {
        !pending.any(other => other.from == transfer.to)
      }) {
      Some(index) => result.push(pending.remove(index))
      None => {
        let transfer = pending.remove(0)
        let saved_type = for pending_move in pending {
          if pending_move.from == transfer.to {
            break pending_move.ty
          }
        } nobreak {
          raise BrokenCycle
        }
        result.push(ParallelMove(saved_type, transfer.to, scratch_location))
        for index, pending_move in pending {
          if pending_move.from == transfer.to {
            pending[index] = { ..pending_move, from: scratch_location, }
          }
        }
        pending.push(transfer)
      }
    }
  }
  result
}

///|
fn legalize_single_bank(
  moves : Array[ParallelMove],
  scratch : PhysicalReg,
) -> ResolvedMovePlan {
  let steps : Array[ResolvedMoveStep] = Array(capacity=moves.length())
  let scratch_location : Location = Register(scratch)
  let mut live_cycle_type : ValueType? = None
  let mut requires_emergency = false
  for transfer in moves {
    if transfer.from is Stack(_) && transfer.to is Stack(_) {
      match live_cycle_type {
        Some(ty) => {
          steps.push(SpillScratchToEmergency(ty~, scratch~))
          requires_emergency = true
        }
        None => ()
      }
      steps.push(Transfer({ ..transfer, to: scratch_location, }))
      steps.push(Transfer({ ..transfer, from: scratch_location, }))
      match live_cycle_type {
        Some(ty) => steps.push(ReloadScratchFromEmergency(ty~, scratch~))
        None => ()
      }
    } else {
      steps.push(Transfer(transfer))
      if transfer.to == scratch_location {
        live_cycle_type = Some(transfer.ty)
      } else if transfer.from == scratch_location {
        live_cycle_type = None
      }
    }
  }
  { steps, requires_emergency, }
}

///|
pub fn plan_parallel_moves(
  moves : Array[ParallelMove],
  scratch_int : PhysicalReg,
  scratch_fp : PhysicalReg,
) -> ResolvedMovePlan raise MoveResolveError {
  if scratch_int.class != Int {
    raise InvalidScratch(reg=scratch_int, expected=Int)
  }
  if scratch_fp.class != FpVector {
    raise InvalidScratch(reg=scratch_fp, expected=FpVector)
  }
  if moves.is_empty() {
    return ResolvedMovePlan()
  }
  if moves.length() == 1 {
    let transfer = moves[0]
    if transfer.from == transfer.to {
      return ResolvedMovePlan()
    }
    let scratch = if move_bank(transfer.ty) == Int {
      scratch_int
    } else {
      scratch_fp
    }
    if (transfer.from is Register(src) && src == scratch) ||
      (transfer.to is Register(dst) && dst == scratch) {
      raise NoSafeCycleScratch(class=scratch.class)
    }
    if transfer.from is Stack(_) && transfer.to is Stack(_) {
      let scratch_location : Location = Register(scratch)
      return {
        steps: [
          Transfer({ ..transfer, to: scratch_location, }),
          Transfer({ ..transfer, from: scratch_location, }),
        ],
        requires_emergency: false,
      }
    }
    return { steps: [Transfer(transfer)], requires_emergency: false, }
  }
  let int_moves : Array[ParallelMove] = []
  let fp_moves : Array[ParallelMove] = []
  for transfer in moves {
    if move_bank(transfer.ty) == Int {
      int_moves.push(transfer)
    } else {
      fp_moves.push(transfer)
    }
  }
  if fp_moves.is_empty() {
    return legalize_single_bank(
      linearize_single_bank(int_moves, scratch_int),
      scratch_int,
    )
  }
  if int_moves.is_empty() {
    return legalize_single_bank(
      linearize_single_bank(fp_moves, scratch_fp),
      scratch_fp,
    )
  }
  let int_plan = legalize_single_bank(
    linearize_single_bank(int_moves, scratch_int),
    scratch_int,
  )
  let fp_plan = legalize_single_bank(
    linearize_single_bank(fp_moves, scratch_fp),
    scratch_fp,
  )
  int_plan.steps.append(fp_plan.steps)
  {
    steps: int_plan.steps,
    requires_emergency: int_plan.requires_emergency ||
    fp_plan.requires_emergency,
  }
}
