///|
const MIN_CACHED_INSTRUCTIONS : Int32 = 256

///|
/// Return the absolute index, original byte offset and cache identity of
/// each independently reusable scalar body in this compilation.
pub fn CompilationPlan::scalar_cache_keys(
  self : CompilationPlan,
  sources : Array[Array[@types.InstructionSource]],
) -> Array[(Int32, Int64, @artifact.ModuleIdentity)] {
  let code = self.code
  let manifest = self.manifest
  // Per-function feature usage is not recorded by the native compiler.
  // Reuse only baseline code so the module's emitted feature set stays exact.
  guard manifest.required_cpu_features.is_empty() &&
    sources.any(positions => positions.length() >= MIN_CACHED_INSTRUCTIONS) else {
    return []
  }
  let imports = @types.count_func_imports(code.imports)
  let scalar_globals = !code.imports.any(i => i.desc is Global(_)) &&
    code.globals.all(g => {
      g.init is [I32Const(_) | I64Const(_) | F32Const(_) | F64Const(_)]
    })
  let candidates : Array[
    (
      Int32,
      @types.FunctionCode,
      @types.FuncType,
      Array[@types.InstructionSource],
    ),
  ] = []
  for i, body in code.codes {
    guard sources.get(i) is Some(positions) &&
      positions.length() >= MIN_CACHED_INSTRUCTIONS &&
      !(self.mask is Some(selected) && !selected[i]) else {
      continue
    }
    let ty = code.validated_func_type_at(code.funcs[i])
    if @wasm_frontend.independent_scalar_body(body, ty, scalar_globals) {
      candidates.push((i, body, ty, positions))
    }
  }
  if candidates.is_empty() {
    return []
  }
  let layout = @types.Module()
  // Match the frontend's memory index space, including imported memories.
  for imp in code.imports {
    if imp.desc is Memory(memory) {
      layout.memories.push(memory)
    }
  }
  layout.memories.append(code.memories)
  if scalar_globals {
    layout.globals.append(code.globals)
  }
  let features = jit_semantic_feature_bytes(
    self.actual_memory_max,
    false,
    None,
    formbt=self.formbt,
  ).to_array()
  if manifest.context_shape is Module(_, tables, globals) {
    append_i64_identity_bytes(features, tables.to_int64())
    append_i64_identity_bytes(features, globals.to_int64())
  }
  let layout_bytes = @encoder.encode_bytes(layout)
  append_i64_identity_bytes(features, layout_bytes.length().to_int64())
  let layout_digest = Bytes::from_array(
    @crypto.sha256(Bytes::from_array(features) + layout_bytes),
  )
  let unit = @types.Module()
  unit.type_rec_groups.push(0)
  unit.funcs.push(0)
  let keys = []
  for (i, body, ty, positions) in candidates {
    unit.types.clear()
    unit.types.push(@types.SubType::from_func(ty))
    unit.codes.clear()
    unit.codes.push(body)
    let base = positions[0].byte_offset
    // Distinguish non-canonical LEB encodings with different instruction spacing.
    let spacing : Array[Byte] = Array(capacity=positions.length())
    let mut previous = base
    for position in positions {
      let gap = position.byte_offset - previous
      if gap < 255 {
        spacing.push(gap.to_byte())
      } else {
        spacing.push(255)
        append_i64_identity_bytes(spacing, gap.to_int64())
      }
      previous = position.byte_offset
    }
    let identity = artifact_module_identity(
      "scalar-function",
      @encoder.encode_bytes(unit),
      layout_digest + Bytes::from_array(spacing),
    )
    keys.push((imports + i, base.to_int64(), identity))
  }
  keys
}
