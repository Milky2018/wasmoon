///|
const MIN_CACHED_INSTRUCTIONS : Int32 = 256

///|
/// Constant folding can reduce a large Wasm body to a tiny return sequence.
const MIN_PERSISTED_CODE_BYTES : Int32 = 64

///|
/// All occurrences of a key share one entry, relative to its first instruction.
priv struct ScalarSlot {
  mut entry : @artifact.FunctionCode?
  mut repeated : Bool
}

///|
priv struct ScalarCache {
  slots : Map[Int32, (ScalarSlot, Int64)]
  misses : Array[(String, @artifact.CompatibilityManifest, ScalarSlot)]
  mut reused : Int32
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
  plan : CompilationPlan,
  compatibility : ArtifactCompatibility,
  sources : Array[Array[@types.InstructionSource]],
) -> ScalarCache? noraise {
  let manifest = plan.manifest
  // Per-function feature usage is not recorded by the native compiler.
  // Reuse only baseline code so the module's emitted feature set stays exact.
  guard manifest.required_cpu_features.is_empty() &&
    sources.any(positions => positions.length() >= MIN_CACHED_INSTRUCTIONS) else {
    return None
  }
  let imports = @types.count_func_imports(code.imports)
  let scalar_globals = !code.imports.any(i => i.desc is Global(_)) &&
    code.globals.all(g => {
      g.init is [I32Const(_) | I64Const(_) | F32Const(_) | F64Const(_)]
    })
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
    plan.actual_memory_max,
    false,
    None,
    formbt=plan.formbt,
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
  let cache : ScalarCache = { slots: {}, misses: [], reused: 0, }
  let by_path : Map[String, ScalarSlot] = Map([])
  for i, body in code.codes {
    guard sources.get(i) is Some(positions) &&
      positions.length() >= MIN_CACHED_INSTRUCTIONS &&
      !(plan.mask is Some(selected) && !selected[i]) else {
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
      layout_digest + Bytes::from_array(spacing),
    )
    let key = { ..manifest, module_identity: identity, }
    let path = jit_cache_file(dir, key) + ".func"
    let slot = match by_path.get(path) {
      Some(slot) => {
        slot.repeated = true
        slot
      }
      None => {
        let slot : ScalarSlot = { entry: None, repeated: false, }
        if load_jit_cache(path, { ..compatibility, module_identity: identity, })
          is Some(loaded) &&
          loaded.artifact().functions is [entry] {
          slot.entry = Some(entry)
        } else {
          cache.misses.push((path, key, slot))
        }
        by_path[path] = slot
        slot
      }
    }
    cache.slots[imports + i] = (slot, base.to_int64())
  }
  Some(cache)
}

///|
fn ScalarCache::lookup(
  self : ScalarCache,
  index : Int32,
) -> @artifact.FunctionCode? {
  guard self.slots.get(index) is Some((slot, base)) && slot.entry is Some(entry) else {
    return None
  }
  self.reused += 1
  Some(relocate_scalar(entry, index, base))
}

///|
fn ScalarCache::record(
  self : ScalarCache,
  entry : @artifact.FunctionCode,
) -> Unit {
  if self.slots.get(entry.identity.function_index) is Some((slot, base)) &&
    entry.relocations.is_empty() &&
    entry.safepoints.is_empty() {
    slot.entry = Some(relocate_scalar(entry, 0, -base))
  }
}

///|
async fn ScalarCache::save(self : ScalarCache) -> Unit noraise {
  for (path, manifest, slot) in self.misses {
    guard slot.entry is Some(entry) &&
      (slot.repeated || entry.code.length() >= MIN_PERSISTED_CODE_BYTES) else {
      continue
    }
    save_jit_cache(path, { manifest, imports: [], functions: [entry], })
    |> ignore
  }
}
