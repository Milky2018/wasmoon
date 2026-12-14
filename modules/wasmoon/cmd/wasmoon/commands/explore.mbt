///|
/// Explore WASM compilation process
pub async fn run_explore(
  wasm_path : String,
  func_index : Int32?,
  opt_level : Int32,
  stages : Array[String],
  html_output~ : Bool,
  debug~ : Bool,
  formbt~ : Bool = false,
  target_name~ : String = "host",
  invoke~ : String? = None,
  func_name~ : String? = None,
  output~ : String? = None,
  closed_store~ : Bool = true,
  enable_cancellation~ : Bool = false,
  nan_canonicalization~ : Bool = false,
  features~ : @validator.WasmFeatures = WasmFeatures(),
  actual_memory_max~ : Int32? = None,
) -> Int32 {
  if debug {
    @logger.enable_debug()
  }
  let input = read_core_input(wasm_path) catch {
    e => {
      @logger.error("loading module: \{e}")
      return 1
    }
  }
  let target : @compiler.NativeTarget? = match target_name {
    "x64" => Some(X64)
    "aarch64" => Some(AArch64)
    _ => None
  }
  let function : @explorer.FunctionFilter? = match func_name {
    Some(name) => Some(Name(name))
    None => func_index.map(index => Index(index))
  }
  let entry = invoke
  let on_debug = if debug { Some(@logger.debug) } else { None }
  let report = @explorer.explore(
    input,
    target?,
    function?,
    path=wasm_path,
    html=html_output,
    stages~,
    features~,
    entry?,
    opt_level~,
    formbt~,
    closed_store~,
    enable_cancellation~,
    nan_canonicalization~,
    actual_memory_max?,
    on_debug?,
  ) catch {
    ValidationFailed(err) => {
      @logger.error(
        "module '\{wasm_path}': \{@options.validation_message(err)}",
      )
      return 1
    }
    InvalidSelection(message) => {
      @logger.error(message)
      return 2
    }
    InvalidInput(message) => {
      @logger.error(message)
      return 1
    }
  }
  for message in report.errors {
    @logger.error(message)
  }
  write_explore_report(wasm_path, html_output, report.contents, output) catch {
    err => {
      @logger.error("writing report: \{err}")
      return 1
    }
  }
  if report.errors.is_empty() {
    0
  } else {
    1
  }
}

///|
async fn write_explore_report(
  wasm_path : String,
  html : Bool,
  text : String,
  output : String?,
) -> Unit {
  let path = match output {
    Some(file) => file
    None if html => {
      let path = wasm_path
      if path.has_suffix(".wat") {
        path[:path.length() - 4].to_owned() + ".html"
      } else if path.has_suffix(".wasm") {
        path[:path.length() - 5].to_owned() + ".html"
      } else {
        path + ".html"
      }
    }
    None => {
      println(text.trim_end())
      return
    }
  }
  if @fs.exists(path) && @fs.realpath(path) == @fs.realpath(wasm_path) {
    fail("report path is the input module")
  }
  @fs.write_text(path, text)
  if html {
    @logger.plain_error("HTML report written to: \{path}")
  }
}
