///|
using @artifact_test_support {loader_artifact, loader_compatibility}

///|
test "artifact loader rejects a mismatched or overflowing context shape" {
  let original = loader_artifact()
  let shaped = {
    ..original,
    manifest: { ..original.manifest, context_shape: Module(2, 1, 0), },
  }
  debug_inspect(
    compatibility_error(shaped, loader_compatibility(original)),
    content="ContextLayoutMismatch",
  )
  let loaded = load_artifact(
    @artifact.encode(shaped),
    loader_compatibility(shaped),
  )
  assert_true(loaded.context_layout is Some(_))
  let invalid = {
    ..original,
    manifest: { ..original.manifest, context_shape: Module(2147483647, 0, 0), },
  }
  debug_inspect(
    compatibility_error(invalid, loader_compatibility(invalid)),
    content="ContextLayoutMismatch",
  )
}

///|
fn compatibility_error(
  artifact : @artifact.Artifact,
  compatibility : ArtifactCompatibility,
) -> ArtifactIncompatible {
  try verify_artifact_compatibility(artifact, compatibility) catch {
    error => error
  } noraise {
    _ => abort("expected artifact incompatibility")
  }
}

///|
fn load_error(
  bytes : Bytes,
  compatibility : ArtifactCompatibility,
) -> ArtifactLoadError {
  try load_artifact(bytes, compatibility) catch {
    error => error
  } noraise {
    _ => abort("expected artifact loading to fail")
  }
}

///|
test "artifact loader returns verified code objects without linking" {
  let artifact = loader_artifact()
  let loaded = load_artifact(
    @artifact.encode(artifact),
    loader_compatibility(artifact),
  )
  debug_inspect(
    loaded.code_objects()[0],
    content=(
      #|{
      #|  inline_data: [],
      #|  architecture: AArch64,
      #|  code: [0x00, 0x00, 0x00, 0x94],
      #|  relocations: [
      #|    {
      #|      offset: 0,
      #|      kind: AArch64Call26,
      #|      target: External({ name: "wasm.runtime.host_log" }),
      #|      addend: 0,
      #|    },
      #|  ],
      #|  sources: [
      #|    {
      #|      offset: 0,
      #|      length: 0,
      #|      source: {
      #|        file: "answer.wasm",
      #|        line: 12,
      #|        column: 4,
      #|        byte_offset: None,
      #|        inline_origin: None,
      #|      },
      #|    },
      #|  ],
      #|  traps: [
      #|    {
      #|      offset: 0,
      #|      reason: User(7),
      #|      source: Some(
      #|        {
      #|          file: "answer.wasm",
      #|          line: 12,
      #|          column: 4,
      #|          byte_offset: None,
      #|          inline_origin: None,
      #|        },
      #|      ),
      #|    },
      #|  ],
      #|  safepoints: [
      #|    {
      #|      offset: 0,
      #|      kind: GcAndCancellation,
      #|      roots: [Stack(offset=8, ty=GcRef64)],
      #|      source: Some(
      #|        {
      #|          file: "answer.wasm",
      #|          line: 12,
      #|          column: 4,
      #|          byte_offset: None,
      #|          inline_origin: None,
      #|        },
      #|      ),
      #|      stack_map: Some({ id: 0, argument_root_count: 1 }),
      #|    },
      #|  ],
      #|  unwind: [{ offset: 4, operation: StackAlloc(size=16) }],
      #|}
    ),
  )
}

///|
test "artifact compatibility reports exact mismatch causes" {
  let artifact = loader_artifact()
  let expected = loader_compatibility(artifact)
  debug_inspect(
    [
      compatibility_error(artifact, { ..expected, available_cpu_features: [], }),
      compatibility_error(artifact, {
        ..expected,
        target: { ..expected.target, operating_system_abi: LinuxGnu, },
      }),
      compatibility_error(artifact, { ..expected, jit_abi_version: 4, }),
      compatibility_error(artifact, {
        ..expected,
        codegen_revision: "different",
      }),
      compatibility_error(artifact, {
        ..expected,
        module_identity: { ..expected.module_identity, name: "other", },
      }),
      compatibility_error(artifact, {
        ..expected,
        policy: { ..expected.policy, debug_info: false, },
      }),
    ],
    content=(
      #|[
      #|  MissingCpuFeature(name="neon"),
      #|  TargetMismatch(
      #|    expected={
      #|      architecture: AArch64,
      #|      operating_system_abi: LinuxGnu,
      #|      endianness: Little,
      #|      pointer_width: Bits64,
      #|    },
      #|    actual={
      #|      architecture: AArch64,
      #|      operating_system_abi: MacOS,
      #|      endianness: Little,
      #|      pointer_width: Bits64,
      #|    },
      #|  ),
      #|  JitAbiVersionMismatch(expected=4, actual=3),
      #|  CodegenRevisionMismatch(
      #|    expected="different",
      #|    actual="legacy-codegen-1",
      #|  ),
      #|  ModuleIdentityMismatch(
      #|    expected={
      #|      name: "other",
      #|      source_digest: sha256:1111111111111111111111111111111111111111111111111111111111111111,
      #|      semantic_features_digest: sha256:2222222222222222222222222222222222222222222222222222222222222222,
      #|    },
      #|    actual={
      #|      name: "answer",
      #|      source_digest: sha256:1111111111111111111111111111111111111111111111111111111111111111,
      #|      semantic_features_digest: sha256:2222222222222222222222222222222222222222222222222222222222222222,
      #|    },
      #|  ),
      #|  CompilationPolicyMismatch(
      #|    expected={
      #|      code_model: Small,
      #|      call_binding: DirectBody,
      #|      nan_canonicalization: false,
      #|      cancellation_safepoints: true,
      #|      debug_info: false,
      #|    },
      #|    actual={
      #|      code_model: Small,
      #|      call_binding: DirectBody,
      #|      nan_canonicalization: false,
      #|      cancellation_safepoints: true,
      #|      debug_info: true,
      #|    },
      #|  ),
      #|]
    ),
  )
}

///|
test "artifact identity verification rejects unknown symbols" {
  let artifact = loader_artifact()
  let unknown_target = @native.ExternalSymbol("unknown.runtime")
  let function = artifact.functions[0]
  let malformed : @artifact.Artifact = {
    ..artifact,
    functions: [
      {
        ..function,
        relocations: [Relocation(0, AArch64Call26, External(unknown_target))],
      },
    ],
  }
  let error = try
    verify_artifact_identities(malformed, loader_compatibility(malformed))
  catch {
    error => error
  } noraise {
    _ => abort("expected unknown symbol rejection")
  }
  debug_inspect(
    error,
    content="UnknownSymbol(kind=\"external\", name=\"unknown.runtime\")",
  )
}

///|
test "artifact loader propagates code object verification" {
  let artifact = loader_artifact()
  let function = artifact.functions[0]
  let malformed : @artifact.Artifact = {
    ..artifact,
    functions: [{ ..function, code: [b'\x00', b'\x00', b'\x00', b'\x00'], }],
  }
  let decoded = @artifact.decode(@artifact.encode(malformed))
  let error = try build_verified_code_objects(decoded) catch {
    error => error
  } noraise {
    _ => abort("expected code object verification failure")
  }
  debug_inspect(
    error,
    content=(
      #|InvalidRelocation(
      #|  index=0,
      #|  message="kind, alignment, or range does not match the code object",
      #|)
    ),
  )
}

///|
test "artifact loader preserves structured failure classes" {
  let artifact = loader_artifact()
  let compatibility = loader_compatibility(artifact)
  let bad_magic_bytes : Array[Byte] = []
  bad_magic_bytes.push_iter(@artifact.encode(artifact).iter())
  bad_magic_bytes[0] = b'x'
  let bad_magic = Bytes::from_array(bad_magic_bytes)
  let function = artifact.functions[0]
  let malformed_code : @artifact.Artifact = {
    ..artifact,
    functions: [{ ..function, code: [b'\x00', b'\x00', b'\x00', b'\x00'], }],
  }
  debug_inspect(
    [
      load_error(bad_magic, compatibility),
      load_error(@artifact.encode(artifact), {
        ..compatibility,
        available_cpu_features: [],
      }),
      load_error(@artifact.encode(malformed_code), compatibility),
    ],
    content=(
      #|[
      #|  DecodeFailed(cause=BadMagic),
      #|  Incompatible(cause=MissingCpuFeature(name="neon")),
      #|  CodeObjectInvalid(
      #|    cause=InvalidRelocation(
      #|      index=0,
      #|      message="kind, alignment, or range does not match the code object",
      #|    ),
      #|  ),
      #|]
    ),
  )
}

///|
test "artifact indices cannot overflow native metadata extents" {
  let original = loader_artifact()
  for index in [-1, 1_100_000, 2147483647] {
    let function = original.functions[0]
    let invalid = {
      ..original,
      functions: [
        {
          ..function,
          identity: { ..function.identity, function_index: index, },
        },
      ],
    }
    let rejected = try
      verify_artifact(invalid, loader_compatibility(invalid))
    catch {
      Incompatible(cause=InvalidFunctionIndex(index=actual)) => actual == index
      _ => false
    } noraise {
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "artifact identity indices keep forward code and external targets distinct" {
  let artifact = loader_artifact()
  let first = artifact.functions[0]
  let second_name = "wasm.function.2"
  let second = {
    ..first,
    identity: {
      ..first.identity,
      function_index: 2,
      symbol: CodeSymbol(second_name),
    },
    relocations: [],
  }
  let forward = {
    ..first,
    relocations: [Relocation(0, AArch64Call26, Code(CodeSymbol(second_name)))],
  }
  let compatibility = loader_compatibility(artifact)
  verify_artifact_identities(
    { ..artifact, functions: [forward, second], },
    compatibility,
  )
  let wrong_namespace = {
    ..first,
    relocations: [
      Relocation(0, AArch64Call26, External(ExternalSymbol(second_name))),
    ],
  }
  let result = Ok(
    verify_artifact_identities(
      { ..artifact, functions: [wrong_namespace, second], },
      compatibility,
    ),
  ) catch {
    error => Err(error)
  }
  assert_true(
    result is Err(UnknownSymbol(kind="external", name="wasm.function.2")),
  )
}

///|
test "record limits allow a selectively compiled function at a higher source index" {
  let original = loader_artifact()
  let function = original.functions[0]
  let sparse = {
    ..original,
    imports: [],
    functions: [
      {
        ..function,
        identity: { ..function.identity, function_index: 9, },
        relocations: [],
      },
    ],
  }
  let limits = {
    ..@artifact.DecodeLimits::default(),
    max_imports: 0,
    max_functions: 1,
    max_function_slots: 10,
  }
  let compatibility = loader_compatibility(sparse)
  load_artifact(@artifact.encode(sparse), compatibility, limits~) |> ignore
  verify_artifact(sparse, compatibility, limits~) |> ignore
  try
    verify_artifact(sparse, compatibility, limits={
      ..limits,
      max_function_slots: 9,
    })
  catch {
    Incompatible(cause=InvalidFunctionIndex(index=9)) => ()
    error => raise error
  } noraise {
    _ => fail("expected the source function index to exceed the slot limit")
  }
}

///|
test "tiered assembly uses the verified body and checks the new import set" {
  let a = loader_artifact()
  let compatibility = loader_compatibility(a)
  let loaded = verify_artifact(a, compatibility)
  let object = loaded.code_objects[0]
  let index = a.functions[0].identity.function_index
  let bodies = Map([(index, object)])
  a.functions[0].code.clear()
  a.functions[0].relocations.clear()
  let selected = assemble_tiered_image(a, compatibility, bodies)
  assert_true(physical_equal(selected.code_objects[0], object))
  assert_eq(selected.metadata, loader_artifact())
  try
    assemble_tiered_image({ ..a, imports: [], }, compatibility, bodies)
  catch {
    Incompatible(_) => ()
    _ => fail("expected a symbol error")
  } noraise {
    _ => fail("missing import accepted")
  }
}

///|
test "tiered decoding rejects a bad cold digest before reading diagnostics" {
  let bytes = @artifact.encode(loader_artifact())
  let (_, layout) = @artifact.decode_tiered_image(bytes)
  assert_true(layout.cold_sources_size > 0)
  let damaged = bytes.to_array()
  let offset = layout.hot_metadata_size
  damaged[offset] = damaged[offset] ^ b'\xff'
  try @artifact.decode_tiered_image(Bytes::from_array(damaged)) catch {
    InvalidValue(field="artifact.cold_sources.digest", ..) => ()
    _ => fail("cold data decoded before digest verification")
  } noraise {
    _ => fail("corrupt tiered image accepted")
  }
}
