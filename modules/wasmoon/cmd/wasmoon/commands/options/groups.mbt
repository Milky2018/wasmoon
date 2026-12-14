///|
pub const DEFAULT_OPT_LEVEL : Int32 = 2

///|
pub const WAST_OPT_LEVEL : Int32 = 0

///|
pub(all) suberror OptionError {
  OptionError(String)
}

///|
pub fn set_switch(
  values : Map[String, Bool],
  key : String,
  value : Bool,
) -> Unit raise OptionError {
  if values.get(key) is Some(old) && old != value {
    raise OptionError("conflicting values for '\{key}'")
  }
  values[key] = value
}

///|
pub fn parse_switches(
  group : String,
  args : Array[String],
  allowed : Array[String],
  values : Map[String, Bool],
) -> Unit raise OptionError {
  for arg in args {
    for part in arg.split(",") {
      let (key, raw) = split_assignment(part.to_owned()).unwrap_or(
        (part.to_owned(), "y"),
      )
      if !allowed.contains(key) {
        let hint = match group {
          "debug" => " (use -D logging for debug output)"
          "wasm" => " (use -D debug-info for DWARF)"
          _ => ""
        }
        raise OptionError("unknown --\{group} option '\{key}'\{hint}")
      }
      let value = match raw {
        "y" | "true" => true
        "n" | "false" => false
        _ =>
          raise OptionError(
            "invalid value for \{key}: '\{raw}' (expected y, n, true or false)",
          )
      }
      set_switch(values, key, value)
    }
  }
}

///|
pub fn keys(command : String, group : String) -> Array[String] {
  match (command, group) {
    ("run", "wasi") =>
      [
        "cli", "inherit-stdin", "inherit-stdout", "inherit-stderr", "inherit-env",
        "common",
      ]
    ("run", "wasm") => proposal_keys() + ["nan-canonicalization", "gc-support"]
    ("test" | "explore", "wasm") => proposal_keys() + ["nan-canonicalization"]
    ("validate" | "wat2wasm", "wasm") => proposal_keys()
    ("component" | "component-test" | "serve", "wasm") =>
      proposal_keys() + ["component-implements"]
    ("run", "debug") => ["logging", "debug-info", "dump-on-trap"]
    ("explore" | "component", "debug") => ["logging"]
    ("explore", "codegen") => ["enable-cancellation"]
    (
      "run"
      | "test"
      | "explore"
      | "serve"
      | "component"
      | "component-test",
      "optimize",
    ) => ["formbt"]
    _ => []
  }
}

///|
pub fn group_help(argv : ArrayView[String]) -> String? {
  guard argv is [command, flag, "help"] else { return None }
  let group = match flag {
    "-S" | "--wasi" => "wasi"
    "-W" | "--wasm" => "wasm"
    "-O" | "--optimize" => "optimize"
    "-D" | "--debug" => "debug"
    "-C" | "--codegen" => "codegen"
    _ => return None
  }
  let names = keys(command, group)
  guard !names.is_empty() else { return None }
  let lines = ["\{command} --\{group} options (key[=y|n], comma-separated)"]
  for key in names {
    let value = if key == "all-proposals" {
      "per proposal"
    } else if group == "wasm" {
      if key == "stack-switching" || key == "nan-canonicalization" {
        "n"
      } else {
        "y"
      }
    } else if ["cli", "inherit-stdin", "inherit-stdout", "inherit-stderr"].contains(
        key,
      ) {
      "y"
    } else {
      "n"
    }
    lines.push("  \{key}=\{value}")
  }
  match group {
    "wasm" => {
      lines.push(
        "gc requires function-references, which requires reference-types.",
      )
      lines.push(
        "relaxed-simd requires simd. all-proposals sets the Core baseline.",
      )
      if command == "run" {
        lines.push("gc-support=n also disables gc.")
      }
    }
    "wasi" =>
      lines.push(
        "common enables all standard streams. cli=n disables the built-in Preview 1 host.",
      )
    "debug" if command == "run" =>
      lines.push(
        "Use debug-info for DWARF (--dwarf) and logging for diagnostic output.",
      )
    "optimize" => lines.push("formbt is also available as --formbt.")
    _ => ()
  }
  Some(lines.join("\n"))
}

///|
fn proposal_keys() -> Array[String] {
  [
    "all-proposals", "bulk-memory", "stack-switching", "gc", "function-references",
    "reference-types", "simd", "relaxed-simd", "multi-memory", "memory64", "custom-page-sizes",
    "threads", "shared-memory", "exceptions", "tail-call", "multi-value", "extended-const",
    "mutable-globals", "sign-extension", "saturating-float-to-int",
  ]
}

///|
pub fn features(
  values : Map[String, Bool],
) -> @validator.WasmFeatures raise OptionError {
  let all = values.get("all-proposals")
  fn enabled(key : String) -> Bool {
    values.get(key).unwrap_or(all.unwrap_or(key != "stack-switching"))
  }
  fn prerequisite(key : String, required : Bool) -> Bool raise OptionError {
    if required && values.get(key) is Some(false) {
      raise OptionError("an enabled proposal requires \{key}")
    }
    required || enabled(key)
  }
  let gc = values.get("gc") is Some(true)
  let heap = values.get("gc-support").unwrap_or(true)
  if !heap && gc {
    raise OptionError("gc=y requires gc-support=y")
  }
  let functions = prerequisite("function-references", gc)
  let references = prerequisite(
    "reference-types",
    gc || values.get("function-references") is Some(true),
  )
  let simd = prerequisite("simd", values.get("relaxed-simd") is Some(true))
  WasmFeatures(
    bulk_memory=enabled("bulk-memory"),
    stack_switching=enabled("stack-switching"),
    reference_types=references,
    function_references=functions,
    gc=heap && enabled("gc"),
    simd~,
    relaxed_simd=enabled("relaxed-simd"),
    multi_memory=enabled("multi-memory"),
    memory64=enabled("memory64"),
    custom_page_sizes=enabled("custom-page-sizes"),
    threads=enabled("threads"),
    shared_memory=enabled("shared-memory"),
    exceptions=enabled("exceptions"),
    tail_call=enabled("tail-call"),
    multi_value=enabled("multi-value"),
    extended_const=enabled("extended-const"),
    mutable_globals=enabled("mutable-globals"),
    sign_extension=enabled("sign-extension"),
    saturating_float_to_int=enabled("saturating-float-to-int"),
  )
}
