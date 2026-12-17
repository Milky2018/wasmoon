///|
/// Original module-byte position of one decoded instruction. Entries are in
/// preorder; subtree_end is the exclusive entry index after nested bodies.
/// Positions are independent of semantic AST equality and encoding choices.
#derive(Debug, Eq)
#valtype
pub(all) struct InstructionSource {
  byte_offset : Int32
  subtree_end : Int32
}

///|
pub extend InstructionSource with Debug::{to_repr}

///|
pub extend InstructionSource with Eq::{equal, not_equal}

///|
priv enum SourceWork {
  Visit(ArrayView[Instruction])
  End(Int32)
}

///|
/// Check that a position table describes this exact instruction-tree shape.
/// Malformed or stale tables must not shift locations onto unrelated code.
pub fn validate_instruction_sources(
  body : ArrayView[Instruction],
  sources : ArrayView[InstructionSource],
) -> Bool {
  // Scan straight-line instructions in place. Only nested bodies need a
  // continuation and a deferred subtree boundary check.
  let pending : Array[SourceWork] = [Visit(body)]
  let mut cursor = 0
  let mut previous_offset = -1
  while pending.pop() is Some(work) {
    match work {
      End(expected) => if cursor != expected { return false }
      Visit(instructions) =>
        for i, instruction in instructions {
          guard cursor < sources.length() else { return false }
          let source = sources[cursor]
          guard source.byte_offset > previous_offset &&
            source.subtree_end > cursor &&
            source.subtree_end <= sources.length() else {
            return false
          }
          previous_offset = source.byte_offset
          cursor += 1
          let nested = match instruction {
            Block(_, body) | Loop(_, body) | TryTable(_, _, body) => body
            If(_, then_body, _) => then_body
            _ => {
              if cursor != source.subtree_end {
                return false
              }
              continue
            }
          }
          if i + 1 < instructions.length() {
            pending.push(Visit(instructions[i + 1:]))
          }
          pending.push(End(source.subtree_end))
          if instruction is If(_, _, else_body) {
            pending.push(Visit(else_body))
          }
          pending.push(Visit(nested))
          break
        }
    }
  }
  cursor == sources.length()
}
