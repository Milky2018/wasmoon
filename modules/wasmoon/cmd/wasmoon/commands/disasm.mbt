///|
/// Disassemble a WASM or WAT file
pub async fn run_disasm(wasm_path : String) -> Int32 {
  let mod_ = load_module_from_path(wasm_path) catch {
    e => {
      @logger.error("\{e}")
      return 1
    }
  }
  let output = @core_wat.render(mod_) catch {
    e => {
      @logger.error("Failed to render WebAssembly text: \{e}")
      return 1
    }
  }
  println(output)
  0
}
