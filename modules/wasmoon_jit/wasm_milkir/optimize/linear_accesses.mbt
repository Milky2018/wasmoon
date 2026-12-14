///|
/// Only a successful access or the memory minimum proves the original width.
/// Guard-page loads may otherwise trap on a byte discarded by the mask.
fn simplify_linear_accesses(f : @milkir.Function, minimum : Int64) -> Bool {
  let mut changed = false
  let mut uses : Array[Int32]? = None
  for block in f.blocks {
    let mut covered : (@milkir.Value, Int64)? = None
    let mut previous : @milkir.Inst? = None
    let mut replacements : Map[Int32, @milkir.Inst]? = None
    for id in block.instruction_ids() {
      let inst = f.instruction_by_id(id).unwrap()
      if inst.opcode is Scalar(IntBinary(And)) &&
        inst.args is [a, b] &&
        a.ty == I32 {
        let input = if is_constant(f, b, 255L) {
          a
        } else if is_constant(f, a, 255L) {
          b
        } else {
          continue
        }
        guard f.defining_inst(input) is Some(load) &&
          load.metadata.contains(NonTrappingUnshared) &&
          load.opcode is Memory(LoadAt(I32, off)) else {
          continue
        }
        if uses is None {
          uses = Some(@generic.compute_use_counts(f))
        }
        if uses.unwrap()[input.id] == 1 {
          load.set_opcode(Memory(LoadNarrowAt(I32, 8, false, off)))
          inst.set_opcode(Scalar(Copy))
          inst.args.clear()
          inst.args.push(input)
          changed = true
        }
        continue
      }
      if pure_address_op(inst.opcode) {
        continue
      }
      guard inst.opcode is Memory(LoadAt(I32, _) | StoreAt(I32, _)) &&
        heap_i32_address(f, inst) is Some((_, index, offset)) &&
        offset >= 0L &&
        offset <= 0xffffffffL else {
        previous = None
        covered = None
        continue
      }
      let addr = inst.args[0]
      let prior = if covered is Some((base, end)) &&
        @generic.same_address_expression(f, base, addr, 6) {
        if addr != base {
          inst.args[0] = base
          changed = true
        }
        end
      } else {
        0L
      }
      let end = offset + 4L
      let in_bounds = end <= prior ||
        (
          f.defining_inst(index) is Some({ opcode: Scalar(IntConst(k)), .. }) &&
          k >= 0L &&
          k + end <= minimum
        )
      covered = Some((inst.args[0], prior.max(end)))
      if in_bounds && !inst.metadata.contains(NonTrappingUnshared) {
        inst.add_metadata(NonTrappingUnshared)
        changed = true
      }
      if inst.opcode is Memory(LoadAt(_, _)) {
        // A data segment alone is mutable. A completed initializer of this
        // exact word proves its value even for a negative static RC header.
        if previous is Some(store) &&
          store.opcode is Memory(StoreAt(I32, off)) &&
          off == offset &&
          store.args[0] == inst.args[0] &&
          f.defining_inst(store.args[1])
          is Some({ opcode: Scalar(IntConst(k)), .. }) {
          inst.set_opcode(Scalar(IntConst(k)))
          inst.args.clear()
          changed = true
          continue
        }
        previous = None
        continue
      }
      // An ascending pair must not lose the first write when the second traps.
      if in_bounds &&
        previous is Some(first) &&
        first.opcode is Memory(StoreAt(I32, off)) &&
        off + 4L == offset &&
        @generic.same_address_expression(f, first.args[0], addr, 6) &&
        f.defining_inst(first.args[1])
        is Some({ opcode: Scalar(IntConst(lo)), .. }) &&
        f.defining_inst(inst.args[1])
        is Some({ opcode: Scalar(IntConst(hi)), .. }) {
        let packed = f.new_value(I64)
        let bits = (lo & 0xffffffffL) | (hi << 32)
        if replacements is None {
          replacements = Some(Map([]))
        }
        replacements.unwrap()[first.id] = f.new_inst(
          Scalar(IntConst(bits)),
          [],
          [packed],
        )
        inst.set_opcode(Memory(StoreAt(I64, off)))
        inst.args[1] = packed
        previous = None
        changed = true
      } else {
        previous = Some(inst)
      }
    }
    if replacements is Some(map) {
      block.set_instructions(
        block
        .instruction_ids()
        .map(id => map.get(id).unwrap_or(f.instruction_by_id(id).unwrap())),
      )
      for id, _ in map {
        f.discard_inst(f.instruction_by_id(id).unwrap())
      }
    }
  }
  changed
}

///|
fn pure_address_op(op : @milkir.Opcode) -> Bool {
  op
  is (GlobalValue(_)
  | Scalar(
    IntConst(_)
    | Copy
    | IntCompare(_)
    | IntBinary(Add | Sub | Mul | And | Or | Xor | ShiftLeft)
    | Convert(UnsignedExtend | SignedExtend | Bitcast),
  ))
}
