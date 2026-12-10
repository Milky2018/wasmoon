/// Managed native JIT context ownership and scoped pointer access.

///|
struct NativeJITContext {
  handle : JITContext
  jit_tables : Array[JITTable?]
  mut configured_native_fiber_stack_size : Int64
}

///|
pub fn NativeJITContext::try_alloc(
  total_funcs : Int32,
  layout~ : @jit_ffi.ContextLayout? = None,
  linked_ranges~ : Array[(Int64, Int64, NativeJITContext)] = [],
) -> NativeJITContext? {
  let context : NativeJITContext = {
    handle: @jit_ffi.JITContext::new_shaped(total_funcs, layout),
    jit_tables: [],
    configured_native_fiber_stack_size: 0L,
  }
  if c_jit_context_is_valid(context.handle) != 0 {
    if !linked_ranges.is_empty() {
      let ranges = FixedArray::make(linked_ranges.length() * 2, 0L)
      let owners = FixedArray::makei(linked_ranges.length(), i => {
        let (start, end, owner) = linked_ranges[i]
        ranges[i * 2] = start
        ranges[i * 2 + 1] = end
        owner.handle
      })
      bind_linked_memory_guards(context.handle, ranges, owners)
    }
    Some(context)
  } else {
    None
  }
}

///|
pub using @jit_ffi {type ContextLayout}

///|
#borrow(handle)
#owned(ranges, owners)
extern "c" fn bind_linked_memory_guards(
  handle : JITContext,
  ranges : FixedArray[Int64],
  owners : FixedArray[JITContext],
) -> Unit = "wasmoon_jit_bind_linked_memory_guards"
