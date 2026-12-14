///|
/// LLVM accepts an object file as input. Give each unlinked body a separate
/// executable section at address zero so displayed branch targets are local
/// and decoding never crosses a function boundary. No relocations are applied.
fn disassembly_object(
  bodies : ArrayView[(Int32, Array[Byte])],
  arm : Bool,
) -> Bytes {
  let elf = @buffer.Buffer()
  let names = @buffer.Buffer()
  names.write_bytesview(b"\x00.shstrtab\x00")
  let offsets = []
  for body in bodies {
    offsets.push(names.length())
    names.write_string_utf8(".text.\{body.0}\u0000")
  }
  // ELF64, little-endian, relocatable. The section table follows the header.
  elf.write_bytesview(
    b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00",
  )
  elf.write_uint16_le((1).to_uint16())
  elf.write_uint16_le((if arm { 183 } else { 62 }).to_uint16())
  elf.write_int_le(1)
  elf.write_int64_le(0L)
  elf.write_int64_le(0L)
  elf.write_int64_le(64L)
  elf.write_int_le(0)
  for field in [64, 0, 0, 64, bodies.length() + 2, 1] {
    elf.write_uint16_le(field.to_uint16())
  }
  fn section(
    name : Int32,
    kind : Int32,
    flags : Int64,
    start : Int32,
    size : Int32,
  ) {
    elf.write_int_le(name)
    elf.write_int_le(kind)
    elf.write_int64_le(flags)
    elf.write_int64_le(0L)
    elf.write_int64_le(start.to_int64())
    elf.write_int64_le(size.to_int64())
    elf.write_int64_le(0L)
    elf.write_int64_le(if kind == 0 { 0L } else { 1L })
    elf.write_int64_le(0L)
  }
  let mut offset = 64 * (3 + bodies.length())
  section(0, 0, 0L, 0, 0)
  section(1, 3, 0L, offset, names.length())
  offset += names.length()
  for i, body in bodies {
    section(offsets[i], 1, 6L, offset, body.1.length())
    offset += body.1.length()
  }
  elf.write_bytesview(names.to_bytes())
  for body in bodies {
    elf.write_bytesview(Bytes::from_array(body.1))
  }
  elf.to_bytes()
}

///|
fn decoded_sections(
  output : String,
) -> Map[Int32, Array[(Int32, String)]] raise {
  let sections = Map([])
  let mut instructions = []
  for line in output.split("\n") {
    let line = line.trim()
    if line.strip_prefix("Disassembly of section .text.") is Some(section) {
      let index = @string.parse_int(section.trim_end(chars=":"), radix=10)
      instructions = []
      sections[index] = instructions
    } else if line.split_once(":") is Some((address, op)) &&
      !address.contains(" ") &&
      !op.trim().is_empty() {
      let pc = @string.parse_int(address, radix=16) catch { _ => continue }
      instructions.push((pc, op.trim().to_owned()))
    }
  }
  sections
}

///|
fn format_assembly(
  code : Array[Byte],
  instructions : Array[(Int32, String)],
) -> String raise {
  guard instructions is [(0, _), ..] else {
    fail("missing decoded instructions")
  }
  let out = StringBuilder()
  for i, instruction in instructions {
    let (pc, op) = instruction
    let end = if i + 1 < instructions.length() {
      instructions[i + 1].0
    } else {
      code.length()
    }
    guard pc >= 0 && end > pc && end <= code.length() else {
      fail("invalid instruction range")
    }
    let bytes = code[pc:end].map(b => @types.to_hex_byte(b.to_int())).join(" ")
    out.write_string(
      "\{pc.to_string(radix=16).pad_start(4,'0')}  \{bytes.pad_end(23,' ')}  \{op}\n",
    )
  }
  out.to_string()
}

///|
async fn Report::disassemble(self : Report) -> Unit {
  let functions = self.functions.filter(f => f.native is Some(_))
  if functions.is_empty() {
    return
  }
  let arm = functions[0].native.unwrap().object.architecture() is AArch64
  let tool = @env.get_env_var("WASMOON_LLVM_OBJDUMP").unwrap_or(
    if @async.platform is MacOS {
      "/usr/bin/objdump"
    } else {
      "llvm-objdump"
    },
  )
  let dir = @fs.tmpdir(prefix="wasmoon-disasm-")
  defer @fs.remove(dir, recursive=true)
  let path = dir + "/bodies.o"
  let args = [
    "-d",
    "-z",
    "--no-show-raw-insn",
    if arm {
      "--mattr=+lse"
    } else {
      "--x86-asm-syntax=intel"
    },
    path,
  ]
  // Bound the temporary object and LLVM stdout for modules with many bodies.
  for start = 0; start < functions.length(); {
    let end = Int32::min(start + 1024, functions.length())
    let batch = functions[start:end]
    let bodies = batch.map(f => (f.index, f.native.unwrap().object.code()))
    @fs.write_binary(path, disassembly_object(bodies, arm))
    let result = @process.run(tool, args, stdout=Collect, stderr=Collect, accepted_exit_code=_ => {
      true
    })
    if result.exit_code != 0 {
      fail(result.stderr_text())
    }
    let decoded = decoded_sections(result.stdout_text())
    for i, f in batch {
      guard decoded.get(f.index) is Some(lines) else {
        fail("missing section for function \{f.index}")
      }
      f.stages["asm"] = format_assembly(bodies[i].1, lines)
    }
    continue end
  }
}
