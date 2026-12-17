///|
fn check_int_parallel_edits(
  transfers : Array[(Location, Location)],
  scratch_regs : Array[PhysicalReg],
) -> Unit raise {
  let edits : Array[AllocationEdit] = []
  for index, (from, to) in transfers {
    let value : VirtualReg = { id: index, class: Int, }
    edits.push({ value, from, to, position: Before(0), })
  }
  check_parallel_edits(edits, scratch_regs)
}

///|
fn check_parallel_edits(
  edits : Array[AllocationEdit],
  scratch_regs : Array[PhysicalReg],
) -> Unit raise {
  let state = PlanState::AllocationContents()
  for edit in edits {
    state.set(edit.value, edit.from)
  }
  for edit in MoveResolver().resolve(edits, MachineEnv([], scratch_regs)) {
    for location in [edit.from, edit.to] {
      if location.register() is Some(reg) {
        assert_eq(reg.class, edit.value.class)
      }
    }
    apply_plan_edit(state, edit)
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

///|
test "a register and spill cycle needs only one physical scratch" {
  let a = spill_location(0)
  let b = spill_location(1)
  let f0 = reg_location({ id: 0, class: Float, })
  let f1 = reg_location({ id: 1, class: Float, })
  let x0 = reg_location({ id: 0, class: FpVector, })
  let x1 = reg_location({ id: 1, class: FpVector, })
  let cycle : Array[AllocationEdit] = [
    { value: { id: 0, class: Float, }, from: f0, to: a, position: Before(0), },
    { value: { id: 1, class: Float, }, from: a, to: b, position: Before(0), },
    { value: { id: 2, class: Float, }, from: b, to: f1, position: Before(0), },
    {
      value: { id: 3, class: FpVector, },
      from: x1,
      to: x0,
      position: Before(0),
    },
  ]
  for order in [[0, 1, 2, 3], [3, 2, 1, 0], [2, 0, 3, 1], [1, 3, 0, 2]] {
    check_parallel_edits(order.map(i => cycle[i]), [
      { id: 9, class: Float, },
      { id: 9, class: FpVector, },
    ])
  }
}

///|
test "instruction edit groups release deferred moves and scratch reservations" {
  let plan = AllocationPlan(2)
  let scratch : PhysicalReg = { id: 2, class: Int, }
  let reg = reg_location(scratch)
  let a = spill_location(0)
  let b = spill_location(1)
  let x : VirtualReg = { id: 0, class: Int, }
  let y : VirtualReg = { id: 1, class: Int, }
  let work : AllocationWork[AllocationPlan] = {
    sink: plan,
    edits: [
      { value: x, position: Before(0), from: a, to: reg, },
      { value: x, position: After(0), from: reg, to: reg, },
      { value: y, position: Before(1), from: b, to: a, },
    ],
  }
  resolve_instruction_edits(work, MachineEnv([], [scratch]))
  assert_eq(plan.edits, [
    { value: x, position: Before(0), from: a, to: reg, },
    { value: y, position: Before(1), from: b, to: reg, },
    { value: y, position: Before(1), from: reg, to: a, },
  ])
}
