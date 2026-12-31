///|
#derive(Debug, Eq)
pub(all) enum ComponentErrorFormat {
  Text
  Json
}

///|
#derive(Debug, Eq)
pub(all) enum ComponentErrorCode {
  CompFileNotFound
  CompParseError
  CompValidateError
  CompUnsupported
  CompRuntimeError
}

///|
pub impl Show for ComponentErrorFormat with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
pub impl Show for ComponentErrorCode with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
priv struct ComponentCommandEvalResult {
  ok : Bool
  code : ComponentErrorCode?
  phase : String
  detail : String
  parsed : @component_types.Component?
  summary_lines : Array[String]
}

///|
fn component_error_code_string(code : ComponentErrorCode) -> String {
  match code {
    CompFileNotFound => "COMP_FILE_NOT_FOUND"
    CompParseError => "COMP_PARSE_ERROR"
    CompValidateError => "COMP_VALIDATE_ERROR"
    CompUnsupported => "COMP_UNSUPPORTED"
    CompRuntimeError => "COMP_RUNTIME_ERROR"
  }
}

///|
fn component_parse_error_code(
  e : @component_types.ComponentParseError,
) -> ComponentErrorCode {
  if e.is_unsupported() {
    CompUnsupported
  } else {
    CompParseError
  }
}

///|
fn component_validation_error_code(
  e : @component_model.ComponentValidationError,
) -> ComponentErrorCode {
  match e {
    UnsupportedCoreSort(_)
    | UnsupportedComponentImport
    | UnsupportedComponentExport
    | UnsupportedSection(_, _) => CompUnsupported
    CoreModuleParseError(_) | MalformedSection(_, _) => CompParseError
    _ => CompValidateError
  }
}

///|
fn component_error_json(
  ok : Bool,
  code : ComponentErrorCode?,
  phase : String,
  detail : String,
  summary~ : Array[String]? = None,
) -> String {
  let mut line = "{\"ok\":\{ok}"
  if code is Some(code) {
    line += ",\"code\":\{@json.Json::string(component_error_code_string(code)).stringify()}"
  }
  line += ",\"phase\":\{@json.Json::string(phase).stringify()}"
  line += ",\"detail\":\{@json.Json::string(detail).stringify()}"
  if summary is Some(summary) {
    line += ",\"summary\":\{@json.to_json(summary).stringify()}"
  }
  line + "}"
}

///|
fn build_component_summary_lines(
  parsed : @component_types.Component,
) -> Array[String] {
  let has_start = match parsed.start {
    Some(_) => true
    None => false
  }
  [
    "component version=\{parsed.binary.version} layer=\{parsed.binary.layer} sections=\{parsed.binary.sections.length()}",
    "core_modules=\{parsed.core_modules.length()} core_instances=\{parsed.core_instances.length()} core_types=\{parsed.core_types.length()} nested_components=\{parsed.components.length()}",
    "types=\{parsed.types.length()} imports=\{parsed.imports.length()} exports=\{parsed.exports.length()} instances=\{parsed.instances.length()} aliases=\{parsed.aliases.length()} canons=\{parsed.canons.length()} start=\{has_start}",
  ]
}

///|
async fn run_component_command_eval(
  file_path : String,
  validate~ : Bool,
  wit_names~ : Bool,
  component_implements~ : Bool = true,
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
) -> ComponentCommandEvalResult {
  let bytes = @fs.read_binary(file_path) catch {
    _ =>
      return {
        ok: false,
        code: Some(CompFileNotFound),
        phase: "read",
        detail: "file \{file_path} not found",
        parsed: None,
        summary_lines: [],
      }
  }
  let parsed = @component_types.parse_component(bytes) catch {
    e =>
      return {
        ok: false,
        code: Some(component_parse_error_code(e)),
        phase: "parse",
        detail: e.to_string(),
        parsed: None,
        summary_lines: [],
      }
  }
  if validate {
    @component_model.validate_component_with_config(
      parsed,
      ComponentValidationConfig(wit_names, component_implements~, features~),
    ) catch {
      e =>
        return {
          ok: false,
          code: Some(component_validation_error_code(e)),
          phase: "validate",
          detail: match e {
            CoreModuleError(message) => "\{file_path}: \{message}"
            _ => e.to_string()
          },
          parsed: None,
          summary_lines: [],
        }
    }
  }
  let summary_lines = build_component_summary_lines(parsed)
  let merged_summary = if validate {
    ["component validated ok"] + summary_lines
  } else {
    summary_lines
  }
  {
    ok: true,
    code: None,
    phase: if validate {
      "validate"
    } else {
      "summary"
    },
    detail: if validate {
      "component validated ok"
    } else {
      "component parsed ok"
    },
    parsed: Some(parsed),
    summary_lines: merged_summary,
  }
}

///|
pub async fn run_component_command(
  file_path : String,
  dump~ : Bool,
  validate~ : Bool,
  wit_names~ : Bool,
  error_format : ComponentErrorFormat,
  component_implements~ : Bool = true,
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
) -> Int32 {
  let result = run_component_command_eval(
    file_path,
    validate~,
    wit_names~,
    component_implements~,
    features~,
  )
  if result.ok {
    if error_format is Json {
      println(
        component_error_json(
          true,
          None,
          if dump {
            "dump"
          } else {
            result.phase
          },
          if dump {
            "component dump requested"
          } else {
            result.detail
          },
          summary=Some(result.summary_lines),
        ),
      )
      return 0
    }
    if dump {
      match result.parsed {
        Some(parsed) => println(parsed)
        None => println("parse component error: missing parsed component")
      }
      return 0
    }
    for line in result.summary_lines {
      println(line)
    }
    return 0
  }

  if error_format is Json {
    println(
      component_error_json(
        false,
        result.code,
        result.phase,
        result.detail,
        summary=None,
      ),
    )
    return 1
  }
  match result.phase {
    "read" => println(result.detail)
    "parse" => println("parse component error: \{result.detail}")
    "validate" => println("validate component error: \{result.detail}")
    _ => println(result.detail)
  }
  1
}

///|
fn component_invoke_success_json(
  path : String,
  values : Array[@component_runtime.ComponentValue],
) -> String {
  "{\"ok\":true,\"phase\":\"invoke\",\"detail\":\{@json.Json::string(path).stringify()},\"result\":\{@component_runtime.component_values_to_json(values).stringify()}}"
}

///|
priv struct ComponentInvokeEvalResult {
  ok : Bool
  phase : String
  detail : String
  values : Array[@component_runtime.ComponentValue]
}

///|
async fn run_component_invoke_eval(
  file_path : String,
  export_path : String,
  args : Array[String],
  wit_names : Bool,
  engine~ : @core_jit.Engine = Tiered,
  component_implements~ : Bool = true,
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
  formbt~ : Bool = false,
) -> ComponentInvokeEvalResult {
  let bytes = @fs.read_binary(file_path) catch {
    error =>
      return {
        ok: false,
        phase: "read",
        detail: error.to_string(),
        values: [],
      }
  }
  let runtime = @component_runtime.ComponentRuntime(
    engine=component_execution_engine(engine~, formbt~, None),
    wit_names~,
    component_implements~,
    features~,
  ) catch {
    error =>
      return {
        ok: false,
        phase: "configure",
        detail: error.to_string(),
        values: [],
      }
  }
  defer runtime.close()
  let instance = runtime.instantiate("invoke", bytes) catch {
    error =>
      return {
        ok: false,
        phase: "instantiate",
        detail: match error {
          ValidationFailed(message) => "\{file_path}: \{message}"
          _ => error.to_string()
        },
        values: [],
      }
  }
  let function = instance.bind(export_path) catch {
    error =>
      return {
        ok: false,
        phase: "bind",
        detail: error.to_string(),
        values: [],
      }
  }
  let function_type = function.type_()
  if args.length() != function_type.params.length() {
    return {
      ok: false,
      phase: "arguments",
      detail: "expected \{function_type.params.length()} arguments but received \{args.length()}",
      values: [],
    }
  }
  let values = []
  for index in 0..<args.length() {
    let value = @component_runtime.parse_component_value_json(
      args[index],
      function_type.params[index].ty,
    ) catch {
      error =>
        return {
          ok: false,
          phase: "arguments",
          detail: "argument \{index}: \{error}",
          values: [],
        }
    }
    values.push(value)
  }
  let results = function.call(values) catch {
    error =>
      return {
        ok: false,
        phase: "invoke",
        detail: error.to_string(),
        values: [],
      }
  }
  { ok: true, phase: "invoke", detail: export_path, values: results, }
}

///|
pub async fn run_component_invoke_command(
  file_path : String,
  export_path : String,
  args : Array[String],
  wit_names : Bool,
  error_format : ComponentErrorFormat,
  engine~ : @core_jit.Engine = Tiered,
  component_implements~ : Bool = true,
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
  formbt~ : Bool = false,
) -> Int32 {
  let result = run_component_invoke_eval(
    file_path,
    export_path,
    args,
    wit_names,
    engine~,
    formbt~,
    component_implements~,
    features~,
  )
  if !result.ok {
    return report_component_run_error(error_format, result.phase, result.detail)
  }
  if error_format is Json {
    println(component_invoke_success_json(export_path, result.values))
  } else {
    println(
      @component_runtime.component_values_to_json(result.values).stringify(),
    )
  }
  0
}

///|
fn component_command_run_function(
  instance : @component_runtime.ComponentInstance,
) -> @component_runtime.ComponentFunction? {
  for path in ["wasi:cli/run@0.2.11#run", "wasi:cli/run@0.3.0#run"] {
    let bound = try instance.bind(path) catch {
      _ => None
    } noraise {
      function => Some(function)
    }
    match bound {
      Some(function) => return Some(function)
      None => ()
    }
  }
  None
}

///|
fn component_command_status(
  values : Array[@component_runtime.ComponentValue],
  requested_exit : Int32?,
) -> Int32 raise @component_runtime.ComponentRuntimeError {
  match requested_exit {
    Some(status) => status
    None =>
      match values {
        [ResultOk(None)] => 0
        [ResultErr(None)] => 1
        _ =>
          raise InvocationFailed(
            "wasi:cli/run returned a value outside result<(), ()>",
          )
      }
  }
}

///|
fn report_component_run_error(
  format : ComponentErrorFormat,
  phase : String,
  detail : String,
) -> Int32 {
  if format is Json {
    println(
      component_error_json(
        false,
        Some(CompRuntimeError),
        phase,
        detail,
        summary=None,
      ),
    )
  } else {
    @logger.plain_error("component \{phase} error: \{detail}")
  }
  125
}

///|
fn component_command_context(
  file_path : String,
  args : Array[String],
  envs : Array[String],
  dirs : Array[String],
  network : String,
) -> @wasi_component.WasiComponentCtx raise {
  let parsed_envs = []
  let parsed_dirs = []
  for entry in envs {
    match split_assignment(entry) {
      Some(pair) => parsed_envs.push(pair)
      None =>
        raise @component_runtime.ComponentRuntimeError::InstantiationFailed(
          "invalid environment entry '\{entry}'",
        )
    }
  }
  for mapping in dirs {
    match parse_dir_mapping(mapping) {
      Some(pair) => parsed_dirs.push(pair)
      None =>
        raise @component_runtime.ComponentRuntimeError::InstantiationFailed(
          "invalid preopen mapping '\{mapping}'",
        )
    }
  }
  let network_policy : @wasi_component.WasiNetworkPolicy = match network {
    "deny" => DenyAll
    "loopback" => LoopbackOnly
    "all" => AllowAll
    _ =>
      raise @component_runtime.ComponentRuntimeError::InstantiationFailed(
        "unknown network policy '\{network}'",
      )
  }
  let mut builder = @wasi_component.WasiComponentCtxBuilder()
    .args([file_path] + args)
    .inherit_stdio()
    .network_policy(network_policy)
  for (name, value) in parsed_envs {
    builder = builder.env(name, value)
  }
  for (host_path, guest_path) in parsed_dirs {
    builder = {
      errdefer builder.build().close()
      builder.preopened_directory(host_path, guest_path, false)
    }
  }
  builder.build()
}

///|
async fn run_wasi_component_command_with_evidence(
  file_path : String,
  args : Array[String],
  envs : Array[String],
  dirs : Array[String],
  network : String,
  wit_names : Bool,
  error_format : ComponentErrorFormat,
  engine : @core_jit.Engine,
  on_execution : ((@component_runtime.NativeComponentExecutionEvent) -> Unit)?,
  formbt~ : Bool = false,
  component_implements~ : Bool = true,
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
) -> Int32 {
  let bytes = @fs.read_binary(file_path) catch {
    _ =>
      return report_component_run_error(
        error_format,
        "read",
        "file \{file_path} not found",
      )
  }
  let runtime = @component_runtime.ComponentRuntime(
    engine=component_execution_engine(engine~, formbt~, on_execution),
    wit_names~,
    component_implements~,
    features~,
  ) catch {
    error =>
      return report_component_run_error(
        error_format,
        "configure",
        error.to_string(),
      )
  }
  defer runtime.close()
  let instantiate = runtime.prepare_instantiation(
    "command",
    bytes,
    source_name=file_path,
  ) catch {
    ParseFailed(message) =>
      return report_component_run_error(error_format, "parse", message)
    ValidationFailed(message) =>
      return report_component_run_error(error_format, "validate", message)
    error =>
      return report_component_run_error(
        error_format,
        "instantiate",
        error.to_string(),
      )
  }
  let ctx = component_command_context(file_path, args, envs, dirs, network) catch {
    e =>
      return report_component_run_error(
        error_format,
        "configure",
        e.to_string(),
      )
  }
  runtime.install(@wasi_component.wasi_command_component_host(ctx)) catch {
    e =>
      return report_component_run_error(
        error_format,
        "configure",
        e.to_string(),
      )
  }
  let instance = instantiate() catch {
    e =>
      return report_component_run_error(
        error_format,
        "instantiate",
        e.to_string(),
      )
  }
  guard component_command_run_function(instance) is Some(run) else {
    return report_component_run_error(
      error_format, "instantiate", "component does not export a pinned wasi:cli/run instance",
    )
  }
  let result = try run.call([]) catch {
    HostExit(status) => return status
    e => return report_component_run_error(error_format, "run", e.to_string())
  } noraise {
    values => values
  }
  component_command_status(result, ctx.exit_status()) catch {
    e => report_component_run_error(error_format, "run", e.to_string())
  }
}

///|
pub async fn run_wasi_component_command(
  file_path : String,
  args : Array[String],
  envs : Array[String],
  dirs : Array[String],
  network : String,
  wit_names : Bool,
  error_format : ComponentErrorFormat,
  use_jit~ : Bool = true,
  engine? : @core_jit.Engine,
  component_implements~ : Bool = true,
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
  formbt~ : Bool = false,
) -> Int32 {
  let effective_engine = @core_jit.resolve_engine(
    use_jit~,
    engine?,
    default_native=Tiered,
  )
  run_wasi_component_command_with_evidence(
    file_path,
    args,
    envs,
    dirs,
    network,
    wit_names,
    error_format,
    effective_engine,
    None,
    formbt~,
    component_implements~,
    features~,
  )
}
