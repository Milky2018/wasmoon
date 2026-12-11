///|
/// A native global retains the reference codec and module indices it needs.
/// The context independently retains the words when it adopts the binding.
pub fn Store::prepare_native_global(
  self : Store,
  global : GlobalInstance,
  functions : ReadOnlyArray[Int32],
) -> (NativeGlobalBinding, FixedArray[Int64]) raise RuntimeError {
  guard @global_cell.NativeGlobalCell::try_alloc() is Some(cell) else {
    raise OutOfMemory
  }
  errdefer cell.close()
  let references = self.references
  let ty = global.get_type().value_type
  fn read(root : Bool) -> @types.Value raise RuntimeError {
    let raw = cell.low()
    match ty {
      FuncRef | RefFunc | RefFuncTyped(_) | RefNullFuncTyped(_) | NullFuncRef => {
        if root || raw == 0L {
          return Null
        }
        if @native_bridge.decode_store_funcref(raw) is Some(addr) {
          return FuncRef(addr)
        }
        if @native_bridge.decode_funcref_idx(raw) is Some(index) {
          return if index >= 0 && index < functions.length() {
            FuncRef(functions[index])
          } else {
            Null
          }
        }
        if @native_bridge.is_funcref_ptr(raw) {
          let ptr = @native_bridge.untag_funcref_ptr(raw)
          return match references.funcref_registry.lookup_store_addr(ptr) {
            Some(addr) => FuncRef(addr)
            None => Null
          }
        }
        FuncRef(raw.to_int())
      }
      ExternRef
      | RefExtern
      | NullExternRef
      | ExnRef
      | NullExnRef
      | AnyRef
      | NullRef
      | RefAny
      | RefEq
      | RefNullEq => references.decode_table_value(ty, -1, raw, root)
      I32 | I64 | F32 | F64 | V128 if root => Null
      V128 => V128(@types.int64_pair_to_v128_le(raw, cell.high()))
      _ => @native_bridge.i64_to_value(raw, ty)
    }
  }
  fn write(value : @types.Value) -> Unit raise RuntimeError {
    match value {
      FuncRef(addr) => {
        let word = if references.funcref_registry.lookup_ptr(addr) is Some(ptr) {
          @native_bridge.tag_funcref_ptr(ptr)
        } else if functions[:].search(addr) is Some(index) {
          @native_bridge.encode_funcref_idx(index)
        } else {
          0L
        }
        cell.write(word, 0L)
      }
      ExternRef(_) | ExnRef(_) | StructRef(_) | ArrayRef(_) | I31(_) =>
        cell.write(references.encode_table_value(value).1, 0L)
      _ => {
        let slot = @native_bridge.value_to_slot(value)
        cell.write(slot.lo, slot.hi)
      }
    }
  }
  write(global.get())
  let binding : NativeGlobalBinding = {
    address: cell.address(),
    read: () => read(false),
    root: fn() { try! read(true) },
    write,
    release: fn() { cell.close() },
  }
  (binding, cell.storage())
}
