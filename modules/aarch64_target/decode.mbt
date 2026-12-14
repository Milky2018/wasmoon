///|
fn field(word : UInt32, start : Int32, width : Int32) -> Int32 {
  ((word >> start) & ((1U << width) - 1U)).reinterpret_as_int()
}

///|
fn signed(value : Int32, width : Int32) -> Int32 {
  value << (32 - width) >> (32 - width)
}

///|
fn gpr(id : Int32, wide : Bool, sp~ : Bool = false) -> String {
  if id == 31 && sp {
    return if wide { "sp" } else { "wsp" }
  }
  (if wide { "x" } else { "w" }) +
  (if id == 31 { "zr" } else { id.to_string() })
}

///|
let conditions : Array[String] = [
  "eq", "ne", "hs", "lo", "mi", "pl", "vs", "vc", "hi", "ls", "ge", "lt", "gt", "le",
  "al", "nv",
]

///|
/// A logical immediate repeats a rotated run of ones in a power-of-two lane.
fn bitmask(word : UInt32, wide : Bool) -> UInt64? {
  let s = field(word, 10, 6)
  let n = field(word, 22, 1)
  let marker = (n << 6) | (s ^ 63)
  guard marker >= 2 && (wide || n == 0) else { return None }
  let size = 1 << (31 - marker.clz())
  let ones = (s & (size - 1)) + 1
  guard ones < size else { return None }
  let rotation = field(word, 16, 6) & (size - 1)
  let bits = (1UL << ones) - 1UL
  let mask = 0xffffffffffffffffUL >> (64 - size)
  let rotated = if rotation == 0 {
    bits
  } else {
    ((bits >> rotation) | (bits << (size - rotation))) & mask
  }
  let value = rotated * immediate_period_multiplier(size).unwrap()
  Some(if wide { value } else { value & 0xffffffffUL })
}

///|
/// Decode one A64 instruction at its code-relative byte offset. Returns
/// None for words outside the supported instruction families.
pub fn decode_instruction(word : UInt32, offset~ : Int32 = 0) -> String? {
  let wide = word >> 31 != 0U
  let rd = field(word, 0, 5)
  let rn = field(word, 5, 5)
  let rm = field(word, 16, 5)
  let ra = field(word, 10, 5)
  let d = gpr(rd, wide)
  let n = gpr(rn, wide)
  let m = gpr(rm, wide)
  let cc = field(word, 12, 4)
  fn target(delta : Int32) -> String {
    "0x" + (offset + delta).reinterpret_as_uint().to_string(radix=16)
  }
  match word {
    0xd503201fU => return Some("nop")
    0xd503229fU => return Some("csdb")
    0xd5033bbfU => return Some("dmb ish")
    0xd5033f5fU => return Some("clrex")
    0xd65f03c0U => return Some("ret")
    _ => ()
  }
  match word & 0xfffffc1fU {
    0xd61f0000U => return Some("br \{n}")
    0xd63f0000U => return Some("blr \{n}")
    _ => ()
  }
  if (word & 0xffe0001fU) == 0xd4200000U {
    return Some("brk #\{field(word,5,16)}")
  }
  if (word & 0x7c000000U) == 0x14000000U {
    let op = if wide { "bl" } else { "b" }
    return Some("\{op} \{target(signed(field(word,0,26),26)*4)}")
  }
  let disp = signed(field(word, 5, 19), 19)
  if (word & 0xff000010U) == 0x54000000U {
    return Some("b.\{conditions[rd]} \{target(disp*4)}")
  }
  if (word & 0x7e000000U) == 0x34000000U {
    let op = if field(word, 24, 1) == 0 { "cbz" } else { "cbnz" }
    return Some("\{op} \{d}, \{target(disp*4)}")
  }
  if (word & 0x1f000000U) == 0x10000000U {
    let delta = disp * 4 + field(word, 29, 2)
    let dest = gpr(rd, true)
    if wide {
      let page = (offset.to_int64() >> 12) + delta.to_int64()
      return Some(
        "adrp \{dest}, 0x\{(page << 12).reinterpret_as_uint64().to_string(radix=16)}",
      )
    }
    return Some("adr \{dest}, \{target(delta)}")
  }
  if (word & 0x0a000000U) == 0x08000000U {
    return decode_memory(word, rd, rn, rm)
  }
  if (word & 0x0e000000U) == 0x0e000000U {
    if (word & 0x5e000000U) == 0x1e000000U {
      return decode_fp(word, rd, rn, rm)
    }
    return decode_simd(word, rd, rn, rm)
  }
  let size = if wide { 64 } else { 32 }
  let shift = field(word, 10, 6)
  let rot = field(word, 16, 6)
  let op = field(word, 29, 2)
  match word & 0x1f800000U {
    0x12800000U => {
      let amount = field(word, 21, 2) * 16
      guard amount < size && op != 1 else { return None }
      let name = ["movn", "", "movz", "movk"][op]
      let suffix = if amount == 0 { "" } else { ", lsl #\{amount}" }
      return Some("\{name} \{d}, #\{field(word,5,16)}\{suffix}")
    }
    0x12000000U => {
      guard bitmask(word, wide) is Some(value) else { return None }
      let imm = "#0x" + value.to_string(radix=16)
      if op == 1 && rn == 31 {
        return Some("mov \{d}, \{imm}")
      }
      return Some("\{["and","orr","eor","ands"][op]} \{d}, \{n}, \{imm}")
    }
    0x13000000U => {
      guard shift < size && rot < size && (op == 0 || op == 2) else {
        return None
      }
      if shift == size - 1 {
        let name = if op == 2 { "lsr" } else { "asr" }
        return Some("\{name} \{d}, \{n}, #\{rot}")
      }
      if op == 2 && shift + 1 == rot {
        return Some("lsl \{d}, \{n}, #\{size-rot}")
      }
      if rot == 0 && (op == 0 || !wide) {
        let suffix = match shift {
          7 => "b"
          15 => "h"
          31 => "w"
          _ => ""
        }
        if !suffix.is_empty() {
          let name = if op == 0 { "sxt" } else { "uxt" }
          return Some("\{name}\{suffix} \{d}, \{gpr(rn,false)}")
        }
      }
      let sign = if op == 0 { "s" } else { "u" }
      if shift < rot {
        return Some("\{sign}bfiz \{d}, \{n}, #\{size-rot}, #\{shift+1}")
      }
      return Some("\{sign}bfx \{d}, \{n}, #\{rot}, #\{shift-rot+1}")
    }
    0x13800000U if rn == rm => return Some("ror \{d}, \{n}, #\{shift}")
    _ => ()
  }
  let shift_kind = ["lsl", "lsr", "asr", "ror"][field(word, 22, 2)]
  let shifted = if shift == 0 && shift_kind == "lsl" {
    m
  } else {
    "\{m}, \{shift_kind} #\{shift}"
  }
  let class = field(word, 24, 5)
  if class == 10 {
    let invert = field(word, 21, 1) != 0
    if op == 1 && rn == 31 && !invert && shifted == m {
      return Some("mov \{d}, \{m}")
    }
    if op == 1 && rn == 31 && invert {
      return Some("mvn \{d}, \{shifted}")
    }
    let name = if invert {
      ["bic", "orn", "eon", "bics"][op]
    } else {
      ["and", "orr", "eor", "ands"][op]
    }
    return Some("\{name} \{d}, \{n}, \{shifted}")
  }
  if class == 11 || class == 17 {
    let extended = class == 11 && field(word, 21, 1) != 0
    let left = gpr(rn, wide, sp=class == 17 || extended)
    let dest = gpr(rd, wide, sp=(class == 17 || extended) && (op & 1) == 0)
    let right = if class == 17 {
      let imm = field(word, 10, 12)
      if field(word, 22, 1) == 1 {
        "#\{imm}, lsl #12"
      } else if op == 0 && imm == 0 && (rn == 31 || rd == 31) {
        return Some("mov \{dest}, \{left}")
      } else {
        "#\{imm}"
      }
    } else if extended {
      let opt = field(word, 13, 3)
      let ext = ["uxtb", "uxth", "uxtw", "uxtx", "sxtb", "sxth", "sxtw", "sxtx"][opt]
      "\{gpr(rm,(opt & 3)==3)}, \{ext} #\{field(word,10,3)}"
    } else {
      shifted
    }
    if op == 3 && rd == 31 {
      return Some("cmp \{left}, \{right}")
    }
    if op == 2 && left == n && rn == 31 {
      return Some("neg \{dest}, \{right}")
    }
    return Some("\{["add","adds","sub","subs"][op]} \{dest}, \{left}, \{right}")
  }
  match word & 0x7fe0fc00U {
    0x5ac00000U => Some("rbit \{d}, \{n}")
    0x5ac00800U | 0x5ac00c00U => Some("rev \{d}, \{n}")
    0x5ac01000U => Some("clz \{d}, \{n}")
    0x1ac00800U => Some("udiv \{d}, \{n}, \{m}")
    0x1ac00c00U => Some("sdiv \{d}, \{n}, \{m}")
    0x1ac02000U | 0x1ac02400U | 0x1ac02800U | 0x1ac02c00U =>
      Some("\{["lsl","lsr","asr","ror"][shift-8]} \{d}, \{n}, \{m}")
    0x1b207c00U => Some("smull \{d}, w\{rn}, w\{rm}")
    0x1ba07c00U => Some("umull \{d}, w\{rn}, w\{rm}")
    0x1b407c00U => Some("smulh \{d}, \{n}, \{m}")
    0x1bc07c00U => Some("umulh \{d}, \{n}, \{m}")
    _ if (word & 0x7fe00000U) == 0x1b000000U => {
      let subtract = field(word, 15, 1) != 0
      if ra == 31 && !subtract {
        return Some("mul \{d}, \{n}, \{m}")
      }
      let name = if subtract { "msub" } else { "madd" }
      Some("\{name} \{d}, \{n}, \{m}, \{gpr(ra,wide)}")
    }
    _ if (word & 0x7fe00c00U) == 0x1a800000U =>
      Some("csel \{d}, \{n}, \{m}, \{conditions[cc]}")
    _ if (word & 0x7fff0fe0U) == 0x1a9f07e0U =>
      Some("cset \{d}, \{conditions[cc ^ 1]}")
    _ if (word & 0x7fe00c10U) == 0x7a400800U =>
      Some("ccmp \{n}, #\{rm}, #\{rd}, \{conditions[cc]}")
    _ => None
  }
}

///|
fn memory_address(base : String, displacement : Int32, mode : Int32) -> String {
  match mode {
    1 => "[\{base}], #\{displacement}"
    3 => "[\{base}, #\{displacement}]!"
    _ if displacement == 0 => "[\{base}]"
    _ => "[\{base}, #\{displacement}]"
  }
}

///|
fn decode_memory(word : UInt32, rd : Int32, rn : Int32, rm : Int32) -> String? {
  let base = gpr(rn, true, sp=true)
  let size = field(word, 30, 2)
  let load = field(word, 22, 1) == 1
  let suffix = ["b", "h", "", ""][size]
  let data = gpr(rd, size == 3)
  match word & 0x3ffffc00U {
    0x085ffc00U => return Some("ldaxr\{suffix} \{data}, [\{base}]")
    0x08dffc00U => return Some("ldar\{suffix} \{data}, [\{base}]")
    0x089ffc00U => return Some("stlr\{suffix} \{data}, [\{base}]")
    _ => ()
  }
  match word & 0x3fe0fc00U {
    0x0800fc00U => return Some("stlxr\{suffix} w\{rm}, \{data}, [\{base}]")
    0x38e00000U =>
      return Some("ldaddal\{suffix} \{gpr(rm,size==3)}, \{data}, [\{base}]")
    _ => ()
  }
  if (word & 0xbfbf0000U) == 0x0d000000U {
    let lane = field(word, 10, 2)
    let group = field(word, 14, 2)
    if group == 3 && load {
      return Some("ld1r { v\{rd}.\{arrangement(lane,true)} }, [\{base}]")
    }
    let scale = if group == 2 && lane == 1 { 3 } else { group }
    let index = ((field(word, 30, 1) << 3) | field(word, 10, 3)) >> scale
    let name = if load { "ld1" } else { "st1" }
    return Some("\{name} { v\{rd}.\{lane_type[scale]} }[\{index}], [\{base}]")
  }
  let fp = field(word, 26, 1) == 1
  if (word & 0x3a000000U) == 0x28000000U {
    let op = if load { "ldp" } else { "stp" }
    let second = field(word, 10, 5)
    let scale = if fp { 2 + size } else if size == 2 { 3 } else { 2 }
    let addr = memory_address(
      base,
      signed(field(word, 15, 7), 7) << scale,
      field(word, 23, 2),
    )
    if fp {
      guard size < 3 else { return None }
      let kind = ["s", "d", "q"][size]
      return Some("\{op} \{kind}\{rd}, \{kind}\{second}, \{addr}")
    }
    return Some("\{op} \{gpr(rd,size==2)}, \{gpr(second,size==2)}, \{addr}")
  }
  guard (word & 0x3a000000U) == 0x38000000U else { return None }
  let high = field(word, 23, 1) == 1
  let scale = if fp && high { 4 } else { size }
  let scaled = field(word, 24, 1) == 1
  let indexed = !scaled && field(word, 21, 1) == 1
  let mode = field(word, 10, 2)
  let addr = if scaled {
    memory_address(base, field(word, 10, 12) << scale, 0)
  } else if indexed {
    guard mode == 2 && field(word, 13, 3) == 2 else { return None }
    let extra = if field(word, 12, 1) == 1 { " #\{scale}" } else { "" }
    "[\{base}, \{gpr(rm,false)}, uxtw\{extra}]"
  } else {
    memory_address(base, signed(field(word, 12, 9), 9), mode)
  }
  let unscaled = !scaled && !indexed && mode == 0
  let op = if load || (!fp && high) {
    if unscaled {
      "ldur"
    } else {
      "ldr"
    }
  } else if unscaled {
    "stur"
  } else {
    "str"
  }
  if fp {
    let kind = ["b", "h", "s", "d", "q"][scale]
    return Some("\{op} \{kind}\{rd}, \{addr}")
  }
  if high {
    guard size < 3 else { return None }
    return Some("\{op}s\{["b","h","w"][size]} \{gpr(rd,!load)}, \{addr}")
  }
  Some("\{op}\{suffix} \{data}, \{addr}")
}

///|
fn decode_fp(word : UInt32, rd : Int32, rn : Int32, rm : Int32) -> String? {
  let double = field(word, 22, 1) == 1
  let t = if double { "d" } else { "s" }
  let wide = field(word, 31, 1) == 1
  let d = t + rd.to_string()
  let n = t + rn.to_string()
  let m = t + rm.to_string()
  if field(word, 24, 1) == 1 {
    let op = ["fmadd", "fmsub", "fnmadd", "fnmsub"][field(word, 21, 1) * 2 +
      field(word, 15, 1)]
    return Some("\{op} \{d}, \{n}, \{m}, \{t}\{field(word,10,5)}")
  }
  let unary = match word & 0x7fbffc00U {
    0x1e20c000U => "fabs"
    0x1e214000U => "fneg"
    0x1e21c000U => "fsqrt"
    0x1e244000U => "frintn"
    0x1e24c000U => "frintp"
    0x1e254000U => "frintm"
    0x1e25c000U => "frintz"
    0x1e22c000U => return Some("fcvt d\{rd}, \{n}")
    0x1e224000U => return Some("fcvt s\{rd}, \{n}")
    0x1e220000U => return Some("scvtf \{d}, \{gpr(rn,wide)}")
    0x1e230000U => return Some("ucvtf \{d}, \{gpr(rn,wide)}")
    0x1e260000U => return Some("fmov \{gpr(rd,wide)}, \{n}")
    0x1e270000U => return Some("fmov \{d}, \{gpr(rn,wide)}")
    0x1e380000U => return Some("fcvtzs \{gpr(rd,wide)}, \{n}")
    0x1e390000U => return Some("fcvtzu \{gpr(rd,wide)}, \{n}")
    _ => ""
  }
  if !unary.is_empty() {
    return Some("\{unary} \{d}, \{n}")
  }
  if field(word, 10, 2) == 3 {
    return Some("fcsel \{d}, \{n}, \{m}, \{conditions[field(word,12,4)]}")
  }
  let op = match word & 0xffa0fc00U {
    0x1e200800U => "fmul"
    0x1e201800U => "fdiv"
    0x1e202000U => return Some("fcmp \{n}, \{m}")
    0x1e202800U => "fadd"
    0x1e203800U => "fsub"
    0x1e204800U => "fmax"
    0x1e205800U => "fmin"
    _ => return None
  }
  Some("\{op} \{d}, \{n}, \{m}")
}

///|
let lane_type : Array[String] = ["b", "h", "s", "d"]

///|
fn arrangement(size : Int32, full : Bool) -> String {
  let count = (if full { 16 } else { 8 }) >> size
  "\{count}\{lane_type[size]}"
}

///|
fn decode_simd(word : UInt32, rd : Int32, rn : Int32, rm : Int32) -> String? {
  let full = field(word, 30, 1) == 1
  let size = field(word, 22, 2)
  let lanes = arrangement(size, full)
  let real = if (size & 1) == 0 { "4s" } else { "2d" }
  let upper = if full { "2" } else { "" }
  let sign = if field(word, 29, 1) == 1 { "u" } else { "s" }
  fn binary(op : String, ty : String) -> String? {
    Some("\{op} v\{rd}.\{ty}, v\{rn}.\{ty}, v\{rm}.\{ty}")
  }
  fn unary(op : String, ty : String) -> String? {
    Some("\{op} v\{rd}.\{ty}, v\{rn}.\{ty}")
  }
  match word & 0xfffffc00U {
    0x6f00e400U => return Some("movi v\{rd}.2d, #0")
    0x6f090400U => return Some("ushr v\{rd}.16b, v\{rn}.16b, #7")
    0x0e616800U => return Some("fcvtn v\{rd}.2s, v\{rn}.2d")
    0x0e617800U => return Some("fcvtl v\{rd}.2d, v\{rn}.2s")
    0x0e31b800U => return Some("addv b\{rd}, v\{rn}.8b")
    0x6e30a800U => return Some("umaxv b\{rd}, v\{rn}.16b")
    0x6e205800U => return unary("mvn", "16b")
    0x0e205800U | 0x4e205800U => return unary("cnt", lanes)
    _ => ()
  }
  match word & 0xffe0fc00U {
    0x4e000000U => return Some("tbl v\{rd}.16b, { v\{rn}.16b }, v\{rm}.16b")
    0x4e201c00U => return binary("and", "16b")
    0x4e601c00U => return binary("bic", "16b")
    0x4ea01c00U if rn == rm => return unary("mov", "16b")
    0x4ea01c00U => return binary("orr", "16b")
    0x6e201c00U => return binary("eor", "16b")
    0x6e601c00U => return binary("bsl", "16b")
    _ => ()
  }
  if (word & 0xffe08400U) == 0x6e000000U {
    return Some("ext v\{rd}.16b, v\{rn}.16b, v\{rm}.16b, #\{field(word,11,4)}")
  }
  // In a copy instruction the position of the low set bit in imm5
  // encodes the element width. The remaining high bits select the lane.
  if (word & 0x8fe08400U) == 0x0e000400U {
    let bits = rm.ctz()
    guard bits < 4 else { return None }
    let kind = lane_type[bits]
    let dst = "v\{rd}.\{arrangement(bits,full)}"
    let lane = "\{kind}[\{rm>>(bits+1)}]"
    let src = gpr(rn, bits == 3)
    if field(word, 29, 1) == 1 {
      return Some(
        "mov v\{rd}.\{lane}, v\{rn}.\{kind}[\{field(word,11,4)>>bits}]",
      )
    }
    match field(word, 11, 4) {
      0 if field(word, 28, 1) == 1 =>
        return Some("mov \{kind}\{rd}, v\{rn}.\{lane}")
      0 => return Some("dup \{dst}, v\{rn}.\{lane}")
      1 => return Some("dup \{dst}, \{src}")
      3 => return Some("mov v\{rd}.\{lane}, \{src}")
      5 => return Some("smov \{gpr(rd,full)}, v\{rn}.\{lane}")
      7 => {
        let op = if bits >= 2 { "mov" } else { "umov" }
        return Some("\{op} \{gpr(rd,full)}, v\{rn}.\{lane}")
      }
      _ => return None
    }
  }
  if (word & 0x9fc0fc00U) == 0x0f00a400U {
    let k = match field(word, 16, 6) {
      8 => 0
      16 => 1
      32 => 2
      _ => return None
    }
    return Some(
      "\{sign}shll\{upper} v\{rd}.\{arrangement(k+1,true)}, v\{rn}.\{arrangement(k,full)}, #0",
    )
  }
  if size < 3 {
    let larger = arrangement(size + 1, true)
    let narrow = match word & 0xbf3ffc00U {
      0x0e214800U => "sqxtn"
      0x2e214800U => "uqxtn"
      0x2e212800U => "sqxtun"
      _ => ""
    }
    if !narrow.is_empty() {
      return Some("\{narrow}\{upper} v\{rd}.\{lanes}, v\{rn}.\{larger}")
    }
    if (word & 0x9f20fc00U) == 0x0e20c000U {
      return Some(
        "\{sign}mull\{upper} v\{rd}.\{larger}, v\{rn}.\{lanes}, v\{rm}.\{lanes}",
      )
    }
    if (word & 0xdf3ffc00U) == 0x4e202800U {
      return Some("\{sign}addlp v\{rd}.\{larger}, v\{rn}.\{lanes}")
    }
  }
  match word & 0xff3ffc00U {
    0x6e31a800U => return Some("uminv \{lane_type[size]}\{rd}, v\{rn}.\{lanes}")
    0x4e20b800U => return unary("abs", lanes)
    0x6e20b800U => return unary("neg", lanes)
    _ => ()
  }
  match word & 0xffbffc00U {
    0x4ea0f800U => return unary("fabs", real)
    0x6ea0f800U => return unary("fneg", real)
    0x6ea1f800U => return unary("fsqrt", real)
    0x4e218800U => return unary("frintn", real)
    0x4ea18800U => return unary("frintp", real)
    0x4e219800U => return unary("frintm", real)
    0x4ea19800U => return unary("frintz", real)
    0x4ea1b800U => return unary("fcvtzs", real)
    0x6ea1b800U => return unary("fcvtzu", real)
    0x4e21d800U => return unary("scvtf", real)
    0x6e21d800U => return unary("ucvtf", real)
    _ => ()
  }
  match word & 0xffa0fc00U {
    0x4e20cc00U => return binary("fmla", real)
    0x4ea0cc00U => return binary("fmls", real)
    0x4e20d400U => return binary("fadd", real)
    0x4ea0d400U => return binary("fsub", real)
    0x6e20dc00U => return binary("fmul", real)
    0x6e20fc00U => return binary("fdiv", real)
    0x4e20f400U => return binary("fmax", real)
    0x4ea0f400U => return binary("fmin", real)
    0x4e20e400U => return binary("fcmeq", real)
    0x6e20e400U => return binary("fcmge", real)
    0x6ea0e400U => return binary("fcmgt", real)
    _ => ()
  }
  let op = match word & 0xff20fc00U {
    0x4e200c00U => "sqadd"
    0x6e200c00U => "uqadd"
    0x6e201400U => "urhadd"
    0x4e202c00U => "sqsub"
    0x6e202c00U => "uqsub"
    0x4e203400U => "cmgt"
    0x6e203400U => "cmhi"
    0x4e203c00U => "cmge"
    0x6e203c00U => "cmhs"
    0x4e204400U => "sshl"
    0x6e204400U => "ushl"
    0x4e206400U => "smax"
    0x6e206400U => "umax"
    0x4e206c00U => "smin"
    0x6e206c00U => "umin"
    0x4e208400U => "add"
    0x6e208400U => "sub"
    0x6e208c00U => "cmeq"
    0x4e209c00U => "mul"
    0x6e20b400U => "sqrdmulh"
    0x4e20bc00U => "addp"
    _ => return None
  }
  binary(op, lanes)
}
