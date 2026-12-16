///|
fn single_block(
  value_count : Int32,
  instructions : Array[Array[@regalloc.Operand]],
  clobbers : Array[Array[@regalloc.PhysicalReg]],
  entry_values~ : Array[@regalloc.VirtualReg] = [],
) -> CfgTestFunction {
  {
    value_count,
    instructions,
    clobbers,
    entry_values,
    blocks: [Array::makei(instructions.length(), i => i)],
    successors: [[]],
    parameters: [[]],
    edge_arguments: [[]],
  }
}

///|
test "an early tied write preserves the old value for a late read" {
  let input = value(0)
  let result = value(1)
  let read = @regalloc.Operand::use_reg(input)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let write = @regalloc.Operand::def(result)
    .with_constraint(AnyLocation)
    .with_timing(Early)
    .with_tie(0)
  let late = @regalloc.Operand::use_reg(input)
    .with_constraint(AnyLocation)
    .with_timing(Late)
  for ops in [[write, read, late], [read, write, late]] {
    let function = single_block(
      2,
      [ops, [@regalloc.Operand::use_reg(result)]],
      [[], []],
      entry_values=[input],
    )
    let plan = @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0), int_reg(1)], [int_reg(2)]),
    )
    assert_eq(plan.operand_location(0, 0), plan.operand_location(0, 1))
    assert_not_eq(plan.operand_location(0, 0), plan.operand_location(0, 2))
  }
}

///|
test "late reads consume the early definition in its assigned location" {
  let v = value(0)
  let producer = @regalloc.Operand::def(v).with_timing(Early)
  let reader = @regalloc.Operand::use_reg(v).with_timing(Late)
  let fixed = @regalloc.OperandConstraint::FixedReg(int_reg(1))
  for
    (def, read) in [
      (producer, reader),
      (producer, reader.with_constraint(fixed)),
      (producer.with_constraint(fixed), reader.with_constraint(fixed)),
    ] {
    for ops in [[def, read], [read, def]] {
      let function = single_block(1, [ops], [[int_reg(2)]])
      let plan = @regalloc.allocate_function(
        function,
        MachineEnv([], [int_reg(0), int_reg(1)]),
      )
      assert_eq(plan.operand_location(0, 0), plan.operand_location(0, 1))
      assert_false(plan.edits().any(edit => edit.position is Before(_)))
    }
  }
  let reserved = int_reg(3)
  let forwarded = single_block(
    1,
    [[reader, producer.with_constraint(FixedReg(reserved))]],
    [[]],
  )
  let plan = @regalloc.allocate_function(
    forwarded,
    @regalloc.MachineEnv([int_reg(0)], []).with_fixed_operand_regs([reserved]),
  )
  assert_eq(
    plan.operand_location(0, 0),
    Some(@regalloc.Location::reg(reserved)),
  )
  let meta = reader.with_constraint(PreservedHome)
  for
    ops in [
      [producer.with_constraint(AnyLocation), meta],
      [meta, producer.with_constraint(AnyLocation)],
    ] {
    let function = single_block(1, [ops], [[]])
    let plan = @regalloc.allocate_function(function, MachineEnv([], []))
    assert_eq(plan.operand_location(0, 0), plan.value_location(0))
    assert_eq(plan.operand_location(0, 1), plan.value_location(0))
  }
  for ops in [[producer, meta], [meta, producer]] {
    let function = single_block(1, [ops], [[]])
    let result = Ok(
      @regalloc.allocate_function(
        function,
        MachineEnv([], [int_reg(0)]),
        config=RegallocConfig(verify=false),
      ),
    ) catch {
      e => Err(e)
    }
    assert_true(result is Err(InvalidPlan(message=_)))
  }
  let input = value(1)
  let output = value(2)
  let chained = [
    @regalloc.Operand::use_reg(input).with_tie(7),
    producer.with_tie(7),
    reader.with_tie(9),
    @regalloc.Operand::def(output)
    .with_tie(9)
    .with_constraint(FixedReg(int_reg(0))),
  ]
  let later = [
    @regalloc.Operand::use_reg(input).with_constraint(AnyLocation),
    @regalloc.Operand::use_reg(output).with_constraint(AnyLocation),
  ]
  let function = single_block(3, [chained, later], [[], []], entry_values=[
    input,
  ])
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([int_reg(0)], [int_reg(1)]),
  )
  for slot in 0..<chained.length() {
    assert_eq(
      plan.operand_location(0, slot),
      Some(@regalloc.Location::reg(int_reg(0))),
    )
  }
}

///|
test "repeated early definitions share every forwarded reader's location" {
  let producer = @regalloc.Operand::def(value(0)).with_timing(Early)
  let reader = @regalloc.Operand::use_reg(value(0)).with_timing(Late)
  let reg = int_reg(1)
  let ops = [reader, producer, reader.with_constraint(FixedReg(reg)), producer]
  let plan = @regalloc.allocate_function(
    single_block(1, [ops], [[]]),
    @regalloc.MachineEnv([int_reg(0)], []).with_fixed_operand_regs([reg]),
  )
  for index in 0..<ops.length() {
    assert_eq(
      plan.operand_location(0, index),
      Some(@regalloc.Location::reg(reg)),
    )
  }
}

///|
test "a dead early definition needs no writeback after a late overwrite" {
  let reg = int_reg(0)
  let early = @regalloc.Operand::def(value(0))
    .with_timing(Early)
    .with_constraint(FixedReg(reg))
  let late = @regalloc.Operand::def(value(1)).with_constraint(FixedReg(reg))
  let function = single_block(
    2,
    [
      [early, late],
      [@regalloc.Operand::use_reg(value(1)).with_constraint(AnyLocation)],
    ],
    [[int_reg(2)], []],
  )
  let plan = @regalloc.allocate_function(function, MachineEnv([], [reg]))
  assert_false(plan.edits().any(edit => edit.value == value(0)))
}

///|
test "a fixed tied output preserves its live input" {
  let reg = int_reg(0)
  let read = @regalloc.Operand::use_reg(value(0)).with_timing(Late).with_tie(0)
  let write = @regalloc.Operand::def(value(1))
    .with_constraint(AnyLocation)
    .with_tie(0)
  let both = [
    @regalloc.Operand::use_reg(value(0)).with_constraint(AnyLocation),
    @regalloc.Operand::use_reg(value(1)).with_constraint(AnyLocation),
  ]
  for
    ops in [
      [read.with_constraint(FixedReg(reg)), write],
      [write.with_constraint(FixedReg(reg)), read],
    ] {
    let linear = single_block(2, [ops, both], [[], []], entry_values=[value(0)])
    let across_edge = {
      ..linear,
      blocks: [[0], [1]],
      successors: [[1], []],
      parameters: [[], []],
      edge_arguments: [[[]], []],
    }
    for function in [linear, across_edge] {
      let plan = @regalloc.allocate_function(
        function,
        MachineEnv([reg], [int_reg(1)]),
      )
      assert_eq(plan.operand_location(0, 0), Some(@regalloc.Location::reg(reg)))
      assert_not_eq(plan.operand_location(0, 0), plan.value_location(0))
    }
  }
}

///|
test "a new early definition releases the old tied input spill" {
  let reg = int_reg(0)
  let old = value(0)
  let read = @regalloc.Operand::use_reg(old)
    .with_timing(Late)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let write = @regalloc.Operand::def(value(1))
    .with_constraint(AnyLocation)
    .with_tie(0)
  let redefine = @regalloc.Operand::def(old)
    .with_timing(Early)
    .with_constraint(AnyLocation)
  let function = single_block(
    2,
    [[@regalloc.Operand::def(old)], [read, write], [redefine]],
    [[], [reg], []],
  )
  let plan = @regalloc.allocate_function(function, MachineEnv([reg], []))
  assert_eq(plan.operand_location(1, 0), plan.value_location(0))
}

///|
test "preloading a late tie preserves an unrelated early input" {
  let a = value(0)
  let b = value(1)
  let result = value(2)
  let early = @regalloc.Operand::use_reg(b).with_constraint(AnyLocation)
  let read = @regalloc.Operand::use_reg(a)
    .with_constraint(AnyLocation)
    .with_timing(Late)
    .with_tie(0)
  let write = @regalloc.Operand::def(result)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let both = [
    @regalloc.Operand::use_reg(a).with_constraint(AnyLocation),
    @regalloc.Operand::use_reg(result).with_constraint(AnyLocation),
  ]
  for ops in [[early, read, write], [early, write, read]] {
    let function = single_block(3, [ops, both], [[], []], entry_values=[a, b])
    for regs in [[], [int_reg(0), int_reg(1)]] {
      let plan = @regalloc.allocate_function(
        function,
        MachineEnv(regs, [int_reg(2), int_reg(3)]),
      )
      assert_not_eq(plan.operand_location(0, 0), plan.operand_location(0, 1))
    }
  }
}

///|
test "forwarded late input survives another early output" {
  let v = value(0)
  let loc = @regalloc.OperandConstraint::AnyLocation
  let produce = @regalloc.Operand::def(v)
    .with_timing(Early)
    .with_constraint(loc)
  let read = @regalloc.Operand::use_reg(v)
    .with_timing(Late)
    .with_constraint(loc)
  let other = @regalloc.Operand::def(value(1))
    .with_timing(Early)
    .with_constraint(FixedReg(int_reg(0)))
  for
    (ops, writer, reader, fixed) in [
      ([produce, read, other], 0, 1, 2),
      ([other, read, produce], 2, 1, 0),
    ] {
    let function = single_block(
      2,
      [ops, [@regalloc.Operand::use_reg(v).with_constraint(loc)]],
      [[], []],
    )
    let plan = @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0)], [int_reg(1)]),
    )
    assert_eq(
      plan.operand_location(0, writer),
      plan.operand_location(0, reader),
    )
    assert_not_eq(
      plan.operand_location(0, reader),
      plan.operand_location(0, fixed),
    )
  }
}

///|
test "a fixed tied preload preserves the unrelated early input" {
  let r0 = int_reg(0)
  let a = value(0)
  let b = value(1)
  let c = value(2)
  let read = @regalloc.Operand::use_reg(a)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let write = @regalloc.Operand::def(c)
    .with_constraint(FixedReg(r0))
    .with_tie(0)
  let extra = @regalloc.Operand::use_reg(b).with_constraint(AnyLocation)
  let next = [
    @regalloc.Operand::use_reg(c).with_constraint(AnyLocation),
    @regalloc.Operand::use_reg(a).with_constraint(AnyLocation),
  ]
  for (ops, other) in [([write, read, extra], 2), ([extra, read, write], 0)] {
    let function = single_block(3, [ops, next], [[], []], entry_values=[a, b])
    let plan = @regalloc.allocate_function(
      function,
      MachineEnv([r0, int_reg(1)], [int_reg(2)]),
    )
    assert_not_eq(
      plan.operand_location(0, other),
      Some(@regalloc.Location::reg(r0)),
    )
  }
}

///|
test "two tied groups reading the same input keep both outputs" {
  let a = value(0)
  let c = value(1)
  let d = value(2)
  let read = @regalloc.Operand::use_reg(a).with_constraint(AnyLocation)
  let write_c = @regalloc.Operand::def(c)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let write_d = @regalloc.Operand::def(d)
    .with_constraint(AnyLocation)
    .with_tie(1)
  let next = [
    @regalloc.Operand::use_reg(c).with_constraint(AnyLocation),
    @regalloc.Operand::use_reg(d).with_constraint(AnyLocation),
  ]
  for
    ops in [
      [write_d, read.with_tie(1), write_c, read.with_tie(0)],
      [read.with_tie(0), write_c, read.with_tie(1), write_d],
    ] {
    let function = single_block(3, [ops, next], [[], []], entry_values=[a])
    for scratch in [[int_reg(2)], []] {
      let plan = @regalloc.allocate_function(
        function,
        MachineEnv([int_reg(0), int_reg(1)], scratch),
      )
      assert_eq(plan.operand_location(0, 0), plan.operand_location(0, 1))
      assert_eq(plan.operand_location(0, 2), plan.operand_location(0, 3))
      assert_not_eq(plan.operand_location(0, 0), plan.operand_location(0, 2))
    }
  }
  let fixed = @regalloc.OperandConstraint::FixedReg(int_reg(0))
  let impossible = single_block(
    3,
    [
      [
        write_d.with_constraint(fixed),
        read.with_tie(1),
        write_c.with_constraint(fixed),
        read.with_tie(0),
      ],
      next,
    ],
    [[], []],
    entry_values=[a],
  )
  let result = Ok(
    @regalloc.allocate_function(
      impossible,
      MachineEnv([int_reg(0), int_reg(1)], []),
      config=RegallocConfig(verify=false),
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(InvalidPlan(message=_)))
}

///|
test "independent tied groups preload distinct incoming values" {
  let a = value(0)
  let c = value(1)
  let d = value(2)
  let b = value(3)
  let read_a = @regalloc.Operand::use_reg(a)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let read_b = @regalloc.Operand::use_reg(b)
    .with_constraint(AnyLocation)
    .with_tie(1)
  let write_c = @regalloc.Operand::def(c)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let write_d = @regalloc.Operand::def(d)
    .with_timing(Early)
    .with_constraint(AnyLocation)
    .with_tie(1)
  let next = [c, a, b].map(v => {
    @regalloc.Operand::use_reg(v).with_constraint(AnyLocation)
  })
  for
    ops in [
      [read_a, write_c, read_b, write_d],
      [write_d, read_b, write_c, read_a],
    ] {
    let function = single_block(4, [ops, next], [[], []], entry_values=[a, b])
    for scratch in [[int_reg(2)], []] {
      let plan = @regalloc.allocate_function(
        function,
        MachineEnv([int_reg(0), int_reg(1)], scratch),
      )
      assert_eq(plan.operand_location(0, 0), plan.operand_location(0, 1))
      assert_eq(plan.operand_location(0, 2), plan.operand_location(0, 3))
      assert_not_eq(plan.operand_location(0, 0), plan.operand_location(0, 2))
    }
  }
}

///|
test "two tied groups can borrow without restoring a dead input" {
  let a = value(0)
  let b = value(1)
  let c = value(2)
  let d = value(3)
  let late_read = @regalloc.Operand::use_reg(a)
    .with_timing(Late)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let late_def = @regalloc.Operand::def(c)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let early_read = @regalloc.Operand::use_reg(b).with_tie(1)
  let early_def = @regalloc.Operand::def(d)
    .with_timing(Early)
    .with_constraint(AnyLocation)
    .with_tie(1)
  let uses = [c, a].map(v => {
    @regalloc.Operand::use_reg(v).with_constraint(AnyLocation)
  })
  let function = single_block(
    4,
    [[late_def, early_def, early_read, late_read], uses],
    [[], []],
    entry_values=[a, b],
  )
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([int_reg(0), int_reg(1)], []),
  )
  assert_false(
    plan.edits().any(edit => edit.value == b && edit.position is After(0)),
  )
}

///|
test "a tied output and an independent output keep both results" {
  let a = value(0)
  let c = value(1)
  let d = value(2)
  let r0 = int_reg(0)
  let read = @regalloc.Operand::use_reg(a)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let tied = @regalloc.Operand::def(c).with_constraint(AnyLocation).with_tie(0)
  let independent = @regalloc.Operand::def(d).with_constraint(AnyLocation)
  let next = [c, d].map(v => {
    @regalloc.Operand::use_reg(v).with_constraint(AnyLocation)
  })
  let timings : Array[(@regalloc.OperandTiming, @regalloc.OperandTiming)] = [
    (Late, Late),
    (Early, Early),
    (Early, Late),
    (Late, Early),
  ]
  for
    (first, second) in [
      (tied, independent.with_constraint(FixedReg(r0))),
      (tied.with_constraint(FixedReg(r0)), independent),
    ] {
    for (t1, t2) in timings {
      let group_def = first.with_timing(t1)
      let single_def = second.with_timing(t2)
      for ops in [[group_def, read, single_def], [single_def, read, group_def]] {
        let f = single_block(3, [ops, next], [[], []], entry_values=[a])
        let plan = @regalloc.allocate_function(
          f,
          MachineEnv([r0], [int_reg(1), int_reg(2)]),
        )
        assert_not_eq(plan.operand_location(0, 0), plan.operand_location(0, 2))
      }
    }
  }
}

///|
test "a dead early output can hand off its fixed location to a late output" {
  let a = value(0)
  let c = value(1)
  let d = value(2)
  let r0 = int_reg(0)
  let old = @regalloc.Operand::use_reg(a)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let first = @regalloc.Operand::def(c)
    .with_constraint(FixedReg(r0))
    .with_tie(0)
  let second = @regalloc.Operand::def(d).with_constraint(FixedReg(r0))
  for
    (group_def, single_def, result) in [
      (first.with_timing(Early), second, d),
      (first, second.with_timing(Early), c),
    ] {
    let f = single_block(
      3,
      [[old, group_def, single_def], [@regalloc.Operand::use_reg(result)]],
      [[], []],
      entry_values=[a],
    )
    let plan = @regalloc.allocate_function(f, MachineEnv([r0], [int_reg(1)]))
    assert_eq(plan.operand_location(0, 1), plan.operand_location(0, 2))
  }
}

///|
test "a flexible late input stays in its spill when an early tie needs the surviving register" {
  let old = value(0)
  let result = value(2)
  let r0 = int_reg(0)
  let scratch = int_reg(1)
  let write = @regalloc.Operand::def(result).with_timing(Early).with_tie(0)
  let read = @regalloc.Operand::use_reg(old)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let late = @regalloc.Operand::use_reg(old)
    .with_constraint(AnyLocation)
    .with_timing(Late)
  let next = @regalloc.Operand::use_reg(result).with_constraint(AnyLocation)
  let f = single_block(3, [[write, read, late], [next]], [[scratch], []], entry_values=[
    old,
    value(1),
  ])
  let plan = @regalloc.allocate_function(f, MachineEnv([r0], [scratch]))
  assert_eq(plan.operand_location(0, 0), Some(@regalloc.Location::reg(r0)))
  assert_true(plan.operand_location(0, 2).unwrap().is_spill())
}

///|
test "a tie borrows a register for a writeback between distinct spill homes" {
  let reg = int_reg(0)
  let occupant = @regalloc.Operand::use_reg(value(0)).with_constraint(
    FixedReg(reg),
  )
  let input = value(1)
  let result = value(2)
  let preserve = @regalloc.Operand::use_reg(input)
    .with_constraint(PreservedHome)
    .with_timing(Late)
  let read = @regalloc.Operand::use_reg(input)
    .with_constraint(AnyLocation)
    .with_timing(Late)
    .with_tie(0)
  let write = @regalloc.Operand::def(result)
    .with_constraint(AnyLocation)
    .with_tie(0)
  let consume = @regalloc.Operand::use_reg(result)
    .with_constraint(PreservedHome)
    .with_timing(Late)
  for timing in [@regalloc.OperandTiming::Early, Late] {
    let read = read.with_timing(timing)
    let write = write.with_timing(timing)
    for ops in [[read, write], [write, read]] {
      let function = single_block(
        3,
        [[preserve], [occupant], ops, [occupant], [consume]],
        [[reg], [], [], [], [reg]],
        entry_values=[input, value(0)],
      )
      let plan = @regalloc.allocate_function(function, MachineEnv([reg], []))
      assert_eq(plan.operand_location(2, 0), Some(@regalloc.Location::reg(reg)))
      assert_eq(plan.operand_location(2, 1), plan.operand_location(2, 0))
    }
  }
}

///|
test "a destructive tie cannot overwrite a live preserved home" {
  let input = value(0)
  let read = @regalloc.Operand::use_reg(input)
    .with_constraint(PreservedHome)
    .with_tie(0)
  let write = @regalloc.Operand::def(value(1))
    .with_constraint(AnyLocation)
    .with_tie(0)
  for env in [@regalloc.MachineEnv([int_reg(0)], []), MachineEnv([], [])] {
    for ops in [[read, write], [write, read]] {
      let next = @regalloc.Operand::use_reg(input).with_constraint(AnyLocation)
      let f = single_block(2, [ops, [next]], [[], []], entry_values=[input])
      let result = Ok(
        @regalloc.allocate_function(f, env, config=RegallocConfig(verify=false)),
      ) catch {
        e => Err(e)
      }
      assert_true(result is Err(InvalidPlan(message=_)))
      let last = single_block(2, [ops], [[]], entry_values=[input])
      let plan = @regalloc.allocate_function(last, env)
      assert_eq(plan.operand_location(0, 0), plan.operand_location(0, 1))
    }
  }
}

///|
test "an untied late definition preserves a live early result" {
  let early : @regalloc.Operand = {
    ..@regalloc.Operand::use_reg(value(0)),
    role: UseDef,
    timing: Early,
  }
  let late = @regalloc.Operand::def(value(1)).with_constraint(AnyLocation)
  let read = @regalloc.Operand::use_reg(value(1)).with_constraint(AnyLocation)
  let next = [
    @regalloc.Operand::use_reg(value(0)).with_timing(Late),
    { ..read, role: UseDef, timing: Early, },
  ]
  for
    (a, b) in [
      (early, late),
      (early.with_constraint(FixedReg(int_reg(1))), late),
      (early, late.with_constraint(FixedReg(int_reg(1)))),
    ] {
    for ops in [[a, b], [b, a]] {
      let f = single_block(
        2,
        [ops, [read.with_timing(Late)], next],
        [[int_reg(0)], [int_reg(0)], []],
        entry_values=[value(0)],
      )
      let p = @regalloc.allocate_function(
        f,
        MachineEnv([int_reg(0), int_reg(1)], [int_reg(2), int_reg(3)]),
      )
      assert_not_eq(p.operand_location(0, 0), p.operand_location(0, 1))
    }
  }
}

///|
test "wide fixed assignments stay independent across instruction widths" {
  let width = 32
  let fixed = Array::makei(width, i => int_reg(1000 + i))
  let instructions = [
    for (start, count) in [(0, width), (width, 1), (width + 1, width)] => {
      [
        for i in 0..<count => {
          @regalloc.Operand::def(value(start + i)).with_constraint(
            FixedReg(fixed[i]),
          )
        }
      ]
    }
  ]
  let function = single_block(width * 2 + 1, instructions, [[], [], []])
  let env = @regalloc.MachineEnv(Array::makei(width, int_reg), []).with_fixed_operand_regs(
    fixed,
  )
  let plan = @regalloc.allocate_function(function, env)
  for index, operands in instructions {
    for i in 0..<operands.length() {
      assert_eq(
        plan.operand_location(index, i),
        Some(@regalloc.Location::reg(fixed[i])),
      )
    }
  }
}

///|
test "untied outputs cannot require the same register in one phase" {
  let fixed = @regalloc.OperandConstraint::FixedReg(int_reg(0))
  let a = @regalloc.Operand::def(value(0)).with_constraint(fixed)
  let b = @regalloc.Operand::def(value(1)).with_constraint(fixed)
  for timing in [@regalloc.OperandTiming::Early, Late] {
    for
      ops in [
        [a.with_timing(timing), b.with_timing(timing)],
        [b.with_timing(timing), a.with_timing(timing)],
      ] {
      let f = single_block(2, [ops], [[]])
      let result = Ok(
        @regalloc.allocate_function(
          f,
          MachineEnv([int_reg(0)], [int_reg(1)]),
          config=RegallocConfig(verify=false),
        ),
      ) catch {
        e => Err(e)
      }
      assert_true(result is Err(InvalidPlan(message=_)))
    }
  }
}

///|
test "a tied location must satisfy its own phase lifetimes" {
  let input = value(0)
  let result = value(1)
  let read = @regalloc.Operand::use_reg(input).with_tie(0)
  let write = @regalloc.Operand::def(result).with_tie(0)
  let update = { ..read, role: UseDef, }
  let next = [@regalloc.Operand::use_reg(input)]
  let env = @regalloc.MachineEnv([int_reg(0), int_reg(1)], [int_reg(2)])
  for
    (first, second, live_out) in [
      (read.with_timing(Late), write.with_timing(Early), false),
      (
        read.with_timing(Late).with_constraint(PreservedHome),
        write.with_timing(Early),
        false,
      ),
      (read, @regalloc.Operand::use_reg(result).with_tie(0), false),
      (@regalloc.Operand::def(input).with_tie(0), write, false),
      (update, write, true),
    ] {
    for ops in [[first, second], [second, first]] {
      let f = single_block(
        2,
        [ops, if live_out { next } else { [] }],
        [[], []],
        entry_values=[input, result],
      )
      let plan = Ok(
        @regalloc.allocate_function(f, env, config=RegallocConfig(verify=false)),
      ) catch {
        e => Err(e)
      }
      assert_true(plan is Err(InvalidPlan(message=_)))
    }
  }
  // Both the read-before-write handoff and the dead early result fit one register.
  for (first, second) in [(read.with_timing(Late), write), (update, write)] {
    for ops in [[first, second], [second, first]] {
      let f = single_block(2, [ops], [[]], entry_values=[input])
      let plan = @regalloc.allocate_function(f, env)
      assert_eq(plan.operand_location(0, 0), plan.operand_location(0, 1))
    }
  }
}

///|
test "a redirected UseDef invalidates the earlier register copy" {
  let v = value(0)
  let reg = int_reg(0)
  let fixed = int_reg(1)
  let read = @regalloc.Operand::use_reg(v)
  for timing in [@regalloc.OperandTiming::Early, Late] {
    for
      constraint in [
        @regalloc.OperandConstraint::FixedReg(fixed),
        PreservedHome,
      ] {
      let update = { ..read, role: UseDef, }
        .with_constraint(constraint)
        .with_timing(timing)
      let function = single_block(
        1,
        [[], [read], [update], [read.with_constraint(AnyLocation)]],
        [[reg], [], [], []],
        entry_values=[v],
      )
      @regalloc.allocate_function(function, MachineEnv([reg], [fixed]))
      |> ignore
    }
  }
}

///|
test "a borrowed register keeps its late result after reading a spilled value" {
  let a = value(0)
  let b = value(1)
  let c = value(2)
  let use_c = @regalloc.Operand::use_reg(c)
  let function = single_block(
    3,
    [
      [
        @regalloc.Operand::def(b).with_constraint(FixedReg(int_reg(1))),
        @regalloc.Operand::def(c).with_constraint(FixedReg(int_reg(0))),
      ],
      [
        @regalloc.Operand::def(a),
        { ..@regalloc.Operand::use_reg(b), role: UseDef, }.with_timing(Late),
        use_c.with_timing(Late),
      ],
      [@regalloc.Operand::use_reg(a), use_c.with_constraint(AnyLocation)],
    ],
    [[], [], []],
  )
  @regalloc.allocate_function(
    function,
    MachineEnv([int_reg(0), int_reg(1)], []),
  )
  |> ignore
}

///|
test "tied late reads of different values conflict in every operand order" {
  let a = value(0)
  let b = value(1)
  let read = @regalloc.Operand::use_reg(a).with_timing(Late).with_tie(1)
  let forwarded = @regalloc.Operand::use_reg(b).with_timing(Late).with_tie(1)
  let write = @regalloc.Operand::def(b)
    .with_timing(Early)
    .with_constraint(FixedReg(int_reg(2)))
  let env = @regalloc.MachineEnv([int_reg(0), int_reg(1)], [int_reg(2)])
  for
    ops in [
      [read, forwarded, write],
      [forwarded, read, write],
      [write, read, forwarded],
      [write, forwarded, read],
      [forwarded, write, read],
      [read, write, forwarded],
    ] {
    let f = single_block(2, [ops], [[]], entry_values=[a])
    let result = Ok(
      @regalloc.allocate_function(f, env, config=RegallocConfig(verify=false)),
    ) catch {
      e => Err(e)
    }
    assert_true(result is Err(InvalidPlan(message=_)))
  }
}

///|
test "forwarding is local to the instruction that defines the value early" {
  let v = value(0)
  let producer = @regalloc.Operand::def(v).with_timing(Early)
  let read = @regalloc.Operand::use_reg(v)
  let function = single_block(
    1,
    [[producer, read.with_timing(Late)], [read, read, read]],
    [[], []],
  )
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([int_reg(0)], [int_reg(1)]),
  )
  assert_eq(plan.operand_location(0, 0), plan.operand_location(0, 1))
  assert_eq(plan.operand_location(1, 2), plan.value_location(0))
}
