///|
/// A function in instruction preorder. Structured instructions contain only
/// their headers. Their children occupy contiguous ranges in the same buffer.
pub struct FlatBody {
  locals : ReadOnlyArray[@types.ValueType]
  priv ops : Array[@types.Instruction]
  priv sites : Array[FlatSite]
}

///|
#valtype
priv struct FlatSite {
  byte_offset : Int32
  split : Int32
  end : Int32
}

///|
pub fn FlatBody::instructions(self : FlatBody) -> ArrayView[@types.Instruction] {
  self.ops[:]
}

///|
pub fn FlatBody::byte_offset(self : FlatBody, index : Int32) -> Int32 {
  self.sites[index].byte_offset
}

///|
/// End of the first arm and end of the entire subtree, both exclusive.
pub fn FlatBody::bounds(self : FlatBody, index : Int32) -> (Int32, Int32) {
  let s = self.sites[index]
  (s.split, s.end)
}

///|
/// Immutable instructions with a single-byte LEB immediate can share their
/// operand object. Both constant opcodes interpret bit 6 as a sign bit.
let short_get : FixedArray[@types.Instruction] = FixedArray::makei(128, i => {
  LocalGet(i)
})

///|
let short_set : FixedArray[@types.Instruction] = FixedArray::makei(128, i => {
  LocalSet(i)
})

///|
let short_tee : FixedArray[@types.Instruction] = FixedArray::makei(128, i => {
  LocalTee(i)
})

///|
let short_const : FixedArray[@types.Instruction] = FixedArray::makei(128, i => {
  I32Const(if i < 64 { i } else { i - 128 })
})

///|
let short_const64 : FixedArray[@types.Instruction] = FixedArray::makei(128, i => {
  I64Const((if i < 64 { i } else { i - 128 }).to_int64())
})

///|
let short_call : FixedArray[@types.Instruction] = FixedArray::makei(128, i => {
  Call(i)
})

///|
let shallow_br : FixedArray[@types.Instruction] = FixedArray::makei(16, i => {
  Br(i)
})

///|
let shallow_br_if : FixedArray[@types.Instruction] = FixedArray::makei(16, i => {
  BrIf(i)
})

///|
let zero_offset_mem : FixedArray[FixedArray[@types.Instruction]] = FixedArray::makei(
  4,
  a => {
    [
      I32Load(0, a, 0L),
      I64Load(0, a, 0L),
      I32Load8U(0, a, 0L),
      I32Store(0, a, 0L),
      I64Store(0, a, 0L),
      I32Store8(0, a, 0L),
    ]
  },
)

///|
#inline
fn Parser::read_flat_leaf(
  self : Parser,
  opcode : Int32,
  body_end : Int32,
) -> @types.Instruction raise ParserError {
  self.pos += 1
  if (opcode <= 0x22 || opcode == 0x41 || opcode == 0x42) && self.pos < body_end {
    let imm = self.data[self.pos].to_int()
    if imm < 128 && (opcode >= 0x10 || imm < 16) {
      self.pos += 1
      return match opcode {
        0x0C => shallow_br[imm]
        0x0D => shallow_br_if[imm]
        0x10 => short_call[imm]
        0x20 => short_get[imm]
        0x21 => short_set[imm]
        0x22 => short_tee[imm]
        0x41 => short_const[imm]
        _ => short_const64[imm]
      }
    }
  } else if opcode >= 0x28 &&
    opcode <= 0x3A &&
    body_end - self.pos >= 2 &&
    self.data[self.pos + 1] == 0 {
    // A plain one-byte alignment excludes padded flags and explicit memories.
    let align = self.data[self.pos].to_int()
    if align < 4 {
      let kind = match opcode {
        0x28 => 0
        0x29 => 1
        0x2D => 2
        0x36 => 3
        0x37 => 4
        0x3A => 5
        _ => return self.read_instruction(opcode)
      }
      self.pos += 2
      return zero_offset_mem[align][kind]
    }
  }
  self.read_instruction(opcode)
}

///|
/// Decode one local function without building nested instruction arrays.
/// Only disable charging when revisiting a previously validated body.
pub fn ModuleSkeleton::decode_flat_function_body(
  self : ModuleSkeleton,
  index : Int32,
  charge_work~ : Bool = true,
) -> FlatBody raise ParserError {
  let p = self.body_parser(index, charge_work)
  defer (if charge_work { self.remaining_work.val = p.remaining_work })
  let len = self.code_ranges[2 * index + 1]
  let body_end = p.pos + len
  let locals = []
  p.read_function_locals(locals)
  // Allow for single-byte operators mixed with two-byte locals. Cap the
  // estimate since a single large immediate can dominate the body size.
  let capacity = (len - len / 3).min(8192)
  let ops : Array[@types.Instruction] = Array(capacity~)
  let sites : Array[FlatSite] = Array(capacity~)
  let parents : Array[Int32] = []
  let if_mask = []
  while true {
    let byte_offset = p.pos
    let i = ops.length()
    // All structured opcodes and delimiters are below local.get (0x20).
    // On validated bodies, append leaves without a scan event.
    if !charge_work && byte_offset < body_end {
      let opcode = p.data[byte_offset].to_int()
      if opcode >= 0x20 || opcode == 0x0C || opcode == 0x0D || opcode == 0x10 {
        ops.push(p.read_flat_leaf(opcode, body_end))
        sites.push({ byte_offset, split: i + 1, end: i + 1, })
        continue
      }
    }
    let op : @types.Instruction = match p.read_scanned_step(if_mask) {
      EndExpr => break
      Leaf(op) => {
        ops.push(op)
        sites.push({ byte_offset, split: i + 1, end: i + 1, })
        continue
      }
      Control(control) =>
        match control {
          Block(t) => Block(t, [])
          Loop(t) => Loop(t, [])
          If(t) => If(t, [], [])
          TryTable(t, handlers) =>
            TryTable(t, ReadOnlyArray::from_array(handlers), [])
          Else => {
            let parent = parents[parents.length() - 1]
            sites[parent] = { ..sites[parent], split: i, }
            continue
          }
          End => {
            let parent = parents.pop().unwrap()
            let site = sites[parent]
            sites[parent] = {
              ..site,
              split: if site.split < 0 {
                i
              } else {
                site.split
              },
              end: i,
            }
            continue
          }
        }
    }
    parents.push(i)
    ops.push(op)
    sites.push({ byte_offset, split: -1, end: i + 1, })
  }
  guard p.pos == body_end else { raise SectionSizeMismatch }
  { locals: ReadOnlyArray::from_array(locals), ops, sites, }
}
