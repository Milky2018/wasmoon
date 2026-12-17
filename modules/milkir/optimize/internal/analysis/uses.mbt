///|
/// Compute use counts for all values in a function
pub fn compute_use_counts(func : @milkir.Function) -> Array[Int32] {
  let counts = FixedArray::make(func.next_value_id, 0)
  for block in func.blocks {
    for inst_id in block.instruction_ids() {
      let inst = func.instruction_at(inst_id)
      match inst.operands {
        [] => ()
        [value] => counts[value.id] += 1
        [lhs, rhs] => {
          counts[lhs.id] += 1
          counts[rhs.id] += 1
        }
        operands =>
          for op in operands {
            counts[op.id] += 1
          }
      }
    }
    if block.terminator is Some(term) {
      match term {
        Jump(_, args) | Return(args) =>
          for value in args {
            counts[value.id] += 1
          }
        Branch(cond, _, true_args, _, false_args) => {
          counts[cond.id] += 1
          for value in true_args {
            counts[value.id] += 1
          }
          for value in false_args {
            counts[value.id] += 1
          }
        }
        Brz(cond, _, _) | Brnz(cond, _, _) => counts[cond.id] += 1
        BrTable(index, _, _) => counts[index.id] += 1
        Trap(_, _) | TrapExit(_) => ()
      }
    }
  }
  Array::from_fixed_array(counts)
}
