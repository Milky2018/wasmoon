///|
fn print_defaults() -> Unit {
  println("  target = \"host\"")
  for flag in ["-W", "-S", "-D", "-O"] {
    if @options.group_help(["run", flag, "help"]) is Some(help) {
      println(help)
    }
  }
}

///|
/// Display available compiler settings
pub fn run_settings() -> Int32 {
  println("Wasmoon Compiler Settings")
  println("=".repeat(60))
  println("")
  print_defaults()
  println("")
  println("== Target Architectures ==")
  println("  host     Current machine (default)")
  println("  aarch64  ARM 64-bit")
  println("  x64      Intel/AMD 64-bit")
  println("")
  println("== File Formats ==")
  println("  .wasm   WebAssembly binary format")
  println("  .wat    WebAssembly text format")
  println("  .wast   WebAssembly test script format")
  println("")
  println("=".repeat(60))
  0
}
