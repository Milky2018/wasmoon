///|
#valtype
#derive(Eq)
priv enum RegBank {
  GprBank
  FprBank
}

///|
/// Unboxed 1-element tuple struct for an optional physical register ID.
priv struct OptPhysReg(Int32)

///|
let no_phys_reg : OptPhysReg = OptPhysReg(-1)

///|
#inline
fn OptPhysReg::is_some(self : OptPhysReg) -> Bool {
  self.0 >= 0
}

///|
#inline
fn OptPhysReg::id(self : OptPhysReg) -> Int32 {
  self.0
}

///|
#inline
fn phys_reg_if(cond : Bool, id : Int32) -> OptPhysReg {
  if cond {
    OptPhysReg(id)
  } else {
    no_phys_reg
  }
}

///|
/// Unboxed 1-element tuple struct for an optional local-slot lookahead hint.
priv struct SlotHint(Int32)

///|
let no_slot_hint : SlotHint = SlotHint(-1)

///|
#inline
fn SlotHint::is_some(self : SlotHint) -> Bool {
  self.0 > 0
}

///|
#inline
fn SlotHint::slot(self : SlotHint) -> Int32 {
  self.0
}

///|
/// Both targets reserve registers 0..2 for arithmetic (including x64 DIV
/// and shifts). Integer operands use 8..10 and also 12..15 on AArch64.
/// Registers 3..7 on AArch64 and 6..7 on x64 cache local writes.
priv struct Asm {
  arm : Bool
  mut encode_vector : ((@lowering.VectorOp) -> Unit raise Error)?
  mutable_callee : ((Int32) -> Bool)?
  a : EmitBuffer
  x : @x64.CodeBuffer
  sp : Int32
  fp : Int32
  vmctx_reg : OptPhysReg
  targets_reg : OptPhysReg
  mem0_reg : OptPhysReg
  mem0_base_offset : Int32
  saved_regs : ReadOnlyArray[Int32]
  labels : Array[Int32]
  branches : Array[(Int32, Int32)]
  relocations : Array[@obj.Relocation]
  traps : Array[@obj.TrapSite]
  polls : Array[Int32]
  sources : Array[@obj.CompactSourceSite]
  symbol : String
  mut ordinal : Int32
  flat : @parser.FlatBody?
  mut byte_offset : Int32
  // Last successful memory32 check (memory, local slot, exclusive end offset).
  mut checked_local : (Int32, Int32, Int64)?
  // AArch64 IP0/IP1 hold one unshared memory's base (and optionally length) within a block.
  mut cached_memory : Int32
  mut cached_memory_has_len : Bool
}

///|
fn Asm::new(
  arm : Bool,
  buffer~ : EmitBuffer = EmitBuffer::new(),
  sources~ : Array[@obj.CompactSourceSite] = [],
  mutable_callee~ : ((Int32) -> Bool)? = None,
  symbol~ : String = "",
  flat~ : @parser.FlatBody? = None,
  vmctx_reg~ : OptPhysReg = no_phys_reg,
  targets_reg~ : OptPhysReg = no_phys_reg,
  mem0_reg~ : OptPhysReg = no_phys_reg,
  mem0_base_offset~ : Int32 = -1,
  saved_regs~ : ReadOnlyArray[Int32] = [],
) -> Asm {
  {
    arm,
    encode_vector: None,
    mutable_callee,
    a: buffer,
    x: CodeBuffer(buffer.code),
    sp: if arm {
      31
    } else {
      4
    },
    fp: if arm {
      29
    } else {
      5
    },
    vmctx_reg,
    targets_reg,
    mem0_reg,
    mem0_base_offset,
    saved_regs,
    labels: [],
    branches: [],
    relocations: [],
    traps: [],
    polls: [],
    sources,
    symbol,
    flat,
    ordinal: 0,
    byte_offset: -1,
    checked_local: None,
    cached_memory: -1,
    cached_memory_has_len: false,
  }
}

///|
#inline
fn Asm::vmctx_source(self : Asm, scratch : Int32) -> Int32 {
  if self.vmctx_reg.is_some() {
    self.vmctx_reg.id()
  } else {
    self.load(scratch, self.sp, 0)
    scratch
  }
}

///|
#inline
fn Asm::load_vmctx_to(self : Asm, dst : Int32) -> Unit {
  if self.vmctx_reg.is_some() {
    self.mov(dst, self.vmctx_reg.id())
  } else {
    self.load(dst, self.sp, 0)
  }
}

///|
fn Asm::pc(self : Asm) -> Int32 {
  self.a.code.length() + self.a.used
}

///|
/// Scalar AArch64 instructions are staged as whole little-endian words.
/// x64 and the vector encoders write directly into the byte array.
priv struct EmitBuffer {
  code : Array[Byte]
  words : FixedArray[Byte]
  mut used : Int32
}

///|
fn EmitBuffer::new(large~ : Bool = false) -> EmitBuffer {
  {
    code: [],
    words: FixedArray::make(if large { 4096 } else { 32 }, 0),
    used: 0,
  }
}

///|
fn EmitBuffer::reset(self : EmitBuffer) -> Unit {
  self.code.clear()
  self.used = 0
}

///|
/// Synchronize before reading, patching, or appending through another encoder.
fn Asm::code(self : Asm) -> Array[Byte] {
  self.a.flush()
  self.a.code
}

///|
#inline
fn EmitBuffer::emit_word(self : EmitBuffer, word : UInt32) -> Unit {
  if self.used == self.words.length() {
    self.flush()
  }
  // SAFETY: both capacities are positive multiples of four. Only full words
  // enter the buffer and a full buffer has just been drained.
  let at = self.used
  self.words.unsafe_write_uint32_le(at, word)
  self.used = at + 4
}

///|
fn EmitBuffer::flush(self : EmitBuffer) -> Unit {
  if self.used != 0 {
    self.code.append(self.words[:self.used])
    self.used = 0
  }
}

///|
fn Asm::label(self : Asm) -> Int32 {
  self.labels.push(-1)
  self.labels.length() - 1
}

///|
fn Asm::invalidate_memory_cache(self : Asm) -> Unit {
  self.checked_local = None
  self.cached_memory = -1
  self.cached_memory_has_len = false
}

///|
fn Asm::bind_preserving_cache(self : Asm, label : Int32) -> Unit {
  self.labels[label] = self.pc()
}

///|
fn Asm::bind(self : Asm, label : Int32) -> Unit {
  self.invalidate_memory_cache()
  self.bind_preserving_cache(label)
}

///|
fn Asm::jump(
  self : Asm,
  label : Int32,
  cond~ : @x64.RawCondition = RawAl,
) -> Unit {
  if self.arm {
    self.branches.push((self.pc(), label))
    if cond is RawAl {
      self.a.emit_word(@a64.AARCH64_BRANCH)
    } else {
      self.a.emit_word(0x54000000U | arm_condition(cond))
    }
  } else {
    if cond is RawAl {
      self.x.emit_byte(0xe9)
    } else {
      self.x.emit_byte(0x0f)
      self.x.emit_byte(@x64.x86_cond_to_jcc_opcode(cond))
    }
    self.branches.push((self.pc(), label))
    @x64.emit_u32_le(self.x, 0)
  }
}

///|
fn arm_condition(c : @x64.RawCondition) -> UInt32 {
  match c {
    RawEq => 0U
    RawNe => 1U
    RawHs => 2U
    RawLo => 3U
    RawPs => 6U // VS after an unordered FCMP
    RawHi => 8U
    RawLs => 9U
    RawGe => 10U
    RawLt => 11U
    RawGt => 12U
    RawLe => 13U
    _ => abort("invalid integer condition")
  }
}

///|
fn Asm::call(self : Asm, target : @obj.RelocationTarget) -> Unit {
  self.invalidate_memory_cache()
  if self.arm {
    self.relocations.push(Relocation(self.pc(), AArch64Call26, target))
    self.a.emit_word(0x94000000U)
  } else {
    self.x.emit_byte(0xe8)
    self.relocations.push(Relocation(self.pc(), X64PcRelative32, target))
    @x64.emit_u32_le(self.x, 0)
  }
}

///|
#inline
fn Asm::source_offset(self : Asm) -> Int32 {
  if self.flat is Some(body) {
    body.byte_offset(self.ordinal - 1)
  } else {
    self.byte_offset
  }
}

///|
fn Asm::trap(self : Asm, reason : @native.TrapReason) -> Unit {
  let source = if self.ordinal == 0 {
    None
  } else {
    let offset = self.source_offset()
    let byte_offset = if offset < 0 { None } else { Some(offset.to_int64()) }
    Some(@native.SourceLocation(self.symbol, self.ordinal, 1, byte_offset~))
  }
  self.traps.push(TrapSite(self.pc(), reason, source?))
  if self.arm {
    self.a.emit_word(0xd4200000U | (reason.native_payload() << 5))
  } else {
    self.x.x86_emit_trap_imm16(reason.native_payload().reinterpret_as_int())
  }
}

///|
fn Asm::check(
  self : Asm,
  ok : @x64.RawCondition,
  reason : @native.TrapReason,
) -> Unit {
  if self.arm {
    // The success edge always skips exactly one BRK. No label or veneer.
    self.a.emit_word(0x54000040U | arm_condition(ok))
  } else {
    // Short Jcc over INT3 and its two-byte trap payload.
    self.x.emit_byte(0x70 | (@x64.x86_cond_to_jcc_opcode(ok) & 15))
    self.x.emit_byte(3)
  }
  self.trap(reason)
}

///|
fn Asm::mov(self : Asm, dst : Int32, src : Int32, wide~ : Bool = true) -> Unit {
  if self.arm {
    self.a.emit_word(
      (if wide { 0xaa0003e0U } else { 0x2a0003e0U }) |
      (src.reinterpret_as_uint() << 16) |
      dst.reinterpret_as_uint(),
    )
  } else {
    self.x.x86_emit_gpr(Mov, if wide { R64 } else { R32 }, dst, src)
  }
}

///|
fn Asm::imm(self : Asm, dst : Int32, n : Int64) -> Unit {
  if self.arm {
    // Start at the first significant halfword. MOVN fills the remaining
    // bits with ones for sign-extended negative constants.
    let invert = n >> 32 == -1L
    let bits = if invert { n.lnot() } else { n }
    let first = if bits == 0L { 0 } else { bits.ctz() / 16 }
    self.a.emit_word(
      @a64.encode_move_wide(
        W64,
        if invert {
          Movn
        } else {
          Movz
        },
        dst,
        first,
        (bits >> (first * 16)).to_int().reinterpret_as_uint(),
      ),
    )
    for i in (first + 1)..<4 {
      let chunk = (n >> (i * 16)).to_int().reinterpret_as_uint() & 0xffffU
      if chunk != (if invert { 0xffffU } else { 0U }) {
        self.a.emit_word(@a64.encode_move_wide(W64, Movk, dst, i, chunk))
      }
    }
  } else if n >= 0L && n <= 0xffffffffL {
    self.x.x86_emit_mov_r32_imm32(dst, n.to_int())
  } else {
    self.x.x86_emit_mov_imm64(dst, n)
  }
}

///|
/// Unsigned scaled loads and stores. Frame slots are 8-byte aligned.
fn Asm::arm_mem(
  self : Asm,
  opcode : UInt32,
  reg : Int32,
  base : Int32,
  offset : Int32,
) -> Unit {
  if offset >= 4096 {
    // Use [base, x17, LSL #size] with the same scaled slot index.
    // IP1 no longer holds the cached memory length.
    self.cached_memory_has_len = false
    self.imm(17, offset.to_int64())
    self.a.emit_word(
      (opcode & 0xfeffffffU) |
      0x00317800U |
      (base.reinterpret_as_uint() << 5) |
      reg.reinterpret_as_uint(),
    )
    return
  }
  self.a.emit_word(
    opcode |
    (offset.reinterpret_as_uint() << 10) |
    (base.reinterpret_as_uint() << 5) |
    reg.reinterpret_as_uint(),
  )
}

///|
fn Asm::load(self : Asm, dst : Int32, base : Int32, offset : Int32) -> Unit {
  if self.arm {
    self.arm_mem(0xf9400000U, dst, base, offset / 8)
  } else {
    self.x.x86_emit_mov_r64_m64(dst, base, offset)
  }
}

///|
fn Asm::store(self : Asm, src : Int32, offset : Int32) -> Unit {
  if self.arm {
    self.arm_mem(0xf9000000U, src, self.sp, offset / 8)
  } else {
    self.x.x86_emit_mov_m64_r64(self.sp, offset, src)
  }
}

///|
#inline
fn Asm::bank_mov(self : Asm, bank : RegBank, dst : Int32, src : Int32) -> Unit {
  if bank == FprBank {
    self.fp_mov(dst, src)
  } else if dst != src {
    self.mov(dst, src)
  }
}

///|
#inline
fn Asm::bank_slot(
  self : Asm,
  bank : RegBank,
  reg : Int32,
  offset : Int32,
  store : Bool,
) -> Unit {
  if bank == FprBank {
    self.fp_slot(reg, offset, store)
  } else if store {
    self.store(reg, offset)
  } else {
    self.load(reg, self.sp, offset)
  }
}

///|
fn Asm::test_zero(self : Asm, reg : Int32, wide~ : Bool = false) -> Unit {
  if self.arm {
    self.a.emit_word(
      (if wide { 0xf100001fU } else { 0x7100001fU }) |
      (reg.reinterpret_as_uint() << 5),
    )
  } else {
    self.x.x86_emit_gpr(Test, if wide { R64 } else { R32 }, reg, reg)
  }
}

///|
fn Asm::set(self : Asm, c : @x64.RawCondition) -> Unit {
  if self.arm {
    self.a.emit_word(0x1a9f07e0U | ((arm_condition(c) ^ 1U) << 12))
  } else {
    self.x.x86_emit_setcc_r8(c, 0)
    self.x.x86_emit_movzx_r32_r8(0, 0)
  }
}

///|
fn Asm::cmp(self : Asm, lhs : Int32, rhs : Int32, wide~ : Bool = true) -> Unit {
  if self.arm {
    self.a.emit_word(
      (if wide { 0xeb00001fU } else { 0x6b00001fU }) |
      (lhs.reinterpret_as_uint() << 5) |
      (rhs.reinterpret_as_uint() << 16),
    )
  } else {
    self.x.x86_emit_gpr(Cmp, if wide { R64 } else { R32 }, lhs, rhs)
  }
}
