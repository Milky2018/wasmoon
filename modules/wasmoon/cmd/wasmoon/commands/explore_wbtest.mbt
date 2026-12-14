///|
async test "x64 exploration compiles spilled multi-result transfers" {
  for ty in ["i32", "f64", "v128"] {
    let results = Array::make(20, ty).join(" ")
    let constant = if ty == "v128" {
      "v128.const i32x4 0 1 2 3"
    } else {
      "\{ty}.const 0"
    }
    let values = Array::make(20, constant).join(" ")
    let path = @test_fs.temp_dir() +
      "/wasmoon-x64-result-spills-\{ty}-\{@env.now()}.wat"
    let html = path[:path.length() - 4].to_owned() + ".html"
    @fs.write_text(
      path,
      (
        #|(module
        $|  (func $callee (result \{results}) \{values})
        $|  (func (export "run") (result \{results}) call $callee)
        #|)
      ),
    )
    defer (@fs.remove(path) catch { _ => () })
    defer (@fs.remove(html) catch { _ => () })
    inspect(
      run_explore(
        path,
        None,
        2,
        [],
        html_output=true,
        debug=false,
        target_name="x64",
      ),
      content="0",
    )
  }
}

///|
async test "explore matches production artifacts with compact context and imported function indices" {
  let path = @test_fs.temp_dir() + "/wasmoon-explore-parity-\{@env.now()}.wat"
  let html = path[:path.length() - 4].to_owned() + ".html"
  @fs.write_text(
    path,
    (
      #|(module
      #|  (type $cell (struct (field i32)))
      #|  (import "host" "id" (func (param i32) (result i32)))
      #|  (memory 1)
      #|  (global $g (mut i32) (i32.const 3))
      #|  (func $internal_first (export "first") (param i32) (result i32)
      #|    local.get 0 i32.load global.get $g i32.add call 0
      #|    struct.new $cell struct.get $cell 0)
      #|  (func $internal_second (export "second") (param i32) (result i32)
      #|    local.get 0 call 1))
    ),
  )
  defer (@fs.remove(path) catch { _ => () })
  defer (@fs.remove(html) catch { _ => () })
  let mod_ = load_module_from_path(path)
  inspect(@wasmoon_jit.context_shape(mod_) != Legacy, content="true")
  for target in [@wasmoon_jit.NativeTarget::X64, AArch64] {
    for level in [0, 2] {
      let trace = PrelinkTrace({})
      let compiled = compile_module_to_jit(
          diagnostics=trace.observer(),
          mod_,
          debug=false,
          dump_on_trap=false,
          opt_level=level,
          target=Some(target),
        ).0
      let expected_functions = Array::makei(compiled.functions.length(), i => {
        trace.function(compiled, i)
      })
      assert_false(expected_functions[0].safepoints.is_empty())
      assert_false(expected_functions[0].relocations.is_empty())
      let status = run_explore(
        path,
        None,
        level,
        [],
        html_output=true,
        debug=false,
        target_name=if target is X64 { "x64" } else { "aarch64" },
      )
      inspect(status, content="0")
      let report = @fs.read_text(html)
      assert_eq(report_functions(report).length(), expected_functions.length())
      for expected in expected_functions {
        assert_explore_function(report, expected)
      }
    }
  }
}

///|
fn report_functions(report : String) -> Array[Json] raise {
  let block = report
    .split_once("<script type=\"application/json\" id=\"report\">")
    .unwrap().1
  let json = @json.parse(block.split_once("</script>").unwrap().0)
  guard json is { "functions": Array(items), .. } else {
    fail("missing functions")
  }
  items
}

///|
fn assert_explore_function(
  report : String,
  expected : @artifact.FunctionCode,
) -> Unit raise {
  let index = @json.to_json(expected.identity.function_index)
  let item = report_functions(report).filter(f => {
    f is { "index": i, .. } && i == index
  })
  guard item
    is [{ "stages": { "mc": String(mc), "code-object": String(obj), .. }, .. }] else {
    fail("missing function or diagnostics")
  }
  let bytes = expected.code.map(b => @types.to_hex_byte(b.to_int())).join(" ")
  assert_eq(mc, bytes)
  for
    line in [
      "relocations: \{Repr(expected.relocations)}",
      "sources: \{Repr(expected.sources)}",
      "traps: \{Repr(expected.traps)}",
      "safepoints: \{Repr(expected.safepoints)}",
      "unwind: \{Repr(expected.unwind)}",
    ] {
    assert_true(obj.contains(line))
  }
}

///|
async test "explore preserves large root mask addresses across early target temporaries" {
  // Native CI enables allocation verification. Cross-compiling both targets
  // also exercises their operand timing contracts on the other host ISA.
  let count = 255
  let prefix =
    #|(module
    #|  (type $s (struct (field i32)))
    #|  (import "host" "gc" (func $gc (result i32)))
    #|  (func $observe (param $object (ref $s)) (result i32)
    #|    call $gc drop local.get $object struct.get $s 0)
    #|  (func (export "probe") (param $side i32)
  let parts = [prefix]
  for index in 0..<count {
    parts.push("(param $r\{index} (ref null $s))")
  }
  parts.push(
    (
      #|(result i32)
      #|(local $left (ref $s))
      #|(local $right (ref $s))
      #|(local $sum i32)
      #|(local.set $left (struct.new $s (i32.const 42)))
      #|(local.set $right (struct.new $s (i32.const 43)))
      #|call $gc drop
    ),
  )
  for index in 0..<count {
    parts.push(
      (
        #|(local.set $sum
        $|  (i32.add (local.get $sum) (ref.is_null (local.get $r\{index}))))
      ),
    )
  }
  parts.push(
    (
      #|(i32.add (local.get $sum)
      #|  (if (result i32) (local.get $side)
      #|    (then (call $observe (local.get $left)))
      #|    (else (call $observe (local.get $right)))))))
    ),
  )
  let directory = @env.get_env_var("TMPDIR").unwrap_or(@test_fs.temp_dir())
  let path = directory + "/wasmoon-large-mask-targets-\{@env.now()}.wat"
  let html = path[:path.length() - 4].to_owned() + ".html"
  @fs.write_text(path, parts.join("\n"))
  defer (@fs.remove(path) catch { _ => () })
  defer (@fs.remove(html) catch { _ => () })
  for target in ["x64", "aarch64"] {
    for level in [0, 2, 3] {
      inspect(
        run_explore(
          path,
          Some(2),
          level,
          [],
          html_output=true,
          debug=false,
          target_name=target,
        ),
        content="0",
      )
    }
  }
}

///|
async test "x64 compare-exchange preserves its offset address while loading the accumulator" {
  let path = @test_fs.temp_dir() + "/wasmoon-x64-cmpxchg-\{@env.now()}.wat"
  @fs.write_text(
    path,
    (
      #|(module
      #|  (memory 1 1 shared)
      #|  (func (param i32 i64 i64) (result i64)
      #|    local.get 0 local.get 1 local.get 2 i64.atomic.rmw.cmpxchg offset=16))
    ),
  )
  defer (@fs.remove(path) catch { _ => () })
  inspect(
    run_explore(
      path,
      None,
      2,
      [],
      html_output=false,
      debug=false,
      target_name="x64",
    ),
    content="0",
  )
}

///|
async test "explore uses host CPU features and binary source offsets" {
  let base = @test_fs.temp_dir() + "/wasmoon-host-explore-\{@env.now()}"
  let bytes = @encoder.encode_bytes(
    @core_wat.parse(
      (
        #|(module (memory 1 1 shared)
        #|  (func (export "bits") (param i32) (result i32)
        #|    i32.const 0 local.get 0 i32.atomic.rmw.add i32.popcnt))
      ),
    ),
  )
  @fs.write_binary(base + ".wasm", bytes)
  defer (@fs.remove(base + ".wasm") catch { _ => () })
  defer (@fs.remove(base + ".html") catch { _ => () })
  let expected = compile_module(bytes).functions[0]
  assert_false(expected.sources.is_empty())
  inspect(
    run_explore(base + ".wasm", Some(0), 2, [], html_output=true, debug=false),
    content="0",
  )
  let report = @fs.read_text(base + ".html")
  assert_explore_function(report, expected)
  guard report_functions(report)
    is [
      {
        "stages": {
          "source": String(source),
          "milkir": String(ir),
          "vcode": String(vcode),
          ..
        },
        ..
      },
    ] else {
    fail("missing source stages")
  }
  assert_true(source.contains("(;@"))
  assert_true(ir.contains("@"))
  assert_true(vcode.contains("@"))
}

///|
async test "explore matches standalone and open-store table specialization" {
  let wat =
    #|(module (type $f (func (param i32) (result i32))) (table 4 4 funcref)
    #| (elem (i32.const 1) func $add)
    #| (func $add (type $f) local.get 0 if (result i32) local.get 0 else i32.const 1 end)
    #| (func (export "hit") (result i32) i32.const 7 i32.const 1 call_indirect (type $f))
    #| (func (export "unused")))
  let base = @test_fs.temp_dir() + "/wasmoon-explore-table-\{@env.now()}"
  @fs.write_text(base + ".wat", wat)
  defer (@fs.remove(base + ".wat") catch { _ => () })
  defer (@fs.remove(base + ".html") catch { _ => () })
  for
    (closed, formbt) in [
      (true, false),
      (false, false),
      (true, true),
      (false, true),
    ] {
    let trace = PrelinkTrace({})
    let expected = compile_module_to_jit(
        diagnostics=trace.observer(),
        @core_wat.parse(wat),
        debug=false,
        dump_on_trap=false,
        opt_level=2,
        formbt~,
        closed_table=closed,
        local_compile_mask=Some([true, true, false]),
      ).0
    inspect(
      run_explore(
        base + ".wat",
        None,
        2,
        [],
        html_output=true,
        debug=false,
        formbt~,
        closed_store=closed,
        invoke=Some("hit"),
      ),
      content="0",
    )
    let report = @fs.read_text(base + ".html")
    assert_false(report.contains("unused"))
    assert_eq(report.contains("ext.wasm.call [0]"), closed)
    assert_explore_function(report, trace.function(expected, 1))
  }
}

///|
async test "explore filters diagnostics after planning cancellation countdown calls" {
  let reads = Array::make(32, "i32.const 17 call $load drop").join(" ")
  let wat =
    #|(module (memory 1)
    #| (func (export "caller") (param i32)
    $|   loop \{reads} local.get 0 call $load drop local.get 0 br_if 0 end)
    #| (func $load (param i32) (result i32) local.get 0 i32.load))
  let base = @test_fs.temp_dir() + "/wasmoon-explore-countdown-\{@env.now()}"
  @fs.write_text(base + ".wat", wat)
  defer (@fs.remove(base + ".wat") catch { _ => () })
  defer (@fs.remove(base + ".html") catch { _ => () })
  let trace = PrelinkTrace({})
  let compiled = compile_module_to_jit(
      diagnostics=trace.observer(),
      @core_wat.parse(wat),
      debug=false,
      dump_on_trap=false,
      opt_level=2,
      formbt=true,
      enable_cancellation=true,
      target=Some(AArch64),
    ).0
  let expected = trace.function(compiled, 0)
  assert_true(
    expected.relocations.any(r => r.target is Code(_) && r.addend > 0L),
  )
  inspect(
    run_explore(
      base + ".wat",
      Some(0),
      2,
      [],
      html_output=true,
      debug=false,
      formbt=true,
      enable_cancellation=true,
      target_name="aarch64",
    ),
    content="0",
  )
  let report = @fs.read_text(base + ".html")
  assert_eq(report_functions(report).length(), 1)
  assert_explore_function(report, expected)
}

///|
async test "explore forwards imported memory and NaN policies" {
  let wat =
    #|(module (import "env" "mem" (memory 1))
    #| (func (export "grow") (param i32 f32) (result i32 f32)
    #|   local.get 0 memory.grow local.get 1 f32.sqrt))
  let base = @test_fs.temp_dir() + "/wasmoon-explore-policies-\{@env.now()}"
  @fs.write_text(base + ".wat", wat)
  defer (@fs.remove(base + ".wat") catch { _ => () })
  defer (@fs.remove(base + ".html") catch { _ => () })
  let expected = compile_module_to_jit(
      @core_wat.parse(wat),
      debug=false,
      dump_on_trap=false,
      opt_level=2,
      actual_memory_max=Some(7),
      nan_canonicalization=true,
    ).0.functions[0]
  inspect(
    run_explore(
      base + ".wat",
      None,
      2,
      [],
      html_output=true,
      debug=false,
      actual_memory_max=Some(7),
      nan_canonicalization=true,
    ),
    content="0",
  )
  assert_explore_function(@fs.read_text(base + ".html"), expected)
}

///|
async test "HTML stage selection preserves literal export names and protects the input" {
  let path = @test_fs.temp_dir() + "/wasmoon-explore-names-\{@env.now()}.wat"
  let output = path + ".html"
  let wat =
    #|(module (func (export "</script><script>oops()") (export "alias")) (func))
  @fs.write_text(path, wat)
  defer (@fs.remove(path) catch { _ => () })
  defer (@fs.remove(output) catch { _ => () })
  inspect(
    run_explore(
      path,
      None,
      2,
      ["mc"],
      html_output=true,
      debug=false,
      func_name=Some("alias"),
      output=Some(output),
    ),
    content="0",
  )
  let html = @fs.read_text(output)
  assert_false(html.contains("</script><script>oops()"))
  guard report_functions(html)
    is [{ "name": "</script><script>oops()", "stages": Object(stages), .. }] else {
    fail("missing literal export name")
  }
  assert_eq(stages.length(), 1)
  assert_true(stages.contains("mc"))
  inspect(
    run_explore(
      path,
      None,
      2,
      ["mc"],
      html_output=true,
      debug=false,
      output=Some(path),
    ),
    content="1",
  )
  assert_eq(@fs.read_text(path), wat)
}
