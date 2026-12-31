///|
test "Nova flat decoding preserves control boundaries, source sites and OSR exits" {
  let wat =
    #|(module
    #|  (func (param i32) (result i32) (local i32)
    #|    i32.const -64 local.set 1
    #|    local.get 0 if
    #|      block
    #|        br 0
    #|        loop i32.const 1 if nop else unreachable end end
    #|      end
    #|      i32.const 63 local.set 1
    #|    else
    #|      loop
    #|        local.get 0 if i32.const -65 local.set 1 else nop end
    #|        local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
    #|      end
    #|    end
    #|    local.get 1 i32.const 64 i32.add))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let (module_, sources) = @parser.parse_module_with_sources(bytes)
  let tree = @validator.ValidatedModule::new(module_)
  let flat = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  )
  for target in [NativeTarget::AArch64, X64] {
    for budget in [None, Some(100)] {
      let a = NovaCompiler::prepare(tree, target, instruction_sources=sources)
      let b = NovaCompiler::prepare(flat, target)
      assert_eq(b.compile_function(0, budget~), a.compile_function(0, budget~))
      assert_eq(b.osr, a.osr)
      assert_false(b.decoded_mask[0])
    }
  }
}

///|
test "Nova flat scans resume after nested loops, conditional calls and try tables" {
  let wat =
    #|(module
    #|  (func (param i32 i32 i32 i32)
    #|    loop
    #|      local.get 0 if
    #|        local.get 1 if call 1 end
    #|        block call 1 end
    #|      else
    #|        try_table local.get 3 drop end
    #|      end
    #|      local.get 2 i32.const 1 i32.add local.set 2
    #|      loop nop end
    #|      call 1
    #|      local.get 3 br_if 0
    #|    end)
    #|  (func)
    #|  (func (param i32 i32 i32 i32)
    #|    loop block loop nop end end end
    #|    call 1))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let (module_, sources) = @parser.parse_module_with_sources(bytes)
  let tree = @validator.ValidatedModule::new(module_)
  let flat = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  )
  for target in [NativeTarget::AArch64, X64] {
    let a = NovaCompiler::prepare(tree, target, instruction_sources=sources)
    let b = NovaCompiler::prepare(flat, target)
    for i in [0, 2] {
      assert_eq(b.compile_function(i), a.compile_function(i))
    }
  }
}

///|
test "Nova forwards integer constants without crossing arms or shifting source sites" {
  let bytes = @encoder.encode_bytes(
    @core_wat.parse(
      (
        #|(module
        #|  (func (param i32 i64 v128) (result i64)
        #|    local.get 0 local.get 0 i32.const 7 i32.add local.tee 0 i32.xor drop
        #|    local.get 1 i64.const 8 i64.mul local.set 1
        #|    local.get 1 i64.const 4294967297 i64.add local.tee 1
        #|    local.get 1 i64.const -1 i64.xor i64.add drop
        #|    local.get 2
        #|    local.get 1
        #|    local.get 0 if (result i64)
        #|      local.get 1 i64.const -17 i64.mul i64.const 9 i64.rotl
        #|    else
        #|      i64.const 4
        #|    end
        #|    i64.sub i64.const 63 i64.shr_s local.set 1
        #|    drop local.get 1))
      ),
    ),
  )
  let (module_, sources) = @parser.parse_module_with_sources(bytes)
  let tree = @validator.ValidatedModule::new(module_)
  let flat = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  )
  for target in [NativeTarget::AArch64, X64] {
    let a = NovaCompiler::prepare(tree, target, instruction_sources=sources)
    let b = NovaCompiler::prepare(flat, target)
    assert_eq(b.compile_function(0), a.compile_function(0))
    assert_eq(
      b.compile_single_body(0, budget=Some(32_000_000)).conditional_paths,
      1,
    )
  }
}

///|
test "Nova invalidates checked addresses on folded integer local writes" {
  let wat =
    #|(module (memory 0) (memory 1)
    #|  (func (param i32) (result i32)
    #|    local.get 0 i32.load 1 drop
    #|    local.get 0
    #|    local.get 0 i32.const 4 i32.add local.tee 0
    #|    i32.load 1 drop
    #|    drop
    #|    local.get 0 i32.const 4 i32.add local.set 0
    #|    local.get 0 i32.load 1))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let (m, sources) = @parser.parse_module_with_sources(bytes)
  let tree = @validator.ValidatedModule::new(m)
  let flat = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  )
  for target in [NativeTarget::AArch64, X64] {
    let a = NovaCompiler::prepare(tree, target, instruction_sources=sources)
    let b = NovaCompiler::prepare(flat, target).compile_function(0)
    assert_eq(b, a.compile_function(0))
    let checks = b.traps.filter(t => t.reason is MemoryOutOfBounds)
    assert_eq(checks.map(t => t.source.unwrap().line), [2, 9, 17])
  }
}

///|
test "Nova checks deferred bodies before emitting baseline code" {
  let bytes = @encoder.encode_bytes(
    @core_wat.parse("(module (func (result i32) i64.const 0))"),
  )
  let input = @validator.ValidatedModule::from_trusted_cache_skeleton(
    @parser.parse_module_skeleton(bytes),
  )
  assert_true(input.prevalidated_flat_body(0) is None)
  try NovaCompiler::prepare(input, AArch64).compile_function(0) catch {
    ValidationFailed(_) => ()
    e => fail("unexpected error: \{e}")
  } noraise {
    _ => fail("accepted a function with an invalid result type")
  }
}

///|
test "Nova compact ranges match exported sites and exclude synthetic code on both targets" {
  let bytes = @encoder.encode_bytes(
    @core_wat.parse(
      (
        #|(module
        #|  (func (param i32) (result i32) local.get 0 if unreachable end i32.const 42)
        #|  (func unreachable))
      ),
    ),
  )
  let (mod_, sources) = @parser.parse_module_with_sources(bytes)
  let input = @validator.ValidatedModule::new(mod_)
  let flat = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  )
  for target in [NativeTarget::AArch64, X64] {
    for capture in [true, false] {
      let compiler = NovaCompiler::prepare(
        input,
        target,
        instruction_sources=if capture { sources } else { [] },
      )
      let body = compiler.compile_single_body(0)
      if capture {
        let lazy_body = NovaCompiler::prepare(flat, target).compile_function(0)
        assert_eq(lazy_body.traps, body.object.traps())
        assert_eq(lazy_body.sources, body.object.sources())
      }
      let map = body.object.source_map()
      assert_true(map is Compact(_, _, _))
      let exported = body.to_artifact(compiler).functions[0]
      // Reusing the emitter for a different function must preserve the first body.
      compiler.compile_single_body(1) |> ignore
      assert_eq(body.object.code(), exported.code)
      assert_eq(body.object.sources(), exported.sources)
      assert_false(exported.sources.is_empty())
      assert_true(exported.sources[0].offset > 0)
      for offset in 0..<exported.code.length() {
        let expected = exported.sources
          .iter()
          .find_first(site => {
            offset >= site.offset && offset < site.offset + site.length
          })
        assert_eq(map.lookup(offset), expected)
      }
      let trap = exported.traps.last().unwrap()
      let site = map.lookup(trap.offset).unwrap()
      assert_eq(Some(site.source), trap.source)
      assert_eq(site.source.line, 3)
      assert_eq(
        site.source.byte_offset,
        if capture {
          Some(sources[0][2].byte_offset.to_int64())
        } else {
          None
        },
      )
    }
  }
}

///|
test "Nova preserves supplied trap offsets when decoding a lazy body" {
  let bytes = @encoder.encode_bytes(
    @core_wat.parse("(module (func unreachable))"),
  )
  let input = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  )
  let (_, sources) = @parser.parse_module_with_sources(bytes)
  let site = sources[0][0]
  let offset = site.byte_offset + 100
  sources[0][0] = { ..site, byte_offset: offset, }
  for target in [NativeTarget::AArch64, X64] {
    let compiler = NovaCompiler::prepare(
      input,
      target,
      instruction_sources=sources,
    )
    let body = compiler.compile_single_body(0)
    let trap = body.object.traps()[0]
    assert_eq(trap.source.unwrap().byte_offset, Some(offset.to_int64()))
    input.function_with_sources_checked(0) |> ignore
    assert_eq(compiler.ensure_body_decoded(0)[0].byte_offset, offset)
  }
}

///|
test "Nova defers hashing the binary until a cache or exported artifact needs it" {
  let bytes = @encoder.encode_bytes(@core_wat.parse("(module (func nop))"))
  let input = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  )
  let expected = @sha256.sha256(bytes)
  let compiler = NovaCompiler::prepare(
    input,
    AArch64,
    source_module=Some(bytes),
  )
  let digest = compiler.source_digest.unwrap()
  compiler.runtime_entry_image() |> ignore
  let baseline = compiler.compile_single_body(0)
  let promoted = compiler.compile_single_body(0, optimize=true)
  assert_true(digest.peek() is None)
  let cached = compiler.promotion_manifest().unwrap()
  assert_eq(cached.module_identity.source_digest.bytes, expected)
  assert_true(digest.peek() is Some(_))
  for
    image in [
      compiler.entry_image(),
      baseline.to_artifact(compiler),
      promoted.to_artifact(compiler),
    ] {
    assert_eq(image.manifest.module_identity, cached.module_identity)
  }
  assert_true(
    NovaCompiler::prepare(input, AArch64).promotion_manifest() is None,
  )
}

///|
test "Nova rejects exporting a body with another compiler before hashing" {
  fn prepare(value : Int32) -> NovaCompiler raise {
    let bytes = @encoder.encode_bytes(
      @core_wat.parse("(module (func (result i32) i32.const \{value}))"),
    )
    let input = @validator.ValidatedModule::from_skeleton(
      @parser.parse_module_skeleton(bytes),
    )
    NovaCompiler::prepare(input, AArch64, source_module=Some(bytes))
  }
  let owner = prepare(1)
  let other = prepare(2)
  for optimize in [true, false] {
    let body = owner.compile_single_body(0, optimize~)
    try body.to_artifact(other) catch {
      LoweringFailed(0, "Nova body belongs to another compiler") => ()
      e => fail("unexpected diagnostic: \{e}")
    } noraise {
      _ => fail("exported a body under a different module identity")
    }
    assert_true(owner.source_digest.unwrap().peek() is None)
    assert_true(other.source_digest.unwrap().peek() is None)
  }
}

///|
test "promoted callers inline a folded limb product but not a changed carry" {
  // A scalar helper larger than the raw leaf limit reduces to two stores.
  let source =
    #|(module (memory 1)
    #| (func (param i32 i64 i64) local.get 0 local.get 1 local.get 2 call $product)
    #| (func (param i32 i64 i64) local.get 0 local.get 2 local.get 1 call $product)
    #| (func $product (param $p i32) (param $a i64) (param $b i64)
    #|   (local $al i64) (local $bl i64) (local $ah i64) (local $bh i64)
    #|   (local $low i64) (local $carry i64) (local $mid i64)
    #|   (local.set $al (i64.and (local.get $a) (i64.const 4294967295)))
    #|   (local.set $bl (i64.and (local.get $b) (i64.const 4294967295)))
    #|   (local.set $ah (i64.shr_u (local.get $a) (i64.const 32)))
    #|   (local.set $bh (i64.shr_u (local.get $b) (i64.const 32)))
    #|   (local.set $low (i64.mul (local.get $al) (local.get $bl)))
    #|   (local.set $carry (i64.add (i64.mul (local.get $bl) (local.get $ah))
    #|     (i64.shr_u (local.get $low) (i64.const 32))))
    #|   (local.set $mid (i64.add (i64.mul (local.get $bh) (local.get $al))
    #|     (i64.and (local.get $carry) (i64.const 4294967295))))
    #|   (i64.store offset=8 (local.get $p)
    #|     (i64.add (i64.add (i64.mul (local.get $ah) (local.get $bh))
    #|       (i64.shr_u (local.get $carry) (i64.const 32)))
    #|       (i64.shr_u (local.get $mid) (i64.const 32))))
    #|   (i64.store (local.get $p)
    #|     (i64.or (i64.and (local.get $low) (i64.const 4294967295))
    #|       (i64.shl (local.get $mid) (i64.const 32))))))
  for exact in [true, false] {
    let wat = if exact {
      source
    } else {
      source.replace(
        old="(local.get $carry) (i64.const 32)",
        new="(local.get $carry) (i64.const 31)",
      )
    }
    let validated = @validator.ValidatedModule::new(@core_wat.parse(wat))
    for target in [NativeTarget::AArch64, X64] {
      let compiler = NovaCompiler::prepare(validated, target)
      let caller = compiler.compile_entry(0, optimize=true)
      assert_eq(caller.imports.is_empty(), exact)
      // Promoting the helper itself must not consume the shared template.
      compiler.compile_entry(2, optimize=true) |> ignore
      let second = compiler.compile_entry(1, optimize=true)
      assert_eq(second.imports.is_empty(), exact)
    }
  }
}

///|
test "Nova preserves absolute function indices and stable call targets on both architectures" {
  // Keep the second call out of the scalar leaf inliner on both tiers.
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
    #|   block (result i32) local.get 0 i32.const 3 i32.div_s end))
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
test "Nova AArch64 spills vector aliases without clobbering callee-saved lanes" {
  let wat =
    #|(module (func (param v128) (result i32)
    #|  local.get 0 local.get 0 local.set 0
    #|  i32x4.extract_lane 0))
  let input = @validator.ValidatedModule::new(@core_wat.parse(wat))
  let code = NovaCompiler::prepare(input, AArch64).compile_function(0).code
  // LDR Qt, [Xn, #imm] overwrites the whole vector, including its D lane.
  let mut saw_load = false
  for i = 0; i < code.length(); i = i + 4 {
    if code[i + 3] == 0x3d && (code[i + 2].to_int() & 0xc0) == 0xc0 {
      saw_load = true
      let reg = code[i].to_int() & 31
      assert_false(reg >= 8 && reg <= 15)
    }
  }
  assert_true(saw_load)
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
test "Nova consumes a tee result without reloading its frame slot" {
  let source =
    #|(module (func (param i32) (result i32) (local i32 i32 i32 i32 i32)
    #|  i32.const 3 local.set 0
    #|  local.get 0 i32.const 5 i32.shl
    #|  local.tee 5 i32.const 7 i32.add))
  let validated = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let body = NovaCompiler::prepare(validated, target).compile_function(0)
    let add = body.sources.iter().find_first(s => s.source.line == 8).unwrap()
    assert_eq(add.length, 4)
    if target is AArch64 {
      // The shift reads the cached local without first copying it.
      let shift = body.sources
        .iter()
        .find_first(s => s.source.line == 5)
        .unwrap()
      assert_eq(shift.length, 4)
    }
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
    // Spill the dirty parameter, set up both arguments, call, move result.
    assert_eq(call.length, 20)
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
test "Nova elides software bounds checks on guarded memory 0 and pins memory0_base" {
  let source =
    #|(module (memory 1) (func (param i32)
    #|  local.get 0 i32.const 1 i32.add local.tee 0
    #|  local.get 0 i64.load i64.const 1 i64.add i64.store))
  let validated = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let body = NovaCompiler::prepare(validated, target).compile_function(0)
    let traps = body.traps.filter(t => t.reason is MemoryOutOfBounds)
    inspect(traps.length(), content="0")
    if target is AArch64 {
      for line in [6, 9] {
        let access = body.sources
          .iter()
          .find_first(s => s.source.line == line)
          .unwrap()
        // Pinned X20 holds memory0_base; both load and store take 1 instruction.
        inspect(access.length, content="4")
        let end = access.offset + access.length
        inspect(body.code[end - 3].to_int() & 0xfc, content="72")
      }
    }
  }
}

///|
test "Nova skips a fixed trap and reuses the checked memory32 address on unguarded secondary memories" {
  let source =
    #|(module (memory 0) (memory 1) (func (param i32)
    #|  local.get 0 i32.const 1 i32.add local.tee 0
    #|  local.get 0 i64.load 1 i64.const 1 i64.add i64.store 1))
  let validated = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let body = NovaCompiler::prepare(validated, target).compile_function(0)
    let traps = body.traps.filter(t => t.reason is MemoryOutOfBounds)
    assert_eq(traps.length(), 1)
    let pc = traps[0].offset
    if target is AArch64 {
      // b.ls .+8 skips BRK. The store can use [X16, W3, UXTW] directly.
      assert_eq(body.code[pc - 4:pc].to_owned(), [0x49, 0, 0, 0x54])
      for line in [6, 9] {
        let access = body.sources
          .iter()
          .find_first(s => s.source.line == line)
          .unwrap()
        if line == 9 {
          assert_eq(access.length, 4)
        }
        // Both LDR and STR must use an unscaled Wm index (UXTW, S = 0).
        let end = access.offset + access.length
        assert_eq(body.code[end - 3].to_int() & 0xfc, 0x48)
      }
    } else {
      // jbe +3 skips the trap and its payload.
      assert_eq(body.code[pc - 2:pc].to_owned(), [0x76, 0x03])
    }
  }
}

///|
test "Nova skips only proven scalar memory checks on unguarded memories on both targets" {
  let source =
    #|(module (memory 0) (memory 1) (memory 1 2 shared)
    #| (func $barrier)
    #| (func (param i32) (result i32)
    #|   local.get 0 i32.load 1 offset=4 drop
    #|   local.get 0 i32.load8_s 1 offset=7 drop
    #|   local.get 0 i32.load 1 offset=5 drop
    #|   call $barrier
    #|   local.get 0 i32.load 1 drop
    #|   i32.const 65532 i32.load 1 drop
    #|   i32.const 65533 i32.load 1 drop
    #|   local.get 0 i32.load 2 drop
    #|   local.get 0 i32.load 2))
  let validated = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let body = NovaCompiler::prepare(validated, target).compile_function(1)
    let checks = body.traps.filter(t => t.reason is MemoryOutOfBounds)
    assert_eq(checks.map(t => t.source.unwrap().line), [2, 8, 12, 18, 21, 24])
    let load = body.sources.iter().find_first(s => s.source.line == 5).unwrap()
    let end = load.offset + load.length
    // LDURSB X5, [X0, #-1] or MOVSX R9, byte ptr [RCX + RAX - 1].
    let expected : Array[Byte] = if target is AArch64 {
      [0x05, 0xf0, 0x9f, 0x38]
    } else {
      [0x4c, 0x0f, 0xbe, 0x4c, 0x01, 0xff]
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
      features=WasmFeatures(stack_switching=true),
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
    let validated = @validator.ValidatedModule::new(
      mod_,
      features=WasmFeatures(stack_switching=true),
    )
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
    // The decrement sets the flags. Only the conditional jump remains.
    assert_eq(edge.length, if target is AArch64 { 4 } else { 6 })
  }
}

///|
test "Nova restores loop registers directly after a scalar call" {
  for ty in ["i32", "f64"] {
    let source =
      $|(module (func $id (param \{ty}) (result \{ty}) local.get 0)
      $| (func (param i32 \{ty}) (result \{ty})
      #|   loop
      #|     local.get 1 call $id local.set 1
      #|     local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
      #|   end local.get 1))
    let input = @validator.ValidatedModule::new(@core_wat.parse(source))
    for target in [NativeTarget::AArch64, X64] {
      let body = NovaCompiler::prepare(input, target).compile_function(1)
      let edge = body.sources
        .iter()
        .find_first(s => s.source.line == 9)
        .unwrap()
      assert_eq(edge.length, if target is AArch64 { 4 } else { 6 })
    }
  }
}

///|
test "Nova initializes large frames with bounded code on both targets" {
  let source =
    $|(module (func (result i32) (local \{"i32 ".repeat(6145)})
    #|  i32.const 42 local.set 6144 local.get 6144))
  let input = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let body = NovaCompiler::prepare(input, target).compile_function(0)
    assert_true(body.frame_size >= 6146 * 8)
    // Allow for one probe per page, but not one store per local.
    assert_true(body.code.length() < 512)
  }
}

///|
test "Nova cold loop overhead is independent of the number of locals" {
  fn size(
    target : NativeTarget,
    locals : Int32,
    loops : Int32,
  ) -> Int32 raise Error {
    let wat = "(module (func (local" +
      " i32".repeat(locals) +
      ") " +
      "loop i32.const 0 br_if 0 end ".repeat(loops) +
      "))"
    let input = @validator.ValidatedModule::new(@core_wat.parse(wat))
    let c = NovaCompiler::prepare(input, target)
    c.compile_function(0, budget=Some(10000)).code.length()
  }
  for target in [NativeTarget::AArch64, X64] {
    let small = size(target, 1, 100) - size(target, 1, 1)
    let large = size(target, 1000, 100) - size(target, 1000, 1)
    assert_eq(large, small)
  }
}

///|
test "Nova OSR uses a private signature and original byte offsets on both targets" {
  let wat =
    #|(module (func (param i32) (local i64)
    #|   nop loop nop
    #|     loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
    #|   end unreachable))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let (mod_, sources) = @parser.parse_module_with_sources(bytes)
  let input = @validator.ValidatedModule::new(mod_)
  for target in [NativeTarget::AArch64, X64] {
    let c = NovaCompiler::prepare(input, target, instruction_sources=sources)
    let baseline = c.compile_entry(0, budget=Some(1))
    assert_true(
      baseline.functions[0].relocations.any(r => {
        r.target is External({ name: "nova.bridge", })
      }),
    )
    let resumed = c.compile_single_body(0, optimize=true, osr_ordinal=4)
    let osr = resumed.to_artifact(c).functions[0]
    assert_true(resumed.entry_offset > 0)
    assert_eq(resumed.entry_offset, osr.entry_offset)
    assert_eq(resumed.object.code(), osr.code)
    assert_eq(osr.identity.signature.params, [I32, I64])
    let offset = sources[0].last().unwrap().byte_offset.to_int64()
    assert_true(osr.sources.any(s => s.source.byte_offset == Some(offset)))
    let stable = c.compile_single_body(0, optimize=true)
    let ordinary = stable.to_artifact(c).functions[0]
    assert_eq(stable.entry_offset, 0)
    assert_eq(stable.object.code(), ordinary.code)
    assert_eq(ordinary.identity.signature.params, [I32])
  }
}

///|
test "promoted entries and OSR inline scalar leaves at absolute indices" {
  let wat =
    #|(module (import "env" "unused" (func))
    #| (func (param i32) (result i32)
    #|   loop local.get 0 call $dec local.tee 0 br_if 0 end local.get 0)
    #| (func $dec (param i32) (result i32) local.get 0 i32.const 1 i32.sub))
  let input = @validator.ValidatedModule::new(@core_wat.parse(wat))
  for target in [NativeTarget::AArch64, X64] {
    let c = NovaCompiler::prepare(input, target)
    c.compile_entry(1, budget=Some(1)) |> ignore
    for ordinal in [1, 0, 1] {
      let image = c.compile_entry(1, optimize=true, osr_ordinal=ordinal)
      assert_true(image.imports.is_empty())
      assert_true(image.manifest.policy.call_binding is StableEntry)
      c.compile_entry(2, optimize=true) |> ignore
    }
  }
}

///|
test "OSR keeps allocating leaves out of private code even after promotion" {
  let wat =
    #|(module (type $box (struct (field i32)))
    #| (func (param i32) (result (ref $box))
    #|   loop local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end
    #|   local.get 0 call $new)
    #| (func $new (param i32) (result (ref $box)) local.get 0 struct.new $box))
  let input = @validator.ValidatedModule::new(@core_wat.parse(wat))
  for target in [NativeTarget::AArch64, X64] {
    let c = NovaCompiler::prepare(input, target)
    c.compile_entry(0, budget=Some(1)) |> ignore
    for ordinal in [0, 1, 0] {
      let image = c.compile_entry(0, optimize=true, osr_ordinal=ordinal)
      assert_eq(
        image.imports.map(i => i.function_index),
        if ordinal == 0 {
          []
        } else {
          [1]
        },
      )
    }
  }
}

///|
test "promoted entries and OSR inline multi-block and short-loop helpers without retaining direct imports" {
  let wat =
    #|(module
    #| (func $step (param i32) (result i32)
    #|   (local i32 i32)
    #|   (if (i32.le_s (local.get 0) (i32.const 1))
    #|     (then (return (local.get 0))))
    #|   (loop $l
    #|     (local.set 2 (i32.add (local.get 2) (local.get 1)))
    #|     (local.set 1 (i32.add (local.get 1) (i32.const 1)))
    #|     (br_if $l (i32.lt_u (local.get 1) (local.get 0))))
    #|   (local.get 2))
    #| (func (param i32) (result i32)
    #|   (local i32)
    #|   (loop $outer
    #|     (local.set 1 (i32.add (local.get 1) (call $step (i32.const 6))))
    #|     (local.set 0 (i32.sub (local.get 0) (i32.const 1)))
    #|     (br_if $outer (local.get 0)))
    #|   (local.get 1)))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let eager = @validator.ValidatedModule::new(@parser.parse_module(bytes))
  let streamed = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  ) catch {
    _ => fail("unexpected skeleton validation error")
  }
  for input in [eager, streamed] {
    for target in [NativeTarget::AArch64, X64] {
      let c = NovaCompiler::prepare(
        input,
        target,
        source_module=Some(bytes),
        force_subtype_indirect_check=None,
      )
      c.compile_entry(1, budget=Some(1)) |> ignore
      for ordinal in [0, 1] {
        let image = c.compile_entry(1, optimize=true, osr_ordinal=ordinal)
        assert_true(image.imports.is_empty())
      }
    }
  }
}

///|
test "promoted call_ref callers lazily translate unique leaf targets" {
  let wat =
    #|(module
    #| (type $fn_t (func (param i32) (result i32)))
    #| (elem declare func $inc)
    #| (func $inc (type $fn_t) (param i32) (result i32)
    #|   (i32.add (local.get 0) (i32.const 1)))
    #| (func (param (ref $fn_t) i32) (result i32)
    #|   (local i32)
    #|   (loop $l
    #|     (local.set 2 (call_ref $fn_t (local.get 2) (local.get 0)))
    #|     (local.set 1 (i32.sub (local.get 1) (i32.const 1)))
    #|     (br_if $l (local.get 1)))
    #|   (local.get 2)))
  let input = @validator.ValidatedModule::new(@core_wat.parse(wat))
  for target in [NativeTarget::AArch64, X64] {
    let c = NovaCompiler::prepare(input, target)
    let image = c.compile_entry(1, optimize=true)
    // `$inc` is inlined into the guarded hit arm; only the fallback `call_ref`
    // remains, with zero direct Wasm function import relocations.
    assert_true(image.imports.is_empty())
  }
}

///|
test "promoted candidate preparation rescans depth-limited wrappers and falls back non-wide products to loop accessors" {
  let wat =
    #|(module
    #|  (memory 1)
    #|  (func $leaf (param i32) (result i32) (i32.add (local.get 0) (i32.const 1)))
    #|  (func $w2 (param i32) (result i32) (call $leaf (local.get 0)))
    #|  (func $w1 (param i32) (result i32) (call $w2 (local.get 0)))
    #|  (func $w0 (param i32) (result i32) (call $w1 (local.get 0)))
    #|  (func $deep_caller (param i32) (result i32) (call $w0 (local.get 0)))
    #|  (func $shallow_caller (param i32) (result i32) (call $w2 (local.get 0)))
    #|  (func $mul_store (param i32 i64)
    #|    (i64.store (local.get 0) (i64.mul (local.get 1) (i64.const 3))))
    #|  (func $loop_mul_caller (param i32 i64)
    #|    (loop $l
    #|      (call $mul_store (local.get 0) (local.get 1))
    #|      (local.set 0 (i32.sub (local.get 0) (i32.const 8)))
    #|      (br_if $l (i32.gt_s (local.get 0) (i32.const 0))))))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let eager = @validator.ValidatedModule::new(@parser.parse_module(bytes))
  let streamed = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  ) catch {
    _ => fail("unexpected skeleton validation error")
  }
  for input in [eager, streamed] {
    for target in [NativeTarget::AArch64, X64] {
      let c = NovaCompiler::prepare(
        input,
        target,
        source_module=Some(bytes),
        force_subtype_indirect_check=None,
      )
      // Promoting `deep_caller` visits `$w2` at depth 2 without translating `$leaf`.
      c.compile_entry(4, optimize=true) |> ignore
      // Promoting `shallow_caller` next reaches `$w2` at depth 0 and must rescan it
      // so `$w2 -> $leaf` collapses completely.
      let shallow = c.compile_entry(5, optimize=true)
      assert_true(shallow.imports.is_empty())
      // `$mul_store` matches the `I64Mul + I64Store` pre-filter without folding to
      // `umulh`, and must still fall back to `LoopAccessor` inside `$loop_mul_caller`.
      let loop_img = c.compile_entry(7, optimize=true)
      assert_true(loop_img.imports.is_empty())
    }
  }
}

///|
test "Nova promotion reuses streamed effects after snapshot materialization" {
  let bytes = @encoder.encode_bytes(
    @core_wat.parse(
      "(module (func (result i32) i32.const 1) (func (result i32) i32.const 2))",
    ),
  )
  let input = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  )
  input.snapshot() |> ignore
  let compiler = NovaCompiler::prepare(input, AArch64)
  assert_false(compiler.is_lazy)
  // Mark only the detached AST with a later caller. Rescanning it would
  // keep the first function's template alive for that caller.
  let mod_ = compiler.context.module_
  mod_.codes[1] = { locals: [], body: [Call(0)], }
  compiler.compile_single_body(0, optimize=true) |> ignore
  let ctx = compiler.frontend.unwrap().translation_ctx
  let templates = ctx.scalar_callees(mod_)
  assert_true(ctx.take_scalar_callee(templates, 0) is Some(_))
}

///|
test "lazy ValidatedModule::from_skeleton promotions preserve NonCollecting call-effect codegen parity" {
  let wat =
    #|(module
    #|  (type $box (struct (field (mut i32))))
    #|  (func $read_field (param (ref $box)) (result i32)
    #|    local.get 0
    #|    struct.get $box 0)
    #|  (func (export "caller") (param (ref $box)) (result i32)
    #|    local.get 0
    #|    call $read_field
    #|    local.get 0
    #|    struct.get $box 0
    #|    i32.add))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let eager = @validator.ValidatedModule::new(@parser.parse_module(bytes))
  let streamed = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  ) catch {
    _ => fail("unexpected skeleton validation error")
  }
  for target in [NativeTarget::AArch64, X64] {
    let eager_compiler = NovaCompiler::prepare(
      eager,
      target,
      source_module=Some(bytes),
      force_subtype_indirect_check=None,
    )
    let lazy_compiler = NovaCompiler::prepare(
      streamed,
      target,
      source_module=Some(bytes),
      force_subtype_indirect_check=None,
    )
    let eager_code = eager_compiler.compile_entry(1, optimize=true).functions[0].code
    let lazy_code = lazy_compiler.compile_entry(1, optimize=true).functions[0].code
    assert_eq(lazy_code, eager_code)
  }
}

///|
test "lazy NovaCompiler promotion probes folded constant targets in >64-slot private tables" {
  let elem_funcs = Array::make(70, "$noop")
  elem_funcs[69] = "$add7"
  let elem_list = elem_funcs.join(" ")
  let wat =
    $|(module
    #|  (type $fn_ty (func (param i32) (result i32)))
    #|  (table 70 70 funcref)
    $|  (elem (i32.const 0) \{elem_list})
    #|  (func $noop (type $fn_ty) (param i32) (result i32) local.get 0)
    #|  (func $add7 (type $fn_ty) (param i32) (result i32)
    #|    local.get 0 i32.const 7 i32.add)
    #|  (func (export "run") (param i32) (result i32)
    #|    local.get 0 i32.const 71 i32.const 2 i32.sub call_indirect (type $fn_ty)))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let streamed = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  ) catch {
    _ => fail("unexpected skeleton validation error")
  }
  for target in [NativeTarget::AArch64, X64] {
    let compiler = NovaCompiler::prepare(
      streamed,
      target,
      source_module=Some(bytes),
      force_subtype_indirect_check=None,
      closed_table=true,
    )
    let promoted = compiler.compile_entry(2, optimize=true)
    assert_true(promoted.functions[0].relocations.is_empty())
  }
}

///|
test "lazy NovaCompiler promotion matches eager codegen across transitive inlining, call_ref, and formbt" {
  let wat =
    #|(module
    #|  (type $fn_ty (func (param i32) (result i32)))
    #|  (elem declare func $target)
    #|  (func $leaf (param i32) (result i32)
    #|    local.get 0 i32.const 5 i32.add)
    #|  (func $target (type $fn_ty) (param i32) (result i32)
    #|    local.get 0 call $leaf)
    #|  (func (export "run") (param i32) (result i32)
    #|    local.get 0 ref.func $target call_ref $fn_ty))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let eager = @validator.ValidatedModule::new(@parser.parse_module(bytes))
  let streamed = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  ) catch {
    _ => fail("unexpected skeleton validation error")
  }
  for target in [NativeTarget::AArch64, X64] {
    for formbt in [false, true] {
      let eager_compiler = NovaCompiler::prepare(
        eager,
        target,
        source_module=Some(bytes),
        formbt~,
        force_subtype_indirect_check=None,
      )
      let lazy_compiler = NovaCompiler::prepare(
        streamed,
        target,
        source_module=Some(bytes),
        formbt~,
        force_subtype_indirect_check=None,
      )
      assert_eq(
        lazy_compiler.promotion_manifest(),
        eager_compiler.promotion_manifest(),
      )
      let eager_code = eager_compiler.compile_entry(2, optimize=true).functions[0].code
      let lazy_code = lazy_compiler.compile_entry(2, optimize=true).functions[0].code
      assert_eq(lazy_code, eager_code)
    }
  }
}

///|
test "Nova counts only emitted conditional paths on both targets" {
  let source =
    #|(module (func (param i32)
    #|  local.get 0 if nop end
    #|  block
    #|    local.get 0 br_if 0
    #|    local.get 0 br_table 0 0 0 0
    #|    local.get 0 if nop end
    #|  end))
  let input = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let compiler = NovaCompiler::prepare(input, target)
    let body = compiler.compile_single_body(0, budget=Some(32_000_000))
    assert_eq(body.conditional_paths, 5)
  }
}

///|
test "Nova counts live reference branches on both targets" {
  let source =
    #|(module (func (param anyref)
    #|  block local.get 0 br_on_null 0 drop end
    #|  block (result anyref) local.get 0 br_on_non_null 0 ref.null any end drop
    #|  block (result anyref)
    #|    local.get 0 br_on_cast 0 (ref null any) (ref i31)
    #|  end drop
    #|  block (result anyref)
    #|    local.get 0 br_on_cast_fail 0 (ref null any) (ref i31)
    #|  end drop))
  let input = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let compiler = NovaCompiler::prepare(input, target)
    let body = compiler.compile_single_body(0, budget=Some(32_000_000))
    assert_eq(body.conditional_paths, 4)
  }
}

///|
test "Nova encodes return-mark debits and resumable multi-loop OSR exits on both targets" {
  let leaf = @validator.ValidatedModule::new(
    @core_wat.parse("(module (func (result i32) i32.const 1))"),
  )
  let loops = @validator.ValidatedModule::new(
    @core_wat.parse(
      (
        #|(module
        #|  (func (param i32 i32) (result i32)
        #|    loop
        #|      local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0
        #|    end
        #|    loop
        #|      local.get 1 i32.const 1 i32.sub local.tee 1 br_if 0
        #|    end
        #|    local.get 0 local.get 1 i32.add))
      ),
    ),
  )
  for target in [NativeTarget::AArch64, X64] {
    let leaf_compiler = NovaCompiler::prepare(leaf, target)
    let without_mark = leaf_compiler.compile_function(0, budget=Some(1000)).code.length()
    let with_mark = leaf_compiler.compile_function(0, budget=Some(1024)).code.length()
    // `orr x0, x0, #1` (AArch64) and `or rax, 1` (x64) are each 4 bytes.
    assert_eq(with_mark - without_mark, 4)

    let loop_compiler = NovaCompiler::prepare(loops, target)
    let baseline = loop_compiler.compile_function(0, budget=Some(32_000_000))
    let bridge_calls = baseline.relocations
      .iter()
      .filter(r => r.target is External(sym) && sym.name == "nova.bridge")
      .count()
    assert_eq(bridge_calls, 2)
  }
}

///|
test "Nova pre-seeds high-slot integer and float loop locals past leading blocks on both targets" {
  let source =
    #|(module
    #|  (func (param i32) (result i64 f64)
    #|    (local i64 i64 i64 i64 i64 i64 i64 i64 f64)
    #|    i64.const 0 local.set 8
    #|    f64.const 1.5 local.set 9
    #|    loop $l
    #|      block $b
    #|        local.get 8 i64.const 3 i64.add local.set 8
    #|        local.get 9 f64.const 0.5 f64.add local.set 9
    #|        local.get 0 i32.const 1 i32.sub local.tee 0
    #|        i32.eqz br_if $b
    #|        br $l
    #|      end
    #|    end
    #|    local.get 8 local.get 9))
  let validated = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let compiler = NovaCompiler::prepare(validated, target)
    let (obj, _) = compiler.context.compile_function(0)
    let body = compiler.compile_function(0)
    // Line 10 is `local.set 8` and line 14 is `local.set 9` inside `(loop (block ...))`.
    // In-place target-register updates emit 0 bytes for `local.set` itself!
    let set_i64 = body.sources.iter().find_first(s => s.source.line == 10)
    let set_f64 = body.sources.iter().find_first(s => s.source.line == 14)
    inspect(set_i64 is None, content="true")
    inspect(set_f64 is None, content="true")
    // Ensure unwind metadata records R14/R15 when x64 extends its GPR pool for loops with >=4 locals.
    if target is X64 {
      inspect(
        obj
        .unwind()
        .iter()
        .any(d => d.operation is SaveRegister(_, 14, cfa_offset=_)) &&
        obj
        .unwind()
        .iter()
        .any(d => d.operation is SaveRegister(_, 15, cfa_offset=_)),
        content="true",
      )
    }
  }
}

///|
test "Nova lowers branchless select, 32-bit zero-extension, and inline globals compactly" {
  let source =
    #|(module
    #|  (global $g (mut i64) (i64.const 7))
    #|  (func (param i64 i64 i32) (result i64)
    #|    local.get 0 i32.wrap_i64 i64.extend_i32_u
    #|    local.get 1
    #|    local.get 2 i32.const 0 i32.gt_s
    #|    select
    #|    global.get $g
    #|    i64.add
    #|    local.tee 0
    #|    global.set $g
    #|    local.get 0))
  let validated = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let body = NovaCompiler::prepare(validated, target).compile_function(0)
    // `i64.extend_i32_u` (line 3) is at most 1 instruction (4 bytes on AArch64, <=3 bytes on x64).
    let ext = body.sources.iter().find_first(s => s.source.line == 3).unwrap()
    inspect(ext.length <= 4, content="true")
    // Comparison-fused scalar `select` (line 8) is branchless (4 bytes `csel` on AArch64, <=8 bytes `mov+cmovg` on x64).
    let sel = body.sources.iter().find_first(s => s.source.line == 8).unwrap()
    inspect(
      sel.length <= (if target is AArch64 { 4 } else { 8 }),
      content="true",
    )
    // Inline `global.get 0` (line 9) loads cell pointer from VMContext + dereferences directly into result register.
    let gget = body.sources.iter().find_first(s => s.source.line == 9).unwrap()
    inspect(
      gget.length <= (if target is AArch64 { 8 } else { 10 }),
      content="true",
    )
  }
}

///|
test "Nova keeps saturating float truncations and float select in FPRs on AArch64" {
  let source =
    #|(module
    #|  (func (param f64 f64 i32) (result i64)
    #|    local.get 0
    #|    local.get 1
    #|    local.get 2 i32.const 0 i32.gt_s
    #|    select
    #|    i64.trunc_sat_f64_s))
  let validated = @validator.ValidatedModule::new(@core_wat.parse(source))
  let body = NovaCompiler::prepare(validated, AArch64).compile_function(0)
  // `select` on `f64` (line 6) lowers to 1-instruction `fcsel` (4 bytes);
  // `i64.trunc_sat_f64_s` (line 7) lowers to 1-instruction `fcvtzs` (4 bytes).
  let sel = body.sources.iter().find_first(s => s.source.line == 6).unwrap()
  let trunc = body.sources.iter().find_first(s => s.source.line == 7).unwrap()
  debug_inspect((sel.length, trunc.length), content="(4, 4)")
}

///|
test "Nova emits fixed-stride branch tables on both targets" {
  let source =
    #|(module (func (param i32)
    #|  block block local.get 0 br_table 0 1 0 1 0 1 0 1 0 1 0 1 1 end end))
  let input = @validator.ValidatedModule::new(@core_wat.parse(source))
  for target in [NativeTarget::AArch64, X64] {
    let body = NovaCompiler::prepare(input, target).compile_function(0)
    let site = body.sources.iter().find_first(s => s.source.line == 4).unwrap()
    let stride = if target is AArch64 { 4 } else { 5 }
    let table = site.offset + site.length - 12 * stride
    assert_true(table - site.offset < 48)
    if target is X64 {
      // RIP-relative LEA must land on the first JMP after ADD and JMP RAX.
      assert_eq(body.code[table - 12:table - 5].to_owned(), [
        0x48, 0x8d, 0x0d, 5, 0, 0, 0,
      ])
    }
    for i in 0..<12 {
      let entry = table + i * stride
      if target is AArch64 {
        assert_eq(body.code[entry + 3], 0x14)
      } else {
        assert_eq(body.code[entry], 0xe9)
      }
    }
  }
}

///|
test "Nova discards an unread scalar call result without moving it out of the ABI register" {
  let wat =
    #|(module
    #|  (func $id (result i32) i32.const 12)
    #|  (func (local i32) call $id local.set 0)
    #|  (func (result i32) (local i32) call $id local.set 0 local.get 0))
  let input = @validator.ValidatedModule::new(@core_wat.parse(wat))
  for target in [NativeTarget::AArch64, X64] {
    let compiler = NovaCompiler::prepare(input, target)
    let dead = compiler.compile_function(1)
    let live = compiler.compile_function(2)
    assert_true(dead.sources[0].length < live.sources[0].length)
    assert_eq(dead.relocations.length(), 1)
  }
}

///|
test "Nova keeps the AArch64 loop counter in a callee-saved register across a call" {
  let wat =
    #|(module (func $f)
    #| (func (param i32)
    #|   loop call $f local.get 0 i32.const 1 i32.sub local.tee 0 br_if 0 end))
  let input = @validator.ValidatedModule::new(@core_wat.parse(wat))
  let compiler = NovaCompiler::prepare(input, AArch64)
  let (obj, _) = compiler.context.compile_function(1)
  let body = compiler.compile_function(1)
  // No reload for local.get, and no store before the VMContext move and BL.
  assert_false(body.sources.iter().any(s => s.source.line == 3))
  let call = body.sources.iter().find_first(s => s.source.line == 2).unwrap()
  assert_eq(call.length, 8)
  let mutable = compiler.compile_function(1, mutable_callee=Some(_ => true))
  let site = mutable.sources.iter().find_first(s => s.source.line == 2).unwrap()
  // MOV, LDR x16, [x25], BLR. Only the table base is loop-invariant.
  assert_eq(site.length, 12)
  assert_eq(mutable.code[site.offset + 4:site.offset + 8].to_owned(), [
    0x30, 0x03, 0x40, 0xf9,
  ])
  for r in [22, 23, 24] {
    assert_true(
      obj
      .unwind()
      .iter()
      .any(d => d.operation is SaveRegister(_, id, cfa_offset=_) && id == r),
    )
  }
}

///|
test "Nova AArch64 retains six dirty parameters through repeated calls after a long prefix" {
  let wat =
    #|(module (func $f)
    #|  (func (param i32 i32 i32 i32 i32 i32) (result i32)
    #|    call $f call $f
    $|    \{"nop ".repeat(64)}
    #|    block call $f end
    #|    local.get 5 local.get 0 i32.add)
    #|  (func (param i32) (result i32) call $f call $f call $f local.get 0))
  let bytes = @encoder.encode_bytes(@core_wat.parse(wat))
  let (module_, sources) = @parser.parse_module_with_sources(bytes)
  let tree = @validator.ValidatedModule::new(module_)
  let flat = @validator.ValidatedModule::from_skeleton(
    @parser.parse_module_skeleton(bytes),
  )
  let compiler = NovaCompiler::prepare(
    tree,
    AArch64,
    instruction_sources=sources,
  )
  let body = compiler.compile_function(1)
  assert_eq(NovaCompiler::prepare(flat, AArch64).compile_function(1), body)
  // Only the VMContext move and BL remain at each call.
  for line in [1, 2, 68] {
    let call = body.sources
      .iter()
      .find_first(s => s.source.line == line)
      .unwrap()
    assert_eq(call.length, 8)
  }
  assert_false(
    body.sources.iter().any(s => s.source.line == 69 || s.source.line == 70),
  )
  let (obj, _) = compiler.context.compile_function(1)
  let (wrapper, _) = compiler.context.compile_function(2)
  for r in [26, 27, 28] {
    assert_false(
      wrapper
      .unwind()
      .iter()
      .any(d => d.operation is SaveRegister(_, id, cfa_offset=_) && id == r),
    )
    assert_true(
      obj
      .unwind()
      .iter()
      .any(d => d.operation is SaveRegister(_, id, cfa_offset=_) && id == r),
    )
  }
}

///|
test "Nova branches to the function exit without spilling dirty parameters" {
  let wat =
    #|(module (func (param i32)
    #|  local.get 0 i32.const 1 i32.add local.set 0
    #|  br 0))
  let input = @validator.ValidatedModule::new(@core_wat.parse(wat))
  for target in [NativeTarget::AArch64, X64] {
    let body = NovaCompiler::prepare(input, target).compile_function(0)
    let branch = body.sources
      .iter()
      .find_first(s => s.source.line == 5)
      .unwrap()
    // A single unconditional jump on either target.
    inspect(branch.length <= 5, content="true")
  }
}
