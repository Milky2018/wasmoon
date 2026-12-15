///|
/// A synchronous native entry bound to the same Store and function as its
/// interpreter body. Compilation and code ownership stay outside the executor.
pub struct TierEntry {
  invoke : (Array[@types.Value]) -> InvokeWithExceptionResult raise @runtime.RuntimeError
}

///|
pub fn TierEntry::TierEntry(
  invoke : (Array[@types.Value]) -> InvokeWithExceptionResult raise @runtime.RuntimeError,
) -> TierEntry {
  { invoke, }
}

///|
priv struct Heat {
  owner : @runtime.ModuleInstance
  mut remaining : Int32
  mut entry : TierEntry?
}

///|
impl Debug for Heat with fn to_repr(_) {
  Repr::literal("<heat>")
}

///|
/// One synchronous execution session. The resolver is shared by direct,
/// indirect, tail and reentrant calls, including those from compiled code.
struct Tiering {
  store : @runtime.Store
  functions : Map[Int32, Heat]
  modules : Map[Int32, (@runtime.ModuleInstance, @validator.ValidatedModule)]
  compile : (
    Tiering,
    @runtime.ModuleInstance,
    @validator.ValidatedModule,
    Int32,
  ) -> TierEntry raise @runtime.RuntimeError
}

///|
impl Debug for Tiering with fn to_repr(_) {
  Repr::literal("<tiering>")
}

///|
pub fn Tiering::Tiering(
  store : @runtime.Store,
  compile : (
    Tiering,
    @runtime.ModuleInstance,
    @validator.ValidatedModule,
    Int32,
  ) -> TierEntry raise @runtime.RuntimeError,
) -> Tiering {
  { store, functions: Map([]), modules: Map([]), compile, }
}

///|
pub fn Tiering::clear(self : Tiering) -> Unit {
  self.functions.clear()
  self.modules.clear()
}

///|
fn Tiering::heat(
  self : Tiering,
  owner : @runtime.ModuleInstance,
  address : Int32,
) -> Heat {
  // An instantiation rollback may reuse both Store indices.
  if self.functions.get(address) is Some(heat) &&
    physical_equal(heat.owner, owner) {
    return heat
  }
  let heat = Heat::{ owner, remaining: 1024, entry: None, }
  self.functions[address] = heat
  heat
}

///|
fn ExecContext::enter_tier(
  self : ExecContext,
  tier : Tiering,
  instance : @runtime.ModuleInstance,
  address : Int32,
  size : Int32,
  args : Array[@types.Value],
) -> Heat? raise {
  let heat = tier.heat(instance, address)
  if heat.remaining > 0 {
    // Small straight-line bodies cost less than crossing the native entry
    // bridge. Loops still accrue heat through backedges regardless of size.
    if size >= 64 {
      heat.remaining -= 1
    }
    return Some(heat)
  }
  let entry = match heat.entry {
    Some(entry) => entry
    None => {
      guard tier.modules.get(instance.store_index()) is Some((owner, module_)) &&
        physical_equal(owner, instance) &&
        instance.func_addrs.search(address) is Some(index) else {
        raise @runtime.RuntimeError::InvalidHandle
      }
      let entry = (tier.compile)(tier, instance, module_, index)
      heat.entry = Some(entry)
      entry
    }
  }
  self.store.enter_interpreter_boundary()
  defer self.store.leave_interpreter_boundary()
  let roots = self.collect_gc_additional_roots()
  roots.append(args)
  let lease = self.store.pin_gc_roots(roots)
  defer lease.release()
  match (entry.invoke)(args) {
    Returned(values) =>
      for value in values {
        self.stack.push(value)
      }
    Thrown(tag, values) => raise ThrowException(tag, values)
    HostFailed(err) => raise InvocationSignal::HostInvocation(err)
  }
  None
}
