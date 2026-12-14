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
      ("formbt", "formbt"),
      ("enable-cancellation", "enable-cancellation"),
    ] {
    if args.flags.get(name) is Some(true) {
      @options.set_switch(switches, key, true)
    }
  }
  if args.flags.get("no-component-implements") is Some(true) {
    @options.set_switch(switches, "component-implements", false)
  }
  if command == "component" &&
    args.values.contains("wasm") &&
    !(args.flags.get("run") is Some(true) ||
    args.flags.get("validate") is Some(true) ||
    args.values.contains("invoke")) {
    raise OptionError("component -W requires --validate, --run or --invoke")
  }
  if args.flags.get("no-bulk-memory") is Some(true) {
    @options.set_switch(switches, "bulk-memory", false)
  }
  for group in ["wasm", "debug", "optimize", "codegen"] {
    if args.values.get(group) is Some(values) {
      @options.parse_switches(
        group,
        values,
        @options.keys(command, group),
        switches,
      )
    }
  }
  if args.flags.get("no-jit") is Some(true) {
    for key in ["debug-info", "dump-on-trap"] {
      if switches.get(key) is Some(true) {
        raise OptionError("\{key} requires JIT execution")
      }
    }
  }
  for key, value in switches {
    args.flags[key] = value
  }
  @options.features(switches)
}
