///|
/// One sparse image per binary. Keep relocations symbolic until each body's
/// first call, when the current instance's target table is available.
pub struct TieredCache {
  priv compiler : @compiler.NovaCompiler
  priv path : String
  priv manifest : @artifact.CompatibilityManifest
  priv bodies : Map[Int32, @artifact.FunctionCode]
  priv imports : Map[Int32, @artifact.ImportIdentity]
  priv mut dirty : Bool
}

///|
pub fn TieredCache::open(
  directory : String,
  compiler : @compiler.NovaCompiler,
) -> TieredCache? {
  guard compiler.promotion_manifest() is Some(manifest) else { return None }
  let path = jit_cache_file(directory, manifest) + ".tiered"
  let cache = {
    compiler,
    path,
    manifest,
    bodies: {},
    imports: {},
    dirty: false,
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
pub fn TieredCache::contains(self : TieredCache, index : Int32) -> Bool {
  self.bodies.contains(index)
}

///|
/// A previously external target can itself have been promoted since the
/// caller was compiled. Only symbols outside this image remain imports.
pub async fn TieredCache::flush(
  self : TieredCache,
) -> Result[Unit, String]? noraise {
  guard self.dirty else { return None }
  let result = save_jit_cache(self.path, {
    manifest: self.manifest,
    functions: self.bodies.values().to_array(),
    imports: self.imports
    .values()
    .filter(i => !self.bodies.contains(i.function_index))
    .to_array(),
  })
  if result is Ok(_) {
    self.dirty = false
  }
  Some(result)
}
