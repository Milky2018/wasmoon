///|
const MAX_COVERED_BASES : Int32 = 4

///|
const MAX_WORD_PAIR_LOOKAHEAD : Int32 = 8

///|
const MAX_WORD_PAIR_BASE_OFFSET : Int64 = 252L

///|
const MAX_WORD_PAIR_MEMBER_OFFSET : Int64 = 256L

///|
const MAX_U32_OFFSET : Int64 = 0xffffffffL

///|
priv struct LinearAccessResult {
  changed : Bool
  needs_cleanup : Bool
  needs_cfg_cleanup : Bool
}

///|
priv struct HeapAccessRange {
  mem_base : @milkir.Value
  index : @milkir.Value
  offset : Int64
  width : Int64
}

///|
priv struct CoveredRange {
  addr : @milkir.Value
  end : Int64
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
) -> HeapAccessRange? {
  let width = match inst.opcode {
    Memory(Load(ty) | Store(ty) | LoadAt(ty, _) | StoreAt(ty, _)) =>
      access_type_bytes(ty)
    Memory(
      LoadNarrow(_, bits, _)
      | StoreNarrow(bits)
      | LoadNarrowAt(_, bits, _, _)
      | StoreNarrowAt(bits, _),
    ) => (bits / 8).to_int64()
    _ => return None
  }
  let offset = match inst.scalar_memory_offset() {
    Some(Immediate(off)) => off
    Some(Operand(off_val)) =>
      match function.defining_inst(off_val) {
        Some({ opcode: Scalar(IntConst(off)), .. }) => off
        _ => return None
      }
    None => return None
  }
  guard width > 0L &&
    offset >= 0L &&
    offset <= MAX_U32_OFFSET &&
    inst.args.get(0) is Some(address) &&
    heap_zero_base_and_index(function, address) is Some((mem_base, index)) else {
    return None
  }
  Some({ mem_base, index, offset, width, })
}

///|
fn record_covered_range(
  covered : Array[CoveredRange],
  addr : @milkir.Value,
  end : Int64,
) -> Unit {
  for i, entry in covered {
    if entry.addr == addr {
      if end > entry.end {
        covered[i] = { addr, end, }
      }
      return
    }
  }
  if covered.length() < MAX_COVERED_BASES {
    covered.push({ addr, end, })
  } else {
    for i in 0..<(MAX_COVERED_BASES - 1) {
      covered[i] = covered[i + 1]
    }
    covered[MAX_COVERED_BASES - 1] = { addr, end, }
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
  let covered : Array[CoveredRange] = Array(capacity=MAX_COVERED_BASES)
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
        if !pure_address_op(inst.opcode) {
          previous = None
        }
        continue
      }
      if inst.opcode is (Call(_) | Ext(_, _)) {
        previous = None
        covered.clear()
        continue
      }
      guard heap_access_range(f, inst) is Some(access) else {
        previous = None
        continue
      }
      let is_word_at = inst.opcode is Memory(LoadAt(I32, _) | StoreAt(I32, _))
      let mut offset = access.offset
      let mut addr = inst.args[0]
      let mut matched_slot = -1
      let mut prior = 0L
      for slot, entry in covered {
        let base = entry.addr
        let end = entry.end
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
          f.defining_inst(access.index)
          is Some({ opcode: Scalar(IntConst(k)), .. }) &&
          k_base >= 0L &&
          k + offset >= k_base &&
          k + offset - k_base <= MAX_WORD_PAIR_BASE_OFFSET {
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
      let end = offset + access.width
      if matched_slot >= 0 {
        covered[matched_slot] = { addr, end: prior.max(end), }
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
          first_mem == access.mem_base &&
          f.defining_inst(first_idx)
          is Some({ opcode: Scalar(IntConst(k1)), .. }) &&
          f.defining_inst(access.index)
          is Some({ opcode: Scalar(IntConst(k2)), .. }) &&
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
fn word_pair_candidate(inst : @milkir.Inst) -> (Int64, Bool)? {
  guard inst.metadata.contains(NonTrappingUnshared) else { return None }
  let (off, is_load) = match inst.opcode {
    Memory(LoadAt(I32, off)) if inst.args.length() == 1 => (off, true)
    Memory(StoreAt(I32, off)) if inst.args.length() == 2 => (off, false)
    _ => return None
  }
  if off >= 0L && off <= MAX_WORD_PAIR_MEMBER_OFFSET && (off & 3L) == 0L {
    Some((off, is_load))
  } else {
    None
  }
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
    guard word_pair_candidate(first) is Some((off_a, is_load)) else {
      i += 1
      continue
    }
    let limit = (i + 1 + MAX_WORD_PAIR_LOOKAHEAD).min(insts.length() - 1)
    let mut j = i + 1
    while j < limit && pure_non_trapping_op(insts[j].opcode) {
      j += 1
    }
    let second = insts[j]
    let matched_off = match word_pair_candidate(second) {
      Some((off_b, second_load)) if second_load == is_load &&
        second.args[0] == first.args[0] => Some(off_b)
      _ => None
    }
    if matched_off is Some(off_b) {
      let low = off_a.min(off_b)
      if low >= 0L &&
        low <= MAX_WORD_PAIR_BASE_OFFSET &&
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
