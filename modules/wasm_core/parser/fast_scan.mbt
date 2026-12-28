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
/// Unboxed streaming leaf instruction representation that avoids heap
/// allocation (`@types.Instruction`) on hot WebAssembly bytecodes while
/// delegating rare/complex instructions through `Fallback`.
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
  match self.peek_byte() {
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
    0x00 | 0x01 | 0x0F | 0x1A | 0x1B | 0xD1 | 0xD3 | 0xD4 =>
      Simple(opcode, 0, 0)
    0x0C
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
        0 | 1 | 6 | 7 | 11 | 12 | 13 | 14 =>
          Simple(0xFB00 + subop, self.read_u32(), 0)
        2 | 3 | 4 | 5 | 8 => {
          let a = self.read_u32()
          let b = self.read_u32()
          Simple(0xFB00 + subop, a, b)
        }
        15 | 26 | 27 | 28 | 29 | 30 => Simple(0xFB00 + subop, 0, 0)
        20 | 21 | 22 | 23 =>
          RefOp(
            0xFB00 + subop,
            self.resolve_heap_type_as_ref_value_type(
              self.read_heap_type(),
              (subop & 1) != 0,
            ),
          )
        _ => Fallback(self.parse_gc_instruction(subop))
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
/// Decode and format a single leaf instruction at raw module byte offset `pos`
/// on cold diagnostic paths without maintaining a duplicate opcode-to-AST table.
pub fn ModuleSkeleton::format_instruction_at(
  self : ModuleSkeleton,
  pos : Int32,
) -> String {
  if pos < 0 || pos >= self.bytes.length() {
    return ""
  }
  let parser : Parser = {
    data: self.bytes,
    pos,
    instruction_sources: None,
    has_data_count: self.has_data_count,
    types: self.types_snapshot,
    remaining_work: UNBOUNDED_PARSE_WORK,
    max_depth: self.max_depth,
    admit_work: None,
  }
  let instr = try {
    let opcode = parser.read_byte()
    parser.read_instruction(opcode)
  } catch {
    _ => return ""
  }
  instr.to_string()
}

///|
/// Stream all Section-10 function bodies using `#valtype` unboxed leaf
/// instructions (`ScannedFastLeaf`), enforcing `ParseLimits` and `admit_work`.
/// `format_last_leaf` decodes the current leaf instruction from backing bytes
/// only when a cold contextual validation diagnostic actually fires.
pub fn ModuleSkeleton::scan_all_function_bodies_fast(
  self : ModuleSkeleton,
  on_body : (
    Int32,
    ArrayView[@types.ValueType],
    (
      (ScannedFastControlOp) -> Unit raise Error,
      (ScannedFastLeaf) -> Unit raise Error,
    ) -> Unit raise Error,
    () -> String,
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
  let mut last_step_pos = 0
  let format_last_leaf = fn() { self.format_instruction_at(last_step_pos) }
  for i in 0..<count {
    let body_start = self.code_ranges[2 * i]
    let body_len = self.code_ranges[2 * i + 1]
    let body_end = body_start + body_len
    parser.pos = body_start
    locals.clear()
    parser.read_function_locals(locals)
    if_mask.clear()
    let mut expr_finished = false
    on_body(
      i,
      locals[:],
      fn(on_control, on_leaf) raise Error {
        if_mask.clear()
        for ;; {
          last_step_pos = parser.pos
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
      },
      format_last_leaf,
    ) catch {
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
