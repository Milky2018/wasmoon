///|
/// Aliases share the unlinked image and dirty flag within one command.
/// Binding each entry still uses the requesting instance's compiler.
pub struct TieredCache {
  priv compiler : @compiler.NovaCompiler
  priv path : String
  priv manifest : @artifact.CompatibilityManifest
  priv bodies : Map[Int32, @artifact.FunctionCode]
  priv imports : Map[Int32, @artifact.ImportIdentity]
  priv dirty : Ref[Bool]
}

///|
pub fn TieredCache::open(
  directory : String,
  compiler : @compiler.NovaCompiler,
  caches : Map[String, TieredCache],
) -> TieredCache? {
  guard compiler.promotion_manifest() is Some(manifest) else { return None }
  let path = jit_cache_file(directory, manifest) + ".tiered"
  if caches.get(path) is Some(shared) {
    return Some({ ..shared, compiler, })
  }
  let cache = {
    compiler,
    path,
    manifest,
    bodies: {},
    imports: {},
    dirty: Ref(false),
  }
  let compatibility = {
    ..jit_artifact_compatibility(manifest),
    available_cpu_features: host_cpu_features(),
  }
  try {
    if @artifact_loader.load_artifact_file(path, compatibility) is Some(loaded) {
      loaded.verify_cold_diagnostics()
      cache.merge(loaded.artifact())
    }
  } catch {
    _ => ()
  }
  caches[path] = cache
  Some(cache)
}

///|
fn TieredCache::merge(self : TieredCache, image : @artifact.Artifact) -> Unit {
  for feature in image.manifest.required_cpu_features {
    if !self.manifest.required_cpu_features.contains(feature) {
      self.manifest.required_cpu_features.push(feature)
    }
  }
  for imp in image.imports {
    self.imports[imp.function_index] = imp
  }
  for body in image.functions {
    self.bodies[body.identity.function_index] = body
  }
}

///|
fn TieredCache::record(
  self : TieredCache,
  compiler : @compiler.NovaCompiler,
  image : @artifact.Artifact,
) -> Unit raise Error {
  guard physical_equal(self.compiler, compiler) else {
    fail("Tiered cache belongs to another compiler")
  }
  self.merge(image)
  self.dirty.val = true
}

///|
/// Resolve direct callees in postorder before fixing up immutable calls.
/// A back edge to an active ancestor retains its stable instance entry.
pub fn TieredCache::install_cached(
  self : TieredCache,
  entries : NativeEntryTable,
  index : Int32,
  code_quota~ : @jit_ffi.Quota?,
  publish : (Int32, InstalledCode) -> Int64 raise Error,
) -> Int64? raise Error {
  guard self.bodies.contains(index) else { return None }
  let pending : Array[(Int32, @artifact.Artifact?)] = [(index, None)]
  let seen = Set([])
  while pending.pop() is Some((i, image)) {
    if image is Some(artifact) {
      let address = publish(i, entries.install_image(artifact, code_quota~))
      if i == index {
        return Some(address)
      }
      continue
    }
    guard entries.has_body(i) is Some(false) &&
      self.bodies.get(i) is Some(body) &&
      seen.insert_and_check(i) else {
      continue
    }
    let artifact = self.compiler.entry_from_code(self.manifest, body)
    pending.push((i, Some(artifact)))
    for imp in artifact.imports {
      pending.push((imp.function_index, None))
    }
  }
  None
}

///|
/// A previously external target can itself have been promoted since the
/// caller was compiled. Only symbols outside this image remain imports.
pub async fn TieredCache::flush(
  self : TieredCache,
) -> Result[Unit, String]? noraise {
  guard self.dirty.val else { return None }
  let result = save_jit_cache(self.path, {
    manifest: self.manifest,
    functions: self.bodies.values().to_array(),
    imports: self.imports
    .values()
    .filter(i => !self.bodies.contains(i.function_index))
    .to_array(),
  })
  if result is Ok(_) {
    self.dirty.val = false
  }
  Some(result)
}
