///|
priv struct TestFunction {
  value_count : Int32
  instructions : Array[Array[@regalloc.Operand]]
  block_parameters : Array[@regalloc.VirtualReg]
}

///|
priv struct CfgTestFunction {
  value_count : Int32
  blocks : Array[Array[Int32]]
  instructions : Array[Array[@regalloc.Operand]]
  clobbers : Array[Array[@regalloc.PhysicalReg]]
  successors : Array[Array[Int32]]
  entry_values : Array[@regalloc.VirtualReg]
  parameters : Array[Array[@regalloc.VirtualReg]]
  edge_arguments : Array[Array[Array[@regalloc.VirtualReg]]]
}

///|
impl FunctionView for CfgTestFunction with fn value_count(self) -> Int32 {
  self.value_count
}

///|
impl FunctionView for CfgTestFunction with fn value_class(_self, _value) -> @regalloc.RegClass {
  Int
}

///|
impl FunctionView for CfgTestFunction with fn value_spill_size(_self, _value) -> Int32 {
  8
}

///|
impl FunctionView for CfgTestFunction with fn value_spill_alignment(
  _self,
  _value,
) -> Int32 {
  8
}

///|
impl FunctionView for CfgTestFunction with fn values_share_spill_slot(
  _self,
  _lhs,
  _rhs,
) -> Bool {
  true
}

///|
impl FunctionView for CfgTestFunction with fn entry_value_count(self) -> Int32 {
  self.entry_values.length()
}

///|
impl FunctionView for CfgTestFunction with fn entry_value_at(self, parameter) -> @regalloc.VirtualReg {
  self.entry_values[parameter]
}

///|
impl FunctionView for CfgTestFunction with fn block_count(self) -> Int32 {
  self.blocks.length()
}

///|
impl FunctionView for CfgTestFunction with fn block_id_at(_self, index) -> Int32 {
  index
}

///|
impl FunctionView for CfgTestFunction with fn block_parameter_count(self, block) -> Int32 {
  self.parameters[block].length()
}

///|
impl FunctionView for CfgTestFunction with fn block_parameter_at(
  self,
  block,
  parameter,
) -> @regalloc.VirtualReg {
  self.parameters[block][parameter]
}

///|
impl FunctionView for CfgTestFunction with fn block_instruction_count(
  self,
  block,
) -> Int32 {
  self.blocks[block].length()
}

///|
impl FunctionView for CfgTestFunction with fn block_instruction_at(
  self,
  block,
  instruction,
) -> Int32 {
  self.blocks[block][instruction]
}

///|
impl FunctionView for CfgTestFunction with fn block_successor_count(self, block) -> Int32 {
  self.successors[block].length()
}

///|
impl FunctionView for CfgTestFunction with fn block_successor_at(
  self,
  block,
  successor,
) -> Int32 {
  self.successors[block][successor]
}

///|
impl FunctionView for CfgTestFunction with fn edge_argument_count(
  self,
  block,
  successor,
) -> Int32 {
  self.edge_arguments[block][successor].length()
}

///|
impl FunctionView for CfgTestFunction with fn edge_argument_at(
  self,
  block,
  successor,
  argument,
) -> @regalloc.VirtualReg {
  self.edge_arguments[block][successor][argument]
}

///|
impl FunctionView for CfgTestFunction with fn instruction_operands(
  self,
  instruction,
) -> ArrayView[@regalloc.Operand] {
  self.instructions[instruction][:]
}

///|
impl FunctionView for CfgTestFunction with fn instruction_clobbers(
  self,
  instruction,
) -> ArrayView[@regalloc.PhysicalReg] {
  self.clobbers[instruction][:]
}

///|
impl FunctionView for TestFunction with fn value_count(self) -> Int32 {
  self.value_count
}

///|
impl FunctionView for TestFunction with fn value_class(_self, _value) -> @regalloc.RegClass {
  Int
}

///|
impl FunctionView for TestFunction with fn value_spill_size(_self, _value) -> Int32 {
  8
}

///|
impl FunctionView for TestFunction with fn value_spill_alignment(_self, _value) -> Int32 {
  8
}

///|
impl FunctionView for TestFunction with fn values_share_spill_slot(
  _self,
  _lhs,
  _rhs,
) -> Bool {
  true
}

///|
impl FunctionView for TestFunction with fn entry_value_count(self) -> Int32 {
  self.block_parameters.length()
}

///|
impl FunctionView for TestFunction with fn entry_value_at(self, parameter) -> @regalloc.VirtualReg {
  self.block_parameters[parameter]
}

///|
impl FunctionView for TestFunction with fn block_count(_self) -> Int32 {
  1
}

///|
impl FunctionView for TestFunction with fn block_id_at(_self, index) -> Int32 {
  index
}

///|
impl FunctionView for TestFunction with fn block_parameter_count(_self, _block) -> Int32 {
  0
}

///|
impl FunctionView for TestFunction with fn block_parameter_at(
  _self,
  _block,
  _parameter,
) -> @regalloc.VirtualReg {
  abort("invalid block parameter index")
}

///|
impl FunctionView for TestFunction with fn block_instruction_count(self, _block) -> Int32 {
  self.instructions.length()
}

///|
impl FunctionView for TestFunction with fn block_instruction_at(
  _self,
  _block,
  instruction,
) -> Int32 {
  instruction
}

///|
impl FunctionView for TestFunction with fn block_successor_count(_self, _block) -> Int32 {
  0
}

///|
impl FunctionView for TestFunction with fn block_successor_at(
  _self,
  _block,
  _successor,
) -> Int32 {
  abort("invalid block successor index")
}

///|
impl FunctionView for TestFunction with fn edge_argument_count(
  _self,
  _block,
  _successor,
) -> Int32 {
  0
}

///|
impl FunctionView for TestFunction with fn edge_argument_at(
  _self,
  _block,
  _successor,
  _argument,
) -> @regalloc.VirtualReg {
  abort("invalid edge argument index")
}

///|
impl FunctionView for TestFunction with fn instruction_operands(
  self,
  instruction,
) -> ArrayView[@regalloc.Operand] {
  self.instructions[instruction][:]
}

///|
impl FunctionView for TestFunction with fn instruction_clobbers(
  _self,
  _instruction,
) -> ArrayView[@regalloc.PhysicalReg] {
  let empty : Array[@regalloc.PhysicalReg] = []
  empty[:]
}

///|
fn value(id : Int32) -> @regalloc.VirtualReg {
  { id, class: Int, }
}

///|
fn int_reg(id : Int32) -> @regalloc.PhysicalReg {
  { id, class: Int, }
}

///|
test "backtracking reuses a register across early use and late def" {
  let function : TestFunction = {
    value_count: 2,
    block_parameters: [value(0)],
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0)).with_timing(Early),
        @regalloc.Operand::def(value(1)).with_timing(Late),
      ],
      [@regalloc.Operand::use_reg(value(1))],
    ],
  }
  inspect(
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0)], [int_reg(1)]),
    ),
    content=(
      #|{
      #|  value_locations: [Some(Reg(p0:int)), Some(Reg(p0:int))],
      #|  operand_assignments: [
      #|    { instruction: 0, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 0, operand: 1, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 0, location: Reg(p0:int) },
      #|  ],
      #|  edits: [],
      #|  spill_slots: [],
      #|}
    ),
  )
}

///|
test "home assignments remain valid around a tied instruction" {
  let function : TestFunction = {
    value_count: 2,
    block_parameters: [value(0)],
    instructions: [
      [@regalloc.Operand::use_reg(value(0))],
      [
        @regalloc.Operand::use_reg(value(0)).with_tie(0),
        @regalloc.Operand::def(value(1)).with_tie(0),
      ],
      [@regalloc.Operand::use_reg(value(1))],
    ],
  }
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([int_reg(0)], [int_reg(1)]),
  )
  for (instruction, operand) in [(0, 0), (1, 0), (1, 1), (2, 0)] {
    debug_inspect(
      plan.operand_location(instruction, operand),
      content="Some(Reg(p0:int))",
    )
  }
  debug_inspect(plan.edits(), content="[]")
}

///|
test "backtracking reuses spill slots for disjoint values" {
  let function : TestFunction = {
    value_count: 4,
    block_parameters: [value(0), value(1)],
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0)),
        @regalloc.Operand::use_reg(value(1)),
      ],
      [@regalloc.Operand::def(value(2)), @regalloc.Operand::def(value(3))],
      [
        @regalloc.Operand::use_reg(value(2)),
        @regalloc.Operand::use_reg(value(3)),
      ],
    ],
  }
  inspect(
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0)], [int_reg(1), int_reg(2)]),
    ),
    content=(
      #|{
      #|  value_locations: [Some(Reg(p0:int)), Some(Spill(0)), Some(Reg(p0:int)), Some(Spill(0))],
      #|  operand_assignments: [
      #|    { instruction: 0, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 0, operand: 1, location: Reg(p1:int) },
      #|    { instruction: 1, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 1, location: Reg(p1:int) },
      #|    { instruction: 2, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 2, operand: 1, location: Reg(p1:int) },
      #|  ],
      #|  edits: [
      #|    {
      #|      value: { id: 1, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p1:int),
      #|      position: Before(0),
      #|    },
      #|    {
      #|      value: { id: 3, class: Int },
      #|      from: Reg(p1:int),
      #|      to: Spill(0),
      #|      position: After(1),
      #|    },
      #|    {
      #|      value: { id: 3, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p1:int),
      #|      position: Before(2),
      #|    },
      #|  ],
      #|  spill_slots: [{ size: 8, alignment: 8 }],
      #|}
    ),
  )
}

///|
test "partially overlapping spill lifetimes reuse the first compatible slot" {
  let def = id => @regalloc.Operand::def(value(id)).with_constraint(AnyLocation)
  let read = id => {
    @regalloc.Operand::use_reg(value(id)).with_constraint(AnyLocation)
  }
  let function : TestFunction = {
    value_count: 6,
    block_parameters: [],
    instructions: [
      [def(0), def(2)],
      [read(2)],
      [def(1)],
      [def(3)],
      [read(0), read(3)],
      [def(4), def(5)],
      [read(1), read(4), read(5)],
    ],
  }
  let plan = @regalloc.allocate_function(function, MachineEnv([], [int_reg(0)]))
  debug_inspect(
    [
      for id in 0..<6 => plan.value_location(id).unwrap().spill_index().unwrap()
    ],
    content="[0, 1, 1, 2, 0, 2]",
  )
}

///|
test "a reused spill slot still conflicts with a middle occupant" {
  let def = id => @regalloc.Operand::def(value(id)).with_constraint(AnyLocation)
  let read = id => {
    @regalloc.Operand::use_reg(value(id)).with_constraint(AnyLocation)
  }
  // Homes are assigned in value order. Only value 1 overlaps value 3.
  let function : TestFunction = {
    value_count: 4,
    block_parameters: [],
    instructions: [
      [def(0)],
      [read(0)],
      [def(1)],
      [def(3)],
      [read(3)],
      [read(1)],
      [def(2)],
      [read(2)],
    ],
  }
  let plan = @regalloc.allocate_function(function, MachineEnv([], [int_reg(0)]))
  debug_inspect(
    [
      for id in 0..<4 => plan.value_location(id).unwrap().spill_index().unwrap()
    ],
    content="[0, 0, 0, 1]",
  )
}

///|
test "spill slots reuse the hole in a fragmented CFG lifetime" {
  let def = id => @regalloc.Operand::def(value(id)).with_constraint(AnyLocation)
  let read = id => {
    @regalloc.Operand::use_reg(value(id)).with_constraint(AnyLocation)
  }
  let function : CfgTestFunction = {
    value_count: 2,
    blocks: [[0], [1], [2, 3]],
    instructions: [[def(0)], [read(0)], [def(1)], [read(1)]],
    clobbers: [[], [], [], []],
    successors: [[1, 2], [], []],
    entry_values: [],
    parameters: [[], [], []],
    edge_arguments: [[[], []], [], []],
  }
  let plan = @regalloc.allocate_function(function, MachineEnv([], [int_reg(0)]))
  assert_eq(plan.value_location(0), plan.value_location(1))
}

///|
test "backtracking shares disjoint spill homes across CFG blocks" {
  let function : CfgTestFunction = {
    value_count: 4,
    blocks: [[0], [1, 2]],
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0)),
        @regalloc.Operand::use_reg(value(1)),
      ],
      [@regalloc.Operand::def(value(2)), @regalloc.Operand::def(value(3))],
      [
        @regalloc.Operand::use_reg(value(2)),
        @regalloc.Operand::use_reg(value(3)),
      ],
    ],
    clobbers: [[], [], []],
    successors: [[1], []],
    entry_values: [value(0), value(1)],
    parameters: [[], []],
    edge_arguments: [[[]], []],
  }
  inspect(
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0)], [int_reg(1), int_reg(2)]),
    ),
    content=(
      #|{
      #|  value_locations: [Some(Reg(p0:int)), Some(Spill(0)), Some(Reg(p0:int)), Some(Spill(0))],
      #|  operand_assignments: [
      #|    { instruction: 0, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 0, operand: 1, location: Reg(p1:int) },
      #|    { instruction: 1, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 1, location: Reg(p1:int) },
      #|    { instruction: 2, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 2, operand: 1, location: Reg(p1:int) },
      #|  ],
      #|  edits: [
      #|    {
      #|      value: { id: 1, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p1:int),
      #|      position: Before(0),
      #|    },
      #|    {
      #|      value: { id: 3, class: Int },
      #|      from: Reg(p1:int),
      #|      to: Spill(0),
      #|      position: After(1),
      #|    },
      #|    {
      #|      value: { id: 3, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p1:int),
      #|      position: Before(2),
      #|    },
      #|  ],
      #|  spill_slots: [{ size: 8, alignment: 8 }],
      #|}
    ),
  )
}

///|
test "backtracking keeps the dense live range resident" {
  let function : TestFunction = {
    value_count: 2,
    block_parameters: [value(0)],
    instructions: [
      [@regalloc.Operand::def(value(1))],
      [@regalloc.Operand::use_reg(value(1))],
      [@regalloc.Operand::use_reg(value(1))],
      [
        @regalloc.Operand::use_reg(value(0)),
        @regalloc.Operand::use_reg(value(1)),
      ],
    ],
  }
  let environment = @regalloc.MachineEnv([int_reg(0)], [int_reg(1), int_reg(2)])
  inspect(
    @regalloc.allocate_function(function, environment),
    content=(
      #|{
      #|  value_locations: [Some(Spill(0)), Some(Reg(p0:int))],
      #|  operand_assignments: [
      #|    { instruction: 0, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 2, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 3, operand: 0, location: Reg(p1:int) },
      #|    { instruction: 3, operand: 1, location: Reg(p0:int) },
      #|  ],
      #|  edits: [
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p1:int),
      #|      position: Before(3),
      #|    },
      #|  ],
      #|  spill_slots: [{ size: 8, alignment: 8 }],
      #|}
    ),
  )
}

///|
test "backtracking splits a live range around a clobbered CFG fragment" {
  let function : CfgTestFunction = {
    value_count: 1,
    blocks: [[0], [1], [2]],
    instructions: [
      [@regalloc.Operand::use_reg(value(0))],
      [],
      [@regalloc.Operand::use_reg(value(0))],
    ],
    clobbers: [[], [int_reg(0)], []],
    successors: [[1], [2], []],
    entry_values: [value(0)],
    parameters: [[], [], []],
    edge_arguments: [[[]], [[]], []],
  }
  inspect(
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0)], [int_reg(1)]),
    ),
    content=(
      #|{
      #|  value_locations: [Some(Spill(0))],
      #|  operand_assignments: [
      #|    { instruction: 0, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 2, operand: 0, location: Reg(p0:int) },
      #|  ],
      #|  edits: [
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p0:int),
      #|      position: Before(0),
      #|    },
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p0:int),
      #|      position: Before(2),
      #|    },
      #|  ],
      #|  spill_slots: [{ size: 8, alignment: 8 }],
      #|}
    ),
  )
}

///|
test "backtracking spills a value defined before a same-block clobber" {
  let function : CfgTestFunction = {
    value_count: 1,
    blocks: [[0, 1, 2]],
    instructions: [
      [@regalloc.Operand::def(value(0))],
      [],
      [@regalloc.Operand::use_reg(value(0))],
    ],
    clobbers: [[], [int_reg(0)], []],
    successors: [[]],
    entry_values: [],
    parameters: [[]],
    edge_arguments: [[]],
  }
  let session = @regalloc.AllocationSession()
  let environment = @regalloc.MachineEnv([int_reg(0)], [int_reg(1)])
  let plan = session.allocate_function(function, environment)
  debug_inspect(
    (plan.value_location(0), plan.edits()),
    content=(
      #|(
      #|  Some(Spill(0)),
      #|  [
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Reg(p0:int),
      #|      to: Spill(0),
      #|      position: After(0),
      #|    },
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p0:int),
      #|      position: Before(2),
      #|    },
      #|  ],
      #|)
    ),
  )
  let unclobbered = { ..function, clobbers: [[], [], []], }
  let next = session.allocate_function(unclobbered, environment)
  debug_inspect(next.value_location(0), content="Some(Reg(p0:int))")
}

///|
test "late reads survive the instruction's own clobbers" {
  let v = value(0)
  let r0 = int_reg(0)
  let r1 = int_reg(1)
  let clobbered_scratch = int_reg(2)
  let read = @regalloc.Operand::use_reg(v).with_timing(Late)
  for role in [@regalloc.OperandRole::Use, UseDef] {
    for constraint in [@regalloc.OperandConstraint::AnyReg, AnyLocation] {
      let function : CfgTestFunction = {
        value_count: 1,
        blocks: [[0, 1]],
        instructions: [
          [@regalloc.Operand::def(v)],
          [{ ..read, role, constraint, }],
        ],
        clobbers: [[], [r0, clobbered_scratch]],
        successors: [[]],
        entry_values: [],
        parameters: [[]],
        edge_arguments: [[]],
      }
      let plan = @regalloc.allocate_function(
        function,
        MachineEnv([r0], [clobbered_scratch, r1]),
        config=RegallocConfig(verify=true),
      )
      let location = plan.operand_location(1, 0).unwrap()
      if constraint is AnyReg {
        assert_eq(location, @regalloc.Location::reg(r1))
      } else {
        assert_true(location.is_spill())
      }
    }
  }
}

///|
test "a tied output shares the surviving register of its late input" {
  let r0 = int_reg(0)
  let r1 = int_reg(1)
  for (clobbers, expected) in [([], r0), ([r0], r1)] {
    let function : CfgTestFunction = {
      value_count: 2,
      blocks: [[0, 1]],
      instructions: [
        [@regalloc.Operand::def(value(0))],
        [
          @regalloc.Operand::def(value(1)).with_tie(0),
          @regalloc.Operand::use_reg(value(0)).with_timing(Late).with_tie(0),
        ],
      ],
      clobbers: [[], clobbers],
      successors: [[]],
      entry_values: [],
      parameters: [[]],
      edge_arguments: [[]],
    }
    let plan = @regalloc.allocate_function(function, MachineEnv([r0], [r1]))
    assert_eq(
      plan.operand_location(1, 0),
      Some(@regalloc.Location::reg(expected)),
    )
    assert_eq(plan.operand_location(1, 1), plan.operand_location(1, 0))
  }
}

///|
test "tied late AnyLocation operands reuse a dying input spill in either order" {
  let r0 = int_reg(0)
  let read = @regalloc.Operand::use_reg(value(0))
    .with_constraint(AnyLocation)
    .with_timing(Late)
    .with_tie(0)
  let write = @regalloc.Operand::def(value(1))
    .with_constraint(AnyLocation)
    .with_tie(0)
  for operands in [[write, read], [read, write]] {
    let function : CfgTestFunction = {
      value_count: 2,
      blocks: [[0, 1]],
      instructions: [[@regalloc.Operand::def(value(0))], operands],
      clobbers: [[], [r0]],
      successors: [[]],
      entry_values: [],
      parameters: [[]],
      edge_arguments: [[]],
    }
    let plan = @regalloc.allocate_function(function, MachineEnv([r0], []))
    let home = plan.value_location(0).unwrap()
    assert_true(home.is_spill())
    assert_eq(plan.operand_location(1, 0), Some(home))
    assert_eq(plan.operand_location(1, 1), Some(home))
    let live_through = {
      ..function,
      blocks: [[0, 1, 2]],
      instructions: [
        [@regalloc.Operand::def(value(0))],
        operands,
        [@regalloc.Operand::use_reg(value(0))],
      ],
      clobbers: [[], [r0], []],
    }
    let plan = @regalloc.allocate_function(
      live_through,
      MachineEnv([r0], [int_reg(1)]),
    )
    assert_not_eq(plan.operand_location(1, 0), plan.value_location(0))
  }
}

///|
test "a tied result preserves an input that the next instruction still reads" {
  let input = value(0)
  let result = value(1)
  for constraint in [@regalloc.OperandConstraint::AnyLocation, AnyReg] {
    let read = @regalloc.Operand::use_reg(input)
      .with_timing(Late)
      .with_constraint(constraint)
      .with_tie(0)
    let write = @regalloc.Operand::def(result)
      .with_constraint(constraint)
      .with_tie(0)
    for operands in [[read, write], [write, read]] {
      let function : CfgTestFunction = {
        value_count: 2,
        blocks: [[0, 1]],
        entry_values: [input],
        instructions: [
          operands,
          [
            @regalloc.Operand::use_reg(input).with_constraint(AnyLocation),
            @regalloc.Operand::use_reg(result).with_constraint(AnyLocation),
          ],
        ],
        clobbers: [[], []],
        successors: [[]],
        parameters: [[]],
        edge_arguments: [[]],
      }
      for regs in [[], [int_reg(0)]] {
        let plan = @regalloc.allocate_function(
          function,
          MachineEnv(regs, [int_reg(1)]),
        )
        assert_eq(plan.operand_location(0, 0), plan.operand_location(0, 1))
      }
    }
  }
}

///|
test "early results survive the clobber until their spill writeback" {
  let v = value(0)
  let r0 = int_reg(0)
  let r1 = int_reg(1)
  for role in [@regalloc.OperandRole::Def, UseDef] {
    let write = @regalloc.Operand::def(v).with_timing(Early)
    let function : CfgTestFunction = {
      value_count: 1,
      blocks: [[0, 1]],
      entry_values: if role is UseDef {
        [v]
      } else {
        []
      },
      instructions: [
        [{ ..write, role, }],
        [@regalloc.Operand::use_reg(v).with_constraint(AnyLocation)],
      ],
      clobbers: [[r0], []],
      successors: [[]],
      parameters: [[]],
      edge_arguments: [[]],
    }
    let plan = @regalloc.allocate_function(function, MachineEnv([], [r0, r1]))
    assert_eq(plan.operand_location(0, 0), Some(@regalloc.Location::reg(r1)))
  }
}

///|
test "a clobbered dead early definition needs no writeback" {
  let v = value(0)
  let r0 = int_reg(0)
  let write = @regalloc.Operand::def(v).with_constraint(FixedReg(r0))
  let early = write.with_timing(Early)
  for defs in [[early], [early, write]] {
    let function : CfgTestFunction = {
      value_count: 1,
      blocks: [[0]],
      entry_values: [],
      instructions: [defs],
      clobbers: [[r0]],
      successors: [[]],
      parameters: [[]],
      edge_arguments: [[]],
    }
    let plan = @regalloc.allocate_function(function, MachineEnv([], [r0]))
    assert_eq(plan.operand_location(0, 0), Some(@regalloc.Location::reg(r0)))
    assert_eq(plan.edits().length(), defs.length() - 1)
  }
}

///|
test "early inputs leave a surviving scratch for late inputs" {
  let r0 = int_reg(0)
  let r1 = int_reg(1)
  let function : CfgTestFunction = {
    value_count: 2,
    blocks: [[0]],
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0)),
        @regalloc.Operand::use_reg(value(1)).with_timing(Late),
      ],
    ],
    clobbers: [[r1]],
    successors: [[]],
    entry_values: [value(0), value(1)],
    parameters: [[]],
    edge_arguments: [[]],
  }
  for scratch in [[r0, r1], [r1, r0]] {
    let plan = @regalloc.allocate_function(function, MachineEnv([], scratch))
    assert_eq(plan.operand_location(0, 0), Some(@regalloc.Location::reg(r1)))
    assert_eq(plan.operand_location(0, 1), Some(@regalloc.Location::reg(r0)))
  }
}

///|
test "safepoint metadata keeps a live root at its value home" {
  let function : CfgTestFunction = {
    value_count: 1,
    blocks: [[0, 1]],
    instructions: [
      [@regalloc.Operand::def(value(0))],
      [
        @regalloc.Operand::use_reg(value(0))
        .with_constraint(PreservedHome)
        .with_timing(Late),
      ],
    ],
    clobbers: [[], [int_reg(0)]],
    successors: [[]],
    entry_values: [],
    parameters: [[]],
    edge_arguments: [[]],
  }
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([int_reg(0)], [int_reg(1)]),
  )
  debug_inspect(
    (plan.value_location(0), plan.operand_location(1, 0), plan.edits()),
    content=(
      #|(
      #|  Some(Spill(0)),
      #|  Some(Spill(0)),
      #|  [
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Reg(p0:int),
      #|      to: Spill(0),
      #|      position: After(0),
      #|    },
      #|  ],
      #|)
    ),
  )
}

///|
test "safepoint metadata may use an unclobbered register home" {
  let function : CfgTestFunction = {
    value_count: 1,
    blocks: [[0, 1]],
    instructions: [
      [@regalloc.Operand::def(value(0))],
      [
        @regalloc.Operand::use_reg(value(0))
        .with_constraint(PreservedHome)
        .with_timing(Late),
      ],
    ],
    clobbers: [[], [int_reg(0)]],
    successors: [[]],
    entry_values: [],
    parameters: [[]],
    edge_arguments: [[]],
  }
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([int_reg(0), int_reg(1)], [int_reg(2)]),
  )
  debug_inspect(
    (plan.value_location(0), plan.operand_location(1, 0), plan.edits()),
    content="(Some(Reg(p1:int)), Some(Reg(p1:int)), [])",
  )
}

///|
test "backtracking parks cold live-through values outside hot loops" {
  let instructions : Array[Array[@regalloc.Operand]] = []
  for _ in 0..<19 {
    instructions.push([])
  }
  instructions.push([
    {
      vreg: value(3),
      role: UseDef,
      constraint: AnyReg,
      preference: None,
      tie_id: -1,
      timing: Early,
    },
    {
      vreg: value(4),
      role: UseDef,
      constraint: AnyReg,
      preference: None,
      tie_id: -1,
      timing: Early,
    },
  ])
  instructions.push([])
  instructions.push([
    @regalloc.Operand::use_reg(value(0)),
    @regalloc.Operand::use_reg(value(0)),
    @regalloc.Operand::use_reg(value(0)),
    @regalloc.Operand::use_reg(value(0)),
  ])
  let function : CfgTestFunction = {
    value_count: 5,
    blocks: [[], Array::makei(20, index => index), [21], [20]],
    instructions,
    clobbers: Array::makei(22, _ => []),
    successors: [[1], [3, 2], [], [1]],
    entry_values: [value(0), value(1), value(2)],
    parameters: [[], [value(3), value(4)], [], []],
    edge_arguments: [
      [[value(1), value(2)]],
      [[], []],
      [],
      [[value(3), value(4)]],
    ],
  }
  inspect(
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0), int_reg(1)], [int_reg(2)]),
    ),
    content=(
      #|{
      #|  value_locations: [
      #|    Some(Spill(0)),
      #|    Some(Reg(p1:int)),
      #|    Some(Reg(p0:int)),
      #|    Some(Reg(p1:int)),
      #|    Some(Reg(p0:int)),
      #|  ],
      #|  operand_assignments: [
      #|    { instruction: 19, operand: 0, location: Reg(p1:int) },
      #|    { instruction: 19, operand: 1, location: Reg(p0:int) },
      #|    { instruction: 21, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 21, operand: 1, location: Reg(p0:int) },
      #|    { instruction: 21, operand: 2, location: Reg(p0:int) },
      #|    { instruction: 21, operand: 3, location: Reg(p0:int) },
      #|  ],
      #|  edits: [
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p0:int),
      #|      position: Before(21),
      #|    },
      #|  ],
      #|  spill_slots: [{ size: 8, alignment: 8 }],
      #|}
    ),
  )
}

///|
test "backtracking shares a spill home across a loop-carried SSA bundle" {
  let function : CfgTestFunction = {
    value_count: 3,
    blocks: [[], [0], []],
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0)).with_timing(Early),
        @regalloc.Operand::def(value(1)).with_timing(Late),
      ],
    ],
    clobbers: [[]],
    successors: [[1], [1, 2], []],
    entry_values: [value(2)],
    parameters: [[], [value(0)], []],
    edge_arguments: [[[value(2)]], [[value(1)], []], []],
  }
  inspect(
    @regalloc.allocate_function(
      function,
      MachineEnv([], [int_reg(0), int_reg(1)]),
    ),
    content=(
      #|{
      #|  value_locations: [Some(Spill(0)), Some(Spill(0)), Some(Spill(0))],
      #|  operand_assignments: [
      #|    { instruction: 0, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 0, operand: 1, location: Reg(p0:int) },
      #|  ],
      #|  edits: [
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p0:int),
      #|      position: Before(0),
      #|    },
      #|    {
      #|      value: { id: 1, class: Int },
      #|      from: Reg(p0:int),
      #|      to: Spill(0),
      #|      position: After(0),
      #|    },
      #|  ],
      #|  spill_slots: [{ size: 8, alignment: 8 }],
      #|}
    ),
  )
}

///|
test "backtracking reloads a resident segment only once" {
  let function : CfgTestFunction = {
    value_count: 1,
    blocks: [[0, 1], [2], [3, 4]],
    instructions: [
      [@regalloc.Operand::use_reg(value(0))],
      [@regalloc.Operand::use_reg(value(0))],
      [],
      [@regalloc.Operand::use_reg(value(0))],
      [@regalloc.Operand::use_reg(value(0))],
    ],
    clobbers: [[], [], [int_reg(0)], [], []],
    successors: [[1], [2], []],
    entry_values: [value(0)],
    parameters: [[], [], []],
    edge_arguments: [[[]], [[]], []],
  }
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([int_reg(0)], [int_reg(1)]),
  )
  debug_inspect(
    plan.edits(),
    content=(
      #|[
      #|  {
      #|    value: { id: 0, class: Int },
      #|    from: Spill(0),
      #|    to: Reg(p0:int),
      #|    position: Before(0),
      #|  },
      #|  {
      #|    value: { id: 0, class: Int },
      #|    from: Spill(0),
      #|    to: Reg(p0:int),
      #|    position: Before(3),
      #|  },
      #|]
    ),
  )
}

///|
test "backtracking coalesces conflict-free edges and preserves loop transfers" {
  let function : CfgTestFunction = {
    value_count: 7,
    blocks: [[0], [1, 2]],
    instructions: [
      [],
      [
        @regalloc.Operand::use_reg(value(3)).with_timing(Early),
        @regalloc.Operand::use_reg(value(4)).with_timing(Early),
        @regalloc.Operand::def(value(6)).with_timing(Late),
      ],
      [],
    ],
    clobbers: [[], [], []],
    successors: [[1], [1]],
    entry_values: [value(0), value(1), value(2)],
    parameters: [[], [value(3), value(4), value(5)]],
    edge_arguments: [
      [[value(0), value(1), value(2)]],
      [[value(4), value(6), value(5)]],
    ],
  }
  inspect(
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0), int_reg(1), int_reg(2), int_reg(3)], [int_reg(4)]),
    ),
    content=(
      #|{
      #|  value_locations: [
      #|    Some(Reg(p2:int)),
      #|    Some(Reg(p0:int)),
      #|    Some(Reg(p1:int)),
      #|    Some(Reg(p2:int)),
      #|    Some(Reg(p0:int)),
      #|    Some(Reg(p1:int)),
      #|    Some(Reg(p2:int)),
      #|  ],
      #|  operand_assignments: [
      #|    { instruction: 1, operand: 0, location: Reg(p2:int) },
      #|    { instruction: 1, operand: 1, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 2, location: Reg(p2:int) },
      #|  ],
      #|  edits: [
      #|    {
      #|      value: { id: 4, class: Int },
      #|      from: Reg(p0:int),
      #|      to: Reg(p2:int),
      #|      position: Edge(source_block=1, successor_index=0),
      #|    },
      #|    {
      #|      value: { id: 6, class: Int },
      #|      from: Reg(p2:int),
      #|      to: Reg(p0:int),
      #|      position: Edge(source_block=1, successor_index=0),
      #|    },
      #|  ],
      #|  spill_slots: [],
      #|}
    ),
  )
}

///|
test "backtracking coalesces the conflict-free side of a critical-edge parameter" {
  let function : CfgTestFunction = {
    value_count: 3,
    blocks: [[0], [1], [2]],
    instructions: [
      [@regalloc.Operand::use_reg(value(0))],
      [@regalloc.Operand::def(value(1))],
      [@regalloc.Operand::use_reg(value(2))],
    ],
    clobbers: [[], [], []],
    successors: [[1, 2], [2], []],
    entry_values: [value(0)],
    parameters: [[], [], [value(2)]],
    edge_arguments: [[[], [value(0)]], [[value(1)]], []],
  }
  inspect(
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0), int_reg(1)], [int_reg(2)]),
    ),
    content=(
      #|{
      #|  value_locations: [Some(Reg(p0:int)), Some(Reg(p0:int)), Some(Reg(p0:int))],
      #|  operand_assignments: [
      #|    { instruction: 0, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 2, operand: 0, location: Reg(p0:int) },
      #|  ],
      #|  edits: [],
      #|  spill_slots: [],
      #|}
    ),
  )
}

///|
test "soft register preference chooses a legal home without an edit" {
  let function : TestFunction = {
    value_count: 1,
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0))
        .with_constraint(AnyLocation)
        .with_preference(int_reg(2)),
      ],
    ],
    block_parameters: [value(0)],
  }
  inspect(
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0), int_reg(1), int_reg(2)], [int_reg(3)]),
    ),
    content=(
      #|{
      #|  value_locations: [Some(Reg(p2:int))],
      #|  operand_assignments: [{ instruction: 0, operand: 0, location: Reg(p2:int) }],
      #|  edits: [],
      #|  spill_slots: [],
      #|}
    ),
  )
}

///|
test "non-allocatable register preference is rejected structurally" {
  let function : TestFunction = {
    value_count: 1,
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0))
        .with_constraint(AnyLocation)
        .with_preference(int_reg(9)),
      ],
    ],
    block_parameters: [value(0)],
  }
  try
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0)], [int_reg(1)]),
    )
  catch {
    error =>
      debug_inspect(
        error,
        content=(
          #|InvalidPreference(vreg={ id: 0, class: Int }, preferred=p9:int)
        ),
      )
  } noraise {
    _ => fail("expected an invalid preference error")
  }
}

///|
test "backtracking honors a fixed-register operand" {
  let function : TestFunction = {
    value_count: 1,
    block_parameters: [value(0)],
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0)).with_constraint(
          FixedReg(int_reg(1)),
        ),
      ],
    ],
  }
  inspect(
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0), int_reg(1)], [int_reg(2)]),
    ),
    content=(
      #|{
      #|  value_locations: [Some(Reg(p1:int))],
      #|  operand_assignments: [{ instruction: 0, operand: 0, location: Reg(p1:int) }],
      #|  edits: [],
      #|  spill_slots: [],
      #|}
    ),
  )
}

///|
test "backtracking preserves tied and fixed operands across a clobber" {
  let function : CfgTestFunction = {
    value_count: 2,
    blocks: [[0, 1]],
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0)).with_tie(0),
        @regalloc.Operand::def(value(1)).with_tie(0),
      ],
      [
        @regalloc.Operand::use_reg(value(1)).with_constraint(
          FixedReg(int_reg(1)),
        ),
      ],
    ],
    clobbers: [[], [int_reg(0)]],
    successors: [[]],
    entry_values: [value(0)],
    parameters: [[]],
    edge_arguments: [[]],
  }
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([int_reg(0), int_reg(1)], [int_reg(2)]),
  )
  debug_inspect(
    (
      plan.operand_location(0, 0),
      plan.operand_location(0, 1),
      plan.operand_location(1, 0),
    ),
    content=(
      #|(Some(Reg(p1:int)), Some(Reg(p1:int)), Some(Reg(p1:int)))
    ),
  )
  inspect(plan.edits().length(), content="0")
}

///|
test "backtracking applies AnyReg to a sparse tied group" {
  let function : TestFunction = {
    value_count: 2,
    block_parameters: [value(0)],
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0))
        .with_constraint(AnyLocation)
        .with_tie(7),
        @regalloc.Operand::def(value(1)).with_constraint(AnyReg).with_tie(7),
      ],
    ],
  }
  let plan = @regalloc.allocate_function(function, MachineEnv([], [int_reg(0)]))
  debug_inspect(
    (plan.operand_location(0, 0), plan.operand_location(0, 1)),
    content=(
      #|(Some(Reg(p0:int)), Some(Reg(p0:int)))
    ),
  )
}

///|
test "backtracking borrows an allocatable register when spill temporaries are exhausted" {
  let function : TestFunction = {
    value_count: 4,
    block_parameters: [value(0), value(1), value(2), value(3)],
    instructions: [
      [
        @regalloc.Operand::use_reg(value(1)),
        @regalloc.Operand::use_reg(value(2)),
        @regalloc.Operand::use_reg(value(3)),
      ],
      [
        @regalloc.Operand::use_reg(value(0)),
        @regalloc.Operand::use_reg(value(0)),
        @regalloc.Operand::use_reg(value(0)),
        @regalloc.Operand::use_reg(value(0)),
      ],
    ],
  }
  inspect(
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0)], [int_reg(1), int_reg(2)]),
    ),
    content=(
      #|{
      #|  value_locations: [Some(Reg(p0:int)), Some(Spill(0)), Some(Spill(1)), Some(Spill(2))],
      #|  operand_assignments: [
      #|    { instruction: 0, operand: 0, location: Reg(p1:int) },
      #|    { instruction: 0, operand: 1, location: Reg(p2:int) },
      #|    { instruction: 0, operand: 2, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 1, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 2, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 3, location: Reg(p0:int) },
      #|  ],
      #|  edits: [
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Reg(p0:int),
      #|      to: Spill(3),
      #|      position: Before(0),
      #|    },
      #|    {
      #|      value: { id: 3, class: Int },
      #|      from: Spill(2),
      #|      to: Reg(p0:int),
      #|      position: Before(0),
      #|    },
      #|    {
      #|      value: { id: 1, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p1:int),
      #|      position: Before(0),
      #|    },
      #|    {
      #|      value: { id: 2, class: Int },
      #|      from: Spill(1),
      #|      to: Reg(p2:int),
      #|      position: Before(0),
      #|    },
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Spill(3),
      #|      to: Reg(p0:int),
      #|      position: After(0),
      #|    },
      #|  ],
      #|  spill_slots: [
      #|    { size: 8, alignment: 8 },
      #|    { size: 8, alignment: 8 },
      #|    { size: 8, alignment: 8 },
      #|    { size: 8, alignment: 8 },
      #|  ],
      #|}
    ),
  )
}

///|
test "backtracking keeps edit-only scratch registers out of instruction operands" {
  let function : TestFunction = {
    value_count: 3,
    block_parameters: [value(0), value(1), value(2)],
    instructions: [
      [
        @regalloc.Operand::use_reg(value(1)),
        @regalloc.Operand::use_reg(value(2)),
      ],
      [
        @regalloc.Operand::use_reg(value(0)),
        @regalloc.Operand::use_reg(value(0)),
        @regalloc.Operand::use_reg(value(0)),
        @regalloc.Operand::use_reg(value(0)),
      ],
    ],
  }
  let environment = @regalloc.MachineEnv([int_reg(0), int_reg(1)], [int_reg(2)]).with_operand_scratch_regs([],
  )
  inspect(
    @regalloc.allocate_function(function, environment),
    content=(
      #|{
      #|  value_locations: [Some(Reg(p0:int)), Some(Reg(p1:int)), Some(Spill(0))],
      #|  operand_assignments: [
      #|    { instruction: 0, operand: 0, location: Reg(p1:int) },
      #|    { instruction: 0, operand: 1, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 0, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 1, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 2, location: Reg(p0:int) },
      #|    { instruction: 1, operand: 3, location: Reg(p0:int) },
      #|  ],
      #|  edits: [
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Reg(p0:int),
      #|      to: Spill(1),
      #|      position: Before(0),
      #|    },
      #|    {
      #|      value: { id: 2, class: Int },
      #|      from: Spill(0),
      #|      to: Reg(p0:int),
      #|      position: Before(0),
      #|    },
      #|    {
      #|      value: { id: 0, class: Int },
      #|      from: Spill(1),
      #|      to: Reg(p0:int),
      #|      position: After(0),
      #|    },
      #|  ],
      #|  spill_slots: [{ size: 8, alignment: 8 }, { size: 8, alignment: 8 }],
      #|}
    ),
  )
}

///|
/// The observer contract says every phase that opens is followed, eventually,
/// by exactly one `None`. A failing allocation is still an allocation that
/// ended, so it owes that event too — without it, whoever is measuring is
/// left holding a phase that never closed, and it is always the phase that
/// failed, which is the one worth seeing.
///
/// A `FixedReg` preference for a register outside the allocatable set gets
/// all the way through the pipeline before the plan verifier rejects it, so
/// this drives the real path rather than a contrived one.
test "a failed allocation still ends the observer's phase sequence" {
  let events : Array[String] = []
  let config = @regalloc.RegallocConfig(
    observer=Some(phase => {
      events.push(
        match phase {
          Some(named) => "\{named}"
          None => "END"
        },
      )
    }),
  )
  let function : TestFunction = {
    value_count: 1,
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0)).with_constraint(
          FixedReg(int_reg(9)),
        ),
      ],
    ],
    block_parameters: [value(0)],
  }
  let mut raised = false
  try
    @regalloc.allocate_function(function, MachineEnv([int_reg(0)], []), config~)
    |> ignore
  catch {
    _ => raised = true
  }
  inspect(raised, content="true")
  inspect(
    events.join(","),
    content="input_validation,live_ranges,segment_construction,bundle_formation,bundle_allocation,home_assignment,operand_assignment,edge_transfers,edit_resolution,verification,END",
  )
  // The terminator arrives once, at the end, not for every phase.
  inspect(events.filter(event => event == "END").length(), content="1")
}

///|
/// Input validation is an attributed phase too. A rejection there must expose
/// both the phase and its matching terminator rather than hiding adapter work
/// inside the preceding caller-owned phase.
test "an input-validation rejection closes its attributed phase" {
  let events : Array[String] = []
  let config = @regalloc.RegallocConfig(
    observer=Some(phase => {
      events.push(
        match phase {
          Some(named) => "\{named}"
          None => "END"
        },
      )
    }),
  )
  let function : TestFunction = {
    value_count: 1,
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0))
        .with_constraint(AnyLocation)
        .with_preference(int_reg(9)),
      ],
    ],
    block_parameters: [value(0)],
  }
  let mut raised = false
  try
    @regalloc.allocate_function(
      function,
      MachineEnv([int_reg(0)], [int_reg(1)]),
      config~,
    )
    |> ignore
  catch {
    _ => raised = true
  }
  inspect(raised, content="true")
  inspect(events.join(","), content="input_validation,END")
}

///|
test "allocation session resets scratch between serial functions" {
  let environment = @regalloc.MachineEnv([int_reg(0), int_reg(1)], [int_reg(2)])
  let larger : TestFunction = {
    value_count: 3,
    instructions: [
      [@regalloc.Operand::def(value(0)), @regalloc.Operand::def(value(1))],
      [@regalloc.Operand::use_reg(value(0)), @regalloc.Operand::def(value(2))],
      [
        @regalloc.Operand::use_reg(value(1)),
        @regalloc.Operand::use_reg(value(2)),
      ],
    ],
    block_parameters: [],
  }
  let smaller : TestFunction = {
    value_count: 1,
    instructions: [
      [@regalloc.Operand::def(value(0))],
      [@regalloc.Operand::use_reg(value(0))],
    ],
    block_parameters: [],
  }
  let expected_larger = @regalloc.allocate_function(larger, environment).to_string()
  let expected_smaller = @regalloc.allocate_function(smaller, environment).to_string()
  let session = @regalloc.AllocationSession()
  inspect(
    session.allocate_function(larger, environment).to_string() ==
    expected_larger,
    content="true",
  )
  inspect(
    session.allocate_function(smaller, environment).to_string() ==
    expected_smaller,
    content="true",
  )
  inspect(
    session.allocate_function(larger, environment).to_string() ==
    expected_larger,
    content="true",
  )
}

///|
test "a value read by consecutive clobbering calls survives phase splits" {
  let r0 = int_reg(0)
  let read = @regalloc.Operand::use_reg(value(0))
  let function : CfgTestFunction = {
    value_count: 1,
    blocks: [[0, 1, 2, 3]],
    instructions: [[@regalloc.Operand::def(value(0))], [read], [read], [read]],
    clobbers: [[], [r0], [r0], []],
    successors: [[]],
    entry_values: [],
    parameters: [[]],
    edge_arguments: [[]],
  }
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([r0], [int_reg(1)]),
    config=RegallocConfig(verify=true),
  )
  assert_true(plan.value_location(0).unwrap().is_spill())
}

///|
test "spill homes protect edge arguments through a late terminator definition" {
  let function : CfgTestFunction = {
    value_count: 3,
    blocks: [[], [0], [1]],
    instructions: [
      [@regalloc.Operand::def(value(1)).with_constraint(AnyLocation)],
      [@regalloc.Operand::use_reg(value(2))],
    ],
    clobbers: [[], []],
    successors: [[1], [2], []],
    entry_values: [value(0)],
    parameters: [[], [], [value(2)]],
    edge_arguments: [[[]], [[value(0)]], []],
  }
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([], [int_reg(0)]),
    config=RegallocConfig(verify=true),
  )
  assert_true(plan.value_location(0) != plan.value_location(1))
}

///|
test "a loop invariant materializes its spill home on the exit edge" {
  let v = value(0)
  let r = int_reg(0)
  let function : CfgTestFunction = {
    value_count: 1,
    blocks: [[0], [1], [2, 3]],
    instructions: [
      [@regalloc.Operand::def(v)],
      [@regalloc.Operand::use_reg(v)],
      [],
      [@regalloc.Operand::use_reg(v)],
    ],
    clobbers: [[], [], [r], []],
    successors: [[1], [1, 2], []],
    entry_values: [],
    parameters: [[], [], []],
    edge_arguments: [[[]], [[], []], []],
  }
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([r], [int_reg(1)]),
    config=RegallocConfig(verify=true),
  )
  debug_inspect(
    plan.edits().map(edit => edit.position),
    content="[Before(3), Edge(source_block=1, successor_index=1)]",
  )
}

///|
test "fixed phase keeps a dying early input out of the fixed input register" {
  let r0 = int_reg(0)
  let function : CfgTestFunction = {
    value_count: 2,
    blocks: [[0, 1]],
    instructions: [
      [@regalloc.Operand::def(value(1))],
      [
        @regalloc.Operand::use_reg(value(0)).with_constraint(FixedReg(r0)),
        @regalloc.Operand::use_reg(value(1)),
      ],
    ],
    clobbers: [[r0], []],
    successors: [[]],
    entry_values: [value(0)],
    parameters: [[]],
    edge_arguments: [[]],
  }
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([r0], [int_reg(1)]),
  )
  inspect(
    plan.operand_location(1, 0) != plan.operand_location(1, 1),
    content="true",
  )
}

///|
test "fixed phase keeps a dead late output distinct from a spilled fixed output" {
  let r0 = int_reg(0)
  let function : CfgTestFunction = {
    value_count: 2,
    blocks: [[0, 1, 2]],
    instructions: [
      [
        @regalloc.Operand::def(value(0)).with_constraint(FixedReg(r0)),
        @regalloc.Operand::def(value(1)),
      ],
      [],
      [@regalloc.Operand::use_reg(value(0))],
    ],
    clobbers: [[], [r0], []],
    successors: [[]],
    entry_values: [],
    parameters: [[]],
    edge_arguments: [[]],
  }
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([r0], [int_reg(1)]),
  )
  inspect(plan.value_location(0).unwrap().is_spill(), content="true")
  inspect(
    plan.operand_location(0, 0) != plan.operand_location(0, 1),
    content="true",
  )
}

///|
test "fixed phase lets an early result stay in the fixed input register" {
  let r0 = int_reg(0)
  let function : TestFunction = {
    value_count: 2,
    block_parameters: [value(0)],
    instructions: [
      [
        @regalloc.Operand::use_reg(value(0)).with_constraint(FixedReg(r0)),
        @regalloc.Operand::def(value(1))
        .with_constraint(FixedReg(r0))
        .with_timing(Early),
      ],
      [
        @regalloc.Operand::use_reg(value(0)),
        @regalloc.Operand::use_reg(value(1)).with_constraint(FixedReg(r0)),
      ],
    ],
  }
  let plan = @regalloc.allocate_function(
    function,
    MachineEnv([r0, int_reg(1)], [int_reg(2)]),
  )
  inspect(plan.value_location(1) == plan.operand_location(0, 1), content="true")
  inspect(
    plan.edits().filter(edit => edit.value == value(1)).length(),
    content="0",
  )
}

///|
test "late outputs reuse the register consumed by a late read" {
  let r0 = int_reg(0)
  let r1 = int_reg(1)
  let input = @regalloc.Operand::use_reg(value(0)).with_timing(Late)
  let output = @regalloc.Operand::def(value(1))
  let fixed = @regalloc.Operand::def(value(2)).with_constraint(FixedReg(r0))
  let next = [
    @regalloc.Operand::use_reg(value(1)),
    @regalloc.Operand::use_reg(value(2)),
  ]
  for
    operands in [
      [input, output, fixed],
      [fixed, output, input],
      [input, input.with_tie(0), output.with_tie(0), fixed],
      [fixed, output.with_tie(0), input.with_tie(0), input],
    ] {
    let function = single_block(3, [operands, next], [[r0], []], entry_values=[
      value(0),
    ])
    for env in [@regalloc.MachineEnv([r0], [r1]), MachineEnv([r0, r1], [])] {
      let plan = @regalloc.allocate_function(
        function,
        env,
        config=RegallocConfig(verify=true),
      )
      for index, op in operands {
        let expected = if op.vreg == fixed.vreg { r0 } else { r1 }
        assert_eq(
          plan.operand_location(0, index),
          Some(@regalloc.Location::reg(expected)),
        )
      }
    }
  }
}

///|
test "splitting a UseDef range preserves a live entry register" {
  let a = @regalloc.Operand::use_reg(value(0))
  let b = @regalloc.Operand::use_reg(value(1))
  let c = @regalloc.Operand::use_reg(value(2)).with_timing(Late)
  let late_a = a.with_timing(Late).with_constraint(AnyLocation)
  let late_b = b.with_timing(Late).with_constraint(AnyLocation)
  let f = single_block(
    3,
    [
      [a, b],
      [c],
      [{ ..late_a, role: UseDef, }, { ..late_b, role: UseDef, }],
      [late_a, late_b],
    ],
    [[], [], [], [int_reg(0)]],
    entry_values=[value(0), value(1), value(2)],
  )
  let env = @regalloc.MachineEnv([int_reg(0), int_reg(1)], [
    int_reg(2),
    int_reg(3),
  ])
  @regalloc.allocate_function(f, env, config=RegallocConfig(verify=true))
  |> ignore
}
