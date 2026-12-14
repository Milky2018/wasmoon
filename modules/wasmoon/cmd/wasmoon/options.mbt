///|
fn resolve_options(
  command : String,
  args : @argparse.Matches,
) -> Unit raise @options.OptionError {
  let switches : Map[String, Bool] = Map([])
  for
    (name, key) in [
      ("dwarf", "debug-info"),
      ("dump-on-trap", "dump-on-trap"),
      ("formbt", "formbt"),
      ("enable-cancellation", "enable-cancellation"),
    ] {
    if args.flags.get(name) is Some(true) {
      @options.set_switch(switches, key, true)
    }
  }
  for group in ["debug", "optimize", "codegen"] {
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
}
