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
/// operand object. Only i32.const interprets bit 6 as a sign bit.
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
#inline
fn Parser::read_flat_step(
  self : Parser,
  if_mask : Array[Bool],
  body_end : Int32,
  charge_work : Bool,
) -> ScannedStep raise ParserError {
  if !charge_work && self.pos + 1 < body_end {
    let opcode = self.data[self.pos].to_int()
    if (opcode >= 0x20 && opcode <= 0x22) || opcode == 0x41 {
      let imm = self.data[self.pos + 1].to_int()
      if imm < 128 {
        self.pos += 2
        return Leaf(
          match opcode {
            0x20 => short_get[imm]
            0x21 => short_set[imm]
            0x22 => short_tee[imm]
            _ => short_const[imm]
          },
        )
      }
    }
  }
  self.read_scanned_step(if_mask)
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
  // A large immediate or branch table need not imply a large instruction count.
  let capacity = (len / 2).min(4096)
  let ops : Array[@types.Instruction] = Array(capacity~)
  let sites : Array[FlatSite] = Array(capacity~)
  let parents : Array[Int32] = []
  let if_mask = []
  while true {
    let byte_offset = p.pos
    let i = ops.length()
    let op : @types.Instruction = match
      p.read_flat_step(if_mask, body_end, charge_work) {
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
