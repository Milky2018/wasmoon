///|
fn switches_for(argv : Array[String]) -> Map[String, Bool] raise {
  guard build_command().parse(argv=argv[:]).subcommand is Some((name, args)) else {
    fail("missing command")
  }
  resolve_options(name, args) |> ignore
  args.flags
}

///|
test "grouped keys and compatibility flags share one policy" {
  let flags = switches_for([
    "run", "--engine", "jit", "-D", "debug-info,logging", "--debug", "dump-on-trap",
    "--dwarf", "m.wat", "-O", "formbt",
  ])
  for key in ["debug-info", "logging", "dump-on-trap", "formbt"] {
    assert_eq(flags.get(key), Some(true))
  }
  let guest = switches_for(["run", "m.wat", "--", "-D", "logging"])
  assert_eq(guest.get("logging"), None)
  for
    bad in [
      ["--no-jit", "--dwarf"],
      ["--engine", "unknown"],
      ["--engine", "interp", "--dwarf"],
      ["--engine", "tiered", "--explore-output", "out.html"],
      ["-D", "logging,"],
      ["-D", "logging=0"],
      ["-D", "logging", "-D", "logging=n"],
      ["-D", "missing"],
      ["--formbt", "-O", "formbt=false"],
    ] {
    try switches_for(["run", "file"] + bad) catch {
      _ => ()
    } noraise {
      _ => fail("accepted invalid options")
    }
  }
}
