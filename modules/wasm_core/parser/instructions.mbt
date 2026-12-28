///|
fn Parser::read_resume_handlers(
  self : Parser,
) -> Array[@types.ResumeHandler] raise ParserError {
  self.read_vec(() => {
    match self.read_byte() {
      0 => OnLabel(self.read_u32(), self.read_u32())
      1 => OnSwitch(self.read_u32())
      byte => raise ParseError("invalid continuation handler: \{byte}")
    }
  })
}

// ============================================================
// Instruction Parsing
// ============================================================

///|
/// Zero-AST control-flow event emitted during streaming Section-10 body scans.
#valtype
pub(all) enum ScannedControlOp {
  Block(@types.BlockType)
  Loop(@types.BlockType)
  If(@types.BlockType)
  TryTable(@types.BlockType, Array[@types.CatchHandler])
  Else
  End
}

///|
#valtype
priv enum ScannedStep {
  Control(ScannedControlOp)
  Leaf(@types.Instruction)
  EndExpr
}

///|
fn Parser::read_scanned_step(
  self : Parser,
  if_mask : Array[Bool],
) -> ScannedStep raise ParserError {
  let opcode = self.read_byte()
  if (opcode == 0x02 || opcode == 0x03 || opcode == 0x04 || opcode == 0x1f) &&
    if_mask.length() >= self.max_depth {
    raise NestingLimitExceeded
  }
  match opcode {
    0x02 => {
      let bt = self.read_block_type()
      if_mask.push(false)
      Control(Block(bt))
    }
    0x03 => {
      let bt = self.read_block_type()
      if_mask.push(false)
      Control(Loop(bt))
    }
    0x04 => {
      let bt = self.read_block_type()
      if_mask.push(true)
      Control(If(bt))
    }
    0x1f => {
      let bt = self.read_block_type()
      let handlers = self.read_catch_handlers()
      if_mask.push(false)
      Control(TryTable(bt, handlers))
    }
    0x05 => {
      guard if_mask.pop() is Some(true) else { raise UnknownOpcode(0x05) }
      if_mask.push(false)
      Control(Else)
    }
    0x0b =>
      match if_mask.pop() {
        Some(_) => Control(End)
        None => EndExpr
      }
    other => Leaf(self.read_instruction(other))
  }
}

///|
fn Parser::scan_expr(
  self : Parser,
  if_mask : Array[Bool],
  on_control : (ScannedControlOp) -> Unit raise Error,
  on_leaf : (@types.Instruction) -> Unit raise Error,
) -> Unit raise Error {
  if_mask.clear()
  for ;; {
    match self.read_scanned_step(if_mask) {
      Control(op) => on_control(op)
      Leaf(instr) => on_leaf(instr)
      EndExpr => break
    }
  }
}

///|
fn Parser::scan_expr_until(
  self : Parser,
  if_mask : Array[Bool],
  on_control : (ScannedControlOp) -> Bool,
  on_leaf : (@types.Instruction) -> Bool,
) -> Bool raise ParserError {
  if_mask.clear()
  for ;; {
    match self.read_scanned_step(if_mask) {
      Control(op) => if !on_control(op) { return false }
      Leaf(instr) => if !on_leaf(instr) { return false }
      EndExpr => return true
    }
  }
  true
}

///|
#valtype
priv enum ExpressionFrame {
  Block(@types.BlockType, Array[@types.Instruction])
  Loop(@types.BlockType, Array[@types.Instruction])
  IfThen(@types.BlockType, Array[@types.Instruction])
  IfElse(@types.BlockType, Array[@types.Instruction], Array[@types.Instruction])
  TryTable(
    @types.BlockType,
    Array[@types.CatchHandler],
    Array[@types.Instruction],
  )
}

///|
fn Parser::read_expr(
  self : Parser,
) -> Array[@types.Instruction] raise ParserError {
  let frames : Array[ExpressionFrame] = []
  let source_frames : Array[Int32] = []
  let mut instructions : Array[@types.Instruction] = []
  while true {
    let byte_offset = self.pos
    let opcode = self.read_byte()
    if self.instruction_sources is Some(sources) &&
      opcode != 0x05 &&
      opcode != 0x0b {
      let index = sources.length()
      sources.push({ byte_offset, subtree_end: index + 1, })
      if opcode == 0x02 || opcode == 0x03 || opcode == 0x04 || opcode == 0x1f {
        source_frames.push(index)
      }
    }
    if (opcode == 0x02 || opcode == 0x03 || opcode == 0x04 || opcode == 0x1f) &&
      frames.length() >= self.max_depth {
      raise NestingLimitExceeded
    }
    match opcode {
      0x02 => {
        frames.push(Block(self.read_block_type(), instructions))
        instructions = []
      }
      0x03 => {
        frames.push(Loop(self.read_block_type(), instructions))
        instructions = []
      }
      0x04 => {
        frames.push(IfThen(self.read_block_type(), instructions))
        instructions = []
      }
      0x1f => {
        let bt = self.read_block_type()
        frames.push(TryTable(bt, self.read_catch_handlers(), instructions))
        instructions = []
      }
      0x05 => {
        let frame_count = frames.length()
        guard frame_count > 0 else { raise UnknownOpcode(0x05) }
        let last_frame = frames[frame_count - 1]
        frames.truncate(frame_count - 1)
        guard last_frame is IfThen(bt, parent) else {
          raise UnknownOpcode(0x05)
        }
        frames.push(IfElse(bt, instructions, parent))
        instructions = []
      }
      0x0b => {
        let frame_count = frames.length()
        if frame_count == 0 {
          break
        }
        let frame = frames[frame_count - 1]
        frames.truncate(frame_count - 1)
        if self.instruction_sources is Some(sources) {
          let index = source_frames.pop().unwrap()
          sources[index] = {
            byte_offset: sources[index].byte_offset,
            subtree_end: sources.length(),
          }
        }
        let (instruction, parent) = match frame {
          Block(bt, parent) =>
            (
              @types.Instruction::Block(
                bt,
                ReadOnlyArray::from_array(instructions),
              ),
              parent,
            )
          Loop(bt, parent) =>
            (Loop(bt, ReadOnlyArray::from_array(instructions)), parent)
          IfThen(bt, parent) =>
            (If(bt, ReadOnlyArray::from_array(instructions), []), parent)
          IfElse(bt, then_body, parent) =>
            (
              If(
                bt,
                ReadOnlyArray::from_array(then_body),
                ReadOnlyArray::from_array(instructions),
              ),
              parent,
            )
          TryTable(bt, handlers, parent) =>
            (
              TryTable(
                bt,
                ReadOnlyArray::from_array(handlers),
                ReadOnlyArray::from_array(instructions),
              ),
              parent,
            )
        }
        instructions = parent
        instructions.push(instruction)
      }
      opcode => instructions.push(self.read_instruction(opcode))
    }
  }
  instructions
}

///|
fn Parser::read_catch_handlers(
  self : Parser,
) -> Array[@types.CatchHandler] raise ParserError {
  let handler_count = self.read_u32()
  let handlers : Array[@types.CatchHandler] = []
  for _ in 0..<handler_count {
    let catch_kind = self.read_byte()
    let handler = match catch_kind {
      0x00 => {
        // catch: tag_idx, label_idx
        let tag_idx = self.read_u32()
        let label_idx = self.read_u32()
        @types.CatchHandler::Catch(tag_idx, label_idx)
      }
      0x01 => {
        // catch_ref: tag_idx, label_idx
        let tag_idx = self.read_u32()
        let label_idx = self.read_u32()
        CatchRef(tag_idx, label_idx)
      }
      0x02 => {
        // catch_all: label_idx
        let label_idx = self.read_u32()
        CatchAll(label_idx)
      }
      0x03 => {
        // catch_all_ref: label_idx
        let label_idx = self.read_u32()
        CatchAllRef(label_idx)
      }
      _ => raise ParseError("invalid catch handler kind: \{catch_kind}")
    }
    handlers.push(handler)
  }
  handlers
}

///|
fn Parser::read_instruction(
  self : Parser,
  opcode : Int32,
) -> @types.Instruction raise ParserError {
  match opcode {
    // Control instructions
    0x00 => Unreachable
    0x01 => Nop
    // Exception handling instructions
    0x08 => Throw(self.read_u32()) // throw tag_idx
    0x0A => ThrowRef // throw_ref
    0x0C => Br(self.read_u32())
    0x0D => BrIf(self.read_u32())
    0x0E => {
      let labels = self.read_vec(() => self.read_u32())
      let default = self.read_u32()
      BrTable(ReadOnlyArray::from_array(labels), default)
    }
    0x0F => Return
    0x10 => Call(self.read_u32())
    0x11 => {
      let type_idx = self.read_u32()
      let table_idx = self.read_u32()
      CallIndirect(type_idx, table_idx)
    }
    // Tail-call proposal
    0x12 => ReturnCall(self.read_u32())
    0x13 => {
      let type_idx = self.read_u32()
      let table_idx = self.read_u32()
      ReturnCallIndirect(type_idx, table_idx)
    }
    // WasmGC typed call_ref/return_call_ref
    0x14 => CallRef(self.read_u32())
    0x15 => ReturnCallRef(self.read_u32())
    // Parametric instructions
    0x1A => Drop
    0x1B => Select
    // Variable instructions
    0x20 => LocalGet(self.read_u32())
    0x21 => LocalSet(self.read_u32())
    0x22 => LocalTee(self.read_u32())
    0x23 => GlobalGet(self.read_u32())
    0x24 => GlobalSet(self.read_u32())
    // Table instructions
    0x25 => TableGet(self.read_u32())
    0x26 => TableSet(self.read_u32())
    // Memory instructions (with alignment validation)
    0x28 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I32Load(memidx, align, offset)
    }
    0x29 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I64Load(memidx, align, offset)
    }
    0x2A => {
      let { memidx, align, offset, } = self.read_memarg_val()
      F32Load(memidx, align, offset)
    }
    0x2B => {
      let { memidx, align, offset, } = self.read_memarg_val()
      F64Load(memidx, align, offset)
    }
    0x2C => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I32Load8S(memidx, align, offset)
    }
    0x2D => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I32Load8U(memidx, align, offset)
    }
    0x2E => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I32Load16S(memidx, align, offset)
    }
    0x2F => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I32Load16U(memidx, align, offset)
    }
    0x30 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I64Load8S(memidx, align, offset)
    }
    0x31 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I64Load8U(memidx, align, offset)
    }
    0x32 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I64Load16S(memidx, align, offset)
    }
    0x33 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I64Load16U(memidx, align, offset)
    }
    0x34 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I64Load32S(memidx, align, offset)
    }
    0x35 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I64Load32U(memidx, align, offset)
    }
    // Memory store instructions (with alignment validation)
    0x36 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I32Store(memidx, align, offset)
    }
    0x37 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I64Store(memidx, align, offset)
    }
    0x38 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      F32Store(memidx, align, offset)
    }
    0x39 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      F64Store(memidx, align, offset)
    }
    0x3A => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I32Store8(memidx, align, offset)
    }
    0x3B => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I32Store16(memidx, align, offset)
    }
    0x3C => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I64Store8(memidx, align, offset)
    }
    0x3D => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I64Store16(memidx, align, offset)
    }
    0x3E => {
      let { memidx, align, offset, } = self.read_memarg_val()
      I64Store32(memidx, align, offset)
    }
    0x3F => {
      let memidx = self.read_leb128_u32() // memory index (0 for single-memory)
      MemorySize(memidx)
    }
    0x40 => {
      let memidx = self.read_leb128_u32() // memory index (0 for single-memory)
      MemoryGrow(memidx)
    }
    // Numeric constant instructions
    0x41 => I32Const(self.read_i32())
    0x42 => I64Const(self.read_i64())
    0x43 => F32Const(self.read_f32())
    0x44 => F64Const(self.read_f64())
    // i32 comparison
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
    // i64 comparison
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
    // f32 comparison
    0x5B => F32Eq
    0x5C => F32Ne
    0x5D => F32Lt
    0x5E => F32Gt
    0x5F => F32Le
    0x60 => F32Ge
    // f64 comparison
    0x61 => F64Eq
    0x62 => F64Ne
    0x63 => F64Lt
    0x64 => F64Gt
    0x65 => F64Le
    0x66 => F64Ge
    // i32 operations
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
    // i64 operations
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
    // f32 operations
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
    // f64 operations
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
    // Conversion operations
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
    // Sign-extension operators
    0xC0 => I32Extend8S
    0xC1 => I32Extend16S
    0xC2 => I64Extend8S
    0xC3 => I64Extend16S
    0xC4 => I64Extend32S
    // Reference type instructions
    0xD0 => {
      // ref.null: heaptype immediate (signed LEB)
      let heap_type = self.read_heap_type()
      if heap_type < 0 {
        let nullable_ref_ty = match heap_type {
          -16 => @types.ValueType::FuncRef
          -17 => ExternRef
          -18 => AnyRef
          -19 => RefNullEq
          -20 => RefNullI31
          -21 => StructRef
          -22 => ArrayRef
          -23 => ExnRef
          -15 => NullRef
          -14 => NullExternRef
          -13 => NullFuncRef
          -12 => NullExnRef
          -24 => ContRef
          -11 => NullContRef
          _ => raise ParseError("invalid heap type")
        }
        RefNull(nullable_ref_ty)
      } else {
        if heap_type >= self.types.length() {
          raise ParseError("invalid heap type")
        }
        let nullable_ref_ty = match self.types[heap_type].composite {
          Func(_) => @types.ValueType::RefNullFuncTyped(heap_type)
          Struct(_) => RefNullStruct(heap_type)
          Array(_) => RefNullArray(heap_type)
          Cont(_) => RefNullContTyped(heap_type)
        }
        RefNull(nullable_ref_ty)
      }
    }
    0xD1 => RefIsNull
    0xD2 => {
      // ref.func: read function index
      let func_idx = self.read_u32()
      RefFunc(func_idx)
    }
    0xD3 => RefEqInstr
    0xD4 => RefAsNonNull
    0xD5 => BrOnNull(self.read_u32())
    0xD6 => BrOnNonNull(self.read_u32())
    0xE0 => ContNew(self.read_u32())
    0xE1 => ContBind(self.read_u32(), self.read_u32())
    0xE2 => Suspend(self.read_u32())
    0xE3 =>
      Resume(
        self.read_u32(),
        ReadOnlyArray::from_array(self.read_resume_handlers()),
      )
    0xE4 =>
      ResumeThrow(
        self.read_u32(),
        self.read_u32(),
        ReadOnlyArray::from_array(self.read_resume_handlers()),
      )
    0xE5 =>
      ResumeThrowRef(
        self.read_u32(),
        ReadOnlyArray::from_array(self.read_resume_handlers()),
      )
    0xE6 => Switch(self.read_u32(), self.read_u32())
    // Saturating truncation instructions (0xFC prefix)
    0xFC => {
      let subopcode = self.read_u32()
      match subopcode {
        0 => I32TruncSatF32S
        1 => I32TruncSatF32U
        2 => I32TruncSatF64S
        3 => I32TruncSatF64U
        4 => I64TruncSatF32S
        5 => I64TruncSatF32U
        6 => I64TruncSatF64S
        7 => I64TruncSatF64U
        // Bulk memory operations
        8 => {
          // memory.init: data_idx, memory_idx
          // Requires data count section to be present
          if !self.has_data_count {
            raise DataCountRequired
          }
          let data_idx = self.read_u32()
          let memidx = self.read_leb128_u32()
          MemoryInit(memidx, data_idx)
        }
        9 => {
          // data.drop: data_idx
          // Requires data count section to be present
          if !self.has_data_count {
            raise DataCountRequired
          }
          let data_idx = self.read_u32()
          DataDrop(data_idx)
        }
        10 => {
          // memory.copy: dest_mem, src_mem
          let dst = self.read_leb128_u32()
          let src = self.read_leb128_u32()
          MemoryCopy(dst, src)
        }
        11 => {
          // memory.fill: memory_idx
          let memidx = self.read_leb128_u32()
          MemoryFill(memidx)
        }
        12 => {
          // table.init: elem_idx, table_idx
          let elem_idx = self.read_u32()
          let table_idx = self.read_u32()
          TableInit(table_idx, elem_idx)
        }
        13 => {
          // elem.drop: elem_idx
          let elem_idx = self.read_u32()
          ElemDrop(elem_idx)
        }
        14 => {
          // table.copy: dest_table_idx, src_table_idx
          let dest_idx = self.read_u32()
          let src_idx = self.read_u32()
          TableCopy(dest_idx, src_idx)
        }
        15 => {
          // table.grow: table_idx
          let table_idx = self.read_u32()
          TableGrow(table_idx)
        }
        16 => {
          // table.size: table_idx
          let table_idx = self.read_u32()
          TableSize(table_idx)
        }
        17 => {
          // table.fill: table_idx
          let table_idx = self.read_u32()
          TableFill(table_idx)
        }
        19 => I64Add128
        20 => I64Sub128
        21 => I64MulWideS
        22 => I64MulWideU
        _ => raise UnknownOpcode(0xFC00 + subopcode)
      }
    }
    // GC instructions (0xFB prefix)
    0xFB => {
      let subopcode = self.read_u32()
      self.parse_gc_instruction(subopcode)
    }
    // SIMD instructions (0xFD prefix)
    0xFD => {
      let subopcode = self.read_u32()
      self.parse_simd_instruction(subopcode)
    }
    // Atomics instructions (0xFE prefix)
    0xFE => {
      let subopcode = self.read_u32()
      if subopcode == 3 {
        // atomic.fence has a reserved 0x00 byte
        let reserved = self.read_byte()
        if reserved != 0x00 {
          raise ParseError("malformed atomic.fence")
        }
        Atomic(subopcode, 0, 0, 0L)
      } else {
        let { memidx, align, offset, } = self.read_memarg_val()
        Atomic(subopcode, memidx, align, offset)
      }
    }
    _ => raise UnknownOpcode(opcode)
  }
}

///|
/// Parse GC instruction given the subopcode after 0xFB prefix
fn Parser::parse_gc_instruction(
  self : Parser,
  subopcode : Int32,
) -> @types.Instruction raise ParserError {
  match subopcode {
    0 => StructNew(self.read_u32())
    1 => StructNewDefault(self.read_u32())
    2 => {
      let type_idx = self.read_u32()
      let field_idx = self.read_u32()
      StructGet(type_idx, field_idx)
    }
    3 => {
      let type_idx = self.read_u32()
      let field_idx = self.read_u32()
      StructGetS(type_idx, field_idx)
    }
    4 => {
      let type_idx = self.read_u32()
      let field_idx = self.read_u32()
      StructGetU(type_idx, field_idx)
    }
    5 => {
      let type_idx = self.read_u32()
      let field_idx = self.read_u32()
      StructSet(type_idx, field_idx)
    }
    6 => ArrayNew(self.read_u32())
    7 => ArrayNewDefault(self.read_u32())
    8 => {
      let type_idx = self.read_u32()
      let len = self.read_u32()
      ArrayNewFixed(type_idx, len)
    }
    9 => {
      let type_idx = self.read_u32()
      let data_idx = self.read_u32()
      ArrayNewData(type_idx, data_idx)
    }
    10 => {
      let type_idx = self.read_u32()
      let elem_idx = self.read_u32()
      ArrayNewElem(type_idx, elem_idx)
    }
    11 => ArrayGet(self.read_u32())
    12 => ArrayGetS(self.read_u32())
    13 => ArrayGetU(self.read_u32())
    14 => ArraySet(self.read_u32())
    15 => ArrayLen
    16 => ArrayFill(self.read_u32())
    17 => {
      let dst = self.read_u32()
      let src = self.read_u32()
      ArrayCopy(dst, src)
    }
    18 => {
      let type_idx = self.read_u32()
      let data_idx = self.read_u32()
      ArrayInitData(type_idx, data_idx)
    }
    19 => {
      let type_idx = self.read_u32()
      let elem_idx = self.read_u32()
      ArrayInitElem(type_idx, elem_idx)
    }
    20 =>
      RefTest(
        self.resolve_heap_type_as_ref_value_type(self.read_heap_type(), false),
      )
    21 =>
      RefTestNull(
        self.resolve_heap_type_as_ref_value_type(self.read_heap_type(), true),
      )
    22 =>
      RefCast(
        self.resolve_heap_type_as_ref_value_type(self.read_heap_type(), false),
      )
    23 =>
      RefCastNull(
        self.resolve_heap_type_as_ref_value_type(self.read_heap_type(), true),
      )
    24 => {
      let label = self.read_u32()
      let from_t = self.read_value_type()
      let to_t = self.read_value_type()
      BrOnCast(label, from_t, to_t)
    }
    25 => {
      let label = self.read_u32()
      let from_t = self.read_value_type()
      let to_t = self.read_value_type()
      BrOnCastFail(label, from_t, to_t)
    }
    26 => AnyConvertExtern
    27 => ExternConvertAny
    28 => RefI31
    29 => I31GetS
    30 => I31GetU
    _ => raise UnknownOpcode(0xFB00 + subopcode)
  }
}

///|
let simd_by_opcode : FixedArray[@types.Instruction?] = {
  let instructions = @types.simd_plain_opcodes()
  let table = FixedArray::make(
    instructions[instructions.length() - 1].0 + 1,
    None,
  )
  for (opcode, instruction) in instructions {
    table[opcode] = Some(instruction)
  }
  table
}

///|
/// Decode immediates in their wire order. Instructions without immediates
/// use the same subopcode table as the binary writer.
fn Parser::parse_simd_instruction(
  self : Parser,
  subopcode : Int32,
) -> @types.Instruction raise ParserError {
  match subopcode {
    12 => V128Const(self.read_bytes(16))
    13 => {
      let lanes : FixedArray[Int32] = FixedArray::make(16, 0)
      for i in 0..<16 {
        lanes[i] = self.read_byte()
      }
      I8x16Shuffle(ReadOnlyArray::from_array(lanes))
    }
    0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 92 | 93 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      match subopcode {
        0 => V128Load(memidx, align, offset)
        1 => V128Load8x8S(memidx, align, offset)
        2 => V128Load8x8U(memidx, align, offset)
        3 => V128Load16x4S(memidx, align, offset)
        4 => V128Load16x4U(memidx, align, offset)
        5 => V128Load32x2S(memidx, align, offset)
        6 => V128Load32x2U(memidx, align, offset)
        7 => V128Load8Splat(memidx, align, offset)
        8 => V128Load16Splat(memidx, align, offset)
        9 => V128Load32Splat(memidx, align, offset)
        10 => V128Load64Splat(memidx, align, offset)
        11 => V128Store(memidx, align, offset)
        92 => V128Load32Zero(memidx, align, offset)
        93 => V128Load64Zero(memidx, align, offset)
        _ => abort("SIMD opcode group disagrees with immediate format")
      }
    }
    84 | 85 | 86 | 87 | 88 | 89 | 90 | 91 => {
      let { memidx, align, offset, } = self.read_memarg_val()
      let lane = self.read_byte()
      match subopcode {
        84 => V128Load8Lane(memidx, align, offset, lane)
        85 => V128Load16Lane(memidx, align, offset, lane)
        86 => V128Load32Lane(memidx, align, offset, lane)
        87 => V128Load64Lane(memidx, align, offset, lane)
        88 => V128Store8Lane(memidx, align, offset, lane)
        89 => V128Store16Lane(memidx, align, offset, lane)
        90 => V128Store32Lane(memidx, align, offset, lane)
        91 => V128Store64Lane(memidx, align, offset, lane)
        _ => abort("SIMD opcode group disagrees with immediate format")
      }
    }
    21 | 22 | 23 | 24 | 25 | 26 | 27 | 28 | 29 | 30 | 31 | 32 | 33 | 34 => {
      let lane = self.read_byte()
      match subopcode {
        21 => I8x16ExtractLaneS(lane)
        22 => I8x16ExtractLaneU(lane)
        23 => I8x16ReplaceLane(lane)
        24 => I16x8ExtractLaneS(lane)
        25 => I16x8ExtractLaneU(lane)
        26 => I16x8ReplaceLane(lane)
        27 => I32x4ExtractLane(lane)
        28 => I32x4ReplaceLane(lane)
        29 => I64x2ExtractLane(lane)
        30 => I64x2ReplaceLane(lane)
        31 => F32x4ExtractLane(lane)
        32 => F32x4ReplaceLane(lane)
        33 => F64x2ExtractLane(lane)
        34 => F64x2ReplaceLane(lane)
        _ => abort("SIMD opcode group disagrees with immediate format")
      }
    }
    _ =>
      if simd_by_opcode.get(subopcode) is Some(Some(instruction)) {
        instruction
      } else {
        raise UnknownOpcode(0xFD00 + subopcode)
      }
  }
}
