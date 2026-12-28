///|
/// Unboxed binary block type emitted during fast Section-10 streaming scans.
#valtype
pub(all) enum ScannedBlockType {
  Empty
  Value(@types.ValueType)
  TypeIndex(Int32)
}

///|
/// Unboxed control-flow event emitted during fast Section-10 streaming scans.
#valtype
pub(all) enum ScannedFastControlOp {
  Block(ScannedBlockType)
  Loop(ScannedBlockType)
  If(ScannedBlockType)
  TryTable(ScannedBlockType, Array[@types.CatchHandler])
  Else
  End
}

///|
/// Unboxed streaming leaf instruction representation that eliminates heap
/// allocation (`@types.Instruction`) for >99.5% of WebAssembly instructions.
#valtype
pub(all) enum ScannedFastLeaf {
  Simple(Int32, Int32, Int32)
  Const64(Int32, Int64)
  Mem(Int32, Int32, Int32, Int64)
  RefOp(Int32, @types.ValueType)
  Fallback(@types.Instruction)
}

///|
#valtype
priv enum ScannedFastStep {
  Control(ScannedFastControlOp)
  Leaf(ScannedFastLeaf)
  EndExpr
}

///|
fn Parser::read_scanned_block_type(
  self : Parser,
) -> ScannedBlockType raise ParserError {
  let byte = self.peek_byte()
  match byte {
    0x40 => {
      self.skip(1)
      Empty
    }
    0x7F
    | 0x7E
    | 0x7D
    | 0x7C
    | 0x7B
    | 0x70
    | 0x6F
    | 0x6E
    | 0x6D
    | 0x6C
    | 0x6B
    | 0x6A
    | 0x69
    | 0x71
    | 0x72
    | 0x73
    | 0x74
    | 0x64
    | 0x65
    | 0x63
    | 0x62 => Value(self.read_value_type())
    _ => TypeIndex(self.read_i32())
  }
}

///|
fn Parser::read_fast_leaf(
  self : Parser,
  opcode : Int32,
) -> ScannedFastLeaf raise ParserError {
  if opcode >= 0x45 && opcode <= 0xC4 {
    return Simple(opcode, 0, 0)
  }
  if opcode >= 0x28 && opcode <= 0x3E {
    let memarg = self.read_memarg_val()
    return Mem(opcode, memarg.memidx, memarg.align, memarg.offset)
  }
  match opcode {
    0x00 | 0x01 | 0x0A | 0x0F | 0x1A | 0x1B | 0xD1 | 0xD3 | 0xD4 =>
      Simple(opcode, 0, 0)
    0x08
    | 0x0C
    | 0x0D
    | 0x10
    | 0x12
    | 0x14
    | 0x15
    | 0x20
    | 0x21
    | 0x22
    | 0x23
    | 0x24
    | 0x25
    | 0x26
    | 0xD2
    | 0xD5
    | 0xD6 => Simple(opcode, self.read_u32(), 0)
    0x11 | 0x13 => {
      let a = self.read_u32()
      let b = self.read_u32()
      Simple(opcode, a, b)
    }
    0x3F | 0x40 => Simple(opcode, self.read_leb128_u32(), 0)
    0x41 => Simple(0x41, self.read_i32(), 0)
    0x42 => Const64(0x42, self.read_i64())
    0x43 => Const64(0x43, self.read_f32().reinterpret_as_int().to_int64())
    0x44 => Const64(0x44, self.read_f64().reinterpret_as_int64())
    0xD0 =>
      RefOp(
        0xD0,
        self.resolve_heap_type_as_ref_value_type(self.read_heap_type(), true),
      )
    0xFB => {
      let subop = self.read_u32()
      match subop {
        0 | 1 | 6 | 7 | 11 | 12 | 13 | 14 | 16 =>
          Simple(0xFB00 + subop, self.read_u32(), 0)
        2 | 3 | 4 | 5 | 8 | 9 | 10 | 17 | 18 | 19 => {
          let a = self.read_u32()
          let b = self.read_u32()
          Simple(0xFB00 + subop, a, b)
        }
        15 | 26 | 27 | 28 | 29 | 30 => Simple(0xFB00 + subop, 0, 0)
        20 | 22 =>
          RefOp(
            0xFB00 + subop,
            self.resolve_heap_type_as_ref_value_type(
              self.read_heap_type(),
              false,
            ),
          )
        21 | 23 =>
          RefOp(
            0xFB00 + subop,
            self.resolve_heap_type_as_ref_value_type(
              self.read_heap_type(),
              true,
            ),
          )
        _ => Fallback(self.parse_gc_instruction(subop))
      }
    }
    0xFC => {
      let subop = self.read_u32()
      match subop {
        0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 19 | 20 | 21 | 22 =>
          Simple(0xFC00 + subop, 0, 0)
        8 => {
          if !self.has_data_count {
            raise DataCountRequired
          }
          let data_idx = self.read_u32()
          let memidx = self.read_leb128_u32()
          Simple(0xFC08, memidx, data_idx)
        }
        9 => {
          if !self.has_data_count {
            raise DataCountRequired
          }
          Simple(0xFC09, self.read_u32(), 0)
        }
        10 => {
          let dst = self.read_leb128_u32()
          let src = self.read_leb128_u32()
          Simple(0xFC0A, dst, src)
        }
        11 => Simple(0xFC0B, self.read_leb128_u32(), 0)
        12 => {
          let elem_idx = self.read_u32()
          let table_idx = self.read_u32()
          Simple(0xFC0C, table_idx, elem_idx)
        }
        13 => Simple(0xFC0D, self.read_u32(), 0)
        14 => {
          let dst = self.read_u32()
          let src = self.read_u32()
          Simple(0xFC0E, dst, src)
        }
        15 | 16 | 17 => Simple(0xFC00 + subop, self.read_u32(), 0)
        _ => raise UnknownOpcode(0xFC00 + subop)
      }
    }
    _ => Fallback(self.read_instruction(opcode))
  }
}

///|
fn Parser::read_scanned_fast_step(
  self : Parser,
  if_mask : Array[Bool],
) -> ScannedFastStep raise ParserError {
  let opcode = self.read_byte()
  if (opcode == 0x02 || opcode == 0x03 || opcode == 0x04 || opcode == 0x1f) &&
    if_mask.length() >= self.max_depth {
    raise NestingLimitExceeded
  }
  match opcode {
    0x02 => {
      let bt = self.read_scanned_block_type()
      if_mask.push(false)
      Control(Block(bt))
    }
    0x03 => {
      let bt = self.read_scanned_block_type()
      if_mask.push(false)
      Control(Loop(bt))
    }
    0x04 => {
      let bt = self.read_scanned_block_type()
      if_mask.push(true)
      Control(If(bt))
    }
    0x1f => {
      let bt = self.read_scanned_block_type()
      let handlers = self.read_catch_handlers()
      if_mask.push(false)
      Control(TryTable(bt, handlers))
    }
    0x05 => {
      let len = if_mask.length()
      guard len > 0 && if_mask[len - 1] else { raise UnknownOpcode(0x05) }
      if_mask[len - 1] = false
      Control(Else)
    }
    0x0b => {
      let len = if_mask.length()
      if len > 0 {
        if_mask.truncate(len - 1)
        Control(End)
      } else {
        EndExpr
      }
    }
    other => Leaf(self.read_fast_leaf(other))
  }
}

///|
fn Parser::drain_remaining_expr_fast(
  self : Parser,
  if_mask : Array[Bool],
  body_end : Int32,
) -> Unit raise ParserError {
  for ;; {
    if self.read_scanned_fast_step(if_mask) is EndExpr {
      break
    }
  }
  if self.pos != body_end {
    raise SectionSizeMismatch
  }
}

///|
fn Parser::drain_one_function_body_fast(
  self : Parser,
  body_start : Int32,
  body_len : Int32,
  locals : Array[@types.ValueType],
  if_mask : Array[Bool],
) -> Unit raise ParserError {
  let body_end = body_start + body_len
  self.pos = body_start
  locals.clear()
  self.read_function_locals(locals)
  if_mask.clear()
  self.drain_remaining_expr_fast(if_mask, body_end)
}

///|
/// Verify syntactic well-formedness and `ParseLimits` of all Section-10
/// function bodies without allocating ASTs. Used on cold declaration-validation
/// error paths so binary `ParserError`s always take precedence over
/// `ValidationError`s.
pub fn ModuleSkeleton::validate_function_bodies_syntax(
  self : ModuleSkeleton,
) -> Unit raise ParserError {
  let count = self.code_ranges.length() / 2
  if count == 0 {
    return
  }
  let parser : Parser = {
    data: self.bytes,
    pos: 0,
    instruction_sources: None,
    has_data_count: self.has_data_count,
    types: self.types_snapshot,
    remaining_work: self.remaining_work.val,
    max_depth: self.max_depth,
    admit_work: self.admit_work,
  }
  defer {
    self.remaining_work.val = parser.remaining_work
  }
  let locals : Array[@types.ValueType] = []
  let if_mask : Array[Bool] = []
  for i in 0..<count {
    parser.drain_one_function_body_fast(
      self.code_ranges[2 * i],
      self.code_ranges[2 * i + 1],
      locals,
      if_mask,
    )
  }
}

///|
/// Stream all Section-10 function bodies using `#valtype` unboxed leaf
/// instructions (`ScannedFastLeaf`), enforcing `ParseLimits` and `admit_work`.
/// If `on_body` raises a non-`ParserError`, any remaining bytes in Section 10
/// are still checked for syntactic well-formedness so `ParserError`s take
/// precedence over semantic validation failures.
pub fn ModuleSkeleton::scan_all_function_bodies_fast(
  self : ModuleSkeleton,
  on_body : (
    Int32,
    ArrayView[@types.ValueType],
    (
      (ScannedFastControlOp) -> Unit raise Error,
      (ScannedFastLeaf) -> Unit raise Error,
    ) -> Unit raise Error,
  ) -> Unit raise Error,
) -> Unit raise Error {
  let count = self.code_ranges.length() / 2
  if count == 0 {
    return
  }
  let parser : Parser = {
    data: self.bytes,
    pos: 0,
    instruction_sources: None,
    has_data_count: self.has_data_count,
    types: self.types_snapshot,
    remaining_work: self.remaining_work.val,
    max_depth: self.max_depth,
    admit_work: self.admit_work,
  }
  defer {
    self.remaining_work.val = parser.remaining_work
  }
  let locals : Array[@types.ValueType] = []
  let if_mask : Array[Bool] = []
  for i in 0..<count {
    let body_start = self.code_ranges[2 * i]
    let body_len = self.code_ranges[2 * i + 1]
    let body_end = body_start + body_len
    parser.pos = body_start
    locals.clear()
    parser.read_function_locals(locals)
    if_mask.clear()
    let mut expr_finished = false
    on_body(i, locals[:], fn(on_control, on_leaf) raise Error {
      if_mask.clear()
      for ;; {
        match parser.read_scanned_fast_step(if_mask) {
          Control(op) => on_control(op)
          Leaf(leaf) => on_leaf(leaf)
          EndExpr => {
            expr_finished = true
            break
          }
        }
      }
      if parser.pos != body_end {
        raise SectionSizeMismatch
      }
    }) catch {
      ParserError::_ as parse_err => raise parse_err
      err => {
        if !expr_finished {
          parser.drain_remaining_expr_fast(if_mask, body_end)
        }
        for j in (i + 1)..<count {
          parser.drain_one_function_body_fast(
            self.code_ranges[2 * j],
            self.code_ranges[2 * j + 1],
            locals,
            if_mask,
          )
        }
        raise err
      }
    }
  }
}

///|
/// Materialize the corresponding `@types.Instruction` for diagnostics.
pub fn ScannedFastLeaf::to_instruction(
  self : ScannedFastLeaf,
) -> @types.Instruction {
  match self {
    Fallback(instr) => instr
    Const64(op, bits) =>
      match op {
        0x42 => I64Const(bits)
        0x43 => F32Const(Float::reinterpret_from_int(bits.to_int()))
        _ => F64Const(Int64::reinterpret_as_double(bits))
      }
    RefOp(op, vt) =>
      match op {
        0xD0 => RefNull(vt)
        0xFB14 => RefTest(vt)
        0xFB15 => RefTestNull(vt)
        0xFB16 => RefCast(vt)
        _ => RefCastNull(vt)
      }
    Mem(op, memidx, align, offset) =>
      match op {
        0x28 => I32Load(memidx, align, offset)
        0x29 => I64Load(memidx, align, offset)
        0x2A => F32Load(memidx, align, offset)
        0x2B => F64Load(memidx, align, offset)
        0x2C => I32Load8S(memidx, align, offset)
        0x2D => I32Load8U(memidx, align, offset)
        0x2E => I32Load16S(memidx, align, offset)
        0x2F => I32Load16U(memidx, align, offset)
        0x30 => I64Load8S(memidx, align, offset)
        0x31 => I64Load8U(memidx, align, offset)
        0x32 => I64Load16S(memidx, align, offset)
        0x33 => I64Load16U(memidx, align, offset)
        0x34 => I64Load32S(memidx, align, offset)
        0x35 => I64Load32U(memidx, align, offset)
        0x36 => I32Store(memidx, align, offset)
        0x37 => I64Store(memidx, align, offset)
        0x38 => F32Store(memidx, align, offset)
        0x39 => F64Store(memidx, align, offset)
        0x3A => I32Store8(memidx, align, offset)
        0x3B => I32Store16(memidx, align, offset)
        0x3C => I64Store8(memidx, align, offset)
        0x3D => I64Store16(memidx, align, offset)
        _ => I64Store32(memidx, align, offset)
      }
    Simple(op, a, b) =>
      match op {
        0x00 => Unreachable
        0x01 => Nop
        0x08 => Throw(a)
        0x0A => ThrowRef
        0x0C => Br(a)
        0x0D => BrIf(a)
        0x0F => Return
        0x10 => Call(a)
        0x11 => CallIndirect(a, b)
        0x12 => ReturnCall(a)
        0x13 => ReturnCallIndirect(a, b)
        0x14 => CallRef(a)
        0x15 => ReturnCallRef(a)
        0x1A => Drop
        0x1B => Select
        0x20 => LocalGet(a)
        0x21 => LocalSet(a)
        0x22 => LocalTee(a)
        0x23 => GlobalGet(a)
        0x24 => GlobalSet(a)
        0x25 => TableGet(a)
        0x26 => TableSet(a)
        0x3F => MemorySize(a)
        0x40 => MemoryGrow(a)
        0x41 => I32Const(a)
        0x42 => I64Const(0L)
        0x43 => F32Const(0.0)
        0x44 => F64Const(0.0)
        0x45 => I32Eqz
        0x46 => I32Eq
        0x47 => I32Ne
        0x48 => I32LtS
        0x49 => I32LtU
        0x4A => I32GtS
        0x4B => I32GtU
        0x4C => I32LeS
        0x4D => I32LeU
        0x4E => I32GeS
        0x4F => I32GeU
        0x50 => I64Eqz
        0x51 => I64Eq
        0x52 => I64Ne
        0x53 => I64LtS
        0x54 => I64LtU
        0x55 => I64GtS
        0x56 => I64GtU
        0x57 => I64LeS
        0x58 => I64LeU
        0x59 => I64GeS
        0x5A => I64GeU
        0x5B => F32Eq
        0x5C => F32Ne
        0x5D => F32Lt
        0x5E => F32Gt
        0x5F => F32Le
        0x60 => F32Ge
        0x61 => F64Eq
        0x62 => F64Ne
        0x63 => F64Lt
        0x64 => F64Gt
        0x65 => F64Le
        0x66 => F64Ge
        0x67 => I32Clz
        0x68 => I32Ctz
        0x69 => I32Popcnt
        0x6A => I32Add
        0x6B => I32Sub
        0x6C => I32Mul
        0x6D => I32DivS
        0x6E => I32DivU
        0x6F => I32RemS
        0x70 => I32RemU
        0x71 => I32And
        0x72 => I32Or
        0x73 => I32Xor
        0x74 => I32Shl
        0x75 => I32ShrS
        0x76 => I32ShrU
        0x77 => I32Rotl
        0x78 => I32Rotr
        0x79 => I64Clz
        0x7A => I64Ctz
        0x7B => I64Popcnt
        0x7C => I64Add
        0x7D => I64Sub
        0x7E => I64Mul
        0x7F => I64DivS
        0x80 => I64DivU
        0x81 => I64RemS
        0x82 => I64RemU
        0x83 => I64And
        0x84 => I64Or
        0x85 => I64Xor
        0x86 => I64Shl
        0x87 => I64ShrS
        0x88 => I64ShrU
        0x89 => I64Rotl
        0x8A => I64Rotr
        0x8B => F32Abs
        0x8C => F32Neg
        0x8D => F32Ceil
        0x8E => F32Floor
        0x8F => F32Trunc
        0x90 => F32Nearest
        0x91 => F32Sqrt
        0x92 => F32Add
        0x93 => F32Sub
        0x94 => F32Mul
        0x95 => F32Div
        0x96 => F32Min
        0x97 => F32Max
        0x98 => F32Copysign
        0x99 => F64Abs
        0x9A => F64Neg
        0x9B => F64Ceil
        0x9C => F64Floor
        0x9D => F64Trunc
        0x9E => F64Nearest
        0x9F => F64Sqrt
        0xA0 => F64Add
        0xA1 => F64Sub
        0xA2 => F64Mul
        0xA3 => F64Div
        0xA4 => F64Min
        0xA5 => F64Max
        0xA6 => F64Copysign
        0xA7 => I32WrapI64
        0xA8 => I32TruncF32S
        0xA9 => I32TruncF32U
        0xAA => I32TruncF64S
        0xAB => I32TruncF64U
        0xAC => I64ExtendI32S
        0xAD => I64ExtendI32U
        0xAE => I64TruncF32S
        0xAF => I64TruncF32U
        0xB0 => I64TruncF64S
        0xB1 => I64TruncF64U
        0xB2 => F32ConvertI32S
        0xB3 => F32ConvertI32U
        0xB4 => F32ConvertI64S
        0xB5 => F32ConvertI64U
        0xB6 => F32DemoteF64
        0xB7 => F64ConvertI32S
        0xB8 => F64ConvertI32U
        0xB9 => F64ConvertI64S
        0xBA => F64ConvertI64U
        0xBB => F64PromoteF32
        0xBC => I32ReinterpretF32
        0xBD => I64ReinterpretF64
        0xBE => F32ReinterpretI32
        0xBF => F64ReinterpretI64
        0xC0 => I32Extend8S
        0xC1 => I32Extend16S
        0xC2 => I64Extend8S
        0xC3 => I64Extend16S
        0xC4 => I64Extend32S
        0xD1 => RefIsNull
        0xD2 => RefFunc(a)
        0xD3 => RefEqInstr
        0xD4 => RefAsNonNull
        0xD5 => BrOnNull(a)
        0xD6 => BrOnNonNull(a)
        0xFB00 => StructNew(a)
        0xFB01 => StructNewDefault(a)
        0xFB02 => StructGet(a, b)
        0xFB03 => StructGetS(a, b)
        0xFB04 => StructGetU(a, b)
        0xFB05 => StructSet(a, b)
        0xFB06 => ArrayNew(a)
        0xFB07 => ArrayNewDefault(a)
        0xFB08 => ArrayNewFixed(a, b)
        0xFB09 => ArrayNewData(a, b)
        0xFB0A => ArrayNewElem(a, b)
        0xFB0B => ArrayGet(a)
        0xFB0C => ArrayGetS(a)
        0xFB0D => ArrayGetU(a)
        0xFB0E => ArraySet(a)
        0xFB0F => ArrayLen
        0xFB10 => ArrayFill(a)
        0xFB11 => ArrayCopy(a, b)
        0xFB12 => ArrayInitData(a, b)
        0xFB13 => ArrayInitElem(a, b)
        0xFB1A => AnyConvertExtern
        0xFB1B => ExternConvertAny
        0xFB1C => RefI31
        0xFB1D => I31GetS
        0xFB1E => I31GetU
        0xFC00 => I32TruncSatF32S
        0xFC01 => I32TruncSatF32U
        0xFC02 => I32TruncSatF64S
        0xFC03 => I32TruncSatF64U
        0xFC04 => I64TruncSatF32S
        0xFC05 => I64TruncSatF32U
        0xFC06 => I64TruncSatF64S
        0xFC07 => I64TruncSatF64U
        0xFC08 => MemoryInit(a, b)
        0xFC09 => DataDrop(a)
        0xFC0A => MemoryCopy(a, b)
        0xFC0B => MemoryFill(a)
        0xFC0C => TableInit(a, b)
        0xFC0D => ElemDrop(a)
        0xFC0E => TableCopy(a, b)
        0xFC0F => TableGrow(a)
        0xFC10 => TableSize(a)
        0xFC11 => TableFill(a)
        0xFC13 => I64Add128
        0xFC14 => I64Sub128
        0xFC15 => I64MulWideS
        0xFC16 => I64MulWideU
        _ => Nop
      }
  }
}
