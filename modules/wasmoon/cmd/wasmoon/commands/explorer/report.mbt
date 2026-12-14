///|
let pipeline : Array[(String, String)] = [
  ("source", "WAT Source"),
  ("milkir", "MilkIR"),
  ("opt-milkir", "Optimized MilkIR"),
  ("vcode", "Target VCode"),
  ("allocated-vcode", "Allocated Target VCode"),
  ("code-object", "Unlinked Code Object"),
  ("asm", "Assembly"),
  ("mc", "Unlinked Machine Code"),
]

///|
priv struct FunctionReport {
  index : Int32
  name : String
  signature : String
  wasm_size : Int32
  code_size : Int32
  stages : Map[String, String]
  native : @wasmoon_jit.NativeSnapshot?
  error : String?
}

///|
/// A single compilation. CLI filters select snapshots without changing the JIT plan.
pub struct Report {
  priv module_ : @types.Module
  priv path : String
  priv stages : Array[(String, String)]
  priv html : Bool
  priv explicit_asm : Bool
  priv mut notice : String?
  priv imports : Int32
  priv policy : String
  priv functions : Array[FunctionReport]
  priv sources : Array[Array[@types.InstructionSource]]
  priv mut first_error : (Int32, String)?
  errors : Array[String]
}

///|
pub fn Report::Report(
  module_ : @types.Module,
  path : String,
  stages : Array[String],
  html~ : Bool,
  entry~ : String?,
  opt_level~ : Int32,
  formbt~ : Bool,
  closed_table~ : Bool,
  memory_max~ : Int32?,
  cancellation~ : Bool,
  canonicalize_nans~ : Bool,
  sources~ : Array[Array[@types.InstructionSource]],
  running~ : Bool = false,
) -> Report {
  let all = (html && stages.is_empty()) || stages.contains("all")
  let requested = stages.map(s => {
    match s {
      "ir" => "milkir"
      "opt-ir" => "opt-milkir"
      "regalloc" => "allocated-vcode"
      _ => s
    }
  })
  let options = [
    if running {
      "Run · fresh JIT"
    } else {
      "Offline"
    },
    "O\{opt_level}",
    if entry is Some(name) {
      "entry \{name}"
    } else {
      "all definitions"
    },
  ]
  if formbt {
    options.push("MoonBit")
  }
  if closed_table {
    options.push("private table")
  }
  if cancellation {
    options.push("cancellation")
  }
  if canonicalize_nans {
    options.push("canonical NaNs")
  }
  if memory_max is Some(pages) {
    options.push("memory 0 max \{pages.reinterpret_as_uint()} pages")
  }
  {
    module_,
    path,
    html,
    sources,
    explicit_asm: !stages.is_empty(),
    notice: None,
    policy: options.join(" · "),
    imports: @types.count_func_imports(module_.imports),
    stages: pipeline.filter(stage => all || requested.contains(stage.0)),
    functions: [],
    first_error: None,
    errors: [],
  }
}

///|
fn Report::wants(self : Report, key : String) -> Bool {
  self.stages.any(stage => stage.0 == key)
}

///|
pub fn Report::observer(
  self : Report,
  function_index : Int32?,
) -> @wasmoon_jit.JitDiagnosticsObserver {
  {
    function_index,
    milkir: self.wants("milkir"),
    optimized: self.wants("opt-milkir"),
    vcode: if self.wants("allocated-vcode") {
      Allocated
    } else if self.wants("vcode") {
      Selected
    } else {
      NoVCode
    },
    on_function: event => self.record(event),
  }
}

///|
fn Report::error(self : Report, message : String) -> Unit {
  self.errors.push(message)
  @logger.error(message)
}

///|
pub fn Report::failed(
  self : Report,
  error : @wasmoon_jit.JITCompileError,
) -> Unit {
  match error {
    LoweringFailed(index, message) if self.first_error == Some((index, message)) =>
      ()
    _ => self.error("JIT compilation failed: \{error}")
  }
}

///|
fn Report::record(
  self : Report,
  event : @wasmoon_jit.JitFunctionDiagnostics,
) -> Unit {
  let index = event.index
  let body_index = index - self.imports
  let ft = self.module_.validated_func_type_at(self.module_.funcs[body_index])
  let params = ft.params.map(t => t.to_string()).join(", ")
  let results = ft.results.map(t => t.to_string()).join(", ")
  let stages : Map[String, String] = Map([])
  let name = @wasmoon_jit.jit_function_name(self.module_, index)
  if self.wants("source") {
    let locations = if self.html && body_index < self.sources.length() {
      self.sources[body_index]
    } else {
      []
    }
    stages["source"] = @wat.render_function(
      self.module_,
      index,
      instruction_sources=locations,
    ) catch {
      err => {
        self.error("rendering function \{index} as WAT: \{err}")
        ""
      }
    }
  }
  if event.milkir is Some(text) {
    stages["milkir"] = text
  }
  if event.optimized is Some(text) {
    stages["opt-milkir"] = text
  }
  let (native, error, size) = match event.native {
    Ok(d) => {
      if self.wants("vcode") && d.target_vcode is Some(text) {
        stages["vcode"] = text
      }
      if d.allocated_vcode is Some(text) {
        stages["allocated-vcode"] = text
      }
      if self.wants("code-object") {
        stages["code-object"] = d.code_object()
      }
      if self.wants("mc") {
        stages["mc"] = d.machine_code()
      }
      (
        if self.wants("asm") || self.stages.is_empty() {
          Some(d)
        } else {
          None
        },
        None,
        d.object.code_size(),
      )
    }
    Err(message) => {
      if self.first_error is None {
        self.first_error = Some((index, message))
      }
      self.error("function \{index}: Native pipeline error: \{message}")
      (None, Some(message), 0)
    }
  }
  self.functions.push({
    index,
    name,
    signature: "(\{params}) -> (\{results})",
    stages,
    native,
    error,
    wasm_size: if self.html || self.stages.is_empty() {
      @encoder.encoded_body_size(self.module_.codes[body_index])
    } else {
      0
    },
    code_size: size,
  })
}

///|
fn Report::heading(self : Report, artifact : @artifact.Artifact?) -> String {
  guard artifact is Some(a) else {
    return "Incomplete compilation · " + self.policy
  }
  let arch = match a.manifest.target.architecture {
    AArch64 => "aarch64"
    X64 => "x64"
  }
  let features = a.manifest.required_cpu_features.map(f => f.name)
  let cpu = if features.is_empty() { "baseline" } else { features.join(", ") }
  let size = a.functions.fold(init=0L, (n, f) => n + f.code.length().to_int64())
  "\{arch} · \{cpu} · \{self.policy}\n\{a.functions.length()} compiled / \{self.module_.codes.length()} defined · \{self.imports} imported · \{size} native bytes"
}

///|
fn Report::text(self : Report, heading : String) -> String {
  let out = StringBuilder()
  out.write_string("Wasmoon · \{self.path}\n\{heading}\n")
  for message in self.errors {
    out.write_string("Error: \{message}\n")
  }
  if self.stages.is_empty() {
    let ranked = self.functions.copy()
    ranked.sort_by((a, b) => {
      if a.code_size == b.code_size {
        a.index.compare(b.index)
      } else {
        b.code_size.compare(a.code_size)
      }
    })
    out.write_string("\n Index      Wasm    Native    Ratio  Function\n")
    for f in ranked[:Int32::min(10, ranked.length())] {
      let ratio = (f.code_size.to_int64() * 100L + f.wasm_size.to_int64() / 2L) /
        f.wasm_size.to_int64()
      let factor = "\{ratio / 100L}.\{(ratio % 100L).to_string().pad_start(2, '0')}x"
      out.write_string(
        "\{f.index.to_string().pad_start(6,' ')}\{f.wasm_size.to_string().pad_start(10,' ')}\{f.code_size.to_string().pad_start(10,' ')}\{factor.pad_start(9,' ')}  \{f.name}\n",
      )
    }
    if ranked.length() > 10 {
      out.write_string("Showing the 10 largest of \{ranked.length()} bodies.\n")
    }
    if ranked is [f] && f.native is Some(native) {
      let obj = native.object
      out.write_string(
        "\n\{f.name} \{f.signature}\n\{obj.relocations().length()} relocations · \{obj.traps().length()} traps · \{obj.safepoints().length()} safepoints\n",
      )
    }
  } else {
    for f in self.functions {
      out.write_string("\n[\{f.index}] \{f.name} \{f.signature}\n")
      if f.error is Some(err) {
        out.write_string("\{err}\n")
      }
      for stage in self.stages {
        if f.stages.get(stage.0) is Some(text) {
          out.write_string("\n── \{stage.1} ──\n\{text}\n")
        }
      }
    }
  }
  out.to_string()
}

///|
pub async fn Report::write(
  self : Report,
  artifact : @artifact.Artifact?,
  output : String?,
) -> Unit {
  if self.wants("asm") {
    self.disassemble() catch {
      err => {
        let msg = "Assembly unavailable. Install LLVM or set WASMOON_LLVM_OBJDUMP. \{err}"
        if self.explicit_asm {
          fail(msg)
        }
        self.notice = Some(msg)
        @logger.warn(msg)
      }
    }
  }
  let heading = self.heading(artifact)
  let text = if self.html {
    self.html_report(heading)
  } else {
    self.text(heading)
  }
  let path = match output {
    Some(file) => file
    None if self.html => {
      let path = self.path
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
  if @fs.exists(path) && @fs.realpath(path) == @fs.realpath(self.path) {
    fail("report path is the input module")
  }
  @fs.write_text(path, text)
  if self.html {
    @logger.plain_error("HTML report written to: \{path}")
  }
}
