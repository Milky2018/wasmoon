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
    "run", "-D", "debug-info,logging", "--debug", "dump-on-trap", "--dwarf", "m.wat",
    "--formbt",
  ])
  for key in ["debug-info", "logging", "dump-on-trap", "formbt"] {
    assert_eq(flags.get(key), Some(true))
  }
  let guest = switches_for(["run", "m.wat", "--", "-D", "logging"])
  assert_eq(guest.get("logging"), None)
  for
    bad in [
      ["--no-jit", "--dwarf"],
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
test "run forwards guest optimization arguments unchanged" {
  let argv = ["run", "m.wat", "--", "-O", "formbt", "--formbt"]
  guard build_command().parse(argv=argv[:]).subcommand is Some((name, args)) else {
    fail("missing command")
  }
  resolve_options(name, args) |> ignore
  assert_eq(args.flags.get("formbt"), None)
  assert_eq(args.values["args"], ["-O", "formbt", "--formbt"])
}
