///|
fn print_defaults() -> Unit {
  println(
    "  optimization_level = \{@options.DEFAULT_OPT_LEVEL} (run, explore), \{@options.WAST_OPT_LEVEL} (Core WAST)",
  )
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
  println("== Optimization Levels ==")
  println("  0  No optimization")
  println("     - Fastest compilation, easiest debugging")
  println("     - IR is not modified after translation")
  println("")
  println("  1  Basic optimizations")
  println("     - Constant folding")
  println("     - Copy propagation")
  println("     - Common subexpression elimination (CSE)")
  println("     - Dead code elimination (DCE)")
  println("")
  println("  2  Default optimizations")
  println("     - All O1 optimizations, plus:")
  println("     - Branch simplification")
  println("     - Unreachable code elimination")
  println("     - Basic block merging")
  println("     - Jump threading")
  println("     - Hoist invariant arithmetic from short single-block loops")
  println("")
  println("  3  Aggressive optimizations")
  println("     - All O2 optimizations, plus:")
  println("     - General loop invariant code motion (LICM)")
  println("     - Loop unrolling (factor 2)")
  println("     - Strength reduction (mul/div by power of 2)")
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
