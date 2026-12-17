///|
/// The runtime accepts a concrete type index or a negative abstract heap type.
fn heap_type(t : @types.ValueType) -> Int32 {
  match t {
    RefStruct(i) | RefNullStruct(i) => if i < 0 { -4 } else { i }
    RefArray(i) | RefNullArray(i) => if i < 0 { -5 } else { i }
    RefFuncTyped(i) | RefNullFuncTyped(i) => i
    AnyRef | RefAny => -1
    RefEq | RefNullEq => -2
    RefI31 | RefNullI31 => -3
    StructRef | RefStructAbs => -4
    ArrayRef | RefArrayAbs => -5
    FuncRef | RefFunc => -6
    ExternRef | RefExtern => -7
    NullRef | RefNone => -8
    NullFuncRef => -9
    NullExternRef => -10
    _ => -100
  }
}

///|
fn Compiler::struct_new(self : Compiler, t : Int32, default_ : Bool) -> Unit {
  let fields = self.ctx.module_.validated_struct_type_at(t).fields
  let cache = self.cache
  let n = if default_ { 0 } else { fields.length() }
  let first = cache.stack.length() - n
  cache.sync()
  if !default_ && cache.next() - cache.homes[first] > n {
    // The wide allocation ABI expects a full 16-byte slot per field.
    let start = cache.next()
    let end = start + 2 * n
    cache.peak = cache.peak.max(end)
    for i in 0..<n {
      let src = cache.homes[first + i]
      cache.out.load(0, cache.out.sp, src * 8)
      cache.out.store(0, (start + i * 2) * 8)
      if cache.stack[first + i] is Vector(_) {
        cache.out.load(0, cache.out.sp, (src + 1) * 8)
      } else {
        cache.out.imm(0, 0L)
      }
      cache.out.store(0, (start + i * 2 + 1) * 8)
    }
    self.helper(
      GcAllocStructWideSlow,
      [Imm(t), Address(start), Imm(n)],
      allocates=true,
      scratch_end=end,
    )
  } else {
    self.helper(
      GcAllocStructSlow,
      [Imm(t), Address(cache.homes[first]), Imm(n), Imm(-1), Imm(self.index)],
      allocates=true,
    )
  }
  cache.restore(first, [])
  cache.root_result()
}

///|
fn Compiler::array_new(self : Compiler, t : Int32, default_ : Bool) -> Unit {
  let cache = self.cache
  let wide = self.ctx.module_.validated_array_type_at(t).element.storage_type
    is Val(V128)
  let first = cache.stack.length() - (if default_ { 1 } else { 2 })
  let start = cache.homes[first]
  if wide {
    let init = if default_ { cache.next() } else { start }
    if default_ {
      cache.peak = cache.peak.max(init + 2)
      cache.out.imm(0, 0L)
      cache.out.store(0, init * 8)
      cache.out.store(0, init * 8 + 8)
    }
    self.helper(
      GcAllocArrayWideSlow,
      [Imm(t), Word, Address(init)],
      allocates=true,
      scratch_end=init + 2,
    )
  } else {
    self.helper(
      GcAllocArraySlow,
      [
        Imm(t),
        Word,
        if default_ {
          Imm(0)
        } else {
          At(start)
        },
        Imm(-1),
        Imm(self.index),
      ],
      allocates=true,
    )
  }
  cache.restore(first, [])
  cache.root_result()
}

///|
fn Compiler::aggregate_access(
  self : Compiler,
  t : Int32,
  field : Int32?,
  store : Bool,
  signed : Bool,
) -> Unit {
  let cache = self.cache
  let (ty, index, get, set_, wide_get, wide_set) : (
    @types.StorageType,
    HelperArg,
    @runtime.WasmRuntimeHelper,
    @runtime.WasmRuntimeHelper,
    @runtime.WasmRuntimeHelper,
    @runtime.WasmRuntimeHelper,
  ) = match field {
    Some(i) =>
      (
        self.ctx.module_.validated_struct_type_at(t).fields[i].storage_type,
        Imm(i),
        GcStructGet,
        GcStructSet,
        GcStructGetV128,
        GcStructSetV128,
      )
    None =>
      (
        self.ctx.module_.validated_array_type_at(t).element.storage_type,
        Word,
        GcArrayGet,
        GcArraySet,
        GcArrayGetV128,
        GcArraySetV128,
      )
  }
  if ty is Val(V128) {
    let slot = if store {
      cache.sync()
      cache.pop().slot()
    } else {
      cache.homes[cache.stack.length() - (if field is None { 2 } else { 1 })]
    }
    self.helper(
      if store {
        wide_set
      } else {
        wide_get
      },
      [Wide, Imm(t), index, Address(slot)],
      context=false,
    )
    if !store {
      cache.push_home(V128)
    }
  } else if store {
    self.helper(set_, [Wide, Imm(t), index, Wide], context=false)
  } else {
    self.helper(get, [Wide, Imm(t), index], context=false)
    if ty is Val(v) && v.is_reference() {
      cache.root_result()
    } else {
      if signed && ty is Packed(p) {
        cache.out.sign_extend(if p is I8 { 8 } else { 16 }, false)
      }
      cache.result()
    }
  }
}
