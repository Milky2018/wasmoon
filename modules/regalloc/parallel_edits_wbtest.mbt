///|
fn check_int_parallel_edits(
  transfers : Array[(Location, Location)],
  scratch_regs : Array[PhysicalReg],
) -> Unit raise {
  let state = PlanState::AllocationContents()
  let edits : Array[PlanMove] = []
  for index, (from, to) in transfers {
    let value : VirtualReg = { id: index, class: Int, }
    state.set(value, from)
    edits.push({ value, from, to, })
  }
  for edit in resolve_plan_moves(edits, MachineEnv([], scratch_regs)) {
    apply_plan_edit(state, {
      value: edit.value,
      from: edit.from,
      to: edit.to,
      position: Before(0),
    })
  }
  for edit in edits {
    require_value_at(state, edit.value, edit.to)
  }
}

///|
test "parallel edits preserve a scratch operand alongside a register swap" {
  let r0 = reg_location({ id: 0, class: Int, })
  let r1 = reg_location({ id: 1, class: Int, })
  let scratch : PhysicalReg = { id: 10, class: Int, }
  check_int_parallel_edits(
    [(spill_location(0), reg_location(scratch)), (r0, r1), (r1, r0)],
    [scratch],
  )
}

///|
test "parallel stack swap preserves the scratch holding the cycle value" {
  let a = spill_location(0)
  let b = spill_location(1)
  check_int_parallel_edits([(a, b), (b, a)], [
    { id: 10, class: Int, },
    { id: 11, class: Int, },
  ])
}

///|
test "parallel stack copy preserves a pending scratch source" {
  let s0 : PhysicalReg = { id: 10, class: Int, }
  check_int_parallel_edits(
    [
      (spill_location(0), spill_location(1)),
      (reg_location(s0), spill_location(2)),
    ],
    [s0],
  )
}

///|
test "a scratch operand whose source is overwritten stays live after its move" {
  let r0 = reg_location({ id: 0, class: Int, })
  let r1 = reg_location({ id: 1, class: Int, })
  let r2 = reg_location({ id: 2, class: Int, })
  let s0 : PhysicalReg = { id: 10, class: Int, }
  let s1 : PhysicalReg = { id: 11, class: Int, }
  check_int_parallel_edits(
    [(r2, reg_location(s0)), (spill_location(0), r2), (r0, r1), (r1, r0)],
    [s0, s1],
  )
}

///|
test "parallel stack swap reports insufficient scratch" {
  let a = spill_location(0)
  let b = spill_location(1)
  let rejected = try {
    check_int_parallel_edits([(a, b), (b, a)], [{ id: 10, class: Int, }])
    false
  } catch {
    VerifyError::ScratchRegisterUnavailable(_) => true
    err => raise err
  }
  assert_true(rejected)
}

///|
test "parallel swaps use the saved value's view of an aliased register" {
  let v : VirtualReg = { id: 0, class: Float, }
  let x : VirtualReg = { id: 1, class: FpVector, }
  let f0 : PhysicalReg = { id: 0, class: Float, }
  let f2 : PhysicalReg = { id: 2, class: Float, }
  let x0 : PhysicalReg = { id: 0, class: FpVector, }
  let x1 : PhysicalReg = { id: 1, class: FpVector, }
  let f1 : PhysicalReg = { id: 1, class: Float, }
  let x2 : PhysicalReg = { id: 2, class: FpVector, }
  let w : VirtualReg = { id: 2, class: Float, }
  let y : VirtualReg = { id: 3, class: FpVector, }
  let function : ClobberIndexTestFunction = {
    classes: [Float, FpVector, Float, FpVector],
    blocks: [[0, 1, 2, 3]],
    successors: [[]],
    clobbers: [[], [], [], []],
    operands: [
      [
        Operand::def(v).with_constraint(FixedReg(f0)),
        Operand::def(x).with_constraint(FixedReg(x1)),
      ],
      [
        Operand::use_reg(v).with_constraint(FixedReg(f0)),
        Operand::use_reg(x).with_constraint(FixedReg(x1)),
      ],
      [
        Operand::use_reg(v).with_tie(0),
        Operand::use_reg(x).with_tie(1),
        Operand::def(w).with_constraint(FixedReg(f1)).with_tie(0),
        Operand::def(y).with_constraint(FixedReg(x0)).with_tie(1),
      ],
      [Operand::use_reg(w), Operand::use_reg(y)],
    ],
  }
  for scratch in [f2, x2] {
    let plan = allocate_function(
      function,
      MachineEnv([f0, f1, x0, x1], [scratch]),
    )
    let edits = plan.edits()
    assert_eq(edits.length(), 3)
    for edit in edits {
      assert_eq(edit.from.register_unchecked().class, edit.value.class)
      assert_eq(edit.to.register_unchecked().class, edit.value.class)
    }
  }
}
