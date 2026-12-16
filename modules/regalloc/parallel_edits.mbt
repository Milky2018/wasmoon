///|
fn move_aliases(lhs : Location, rhs : Location) -> Bool {
  if lhs.is_register() && rhs.is_register() {
    same_physical_register(lhs.register_unchecked(), rhs.register_unchecked())
  } else {
    lhs == rhs
  }
}

///|
fn move_source_is_pending(
  moves : Array[AllocationEdit],
  location : Location,
) -> Bool {
  moves.any(transfer => move_aliases(transfer.from, location))
}

///|
priv struct MoveResolver {
  pending : Array[AllocationEdit]
  deferred : Array[AllocationEdit]
  reserved : Array[Location]
  result : Array[AllocationEdit]
}

///|
fn MoveResolver::MoveResolver() -> MoveResolver {
  { pending: [], deferred: [], reserved: [], result: [], }
}

///|
/// The returned view is consumed before the next group reuses the buffers.
fn MoveResolver::resolve(
  self : MoveResolver,
  moves : Array[AllocationEdit],
  environment : MachineEnv,
) -> ArrayView[AllocationEdit] raise VerifyError {
  let { pending, deferred, reserved, result, } = self
  pending.clear()
  deferred.clear()
  reserved.clear()
  result.clear()
  for transfer in moves {
    if move_aliases(transfer.from, transfer.to) {
      reserved.push(transfer.to)
      continue
    }
    // A final scratch operand can be loaded after the other moves if its
    // source survives them. Keep that source live until the deferred load.
    if transfer.to.register() is Some(reg) &&
      environment.scratch_regs.contains(reg) &&
      !moves.any(other => move_aliases(other.to, transfer.from)) {
      if !deferred.contains(transfer) {
        deferred.push(transfer)
        reserved.push(transfer.from)
      }
    } else if !pending.contains(transfer) {
      pending.push(transfer)
      reserved.push(transfer.to)
    }
  }
  fn safe_move_scratch(class : RegClass) -> PhysicalReg? {
    for scratch in environment.scratch_regs {
      let location = reg_location(scratch)
      if scratch.class == class &&
        !reserved.any(other => move_aliases(other, location)) &&
        !move_source_is_pending(pending, location) {
        return Some(scratch)
      }
    }
    None
  }
  while !pending.is_empty() {
    let mut blocked_stack_copy = false
    let ready = for index, transfer in pending {
      if move_source_is_pending(pending, transfer.to) {
        continue
      }
      if transfer.from.is_spill() && transfer.to.is_spill() {
        guard safe_move_scratch(transfer.value.class) is Some(reg) else {
          blocked_stack_copy = true
          continue
        }
        let temporary = reg_location(reg)
        result.push({ ..transfer, to: temporary, })
        result.push({ ..transfer, from: temporary, })
      } else {
        result.push(transfer)
      }
      break Some(index)
    } nobreak {
      None
    }
    if ready is Some(index) {
      pending.remove(index) |> ignore
      continue
    }
    if blocked_stack_copy {
      raise ScratchRegisterUnavailable(
        message="no scratch register for stack-to-stack transfer",
      )
    }
    // Saving a stack copy's source turns it into a register-to-stack move.
    // Saving another source first could consume the only scratch it needs.
    let mut source_with_scratch = None
    for transfer in pending {
      let stack_copy = transfer.from.is_spill() && transfer.to.is_spill()
      if (stack_copy || source_with_scratch is None) &&
        safe_move_scratch(transfer.value.class) is Some(scratch) {
        source_with_scratch = Some((transfer, reg_location(scratch)))
        if stack_copy {
          break
        }
      }
    }
    guard source_with_scratch is Some((source, temporary)) else {
      raise ScratchRegisterUnavailable(
        message="no safe scratch register for parallel-transfer cycle",
      )
    }
    result.push({ ..source, to: temporary, })
    for index, transfer in pending {
      if move_aliases(transfer.from, source.from) {
        pending[index] = { ..transfer, from: temporary, }
      }
    }
  }
  result.append(deferred)
  result[:]
}

///|
fn[S : AllocationSink] resolve_instruction_edits(
  plan : AllocationWork[S],
  environment : MachineEnv,
) -> Unit raise VerifyError {
  let original = plan.edits
  // Map.each visits positions in first-seen order. All edits in a group
  // share the same position, including any temporary moves made for cycles.
  let moves_by_position : Map[EditPosition, Array[AllocationEdit]] = Map([])
  for edit in original {
    if edit.position is (Before(_) | After(_)) {
      moves_by_position.get_or_init(edit.position, () => []).push(edit)
    }
  }
  let resolver = MoveResolver()
  moves_by_position.each((_, moves) => {
    for transfer in resolver.resolve(moves, environment) {
      plan.sink.add_edit(transfer)
    }
  })
  for edit in original {
    if edit.position is Edge(_) {
      plan.sink.add_edit(edit)
    }
  }
}
