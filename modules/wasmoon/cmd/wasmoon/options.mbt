///|
fn resolve_options(
  command : String,
  args : @argparse.Matches,
) -> (@validator.WasmFeatures, @commands.Engine) raise @options.OptionError {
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
  for group in ["wasm", "debug"] {
    if args.values.get(group) is Some(values) {
      @options.parse_switches(
        group,
        values,
        @options.keys(command, group),
        args.flags,
      )
    }
  }
  let engine : @commands.Engine = match args.values.get("engine") {
    None if args.flags.get("no-jit") is Some(true) => Interp
    None if command == "run" => Tiered
    None | Some(["eager"]) => Eager
    Some(["jit"]) =>
      raise OptionError("--engine jit was renamed to --engine eager")
    Some(["interp"]) => Interp
    Some(["nova"]) => Nova
    Some(["tiered"]) => Tiered
    _ => raise OptionError("expected --engine tiered, eager, nova or interp")
  }
  if !(engine is Eager) {
    if args.flags.get("formbt") is Some(true) {
      raise OptionError(
        if command == "run" {
          "--formbt requires --engine eager"
        } else {
          "--formbt requires JIT execution"
        },
      )
    }
    if args.values.contains("explore-output") {
      raise OptionError("--explore-output requires --engine eager")
    }
    for key in ["debug-info", "dump-on-trap"] {
      if args.flags.get(key) is Some(true) {
        raise OptionError("\{key}=y requires --engine eager")
      }
    }
  }
  (@options.features(args.flags), engine)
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
            "help: -W now takes Wasm options. Use --engine eager -D debug-info for DWARF.",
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
