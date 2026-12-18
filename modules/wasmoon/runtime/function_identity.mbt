///|
/// One allocation lifetime, independent of a reused function address or code.
struct FunctionIdentity {
  active : Ref[Bool]
}

///|
priv enum StoredCallable {
  Eager(FuncInst)
  LazyWasm(@validator.ValidatedModule, Int32)
}

///|
priv struct StoredFunction {
  mut callable : StoredCallable
  lifetime : FunctionIdentity
}

///|
fn StoredFunction::resolve_checked(
  self : StoredFunction,
) -> FuncInst raise RuntimeError {
  match self.callable {
    Eager(inst) => inst
    LazyWasm(validated, index) => {
      let (code, _, _) = validated.function_checked(index) catch {
        err => raise InvalidModule(err.to_string())
      }
      let inst = FuncInst::WasmFunc(code)
      self.callable = Eager(inst)
      inst
    }
  }
}

///|
fn StoredFunction::resolve(self : StoredFunction) -> FuncInst? {
  Some(self.resolve_checked()) catch {
    _ => None
  }
}

///|
fn StoredFunction::matches_validated(
  self : StoredFunction,
  validated : @validator.ValidatedModule,
  index : Int32,
) -> Bool {
  match self.callable {
    LazyWasm(source, source_idx) =>
      physical_equal(source, validated) && source_idx == index
    Eager(WasmFunc(actual)) =>
      match validated.function(index) {
        Some((expected, _, _)) => physical_equal(actual, expected)
        None => false
      }
    _ => false
  }
}

///|
pub fn FunctionIdentity::is_live(self : FunctionIdentity) -> Bool {
  self.active.val
}

///|
/// Low-level handle support: retain an allocation's identity without its closure.
pub fn Store::function_identity(
  self : Store,
  address : Int32,
) -> FunctionIdentity raise RuntimeError {
  self.ensure_open()
  guard self.funcs.get(address) is Some(function) else { raise InvalidHandle }
  function.lifetime
}

///|
impl Debug for StoredFunction with fn to_repr(self) {
  match self.callable {
    Eager(inst) => Repr(inst)
    LazyWasm(_, index) => Repr::ctor("LazyWasmFunc", [(None, Repr(index))])
  }
}
