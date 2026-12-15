///|
/// One instruction stream per entered control arm. Keeping the source index
/// as the PC lets a cooperative yield split a fused operation exactly.
#derive(Debug)
pub struct InterpreterCode {
  source : ReadOnlyArray[@types.Instruction]
  priv mut decoded : ReadOnlyArray[InterpreterOp]?
}

///|
#derive(Debug)
pub enum InterpreterOp {
  Scalar
  Literal(@types.Value)
  ReadSlot(Int32)
  WriteSlot(Int32, Bool)
  Branch(Int32, Bool)
  Numeric32
  Numeric64
  BlockBody(InterpreterCode)
  IfBody(InterpreterCode, InterpreterCode)
  I32Chain(Int32, ReadOnlyArray[I32Step], Int32, Bool)
}

///|
#valtype
#derive(Debug)
pub struct I32Step {
  op : I32Op
  is_local : Bool
  operand : Int32
}

///|
#derive(Debug)
pub enum I32Op {
  Add
  Sub
  Mul
  And
  Or
  Xor
  Shl
  ShrS
  ShrU
}

///|
fn interpreter_body(
  source : ReadOnlyArray[@types.Instruction],
) -> InterpreterCode {
  { source, decoded: None, }
}

///|
/// Cache on the allocation rather than its reusable Store address.
pub fn Store::interpreter_code(
  self : Store,
  address : Int32,
) -> InterpreterCode raise RuntimeError {
  self.ensure_open()
  guard self.funcs.get(address) is Some(function) else {
    raise UndefinedElement
  }
  if function.code is Some(code) {
    return code
  }
  guard function.callable is WasmFunc(body) else { raise TypeMismatch }
  let code = interpreter_body(body.body)
  function.code = Some(code)
  code
}

///|
fn i32_step(
  instruction : @types.Instruction,
  operand : @types.Instruction,
) -> I32Step? {
  let op : I32Op = match instruction {
    I32Add => Add
    I32Sub => Sub
    I32Mul => Mul
    I32And => And
    I32Or => Or
    I32Xor => Xor
    I32Shl => Shl
    I32ShrS => ShrS
    I32ShrU => ShrU
    _ => return None
  }
  match operand {
    LocalGet(i) => Some({ op, is_local: true, operand: i, })
    I32Const(n) => Some({ op, is_local: false, operand: n, })
    _ => None
  }
}

///|
/// Only fuse non-trapping expressions with a two-slot peak and a single
/// optional write at the end. An intervening write always ends the chain.
pub fn InterpreterCode::decode(
  self : InterpreterCode,
) -> ReadOnlyArray[InterpreterOp] {
  if self.decoded is Some(ops) {
    return ops
  }
  let src = self.source
  let ops : Array[InterpreterOp] = Array::make(src.length(), Scalar)
  for pc = 0; pc < src.length(); {
    match src[pc] {
      Block(_, body) | Loop(_, body) | TryTable(_, _, body) =>
        ops[pc] = BlockBody(interpreter_body(body))
      If(_, yes, no) =>
        ops[pc] = IfBody(interpreter_body(yes), interpreter_body(no))
      I32Const(n) => ops[pc] = Literal(I32(n))
      I64Const(n) => ops[pc] = Literal(I64(n))
      F32Const(n) => ops[pc] = Literal(F32(n))
      F64Const(n) => ops[pc] = Literal(F64(n))
      LocalSet(i) => ops[pc] = WriteSlot(i, false)
      LocalTee(i) => ops[pc] = WriteSlot(i, true)
      Br(depth) => ops[pc] = Branch(depth, false)
      BrIf(depth) => ops[pc] = Branch(depth, true)
      I32Add
      | I32Sub
      | I32Mul
      | I32And
      | I32Or
      | I32Xor
      | I32Shl
      | I32ShrS
      | I32ShrU
      | I32Rotl
      | I32Rotr
      | I32Eqz
      | I32Eq
      | I32Ne => ops[pc] = Numeric32
      I64Add
      | I64Sub
      | I64Mul
      | I64And
      | I64Or
      | I64Xor
      | I64Shl
      | I64ShrS
      | I64ShrU
      | I64Rotl
      | I64Rotr => ops[pc] = Numeric64
      LocalGet(first) => {
        let mut end = pc + 1
        guard end + 1 < src.length() &&
          i32_step(src[end + 1], src[end]) is Some(first_step) else {
          ops[pc] = ReadSlot(first)
          continue end
        }
        let steps = [first_step]
        end += 2
        while end + 1 < src.length() {
          guard i32_step(src[end + 1], src[end]) is Some(step) else { break }
          steps.push(step)
          end += 2
        }
        let (dest, keep) = if end < src.length() {
          match src[end] {
            LocalSet(i) => (i, false)
            LocalTee(i) => (i, true)
            _ => (-1, true)
          }
        } else {
          (-1, true)
        }
        ops[pc] = I32Chain(first, ReadOnlyArray::from_array(steps), dest, keep)
        continue end + (if dest >= 0 { 1 } else { 0 })
      }
      _ => ()
    }
    continue pc + 1
  }
  let result = ReadOnlyArray::from_array(ops)
  self.decoded = Some(result)
  result
}

///|
/// Preserve both logical operand limits even when values stay in registers.
pub fn Stack::can_stage_pair(self : Stack) -> Bool {
  guard self.limit - self.reserved - self.sp >= 2 else { return false }
  match self.byte_limit {
    None => true
    Some(limit) => limit - self.accounted_bytes >= 64L
  }
}
