///|
test "formbt is available on each native compilation command" {
  let cli = build_command()
  let cases : Array[Array[String]] = [
    ["run", "--formbt", "core.wasm"],
    ["explore", "--formbt", "core.wasm"],
    ["test", "--formbt", "core.wast"],
    ["component", "--run", "--formbt", "component.wasm"],
    ["component", "--invoke", "answer", "--formbt", "component.wasm"],
    ["component-test", "--formbt", "script.json"],
    ["serve", "--formbt", "service.wasm"],
  ]
  for argv in cases {
    guard cli.parse(argv=argv[:]).subcommand is Some((command, options)) else {
      fail("missing subcommand")
    }
    assert_eq(command, argv[0])
    assert_eq(options.flags.get("formbt"), Some(true))
  }
  try
    cli.parse(argv=["component", "--validate", "--formbt", "component.wasm"])
  catch {
    _ => ()
  } noraise {
    _ => fail("validation accepted a JIT profile")
  }
}
