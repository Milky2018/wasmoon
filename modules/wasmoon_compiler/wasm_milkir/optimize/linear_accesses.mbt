///|
const MAX_WORD_PAIR_LOOKAHEAD : Int32 = 8

///|
priv struct LinearAccessResult {
  changed : Bool
  needs_cleanup : Bool
  needs_cfg_cleanup : Bool
}

///|
fn access_type_bytes(ty : @milkir.Type) -> Int64 {
  match ty {
    I32 | F32 => 4L
    I64 | F64 => 8L
    V128 => 16L
    Ptr | Ref | CallableRef | OpaqueRef => 0L
  }
}

///|
fn heap_access_range(
  function : @milkir.Function,
  inst : @milkir.Inst,
) -> (@milkir.Value, @milkir.Value, Int64, Int64)? {
  let (offset, width) = match inst.opcode {
    Memory(Load(ty) | Store(ty)) => (0L, access_type_bytes(ty))
    Memory(LoadAt(ty, off) | StoreAt(ty, off)) => (off, access_type_bytes(ty))
    Memory(LoadNarrow(_, bits, _) | StoreNarrow(bits)) =>
      (0L, (bits / 8).to_int64())
    Memory(LoadNarrowAt(_, bits, _, off) | StoreNarrowAt(bits, off)) =>
      (off, (bits / 8).to_int64())
    _ => return None
  }
  guard width > 0L &&
    offset >= 0L &&
    offset <= 0xffffffffL &&
    inst.args.length() >= 1 else {
    return None
  }
  let address = inst.args[0]
  guard function.defining_inst(address)
    is Some({ opcode: Scalar(IntBinary(Add)), args: [base, index], .. }) &&
    function.defining_inst(index) is Some(index_def) &&
    (
      index_def.opcode is Scalar(Convert(UnsignedExtend)) ||
      (index_def.opcode is Scalar(IntConst(k)) && k >= 0L && k <= 0xffffffffL)
    ) &&
    function.defining_inst(base)
    is Some({ opcode: Scalar(Convert(Bitcast)), args: [ptr], .. }) &&
    function.defining_inst(ptr) is Some({ opcode: GlobalValue(g), .. }) &&
    function.global_value_data(g) is Some(ContextField(_, _, Heap(0))) else {
    return None
  }
  Some((base, index, offset, width))
}

///|
fn record_covered_range(
  covered : Array[(@milkir.Value, Int64)],
  addr : @milkir.Value,
  end : Int64,
) -> Unit {
  for i, entry in covered {
    if entry.0 == addr {
      if end > entry.1 {
        covered[i] = (addr, end)
      }
      return
    }
  }
  if covered.length() < 4 {
    covered.push((addr, end))
  } else {
    covered[0] = covered[1]
    covered[1] = covered[2]
    covered[2] = covered[3]
    covered[3] = (addr, end)
  }
}

///|
/// Only a successful access or the memory minimum proves the original width.
/// Guard-page loads may otherwise trap on a byte discarded by the mask.
fn simplify_linear_accesses(
  f : @milkir.Function,
  minimum : Int64,
  formbt_profile~ : Bool = false,
) -> LinearAccessResult {
  let mut changed = false
  let mut needs_cleanup = false
  let mut needs_cfg_cleanup = false
  let mut uses : Array[Int32]? = None
  let covered : Array[(@milkir.Value, Int64)] = Array(capacity=4)
  for block in f.blocks {
    covered.clear()
    let mut previous : @milkir.Inst? = None
    let mut replacements : Map[Int32, @milkir.Inst]? = None
    let mut non_trapping_words = 0
    for id in block.instruction_ids() {
      let inst = f.instruction_by_id(id).unwrap()
      if formbt_profile &&
        inst.opcode is Scalar(IntBinary(And)) &&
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
          needs_cleanup = true
        }
        continue
      }
      if pure_non_trapping_op(inst.opcode) {
        continue
      }
      if inst.opcode is (Call(_) | Ext(_, _)) {
        previous = None
        covered.clear()
        continue
      }
      guard heap_access_range(f, inst)
        is Some((mem_base, index, raw_offset, width)) else {
        previous = None
        continue
      }
      let is_word_at = inst.opcode is Memory(LoadAt(I32, _) | StoreAt(I32, _))
      let mut offset = raw_offset
      let mut addr = inst.args[0]
      let mut matched_slot = -1
      let mut prior = 0L
      for slot, entry in covered {
        let (base, end) = entry
        if @generic.same_address_expression(f, base, addr, 6) {
          if is_word_at && addr != base {
            inst.args[0] = base
            addr = base
            changed = true
            needs_cleanup = true
          }
          matched_slot = slot
          prior = end
          break
        } else if is_word_at &&
          f.defining_inst(base)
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
          needs_cleanup = true
          matched_slot = slot
          prior = end
          break
        }
      }
      let end = offset + width
      if matched_slot >= 0 {
        covered[matched_slot] = (addr, prior.max(end))
      } else {
        record_covered_range(covered, addr, end)
      }
      if !is_word_at {
        previous = None
        continue
      }
      let in_bounds = end <= prior ||
        (
          f.defining_inst(addr)
          is Some({ opcode: Scalar(IntBinary(Add)), args: [_, idx], .. }) &&
          f.defining_inst(idx) is Some({ opcode: Scalar(IntConst(k)), .. }) &&
          k >= 0L &&
          k + end <= minimum
        )
      if in_bounds {
        if !inst.metadata.contains(NonTrappingUnshared) {
          inst.add_metadata(NonTrappingUnshared)
          changed = true
        }
        non_trapping_words += 1
      } else if inst.metadata.contains(NonTrappingUnshared) {
        non_trapping_words += 1
      }
      if !formbt_profile {
        continue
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
          needs_cleanup = true
          needs_cfg_cleanup = true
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
          record_covered_range(covered, target_addr, base_off + 8L)
          previous = None
          changed = true
          needs_cleanup = true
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
    if non_trapping_words >= 2 && pair_adjacent_word_accesses(f, block) {
      changed = true
    }
  }
  { changed, needs_cleanup, needs_cfg_cleanup, }
}

///|
/// Group two proven non-trapping 32-bit word accesses separated only by a
/// bounded run of pure non-trapping operations so target lowering can select
/// paired load/store opcodes in linear time.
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
  while i + 1 < insts.length() {
    let first = insts[i]
    let (off_a, is_load) = match first.opcode {
      Memory(LoadAt(I32, off)) if first.metadata.contains(NonTrappingUnshared) &&
        off >= 0L &&
        off <= 256L &&
        (off & 3L) == 0L => (off, true)
      Memory(StoreAt(I32, off)) if first.metadata.contains(NonTrappingUnshared) &&
        off >= 0L &&
        off <= 256L &&
        (off & 3L) == 0L => (off, false)
      _ => {
        i += 1
        continue
      }
    }
    let limit = (i + 1 + MAX_WORD_PAIR_LOOKAHEAD).min(insts.length() - 1)
    let mut j = i + 1
    while j < limit && pure_non_trapping_op(insts[j].opcode) {
      j += 1
    }
    let second = insts[j]
    let matched_off = match (is_load, second.opcode) {
      (true, Memory(LoadAt(I32, off_b))) if second.metadata.contains(
          NonTrappingUnshared,
        ) &&
        second.args.length() == 1 &&
        second.args[0] == first.args[0] => Some(off_b)
      (false, Memory(StoreAt(I32, off_b))) if second.metadata.contains(
          NonTrappingUnshared,
        ) &&
        second.args.length() == 2 &&
        second.args[0] == first.args[0] => Some(off_b)
      _ => None
    }
    if matched_off is Some(off_b) {
      let low = off_a.min(off_b)
      if low >= 0L &&
        low <= 252L &&
        (low & 3L) == 0L &&
        off_a.max(off_b) == low + 4L {
        if j == i + 1 {
          i += 2
          continue
        }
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
    i += 1
  }
  if changed {
    block.set_instructions(insts)
  }
  changed
}

///|
fn pure_non_trapping_op(op : @milkir.Opcode) -> Bool {
  match op {
    GlobalValue(_) | Vector(_) => true
    Scalar(
      IntBinary(SignedDiv | UnsignedDiv | SignedRem | UnsignedRem)
      | Convert(FloatToSignedInt | FloatToUnsignedInt),
    ) => false
    Scalar(_) => true
    _ => false
  }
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
