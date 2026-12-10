///|
/// Function instance - either WASM code or host function
pub(all) enum FuncInst {
  /// WASM function with code
  WasmFunc(@types.FunctionCode)
  /// Host function provided by the embedder
  HostFunc(
    (Caller, Array[@types.Value]) -> Array[@types.Value] raise RuntimeError,
  )
  /// Opt-in synchronous callback with an explicit guest-exception channel.
  ThrowingHostFunc(ThrowingHostFunction)
  /// Asynchronous host function provided by the embedder.
  AsyncHostFunc(AsyncHostFunction)
}

///|
pub type ThrowingHostFunction = (Caller, Array[@types.Value]) -> Array[
  @types.Value,
] raise Error

///|
/// Keep `Debug` support for `Store` while `FuncInst` contains non-debuggable
/// host function closures.
pub impl Debug for FuncInst with fn to_repr(self) {
  match self {
    WasmFunc(code) => Repr::ctor("WasmFunc", [(None, Repr(code))])
    HostFunc(_) => Repr::ctor("HostFunc", [(None, Repr::literal("<native>"))])
    ThrowingHostFunc(_) =>
      Repr::ctor("ThrowingHostFunc", [(None, Repr::literal("<native>"))])
    AsyncHostFunc(_) =>
      Repr::ctor("AsyncHostFunc", [(None, Repr::literal("<async-native>"))])
  }
}

///|
pub impl Show for FuncInst with fn output(self, logger) {
  match self {
    WasmFunc(code) => logger.write_string("WasmFunc(\{code})")
    HostFunc(_) => logger.write_string("HostFunc(<native>)")
    ThrowingHostFunc(_) => logger.write_string("ThrowingHostFunc(<native>)")
    AsyncHostFunc(_) => logger.write_string("AsyncHostFunc(<async-native>)")
  }
}

///|
/// External value for imports
pub enum ExternVal {
  Func(Int32) // function address in store
  Table(Int32) // table address in store
  Memory(Int32) // memory address in store
  Global(Int32) // global address in store
  Tag(Int32) // tag address in store (type index)
}

///|
pub fn ExternVal::func(addr : Int32) -> ExternVal {
  Func(addr)
}

///|
pub fn ExternVal::table(addr : Int32) -> ExternVal {
  Table(addr)
}

///|
pub fn ExternVal::memory(addr : Int32) -> ExternVal {
  Memory(addr)
}

///|
pub fn ExternVal::global(addr : Int32) -> ExternVal {
  Global(addr)
}

///|
pub fn ExternVal::tag(addr : Int32) -> ExternVal {
  Tag(addr)
}

///|
/// Import object: maps (module_name, name) to external values
struct Imports {
  owner : Store
  entries : Array[(String, String, ExternVal)]
}

///|
pub fn Imports::Imports(store : Store) -> Imports {
  { entries: [], owner: store, }
}

///|
pub fn Imports::add_func(
  self : Imports,
  mod_name : String,
  name : String,
  func_addr : Int32,
) -> Unit {
  self.entries.push((mod_name, name, Func(func_addr)))
}

///|
pub fn Imports::add_memory(
  self : Imports,
  mod_name : String,
  name : String,
  mem_addr : Int32,
) -> Unit {
  self.entries.push((mod_name, name, Memory(mem_addr)))
}

///|
pub fn Imports::add_table(
  self : Imports,
  mod_name : String,
  name : String,
  table_addr : Int32,
) -> Unit {
  self.entries.push((mod_name, name, Table(table_addr)))
}

///|
pub fn Imports::add_global(
  self : Imports,
  mod_name : String,
  name : String,
  global_addr : Int32,
) -> Unit {
  self.entries.push((mod_name, name, Global(global_addr)))
}

///|
pub fn Imports::add_tag(
  self : Imports,
  mod_name : String,
  name : String,
  tag_addr : Int32,
) -> Unit {
  self.entries.push((mod_name, name, Tag(tag_addr)))
}

///|
/// Add the exports of a module instance from the same store.
pub fn Imports::add_instance(
  self : Imports,
  mod_name : String,
  instance : ModuleInstance,
) -> Unit {
  for exp in instance.exports {
    let value : ExternVal = match exp.desc {
      Func(index) => Func(instance.func_addrs[index])
      Table(index) => Table(instance.table_addrs[index])
      Memory(index) => Memory(instance.mem_addrs[index])
      Global(index) => Global(instance.global_addrs[index])
      Tag(index) => Tag(instance.tag_addrs[index])
    }
    self.entries.push((mod_name, exp.name, value))
  }
}

///|
pub fn Imports::resolve(
  self : Imports,
  mod_name : String,
  name : String,
) -> ExternVal? {
  for (m, n, v) in self.entries {
    if m == mod_name && n == name {
      return Some(v)
    }
  }
  None
}

///|
pub fn Imports::check_store(
  self : Imports,
  store : Store,
) -> Unit raise RuntimeError {
  store.ensure_open()
  guard physical_equal(self.owner, store) else { raise ForeignStore }
}
