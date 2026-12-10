///|
/// Managed native context. Its finalizer releases retained native views and arrays.
pub type JITContext

///|
#external
priv type FunctionAddress

///|
extern "c" fn null_function_address() -> FunctionAddress = "wasmoon_jit_null_function_address"

///|
#owned(functions)
#borrow(ranges, owners)
extern "c" fn allocate_context(
  functions : FixedArray[FunctionAddress],
  ranges : FixedArray[Int64],
  owners : FixedArray[JITContext],
) -> JITContext = "wasmoon_jit_alloc_context_with_functions_managed"

///|
extern "c" fn allocate_legacy_context(count : Int32) -> JITContext = "wasmoon_jit_alloc_context_managed"

///|
pub fn JITContext::new(func_count : Int32) -> JITContext {
  JITContext::new_shaped(func_count, None)
}

///|
#borrow(context, view, locals, tags, functions)
extern "c" fn bind_callable_view(
  context : JITContext,
  view : @callable.NativeCallableView,
  locals : FixedArray[Int32],
  tags : FixedArray[Int32],
  functions : FixedArray[Int32],
  snapshot_locals : Bool,
) -> Unit = "wasmoon_jit_bind_callable_registry"

///|
/// Retain the shared view and per-instance mappings without copying their storage.
/// Callers must not mutate these mappings during guest execution.
pub fn JITContext::bind_callable_registry(
  self : JITContext,
  registry : @callable.NativeCallableRegistry,
  locals : FixedArray[Int32],
  tags : FixedArray[Int32],
  functions~ : FixedArray[Int32] = [],
) -> Unit {
  bind_callable_view(
    self,
    registry.native_view(),
    locals,
    tags,
    functions,
    false,
  )
}

///|
/// Bind an owned snapshot of the local types for exact native struct access.
pub fn JITContext::bind_callable_registry_snapshot(
  self : JITContext,
  registry : @callable.NativeCallableRegistry,
  locals : ArrayView[Int32],
  tags : FixedArray[Int32],
  functions : FixedArray[Int32],
) -> Unit {
  bind_callable_view(
    self,
    registry.native_view(),
    FixedArray::makei(locals.length(), i => locals[i]),
    tags,
    functions,
    true,
  )
}

///|
#borrow(self)
#owned(globals)
pub extern "c" fn JITContext::bind_globals(
  self : JITContext,
  globals : FixedArray[Int64],
) -> Int64 = "wasmoon_jit_bind_globals_managed"

///|
#owned(functions, layout)
#borrow(ranges, owners)
extern "c" fn allocate_shaped_context(
  functions : FixedArray[FunctionAddress],
  layout : Bytes,
  ranges : FixedArray[Int64],
  owners : FixedArray[JITContext],
) -> JITContext = "wasmoon_jit_alloc_shaped_context"

///|
pub fn JITContext::new_shaped(
  func_count : Int32,
  layout : ContextLayout?,
  linked_ranges~ : ArrayView[(Int64, Int64, JITContext)] = [],
) -> JITContext {
  if func_count < 0 {
    return allocate_legacy_context(-1)
  }
  let functions = FixedArray::make(func_count, null_function_address())
  let ranges = FixedArray::make(linked_ranges.length() * 2, 0L)
  let owners = FixedArray::makei(linked_ranges.length(), i => {
    let (start, end, owner) = linked_ranges[i]
    ranges[i * 2] = start
    ranges[i * 2 + 1] = end
    owner
  })
  let ctx = match layout {
    Some(layout) =>
      allocate_shaped_context(functions, layout.words(), ranges, owners)
    None => allocate_context(functions, ranges, owners)
  }
  install_exception_factory(ctx)
}
