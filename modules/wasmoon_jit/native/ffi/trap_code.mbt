///|
#borrow(context)
#owned(ranges)
pub extern "c" fn JITContext::set_local_code_ranges(
  context : JITContext,
  ranges : FixedArray[Int64],
) -> Unit = "wasmoon_set_local_code_ranges"

///|
extern "c" fn imported_code_ids(entry : Int64) -> FixedArray[Int64] = "wasmoon_imported_code_ids"

///|
#borrow(context)
#owned(ranges, reachable)
extern "c" fn register_linked_code(
  context : JITContext,
  ranges : FixedArray[Int64],
  start : Int64,
  size : Int32,
  reachable : FixedArray[Int64],
) -> NativeTrapCode = "wasmoon_register_linked_code"

///|
/// Membership of an installed module in its Store's native trap lookup.
pub type NativeTrapCode

///|
#borrow(self)
#owned(ranges)
pub extern "c" fn NativeTrapCode::set_ranges(
  self : NativeTrapCode,
  ranges : FixedArray[Int64],
) -> Unit = "wasmoon_set_trap_ranges"

///|
/// Embedders own the symbol data. Native code only retains and returns it.
pub extenum TrapSymbols

///|
/// Replace this registration's symbol data, retaining it until the next update
/// or the release of the registration.
#borrow(self)
#owned(symbols)
pub extern "c" fn NativeTrapCode::set_symbols(
  self : NativeTrapCode,
  symbols : TrapSymbols,
) -> Unit = "wasmoon_set_trap_symbols"

///|
/// Look up the live registration covering a PC in the same Store or import graph.
#borrow(self)
pub extern "c" fn NativeTrapCode::find_symbols(
  self : NativeTrapCode,
  pc : Int64,
) -> TrapSymbols? = "wasmoon_find_trap_symbols"

///|
/// Withdraw on the registering thread before closing the executable mappings.
#borrow(self)
pub extern "c" fn NativeTrapCode::unregister(self : NativeTrapCode) -> Unit = "wasmoon_unregister_trap_code"

///|
#borrow(context, view)
#owned(ranges)
extern "c" fn register_code_ranges(
  context : JITContext,
  view : NativeCallableView,
  ranges : FixedArray[Int64],
) -> NativeTrapCode = "wasmoon_register_trap_code"

///|
#borrow(context)
pub extern "c" fn JITContext::address(context : JITContext) -> Int64 = "wasmoon_jit_context_ptr"

///|
pub fn JITContext::register_trap_code(
  self : JITContext,
  registry : NativeCallableRegistry,
  ranges : FixedArray[Int64],
) -> NativeTrapCode {
  register_code_ranges(self, registry.native_view(), ranges)
}

///|
/// Record transitive imports while their instance-bound entries are live.
pub fn JITContext::register_linked_code(
  self : JITContext,
  ranges : FixedArray[Int64],
  start : Int64,
  size : Int32,
  imports : Array[Int64],
) -> NativeTrapCode {
  let ids : Map[Int64, Unit] = Map([])
  for entry in imports {
    for id in imported_code_ids(entry) {
      ids[id] = ()
    }
  }
  let keys = ids.keys().collect()
  // Slot zero is assigned the new installation identity by the native registry.
  let reachable = FixedArray::makei(keys.length() + 1, i => {
    if i == 0 {
      0L
    } else {
      keys[i - 1]
    }
  })
  register_linked_code(self, ranges, start, size, reachable)
}
