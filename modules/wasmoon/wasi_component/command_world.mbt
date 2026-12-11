///|
/// Install the complete Preview 2 and Preview 3 WASI command world.
pub fn install_command_world(
  linker : @runtime_impl.ComponentLinker,
  ctx : WasiComponentCtx,
) -> Unit raise @runtime_impl.ComponentRuntimeError {
  let host = WasiComponentHost(linker, ctx)
  host.add_preview2_cli_clocks_random()
  host.add_preview2_io()
  host.add_preview2_filesystem()
  host.add_preview2_sockets()
  host.add_preview3_cli_clocks_random()
  host.add_preview3_filesystem()
  host.add_preview3_sockets()
}

///|
/// Build a lifecycle-managed component host installer for the WASI command world.
pub fn wasi_command_component_host(
  ctx : WasiComponentCtx,
) -> @component_runtime.ComponentHostInstaller {
  let runtime_owner : Ref[WasiComponentCtxRuntimeOwner?] = Ref(None)
  @component_runtime.ComponentHostInstaller::from_linker_installer(
    fn(linker) raise @runtime_impl.ComponentRuntimeError {
      install_command_world(linker, ctx)
    },
    claim=fn() raise @component_runtime.ComponentRuntimeError {
      match ctx.try_claim_runtime_owner() {
        Some(owner) => runtime_owner.val = Some(owner)
        None => raise HostContextAlreadyOwned
      }
    },
    close=fn() {
      match runtime_owner.val {
        Some(owner) => {
          runtime_owner.val = None
          owner.close()
        }
        None => ()
      }
    },
  )
}
