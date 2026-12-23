///|
fn switches_for(argv : Array[String]) -> Map[String, Bool] raise {
  guard build_command().parse(argv=argv[:]).subcommand is Some((name, args)) else {
    fail("missing command")
  }
  resolve_options(name, args) |> ignore
  args.flags
}

///|
test "grouped options accept repeated groups and reject conflicts" {
  let flags = switches_for([
    "run", "--engine", "eager", "-D", "debug-info,logging", "--debug", "dump-on-trap",
    "m.wat", "--formbt",
  ])
  for key in ["debug-info", "logging", "dump-on-trap", "formbt"] {
    assert_eq(flags.get(key), Some(true))
  }
  let guest = switches_for(["run", "m.wat", "--", "-D", "logging"])
  assert_eq(guest.get("logging"), None)
  for
    bad in [
      ["--engine", "interp", "-D", "debug-info"],
      ["--engine", "other"],
      ["--engine", "tiered", "-D", "dump-on-trap"],
      ["--engine", "interp", "--explore-output", "report.html"],
      ["-D", "logging,"],
      ["-D", "logging=0"],
      ["-D", "logging", "-D", "logging=n"],
      ["-D", "missing"],
      ["-O", "formbt"],
      ["--optimize=formbt"],
    ] {
    try switches_for(["run"] + bad + ["file"]) catch {
      _ => ()
    } noraise {
      _ => fail("accepted invalid options " + bad.join(" "))
    }
  }
}

///|
test "explore accepts standalone cancellation and rejects retired CLI forms" {
  let flags = switches_for(["explore", "--enable-cancellation", "m.wat"])
  assert_eq(flags.get("enable-cancellation"), Some(true))
  for
    argv in [
      ["config", "show"],
      ["test", "--no-jit", "test.wast"],
      ["run", "--no-jit", "m.wat"],
      ["explore", "-C", "enable-cancellation", "m.wat"],
      ["explore", "--codegen=enable-cancellation", "m.wat"],
    ] {
    try switches_for(argv) catch {
      _ => ()
    } noraise {
      _ => fail("accepted retired command line " + argv.join(" "))
    }
  }
  assert_eq(@options.group_help(["explore", "-C", "help"]), None)
}

///|
test "run only applies priority when explicitly requested by the host" {
  assert_eq(switches_for(["run", "file"]).get("apply-priority"), None)
  let flags = switches_for([
    "run", "--apply-priority", "--engine", "tiered", "file",
  ])
  assert_eq(flags.get("apply-priority"), Some(true))
  let argv = ["run", "file", "--", "--apply-priority"]
  guard build_command().parse(argv=argv[:]).subcommand is Some((_, args)) else {
    fail("missing command")
  }
  assert_eq(args.flags.get("apply-priority"), None)
  assert_eq(args.values["args"], ["--apply-priority"])
}

///|
test "run forwards guest optimization arguments unchanged" {
  let argv = ["run", "m.wat", "--", "-O", "formbt", "--formbt"]
  guard build_command().parse(argv=argv[:]).subcommand is Some((name, args)) else {
    fail("missing command")
  }
  resolve_options(name, args) |> ignore
  assert_eq(args.flags.get("formbt"), None)
  assert_eq(args.values["args"], ["-O", "formbt", "--formbt"])
}
