// Direct bitwise rewrites for the bounded acyclic optimizer.

///|
fn OptimizerSession::other_operand_if_contains(
  self : OptimizerSession,
  definition : @milkir.Inst?,
  op : @milkir.IntBinaryOp,
  needle : @milkir.Value,
) -> @milkir.Value? {
  guard definition is Some(definition) &&
    definition.opcode is Scalar(IntBinary(definition_op)) &&
    definition_op == op &&
    definition.operands is [left, right] else {
    return None
  }
  let needle_id = self.canonical_value(needle).id
  if self.canonical_value(left).id == needle_id {
    Some(right)
  } else if self.canonical_value(right).id == needle_id {
    Some(left)
  } else {
    None
  }
}

///|
fn OptimizerSession::definition_is_complement_of(
  self : OptimizerSession,
  definition : @milkir.Inst?,
  value : @milkir.Value,
) -> Bool {
  guard definition is Some(definition) &&
    definition.opcode is Scalar(IntUnary(Not)) &&
    definition.operands is [source] else {
    return false
  }
  self.canonical_value(source).id == self.canonical_value(value).id
}

///|
fn OptimizerSession::rewrite_bitwise_relation(
  self : OptimizerSession,
  inst : @milkir.Inst,
  op : @milkir.IntBinaryOp,
  left : @milkir.Value,
  right : @milkir.Value,
  prefix : Array[@milkir.Inst],
) -> Bool {
  let left_definition = self.definition(left)
  let right_definition = self.definition(right)
  if self.definition_is_complement_of(left_definition, right) ||
    self.definition_is_complement_of(right_definition, left) {
    return match op {
      And => self.replace_with_constant(inst, 0L)
      Or | Xor => self.replace_with_constant(inst, -1L)
      _ => false
    }
  }
  if left_definition is Some(l) &&
    right_definition is Some(r) &&
    l.operands is [a, b] &&
    r.operands is [c, d] {
    if op == Xor && self.same_pair(a, b, c, d) {
      let replacement : @milkir.IntBinaryOp? = match (l.opcode, r.opcode) {
        (Scalar(IntBinary(And)), Scalar(IntBinary(Xor)))
        | (Scalar(IntBinary(Xor)), Scalar(IntBinary(And))) => Some(Or)
        (Scalar(IntBinary(Or)), Scalar(IntBinary(And)))
        | (Scalar(IntBinary(And)), Scalar(IntBinary(Or))) => Some(Xor)
        _ => None
      }
      if replacement is Some(op) {
        return self.replace_binary(inst, op, a, b)
      }
    }
    if l.opcode is Scalar(IntCompare(lcc)) &&
      r.opcode is Scalar(IntCompare(rcc)) &&
      self.same_pair(a, b, c, d) {
      let rcc = if self.same_value(a, c) { rcc } else { swap_intcc(rcc) }
      let opposed = (lcc == Slt && rcc == Sgt) ||
        (lcc == Sgt && rcc == Slt) ||
        (lcc == Ult && rcc == Ugt) ||
        (lcc == Ugt && rcc == Ult)
      if opposed {
        if op == And {
          return self.replace_with_constant(inst, 0L)
        }
        if op is (Xor | Or) {
          return self.replace_with_compare(inst, Ne, a, b)
        }
      }
      if lcc == complement_intcc(rcc) {
        return self.replace_with_constant(inst, if op == And { 0L } else { 1L })
      }
    }
    if op == Xor &&
      l.opcode is Scalar(IntBinary(And)) &&
      r.opcode is Scalar(IntBinary(And)) &&
      self.has_single_use(left) &&
      self.has_single_use(right) {
      let common = if self.same_value(a, c) {
        Some((a, b, d))
      } else if self.same_value(a, d) {
        Some((a, b, c))
      } else if self.same_value(b, c) {
        Some((b, a, d))
      } else if self.same_value(b, d) {
        Some((b, a, c))
      } else {
        None
      }
      if common is Some((common, a, b)) {
        let marker = self.begin_candidates()
        if self.stage_pure_candidate(Scalar(IntBinary(Xor)), [a, b], left.ty)
          is Some(xor) &&
          self.stage_pure_candidate(
            Scalar(IntBinary(And)),
            [common, xor],
            left.ty,
          )
          is Some(result) &&
          self.commit_candidates_if_cheaper(marker, 3, prefix) {
          return self.replace_with_alias(inst, result)
        }
        self.discard_candidates(marker)
      }
    }
  }
  if op is (Or | Xor) && self.try_rewrite_byte_swap(inst) {
    return true
  }
  if op == Or {
    if self.absorb_complemented_and(
        inst, left_definition, right_definition, right,
      ) ||
      self.absorb_complemented_and(
        inst, right_definition, left_definition, left,
      ) {
      return true
    }
    if self.rewrite_rotate_pair(inst, left_definition, right_definition, prefix) {
      return true
    }
  }
  if op == And {
    if self.factor_common_shift(inst, And, prefix) {
      return true
    }
    if self.mask_extension(inst, left, right, left_definition) {
      return true
    }
    if self.rewrite_xor_complement_mask(inst, left_definition, right) ||
      self.rewrite_xor_complement_mask(inst, right_definition, left) {
      return true
    }
  }
  match op {
    And => {
      if self.other_operand_if_contains(left_definition, Or, right) is Some(_) {
        return self.replace_with_alias(inst, right)
      }
      if self.other_operand_if_contains(right_definition, Or, left) is Some(_) {
        return self.replace_with_alias(inst, left)
      }
      if self.other_operand_if_contains(left_definition, And, right) is Some(_) {
        return self.replace_with_alias(inst, left)
      }
      if self.other_operand_if_contains(right_definition, And, left) is Some(_) {
        return self.replace_with_alias(inst, right)
      }
      false
    }
    Or => {
      if self.other_operand_if_contains(left_definition, And, right) is Some(_) {
        return self.replace_with_alias(inst, right)
      }
      if self.other_operand_if_contains(right_definition, And, left) is Some(_) {
        return self.replace_with_alias(inst, left)
      }
      if self.other_operand_if_contains(left_definition, Or, right) is Some(_) {
        return self.replace_with_alias(inst, left)
      }
      if self.other_operand_if_contains(right_definition, Or, left) is Some(_) {
        return self.replace_with_alias(inst, right)
      }
      false
    }
    Xor => {
      match self.other_operand_if_contains(left_definition, Xor, right) {
        Some(remaining) => return self.replace_with_alias(inst, remaining)
        None => ()
      }
      match self.other_operand_if_contains(right_definition, Xor, left) {
        Some(remaining) => return self.replace_with_alias(inst, remaining)
        None => ()
      }
      false
    }
    _ => false
  }
}

///|
fn OptimizerSession::absorb_complemented_and(
  self : OptimizerSession,
  inst : @milkir.Inst,
  and_def : @milkir.Inst?,
  not_def : @milkir.Inst?,
  complement : @milkir.Value,
) -> Bool {
  guard not_def is Some(not_def) &&
    not_def.opcode is Scalar(IntUnary(Not)) &&
    not_def.operands is [source] &&
    self.other_operand_if_contains(and_def, And, source) is Some(other) else {
    return false
  }
  self.replace_binary(inst, Or, other, complement)
}

///|
fn OptimizerSession::rewrite_xor_complement_mask(
  self : OptimizerSession,
  inst : @milkir.Inst,
  xor_def : @milkir.Inst?,
  mask : @milkir.Value,
) -> Bool {
  guard self.other_operand_if_contains(xor_def, Xor, mask) is Some(complement) &&
    self.definition(complement) is Some(not_def) &&
    not_def.opcode is Scalar(IntUnary(Not)) &&
    not_def.operands is [source] else {
    return false
  }
  self.replace_binary(inst, And, mask, source)
}

///|
fn OptimizerSession::mask_extension(
  self : OptimizerSession,
  inst : @milkir.Inst,
  extended : @milkir.Value,
  mask : @milkir.Value,
  definition : @milkir.Inst?,
) -> Bool {
  guard definition is Some(extension) &&
    extension.opcode is Scalar(Convert(op)) &&
    op is (UnsignedExtend | SignedExtend) &&
    extension.operands is [source] &&
    integer_width(source.ty) is Some(bits) &&
    self.int_constant(mask) is Some(mask) else {
    return false
  }
  let low_mask = integer_mask(bits)
  if op == UnsignedExtend && (mask & low_mask) == low_mask {
    return self.replace_with_alias(inst, extended)
  }
  if op == SignedExtend && mask == low_mask {
    inst.set_opcode(Scalar(Convert(UnsignedExtend)))
    inst.operands.clear()
    inst.operands.push(source)
    return true
  }
  false
}

///|
const EMPTY_BYTE_LANE : UInt32 = 0xFU

///|
const ALL_EMPTY_BYTE_LANES : UInt32 = 0xFFFF_FFFFU

///|
const IDENTITY_LANES_I32 : UInt32 = 0xFFFF_3210U

///|
const IDENTITY_LANES_I64 : UInt32 = 0x7654_3210U

///|
const REVERSED_LANES_I32 : UInt32 = 0xFFFF_0123U

///|
const REVERSED_LANES_I64 : UInt32 = 0x0123_4567U

///|
/// Packed 4-bit lanes for output bytes `0..<byte_count`: `0xF` means
/// guaranteed `0x00`, otherwise `0..7` is the corresponding byte index in
/// `source`.
#valtype
priv struct PackedByteLanes {
  raw : UInt32
}

///|
fn PackedByteLanes::empty() -> PackedByteLanes {
  { raw: ALL_EMPTY_BYTE_LANES, }
}

///|
fn PackedByteLanes::identity(byte_count : Int32) -> PackedByteLanes {
  {
    raw: if byte_count == 4 {
      IDENTITY_LANES_I32
    } else {
      IDENTITY_LANES_I64
    },
  }
}

///|
fn PackedByteLanes::at(self : PackedByteLanes, index : Int32) -> UInt32 {
  (self.raw >> (index * 4)) & 0xFU
}

///|
fn PackedByteLanes::with_lane(
  self : PackedByteLanes,
  index : Int32,
  lane : UInt32,
) -> PackedByteLanes {
  let shift = index * 4
  {
    raw: (self.raw & (ALL_EMPTY_BYTE_LANES ^ (0xFU << shift))) |
    ((lane & 0xFU) << shift),
  }
}

///|
fn PackedByteLanes::are_all_present(
  self : PackedByteLanes,
  byte_count : Int32,
) -> Bool {
  for i in 0..<byte_count {
    if self.at(i) == EMPTY_BYTE_LANE {
      return false
    }
  }
  true
}

///|
fn PackedByteLanes::have_no_duplicates(
  self : PackedByteLanes,
  byte_count : Int32,
) -> Bool {
  let mut seen = 0U
  for i in 0..<byte_count {
    let lane = self.at(i)
    if lane != EMPTY_BYTE_LANE {
      let bit = 1U << lane.reinterpret_as_int()
      if (seen & bit) != 0U {
        return false
      }
      seen = seen | bit
    }
  }
  true
}

///|
fn PackedByteLanes::is_reversed(
  self : PackedByteLanes,
  byte_count : Int32,
) -> Bool {
  self.raw ==
  (if byte_count == 4 { REVERSED_LANES_I32 } else { REVERSED_LANES_I64 })
}

///|
#valtype
priv struct ByteProvenance {
  source : @milkir.Value
  lanes : PackedByteLanes
}

///|
fn identity_byte_provenance(
  source : @milkir.Value,
  byte_count : Int32,
) -> ByteProvenance {
  { source, lanes: PackedByteLanes::identity(byte_count), }
}

///|
fn is_byte_aligned_mask(mask : Int64, byte_count : Int32) -> Bool {
  let bits = mask.reinterpret_as_uint64()
  let mut any_nonzero = false
  for i in 0..<byte_count {
    let byte = (bits >> (i * 8)) & 0xFFUL
    if byte == 0xFFUL {
      any_nonzero = true
    } else if byte != 0UL {
      return false
    }
  }
  any_nonzero
}

///|
fn OptimizerSession::byte_aligned_mask_operand(
  self : OptimizerSession,
  a : @milkir.Value,
  b : @milkir.Value,
  byte_count : Int32,
) -> (@milkir.Value, Int64)? {
  let pair = match (self.int_constant(b), self.int_constant(a)) {
    (Some(mask), _) => Some((a, mask))
    (None, Some(mask)) => Some((b, mask))
    (None, None) => None
  }
  match pair {
    Some((_, mask) as candidate) if is_byte_aligned_mask(mask, byte_count) =>
      Some(candidate)
    _ => None
  }
}

///|
fn OptimizerSession::nonzero_byte_shift(
  self : OptimizerSession,
  amt : @milkir.Value,
  width : Int32,
) -> Int32? {
  guard self.int_constant(amt) is Some(c) else { return None }
  let shift = normalized_shift(c, width)
  if shift > 0 && shift % 8 == 0 {
    Some(shift / 8)
  } else {
    None
  }
}

///|
fn OptimizerSession::may_have_byte_lanes(
  self : OptimizerSession,
  value : @milkir.Value,
) -> Bool {
  let canonical = self.canonical_value(value)
  canonical.id >= 0 &&
  canonical.id < self.byte_lane_candidates.length() &&
  self.byte_lane_candidates[canonical.id]
}

///|
fn OptimizerSession::compute_byte_lane_candidate(
  self : OptimizerSession,
  inst : @milkir.Inst,
  result_ty : @milkir.Type,
) -> Bool {
  guard integer_width(result_ty) is Some(width) else { return false }
  let byte_count = width / 8
  match (inst.opcode, inst.operands) {
    (Scalar(IntUnary(ReverseBytes)), [_]) => true
    (Scalar(IntBinary(And)), [a, b]) =>
      self.byte_aligned_mask_operand(a, b, byte_count) is Some(_)
    (Scalar(IntBinary(ShiftLeft | UnsignedShiftRight)), [_, amt]) =>
      self.nonzero_byte_shift(amt, width) is Some(_)
    (Scalar(IntBinary(RotateLeft | RotateRight)), [inner, amt]) =>
      self.nonzero_byte_shift(amt, width) is Some(_) &&
      self.may_have_byte_lanes(inner)
    (Scalar(IntBinary(Or | Xor | Add)), [left, right]) =>
      self.may_have_byte_lanes(left) && self.may_have_byte_lanes(right)
    (Scalar(Copy), [source]) => self.may_have_byte_lanes(source)
    _ => false
  }
}

///|
fn OptimizerSession::analyze_byte_provenance(
  self : OptimizerSession,
  value : @milkir.Value,
  byte_count : Int32,
  allow_rotate : Bool,
  depth : Int32,
  budget : Ref[Int32],
) -> ByteProvenance {
  let canonical = self.canonical_value(value)
  if depth <= 0 || budget.val <= 0 {
    return identity_byte_provenance(canonical, byte_count)
  }
  budget.val = budget.val - 1
  guard self.definition(canonical) is Some(def) else {
    return identity_byte_provenance(canonical, byte_count)
  }
  let width = byte_count * 8
  match (def.opcode, def.operands) {
    (Scalar(IntUnary(ReverseBytes)), [inner]) => {
      let p = self.analyze_byte_provenance(
        inner,
        byte_count,
        allow_rotate,
        depth - 1,
        budget,
      )
      let mut lanes = PackedByteLanes::empty()
      for i in 0..<byte_count {
        lanes = lanes.with_lane(i, p.lanes.at(byte_count - 1 - i))
      }
      { source: p.source, lanes, }
    }
    (Scalar(IntBinary(And)), [a, b]) => {
      guard self.byte_aligned_mask_operand(a, b, byte_count)
        is Some((inner, mask)) else {
        return identity_byte_provenance(canonical, byte_count)
      }
      let p = self.analyze_byte_provenance(
        inner,
        byte_count,
        allow_rotate,
        depth - 1,
        budget,
      )
      let bits = mask.reinterpret_as_uint64()
      let mut lanes = PackedByteLanes::empty()
      for i in 0..<byte_count {
        if ((bits >> (i * 8)) & 0xFFUL) == 0xFFUL {
          lanes = lanes.with_lane(i, p.lanes.at(i))
        }
      }
      { source: p.source, lanes, }
    }
    (Scalar(IntBinary(ShiftLeft | UnsignedShiftRight as shift_op)), [inner, amt]
    ) => {
      guard self.nonzero_byte_shift(amt, width) is Some(byte_shift) else {
        return identity_byte_provenance(canonical, byte_count)
      }
      let p = self.analyze_byte_provenance(
        inner,
        byte_count,
        allow_rotate,
        depth - 1,
        budget,
      )
      let mut lanes = PackedByteLanes::empty()
      if shift_op == ShiftLeft {
        for i in byte_shift..<byte_count {
          lanes = lanes.with_lane(i, p.lanes.at(i - byte_shift))
        }
      } else {
        for i in 0..<(byte_count - byte_shift) {
          lanes = lanes.with_lane(i, p.lanes.at(i + byte_shift))
        }
      }
      { source: p.source, lanes, }
    }
    (Scalar(IntBinary(RotateLeft | RotateRight as rot_op)), [inner, amt]) if allow_rotate => {
      guard self.nonzero_byte_shift(amt, width) is Some(byte_shift) else {
        return identity_byte_provenance(canonical, byte_count)
      }
      let byte_rot = if rot_op == RotateLeft {
        byte_shift
      } else {
        byte_count - byte_shift
      }
      let p = self.analyze_byte_provenance(
        inner,
        byte_count,
        allow_rotate,
        depth - 1,
        budget,
      )
      let mut lanes = PackedByteLanes::empty()
      for i in 0..<byte_count {
        lanes = lanes.with_lane(
          i,
          p.lanes.at((i - byte_rot + byte_count) % byte_count),
        )
      }
      { source: p.source, lanes, }
    }
    (Scalar(IntBinary(Or | Xor | Add)), [left, right]) => {
      if !self.may_have_byte_lanes(left) || !self.may_have_byte_lanes(right) {
        return identity_byte_provenance(canonical, byte_count)
      }
      let lp = self.analyze_byte_provenance(
        left,
        byte_count,
        allow_rotate,
        depth - 1,
        budget,
      )
      if lp.lanes.are_all_present(byte_count) {
        return identity_byte_provenance(canonical, byte_count)
      }
      let rp = self.analyze_byte_provenance(
        right,
        byte_count,
        allow_rotate,
        depth - 1,
        budget,
      )
      if lp.source.id != rp.source.id || lp.source.ty != rp.source.ty {
        return identity_byte_provenance(canonical, byte_count)
      }
      let mut lanes = PackedByteLanes::empty()
      for i in 0..<byte_count {
        let ll = lp.lanes.at(i)
        let rl = rp.lanes.at(i)
        if ll != EMPTY_BYTE_LANE && rl != EMPTY_BYTE_LANE {
          return identity_byte_provenance(canonical, byte_count)
        }
        lanes = lanes.with_lane(i, if ll != EMPTY_BYTE_LANE { ll } else { rl })
      }
      if !lanes.have_no_duplicates(byte_count) {
        return identity_byte_provenance(canonical, byte_count)
      }
      { source: lp.source, lanes, }
    }
    _ => identity_byte_provenance(canonical, byte_count)
  }
}

///|
fn OptimizerSession::try_rewrite_byte_swap(
  self : OptimizerSession,
  inst : @milkir.Inst,
) -> Bool {
  guard inst.first_result() is Some(result) &&
    integer_width(result.ty) is Some(width) else {
    return false
  }
  let byte_count = width / 8
  let needs_rotate_only = match (inst.opcode, inst.operands) {
    (Scalar(IntBinary(Or | Xor | Add)), [left, right]) => {
      if !self.may_have_byte_lanes(left) || !self.may_have_byte_lanes(right) {
        return false
      }
      false
    }
    (Scalar(IntBinary(RotateLeft | RotateRight)), [inner, amt]) => {
      if self.nonzero_byte_shift(amt, width) is None ||
        !self.may_have_byte_lanes(inner) {
        return false
      }
      true
    }
    _ => return false
  }
  fn commit_if_reversed(allow_rotate : Bool) -> Bool {
    let budget = Ref(96)
    let p = self.analyze_byte_provenance(
      result, byte_count, allow_rotate, 12, budget,
    )
    if !p.lanes.is_reversed(byte_count) {
      return false
    }
    let source = self.canonical_value(p.source)
    if self.int_constant(source) is Some(c) {
      return self.replace_with_constant(
        inst,
        fold_integer_unary(ReverseBytes, c, width),
      )
    }
    inst.set_opcode(Scalar(IntUnary(ReverseBytes)))
    inst.operands.clear()
    inst.operands.push(source)
    true
  }
  (!needs_rotate_only && commit_if_reversed(false)) || commit_if_reversed(true)
}
