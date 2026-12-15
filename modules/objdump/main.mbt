///|
async fn die(code : Int32, message : String) -> Unit noraise {
  @stdio.stderr.write(@utf8.encode("objdump: \{message}\n")) catch {
    _ => ()
  }
  @env.exit(code)
}

///|
async fn main {
  let command : @argparse.Command = Command(
    "objdump",
    about="Disassemble raw x64 or AArch64 machine code",
    options=[
      OptionArg(
        "arch",
        short='a',
        required=true,
        about="Instruction set (x64, x86_64, amd64, aarch64 or arm64)",
      ),
    ],
    flags=[
      FlagArg("hex", about="Interpret the input argument as hexadecimal bytes"),
    ],
    positionals=[
      PositionArg(
        "input",
        num_args=@argparse.ValueRange::single(),
        about="Raw file, - for stdin, or hex bytes with --hex",
      ),
    ],
  )
  let args = match command.parse_outcome(argv=@env.args()[1:]) {
    Help(text) | Version(text) => {
      println(text)
      return
    }
    Failed(err) => {
      die(2, err.to_string())
      return
    }
    Parsed(args) => args
  }
  let arch : @disasm.Architecture = match args.values["arch"][0] {
    "x64" | "x86_64" | "amd64" => X64
    "aarch64" | "arm64" => AArch64
    name => {
      die(2, "unknown architecture '\{name}' (expected x64 or aarch64)")
      return
    }
  }
  let input = args.values["input"][0]
  let code = if args.flags.get("hex") is Some(true) {
    let value = StringBuilder()
    for c in input {
      if !(c is (' ' | '\t' | '\n' | '\r')) {
        value.write_char(c)
      }
    }
    @hex.decode(value.to_string()) catch {
      _ => {
        die(2, "expected hexadecimal byte pairs")
        return
      }
    }
  } else {
    try {
      if input == "-" {
        @stdio.stdin.read_all()
      } else {
        @fs.read_binary(input)
      }
    } catch {
      err => {
        die(1, "reading '\{input}': \{err}")
        return
      }
    }
  }
  let listing = @disasm.dump(arch, code.to_array()) catch {
    err => {
      die(1, err.to_string())
      return
    }
  }
  @stdio.stdout.write(@utf8.encode(listing)) catch {
    err => die(1, "writing output: \{Repr(err)}")
  }
}
