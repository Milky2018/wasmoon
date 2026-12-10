///|
priv struct ComponentHostInstallerState {
  claim : () -> Unit raise ComponentRuntimeError
  install : (@runtime_impl.ComponentLinker) -> Unit raise @runtime_impl.ComponentRuntimeError
  close : () -> Unit
  consumed : Ref[Bool]
  closed : Ref[Bool]
}

///|
struct ComponentHostInstaller {
  state : ComponentHostInstallerState
}

///|
/// Build a lifecycle-managed host world installer around a `ComponentLinker`
/// population callback.
pub fn ComponentHostInstaller::from_linker_installer(
  install : (@runtime_impl.ComponentLinker) -> Unit raise @runtime_impl.ComponentRuntimeError,
  claim~ : () -> Unit raise ComponentRuntimeError = fn() { () },
  close~ : () -> Unit = fn() { () },
) -> ComponentHostInstaller {
  {
    state: { claim, install, close, consumed: Ref(false), closed: Ref(false), },
  }
}

///|
fn ComponentHostInstaller::claim(
  self : ComponentHostInstaller,
) -> Unit raise ComponentRuntimeError {
  if self.state.consumed.val {
    raise HostInstallerAlreadyConsumed
  }
  (self.state.claim)()
  self.state.consumed.val = true
}

///|
fn ComponentHostInstaller::populate(
  self : ComponentHostInstaller,
  linker : @runtime_impl.ComponentLinker,
) -> Unit raise @runtime_impl.ComponentRuntimeError {
  (self.state.install)(linker)
}

///|
fn ComponentHostInstaller::close(self : ComponentHostInstaller) -> Unit {
  if !self.state.consumed.val || self.state.closed.val {
    return
  }
  self.state.closed.val = true
  (self.state.close)()
}
