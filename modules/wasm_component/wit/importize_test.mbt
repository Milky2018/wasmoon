///|
test "wit: importize-world converts exports to imports and drops original imports" {
  let src =
    #|package docs:calculator@0.1.0;
    #|
    #|interface evaluate {
    #|  evaluate: func(x: u32, y: u32) -> u32;
    #|}
    #|
    #|world calculator {
    #|  import evaluate;
    #|  export evaluate;
    #|}
    #|
  let pkg = @wit.parse_package(src) catch { e => fail(e.to_string()) }
  let res = @wit.resolve_package(pkg, []) catch { e => fail(e.to_string()) }
  let out_pkg = @wit.importize_resolved_package(res, "calculator") catch {
    e => fail(e.to_string())
  }
  inspect(
    @wit.format_package(out_pkg),
    content=(
      #|package docs:calculator@0.1.0;
      #|
      #|interface evaluate {
      #|  evaluate: func(x: u32, y: u32) -> u32;
      #|}
      #|
      #|world calculator-importized {
      #|  import evaluate;
      #|}
      #|
    ),
  )
}
