///|
fn decode_result(
  bytes : Bytes,
  limits~ : @artifact.DecodeLimits = @artifact.DecodeLimits::default(),
) -> @artifact.ArtifactDecodeError? {
  try {
    @artifact.decode(bytes, limits~) |> ignore
    None
  } catch {
    error => Some(error)
  }
}

///|
fn decode_error(
  bytes : Bytes,
  limits~ : @artifact.DecodeLimits = @artifact.DecodeLimits::default(),
) -> @artifact.ArtifactDecodeError {
  match decode_result(bytes, limits~) {
    Some(error) => error
    None => abort("expected artifact decoding to fail")
  }
}

///|
fn replace_i64_payload(
  bytes : Bytes,
  old_value : Int64,
  new_value : Int64,
) -> Bytes {
  let result = bytes.to_array()
  let old_bits = old_value.reinterpret_as_uint64()
  let new_bits = new_value.reinterpret_as_uint64()
  let mut replaced = 0
  for start in 0..<(result.length() - 7) {
    let mut matches = true
    for shift in 0..<8 {
      if result[start + shift] != ((old_bits >> (shift * 8)) & 0xFFUL).to_byte() {
        matches = false
      }
    }
    if matches {
      for shift in 0..<8 {
        result[start + shift] = ((new_bits >> (shift * 8)) & 0xFFUL).to_byte()
      }
      replaced += 1
    }
  }
  if replaced != 1 {
    abort("expected exactly one signed metadata payload")
  }
  Bytes::from_array(result)
}

///|
fn artifact_with_signed_metadata_markers() -> @artifact.Artifact {
  let artifact = sample_artifact()
  let function = artifact.functions[0]
  let source = @native.SourceLocation("signed-metadata.wasm", 1, 1)
  {
    ..artifact,
    functions: [
      {
        ..function,
        traps: [TrapSite(0, User(0x11111111), source~)],
        safepoints: [
          SafepointSite(0, Gc, [Stack(offset=0x22222222, ty=GcRef64)], source~),
        ],
        unwind: [
          UnwindDirective(0, SetFramePointer(Int, 29, cfa_offset=0x33333333)),
          UnwindDirective(0, SaveRegister(Int, 30, cfa_offset=0x44444444)),
        ],
      },
    ],
  }
}

///|
test "codec round-trips every artifact field" {
  let artifact = sample_artifact()
  let encoded = @artifact.encode(artifact)
  let decoded = @artifact.decode(encoded)
  assert_eq(decoded, artifact)
}

///|
test "decoder shares identical file names and validates changed bytes" {
  let original = sample_artifact()
  let first = @native.SourceLocation("源-a.wasm", 1, 2)
  let second = @native.SourceLocation("源-b.wasm", 3, 4)
  let artifact = {
    ..original,
    functions: [
      {
        ..original.functions[0],
        sources: [
          SourceSite(0, first),
          SourceSite(1, { ..first, line: 2, }),
          SourceSite(2, second),
          SourceSite(3, second),
        ],
      },
    ],
  }
  let encoded = @artifact.encode(artifact)
  let decoded = @artifact.decode(encoded)
  assert_eq(decoded, artifact)
  let sources = decoded.functions[0].sources
  assert_true(physical_equal(sources[0].source.file, sources[1].source.file))
  let suffix = b"-a.wasm"
  let duplicate = encoded.rev_find(suffix[:]).unwrap()
  let line = duplicate + suffix.length()
  assert_true(
    decode_error(encoded[:line].to_owned())
    is Truncated(field="function.source.line", ..),
  )
  let broken = encoded.to_array()
  broken[duplicate + 1] = b'\xFF'
  assert_true(
    decode_error(Bytes::from_array(broken))
    is InvalidUtf8(field="function.source.file"),
  )
}

///|
test "decoder returns structured format errors" {
  let encoded = @artifact.encode(sample_artifact())
  let bad_magic = encoded.to_array()
  bad_magic[0] = b'x'
  let old_version = encoded.to_array()
  old_version[4] = b'\x08'
  let unknown_architecture = encoded.to_array()
  unknown_architecture[12] = b'\xFF'
  let excessive_feature_count = encoded.to_array()
  for index in 16..<20 {
    excessive_feature_count[index] = b'\xFF'
  }
  let invalid_utf8 = encoded.to_array()
  invalid_utf8[24] = b'\xFF'
  let trailing = encoded.to_array()
  trailing.push(b'\x00')
  let artifact = sample_artifact()
  let function = artifact.functions[0]
  let invalid_entry : @artifact.Artifact = {
    ..artifact,
    functions: [{ ..function, entry_offset: function.code.length(), }],
  }
  debug_inspect(
    [
      decode_error(Bytes::from_array(bad_magic)),
      decode_error(Bytes::from_array(old_version)),
      decode_error(Bytes::from_array(unknown_architecture)),
      decode_error(Bytes::from_array(excessive_feature_count)),
      decode_error(Bytes::from_array(invalid_utf8)),
      decode_error(Bytes::from_array(trailing)),
      decode_error(@artifact.encode(invalid_entry)),
    ],
    content=(
      #|[
      #|  BadMagic,
      #|  UnsupportedVersion(version=8),
      #|  InvalidTag(field="manifest.target.architecture", tag=255),
      #|  InvalidValue(
      #|    field="manifest.required_cpu_features.length",
      #|    message="unsigned 32-bit value exceeds the host Int range",
      #|  ),
      #|  InvalidUtf8(field="manifest.required_cpu_features.name"),
      #|  TrailingBytes(count=1),
      #|  InvalidValue(
      #|    field="function.entry_offset",
      #|    message="offset is outside code or violates target instruction alignment",
      #|  ),
      #|]
    ),
  )
}

///|
test "decoder rejects signed metadata outside the host Int range" {
  let encoded = @artifact.encode(artifact_with_signed_metadata_markers())
  debug_inspect(
    [
      decode_error(replace_i64_payload(encoded, 0x11111111L, 0x80000000L)),
      decode_error(replace_i64_payload(encoded, 0x11111111L, -0x80000001L)),
      decode_error(replace_i64_payload(encoded, 0x22222222L, 0x80000000L)),
      decode_error(replace_i64_payload(encoded, 0x33333333L, 0x80000000L)),
      decode_error(replace_i64_payload(encoded, 0x44444444L, 0x80000000L)),
    ],
    content=(
      #|[
      #|  InvalidValue(
      #|    field="function.trap.reason.user",
      #|    message="signed 64-bit value exceeds the host Int range",
      #|  ),
      #|  InvalidValue(
      #|    field="function.trap.reason.user",
      #|    message="signed 64-bit value exceeds the host Int range",
      #|  ),
      #|  InvalidValue(
      #|    field="function.safepoint.root.stack_offset",
      #|    message="signed 64-bit value exceeds the host Int range",
      #|  ),
      #|  InvalidValue(
      #|    field="function.unwind.cfa_offset",
      #|    message="signed 64-bit value exceeds the host Int range",
      #|  ),
      #|  InvalidValue(
      #|    field="function.unwind.cfa_offset",
      #|    message="signed 64-bit value exceeds the host Int range",
      #|  ),
      #|]
    ),
  )
}

///|
test "decoder preserves signed metadata at the host Int boundaries" {
  let encoded = @artifact.encode(artifact_with_signed_metadata_markers())
  let encoded = replace_i64_payload(encoded, 0x11111111L, -0x80000000L)
  let encoded = replace_i64_payload(encoded, 0x22222222L, 0x7FFFFFFFL)
  let encoded = replace_i64_payload(encoded, 0x33333333L, -0x80000000L)
  let encoded = replace_i64_payload(encoded, 0x44444444L, 0x7FFFFFFFL)
  let decoded = @artifact.decode(encoded)
  debug_inspect(
    (
      decoded.functions[0].traps[0].reason,
      decoded.functions[0].safepoints[0].roots[0],
      decoded.functions[0].unwind.map(directive => directive.operation),
    ),
    content=(
      #|(
      #|  User(-2147483648),
      #|  Stack(offset=2147483647, ty=GcRef64),
      #|  [
      #|    SetFramePointer(Int, 29, cfa_offset=-2147483648),
      #|    SaveRegister(Int, 30, cfa_offset=2147483647),
      #|  ],
      #|)
    ),
  )
}

///|
test "decoder enforces every variable-length resource class" {
  let encoded = @artifact.encode(sample_artifact())
  let defaults = @artifact.DecodeLimits::default()
  debug_inspect(
    [
      decode_error(encoded, limits={
        ..defaults,
        max_artifact_bytes: encoded.length() - 1,
      }),
      decode_error(encoded, limits={ ..defaults, max_cpu_features: 0, }),
      decode_error(encoded, limits={ ..defaults, max_string_bytes: 3, }),
      decode_error(encoded, limits={ ..defaults, max_imports: 0, }),
      decode_error(encoded, limits={ ..defaults, max_signature_values: 0, }),
      decode_error(encoded, limits={ ..defaults, max_functions: 0, }),
      decode_error(encoded, limits={
        ..defaults,
        max_code_bytes_per_function: 3,
      }),
      decode_error(encoded, limits={ ..defaults, max_total_code_bytes: 3, }),
      decode_error(encoded, limits={
        ..defaults,
        max_relocations_per_function: 0,
      }),
      decode_error(encoded, limits={ ..defaults, max_sources_per_function: 0, }),
      decode_error(encoded, limits={ ..defaults, max_traps_per_function: 0, }),
      decode_error(encoded, limits={
        ..defaults,
        max_safepoints_per_function: 0,
      }),
      decode_error(encoded, limits={ ..defaults, max_roots_per_safepoint: 0, }),
      decode_error(encoded, limits={
        ..defaults,
        max_unwind_directives_per_function: 0,
      }),
    ],
    content=(
      #|[
      #|  ArtifactTooLarge(size=16404, limit=16403),
      #|  LimitExceeded(
      #|    field="manifest.required_cpu_features.length",
      #|    count=1,
      #|    limit=0,
      #|  ),
      #|  LimitExceeded(
      #|    field="manifest.required_cpu_features.name.length",
      #|    count=4,
      #|    limit=3,
      #|  ),
      #|  LimitExceeded(field="artifact.imports.length", count=1, limit=0),
      #|  LimitExceeded(
      #|    field="import.signature.params.length",
      #|    count=1,
      #|    limit=0,
      #|  ),
      #|  LimitExceeded(field="artifact.functions.length", count=1, limit=0),
      #|  LimitExceeded(field="function.code.length", count=4, limit=3),
      #|  LimitExceeded(field="artifact.total_code_bytes", count=4, limit=3),
      #|  LimitExceeded(field="function.relocations.length", count=1, limit=0),
      #|  LimitExceeded(field="function.sources.length", count=1, limit=0),
      #|  LimitExceeded(field="function.traps.length", count=1, limit=0),
      #|  LimitExceeded(field="function.safepoints.length", count=1, limit=0),
      #|  LimitExceeded(
      #|    field="function.safepoint.roots.length",
      #|    count=1,
      #|    limit=0,
      #|  ),
      #|  LimitExceeded(field="function.unwind.length", count=1, limit=0),
      #|]
    ),
  )
}

///|
test "every proper encoded prefix is rejected as truncated" {
  let encoded = @artifact.encode(sample_artifact())
  for length in 0..<encoded.length() {
    assert_true(decode_result(encoded[:length].to_owned()) is Some(_))
  }
}

///|
test "mapped decoding bounds the image before reading any function bytes" {
  let a = sample_artifact()
  let raw = @artifact.encode(a)
  let reads = []
  fn decode(
    data : Bytes,
  ) -> @artifact.Artifact raise @artifact.ArtifactDecodeError {
    let (metadata, _) = @artifact.decode_mapped(data.length().to_int64(), (
      offset,
      count,
    ) => {
      reads.push((offset, count))
      data.exact_view(start=offset, end=offset + count).to_owned()
    })
    metadata
  }
  let bad_extent = raw.to_array()
  bad_extent[8] = 0
  bad_extent[9] = 0
  for
    data in [
      Bytes::from_array(bad_extent),
      raw[:raw.length() - 1].to_owned(),
      raw + b"x",
    ] {
    try decode(data) catch {
      InvalidValue(..) | Truncated(..) | TrailingBytes(..) => ()
      e => fail("\{Repr(e)}")
    } noraise {
      _ => fail("accepted an invalid image extent")
    }
  }
  assert_true(reads.all(r => r.0 == 0 && r.1 < 16384))
  reads.clear()
  assert_true(decode(raw).functions.all(f => f.code.is_empty()))
  assert_eq(reads[0], (0, 12))
  assert_eq(reads.length(), 2)
  assert_true(reads[1].1 < 16384)
}

///|
test "encoder rejects a non-SHA-256 digest width" {
  let artifact = sample_artifact()
  let invalid : @artifact.Artifact = {
    ..artifact,
    manifest: {
      ..artifact.manifest,
      module_identity: {
        ..artifact.manifest.module_identity,
        source_digest: { bytes: b"short", },
      },
    },
  }
  let result : Result[Bytes, @artifact.ArtifactEncodeError] = Ok(
    @artifact.encode(invalid),
  ) catch {
    error => Err(error)
  }
  debug_inspect(
    result,
    content=(
      #|Err(
      #|  InvalidArtifactField(
      #|    field="manifest.module_identity.source_digest",
      #|    message="expected exactly 32 SHA-256 bytes",
      #|  ),
      #|)
    ),
  )
}

///|
test "artifact roundtrip keeps bounded native ranges and original byte provenance" {
  let original = sample_artifact()
  let function_ = original.functions[0]
  let source = @native.SourceLocation(
    "input.wasm",
    0,
    0,
    byte_offset=Some(0x1234L),
    inline_origin=Some({
      function_index: 0,
      byte_offset: Some(17L),
      caller: Some({ function_index: 1, byte_offset: None, caller: None, }),
    }),
  )
  let updated = {
    ..original,
    functions: [
      {
        ..function_,
        sources: [SourceSite(0, source, length=4)],
        traps: [TrapSite(0, User(7), source~)],
        safepoints: [
          SafepointSite(
            function_.safepoints[0].offset,
            function_.safepoints[0].kind,
            function_.safepoints[0].roots,
            source~,
            stack_map?=function_.safepoints[0].stack_map,
          ),
        ],
      },
    ],
  }
  assert_eq(@artifact.decode(@artifact.encode(updated)), updated)
}

///|
test "source tags bound inline depth without wrapping" {
  let original = sample_artifact()
  let mut inline_origin : @native.InlineOrigin? = None
  for depth in 1..<=128 {
    inline_origin = Some({
      function_index: depth,
      byte_offset: None,
      caller: inline_origin,
    })
    if depth < 127 {
      continue
    }
    let site = @artifact.SourceSite(
      0,
      SourceLocation("nested", 0, 0, inline_origin~, byte_offset=Some(1L)),
      length=4,
    )
    let updated = {
      ..original,
      functions: [{ ..original.functions[0], sources: [site], }],
    }
    if depth == 127 {
      assert_eq(@artifact.decode(@artifact.encode(updated)), updated)
    } else {
      try @artifact.encode(updated) catch {
        InvalidArtifactField(message="too many inline frames", ..) => ()
        e => raise e
      } noraise {
        _ => fail("inline depth wrapped")
      }
    }
  }
}

///|
test "multiple functions with alignment padding and branch veneers round-trip" {
  let original = sample_artifact()
  let base = original.functions[0]
  let functions = Array::makei(8, i => {
    ..base,
    identity: { ..base.identity, function_index: i, },
  })
  let multi = { ..original, functions, }
  let layout = @artifact.image_layout(functions).unwrap()
  let encoded = @artifact.encode(multi)
  inspect(encoded.length() >= layout.size, content="true")
  inspect(@artifact.decode(encoded) == multi, content="true")
}
