///|
/// Decode the first instruction in the slice, returning its byte length and
/// Intel syntax. Branch targets use the caller's code-relative start offset.
/// Unsupported and truncated encodings return None.
pub fn decode_instruction(
  code : ArrayView[Byte],
  offset~ : Int32 = 0,
) -> (Int32, String)? {
  let cursor : Decoder = { code: code[:Int32::min(15, code.length())], pos: 0, }
  let text = cursor.instruction(offset) catch { Invalid => return None }
  Some((cursor.pos, text))
}

///|
priv suberror DecodeError {
  Invalid
}

///|
priv struct Decoder {
  code : ArrayView[Byte]
  mut pos : Int32
}

///|
fn Decoder::byte(self : Decoder) -> Int32 raise DecodeError {
  guard self.pos < self.code.length() else { raise Invalid }
  let b = self.code[self.pos].to_int()
  self.pos += 1
  b
}

///|
fn Decoder::imm(self : Decoder, size : Int32) -> Int64 raise DecodeError {
  let mut value = 0L
  for i in 0..<size {
    value = value | (self.byte().to_int64() << (i * 8))
  }
  let shift = 64 - size * 8
  value << shift >> shift
}

///|
fn gpr(id : Int32, width : Int32, rex : Bool) -> String {
  if id >= 8 {
    let suffix = match width {
      8 => "b"
      16 => "w"
      32 => "d"
      _ => ""
    }
    return "r\{id}\{suffix}"
  }
  match width {
    8 if !rex => ["al", "cl", "dl", "bl", "ah", "ch", "dh", "bh"][id]
    8 => ["al", "cl", "dl", "bl", "spl", "bpl", "sil", "dil"][id]
    16 => ["ax", "cx", "dx", "bx", "sp", "bp", "si", "di"][id]
    32 => ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"][id]
    _ => ["rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi"][id]
  }
}

///|
/// Consume the optional SIB and signed displacement after a memory ModR/M.
fn Decoder::address(
  self : Decoder,
  mode : Int32,
  rm : Int32,
  rex : Int32,
) -> String raise DecodeError {
  let mut base = rm
  let mut index = ""
  let mut scale = 1
  if rm == 4 {
    let sib = self.byte()
    scale = 1 << (sib >> 6)
    let id = ((sib >> 3) & 7) | ((rex & 2) << 2)
    if id != 4 {
      index = gpr(id, 64, true)
    }
    base = sib & 7
  }
  let no_base = mode == 0 && base == 5
  let mut result = if no_base {
    if rm == 4 {
      ""
    } else {
      "rip"
    }
  } else {
    gpr(base | ((rex & 1) << 3), 64, true)
  }
  if !index.is_empty() {
    if !result.is_empty() {
      result += " + "
    }
    result += index
    if scale != 1 {
      result += "*\{scale}"
    }
  }
  let disp = if no_base || mode == 2 {
    self.imm(4)
  } else if mode == 1 {
    self.imm(1)
  } else {
    0L
  }
  if result.is_empty() {
    result = disp.to_string()
  } else if disp < 0L {
    result += " - \{-disp}"
  } else if disp > 0L {
    result += " + \{disp}"
  }
  "[\{result}]"
}

///|
let condition_suffix : Array[String] = [
  "o", "no", "b", "ae", "e", "ne", "be", "a", "s", "ns", "p", "np", "l", "ge", "le",
  "g",
]

///|
fn Decoder::instruction(
  self : Decoder,
  offset : Int32,
) -> String raise DecodeError {
  let mut op = self.byte()
  let lock = op == 0xf0
  if lock {
    op = self.byte()
  }
  let mut prefix = match op {
    0x66 => 1
    0xf3 => 2
    0xf2 => 3
    _ => 0
  }
  if prefix != 0 {
    op = self.byte()
  }
  let mut rex = 0
  let mut bank = 0
  let mut src = 0
  let vex = op == 0xc5 || op == 0xc4
  if vex {
    let second = self.byte()
    let last = if op == 0xc5 {
      bank = 1
      rex = (second ^ 0x80) >> 7 << 2
      second
    } else {
      bank = second & 31
      rex = (second ^ 0xe0) >> 5
      let third = self.byte()
      rex = rex | (third >> 7 << 3)
      third
    }
    guard bank >= 1 && bank <= 3 && (last & 4) == 0 else { raise Invalid }
    src = ((last >> 3) ^ 15) & 15
    prefix = last & 3
    op = self.byte()
  } else {
    if op >= 0x40 && op < 0x50 {
      rex = op
      op = self.byte()
    }
    if op == 0x0f {
      bank = 1
      op = self.byte()
      if op == 0x38 || op == 0x3a {
        bank = if op == 0x38 { 2 } else { 3 }
        op = self.byte()
      }
    }
  }
  let wide = (rex & 8) != 0
  let width = if wide { 64 } else if prefix == 1 && bank == 0 { 16 } else { 32 }
  let b = (rex & 1) << 3
  let embedded = (op & 7) | b
  let cc = condition_suffix[op & 15]
  fn relative(name : String, size : Int32) -> String raise DecodeError {
    let disp = self.imm(size)
    let target = offset.to_int64() + self.pos.to_int64() + disp
    "\{name} 0x\{target.reinterpret_as_uint64().to_string(radix=16)}"
  }
  if bank == 0 {
    match op {
      0x50..<=0x57 => return "push " + gpr(embedded, 64, true)
      0x58..<=0x5f => return "pop " + gpr(embedded, 64, true)
      0x70..<=0x7f => return relative("j" + cc, 1)
      0x90 => return "nop"
      0x99 => return if wide { "cqo" } else { "cdq" }
      0xa8 if !lock => return "test al, \{self.byte()}"
      0xb8..<=0xbf => {
        let immediate = self.imm(width / 8)
        return "mov \{gpr(embedded,width,true)}, \{immediate}"
      }
      0xc2 => return "ret \{self.imm(2) & 0xffffL}"
      0xc3 => return "ret"
      0xcc => return "int3"
      0xe8 => return relative("call", 4)
      0xe9 => return relative("jmp", 4)
      0xeb => return relative("jmp", 1)
      _ => ()
    }
  }
  if bank == 1 && !vex {
    if op >= 0x80 && op < 0x90 {
      return relative("j" + cc, 4)
    }
    if op >= 0xc8 && op < 0xd0 {
      return "bswap " + gpr(embedded, width, true)
    }
  }
  let modrm = self.byte()
  let mode = modrm >> 6
  let ext = (modrm >> 3) & 7
  let reg = ext | ((rex & 4) << 1)
  let rm = (modrm & 7) | b
  let address = if mode == 3 { "" } else { self.address(mode, modrm & 7, rex) }
  fn register(bits : Int32) -> String {
    gpr(reg, bits, rex != 0)
  }
  fn operand(bits : Int32) -> String {
    if mode == 3 {
      if bits == 128 {
        return "xmm\{rm}"
      }
      return gpr(rm, bits, rex != 0)
    }
    let size = match bits {
      8 => "byte"
      16 => "word"
      32 => "dword"
      64 => "qword"
      _ => "xmmword"
    }
    "\{size} ptr \{address}"
  }
  fn pair(name : String, bits : Int32) -> String {
    "\{name} \{operand(bits)}, \{register(bits)}"
  }
  if lock {
    guard bank == 1 && mode != 3 else { raise Invalid }
    let size = if (op & 1) == 0 { 8 } else if prefix == 1 { 16 } else { width }
    match op {
      0xb0 | 0xb1 => return pair("lock cmpxchg", size)
      0xc0 | 0xc1 => return pair("lock xadd", size)
      _ => raise Invalid
    }
  }
  let r = register(width)
  let m = operand(width)
  if bank == 0 {
    let alu = ["add", "or", "adc", "sbb", "and", "sub", "xor", "cmp"]
    match op {
      0x01 | 0x09 | 0x19 | 0x21 | 0x29 | 0x31 | 0x39 =>
        pair(alu[op >> 3], width)
      0x63 => "movsxd \{r}, \{operand(32)}"
      0x69 | 0x6b =>
        "imul \{r}, \{m}, \{self.imm(if op == 0x69 { 4 } else { 1 })}"
      0x81 | 0x83 =>
        "\{alu[ext]} \{m}, \{self.imm(if op == 0x81 { 4 } else { 1 })}"
      0x85 => pair("test", width)
      0x86 => pair("xchg", 8)
      0x87 => pair("xchg", width)
      0x88 => pair("mov", 8)
      0x89 => pair("mov", width)
      0x8b => "mov \{r}, \{m}"
      0x8d if mode != 3 => "lea \{r}, \{address}"
      0x8f if ext == 0 => "pop " + operand(if prefix == 1 { 16 } else { 64 })
      0xc6 if ext == 0 => "mov \{operand(8)}, \{self.imm(1)}"
      0xc7 if ext == 0 =>
        "mov \{m}, \{self.imm(if width == 16 { 2 } else { 4 })}"
      0xc1 | 0xd3 => {
        let shift = ["rol", "ror", "rcl", "rcr", "shl", "shr", "sal", "sar"][ext]
        let count = if op == 0xc1 { self.byte().to_string() } else { "cl" }
        "\{shift} \{m}, \{count}"
      }
      0xf7 if ext == 0 =>
        "test \{m}, \{self.imm(if width == 16 { 2 } else { 4 })}"
      0xf7 if ext >= 2 =>
        ["not", "neg", "mul", "imul", "div", "idiv"][ext - 2] + " " + m
      0xff if ext == 2 => "call " + operand(64)
      0xff if ext == 4 => "jmp " + operand(64)
      _ => raise Invalid
    }
  } else {
    if bank == 1 && !vex {
      match op {
        0x1f if ext == 0 =>
          return "nop " + operand(if prefix == 1 { 16 } else { width })
        0x40..<=0x4f => return "cmov\{cc} \{r}, \{m}"
        0x90..<=0x9f => return "set\{cc} \{operand(8)}"
        0xae if modrm == 0xf0 => return "mfence"
        0xaf => return "imul \{r}, \{m}"
        0xb6 | 0xb7 | 0xbe | 0xbf => {
          let name = if op < 0xbe { "movzx" } else { "movsx" }
          return "\{name} \{r}, \{operand(if (op & 1) == 0 { 8 } else { 16 })}"
        }
        0xb8 if prefix == 2 => return "popcnt \{r}, \{m}"
        0xbc | 0xbd => {
          let name = if prefix == 2 {
            if op == 0xbc {
              "tzcnt"
            } else {
              "lzcnt"
            }
          } else if op == 0xbc {
            "bsf"
          } else {
            "bsr"
          }
          return "\{name} \{r}, \{m}"
        }
        _ => ()
      }
    }
    if vex && bank == 2 && op == 0xf2 {
      return "andn \{r}, \{gpr(src,width,true)}, \{m}"
    }
    if vex && bank == 2 && op == 0xf7 && prefix != 0 {
      let name = ["shlx", "sarx", "shrx"][prefix - 1]
      return "\{name} \{r}, \{m}, \{gpr(src,width,true)}"
    }
    if vex && bank == 3 && op == 0xf0 {
      return "rorx \{r}, \{m}, \{self.byte()}"
    }
    let xmm = "xmm\{reg}"
    let vector = if mode == 3 {
      "xmm\{rm}"
    } else if prefix == 2 && op != 0x6f && op != 0x7f {
      operand(32)
    } else if prefix == 3 {
      operand(64)
    } else {
      operand(128)
    }
    let rd = if wide { "q" } else { "d" }
    match (bank, op) {
      (1, 0x6e) => "mov\{rd} \{xmm}, \{m}"
      (1, 0x7e) => "mov\{rd} \{m}, \{xmm}"
      (1, 0x2a) => "cvtsi2\{if prefix == 2 { "ss" } else { "sd" }} \{xmm}, \{m}"
      (1, 0x2c) =>
        "cvtt\{if prefix == 2 { "ss" } else { "sd" }}2si \{r}, \{vector}"
      (1, 0x50) =>
        "movmsk\{if prefix == 1 { "pd" } else { "ps" }} \{r}, \{vector}"
      (1, 0xd7) => "pmovmskb \{r}, \{vector}"
      (1, 0xc4) => "pinsrw \{xmm}, \{operand(32)}, \{self.byte()}"
      (1, 0xc5) => "pextrw \{r}, \{vector}, \{self.byte()}"
      (3, 0x14) => "pextrb \{m}, \{xmm}, \{self.byte()}"
      (3, 0x16) => "pextr\{rd} \{m}, \{xmm}, \{self.byte()}"
      (3, 0x20) => "pinsrb \{xmm}, \{m}, \{self.byte()}"
      (3, 0x22) => "pinsr\{rd} \{xmm}, \{m}, \{self.byte()}"
      (1, 0x71..<=0x73) => {
        let name = match ext {
          2 => "psrl"
          4 => "psra"
          6 => "psll"
          _ => raise Invalid
        }
        let suffix = ["w", "d", "q"][op - 0x71]
        if vex {
          "v\{name}\{suffix} xmm\{src}, \{vector}, \{self.byte()}"
        } else {
          "\{name}\{suffix} \{vector}, \{self.byte()}"
        }
      }
      (2, 0xa8..<=0xaf) if vex => {
        let name = ["vfmadd", "vfmsub", "vfnmadd", "vfnmsub"][(op - 0xa8) >> 1]
        let ty = ["ps", "pd", "ss", "sd"][(op & 1) * 2 +
          (if wide { 1 } else { 0 })]
        "\{name}213\{ty} \{xmm}, xmm\{src}, \{vector}"
      }
      (3, 0x4a..<=0x4c) if vex => {
        let name = ["vblendvps", "vblendvpd", "vpblendvb"][op - 0x4a]
        "\{name} \{xmm}, xmm\{src}, \{vector}, xmm\{self.byte() >> 4}"
      }
      _ => {
        let name = vector_mnemonic(bank, prefix, op)
        let mut text = if bank == 1 && (op == 0x11 || op == 0x7f) {
          "\{name} \{vector}, \{xmm}"
        } else if vex &&
          !((bank == 1 && (op == 0x6f || op == 0x70)) ||
          (bank == 2 && op == 0x17)) {
          "v\{name} \{xmm}, xmm\{src}, \{vector}"
        } else {
          (if vex { "v" } else { "" }) + "\{name} \{xmm}, \{vector}"
        }
        if bank == 3 || (bank == 1 && (op == 0x70 || op == 0xc2 || op == 0xc6)) {
          text += ", \{self.byte()}"
        }
        text
      }
    }
  }
}

///|
/// The tuple is (opcode map, mandatory prefix, opcode). VEX uses the
/// same maps and prefix numbers as the corresponding SSE instructions.
fn vector_mnemonic(
  bank : Int32,
  prefix : Int32,
  op : Int32,
) -> String raise DecodeError {
  match (bank, prefix, op) {
    (1, 0, 0x28) => "movaps"
    (1, 0, 0x5d) => "minps"
    (1, 1, 0x5d) => "minpd"
    (1, 0, 0x5f) => "maxps"
    (1, 1, 0x5f) => "maxpd"
    (1, 0, 0x5c) => "subps"
    (1, 1, 0x5c) => "subpd"
    (1, 0, 0x58) => "addps"
    (1, 1, 0x58) => "addpd"
    (1, 0, 0x59) => "mulps"
    (1, 1, 0x59) => "mulpd"
    (1, 0, 0x5e) => "divps"
    (1, 1, 0x5e) => "divpd"
    (1, 0, 0x51) => "sqrtps"
    (1, 1, 0x51) => "sqrtpd"
    (1, 2, 0x10) => "movss"
    (1, 3, 0x10) => "movsd"
    (1, 0, 0x16) => "movlhps"
    (1, 0, 0x14) => "unpcklps"
    (1, 0, 0x2e) => "ucomiss"
    (1, 1, 0x2e) => "ucomisd"
    (2, 1, 0x17) => "ptest"
    (1, 1, 0x76) => "pcmpeqd"
    (2, 1, 0x29) => "pcmpeqq"
    (1, 1, 0xdb) => "pand"
    (1, 1, 0xeb) => "por"
    (1, 1, 0xef) => "pxor"
    (1, 1, 0xdf) => "pandn"
    (2, 1, 0x01) => "phaddw"
    (1, 1, 0xd5) => "pmullw"
    (2, 1, 0x40) => "pmulld"
    (1, 1, 0xdc) => "paddusb"
    (1, 1, 0xec) => "paddsb"
    (1, 1, 0xed) => "paddsw"
    (1, 1, 0xdd) => "paddusw"
    (1, 1, 0xe8) => "psubsb"
    (1, 1, 0xe9) => "psubsw"
    (1, 1, 0xd8) => "psubusb"
    (1, 1, 0xd9) => "psubusw"
    (1, 1, 0xe0) => "pavgb"
    (1, 1, 0xe3) => "pavgw"
    (1, 1, 0xda) => "pminub"
    (1, 1, 0xde) => "pmaxub"
    (1, 1, 0xea) => "pminsw"
    (1, 1, 0xee) => "pmaxsw"
    (2, 1, 0x38) => "pminsb"
    (2, 1, 0x3c) => "pmaxsb"
    (2, 1, 0x3a) => "pminuw"
    (2, 1, 0x3e) => "pmaxuw"
    (2, 1, 0x39) => "pminsd"
    (2, 1, 0x3d) => "pmaxsd"
    (2, 1, 0x3b) => "pminud"
    (2, 1, 0x3f) => "pmaxud"
    (2, 1, 0x1c) => "pabsb"
    (2, 1, 0x1d) => "pabsw"
    (2, 1, 0x1e) => "pabsd"
    (2, 1, 0x20) => "pmovsxbw"
    (2, 1, 0x30) => "pmovzxbw"
    (2, 1, 0x23) => "pmovsxwd"
    (2, 1, 0x33) => "pmovzxwd"
    (2, 1, 0x25) => "pmovsxdq"
    (2, 1, 0x35) => "pmovzxdq"
    (2, 1, 0x00) => "pshufb"
    (1, 1, 0x60) => "punpcklbw"
    (1, 1, 0x68) => "punpckhbw"
    (1, 1, 0x63) => "packsswb"
    (1, 1, 0x67) => "packuswb"
    (1, 1, 0x6b) => "packssdw"
    (2, 1, 0x2b) => "packusdw"
    (1, 1, 0xf5) => "pmaddwd"
    (2, 1, 0x04) => "pmaddubsw"
    (2, 1, 0x0b) => "pmulhrsw"
    (1, 1, 0x57) => "xorpd"
    (1, 0, 0x57) => "xorps"
    (1, 2, 0x5c) => "subss"
    (1, 3, 0x5c) => "subsd"
    (1, 2, 0x58) => "addss"
    (1, 3, 0x58) => "addsd"
    (1, 2, 0x5d) => "minss"
    (1, 3, 0x5d) => "minsd"
    (1, 2, 0x5f) => "maxss"
    (1, 3, 0x5f) => "maxsd"
    (1, 2, 0x59) => "mulss"
    (1, 3, 0x59) => "mulsd"
    (1, 2, 0x5e) => "divss"
    (1, 3, 0x5e) => "divsd"
    (1, 2, 0x51) => "sqrtss"
    (1, 3, 0x51) => "sqrtsd"
    (1, 0, 0x54) => "andps"
    (1, 0, 0x55) => "andnps"
    (1, 1, 0x54) => "andpd"
    (1, 1, 0x55) => "andnpd"
    (1, 0, 0x56) => "orps"
    (1, 1, 0x56) => "orpd"
    (1, 2, 0x5a) => "cvtss2sd"
    (1, 3, 0x5a) => "cvtsd2ss"
    (1, 0, 0x5b) => "cvtdq2ps"
    (1, 2, 0x5b) => "cvttps2dq"
    (1, 1, 0xe6) => "cvttpd2dq"
    (1, 2, 0xe6) => "cvtdq2pd"
    (1, 0, 0x5a) => "cvtps2pd"
    (1, 1, 0x5a) => "cvtpd2ps"
    (1, 2, 0x11) => "movss"
    (1, 3, 0x11) => "movsd"
    (1, 2, 0x6f | 0x7f) => "movdqu"
    (1, 1, 0x64..<=0x66) => ["pcmpgtb", "pcmpgtw", "pcmpgtd"][op - 0x64]
    (1, 1, 0x74) => "pcmpeqb"
    (1, 1, 0x75) => "pcmpeqw"
    (1, 1, 0x70) => "pshufd"
    (1, 3, 0x70) => "pshuflw"
    (1, 0, 0xc2) => "cmpps"
    (1, 1, 0xc2) => "cmppd"
    (1, 0, 0xc6) => "shufps"
    (1, 1, 0xc6) => "shufpd"
    (1, 1, 0xd1..<=0xd3) => ["psrlw", "psrld", "psrlq"][op - 0xd1]
    (1, 1, 0xe1) => "psraw"
    (1, 1, 0xe2) => "psrad"
    (1, 1, 0xf1..<=0xf3) => ["psllw", "pslld", "psllq"][op - 0xf1]
    (1, 1, 0xd4) => "paddq"
    (1, 1, 0xf8..<=0xfb) => ["psubb", "psubw", "psubd", "psubq"][op - 0xf8]
    (1, 1, 0xfc..<=0xfe) => ["paddb", "paddw", "paddd"][op - 0xfc]
    (3, 1, 0x08..<=0x0b) => ["roundps", "roundpd", "roundss", "roundsd"][op - 8]
    (3, 1, 0x0f) => "palignr"
    (3, 1, 0x21) => "insertps"
    _ => raise Invalid
  }
}
