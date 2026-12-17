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
        heap_i32_address(f, inst) is Some((mem_base, index, offset)) &&
        offset >= 0L &&
        offset <= 0xffffffffL else {
        previous = None
        covered = None
        continue
      }
      let mut offset = offset
      let mut addr = inst.args[0]
      let prior = if covered is Some((base, end)) {
        if @generic.same_address_expression(f, base, addr, 6) {
          if addr != base {
            inst.args[0] = base
            addr = base
            changed = true
          }
          end
        } else if f.defining_inst(base)
          is Some({ opcode: Scalar(IntBinary(Add)), args: [mem_a, idx_a], .. }) &&
          f.defining_inst(addr)
          is Some({ opcode: Scalar(IntBinary(Add)), args: [mem_b, _], .. }) &&
          mem_a == mem_b &&
          f.defining_inst(idx_a)
          is Some({ opcode: Scalar(IntConst(k_base)), .. }) &&
          f.defining_inst(index) is Some({ opcode: Scalar(IntConst(k)), .. }) &&
          k_base >= 0L &&
          k + offset >= k_base &&
          k + offset - k_base <= 252L {
          let rel = k + offset - k_base
          inst.args[0] = base
          addr = base
          inst.set_opcode(
            match inst.opcode {
              Memory(LoadAt(ty, _)) => Memory(LoadAt(ty, rel))
              _ => Memory(StoreAt(I32, rel))
            },
          )
          offset = rel
          changed = true
          end
        } else {
          0L
        }
      } else {
        0L
      }
      let end = offset + 4L
      let in_bounds = end <= prior ||
        (
          f.defining_inst(inst.args[0])
          is Some({ opcode: Scalar(IntBinary(Add)), args: [_, idx], .. }) &&
          f.defining_inst(idx) is Some({ opcode: Scalar(IntConst(k)), .. }) &&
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
      // A descending pair may merge once the higher write is also proven in bounds.
      if in_bounds &&
        previous is Some(first) &&
        first.opcode is Memory(StoreAt(I32, off)) &&
        f.defining_inst(first.args[1])
        is Some({ opcode: Scalar(IntConst(first_bits)), .. }) &&
        f.defining_inst(inst.args[1])
        is Some({ opcode: Scalar(IntConst(second_bits)), .. }) {
        let merged_plan : (@milkir.Value, Int64, Int64, Int64)? = if (
            off + 4L == offset ||
            (off == offset + 4L && first.metadata.contains(NonTrappingUnshared))
          ) &&
          @generic.same_address_expression(f, first.args[0], addr, 6) {
          if off < offset {
            Some((addr, off, first_bits, second_bits))
          } else {
            Some((addr, offset, second_bits, first_bits))
          }
        } else if heap_i32_address(f, first) is Some((first_mem, first_idx, _)) &&
          first_mem == mem_base &&
          f.defining_inst(first_idx)
          is Some({ opcode: Scalar(IntConst(k1)), .. }) &&
          f.defining_inst(index) is Some({ opcode: Scalar(IntConst(k2)), .. }) &&
          k1 >= 0L &&
          k2 >= 0L {
          let c1 = k1 + off
          let c2 = k2 + offset
          if c1 + 4L == c2 {
            Some((first.args[0], off, first_bits, second_bits))
          } else if c1 == c2 + 4L &&
            first.metadata.contains(NonTrappingUnshared) {
            Some((addr, offset, second_bits, first_bits))
          } else {
            None
          }
        } else {
          None
        }
        if merged_plan is Some((target_addr, base_off, lo, hi)) {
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
          inst.set_opcode(Memory(StoreAt(I64, base_off)))
          inst.args[0] = target_addr
          inst.args[1] = packed
          covered = Some((target_addr, base_off + 8L))
          previous = None
          changed = true
        } else {
          previous = Some(inst)
        }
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
    if pair_adjacent_word_accesses(f, block) {
      changed = true
    }
  }
  changed
}

///|
/// Group two proven non-trapping 32-bit word accesses separated only by pure
/// scalar operations so target lowering can select paired load/store opcodes.
fn pair_adjacent_word_accesses(
  f : @milkir.Function,
  block : @milkir.Block,
) -> Bool {
  let ids = block.instruction_ids()
  if ids.length() < 3 {
    return false
  }
  let insts = ids.map(id => f.instruction_by_id(id).unwrap())
  let mut changed = false
  let mut i = 0
  while i + 2 < insts.length() {
    let first = insts[i]
    let (off_a, is_load) = match first.opcode {
      Memory(LoadAt(I32, off)) if first.metadata.contains(NonTrappingUnshared) =>
        (off, true)
      Memory(StoreAt(I32, off)) if first.metadata.contains(NonTrappingUnshared) =>
        (off, false)
      _ => {
        i += 1
        continue
      }
    }
    let mut j = i + 1
    while j < insts.length() && pure_address_op(insts[j].opcode) {
      j += 1
    }
    if j > i + 1 && j < insts.length() {
      let second = insts[j]
      let matched_off = match (is_load, second.opcode) {
        (true, Memory(LoadAt(I32, off_b)))
        | (false, Memory(StoreAt(I32, off_b))) if second.metadata.contains(
            NonTrappingUnshared,
          ) &&
          second.args[0] == first.args[0] => Some(off_b)
        _ => None
      }
      if matched_off is Some(off_b) {
        let low = off_a.min(off_b)
        if low >= 0L &&
          low <= 252L &&
          low % 4L == 0L &&
          off_a.max(off_b) == low + 4L {
          if is_load {
            for k = j; k > i + 1; k = k - 1 {
              insts[k] = insts[k - 1]
            }
            insts[i + 1] = second
            changed = true
            i += 2
            continue
          } else {
            for k in i..<(j - 1) {
              insts[k] = insts[k + 1]
            }
            insts[j - 1] = first
            changed = true
            i = j + 1
            continue
          }
        }
      }
    }
    i += 1
  }
  if changed {
    block.set_instructions(insts)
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
