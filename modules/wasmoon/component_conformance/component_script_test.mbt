///|
async fn run_script_fixture(
  name : String,
  contents : String,
  extension~ : String = "json",
) -> Int32 {
  @fs.mkdir("tmp") catch {
    _ => ()
  }
  let path = "tmp/\{name}.\{extension}"
  @fs.write_text(path, contents) catch {
    error => fail(error.to_string())
  }
  defer (@fs.remove(path) catch { _ => () })
  let first = @component_conformance.run_component_script(
    path,
    Json,
    engine=Interp,
  )
  for engine in [@core_jit.Nova, Tiered, Eager] {
    let status = @component_conformance.run_component_script(
      path,
      Json,
      engine~,
    )
    assert_eq(status, first)
  }
  first
}

///|
async test "component conformance rejects a failing assertion" {
  inspect(
    run_script_fixture(
      "component_test_fail",
      (
        #|{
        #|  "commands": [
        #|    {"type": "component",
        #|     "path": "testsuite/fixtures/minimal.component.wasm", "instantiate": true},
        #|    {"type": "assert_return", "field": "missing", "args": [], "expected": []}
        #|  ]
        #|}
      ),
    ),
    content="1",
  )
}

///|
async test "component conformance rejects an unsupported command" {
  inspect(
    run_script_fixture(
      "component_test_unsupported",
      (
        #|{
        #|  "commands": [
        #|    {"type": "component",
        #|     "path": "testsuite/fixtures/minimal.component.wasm", "instantiate": true},
        #|    {"type": "assert_magic_typo", "field": "missing", "args": [], "expected": []}
        #|  ]
        #|}
      ),
    ),
    content="1",
  )
}

///|
async test "component conformance rejects malformed script JSON" {
  inspect(
    run_script_fixture("component_test_bad_json", "{\"commands\":["),
    content="1",
  )
}

///|
async test "component conformance supports definitions and named instances" {
  inspect(
    run_script_fixture(
      "component_test_instance",
      (
        #|{
        #|  "commands": [
        #|    {"type": "component_definition", "name": "$c",
        #|     "path": "testsuite/fixtures/minimal.component.wasm"},
        #|    {"type": "component_instance", "name": "$i",
        #|     "component": "$c"}
        #|  ]
        #|}
      ),
    ),
    content="0",
  )
}

///|
async test "component WAST definitions, named instances and typed invocations" {
  let source =
    #| (; nested (; comment ;) ;)
    #| (component definition $math
    #|   (core module $m (func (export "f") (param i32) (result i32) local.get 0))
    #|   (core instance $i (instantiate $m))
    #|   (func (export "f") (param "x" u32) (result u32) (canon lift (core func $i "f"))))
    #| (component instance $instance $math)
    #| (assert_return (invoke $instance "f" (u32.const 0x2a)) (u32.const 42))
  inspect(
    run_script_fixture("named_wast", source, extension="wast"),
    content="0",
  )
  inspect(
    run_script_fixture(
      "wrong_result_wast",
      source.replace_all(old="u32.const 42", new="u32.const 41"),
      extension="wast",
    ),
    content="1",
  )
}

///|
async test "component WAST malformed and invalid assertions distinguish phases" {
  let invalid = "(assert_invalid (component (export \"x\" (func 0))) \"function index\")"
  inspect(
    run_script_fixture("invalid_index", invalid, extension="wast"),
    content="0",
  )
  let malformed = "(assert_malformed (component binary \"bad\") \"bad magic\")"
  inspect(
    run_script_fixture("malformed_wast", malformed, extension="wast"),
    content="0",
  )
  inspect(
    run_script_fixture(
      "valid_wast",
      "(assert_malformed (component) \"bad magic\")",
      extension="wast",
    ),
    content="1",
  )
  inspect(
    run_script_fixture(
      "invalid_wast",
      malformed.replace_all(old="assert_malformed", new="assert_invalid"),
      extension="wast",
    ),
    content="1",
  )
}

///|
test "component WAST preserves compound value labels in executable JSON" {
  let source =
    #|(assert_return (invoke $inst "echo" (record.const (field "x" option.some (str.const "🍰"))))
    #|  (variant.const "ok" (tuple.const (flags.const "one") (result.err (u8.const 7)))))
  let expected =
    #|{"commands":[{"type":"assert_return","instance":"$inst","field":"echo",
    #|  "args":[{"type":"record","items":[{"label":"x","type":"option","value":"some","items":[{"type":"str","value":"🍰"}]}]}],
    #|  "expected":[{"type":"variant","value":"ok","items":[{"type":"tuple","items":[{"type":"flags","labels":["one"]},{"type":"result","value":"err","items":[{"type":"u8","value":"7"}]}]}]}]}]}
  assert_eq(@text.component_wast_to_json(source), @json.parse(expected))
}

///|
async test "exported component WAST can be replayed without the source" {
  let source =
    #|(component definition $c binary "\00asm\0d\00\01\00")
    #|(component instance $i $c)
    #|(component definition)
    #|(component instance)
    #|(assert_malformed (component quote "(oops") "unterminated")
  let json = @text.component_wast_to_json(source)
  inspect(
    run_script_fixture("replay_component_wast", json.stringify()),
    content="0",
  )
}

///|
test "WAST numeric literals preserve their WebAssembly widths" {
  let source =
    #|(invoke "f" (s8.const 0xff) (u32.const 0xff_ff) (f32.const -0x0p+0) (f64.const 0x1p+0))
  let expected =
    #|{"commands":[{"type":"invoke","field":"f","args":[{"type":"s8","value":"-1"},{"type":"u32","value":"65535"},{"type":"f32","bits":"2147483648"},{"type":"f64","bits":"4607182418800017408"}]}]}
  assert_eq(@text.component_wast_to_json(source), @json.parse(expected))
  let overflow = Some(
    @text.component_wast_to_json("(invoke \"f\" (u8.const 256))"),
  ) catch {
    _ => None
  }
  assert_true(overflow is None)
}

///|
async test "deferred core type decoding only satisfies the named invalid diagnosis" {
  let subject =
    #|(component binary "\00asm\0d\00\01\00" "\03\08\01\50\01\01\50\00\01\00")
  let assertion = "(assert_invalid " + subject + " "
  inspect(
    run_script_fixture(
      "core_type_diagnostic",
      assertion + "\"invalid leading byte\")",
      extension="wast",
    ),
    content="0",
  )
  inspect(
    run_script_fixture(
      "wrong_core_type_diagnostic",
      assertion + "\"type index out of bounds\")",
      extension="wast",
    ),
    content="1",
  )
  let valid =
    #|(component binary "\00asm\0d\00\01\00" "\03\09\01\50\01\01\50\00\60\00\00")
  inspect(
    run_script_fixture("module_function_subtype", valid, extension="wast"),
    content="0",
  )
}

///|
async test "each explicit core export alias introduces a core function index" {
  let source =
    #|(component
    #|  (core module $m (func (export "f") (result i32) i32.const 7))
    #|  (core instance $i (instantiate $m))
    #|  (alias core export $i "f" (core func))
    #|  (core func (alias core export $i "f"))
    #|  (func (export "f") (result u32) (canon lift (core func 1))))
    #|(assert_return (invoke "f") (u32.const 7))
  inspect(
    run_script_fixture("repeated_core_alias", source, extension="wast"),
    content="0",
  )
}
