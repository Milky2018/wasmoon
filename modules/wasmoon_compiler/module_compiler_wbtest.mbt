///|
test "module linking resolves local calls and tail calls before encoding" {
  let m = @core_wat.parse(
    (
      #|(module
      #| (import "host" "run" (func $host))
      #| (func $a call $host call $b)
      #| (func $b return_call $a))
    ),
  )
  for target in [NativeTarget::AArch64, X64] {
    let (a, _) = compile_module_to_jit(
      m,
      debug=false,
      dump_on_trap=false,
      target=Some(target),
    )
    let decoded = @artifact.decode(@artifact.encode(a))
    assert_eq(decoded, a)
    guard decoded.functions is [first, second] else {
      fail("missing functions")
    }
    guard first.relocations is [host] else { fail("expected only the import") }
    assert_true(host.target is Code({ name: "wasm.func.0", }))
    assert_true(second.relocations.is_empty())
  }
}

///|
test "far branch reservations move local targets before the final patch" {
  let m = @core_wat.parse("(module (func) (func))")
  for target in [NativeTarget::AArch64, X64] {
    let (a, _) = compile_module_to_jit(
      m,
      debug=false,
      dump_on_trap=false,
      target=Some(target),
    )
    let first = a.functions[0]
    let second = a.functions[1]
    let code = Array::make(60, b'\x00')
    let arm = target is AArch64
    if arm {
      code[3] = b'\x94'
      code[7] = b'\x14'
    }
    let dest = @code_object.RelocationTarget::Code(second.identity.symbol)
    let far = @code_object.Relocation(
      4,
      if arm {
        AArch64Jump26
      } else {
        X64PcRelative32
      },
      dest,
      addend=0x80000000L,
    )
    let near = @code_object.Relocation(
      0,
      if arm {
        AArch64Call26
      } else {
        X64PcRelative32
      },
      dest,
      addend=4L,
    )
    let functions = [
      { ..first, code, relocations: [far, near], },
      { ..second, entry_offset: 4, code: Array::make(12, b'\x00'), },
    ]
    assert_true(link_module_functions(functions))
    assert_eq(functions[0].relocations, [far])
    // The veneer moves the second function from 64 to 128. Target its
    // entry at +4, then apply the additional +4 displacement.
    assert_eq(code[0], if arm { b'\x22' } else { b'\x84' })
    assert_eq(code[3], if arm { b'\x94' } else { b'\x00' })
  }
}

///|
test "diagnostics finish the plan after lowering failures and reject partial results" {
  // One imported function, a skipped body and a leaf compiled before its caller.
  for filter in [None, Some(1), Some(4)] {
    let attempts = []
    let observed = []
    let diagnostics : JitDiagnosticsObserver = {
      function_index: filter,
      milkir: false,
      optimized: false,
      vcode: NoVCode,
      on_function: _ => (),
    }
    try
      compile_planned_functions(
        4,
        1,
        Some([true, false, true, true]),
        Some(diagnostics),
        (body, index, observer) => {
          attempts.push(body)
          if observer is Some(_) {
            observed.push(index)
          }
          if index != 4 {
            raise LoweringFailed(index, "native rejection")
          }
        },
      )
    catch {
      LoweringFailed(1, "native rejection") => ()
      err => fail(err.to_string())
    } noraise {
      _ => fail("accepted a partial result")
    }
    assert_eq(attempts, [0, 2, 3])
    assert_eq(observed, if filter is Some(index) { [index] } else { [1, 3, 4] })
  }
}

///|
test "ordinary compilation stops at the first lowering failure" {
  let attempts = []
  try
    compile_planned_functions(2, 0, None, None, (_, index, _) => {
      attempts.push(index)
      raise LoweringFailed(index, "native rejection")
    })
  catch {
    LoweringFailed(0, _) => ()
    err => fail(err.to_string())
  } noraise {
    _ => fail("accepted a partial result")
  }
  assert_eq(attempts, [0])
}

///|
test "batch and compilation names agree across aliases, imports and a sparse mask" {
  let m = @core_wat.parse(
    (
      #|(module
      #|  (import "env" "f" (func))
      #|  (func) (func) (func) (func)
      #|  (export "import" (func 0))
      #|  (export "" (func 1))
      #|  (export "first" (func 1))
      #|  (export "alias" (func 1))
      #|  (export "export" (func 2)))
    ),
  )
  m.func_names[1] = ""
  m.func_names[2] = "debug"
  let names = build_jit_function_names(m)
  assert_eq(names, ["import", "first", "debug", "func_3", "func_4"])
  for i, name in names {
    assert_eq(name, jit_function_name(m, i))
  }
  let translated = []
  let reported = []
  let _ = compile_module_to_jit(
    m,
    debug=false,
    dump_on_trap=false,
    target=Some(AArch64),
    local_compile_mask=Some([true, true, false, true]),
    diagnostics=Some({
      function_index: None,
      milkir: false,
      optimized: false,
      vcode: NoVCode,
      on_function: event => reported.push(event.name),
    }),
    on_progress=event => {
      if event.stage is Translate {
        translated.push(event.func_name.unwrap())
      }
      None
    },
  )
  assert_eq(translated, ["first", "debug", "func_4"])
  assert_eq(reported, translated)
}

///|
test "masked scalar templates include transitive callees but skip unrelated leaves" {
  let m = @core_wat.parse(
    (
      #|(module
      #|  (import "env" "f" (func))
      #|  (func (result i32) call 2)
      #|  (func (result i32) call 3)
      #|  (func (result i32) i32.const 42)
      #|  (func (result i32) i32.const 99))
    ),
  )
  let ctx = @wasm_frontend.translation_context_from_module(
    m,
    wasm_frontend_embedding_environment(),
  )
  let templates = ctx.scalar_callees(m, local_compile_mask=[
    true, false, false, false,
  ])
  assert_true(templates.contains(1))
  assert_true(templates.contains(2))
  assert_true(templates.contains(3))
  assert_false(templates.contains(4))
}

///|
test "masked compilation preserves guarded call_ref candidates" {
  let m = @core_wat.parse(
    (
      #|(module
      #|  (type $t (func (result i32)))
      #|  (func (param (ref $t)) (result i32) local.get 0 call_ref $t)
      #|  (func (type $t) i32.const 42))
    ),
  )
  let ctx = @wasm_frontend.translation_context_from_module(
    m,
    wasm_frontend_embedding_environment(),
  )
  assert_true(
    ctx.scalar_callees(m, local_compile_mask=[true, false]).contains(1),
  )
}

///|
test "take_scalar_callee retains transitive wrapper targets until their last indirect caller compiles" {
  // Local order: 0 ($wrap -> 1), 1 ($target), 2 ($caller -> 0).
  // Compiling index 1 before index 2 must NOT consume `templates[1]`.
  let m = @core_wat.parse(
    (
      #|(module
      #|  (func $wrap (param i32) (result i32) (call $target (local.get 0)))
      #|  (func $target (param i32) (result i32) (i32.add (local.get 0) (i32.const 7)))
      #|  (func $caller (param i32) (result i32) (call $wrap (local.get 0))))
    ),
  )
  let ctx = @wasm_frontend.translation_context_from_module(
    m,
    wasm_frontend_embedding_environment(),
  )
  let templates = ctx.scalar_callees(m)
  assert_true(ctx.take_scalar_callee(templates, 0) is None)
  assert_true(ctx.take_scalar_callee(templates, 1) is None)
  assert_true(templates.contains(0))
  assert_true(templates.contains(1))
  assert_true(ctx.take_scalar_callee(templates, 2) is Some(_))
}

///|
test "checked native lowering validates unchanged IR once with or without GC preparation" {
  let b = @milkir.FunctionBuilder("checked_lowering")
  b.add_param(Ptr) |> ignore
  b.return_([])
  let f = b.finalize()
  for gc in [false, true] {
    let session = @aarch64_target.DirectLoweringSession::new(
      f.name,
      Internal,
      [Ptr64],
      [],
      LoweringContext(wasm_internal_abi(AArch64)),
    )
    let environment = @wasm_native.Environment(
      _ => CodeSymbol("unused"),
      _ => EnvironmentField("memory", Ptr64),
      EnvironmentField("table", Ptr64),
      _ => ExternalSymbol("unused"),
      gc_heap_field=if gc {
        Some(EnvironmentField("heap", Ptr64))
      } else {
        None
      },
    )
    let passes = []
    @wasm_native.lower_to_sink(
      f,
      @wasm_milkir.WasmValidationContext::empty(),
      environment,
      session.sink(),
      on_event=event => {
        match event {
          PreparationStarted(name="gc_memory_input_validation") =>
            passes.push("gc")
          InputValidationStarted => passes.push("native")
          _ => ()
        }
      },
    )
    assert_eq(passes, if gc { ["gc"] } else { ["native"] })
  }
}
