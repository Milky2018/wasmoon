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
      symbol: CodeSymbol(@compiler.wasm_function_symbol(index)),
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
  plan : @compiler.CompilationPlan,
  compatibility : ArtifactCompatibility,
  sources : Array[Array[@types.InstructionSource]],
  cache_listing~ : CacheDirListing = Unlisted,
) -> ScalarCache? noraise {
  let manifest = plan.manifest
  let keys = plan.scalar_cache_keys(sources)
  guard !keys.is_empty() else { return None }
  let listing = match cache_listing {
    Unlisted => list_cache_dir_entries(dir)
    known => known
  }
  let cache : ScalarCache = { slots: {}, misses: [], reused: 0, }
  let by_path : Map[String, ScalarSlot] = Map([])
  for (index, base, identity) in keys {
    let key = { ..manifest, module_identity: identity, }
    let file_name = jit_cache_filename(key) + ".func"
    let path = join_cache_path(dir, file_name)
    let slot = match by_path.get(path) {
      Some(slot) => {
        slot.repeated = true
        slot
      }
      None => {
        let slot : ScalarSlot = { entry: None, repeated: false, }
        let may_exist = match listing {
          Entries(names) => names.contains(file_name)
          Unreadable | Unlisted => true
          Missing => false
        }
        if may_exist &&
          load_jit_cache(path, { ..compatibility, module_identity: identity, })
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
    cache.slots[index] = (slot, base)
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
async fn ScalarCache::save(self : ScalarCache) -> Unit {
  if self.misses.is_empty() {
    return
  }
  // Acquire before spawning to bound tasks, encoded buffers and open files.
  let writers = @async.Semaphore(4)
  @async.with_task_group(group => {
    for (path, manifest, slot) in self.misses {
      guard slot.entry is Some(entry) &&
        (slot.repeated || entry.code.length() >= MIN_PERSISTED_CODE_BYTES) else {
        continue
      }
      writers.acquire()
      group.spawn_bg(async fn() {
        defer writers.release()
        save_jit_cache(path, { manifest, imports: [], functions: [entry], })
        |> ignore
      })
    }
  })
}
