///|
fn format_assembly(
  code : Array[Byte],
  instructions : Array[(Int32, String)],
) -> String {
  let out = StringBuilder()
  for i, instruction in instructions {
    let (pc, op) = instruction
    let end = if i + 1 < instructions.length() {
      instructions[i + 1].0
    } else {
      code.length()
    }
    let bytes = code[pc:end].map(b => @types.to_hex_byte(b.to_int())).join(" ")
    out.write_string(
      "\{pc.to_string(radix=16).pad_start(4,'0')}  \{bytes.pad_end(23,' ')}  \{op}\n",
    )
  }
  out.to_string()
}
