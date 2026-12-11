///|
test "x64 scalar fused operations retain product and addend signs" {
  let abi = @x64.InternalAbi::new(
    7,
    12,
    [6, 2, 1, 8, 9],
    [0, 1, 2, 3, 4, 5, 6, 7],
    [0, 2, 1, 8, 9, 6, 7, 10],
    [0, 1, 2, 3, 4, 5, 6, 7],
  )
  let operations : Array[(@lowering.FloatTernaryOp, Byte)] = [
    (FusedMultiplyAdd, 0xA9),
    (FusedNegatedMultiplyAdd, 0xAD),
    (FusedMultiplySubtract, 0xAB),
    (FusedNegatedMultiplySubtract, 0xAF),
  ]
  let fma_features : @x64.X64Features = {
    ..@x64.X64Features::baseline(),
    avx: true,
    fma: true,
  }
  let types : Array[@native.ValueType] = [F32, F64]
  for ty in types {
    for (operation, expected_opcode) in operations {
      let session = @x64.DirectLoweringSession::new(
        "scalar_fused_signs",
        Platform,
        [ty, ty, ty],
        [ty],
        LoweringContext(abi),
        features=fma_features,
      )
      let builder = @lowering.DirectBuilder::new([ty, ty, ty], session.sink())
      let result = builder.emit_with_metadata(
        FloatTernary(operation),
        builder.parameters(),
        [ty],
        @lowering.InstructionMetadata::empty(),
      )
      builder.return_(result)
      builder.finish()
      let selected = session.finish_selected()
      let compiler = @x64.CompilationSession(features=fma_features)
      let (object, _) = compiler.compile_selected(selected)
      assert_eq(compiler.emitted_features(), fma_features)
      let code = object.code()
      let fused_opcodes : Array[Byte] = []
      for i in 0..<(code.length() - 4) {
        if code[i] == 0xC4 && (code[i + 1] & 0x1F) == 0x02 {
          fused_opcodes.push(code[i + 3])
        }
      }
      assert_eq(fused_opcodes, [expected_opcode])

      // Compiling selected FMA VCode without usable AVX + FMA3 must be rejected before emission.
      for
        insufficient in [
          @x64.X64Features::baseline(),
          { ..@x64.X64Features::baseline(), avx: true, },
          { ..@x64.X64Features::baseline(), fma: true, },
        ] {
        let rejected = try {
          let _ = @x64.CompilationSession(features=insufficient).compile_selected(
            selected,
          )
          false
        } catch {
          TargetValidationFailed(cause=InvalidInstruction(message~, ..)) =>
            message.contains("fma")
          _ => false
        }
        inspect(rejected, content="true")
      }
    }
  }

  // Relaxed vector FMA falls back to non-FMA multiply + add/sub when FMA3 or AVX is unavailable.
  let relaxed_baseline = @x64.DirectLoweringSession::new(
    "relaxed_fma_baseline",
    Platform,
    [V128, V128, V128],
    [V128],
    LoweringContext(abi),
  )
  let rb = @lowering.DirectBuilder::new(
    [V128, V128, V128],
    relaxed_baseline.sink(),
  )
  let rres = rb.emit_with_metadata(
    Vector(Relaxed(FusedMultiplyAdd(F32x4, FusedNegatedMultiplyAdd))),
    rb.parameters(),
    [V128],
    @lowering.InstructionMetadata::empty(),
  )
  rb.return_(rres)
  rb.finish()
  let baseline_compiler = @x64.CompilationSession()
  let (baseline_obj, _) = baseline_compiler.compile_selected(
    relaxed_baseline.finish_selected(),
  )
  assert_eq(baseline_compiler.emitted_features(), @x64.X64Features::baseline())
  let baseline_code = baseline_obj.code()
  let mut saw_fma_prefix = false
  for i in 0..<(baseline_code.length() - 4) {
    if baseline_code[i] == 0xC4 && (baseline_code[i + 1] & 0x1F) == 0x02 {
      saw_fma_prefix = true
    }
  }
  inspect(saw_fma_prefix, content="false")
}
