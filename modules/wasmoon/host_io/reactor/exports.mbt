///|
pub using @host_io {c_test_pipe}

///|
using @host_io {
  type NativeReactorObject,
  c_reactor_supported,
  c_reactor_alloc,
  c_reactor_close,
  c_reactor_state,
  c_reactor_errno,
  c_reactor_register_fd,
  c_reactor_register_timer,
  c_reactor_cancel,
  c_reactor_wait,
  c_reactor_wake,
  c_external_attach,
  c_external_wake,
  c_external_detach,
}
