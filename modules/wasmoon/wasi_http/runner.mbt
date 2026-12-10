///|
/// Pre-validated and optionally JIT-compiled HTTP 0.3 service pipeline.
pub struct PreparedHttpService {
  priv component : @component_validator.ValidatedComponent
  priv middleware : Array[@component_validator.ValidatedComponent]
  priv prepared_code : @component_native.NativeComponentCode?
}

///|
fn allow_http_network_address(network : String, addr : @socket.Addr) -> Bool {
  network == "all" ||
  (
    network == "loopback" &&
    (
      addr.to_string().has_prefix("127.") ||
      addr.to_string().has_prefix("[::1]:")
    )
  )
}

///|
/// Prepare an HTTP service component and optional middleware chain for serving.
pub fn PreparedHttpService::new(
  component : @component_validator.ValidatedComponent,
  middleware~ : Array[@component_validator.ValidatedComponent] = [],
  use_jit~ : Bool = true,
  formbt~ : Bool = false,
) -> PreparedHttpService raise {
  let prepared_code = if use_jit {
    Some(
      @component_native.prepare_native_component_code(
        [component, ..middleware],
        opt_level=0,
        formbt~,
      ),
    )
  } else {
    None
  }
  { component, middleware, prepared_code, }
}

///|
/// Serve one HTTP/1.1 TCP connection using a fresh component linker and instance.
pub async fn PreparedHttpService::serve_connection(
  self : PreparedHttpService,
  socket : @socket.Tcp,
  ctx : @wasi_component.WasiComponentCtx,
  network~ : String = "deny",
) -> Unit {
  let linker = if self.prepared_code is Some(code) {
    @runtime_impl.ComponentLinker::with_core_execution_engine(
      code.open_session(),
    )
  } else {
    ComponentLinker()
  }
  defer linker.close()
  let host = HttpHost(linker)
  host.add_types()
  host.add_service_base(ctx)
  host.add_network_client(_ => network != "deny", allow_address=fn(addr) {
    allow_http_network_address(network, addr)
  })
  host.run(async fn() {
    let mut instance = linker.instantiate("http-service", self.component)
    for index = self.middleware.length() - 1; index >= 0; index = index - 1 {
      host.add_downstream(instance)
      instance = linker.instantiate(
        "http-middleware-\{index}",
        self.middleware[index],
      )
    }
    host.serve_connection(socket, instance)
  })
}

///|
/// Execute a command component that composes WASI HTTP client imports with CLI imports.
pub async fn run_http_command_component(
  validated : @component_validator.ValidatedComponent,
  ctx : @wasi_component.WasiComponentCtx,
  network~ : String = "deny",
  use_jit~ : Bool = true,
  formbt~ : Bool = false,
) -> Int32 {
  let linker = if use_jit {
    @runtime_impl.ComponentLinker::with_core_execution_engine(
      @component_native.open_native_component_session(opt_level=0, formbt~),
    )
  } else {
    ComponentLinker()
  }
  defer linker.close()
  try {
    @wasi_component.install_command_world(linker, ctx)
    let host = HttpHost(linker)
    host.add_types()
    host.add_network_client(_ => network != "deny", allow_address=addr => {
      allow_http_network_address(network, addr)
    })
    host.run(async fn() {
      let instance = linker.instantiate("http-command", validated)
      for
        name in [
          "wasi:cli/run@0.3.0", "wasi:cli/run@0.2.11", "wasi:cli/run@0.2.0",
        ] {
        if instance.get_export(name) is Some(Instance(run)) {
          return match host.invoke(run, "run", []) {
            [Variant(0, None)] => 0
            [Variant(1, None)] => 1
            _ =>
              raise @runtime_impl.ComponentRuntimeError::HostCallError(
                "invalid command result",
              )
          }
        }
      }
      raise @runtime_impl.ComponentRuntimeError::HostCallError(
        "missing command run export",
      )
    })
  } catch {
    @runtime_impl.ComponentRuntimeError::HostExit(status) => status
    error => raise error
  }
}
