///|
extern "c" fn component_test_executable_mapping_count() -> Int32 = "wasmoon_jit_exec_mapping_count"

///|
test "component error code mapping: enum string is stable" {
  inspect(
    component_error_code_string(CompUnsupported),
    content="COMP_UNSUPPORTED",
  )
}

///|
test "component error code mapping: validate unsupported -> COMP_UNSUPPORTED" {
  inspect(
    component_error_code_string(
      component_validation_error_code(UnsupportedComponentImport),
    ),
    content="COMP_UNSUPPORTED",
  )
}

///|
test "component JSON roundtrips control characters" {
  let text = "\u{0000}\u{0001}\u{0008}\u{000C}\t\r\n\"\\😀"
  let output = @json.parse(
    component_error_json(false, None, text, text, summary=Some([text])),
  )
  assert_eq(
    output,
    @json.Json::object(
      Map([
        ("ok", @json.Json::boolean(false)),
        ("phase", @json.Json::string(text)),
        ("detail", @json.Json::string(text)),
        ("summary", @json.to_json([text])),
      ]),
    ),
  )
  assert_eq(
    @json.parse(component_invoke_success_json(text, [])),
    @json.Json::object(
      Map([
        ("ok", @json.Json::boolean(true)),
        ("phase", @json.Json::string("invoke")),
        ("detail", @json.Json::string(text)),
        ("result", @json.Json::array([])),
      ]),
    ),
  )
}

///|
test "component error json format includes structured fields" {
  let out = component_error_json(
    false,
    Some(CompUnsupported),
    "validate",
    "unsupported component type opcode: 1",
  )
  inspect(out.contains("\"ok\":false"), content="true")
  inspect(out.contains("\"code\":\"COMP_UNSUPPORTED\""), content="true")
  inspect(out.contains("\"phase\":\"validate\""), content="true")
}

///|
async test "component command eval: non-component file returns parse error code" {
  let result = run_component_command_eval(
    "README.mbt.md",
    validate=true,
    wit_names=true,
  )
  inspect(result.ok, content="false")
  inspect(
    component_error_code_string(
      match result.code {
        Some(code) => code
        None => fail("expected parse error code")
      },
    ),
    content="COMP_PARSE_ERROR",
  )
}

///|
async test "component command eval: minimal component validates ok" {
  let result = run_component_command_eval(
    "testsuite/fixtures/minimal.component.wasm",
    validate=true,
    wit_names=true,
  )
  inspect(result.ok, content="true")
  inspect(result.code is None, content="true")
}

///|
test "WASI command status follows run result and structured exit" {
  debug_inspect(
    [
      component_command_status([ResultOk(None)], None),
      component_command_status([ResultErr(None)], None),
      component_command_status([ResultOk(None)], Some(7)),
    ],
    content="[0, 1, 7]",
  )
}

///|
test "WASI command context preserves arguments and environment values" {
  let ctx = component_command_context(
    "command.wasm",
    ["first", "second"],
    ["LANG=C", "EMPTY="],
    [],
    "loopback",
  ) catch {
    e => return fail("could not build command context: \{e}")
  }
  defer ctx.close()
  debug_inspect(
    (ctx.arguments(), ctx.environment()),
    content="([\"command.wasm\", \"first\", \"second\"], [(\"LANG\", \"C\"), (\"EMPTY\", \"\")])",
  )
}

///|
async test "component command executes a pinned Preview 2 run export" {
  let status = run_wasi_component_command(
    "testsuite/fixtures/wasi-command-ok.component.wasm",
    ["argument"],
    ["LANG=C"],
    [],
    "deny",
    true,
    Text,
  )
  debug_inspect(status, content="0")
}

///|
async test "component command lowers Preview 2 filesystem preopens end to end" {
  let status = run_wasi_component_command(
    "testsuite/fixtures/wasi-command-filesystem.component.wasm",
    [],
    [],
    [@test_fs.temp_dir() + "::/sandbox"],
    "deny",
    true,
    Text,
  )
  debug_inspect(status, content="0")
}

///|
async test "component command executes a pinned Preview 3 async run export" {
  let status = run_wasi_component_command(
    "testsuite/fixtures/wasi-command-async-ok.component.wasm",
    [],
    [],
    [],
    "deny",
    true,
    Text,
  )
  debug_inspect(status, content="0")
}

///|
async test "component command reads the Preview 3 monotonic clock through JIT" {
  let evidence = component_jit_evidence_for_test()
  let status = run_wasi_component_command_with_evidence(
    "testsuite/fixtures/wasi-command-clock-preview3.component.wasm",
    [],
    [],
    [],
    "deny",
    true,
    Text,
    Tiered,
    Some(fn(event) { evidence.record(event) }),
  )
  debug_inspect(
    (
      status,
      evidence.native_run_to_return.val,
      evidence.native_resumable.val,
      evidence.explicit_interpreter.val,
    ),
    content="(0, 0, 1, 0)",
  )
}

///|
async test "component command repeatedly releases Preview 3 JIT executions" {
  let evidence = component_jit_evidence_for_test()
  let failures = Ref(0)
  let executable_mappings_before = component_test_executable_mapping_count()
  for _iteration in 0..<64 {
    let status = run_wasi_component_command_with_evidence(
      "testsuite/fixtures/wasi-command-clock-preview3.component.wasm",
      [],
      [],
      [],
      "deny",
      true,
      Text,
      Tiered,
      Some(fn(event) { evidence.record(event) }),
    )
    if status != 0 {
      failures.val = failures.val + 1
    }
  }
  debug_inspect(
    (
      failures.val,
      evidence.native_run_to_return.val,
      evidence.native_resumable.val,
      evidence.explicit_interpreter.val,
      component_test_executable_mapping_count() - executable_mappings_before,
    ),
    content="(0, 0, 64, 0, 0)",
  )
}

///|
async test "component command enumerates Preview 3 filesystem preopens through JIT" {
  let evidence = component_jit_evidence_for_test()
  let status = run_wasi_component_command_with_evidence(
    "testsuite/fixtures/wasi-command-filesystem-preview3.component.wasm",
    [],
    [],
    [@test_fs.temp_dir() + "::/sandbox"],
    "deny",
    true,
    Text,
    Tiered,
    Some(fn(event) { evidence.record(event) }),
  )
  debug_inspect(
    (
      status,
      evidence.native_run_to_return.val,
      evidence.native_resumable.val,
      evidence.explicit_interpreter.val,
    ),
    content="(0, 2, 1, 0)",
  )
}

///|
async test "component command creates and drops a Preview 3 socket through JIT" {
  let evidence = component_jit_evidence_for_test()
  let status = run_wasi_component_command_with_evidence(
    "testsuite/fixtures/wasi-command-sockets-preview3.component.wasm",
    [],
    [],
    [],
    "deny",
    true,
    Text,
    Tiered,
    Some(fn(event) { evidence.record(event) }),
  )
  debug_inspect(
    (
      status,
      evidence.native_run_to_return.val,
      evidence.native_resumable.val,
      evidence.explicit_interpreter.val,
    ),
    content="(0, 0, 1, 0)",
  )
}

///|
async test "component command passes inherited stdin to Preview 3 streams" {
  @fs.mkdir("tmp") catch {
    _ => ()
  }
  let path = "tmp/component-preview3-stdin"
  @fs.write_binary(path, b"hello") catch {
    error => return fail(error.to_string())
  }
  defer (@fs.remove(path) catch { _ => () })
  guard @host_io.native_open(path, [ReadOnly], 0) is Some(input_fd) else {
    return fail("could not open inherited stdin fixture")
  }
  defer @host_io.native_close(input_fd) |> ignore
  guard @host_io.native_dup(0) is Some(saved_stdin) else {
    return fail("could not preserve stdin")
  }
  defer @host_io.native_close(saved_stdin) |> ignore
  guard @host_io.native_dup2(input_fd, 0) else {
    return fail("could not redirect stdin")
  }
  defer @host_io.native_dup2(saved_stdin, 0) |> ignore
  let evidence = component_jit_evidence_for_test()
  let status = run_wasi_component_command_with_evidence(
    "testsuite/fixtures/wasi-command-async-stdin.component.wasm",
    [],
    [],
    [],
    "deny",
    true,
    Text,
    Tiered,
    Some(fn(event) { evidence.record(event) }),
  )
  debug_inspect(
    (
      status,
      evidence.native_run_to_return.val,
      evidence.native_resumable.val,
      evidence.explicit_interpreter.val,
    ),
    content="(0, 0, 1, 0)",
  )
}

///|
async test "component command returns Preview 3 stdin errors through the future" {
  guard @host_io.native_dup(0) is Some(saved_stdin) else {
    return fail("could not preserve stdin")
  }
  defer @host_io.native_close(saved_stdin) |> ignore
  guard @host_io.native_close(0) else { return fail("could not close stdin") }
  defer @host_io.native_dup2(saved_stdin, 0) |> ignore
  let status = run_wasi_component_command(
    "testsuite/fixtures/wasi-command-async-stdin.component.wasm",
    [],
    [],
    [],
    "deny",
    true,
    Text,
  )
  debug_inspect(status, content="0")
}

///|
async test "component invoke evaluates a nested export with typed JSON" {
  @fs.mkdir("tmp") catch {
    _ => ()
  }
  let path = "tmp/component-invoke.component.wasm"
  let bytes = @component_text.parse_component_wat(
    (
      #|(component
      #|  (core module $m
      #|    (func (export "increment") (param i32) (result i32)
      #|      local.get 0
      #|      i32.const 1
      #|      i32.add))
      #|  (core instance $i (instantiate $m))
      #|  (func $increment (param "value" u32) (result u32)
      #|    (canon lift (core func $i "increment")))
      #|  (instance $math (export "increment" (func $increment)))
      #|  (export "math" (instance $math)))
      #|
    ),
  )
  @fs.write_binary(path, bytes) catch {
    error => fail(error.to_string())
  }
  defer (@fs.remove(path) catch { _ => () })
  let success = run_component_invoke_eval(path, "math#increment", ["41"], true)
  debug_inspect(
    (success.ok, success.phase, success.detail, success.values),
    content=(
      #|(true, "invoke", "math#increment", [U32(42)])
    ),
  )
  let failure = run_component_invoke_eval(
    path,
    "math#increment",
    ["\"bad\""],
    true,
  )
  debug_inspect(
    (failure.ok, failure.phase, failure.detail, failure.values),
    content=(
      #|(
      #|  false,
      #|  "arguments",
      #|  "argument 0: JsonValueError(\"invalid u32 integer 'bad'\")",
      #|  [],
      #|)
    ),
  )
}

///|

///|
test "component validation error codes are independent of diagnostic wording" {
  let cases : Array[(@component_model.ComponentValidationError, String)] = [
    (
      SectionParseError(7, "duplicate field named unsupported"),
      "COMP_VALIDATE_ERROR",
    ),
    (UnsupportedSection(7, "type opcode 255"), "COMP_UNSUPPORTED"),
    (CoreModuleError("parse core module: export name"), "COMP_VALIDATE_ERROR"),
    (CoreModuleParseError("bad core header"), "COMP_PARSE_ERROR"),
  ]
  for (error, expected) in cases {
    assert_eq(
      component_error_code_string(component_validation_error_code(error)),
      expected,
    )
  }
}

///|
test "invalid embedded core binaries and unsupported core types keep distinct CLI codes" {
  for
    (bytes, expected) in [
      (b"\x00asm\x0d\x00\x01\x00\x01\x00", "COMP_PARSE_ERROR"),
      (b"\x00asm\x0d\x00\x01\x00\x03\x02\x01\xff", "COMP_UNSUPPORTED"),
      (b"\x00asm\x0d\x00\x01\x00\x03\x01\x01", "COMP_VALIDATE_ERROR"),
    ] {
    let component = @component_types.parse_component(bytes)
    try @component_model.validate_component(component) catch {
      error =>
        assert_eq(
          component_error_code_string(component_validation_error_code(error)),
          expected,
        )
    } noraise {
      _ => fail("expected invalid component")
    }
  }
}
