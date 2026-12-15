///|
async fn read_core_input(path : String) -> @explorer.Input raise CliError {
  let bytes = @fs.read_binary(path) catch { _ => raise FileNotFound(path) }
  if path.has_suffix(".wat") || path.has_suffix(".wast") {
    Wat(@utf8.decode_lossy(bytes))
  } else if @component_types.sniff_binary_kind(bytes) is Some(Component) {
    raise ComponentModelNotSupported
  } else {
    Wasm(bytes)
  }
}

///|
/// Load a module from file path (supports both .wasm and .wat)
/// Returns parsed module and optional original wasm bytes for binary inputs.
async fn load_module_with_binary_from_path(
  path : String,
  collect_sources~ : Bool = false,
) -> (@types.Module, Bytes?, Array[Array[@types.InstructionSource]]) raise CliError {
  match read_core_input(path) {
    Wat(content) => {
      let mod_ = @core_wat.parse(content) catch {
        e => raise ParseWatError(e.to_string())
      }
      (mod_, None, [])
    }
    Wasm(bytes) => {
      let (mod_, sources) = try {
        if collect_sources {
          @parser.parse_module_with_sources(bytes)
        } else {
          (@parser.parse_module(bytes), [])
        }
      } catch {
        e => raise ParseModuleError(e.to_string())
      }
      (mod_, Some(bytes), sources)
    }
  }
}

///|
/// Load a module from file path (supports both .wasm and .wat)
async fn load_module_from_path(path : String) -> @types.Module raise CliError {
  let (mod_, _, _) = load_module_with_binary_from_path(path)
  mod_
}

///|
/// Validate a decoded core module before it reaches instantiation or JIT state,
/// returning protected validation evidence over an owned snapshot.
fn validate_module_for_execution(
  mod_ : @types.Module,
  features~ : @validator.WasmFeatures = WasmFeatures(),
) -> @validator.ValidatedModule raise CliError {
  @validator.ValidatedModule::new_with_context(mod_, features~) catch {
    err => raise ValidateModuleError(@options.validation_message(err))
  }
}
