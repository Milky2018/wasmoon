///|
fn resolve_options(
  command : String,
  args : @argparse.Matches,
) -> @validator.WasmFeatures raise @options.OptionError {
  let switches : Map[String, Bool] = Map([])
  for
    (name, key) in [
      ("stack-switching", "stack-switching"),
      ("canonicalize-nans", "nan-canonicalization"),
      ("dwarf", "debug-info"),
      ("dump-on-trap", "dump-on-trap"),
    ] {
    if args.flags.get(name) is Some(true) {
      @options.set_switch(switches, key, true)
    }
  }
  if args.flags.get("no-component-implements") is Some(true) {
    @options.set_switch(switches, "component-implements", false)
  }
  if command == "component" &&
    !(args.flags.get("run") is Some(true) || args.values.contains("invoke")) {
    if args.flags.get("formbt") is Some(true) {
      raise OptionError("component --formbt requires --run or --invoke")
    }
    if args.values.contains("wasm") &&
      !(args.flags.get("validate") is Some(true)) {
      raise OptionError("component -W requires --validate, --run or --invoke")
    }
  }
  if args.flags.get("no-bulk-memory") is Some(true) {
    @options.set_switch(switches, "bulk-memory", false)
  }
  for group in ["wasm", "debug"] {
    if args.values.get(group) is Some(values) {
      @options.parse_switches(
        group,
        values,
        @options.keys(command, group),
        switches,
      )
    }
  }
  if command == "run" && args.values.get("engine") is Some([engine]) {
    match engine {
      "interp" => args.flags["no-jit"] = true
      "jit" => ()
      "tiered" | "nova" =>
        if args.values.contains("explore-output") ||
          switches.get("debug-info") is Some(true) ||
          switches.get("dump-on-trap") is Some(true) ||
          args.flags.get("formbt") is Some(true) {
          raise OptionError("JIT diagnostics and formbt require --engine jit")
        }
      _ => raise OptionError("expected --engine jit, interp, nova or tiered")
    }
    if engine == "interp" && args.values.contains("explore-output") {
      raise OptionError("--explore-output requires --engine jit")
    }
  }
  if args.flags.get("no-jit") is Some(true) {
    if args.flags.get("formbt") is Some(true) {
      raise OptionError("--formbt requires JIT execution")
    }
    for key in ["debug-info", "dump-on-trap"] {
      if switches.get(key) is Some(true) {
        raise OptionError(
          "\{key}=y requires JIT execution\nhelp: remove --no-jit or disable \{key}",
        )
      }
    }
  }
  for key, value in switches {
    args.flags[key] = value
  }
  @options.features(switches)
}

///|
/// A former standalone debug flag can consume the module path as its value.
/// Only add migration advice on a parse failure, before the guest separator.
fn legacy_debug_hint(argv : ArrayView[String]) -> String? {
  for i, arg in argv {
    if arg == "--" {
      break
    }
    if arg is ("-W" | "-D" | "--debug") {
      if i + 1 < argv.length() {
        let next = argv[i + 1]
        if !next.has_prefix("-") &&
          !next.has_suffix(".wasm") &&
          !next.has_suffix(".wat") {
          continue
        }
      }
      match arg {
        "-W" if argv[0] == "run" =>
          return Some(
            "help: -W now takes Wasm options. Use -D debug-info for DWARF.",
          )
        "-D" | "--debug" =>
          return Some(
            "help: -D and --debug now take options. Use -D logging for debug output.",
          )
        _ => ()
      }
    }
  }
  None
}
