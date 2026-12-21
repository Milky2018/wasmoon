///|
/// The private entry receives locals, the operand prefix and the explicit
/// loop arguments. Its only successor is the target loop's normal header.
priv struct OsrEntry {
  ordinal : Int32
  mut region : Int32
  block : Block
  args : Array[Value]
}

///|
fn Translator::enter_osr(
  self : Translator,
  entry : OsrEntry,
  header : Block,
  arity : Int32,
  carried : CarriedParams,
) -> Unit {
  self.builder.switch_to_block(entry.block)
  let first = entry.args.length() - arity
  let prefix = first - self.value_stack.length()
  let args = entry.args[first:].to_owned()
  for idx in carried.locals {
    args.push(entry.args[idx])
  }
  for slot in 0..<carried.prefix {
    let raw = entry.args[prefix + slot]
    let ty = self.value_stack[slot].ty
    args.push(if ty is V128 { raw } else { self.i64_bits_to_local(raw, ty) })
  }
  self.builder.jump(header, args)
}
