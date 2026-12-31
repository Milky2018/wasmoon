///|
priv struct PreparedComponentArtifact {
  loaded : @wasmoon_jit.LoadedArtifact
  signatures : FixedArray[@types.FuncType]
  function_names : ReadOnlyArray[String?]
}

///|
/// Verified Core modules with lazily installed executable images. Preparation
/// executes no guest code. Sessions own their import bindings and Store quotas.
struct NativeComponentCode {
  target : @wasmoon_jit.NativeTarget
  formbt : Bool
  nan_canonicalization : Bool
  artifacts : Map[(Bytes, Int32?), PreparedComponentArtifact]
}

///|
fn declared_component_memory_max(module_ : @types.Module) -> Int32? {
  for import_ in module_.imports {
    if import_.desc is Memory(memory) {
      return @types.memory_max_pages32(memory.limits.max)
    }
  }
  if module_.memories.length() > 0 {
    @types.memory_max_pages32(module_.memories[0].limits.max)
  } else {
    None
  }
}

///|
/// Compile static definitions before admitting requests. Repeated definitions
/// share their verified artifact and its instance-independent native image.
pub fn prepare_native_component_code(
  components : ArrayView[@component_validator.ValidatedComponent],
  formbt~ : Bool = false,
  nan_canonicalization~ : Bool = false,
) -> NativeComponentCode raise @runtime_impl.ComponentRuntimeError {
  let target = @wasmoon_jit.host_native_target() catch {
    error => raise NativeEngineUnavailable(error.to_string())
  }
  let artifacts : Map[(Bytes, Int32?), PreparedComponentArtifact] = Map([])
  fn prepare(
    component : @component.Component,
    evidence : @component_validator.ValidatedComponent,
  ) -> Unit raise @runtime_impl.ComponentRuntimeError {
    for bytes in component.core_modules {
      let (module_, instruction_sources) = @parser.parse_module_with_sources(
        bytes,
      ) catch {
        error => raise NativeCompilationFailed(error.to_string())
      }
      let memory_max = declared_component_memory_max(module_)
      let key = (bytes, memory_max)
      if !artifacts.contains(key) {
        let validated = evidence
          .core_module(bytes)
          .unwrap_or_else(() => validate_component_core_module(module_))
        let loaded = verify_component_artifact(
          compile_component_artifact(
            validated,
            target,
            memory_max,
            source_module=Some(bytes),
            nan_canonicalization~,
            instruction_sources~,
            formbt~,
            checkpoint=fn() { () },
          ),
        )
        let total_funcs = @types.count_func_imports(module_.imports) +
          module_.funcs.length()
        artifacts[key] = {
          loaded,
          signatures: @core_jit.build_validated_readonly_func_signatures(
            validated,
          ),
          function_names: ReadOnlyArray::makei(total_funcs, fn(index) {
            validated.jit_function_name_opt(index)
          }),
        }
      }
    }
    for child in component.components {
      prepare(child, evidence)
    }
  }
  for validated in components {
    let component = @component.parse_component(validated.component_bytes()) catch {
      error => raise NativeCompilationFailed(error.to_string())
    }
    prepare(component, validated)
  }
  { target, formbt, nan_canonicalization, artifacts, }
}

///|
/// Open an independently owned native session. Compilation policy and target
/// are fixed by preparation; actual alias bindings and memory maxima are still
/// checked at installation. Incompatible bindings compile through the ordinary
/// path without growing the shared snapshot.
pub fn NativeComponentCode::open_session(
  self : NativeComponentCode,
  on_execution~ : (NativeComponentExecutionEvent) -> Unit = fn(_event) { () },
) -> @runtime_impl.CoreExecutionEngine {
  let (engine, _) = native_component_session_with_contexts(
    on_execution,
    formbt=self.formbt,
    prepared_code=Some(self),
  )
  engine
}
