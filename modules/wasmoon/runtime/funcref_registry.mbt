///|
#derive(Debug)
priv struct StoreFuncrefMappingOwner {
  registration : Int32
  store_addr : Int32
  func_ptr : Int64
}

///|
/// One Store-local function address and its native executable pointer.
#derive(Debug, Eq)
pub struct StoreFuncrefEntry {
  store_addr : Int32
  func_ptr : Int64
}

///|
pub fn StoreFuncrefEntry::StoreFuncrefEntry(
  store_addr~ : Int32,
  func_ptr~ : Int64,
) -> StoreFuncrefEntry {
  { store_addr, func_ptr, }
}

///|
priv struct LazyFuncrefResolver {
  registration : Int32
  resolve : (Int32) -> Int64
}

///|
impl Debug for LazyFuncrefResolver with fn to_repr(_self) {
  Repr::literal("LazyFuncrefResolver")
}

///|
#derive(Debug)
priv struct StoreFuncrefRegistry {
  store_to_ptr : Map[Int32, Array[StoreFuncrefMappingOwner]]
  ptr_to_store : Map[Int64, Array[StoreFuncrefMappingOwner]]
  lazy_resolvers : Array[LazyFuncrefResolver]
  next_registration : Ref[Int32]
  mut native : NativeCallableRegistryHandle?
  owners : Array[NativeCallableOwner]
  bindings : NativeBindingGroup
}

///|
struct StoreFuncrefRegistration {
  registry : StoreFuncrefRegistry
  registration : Int32
  entries : Array[StoreFuncrefEntry]
  active : Ref[Bool]
}

///|
fn StoreFuncrefRegistry::StoreFuncrefRegistry() -> StoreFuncrefRegistry {
  {
    store_to_ptr: Map([]),
    ptr_to_store: Map([]),
    lazy_resolvers: [],
    next_registration: Ref(0),
    native: None,
    owners: [],
    bindings: { members: Map([]), open: 0, },
  }
}

///|
fn remove_store_funcref_owner(
  owners : Array[StoreFuncrefMappingOwner],
  registration : Int32,
) -> Unit {
  for i in 0..<owners.length() {
    if owners[i].registration == registration {
      owners.remove(i) |> ignore
      return
    }
  }
}

///|
fn StoreFuncrefRegistry::register(
  self : StoreFuncrefRegistry,
  entries : Array[StoreFuncrefEntry],
  lazy_resolve~ : ((Int32) -> Int64)? = None,
) -> StoreFuncrefRegistration {
  let registration = self.next_registration.val
  self.next_registration.val = registration + 1
  let recorded = entries.copy()
  for entry in recorded {
    let { store_addr, func_ptr, } = entry
    if store_addr < 0 || func_ptr == 0L {
      continue
    }
    let owner = { registration, store_addr, func_ptr, }
    match self.store_to_ptr.get(store_addr) {
      Some(owners) => owners.push(owner)
      None => self.store_to_ptr.set(store_addr, [owner])
    }
    match self.ptr_to_store.get(func_ptr) {
      Some(owners) => owners.push(owner)
      None => self.ptr_to_store.set(func_ptr, [owner])
    }
  }
  let reg_handle : StoreFuncrefRegistration = {
    registry: self,
    registration,
    entries: recorded,
    active: Ref(true),
  }
  if lazy_resolve is Some(resolve) {
    self.lazy_resolvers.push({
      registration,
      resolve: fn(store_addr) {
        let ptr = resolve(store_addr)
        if ptr != 0L && reg_handle.active.val {
          reg_handle.append_lazy_entry(store_addr, ptr)
        }
        ptr
      },
    })
  }
  self.publish_functions()
  reg_handle
}

///|
fn StoreFuncrefRegistration::append_lazy_entry(
  self : StoreFuncrefRegistration,
  store_addr : Int32,
  func_ptr : Int64,
) -> Unit {
  if !self.active.val || store_addr < 0 || func_ptr == 0L {
    return
  }
  let owner = { registration: self.registration, store_addr, func_ptr, }
  self.entries.push({ store_addr, func_ptr, })
  match self.registry.store_to_ptr.get(store_addr) {
    Some(owners) => owners.push(owner)
    None => self.registry.store_to_ptr.set(store_addr, [owner])
  }
  match self.registry.ptr_to_store.get(func_ptr) {
    Some(owners) => owners.push(owner)
    None => self.registry.ptr_to_store.set(func_ptr, [owner])
  }
  self.registry.publish_functions()
}

///|
#cfg(target="native")
fn StoreFuncrefRegistry::resolve_lazy_ptr(
  self : StoreFuncrefRegistry,
  store_addr : Int32,
) -> Int64? {
  if self.lookup_ptr(store_addr) is Some(ptr) {
    return Some(ptr)
  }
  // Search newest registrations first to match overriding order.
  for i = self.lazy_resolvers.length() - 1; i >= 0; i = i - 1 {
    let ptr = (self.lazy_resolvers[i].resolve)(store_addr)
    if ptr != 0L {
      return Some(ptr)
    }
  }
  None
}

///|
pub fn StoreFuncrefRegistration::release(
  self : StoreFuncrefRegistration,
) -> Unit {
  if !self.active.val {
    return
  }
  self.active.val = false
  let mut removed_lazy = false
  for i = self.registry.lazy_resolvers.length() - 1; i >= 0; i = i - 1 {
    if self.registry.lazy_resolvers[i].registration == self.registration {
      self.registry.lazy_resolvers.remove(i) |> ignore
      removed_lazy = true
    }
  }
  if removed_lazy {
    self.registry.lazy_resolvers.shrink_to_fit()
  }
  for entry in self.entries {
    let { store_addr, func_ptr, } = entry
    if self.registry.store_to_ptr.get(store_addr) is Some(owners) {
      remove_store_funcref_owner(owners, self.registration)
      if owners.is_empty() {
        self.registry.store_to_ptr.remove(store_addr)
      }
    }
    if self.registry.ptr_to_store.get(func_ptr) is Some(owners) {
      remove_store_funcref_owner(owners, self.registration)
      if owners.is_empty() {
        self.registry.ptr_to_store.remove(func_ptr)
      }
    }
  }
  self.entries.clear()
  self.entries.shrink_to_fit()
  self.registry.publish_functions()
}

///|
fn StoreFuncrefRegistry::lookup_ptr(
  self : StoreFuncrefRegistry,
  store_addr : Int32,
) -> Int64? {
  match self.store_to_ptr.get(store_addr) {
    Some(owners) if !owners.is_empty() =>
      Some(owners[owners.length() - 1].func_ptr)
    _ => None
  }
}

///|
fn StoreFuncrefRegistry::lookup_store_addr(
  self : StoreFuncrefRegistry,
  func_ptr : Int64,
) -> Int32? {
  match self.ptr_to_store.get(func_ptr) {
    Some(owners) if !owners.is_empty() =>
      Some(owners[owners.length() - 1].store_addr)
    _ => None
  }
}

///|
fn StoreFuncrefRegistry::entries(
  self : StoreFuncrefRegistry,
) -> Array[StoreFuncrefEntry] {
  let entries : Array[StoreFuncrefEntry] = []
  for func_ptr, owners in self.ptr_to_store {
    if func_ptr != 0L && !owners.is_empty() {
      entries.push({
        store_addr: owners[owners.length() - 1].store_addr,
        func_ptr,
      })
    }
  }
  entries
}

///|
fn StoreFuncrefRegistry::clear(self : StoreFuncrefRegistry) -> Unit {
  self.store_to_ptr.clear()
  self.ptr_to_store.clear()
  for resolver in self.lazy_resolvers {
    resolver.resolve |> ignore
  }
  self.lazy_resolvers.clear()
  self.lazy_resolvers.shrink_to_fit()
  self.publish_functions()
  self.native = None
  self.bindings.close()
  let owners = self.owners.copy()
  self.owners.clear()
  self.owners.shrink_to_fit()
  for owner in owners {
    (owner.release)()
  }
}

///|
pub fn Store::register_jit_funcrefs(
  self : Store,
  entries : Array[StoreFuncrefEntry],
  release_owner? : () -> Unit,
  lazy_resolve~ : ((Int32) -> Int64)? = None,
) -> StoreFuncrefRegistration {
  if release_owner is Some(release) {
    self.retain_jit_callable_owner(release)
  }
  let registration = self.funcref_registry.register(entries, lazy_resolve~)
  self.on_instantiation_rollback(fn() { registration.release() })
  registration
}

///|
/// Retain callable addresses published in native globals and tables until Store close.
pub fn Store::retain_jit_callable_owner(
  self : Store,
  release : () -> Unit,
) -> Unit {
  let owners = self.funcref_registry.owners
  let owner = NativeCallableOwner::{ release, }
  owners.push(owner)
  self.on_instantiation_rollback(fn() {
    if owners.search_by(other => physical_equal(other, owner)) is Some(i) {
      owners.remove(i) |> ignore
      owners.shrink_to_fit()
      release()
    }
  })
}

///|
pub fn Store::lookup_jit_funcref_ptr(
  self : Store,
  store_addr : Int32,
) -> Int64? {
  self.funcref_registry.lookup_ptr(store_addr)
}

///|
pub fn Store::lookup_jit_funcref_store_addr(
  self : Store,
  func_ptr : Int64,
) -> Int32? {
  self.funcref_registry.lookup_store_addr(func_ptr)
}

///|
pub fn Store::jit_funcref_entries(self : Store) -> Array[StoreFuncrefEntry] {
  self.funcref_registry.entries()
}

///|
priv struct NativeCallableOwner {
  release : () -> Unit
}

///|
impl Debug for NativeCallableOwner with fn to_repr(_self) {
  Repr::literal("NativeCallableOwner")
}

///|
fn StoreFuncrefRegistry::publish_functions(self : StoreFuncrefRegistry) -> Unit {
  if self.native is Some(registry) {
    let functions : Array[(Int32, Int64)] = []
    for address, owners in self.store_to_ptr {
      if !owners.is_empty() {
        functions.push((address, owners[owners.length() - 1].func_ptr))
      }
    }
    registry.replace_functions(
      functions,
      self.entries().map(entry => (entry.func_ptr, entry.store_addr)),
    )
  }
}

///|
priv struct NativeBindingGroup {
  members : Map[Int32, (StoreJITBinding, NativeCallableOwner)]
  mut open : Int32
}

///|
impl Debug for NativeBindingGroup with fn to_repr(_self) {
  Repr::literal("NativeBindingGroup")
}

///|
/// Store-bound modules may have direct imports into one another. Keep retired
/// code callable until the last binding closes. Bindings close after execution quiesces.
struct StoreJITBinding {
  group : NativeBindingGroup
  mut open : Bool
}

///|
fn NativeBindingGroup::drain(self : NativeBindingGroup) -> Unit {
  if self.open != 0 || self.members.is_empty() {
    return
  }
  let members = self.members.values().to_array()
  self.members.clear()
  for (_, owner) in members {
    (owner.release)()
  }
}

///|
fn NativeBindingGroup::close(self : NativeBindingGroup) -> Unit {
  for _, entry in self.members {
    entry.0.open = false
  }
  self.open = 0
  self.drain()
}

///|
pub fn StoreJITBinding::close(self : StoreJITBinding) -> Unit {
  if self.open {
    self.open = false
    self.group.open -= 1
    self.group.drain()
  }
}

///|
pub fn Store::own_jit_binding(
  self : Store,
  lease : StoreFuncrefRegistration,
  retire : () -> Unit,
) -> StoreJITBinding {
  let group = self.funcref_registry.bindings
  let binding = { group, open: true, }
  let types = self.native_types
  let cleanup = fn() {
    lease.release()
    let mut changed = false
    for entry in lease.entries {
      if lease.registry.lookup_store_addr(entry.func_ptr) is None &&
        types.entries.contains(entry.func_ptr) {
        types.entries.remove(entry.func_ptr)
        changed = true
      }
    }
    if changed {
      types.publish()
    }
    retire()
  }
  let id = lease.registration
  group.members[id] = (binding, { release: cleanup, })
  group.open += 1
  self.on_instantiation_rollback(fn() {
    if group.members.contains(id) {
      group.members.remove(id)
      if binding.open {
        binding.open = false
        group.open -= 1
      }
      cleanup()
      group.drain()
    }
  })
  binding
}
