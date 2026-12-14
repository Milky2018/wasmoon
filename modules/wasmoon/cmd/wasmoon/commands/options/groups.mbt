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
        if key.is_empty() {
          raise OptionError(
            "empty --\{group} option\nhelp: remove the extra comma or supply a key",
          )
        }
        let mut hint = ""
        let mut best = if key.length() <= 4 { 1 } else { 2 }
        for candidate in allowed {
          if @diff.edit_distance_str_within(key, candidate, max_distance=best)
            is Some(distance) {
            hint = "\nhelp: did you mean '\{candidate}'?"
            best = distance - 1
          }
        }
        raise OptionError(
          "unknown --\{group} option '\{key}'\{hint}\nhelp: use --\{group} help to list available options",
        )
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
  let gc = if values.get("gc-support") == Some(false) {
    if values.get("gc") == Some(true) {
      raise OptionError(
        "gc=y requires gc-support=y\nhelp: remove gc-support=n or disable gc",
      )
    }
    Some(false)
  } else {
    values.get("gc")
  }
  @validator.WasmFeatures::resolve(
    all_proposals?=values.get("all-proposals"),
    bulk_memory?=values.get("bulk-memory"),
    stack_switching?=values.get("stack-switching"),
    gc?,
    function_references?=values.get("function-references"),
    reference_types?=values.get("reference-types"),
    simd?=values.get("simd"),
    relaxed_simd?=values.get("relaxed-simd"),
    multi_memory?=values.get("multi-memory"),
    memory64?=values.get("memory64"),
    custom_page_sizes?=values.get("custom-page-sizes"),
    threads?=values.get("threads"),
    shared_memory?=values.get("shared-memory"),
    exceptions?=values.get("exceptions"),
    tail_call?=values.get("tail-call"),
    multi_value?=values.get("multi-value"),
    extended_const?=values.get("extended-const"),
    mutable_globals?=values.get("mutable-globals"),
    sign_extension?=values.get("sign-extension"),
    saturating_float_to_int?=values.get("saturating-float-to-int"),
  ) catch {
    FeatureConflict(path) => {
      let lines = ["conflicting WebAssembly features"]
      for i in 1..<path.length() {
        lines.push("  \{path[i - 1]}=y requires \{path[i]}=y")
      }
      let disabled = path[path.length() - 1]
      lines.push("  \{disabled}=n was explicitly specified")
      lines.push("help: remove \{disabled}=n or disable \{path[0]}")
      raise OptionError(lines.join("\n"))
    }
  }
}

///|
/// Add CLI-specific advice without coupling the Core validator to CLI syntax.
pub fn validation_message(error : @validator.ValidationError) -> String {
  match error {
    DisabledFeature(name, _) =>
      "\{error}\nhelp: enable it with -W \{name}=y and remove conflicting settings"
    _ => @validator.format_validation_error(error).trim_end().to_owned()
  }
}
