///|
/// Serve an HTTP 0.3 service with a fresh component instance per connection.
pub async fn serve_http(
  file : String,
  middleware : Array[String],
  address : String,
  network : String,
  engine : @core_jit.Engine,
  formbt~ : Bool = false,
  envs~ : Array[String] = [],
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
  component_implements~ : Bool = true,
) -> Int32 {
  try {
    let parsed_envs = envs.map(entry => {
      guard split_assignment(entry) is Some(pair) else {
        raise @component_runtime.ComponentRuntimeError::InstantiationFailed(
          "invalid environment entry '\{entry}'",
        )
      }
      pair
    })
    let config = @component_model.ComponentValidationConfig(
      true,
      features~,
      component_implements~,
    )
    let component = load_http_service(file, config)
    let layers = []
    for path in middleware {
      layers.push(load_http_service(path, config))
    }
    let service = @wasi_http.PreparedHttpService::new(
      component,
      middleware=layers,
      engine~,
      formbt~,
    )
    let server = @socket.TcpServer(
      @socket.Addr::parse(address),
      reuse_addr=true,
    )
    defer server.close()
    @logger.plain_error("Serving \{file} on http://\{server.local_addr()}")
    server.run_forever(
      async fn(socket) {
        defer socket.close()
        let mut builder = @wasi_component.WasiComponentCtxBuilder()
          .inherit_stdout()
          .inherit_stderr()
        for (name, value) in parsed_envs {
          builder = builder.env(name, value)
        }
        let ctx = builder.build()
        defer ctx.close()
        service.serve_connection(socket, ctx, network~) catch {
          error => @logger.error("HTTP connection failed: \{error}")
        }
      },
      max_connections=256,
      allow_failure=true,
    )
    0
  } catch {
    @component_model.ComponentValidationError::CoreModuleError(message) => {
      @logger.error("HTTP server failed: \{message}")
      1
    }
    error => {
      @logger.error("HTTP server failed: \{error}")
      1
    }
  }
}

///|
fn validate_http_input(
  path : String,
  parsed : @component_types.Component,
  config : @component_model.ComponentValidationConfig,
) -> @component_model.ValidatedComponent raise @component_model.ComponentValidationError {
  @component_model.validate_component_for_instantiation_with_config(
    parsed, config,
  ) catch {
    CoreModuleError(message) => raise CoreModuleError("\{path}: \{message}")
    error => raise error
  }
}

///|
async fn load_http_service(
  path : String,
  config : @component_model.ComponentValidationConfig,
) -> @component_model.ValidatedComponent {
  let parsed = @component_types.parse_component(@fs.read_binary(path))
  let validated = validate_http_input(path, parsed, config)
  if !parsed.exports.any(export_ => {
      (
        export_.name is Plain(b"wasi:http/handler@0.3.0") ||
        export_.name is WithVersion(b"wasi:http/handler", b"0.3.0")
      ) &&
      export_.sortidx.sort is Instance
    }) {
    raise @component_runtime.ComponentRuntimeError::InvalidContract(
      "HTTP service must export wasi:http/handler@0.3.0: " + path,
    )
  }
  validated
}

///|
/// Drive command components that compose WASI HTTP with CLI imports.
pub async fn run_http_component_command(
  file : String,
  args : Array[String],
  envs : Array[String],
  dirs : Array[String],
  network : String,
  engine : @core_jit.Engine,
  formbt~ : Bool = false,
  error_format : ComponentErrorFormat,
  wit_names~ : Bool,
  component_implements~ : Bool,
  features~ : @core_validator.WasmFeatures = WasmFeatures(),
) -> Int32 {
  try {
    let parsed = @component_types.parse_component(@fs.read_binary(file))
    let validated = validate_http_input(
      file,
      parsed,
      ComponentValidationConfig(wit_names, component_implements~, features~),
    )
    let ctx = component_command_context(file, args, envs, dirs, network)
    defer ctx.close()
    @wasi_http.run_http_command_component(
      validated,
      ctx,
      network~,
      engine~,
      formbt~,
    )
  } catch {
    @component_model.ComponentValidationError::CoreModuleError(message) =>
      report_component_run_error(error_format, "run", message)
    error => report_component_run_error(error_format, "run", error.to_string())
  }
}
