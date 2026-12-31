///|
/// One command shares a cache directory and one unlinked image per path.
pub struct TieredCaches {
  directory : String
  priv modules : Map[String, TieredCache]
  priv preloaded : Map[String, CachedValidatedTiered]
}

///|
/// Open each instance with its own compiler. Flush once per distinct path.
///
/// ```moonbit check
/// async test "aliases share one cache file" {
///   let dir = @fs.tmpdir(prefix="wasmoon-tiered-")
///   defer @fs.remove(dir, recursive=true)
///   let caches = @wasmoon_jit.TieredCaches::new(dir)
///   let bytes = b"\x00asm\x01\x00\x00\x00"
///   let validated = @validator.ValidatedModule::new(@parser.parse_module(bytes))
///   for _ in 0..<2 {
///     let compiler = @wasmoon_jit.NovaCompiler::prepare(
///       validated,
///       @wasmoon_jit.host_native_target(),
///       source_module=Some(bytes),
///     )
///     assert_true(caches.open(compiler) is Some(_))
///   }
///   inspect(caches.values().count(), content="1")
/// }
/// ```
pub fn TieredCaches::new(directory : String) -> TieredCaches {
  { directory, modules: {}, preloaded: {}, }
}

///|
pub fn TieredCaches::seed(
  self : TieredCaches,
  hit : CachedValidatedTiered,
) -> Unit {
  self.preloaded[hit.path] = hit
}

///|
pub fn TieredCaches::values(self : TieredCaches) -> Iter[TieredCache] {
  self.modules.values()
}

///|
/// Aliases share the unlinked image and dirty flag within one command.
/// Binding each entry still uses the requesting instance's compiler.
struct TieredCache {
  compiler : @compiler.NovaCompiler
  path : String
  manifest : @artifact.CompatibilityManifest
  mut module_summary : @artifact.ModuleCacheSummary?
  objects : Map[Int32, @code_object.UnlinkedCodeObject]
  bodies : Map[Int32, @artifact.FunctionCode]
  imports : Map[Int32, @artifact.ImportIdentity]
  dirty : Ref[Bool]
}

///|
pub fn TieredCaches::open(
  self : TieredCaches,
  compiler : @compiler.NovaCompiler,
) -> TieredCache? {
  guard compiler.promotion_manifest() is Some(manifest) else { return None }
  let path = jit_cache_file(self.directory, manifest) + ".tiered"
  if self.modules.get(path) is Some(shared) {
    return Some({ ..shared, compiler, })
  }
  let cache = {
    compiler,
    path,
    manifest,
    module_summary: compiler.cached_module_summary(),
    bodies: {},
    objects: {},
    imports: {},
    dirty: Ref(false),
  }
  if self.preloaded.get(path) is Some(hit) {
    self.preloaded.remove(path)
    cache.merge(hit.loaded.metadata, objects=hit.loaded.code_objects)
    if cache.module_summary is None && hit.summary.compilation_units > 0L {
      cache.module_summary = Some(hit.summary)
    }
  } else {
    let compatibility = {
      ..jit_artifact_compatibility(manifest),
      available_cpu_features: host_cpu_features(),
    }
    try {
      if @artifact_loader.load_artifact_file(
          path,
          compatibility,
          materialize=true,
        )
        is Some(loaded) {
        cache.merge(loaded.metadata, objects=loaded.code_objects)
        if cache.module_summary is None {
          let disk_summary = loaded.layout.module_summary
          if disk_summary.compilation_units > 0L {
            cache.module_summary = Some(disk_summary)
          }
        }
      }
    } catch {
      _ => ()
    }
  }
  self.modules[path] = cache
  Some(cache)
}

///|
fn TieredCache::merge(
  self : TieredCache,
  image : @artifact.Artifact,
  objects? : Array[@code_object.UnlinkedCodeObject],
) -> Unit {
  for feature in image.manifest.required_cpu_features {
    if !self.manifest.required_cpu_features.contains(feature) {
      self.manifest.required_cpu_features.push(feature)
    }
  }
  for imp in image.imports {
    self.imports[imp.function_index] = imp
  }
  for i, body in image.functions {
    let index = body.identity.function_index
    self.bodies[index] = body
    match objects {
      Some(objects) => self.objects[index] = objects[i]
      None => self.objects.remove(index)
    }
  }
}

///|
fn TieredCache::record(
  self : TieredCache,
  compiler : @compiler.NovaCompiler,
  image : @artifact.Artifact,
  object? : @code_object.UnlinkedCodeObject,
) -> Unit raise Error {
  guard physical_equal(self.compiler, compiler) else {
    fail("Tiered cache belongs to another compiler")
  }
  self.merge(image, objects?=object.map(obj => [obj]))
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
      // Another instance can promote this callee after we ran its baseline.
      // Include the final body before fixing up the caller's immutable edge.
      if entries.is_mutable_callee(i) && self.bodies.get(i) is Some(body) {
        functions.push(body)
      } else {
        imports.push(imp)
      }
    }
  }
  Some(
    entries.install_image(
      { manifest: self.manifest, imports, functions, },
      optimize=true,
      objects=self.objects,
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
  let result = save_jit_cache(
    self.path,
    {
      manifest: self.manifest,
      functions: self.bodies.values().to_array(),
      imports: self.imports
      .values()
      .filter(i => !self.bodies.contains(i.function_index))
      .to_array(),
    },
    module_summary=self.module_summary.unwrap_or(
      @artifact.ModuleCacheSummary::default(),
    ),
  )
  if result is Ok(_) {
    self.dirty.val = false
  }
  Some(result)
}
