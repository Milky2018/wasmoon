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
/// Link the requested body and its cached direct callees in one image.
/// The installer assigns all addresses before fixing up recursive calls.
pub fn TieredCache::install_cached(
  self : TieredCache,
  entries : NativeEntryTable,
  index : Int32,
  code_quota~ : @jit_ffi.Quota?,
) -> InstalledCode? raise Error {
  guard self.bodies.get(index) is Some(root) else { return None }
  let functions = [root]
  let imports = []
  let seen = Set([index])
  let mut cursor = 0
  while cursor < functions.length() {
    let artifact = self.compiler.entry_from_code(
      self.manifest,
      functions[cursor],
    )
    cursor += 1
    for imp in artifact.imports {
      let i = imp.function_index
      guard seen.insert_and_check(i) else { continue }
      if entries.has_body(i) is Some(false) && self.bodies.get(i) is Some(body) {
        functions.push(body)
      } else {
        imports.push(imp)
      }
    }
  }
  Some(
    entries.install_image(
      { manifest: self.manifest, imports, functions, },
      code_quota~,
    ),
  )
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
