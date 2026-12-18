///|
test "Nova preserves absolute function indices and stable call targets on both architectures" {
  let source =
    #|(module
    #| (import "env" "foo" (func $foo (param i32) (result i32)))
    #| (memory 1)
    #| (func $first (param i32) (result i32)
    #|   local.get 0 i32.eqz if (result i32)
    #|     i32.const 0 i32.load call $foo
    #|   else
    #|     local.get 0 i32.const 1 i32.sub call $first call $second
    #|   end)
    #| (func $second (param i32) (result i32)
    #|   local.get 0 i32.const 3 i32.div_s))
  let validated = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let offsets = FixedArray::make(3, -1)
    let stubs = @nova.entry_stubs(target is AArch64, 1, offsets)
    assert_eq(offsets[0], -1)
    assert_true(
      offsets[1] > 0 &&
      offsets[2] > offsets[1] &&
      offsets[2] < stubs.code_size(),
    )
    for
      (stub, expected) in [
        (stubs, ["nova.context", "nova.slow"]),
        (@nova.resolver_stub(target is AArch64), ["nova.bridge"]),
      ] {
      assert_eq(
        stub
        .relocations()
        .map(r => {
          match r.target {
            External(s) if r.kind is Absolute64 => s.name
            _ => "unexpected relocation"
          }
        }),
        expected,
      )
    }
    let compiler = NovaCompiler::prepare(validated, target)
    assert_true(
      (Ok(compiler.compile_function(0)) catch { e => Err(e) })
      is Err(LoweringFailed(0, _)),
    )
    for optimize in [false, true] {
      let budget = if optimize { None } else { Some(20_000) }
      let image = compiler.compile_entry(1, optimize~, budget~)
      let function_ = image.functions[0]
      assert_eq(function_.identity.function_index, 1)
      assert_true(image.manifest.policy.call_binding is StableEntry)
      assert_false(image.manifest.policy.cancellation_safepoints)
      let poll = wasm_runtime_symbols().symbol_name(CancelPoll)
      assert_false(
        function_.relocations.any(r => r.target is External(s) && s.name == poll),
      )
      assert_eq(image.imports.length(), 2)
      assert_true(
        function_.relocations.any(r => {
          r.target is Code({ name: "wasm.func.1", })
        }),
      )
      assert_eq(@artifact.decode(@artifact.encode(image)), image)
      let dynamic = compiler.compile_entry(
        1,
        optimize~,
        budget~,
        mutable_callee=Some(i => i == 2),
      )
      assert_eq(dynamic.imports.map(imp => imp.function_index), [0])
      assert_false(
        dynamic.functions[0].relocations.any(r => {
          r.target is Code({ name: "wasm.func.2", })
        }),
      )
    }
    let second = compiler.compile_function(2)
    assert_true(
      second.traps.any(t => {
        t.reason is IntegerDivisionByZero && t.source is Some(_)
      }),
    )
  }
}

///|
test "Nova updates cached integer results in place on both targets" {
  let source =
    #|(module (func (param i64 i64) (result i64)
    #|  local.get 0 i64.const 3 i64.add
    #|  local.get 1 i64.const 5 i64.sub
    #|  i64.xor i64.const 7 i64.add))
  let validated = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let compiler = NovaCompiler::prepare(validated, target)
    let body = compiler.compile_function(0)
    // XOR of two cached values and the subsequent ADD each take one instruction.
    let xor = body.sources.iter().find_first(s => s.source.line == 7).unwrap()
    let add = body.sources.iter().find_first(s => s.source.line == 9).unwrap()
    assert_eq(xor.length, if target is AArch64 { 4 } else { 3 })
    assert_eq(add.length, 4)
  }
}

///|
test "Nova passes cached integers directly and uses single immediate instructions" {
  let source =
    #|(module
    #| (func $id (param i64) (result i64) local.get 0)
    #| (func (param i64) (result i64)
    #|   local.get 0 i64.const 1 i64.add call $id
    #|   i64.const 67 i64.rotl i64.const 63 i64.and
    #|   i64.const 5 i64.shr_s))
  let validated = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let body = NovaCompiler::prepare(validated, target).compile_function(1)
    let call = body.sources.iter().find_first(s => s.source.line == 4).unwrap()
    // Load VMContext, move argument, call, move result.
    assert_eq(call.length, if target is AArch64 { 16 } else { 15 })
    for line in [6, 8, 10] {
      let op = body.sources
        .iter()
        .find_first(s => s.source.line == line)
        .unwrap()
      assert_eq(op.length, 4)
    }
  }
}

///|
test "Nova skips only proven scalar memory checks on both targets" {
  let source =
    #|(module (memory 1) (memory 1 2 shared)
    #| (func $barrier)
    #| (func (param i32) (result i32)
    #|   local.get 0 i32.load offset=4 drop
    #|   local.get 0 i32.load8_s offset=7 drop
    #|   local.get 0 i32.load offset=5 drop
    #|   call $barrier
    #|   local.get 0 i32.load drop
    #|   i32.const 65532 i32.load drop
    #|   i32.const 65533 i32.load drop
    #|   local.get 0 i32.load 1 drop
    #|   local.get 0 i32.load 1))
  let validated = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let body = NovaCompiler::prepare(validated, target).compile_function(1)
    let checks = body.traps.filter(t => t.reason is MemoryOutOfBounds)
    assert_eq(checks.map(t => t.source.unwrap().line), [2, 8, 12, 18, 21, 24])
    let load = body.sources.iter().find_first(s => s.source.line == 5).unwrap()
    let end = load.offset + load.length
    // LDURSB X8, [X0, #-1] or MOVSX R8, byte ptr [RCX + RAX - 1].
    let expected : Array[Byte] = if target is AArch64 {
      [0x08, 0xf0, 0x9f, 0x38]
    } else {
      [0x4c, 0x0f, 0xbe, 0x44, 0x01, 0xff]
    }
    assert_eq(body.code[end - expected.length():end].to_owned(), expected)
  }
}

///|
test "Nova reports unsupported instructions without switching compilers" {
  let source = "(module (tag $t) (func nop suspend $t))"
  let c = NovaCompiler::prepare(
    @validator.ValidatedModule::new(
      @core_wat.parse(source),
      stack_switching=true,
    ),
    X64,
  )
  guard (Ok(c.compile_function(0)) catch { e => Err(e) })
    is Err(NovaExperimental(0, message)) else {
    fail("expected a Nova error")
  }
  assert_true(message.contains("instruction 2"))
  assert_true(message.contains("Suspend"))
}

///|
test "Nova counts dead try_table bodies for live diagnostics and trap locations" {
  for dead in ["try_table nop nop end", "block try_table nop nop end end"] {
    let source =
      $|(module
      $| (func block br 0 \{dead} end unreachable)
      $| (tag $t) (func block br 0 \{dead} end nop suspend $t))
    let bytes = @encoder.encode_bytes(@core_wat.parse(source))
    let (mod_, sources) = @parser.parse_module_with_sources(bytes)
    let validated = @validator.ValidatedModule::new(mod_, stack_switching=true)
    for target in [NativeTarget::X64, AArch64] {
      let compiler = NovaCompiler::prepare(
        validated,
        target,
        instruction_sources=sources,
      )
      let body = compiler.compile_function(0)
      let ordinal = sources[0].length()
      let offset = sources[0][ordinal - 1].byte_offset.to_int64()
      let trap = body.traps.last().unwrap().source.unwrap()
      assert_eq(trap.line, ordinal)
      assert_eq(trap.byte_offset, Some(offset))
      let site = body.sources.last().unwrap().source
      assert_eq(site.line, ordinal)
      assert_eq(site.byte_offset, Some(offset))
      let unsupported = ordinal + 1
      try compiler.compile_function(1) catch {
        NovaExperimental(1, message) =>
          inspect(
            message.contains("instruction \{unsupported}: "),
            content="true",
          )
        e => fail("unexpected diagnostic: \{e}")
      } noraise {
        _ => fail("expected a compilation failure")
      }
    }
  }
}

///|
test "Nova x64 saves R12 across calls with stack results" {
  let source =
    #|(module
    #|  (func $many (result i32 i32 i32 i32 i32 i32 i32 i32 i32) unreachable)
    #|  (func call $many drop drop drop drop drop drop drop drop drop))
  let compiler = NovaCompiler::prepare(
    @validator.ValidatedModule::new(@core_wat.parse(source)),
    X64,
  )
  let (obj, _) = compiler.context.compile_function(1)
  let assembly = obj.format_assembly()
  let save = assembly.find("mov qword ptr [rsp + 16], r12").unwrap()
  let setup = assembly.find("lea r12, [rsp]").unwrap()
  let call = assembly.find("call ").unwrap()
  let restore = assembly.find("mov r12, qword ptr [rsp + 16]").unwrap()
  inspect(save < setup && setup < call && call < restore, content="true")
}

///|
test "Nova keeps both loop locals in registers on the backedge" {
  let source =
    #|(module (func (param i32) (result i32) (local i32)
    #|  i32.const 0 local.set 1
    #|  loop
    #|    local.get 0 local.get 1 i32.add local.set 1
    #|    local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
    #|  end local.get 1))
  let input = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let body = NovaCompiler::prepare(input, target).compile_function(0)
    let edge = body.sources.iter().find_first(s => s.source.line == 12).unwrap()
    // The decrement sets the flags. Only the conditional jump remains,
    // including the reserved word for a possible long branch on AArch64.
    assert_eq(edge.length, if target is AArch64 { 8 } else { 6 })
  }
}
