///|
/// Adapter from selected VCode to generic register allocation.
priv struct VCodeFunctionView[Inst] {
  function : @vcode.Function[Inst]
  starts : FixedArray[Int32]
  instructions : FixedArray[Int32]
  reads_value_homes : (Inst) -> Bool
  returns_twice : (Inst) -> Bool
  reusable_inputs : ((Inst) -> Int32)?
}

///|
fn[Inst] VCodeFunctionView::VCodeFunctionView(
  function : @vcode.Function[Inst],
  reads_value_homes~ : (Inst) -> Bool = _ => true,
  returns_twice~ : (Inst) -> Bool = _ => false,
  reusable_inputs? : (Inst) -> Int32,
) -> VCodeFunctionView[Inst] {
  // Each allocation pass walks the same validated instruction order.
  let starts = FixedArray::make(function.block_count() + 1, 0)
  let instructions = FixedArray::make(function.instruction_count(), 0)
  for block in 0..<function.block_count() {
    let start = starts[block]
    let count = function.allocation_block_instruction_count(block)
    for index in 0..<count {
      instructions[start + index] = function.allocation_block_instruction_at(
        block, index,
      )
    }
    starts[block + 1] = start + count
  }
  {
    function,
    starts,
    instructions,
    reads_value_homes,
    returns_twice,
    reusable_inputs,
  }
}

///|
fn regalloc_value_size(ty : @native.ValueType) -> Int32 {
  match ty {
    I32 | F32 => 4
    I64 | F64 | Ptr64 | GcRef64 => 8
    V128 => 16
  }
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn value_count(
  self,
) -> Int32 {
  self.function.value_count()
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn value_class(
  self,
  value,
) -> @regalloc.RegClass {
  @vcode.reg_class_for_value_type(self.function.allocation_value_type_at(value))
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn value_spill_size(
  self,
  value,
) -> Int32 {
  regalloc_value_size(self.function.allocation_value_type_at(value))
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn value_spill_alignment(
  self,
  value,
) -> Int32 {
  regalloc_value_size(self.function.allocation_value_type_at(value))
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn values_share_spill_slot(
  self,
  lhs,
  rhs,
) -> Bool {
  self.function.allocation_value_type_at(lhs) ==
  self.function.allocation_value_type_at(rhs)
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn has_spill_slot_classes(
  _self,
) -> Bool {
  true
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn entry_value_count(
  self,
) -> Int32 {
  self.function.parameter_count()
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn entry_value_at(
  self,
  parameter,
) -> @regalloc.VirtualReg {
  self.function.allocation_entry_value_at(parameter)
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn block_count(
  self,
) -> Int32 {
  self.function.block_count()
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn block_id_at(
  self,
  block,
) -> Int32 {
  self.function.allocation_layout_block_id_at(block)
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn block_parameter_count(
  self,
  block,
) -> Int32 {
  self.function.allocation_block_parameter_count(block)
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn block_parameter_at(
  self,
  block,
  parameter,
) -> @regalloc.VirtualReg {
  self.function.allocation_block_parameter_at(block, parameter)
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn block_instruction_count(
  self,
  block,
) -> Int32 {
  self.starts[block + 1] - self.starts[block]
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn block_instruction_at(
  self,
  block,
  instruction,
) -> Int32 {
  self.instructions[self.starts[block] + instruction]
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn block_successor_count(
  self,
  block,
) -> Int32 {
  self.function.allocation_block_successor_count(block)
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn block_successor_at(
  self,
  block,
  successor,
) -> Int32 {
  self.function.allocation_block_successor_at(block, successor)
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn edge_argument_count(
  self,
  block,
  successor,
) -> Int32 {
  self.function.allocation_edge_argument_count(block, successor)
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn edge_argument_at(
  self,
  block,
  successor,
  argument,
) -> @regalloc.VirtualReg {
  self.function.allocation_edge_argument_at(block, successor, argument)
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn instruction_operands(
  self,
  instruction,
) -> ArrayView[@regalloc.Operand] {
  self.function.allocation_instruction_operands(instruction)
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn instruction_clobbers(
  self,
  instruction,
) -> ArrayView[@regalloc.PhysicalReg] {
  self.function.allocation_instruction_clobbers(instruction)
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn instruction_returns_twice(
  self,
  instruction,
) -> Bool {
  let handle = self.function.instruction_at(instruction).unwrap()
  (self.returns_twice)(self.function.instruction(handle).unwrap())
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn instruction_reads_value_homes(
  self,
  instruction,
) -> Bool {
  let handle = self.function.instruction_at(instruction).unwrap()
  (self.reads_value_homes)(self.function.instruction(handle).unwrap())
}

///|
impl[Inst] @regalloc.FunctionView for VCodeFunctionView[Inst] with fn instruction_reusable_inputs(
  self,
  instruction,
) -> Int32 {
  guard self.reusable_inputs is Some(reusable_inputs) else { return 0 }
  let handle = self.function.instruction_at(instruction).unwrap()
  reusable_inputs(self.function.instruction(handle).unwrap())
}
