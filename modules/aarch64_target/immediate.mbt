///|
fn lowest_set_bit(value : UInt64) -> UInt64 {
  if value == 0UL {
    return 0UL
  }
  1UL << value.ctz()
}

///|
fn immediate_period_multiplier(period : Int32) -> UInt64? {
  match period {
    64 => Some(0x0000000000000001UL)
    32 => Some(0x0000000100000001UL)
    16 => Some(0x0001000100010001UL)
    8 => Some(0x0101010101010101UL)
    4 => Some(0x1111111111111111UL)
    2 => Some(0x5555555555555555UL)
    _ => None
  }
}

///|
/// Encode an AArch64 bitmask immediate as `(N << 12) | (immr << 6) | imms`.
pub fn logical_immediate_bits(value : UInt64, width : GprWidth) -> Int32? {
  let mut current = if width == W64 {
    value
  } else {
    let low = value & 0xFFFFFFFFUL
    (low << 32) | low
  }
  let mut inverted = false
  if (current & 1UL) == 1UL {
    current = current.lnot()
    inverted = true
  }
  if current == 0UL {
    return None
  }
  let a = lowest_set_bit(current)
  let value_plus_a = current + a
  let b = lowest_set_bit(value_plus_a)
  let c = lowest_set_bit(value_plus_a - b)
  let (period, leading_a, n, mask) = if c != 0UL {
    let leading_a = a.clz()
    let period = leading_a - c.clz()
    if period <= 0 || period >= 64 {
      return None
    }
    (period, leading_a, 0, (1UL << period) - 1UL)
  } else {
    (64, a.clz(), 1, 0xFFFFFFFFFFFFFFFFUL)
  }
  if period <= 0 || (period & (period - 1)) != 0 {
    return None
  }
  guard immediate_period_multiplier(period) is Some(multiplier) else {
    return None
  }
  let stretch = b - a
  if (stretch & mask.lnot()) != 0UL || current != stretch * multiplier {
    return None
  }
  let leading_b = if b == 0UL { -1 } else { b.clz() }
  let mut size = leading_a - leading_b
  let rotation = if inverted {
    size = period - size
    (leading_b + 1) & (period - 1)
  } else {
    (leading_a + 1) & (period - 1)
  }
  let imms = (-(period * 2) | (size - 1)) & 63
  Some(((n & 1) << 12) | ((rotation & 63) << 6) | imms)
}

///|
/// Return `0` or `12` when `bits` fits an AArch64 12-bit add/sub immediate.
pub fn add_sub_immediate_shift(bits : UInt64) -> Int32? {
  if bits <= 4095UL {
    Some(0)
  } else if (bits & 0xFFFUL) == 0UL && bits >> 12 <= 4095UL {
    Some(12)
  } else {
    None
  }
}

///|
pub fn valid_imm_binary(
  width : GprWidth,
  operation : AArch64ImmOp,
  bits : UInt64,
) -> Bool {
  match operation {
    Add | Sub => add_sub_immediate_shift(bits) is Some(_)
    And | Orr | Eor => logical_immediate_bits(bits, width) is Some(_)
  }
}

///|
pub fn encode_imm_binary(
  width : GprWidth,
  operation : AArch64ImmOp,
  bits : UInt64,
  destination : Int32,
  source : Int32,
) -> UInt32 {
  let base = match (width, operation) {
    (W32, Add) => 0x11000000U
    (W64, Add) => 0x91000000U
    (W32, Sub) => 0x51000000U
    (W64, Sub) => 0xD1000000U
    (W32, And) => 0x12000000U
    (W64, And) => 0x92000000U
    (W32, Orr) => 0x32000000U
    (W64, Orr) => 0xB2000000U
    (W32, Eor) => 0x52000000U
    (W64, Eor) => 0xD2000000U
  }
  let encoded = match operation {
    Add | Sub => {
      let shift = add_sub_immediate_shift(bits).unwrap()
      let immediate = if shift == 0 { bits } else { bits >> 12 }
      (immediate.to_uint() << 10) | (if shift == 12 { 1U << 22 } else { 0U })
    }
    And | Orr | Eor =>
      logical_immediate_bits(bits, width).unwrap().reinterpret_as_uint() << 10
  }
  let rd = (destination & 31).reinterpret_as_uint()
  let rn = (source & 31).reinterpret_as_uint()
  base | encoded | (rn << 5) | rd
}

///|
/// Encode a shift by an amount in 0..<bit_width.
pub fn encode_shift_immediate(
  width : GprWidth,
  operation : AArch64Shift,
  amount : Int32,
  destination : Int32,
  source : Int32,
) -> UInt32 {
  let bit_width = if width == W32 { 32 } else { 64 }
  let rd = (destination & 31).reinterpret_as_uint()
  let rn = (source & 31).reinterpret_as_uint()
  let bits = match operation {
    Lsl => {
      let immr = (bit_width - amount) % bit_width
      let imms = bit_width - 1 - amount
      let base = if width == W32 { 0x53000000U } else { 0xD3400000U }
      base |
      (immr.reinterpret_as_uint() << 16) |
      (imms.reinterpret_as_uint() << 10)
    }
    Lsr | Asr => {
      let base = match (width, operation) {
        (W32, Lsr) => 0x53000000U
        (W64, Lsr) => 0xD3400000U
        (W32, Asr) => 0x13000000U
        (W64, Asr) => 0x93400000U
        _ => abort("unreachable immediate shift operation")
      }
      base |
      (amount.reinterpret_as_uint() << 16) |
      ((bit_width - 1).reinterpret_as_uint() << 10)
    }
    Ror => {
      let base = if width == W32 { 0x13800000U } else { 0x93C00000U }
      base | (rn << 16) | (amount.reinterpret_as_uint() << 10)
    }
  }
  bits | (rn << 5) | rd
}
