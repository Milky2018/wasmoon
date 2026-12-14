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
  definitions(command, group).map(item => item.0)
}

///|
/// The parser and help use the same command-specific option list. Only the
/// all-proposals baseline lacks a single boolean default.
fn definitions(
  command : String,
  group : String,
) -> Array[(String, Bool?, String)] {
  match (command, group) {
    ("run", "wasi") =>
      [
        ("cli", Some(true), "Bind Preview 1 when a module imports it"),
        (
          "inherit-stdin",
          Some(true),
          "Read host stdin. Disabled reads return EOF",
        ),
        (
          "inherit-stdout",
          Some(true),
          "Forward guest stdout. Disabled writes are discarded",
        ),
        (
          "inherit-stderr",
          Some(true),
          "Forward guest stderr. Disabled writes are discarded",
        ),
        (
          "inherit-env",
          Some(false),
          "Inherit host variables. Explicit --env wins",
        ),
        (
          "common",
          Some(false),
          "Shorthand for enabling all three standard streams",
        ),
      ]
    ("run", "wasm") =>
      proposals() +
      [
        ("nan-canonicalization", Some(false), "Canonicalize arithmetic NaNs"),
        (
          "gc-support",
          Some(true),
          "Permit a native object heap. Disabling also turns off gc",
        ),
      ]
    ("test" | "explore", "wasm") =>
      proposals() +
      [
        (
          "nan-canonicalization",
          Some(false),
          "Canonicalize arithmetic NaNs (--canonicalize-nans)",
        ),
      ]
    ("validate" | "wat2wasm", "wasm") => proposals()
    ("component" | "component-test" | "serve", "wasm") =>
      proposals() +
      [
        (
          "component-implements",
          Some(true),
          "Check component implements declarations",
        ),
      ]
    ("run", "debug") =>
      [
        ("logging", Some(false), "Print runtime diagnostics"),
        (
          "debug-info",
          Some(false),
          "Register DWARF information (--dwarf). Requires JIT",
        ),
        (
          "dump-on-trap",
          Some(false),
          "Dump IR and machine code on traps. Requires JIT",
        ),
      ]
    ("explore", "debug") =>
      [("logging", Some(false), "Print compiler diagnostics")]
    ("component", "debug") =>
      [
        (
          "logging",
          Some(false),
          "Print HTTP diagnostics. Requires --run --http",
        ),
      ]
    ("explore", "codegen") =>
      [
        (
          "enable-cancellation",
          Some(false),
          "Emit cancellation checks (--enable-cancellation)",
        ),
      ]
    (
      "run"
      | "test"
      | "explore"
      | "serve"
      | "component"
      | "component-test",
      "optimize",
    ) =>
      [
        (
          "formbt",
          Some(false),
          "Tune JIT code for MoonBit linear memory (--formbt)",
        ),
      ]
    _ => []
  }
}

///|
fn proposals() -> Array[(String, Bool?, String)] {
  let d = @validator.WasmFeatures()
  [
    ("all-proposals", None, "Set the Core baseline before individual overrides"),
    ("bulk-memory", Some(d.bulk_memory), "Bulk operations and passive segments"),
    (
      "reference-types",
      Some(d.reference_types),
      "Reference values and table operations",
    ),
    (
      "function-references",
      Some(d.function_references),
      "Typed function references and call_ref",
    ),
    ("gc", Some(d.gc), "Structs, arrays, casts and GC reference types"),
    ("simd", Some(d.simd), "128-bit vector types and operations"),
    ("relaxed-simd", Some(d.relaxed_simd), "Relaxed SIMD operations"),
    ("multi-memory", Some(d.multi_memory), "Multiple linear memories"),
    ("memory64", Some(d.memory64), "64-bit memory and table indices"),
    (
      "custom-page-sizes",
      Some(d.custom_page_sizes),
      "Nonstandard memory page sizes",
    ),
    ("threads", Some(d.threads), "Atomic instructions"),
    ("shared-memory", Some(d.shared_memory), "Shared memory declarations"),
    (
      "exceptions",
      Some(d.exceptions),
      "Exception tags, references and handlers",
    ),
    ("tail-call", Some(d.tail_call), "Tail calls"),
    (
      "multi-value",
      Some(d.multi_value),
      "Multiple results and block parameters",
    ),
    ("extended-const", Some(d.extended_const), "Extended constant expressions"),
    (
      "mutable-globals",
      Some(d.mutable_globals),
      "Mutable global imports and exports",
    ),
    (
      "sign-extension",
      Some(d.sign_extension),
      "Integer sign-extension instructions",
    ),
    (
      "saturating-float-to-int",
      Some(d.saturating_float_to_int),
      "Saturating float-to-integer conversions",
    ),
    (
      "stack-switching",
      Some(d.stack_switching),
      "Continuations and stack switching",
    ),
  ]
}

///|
pub fn group_help(argv : ArrayView[String], tools~ : Bool = false) -> String? {
  guard argv is [command, flag, "help"] else { return None }
  // This runs before argparse checks the executable's subcommand list.
  if tools != (command is ("validate" | "wat2wasm")) {
    return None
  }
  let group = match flag {
    "-S" | "--wasi" => "wasi"
    "-W" | "--wasm" => "wasm"
    "-O" | "--optimize" => "optimize"
    "-D" | "--debug" => "debug"
    "-C" | "--codegen" => "codegen"
    _ => return None
  }
  let entries = definitions(command, group)
  guard !entries.is_empty() else { return None }
  let lines = [
    "\{command} --\{group} options (defaults shown)",
    "Repeat \{flag} or use commas. A bare key means y. Values: y, n, true, false.",
  ]
  let dependencies = @validator.proposal_dependencies()
  for (key, default_, description) in entries {
    let label = match default_ {
      Some(true) => key + "=y"
      Some(false) => key + "=n"
      None => key + "=per proposal"
    }
    lines.push("  " + label.pad_end(29, ' ') + description)
    for (dependent, required) in dependencies {
      if key == dependent {
        let extra = if key == "gc" && command == "run" {
          ", gc-support"
        } else {
          ""
        }
        lines.push("  " + " ".repeat(29) + "Requires \{required}\{extra}")
      }
    }
  }
  match group {
    "wasm" => {
      lines.push(
        "Explicit requests enable implicit prerequisites. Disabling a prerequisite",
      )
      lines.push(
        "turns off implicit dependents. Conflicting explicit settings are errors.",
      )
    }
    "wasi" =>
      lines.push("Inheritance, --env, --dir and --dir-ro require cli=y.")
    _ => ()
  }
  Some(lines.join("\n"))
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
