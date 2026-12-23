///|
test "formbt is available on each native compilation command" {
  let cases : Array[Array[String]] = [
    ["run", "--formbt", "core.wasm"],
    ["run", "--engine", "tiered", "--formbt", "core.wasm"],
    ["run", "--engine", "eager", "--formbt", "core.wasm"],
    ["explore", "--formbt", "core.wasm"],
    ["test", "--formbt", "core.wast"],
    ["test", "--engine", "tiered", "--formbt", "core.wast"],
    ["test", "--engine", "eager", "--formbt", "core.wast"],
    ["component", "--run", "--formbt", "component.wasm"],
    ["component", "--invoke", "answer", "--formbt", "component.wasm"],
    ["component-test", "--formbt", "script.json"],
    ["serve", "--formbt", "service.wasm"],
  ]
  for argv in cases {
    assert_eq(switches_for(argv).get("formbt"), Some(true))
  }
  for
    argv in [
      ["component", "--validate", "--formbt", "component.wasm"],
      ["component", "--formbt", "component.wasm"],
      ["component", "--run", "--no-jit", "--formbt", "component.wasm"],
      ["run", "--engine", "interp", "--formbt", "core.wasm"],
      ["run", "--engine", "nova", "--formbt", "core.wasm"],
      ["test", "--engine", "interp", "--formbt", "core.wast"],
      ["test", "--engine", "nova", "--formbt", "core.wast"],
    ] {
    try switches_for(argv) catch {
      _ => ()
    } noraise {
      _ => fail("accepted invalid options " + argv.join(" "))
    }
  }
}
