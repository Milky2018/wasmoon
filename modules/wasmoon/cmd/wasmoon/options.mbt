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
    if args.values.contains("engine") {
      raise OptionError("component --engine requires --run or --invoke")
    }
    if args.flags.get("no-jit") is Some(true) {
      raise OptionError("component --no-jit requires --run or --invoke")
    }
    if args.values.contains("wasm") &&
      !(args.flags.get("validate") is Some(true)) {
      raise OptionError("component -W requires --validate, --run or --invoke")
    }
  }
  if args.flags.get("no-jit") is Some(true) && args.values.contains("engine") {
    raise OptionError(
      "--no-jit cannot be combined with --engine; use --engine interp",
    )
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
    None if command is ("explore" | "serve") => Eager
    None => Tiered
    Some(["eager"]) => Eager
    Some(["interp"]) => Interp
    Some(["nova"]) => Nova
    Some(["tiered"]) => Tiered
    _ => raise OptionError("expected --engine tiered, eager, nova or interp")
  }
  if !(engine is (Eager | Tiered)) && args.flags.get("formbt") is Some(true) {
    raise OptionError("--formbt requires --engine tiered or --engine eager")
  }
  if !(engine is Eager) {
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
