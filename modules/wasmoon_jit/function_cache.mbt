///|
/// Only large leaf bodies amortize a separate cache read and write.
const MIN_CACHED_INSTRUCTIONS : Int32 = 256

///|
priv struct ScalarCache {
  hits : Map[Int32, @artifact.FunctionCode]
  misses : Map[Int32, (String, @artifact.CompatibilityManifest, Int64)]
}

///|
/// Store source positions relative to the first instruction. Independent
/// scalar bodies cannot contain inline origins or safepoints.
fn relocate_scalar(
  entry : @artifact.FunctionCode,
  index : Int32,
  delta : Int64,
) -> @artifact.FunctionCode {
  fn shift(source : @native.SourceLocation) -> @native.SourceLocation {
    { ..source, byte_offset: source.byte_offset.map(offset => offset + delta), }
  }
  {
    ..entry,
    identity: {
      ..entry.identity,
      function_index: index,
      symbol: CodeSymbol(wasm_function_symbol(index)),
    },
    sources: entry.sources.map(site => {
      SourceSite(site.offset, shift(site.source), length=site.length)
    }),
    traps: entry.traps.map(site => {
      TrapSite(site.offset, site.reason, source?=site.source.map(shift))
    }),
  }
}

///|
async fn lookup_scalar_functions(
  dir : String,
  code : @types.Module,
  manifest : @artifact.CompatibilityManifest,
  compatibility : ArtifactCompatibility,
  mask : Array[Bool]?,
  actual_memory_max : Int32?,
  formbt : Bool,
  sources : Array[Array[@types.InstructionSource]],
) -> ScalarCache? noraise {
  // Per-function feature usage is not recorded by the native compiler.
  // Reuse only baseline code so the module's emitted feature set stays exact.
  guard manifest.required_cpu_features.is_empty() &&
    !code.imports.any(i => i.desc is Memory(_)) else {
    return None
  }
  let imports = @types.count_func_imports(code.imports)
  let scalar_globals = !code.imports.any(i => i.desc is Global(_)) &&
    code.globals.all(g => {
      g.init is [I32Const(_) | I64Const(_) | F32Const(_) | F64Const(_)]
    })
  let layout = @types.Module()
  layout.memories.append(code.memories)
  if scalar_globals {
    layout.globals.append(code.globals)
  }
  let features = jit_semantic_feature_bytes(
    actual_memory_max,
    false,
    None,
    formbt~,
  ).to_array()
  if manifest.context_shape is Module(_, tables, globals) {
    append_i64_identity_bytes(features, tables.to_int64())
    append_i64_identity_bytes(features, globals.to_int64())
  }
  let layout_bytes = @encoder.encode_bytes(layout)
  append_i64_identity_bytes(features, layout_bytes.length().to_int64())
  let prefix = Bytes::from_array(features) + layout_bytes
  let unit = @types.Module()
  unit.type_rec_groups.push(0)
  unit.funcs.push(0)
  let cache : ScalarCache = { hits: {}, misses: {}, }
  for i, body in code.codes {
    guard sources.get(i) is Some(positions) &&
      positions.length() >= MIN_CACHED_INSTRUCTIONS &&
      !(mask is Some(selected) && !selected[i]) else {
      continue
    }
    let ty = code.validated_func_type_at(code.funcs[i])
    guard @wasm_frontend.independent_scalar_body(body, ty, scalar_globals) else {
      continue
    }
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
      prefix + Bytes::from_array(spacing),
    )
    let key = { ..manifest, module_identity: identity, }
    let path = jit_cache_file(dir, key) + ".func"
    let index = imports + i
    if load_jit_cache(path, { ..compatibility, module_identity: identity, })
      is Some(loaded) &&
      loaded.artifact().functions is [entry] {
      cache.hits[index] = relocate_scalar(entry, index, base.to_int64())
    } else {
      cache.misses[index] = (path, key, base.to_int64())
    }
  }
  Some(cache)
}

///|
async fn ScalarCache::save(
  self : ScalarCache,
  functions : Array[@artifact.FunctionCode],
) -> Unit noraise {
  for entry in functions {
    guard self.misses.get(entry.identity.function_index)
      is Some((path, manifest, base)) &&
      entry.relocations.is_empty() &&
      entry.safepoints.is_empty() else {
      continue
    }
    save_jit_cache(path, {
      manifest,
      imports: [],
      functions: [relocate_scalar(entry, 0, -base)],
    })
    |> ignore
  }
}
