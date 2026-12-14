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
    ("run" | "test" | "explore" | "validate" | "wat2wasm", "wasm") =>
      ["bulk-memory", "stack-switching"]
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
    let value = if [
        "bulk-memory", "cli", "inherit-stdin", "inherit-stdout", "inherit-stderr",
      ].contains(key) {
      "y"
    } else {
      "n"
    }
    lines.push("  \{key}=\{value}")
  }
  Some(lines.join("\n"))
}

///|
pub fn features(values : Map[String, Bool]) -> @validator.WasmFeatures {
  WasmFeatures(
    bulk_memory=values.get("bulk-memory").unwrap_or(true),
    stack_switching=values.get("stack-switching").unwrap_or(false),
  )
}
