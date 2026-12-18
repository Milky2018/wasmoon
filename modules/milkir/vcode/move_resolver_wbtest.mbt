///|
priv struct SymbolicCell {
  location : Location
  mut value : Int32
}

///|
fn symbolic_read(state : Array[SymbolicCell], location : Location) -> Int32 {
  for cell in state {
    if cell.location == location {
      return cell.value
    }
  }
  abort("missing symbolic location")
}

///|
fn symbolic_write(
  state : Array[SymbolicCell],
  location : Location,
  value : Int32,
) -> Unit {
  for cell in state {
    if cell.location == location {
      cell.value = value
      return
    }
  }
  state.push({ location, value, })
}

///|
fn symbolic_add_location(
  state : Array[SymbolicCell],
  location : Location,
) -> Unit {
  for cell in state {
    if cell.location == location {
      return
    }
  }
  state.push({ location, value: state.length(), })
}

///|
fn assert_plan_preserves_parallel_assignment(
  moves : Array[ParallelMove],
  plan : ResolvedMovePlan,
  scratch_int : PhysicalReg,
  scratch_fp : PhysicalReg,
) -> Unit raise {
  let state : Array[SymbolicCell] = []
  for transfer in moves {
    symbolic_add_location(state, transfer.from)
    symbolic_add_location(state, transfer.to)
  }
  symbolic_add_location(state, Register(scratch_int))
  symbolic_add_location(state, Register(scratch_fp))
  let initial : Array[SymbolicCell] = []
  for cell in state {
    initial.push({ location: cell.location, value: cell.value, })
  }
  let mut emergency : Int32? = None
  for step in plan.steps {
    match step {
      Transfer(transfer) => {
        if transfer.from is Stack(_) && transfer.to is Stack(_) {
          fail("resolved plan contains a stack-to-stack transfer")
        }
        symbolic_write(state, transfer.to, symbolic_read(state, transfer.from))
      }
      SpillScratchToEmergency(scratch~, ..) =>
        emergency = Some(symbolic_read(state, Register(scratch)))
      ReloadScratchFromEmergency(scratch~, ..) => {
        guard emergency is Some(value) else {
          abort("reload without an emergency spill")
        }
        symbolic_write(state, Register(scratch), value)
        emergency = None
      }
    }
  }
  assert_eq(emergency, None)
  for transfer in moves {
    assert_eq(
      symbolic_read(state, transfer.to),
      symbolic_read(initial, transfer.from),
    )
  }
}

///|
test "wide parallel copies drain fanout before breaking independent cycles" {
  let owner = Ref(())
  let int_scratch = PhysicalReg(16, Int)
  let fp_scratch = PhysicalReg(16, FpVector)
  fn slot(i : Int32) -> Location {
    Stack(StackSlot(owner, i))
  }
  let moves = [ for i in 0..<128 => ParallelMove(I64, slot(i ^ 1), slot(i)) ]
  moves.push(ParallelMove(I64, slot(0), slot(128)))
  moves.push(ParallelMove(I64, slot(0), slot(129)))
  moves.push(ParallelMove(I64, slot(128), slot(130)))
  moves.push(moves[0])
  moves.push(ParallelMove(I64, slot(131), slot(131)))
  let plan = plan_parallel_moves(moves, int_scratch, fp_scratch)
  assert_plan_preserves_parallel_assignment(
    moves, plan, int_scratch, fp_scratch,
  )
  assert_eq(plan.steps.length(), 64 * 6 + 6)
  assert_eq(linearize_single_bank(moves, int_scratch)[:3].to_owned(), [
    moves[129],
    moves[130],
    moves[128],
  ])
}

///|
test "empty parallel move plan has no work" {
  let plan = plan_parallel_moves(
    [],
    PhysicalReg(16, Int),
    PhysicalReg(16, FpVector),
  )
  assert_true(plan.steps.is_empty())
  assert_false(plan.requires_emergency)
}

///|
test "empty production plan still validates concrete scratch roles" {
  try
    plan_parallel_moves(
      [],
      PhysicalReg(16, FpVector),
      PhysicalReg(16, FpVector),
    )
    |> ignore
  catch {
    error =>
      debug_inspect(
        error,
        content="InvalidScratch(reg=p16:fpvec, expected=Int)",
      )
  } noraise {
    _ => fail("expected invalid integer scratch role")
  }
}

///|
test "parallel stack-slot cycle preserves both values" {
  let owner = Ref(())
  let stack0 = StackSlot(owner, 0)
  let stack1 = StackSlot(owner, 1)
  let int_scratch = PhysicalReg(16, Int)
  let fp_scratch = PhysicalReg(16, FpVector)
  let moves = [
    ParallelMove(I32, Stack(stack0), Stack(stack1)),
    ParallelMove(I32, Stack(stack1), Stack(stack0)),
  ]
  let plan = plan_parallel_moves(moves, int_scratch, fp_scratch)
  assert_eq(plan.requires_emergency, true)
  assert_eq(plan.steps.length(), 6)
  assert_plan_preserves_parallel_assignment(
    moves, plan, int_scratch, fp_scratch,
  )
}

///|
test "register cycle does not require emergency storage" {
  let int0 = PhysicalReg(0, Int)
  let int1 = PhysicalReg(1, Int)
  let int_scratch = PhysicalReg(16, Int)
  let fp_scratch = PhysicalReg(16, FpVector)
  let moves = [
    ParallelMove(I64, Register(int0), Register(int1)),
    ParallelMove(I64, Register(int1), Register(int0)),
  ]
  let plan = plan_parallel_moves(moves, int_scratch, fp_scratch)
  assert_eq(plan.requires_emergency, false)
  assert_plan_preserves_parallel_assignment(
    moves, plan, int_scratch, fp_scratch,
  )
}

///|
test "acyclic stack transfer uses the transfer scratch directly" {
  let owner = Ref(())
  let stack0 = StackSlot(owner, 0)
  let stack1 = StackSlot(owner, 1)
  let int_scratch = PhysicalReg(16, Int)
  let fp_scratch = PhysicalReg(16, FpVector)
  let moves = [ParallelMove(I64, Stack(stack0), Stack(stack1))]
  let plan = plan_parallel_moves(moves, int_scratch, fp_scratch)
  assert_eq(plan.requires_emergency, false)
  assert_eq(plan.steps.length(), 2)
  assert_plan_preserves_parallel_assignment(
    moves, plan, int_scratch, fp_scratch,
  )
}

///|
test "FP and vector stack cycles share one physical register bank" {
  let owner = Ref(())
  let stack0 = StackSlot(owner, 0)
  let stack1 = StackSlot(owner, 1)
  let fp0 = PhysicalReg(0, FpVector)
  let int_scratch = PhysicalReg(16, Int)
  let fp_scratch = PhysicalReg(16, FpVector)
  let moves = [
    ParallelMove(V128, Stack(stack0), Stack(stack1)),
    ParallelMove(F64, Stack(stack1), Register(fp0)),
    ParallelMove(F64, Register(fp0), Stack(stack0)),
  ]
  let plan = plan_parallel_moves(moves, int_scratch, fp_scratch)
  assert_eq(plan.requires_emergency, true)
  assert_plan_preserves_parallel_assignment(
    moves, plan, int_scratch, fp_scratch,
  )
}

///|
test "mixed-location multi-node cycle preserves every destination" {
  let owner = Ref(())
  let stack0 = StackSlot(owner, 0)
  let stack1 = StackSlot(owner, 1)
  let int0 = PhysicalReg(0, Int)
  let int_scratch = PhysicalReg(16, Int)
  let fp_scratch = PhysicalReg(16, FpVector)
  let moves = [
    ParallelMove(I64, Stack(stack0), Register(int0)),
    ParallelMove(I64, Register(int0), Stack(stack1)),
    ParallelMove(I64, Stack(stack1), Stack(stack0)),
  ]
  let plan = plan_parallel_moves(moves, int_scratch, fp_scratch)
  assert_plan_preserves_parallel_assignment(
    moves, plan, int_scratch, fp_scratch,
  )
}
