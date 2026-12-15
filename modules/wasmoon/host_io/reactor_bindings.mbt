///|
#internal(internal)
pub type NativeReactorObject

///|
#internal(internal)
pub extern "c" fn c_reactor_supported() -> Int32 = "wasmoon_async_reactor_supported"

///|
#internal(internal)
pub extern "c" fn c_reactor_alloc() -> NativeReactorObject = "wasmoon_async_reactor_alloc"

///|
#borrow(reactor)
#internal(internal)
pub extern "c" fn c_reactor_close(reactor : NativeReactorObject) -> Unit = "wasmoon_async_reactor_close"

///|
#borrow(reactor)
#internal(internal)
pub extern "c" fn c_reactor_state(reactor : NativeReactorObject) -> Int32 = "wasmoon_async_reactor_state"

///|
#borrow(reactor)
#internal(internal)
pub extern "c" fn c_reactor_errno(reactor : NativeReactorObject) -> Int32 = "wasmoon_async_reactor_errno"

///|
#borrow(reactor)
#internal(internal)
pub extern "c" fn c_reactor_register_fd(
  reactor : NativeReactorObject,
  fd : Int32,
  writable : Int32,
  token : Int64,
) -> Int32 = "wasmoon_async_reactor_register_fd"

///|
#borrow(reactor)
#internal(internal)
pub extern "c" fn c_reactor_register_timer(
  reactor : NativeReactorObject,
  delay_ns : Int64,
  token : Int64,
) -> Int32 = "wasmoon_async_reactor_register_timer"

///|
#borrow(reactor)
#internal(internal)
pub extern "c" fn c_reactor_cancel(
  reactor : NativeReactorObject,
  token : Int64,
) -> Int32 = "wasmoon_async_reactor_cancel"

///|
#borrow(reactor, tokens)
#internal(internal)
pub extern "c" fn c_reactor_wait(
  reactor : NativeReactorObject,
  timeout_ns : Int64,
  tokens : FixedArray[Int64],
  capacity : Int32,
) -> Int32 = "wasmoon_async_reactor_wait"

///|
#borrow(reactor)
#internal(internal)
pub extern "c" fn c_reactor_wake(reactor : NativeReactorObject) -> Int32 = "wasmoon_async_reactor_wake"

///|
#owned(reactor)
#internal(internal)
pub extern "c" fn c_external_attach(reactor : NativeReactorObject) -> Int32 = "wasmoon_async_external_loop_attach"

///|
#internal(internal)
pub extern "c" fn c_external_wake() -> Unit = "wasmoon_async_external_loop_wake"

///|
#internal(internal)
pub extern "c" fn c_external_detach() -> Unit = "wasmoon_async_external_loop_detach"

///|
#borrow(fds)
pub extern "c" fn c_test_pipe(fds : FixedArray[Int32]) -> Int32 = "wasmoon_async_test_pipe"
