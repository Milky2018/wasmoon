///|
using @loader {verify_artifact, load_artifact}

///|
using @artifact_test_support {loader_artifact, loader_compatibility}

///|
#derive(Eq, Debug)
struct InstalledImportSnapshot {
  function_index : Int32
  symbol : String
}

///|
#derive(Eq, Debug)
struct InstalledFunctionSnapshot {
  function_index : Int32
  symbol : String
  code_size : Int32
  entry_offset : Int32
  source_count : Int32
  trap_count : Int32
  safepoint_count : Int32
  unwind_count : Int32
}

///|
#derive(Eq, Debug)
struct InstallationSnapshot {
  imports : Array[InstalledImportSnapshot]
  functions : Array[InstalledFunctionSnapshot]
}

///|
fn installation_snapshot(installed : InstalledCode) -> InstallationSnapshot {
  {
    imports: installed.imports.map(import_ => {
      function_index: import_.identity.function_index,
      symbol: import_.identity.symbol.name,
    }),
    functions: installed.functions.map(function => {
      function_index: function.identity.function_index,
      symbol: function.identity.symbol.name,
      code_size: function.code_size,
      entry_offset: function.entry_offset,
      source_count: function.sources.length(),
      trap_count: function.traps.length(),
      safepoint_count: function.safepoints.length(),
      unwind_count: function.unwind.length(),
    }),
  }
}

///|
extern "c" fn executable_mapping_count() -> Int32 = "wasmoon_jit_exec_mapping_count"

///|
fn installer_for_tests() -> JitCodeInstaller {
  JitCodeInstaller(fn(target) {
    match target {
      External(symbol) if symbol.name == "wasm.runtime.host_log" =>
        Some(0x0000000100000000L)
      _ => None
    }
  })
}

///|
fn install_error_for_tests(
  installer : JitCodeInstaller,
  loaded : LoadedArtifact,
  failure : InstallFailurePoint,
) -> JitInstallError {
  try install_artifact_with_failure(installer, loaded, failure~) catch {
    error => error
  } noraise {
    _ => abort("expected installation to fail")
  }
}

///|
test "artifact installer rolls every failed phase back before publication" {
  let artifact = loader_artifact()
  let loaded = verify_artifact(artifact, loader_compatibility(artifact))
  let installer = installer_for_tests()
  let baseline = executable_mapping_count()
  let errors = [
    install_error_for_tests(installer, loaded, Resolution),
    install_error_for_tests(installer, loaded, Allocation),
    install_error_for_tests(installer, loaded, Relocation),
    install_error_for_tests(installer, loaded, Registration),
    install_error_for_tests(installer, loaded, Protection),
    install_error_for_tests(installer, loaded, Publication),
  ]
  debug_inspect(
    (errors, baseline, executable_mapping_count()),
    content=(
      #|(
      #|  [
      #|    ResolutionFailed(kind="injected", name="resolution"),
      #|    AllocationFailed(function_index=1),
      #|    RelocationFailed(function_index=1, message="injected failure"),
      #|    RegistrationFailed(function_index=1, message="injected failure"),
      #|    ProtectionFailed(function_index=1),
      #|    PublicationFailed(message="injected failure"),
      #|  ],
      #|  0,
      #|  0,
      #|)
    ),
  )
}

///|
test "resolve same-named data and external targets once per kind" {
  let mut calls = 0L
  let installer = JitCodeInstaller(_ => {
    calls += 1
    Some(calls)
  })
  let resolved = Map([])
  let external = @code_object.RelocationTarget::External(
    ExternalSymbol("shared"),
  )
  let data = @code_object.RelocationTarget::Data(DataSymbol("shared"))
  let first = resolve_target_before_allocation(installer, resolved, external)
  let second = resolve_target_before_allocation(installer, resolved, data)
  let cached = resolve_target_before_allocation(installer, resolved, external)
  debug_inspect((first, second, cached, calls), content="(1, 2, 1, 2)")
}

///|
test "artifact installer reports real resolution and registration failures" {
  let artifact = loader_artifact()
  let compatibility = loader_compatibility(artifact)
  let unresolved = JitCodeInstaller(fn(_) { None })
  let resolution_error = try
    unresolved.install(verify_artifact(artifact, compatibility))
  catch {
    error => error
  } noraise {
    _ => abort("expected unresolved import to fail")
  }
  let invalid_entry = {
    ..artifact,
    functions: artifact.functions.map(function => {
      ..function,
      entry_offset: 4096,
    }),
  }
  let registration_error = try
    installer_for_tests().install(verify_artifact(invalid_entry, compatibility))
  catch {
    error => error
  } noraise {
    _ => abort("expected invalid entry metadata to fail")
  }
  debug_inspect(
    (resolution_error, registration_error, executable_mapping_count()),
    content=(
      #|(
      #|  ResolutionFailed(kind="external", name="wasm.runtime.host_log"),
      #|  RegistrationFailed(
      #|    function_index=1,
      #|    message="entry offset is outside linked code",
      #|  ),
      #|  0,
      #|)
    ),
  )
}

///|
test "artifact installer preserves a committed installation after later failure" {
  let artifact = loader_artifact()
  let loaded = verify_artifact(artifact, loader_compatibility(artifact))
  let installer = installer_for_tests()
  let installed = installer.install(loaded)
  let before = executable_mapping_count()
  let error = install_error_for_tests(installer, loaded, Publication)
  guard installer.current() is Some(current) else {
    fail("expected committed installation to remain published")
  }
  debug_inspect(
    (
      error,
      before,
      executable_mapping_count(),
      installation_snapshot(installed),
      installation_snapshot(current),
    ),
    content=(
      #|(
      #|  PublicationFailed(message="injected failure"),
      #|  1,
      #|  1,
      #|  {
      #|    imports: [{ function_index: 0, symbol: "wasm.runtime.host_log" }],
      #|    functions: [
      #|      {
      #|        function_index: 1,
      #|        symbol: "wasm.function.1",
      #|        code_size: 20,
      #|        entry_offset: 0,
      #|        source_count: 1,
      #|        trap_count: 1,
      #|        safepoint_count: 1,
      #|        unwind_count: 1,
      #|      },
      #|    ],
      #|  },
      #|  {
      #|    imports: [{ function_index: 0, symbol: "wasm.runtime.host_log" }],
      #|    functions: [
      #|      {
      #|        function_index: 1,
      #|        symbol: "wasm.function.1",
      #|        code_size: 20,
      #|        entry_offset: 0,
      #|        source_count: 1,
      #|        trap_count: 1,
      #|        safepoint_count: 1,
      #|        unwind_count: 1,
      #|      },
      #|    ],
      #|  },
      #|)
    ),
  )
}

///|
test "live and decoded artifacts use the same installer transaction" {
  let artifact = loader_artifact()
  let compatibility = loader_compatibility(artifact)
  let live = verify_artifact(artifact, compatibility)
  let decoded = load_artifact(@artifact.encode(artifact), compatibility)
  let installer = installer_for_tests()
  debug_inspect(
    (
      installation_snapshot(installer.install(live)),
      installation_snapshot(installer.install(decoded)),
    ),
    content=(
      #|(
      #|  {
      #|    imports: [{ function_index: 0, symbol: "wasm.runtime.host_log" }],
      #|    functions: [
      #|      {
      #|        function_index: 1,
      #|        symbol: "wasm.function.1",
      #|        code_size: 20,
      #|        entry_offset: 0,
      #|        source_count: 1,
      #|        trap_count: 1,
      #|        safepoint_count: 1,
      #|        unwind_count: 1,
      #|      },
      #|    ],
      #|  },
      #|  {
      #|    imports: [{ function_index: 0, symbol: "wasm.runtime.host_log" }],
      #|    functions: [
      #|      {
      #|        function_index: 1,
      #|        symbol: "wasm.function.1",
      #|        code_size: 20,
      #|        entry_offset: 0,
      #|        source_count: 1,
      #|        trap_count: 1,
      #|        safepoint_count: 1,
      #|        unwind_count: 1,
      #|      },
      #|    ],
      #|  },
      #|)
    ),
  )
}

///|
test "code placement uses only page slack and releases the original mapping" {
  // 64 KiB ends on a page boundary on all supported hosts. Try an exact
  // fit, one byte too many, and an image with no room for an offset.
  let mappings = executable_mapping_count()
  for (size, offset) in [(65536 - 256, 256L), (65536 - 255, 0L), (65536, 0L)] {
    let quota = @jit_ffi.Quota(size.to_int64())
    let code = ExecCode::try_stage(
      size,
      offset_hint=0xFFFF0100U,
      reservation=reserve_code(Some(quota), size),
    ).unwrap()
    let start = code.ptr()
    assert_eq(start % 4096L, offset)
    assert_eq(executable_mapping_count(), mappings + 1)
    assert_eq(quota.used(), size.to_int64())
    assert_true(code.finalize(Some(FixedArray::make(size, b'\x00'))))
    assert_eq(code.ptr(), start)
    assert_true(code.release())
    assert_eq(code.ptr(), 0L)
    assert_eq(quota.used(), 0L)
    assert_eq(executable_mapping_count(), mappings)
  }
}

///|
test "executable quota admits before staging and preserves published code on denial" {
  let artifact = loader_artifact()
  let loaded = verify_artifact(artifact, loader_compatibility(artifact))
  fn installer(quota : @jit_ffi.Quota) -> JitCodeInstaller {
    JitCodeInstaller(
      fn(target) {
        match target {
          External(symbol) if symbol.name == "wasm.runtime.host_log" =>
            Some(0x0000000100000000L)
          _ => None
        }
      },
      code_quota=Some(quota),
    )
  }
  let probe = @jit_ffi.Quota(100000L)
  let measured = installer(probe).install(loaded)
  let units = probe.used()
  assert_true(units > 0L)
  measured.release()
  assert_eq(probe.used(), 0L)
  let insufficient = @jit_ffi.Quota(units - 1L)
  let mappings = executable_mapping_count()
  try installer(insufficient).install(loaded) catch {
    CodeQuotaExceeded => ()
    error => fail("\{Repr(error)}")
  } noraise {
    _ => fail("code was staged beyond its quota")
  }
  assert_eq(insufficient.used(), 0L)
  assert_eq(executable_mapping_count(), mappings)
  let exact = @jit_ffi.Quota(units)
  let owner = installer(exact)
  let published = owner.install(loaded)
  let entry = published.functions()[0].entry_address()
  try owner.install(loaded) catch {
    CodeQuotaExceeded => ()
    error => fail("\{Repr(error)}")
  } noraise {
    _ => fail("replacement exceeded peak code allowance")
  }
  assert_eq(exact.used(), units)
  assert_eq(owner.current().unwrap().functions()[0].entry_address(), entry)
  published.release()
  assert_eq(exact.used(), 0L)
  install_error_for_tests(owner, loaded, Publication) |> ignore
  assert_eq(exact.used(), 0L)
  let replacement = owner.install(loaded)
  assert_eq(exact.used(), units)
  replacement.release()
  assert_eq(exact.used(), 0L)
}

///|
test "mapped writes match both target linkers for shared veneers and distinct addends" {
  let template = loader_artifact().functions[0]
  let symbol = template.relocations[0].target
  let near = @code_object.RelocationTarget::Data(DataSymbol("near"))
  let base = 0x10000L
  let resolved = Map([(symbol, 0x100000000L), (near, base + 0x1234L)])
  for arm in [true, false] {
    let code = Array::make(65536, b'\x00')
    let kind : @code_object.RelocationKind = if arm {
      AArch64Call26
    } else {
      X64PcRelative32
    }
    let relocations : Array[@code_object.Relocation] = [
      Relocation(0, kind, symbol),
      Relocation(4, if arm { AArch64Jump26 } else { kind }, symbol),
      Relocation(8, kind, symbol, addend=4L),
      Relocation(12, Absolute64, near),
    ]
    if arm {
      code[3] = b'\x94'
      code[7] = b'\x14'
      code[11] = b'\x94'
      code[23] = b'\x90'
      code[27] = b'\x91'
      relocations.push(Relocation(20, AArch64Page21, near))
      relocations.push(Relocation(24, AArch64PageOffset12, near))
    }
    let f = { ..template, code, relocations, }
    let layout = @artifact.image_layout([f]).unwrap()
    let object = @code_object.build(
      if arm {
        AArch64
      } else {
        X64
      },
      code,
      relocations~,
    )
    let expected = if arm {
      @aarch64_target.prepare_aarch64_link(object).link(base, target => {
        resolved.get(target)
      })
    } else {
      @x64_target.prepare_x64_link(object).link(base, target => {
        resolved.get(target)
      })
    }
    let plan = prepare_body_link(object, 1)
    assert_eq(plan.size, expected.length())
    assert_true(plan.link(1, base, target => resolved.get(target)) == expected)
    assert_eq(layout.lengths[0], expected.length())
    let patched = Array::make(expected.length(), b'\x00')
    code[:].blit_to(patched)
    let mut written = 0
    patch_mapped_function(
      f,
      base,
      layout.veneer_offsets[0],
      resolved,
      at => code[at + 3].to_uint() << 24,
      (at, value, width) => {
        written += width
        for i in 0..<width {
          patched[at + i] = (value >> (8 * i)).to_byte()
        }
      },
    )
    assert_true(written < 100)
    assert_true(patched == expected)
  }
}

///|
async test "private mapped fixups preserve the file and release quota on rollback" {
  let dir = @fs.tmpdir(prefix="wasmoon-fixups-")
  defer @fs.remove(dir, recursive=true)
  let path = dir + "/image.cwasm"
  let a = loader_artifact()
  // Use the largest file mapping granularity for this non-executed fixture.
  let manifest = {
    ..a.manifest,
    target: { ..a.manifest.target, operating_system_abi: WindowsMsvc, },
  }
  let a = { ..a, manifest, }
  let bytes = @artifact.encode(a)
  @fs.write_binary(path, bytes)
  let loaded = @loader.load_artifact_file(path, loader_compatibility(a)).unwrap()
  assert_true(loaded.metadata.functions[0].code.is_empty())
  assert_eq(loaded.artifact(), a)
  assert_eq(loaded.code_objects()[0].code(), a.functions[0].code)
  let quota = @jit_ffi.Quota(20L)
  let installer = JitCodeInstaller(
    _ => Some(0x100000000L),
    code_quota=Some(quota),
  )
  let before = executable_mapping_count()
  for point in [Allocation, Relocation, Registration, Protection, Publication] {
    install_error_for_tests(installer, loaded, point) |> ignore
    assert_eq(quota.used(), 0L)
    assert_eq(executable_mapping_count(), before)
    assert_true(installer.current() is None)
  }
  let installed = installer.install(loaded)
  defer installed.release()
  assert_eq(quota.used(), 20L)
  assert_eq(executable_mapping_count(), before + 1)
  assert_eq(@fs.read_binary(path), bytes)
}

///|
test "artifact functions share one compact mapping and retain logical code quota" {
  let original = loader_artifact()
  let first = original.functions[0]
  let second = {
    ..first,
    identity: {
      ..first.identity,
      function_index: 2,
      symbol: CodeSymbol("wasm.function.2"),
    },
  }
  let artifact = { ..original, functions: [first, second], }
  let loaded = verify_artifact(artifact, loader_compatibility(artifact))
  let quota = @jit_ffi.Quota(40L)
  let owner = JitCodeInstaller(
    fn(_) { Some(0x0000000100000000L) },
    code_quota=Some(quota),
  )
  let before = executable_mapping_count()
  let installed = owner.install(loaded)
  defer installed.release()
  assert_eq(executable_mapping_count(), before + 1)
  assert_eq(quota.used(), 40L)
  let functions = installed.functions()
  let distance = functions[1].entry_address() - functions[0].entry_address()
  assert_true(
    distance >= functions[0].code_size.to_int64() &&
    distance <= functions[0].code_size.to_int64() + 63L,
  )
  installed.release()
  assert_eq(quota.used(), 0L)
  assert_eq(executable_mapping_count(), before)
}
