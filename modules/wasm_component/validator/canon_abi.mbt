///|
fn core_valtypes_for_component_valtype(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
) -> Array[@types.ValueType]? {
  match @component.canonical_abi_plan(ty, type_table, false, max_flat=17) {
    Some(plan) => if plan.contains_memory { None } else { Some(plan.flat) }
    None => None
  }
}

///|
fn core_functype_for_task_return(
  result : @component.ValType?,
  type_table : Array[@component.TypeDef?],
  pointer_type : @types.ValueType,
) -> @types.FuncType? {
  let params : Array[@types.ValueType] = []
  match result {
    None => ()
    Some(vt) =>
      match
        @component.canonical_flat_types(
          vt,
          type_table,
          pointer_type,
          max_flat=17,
        ) {
        Some(ts) =>
          if ts.length() > 16 {
            params.push(pointer_type)
          } else {
            for t in ts {
              params.push(t)
            }
          }
        None => return None
      }
  }
  Some({ params: ReadOnlyArray::from_array(params), results: [], })
}

///|
fn localize_typesig_for_abi(
  sig : TypeSig,
  out_types : Array[@component.TypeDef?],
) -> @component.ValType {
  fn push_td(td : @component.TypeDef?) -> @component.ValType {
    let idx = out_types.length()
    out_types.push(td)
    TypeIdx(idx)
  }

  let loc = (child : TypeSig) => localize_typesig_for_abi(child, out_types)
  match sig {
    Prim(p) => Prim(p)
    Tuple(items) => push_td(Some(Tuple(items.map(loc))))
    Record(fields, def_id=_) =>
      push_td(Some(Record(fields.map(f => { label: f.name, ty: loc(f.ty), }))))
    Variant(cases, def_id=_) =>
      push_td(
        Some(
          Variant(
            cases.map(c => { label: c.name, ty: c.ty.map(loc), refines: None, }),
          ),
        ),
      )
    Option(inner) => push_td(Some(Option(loc(inner))))
    Result(ok, err) => push_td(Some(Result(ok.map(loc), err.map(loc))))
    List(inner) => push_td(Some(List(loc(inner))))
    FixedList(inner, len) => push_td(Some(FixedList(loc(inner), len)))
    MapType(k, v) => push_td(Some(MapType(loc(k), loc(v))))
    Future(payload) => push_td(Some(Future(payload.map(loc))))
    Stream(payload) => push_td(Some(Stream(payload.map(loc))))
    Flags(labels, def_id=_) => push_td(Some(Flags(labels)))
    Enum(labels, def_id=_) => push_td(Some(Enum(labels)))
    Resource(_, def_id=_) =>
      push_td(Some(ResourceType(-1, 0x7f, None, HostDefined)))
    Own(_, def_id=_) => {
      let r_idx = out_types.length()
      out_types.push(Some(ResourceType(-1, 0x7f, None, HostDefined)))
      push_td(Some(Own(r_idx)))
    }
    Borrow(_, def_id=_) => {
      let r_idx = out_types.length()
      out_types.push(Some(ResourceType(-1, 0x7f, None, HostDefined)))
      push_td(Some(Borrow(r_idx)))
    }
    Other => push_td(None)
  }
}

///|
fn localize_funcsig_for_abi(
  sig : FuncSigShape,
) -> (@component.FuncType, Array[@component.TypeDef?]) {
  let out_types : Array[@component.TypeDef?] = []
  let ft : @component.FuncType = {
    is_async: sig.is_async,
    params: sig.params.map(p => {
      label: p.name,
      ty: localize_typesig_for_abi(p.ty, out_types),
    }),
    result: sig.result.map(r => localize_typesig_for_abi(r, out_types)),
  }
  (ft, out_types)
}

///|
fn ComponentScope::localize_valtype_for_abi(
  self : ComponentScope,
  ty : @component.ValType,
  scope_id : Int32,
  out_types : Array[@component.TypeDef?],
  memo : Map[(Int32, Int32), Int32],
  visiting : Map[(Int32, Int32), Bool],
) -> @component.ValType {
  match ty {
    Prim(p) => Prim(p)
    TypeIdx(idx) =>
      match self.types.slot_arena.get_slot(scope_id, idx) {
        None => {
          let out_idx = out_types.length()
          out_types.push(None)
          TypeIdx(out_idx)
        }
        Some(s) => {
          let key = (s.defining_scope_id, s.defining_idx)
          if memo.get(key) is Some(cached_idx) {
            return TypeIdx(cached_idx)
          }
          if visiting.get(key) == Some(true) {
            let out_idx = out_types.length()
            out_types.push(None)
            return TypeIdx(out_idx)
          }
          visiting.set(key, true)
          let loc = (child : @component.ValType) => {
            self.localize_valtype_for_abi(
              child,
              s.defining_scope_id,
              out_types,
              memo,
              visiting,
            )
          }
          let remapped : @component.TypeDef? = match (s.td, s.known_sig) {
            (Some(td), _) =>
              match td {
                DefValType(_)
                | ResourceType(_, _, _, _)
                | Flags(_)
                | Enum(_)
                | InstanceTypeEmpty => Some(td)
                Own(r_idx) =>
                  if loc(TypeIdx(r_idx)) is TypeIdx(new_r) {
                    Some(Own(new_r))
                  } else {
                    None
                  }
                Borrow(r_idx) =>
                  if loc(TypeIdx(r_idx)) is TypeIdx(new_r) {
                    Some(Borrow(new_r))
                  } else {
                    None
                  }
                Tuple(items) => Some(Tuple(items.map(loc)))
                Record(fields) =>
                  Some(
                    Record(fields.map(f => { label: f.label, ty: loc(f.ty), })),
                  )
                Variant(cases) =>
                  Some(
                    Variant(
                      cases.map(c => {
                        label: c.label,
                        ty: c.ty.map(loc),
                        refines: None,
                      }),
                    ),
                  )
                Option(inner) => Some(Option(loc(inner)))
                Result(ok, err) => Some(Result(ok.map(loc), err.map(loc)))
                List(inner) => Some(List(loc(inner)))
                FixedList(inner, len) => Some(FixedList(loc(inner), len))
                MapType(k, v) => Some(MapType(loc(k), loc(v)))
                Future(payload) => Some(Future(payload.map(loc)))
                Stream(payload) => Some(Stream(payload.map(loc)))
                FuncType(_) | ComponentType(_) | InstanceType(_) => None
              }
            (None, Some(sig)) =>
              match localize_typesig_for_abi(sig, out_types) {
                Prim(p) => Some(DefValType(p))
                TypeIdx(built_idx) => {
                  ignore(visiting.remove(key))
                  memo.set(key, built_idx)
                  return TypeIdx(built_idx)
                }
              }
            (None, None) => None
          }
          ignore(visiting.remove(key))
          let out_idx = out_types.length()
          out_types.push(remapped)
          memo.set(key, out_idx)
          TypeIdx(out_idx)
        }
      }
  }
}

///|
fn ComponentScope::localize_functype_for_abi(
  self : ComponentScope,
  ft : @component.FuncType,
  scope_id : Int32,
) -> (@component.FuncType, Array[@component.TypeDef?]) {
  let out_types : Array[@component.TypeDef?] = []
  let memo : Map[(Int32, Int32), Int32] = Map([])
  let visiting : Map[(Int32, Int32), Bool] = Map([])
  let abi_ft : @component.FuncType = {
    is_async: ft.is_async,
    params: ft.params.map(p => {
      label: p.label,
      ty: self.localize_valtype_for_abi(
        p.ty,
        scope_id,
        out_types,
        memo,
        visiting,
      ),
    }),
    result: ft.result.map(r => {
      self.localize_valtype_for_abi(r, scope_id, out_types, memo, visiting)
    }),
  }
  (abi_ft, out_types)
}

///|
fn canonical_async_lift_core_func_type(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
  pointer_type : @types.ValueType,
  has_callback : Bool,
) -> @types.FuncType? {
  let flat_params : Array[@types.ValueType] = []
  let mut indirect_params = false
  for p in ft.params {
    match
      @component.canonical_flat_types(
        p.ty,
        type_table,
        pointer_type,
        max_flat=17,
      ) {
      Some(ts) =>
        if !indirect_params {
          if flat_params.length() + ts.length() > 16 {
            indirect_params = true
          } else {
            for t in ts {
              flat_params.push(t)
            }
          }
        }
      None => return None
    }
  }
  let params : Array[@types.ValueType] = if indirect_params {
    [pointer_type]
  } else {
    flat_params
  }
  let results : Array[@types.ValueType] = if has_callback { [I32] } else { [] }
  Some({
    params: ReadOnlyArray::from_array(params),
    results: ReadOnlyArray::from_array(results),
  })
}

///|
fn canonical_sync_lower_core_func_type(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
  pointer_type : @types.ValueType,
) -> @types.FuncType? {
  let flat_params : Array[@types.ValueType] = []
  let mut indirect_params = false
  for p in ft.params {
    match
      @component.canonical_flat_types(
        p.ty,
        type_table,
        pointer_type,
        max_flat=17,
      ) {
      Some(ts) =>
        if !indirect_params {
          if flat_params.length() + ts.length() > 16 {
            indirect_params = true
          } else {
            for t in ts {
              flat_params.push(t)
            }
          }
        }
      None => return None
    }
  }
  let params : Array[@types.ValueType] = if indirect_params {
    [pointer_type]
  } else {
    flat_params
  }
  let results : Array[@types.ValueType] = []
  if ft.result is Some(rty) {
    match
      @component.canonical_flat_types(rty, type_table, pointer_type, max_flat=2) {
      Some(ts) =>
        if ts.length() == 1 {
          results.push(ts[0])
        } else if ts.length() > 1 {
          params.push(pointer_type)
        }
      None => return None
    }
  }
  Some({
    params: ReadOnlyArray::from_array(params),
    results: ReadOnlyArray::from_array(results),
  })
}

///|
fn canonical_async_lower_core_func_type(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
  pointer_type : @types.ValueType,
) -> @types.FuncType? {
  let flat_params : Array[@types.ValueType] = []
  let mut indirect_params = false
  for p in ft.params {
    match
      @component.canonical_flat_types(
        p.ty,
        type_table,
        pointer_type,
        max_flat=5,
      ) {
      Some(ts) =>
        if !indirect_params {
          if flat_params.length() + ts.length() > 4 {
            indirect_params = true
          } else {
            for t in ts {
              flat_params.push(t)
            }
          }
        }
      None => return None
    }
  }
  let params : Array[@types.ValueType] = if indirect_params {
    [pointer_type]
  } else {
    flat_params
  }
  if ft.result is Some(_) {
    params.push(I32)
  }
  Some({ params: ReadOnlyArray::from_array(params), results: [I32], })
}

///|
fn ComponentScope::core_functype_for_canon(
  self : ComponentScope,
  c : @component.Canon,
) -> CoreFuncEntry? {
  let plain = (ft : @types.FuncType) => Some(CoreFuncEntry::plain(ft))
  match c {
    BackpressureInc | BackpressureDec | TaskCancel =>
      plain({ params: [], results: [], })
    TaskReturn(result, opts) => {
      for opt in opts {
        if opt is CoreType(core_tyidx) &&
          self.core.types.get(core_tyidx)
          is Some(Some(Sub(st, type_idx, subtypes, rec_groups))) &&
          st.composite is Func(core_ft) {
          return Some({
            ft: core_ft,
            type_idx: Some(type_idx),
            subtypes,
            rec_groups,
          })
        }
      }
      let abi_types : Array[@component.TypeDef?] = []
      let abi_result = result.map(ty => {
        self.localize_valtype_for_abi(
          ty,
          self.types.slot_scope_id,
          abi_types,
          Map([]),
          Map([]),
        )
      })
      core_functype_for_task_return(
        abi_result,
        abi_types,
        canon_address_type(opts, self.core.memory_types),
      ).bind(plain)
    }
    ResourceNew(_) | ResourceRep(_) => plain({ params: [I32], results: [I32], })
    ResourceDrop(_) | ErrorContextDrop | ThreadResumeLater =>
      plain({ params: [I32], results: [], })
    ErrorContextNew(_) => plain({ params: [I32, I32], results: [I32], })
    ErrorContextDebugMessage(_) => plain({ params: [I32, I32], results: [], })
    StreamNew(_) | FutureNew(_) => plain({ params: [], results: [I64], })
    StreamDropReadable(_)
    | StreamDropWritable(_)
    | FutureDropReadable(_)
    | FutureDropWritable(_) => plain({ params: [I32], results: [], })
    StreamCancelRead(_, _)
    | StreamCancelWrite(_, _)
    | FutureCancelRead(_, _)
    | FutureCancelWrite(_, _) => plain({ params: [I32], results: [I32], })
    StreamRead(_, _) | StreamWrite(_, _) =>
      plain({ params: [I32, I32, I32], results: [I32], })
    FutureRead(_, _) | FutureWrite(_, _) =>
      plain({ params: [I32, I32], results: [I32], })
    WaitableSetNew | ThreadIndex | ThreadSuspend(_) =>
      plain({ params: [], results: [I32], })
    WaitableSetWait(_, _) | WaitableSetPoll(_, _) | ThreadNewIndirect(_, _) =>
      plain({ params: [I32, I32], results: [I32], })
    WaitableSetDrop => plain({ params: [I32], results: [], })
    WaitableJoin => plain({ params: [I32, I32], results: [], })
    SubtaskDrop => plain({ params: [I32], results: [], })
    SubtaskCancel(_) => plain({ params: [I32], results: [I32], })
    ThreadYield(_) => plain({ params: [], results: [I32], })
    ThreadSuspendThenResume(_)
    | ThreadYieldThenResume(_)
    | ThreadSuspendThenPromote(_)
    | ThreadYieldThenPromote(_) => plain({ params: [I32], results: [I32], })
    ContextGet(vt, _) => plain({ params: [], results: [vt], })
    ContextSet(vt, _) => plain({ params: [vt], results: [], })
    Lower(func_idx, opts) => {
      let mut is_async = false
      for opt in opts {
        if opt is Async {
          is_async = true
        }
        if opt is CoreType(core_tyidx) &&
          self.core.types.get(core_tyidx)
          is Some(Some(Sub(st, type_idx, subtypes, rec_groups))) &&
          st.composite is Func(core_ft) {
          return Some({
            ft: core_ft,
            type_idx: Some(type_idx),
            subtypes,
            rec_groups,
          })
        }
      }
      let localized = match self.items.func_slots.get(func_idx).bind(v => v) {
        Some(slot) if slot.td is Some(FuncType(ft)) =>
          Some(self.localize_functype_for_abi(ft, slot.defining_scope_id))
        _ => self.func_sig_at(func_idx).map(localize_funcsig_for_abi)
      }
      guard localized is Some((abi_ft, ft_types)) else { return None }
      let addr = canon_address_type(opts, self.core.memory_types)
      if is_async {
        canonical_async_lower_core_func_type(abi_ft, ft_types, addr).bind(plain)
      } else {
        canonical_sync_lower_core_func_type(abi_ft, ft_types, addr).bind(plain)
      }
    }
    Lift(_, _, _) => None
  }
}

///|
fn canon_address_type(
  opts : Array[@component.CanonOpt],
  core_memory_types : Array[@types.MemoryType?],
) -> @types.ValueType {
  for opt in opts {
    if opt is Memory(idx) {
      return core_memory_address_type(Some(idx), core_memory_types)
    }
  }
  I32
}

///|
fn core_memory_address_type(
  memory : Int32?,
  core_memory_types : Array[@types.MemoryType?],
) -> @types.ValueType {
  if memory is Some(idx) && core_memory_types[idx] is Some(mt) && mt.is_memory64 {
    I64
  } else {
    I32
  }
}

///|
priv struct CheckedCanonOptions {
  memory : Int32?
  realloc : Int32?
  post_return : Int32?
  core_type : Int32?
  callback : Int32?
  string_encoding : @component.StringEncoding
  is_gc : Bool
  is_async : Bool
}

///|
fn check_canon_options(
  opts : Array[@component.CanonOpt],
) -> CheckedCanonOptions raise ComponentValidationError {
  let mut seen = 0
  let mut memory = None
  let mut realloc = None
  let mut post_return = None
  let mut core_type = None
  let mut callback = None
  let mut string_encoding : @component.StringEncoding = Utf8
  let mut is_gc = false
  let mut is_async = false
  for opt in opts {
    let (kind, name) = match opt {
      StringEncoding(enc) => {
        string_encoding = enc
        (0, "string-encoding")
      }
      Memory(idx) => {
        memory = Some(idx)
        (1, "memory")
      }
      Realloc(idx) => {
        realloc = Some(idx)
        (2, "realloc")
      }
      PostReturn(idx) => {
        post_return = Some(idx)
        (3, "post-return")
      }
      CoreType(idx) => {
        core_type = Some(idx)
        (4, "core-type")
      }
      Gc => {
        is_gc = true
        (5, "gc")
      }
      Callback(idx) => {
        callback = Some(idx)
        (6, "callback")
      }
      Async => {
        is_async = true
        (7, "async")
      }
    }
    let bit = 1 << kind
    if (seen & bit) != 0 {
      raise DuplicateCanonOption(name)
    }
    seen = seen | bit
  }
  {
    memory,
    realloc,
    post_return,
    core_type,
    callback,
    string_encoding,
    is_gc,
    is_async,
  }
}

///|
fn ComponentScope::validate_canon_option_indices(
  self : ComponentScope,
  options : CheckedCanonOptions,
) -> Unit raise ComponentValidationError {
  let memory_count = self.core.memory_types.length()
  let function_count = self.core.func_types.length()
  let core_type_count = if self.counts.core_type > self.core.types.length() {
    self.counts.core_type
  } else {
    self.core.types.length()
  }
  if options.memory is Some(idx) {
    if idx < 0 || idx >= memory_count {
      raise InvalidCoreMemoryIndex(idx)
    }
    if self.core.memory_types[idx] is Some(mt) && mt.is_shared {
      raise SectionParseError(8, "canonical memory cannot be shared")
    }
  }
  if options.realloc is Some(idx) && (idx < 0 || idx >= function_count) {
    raise InvalidCoreFuncIndex(idx)
  }
  if options.post_return is Some(idx) && (idx < 0 || idx >= function_count) {
    raise InvalidCoreFuncIndex(idx)
  }
  if options.core_type is Some(idx) {
    if idx < 0 || idx >= core_type_count {
      raise InvalidCoreTypeIndex(idx)
    }
    if !options.is_gc {
      raise CanonOptionNotAllowed("core-type")
    }
  }
  if options.callback is Some(idx) && (idx < 0 || idx >= function_count) {
    raise InvalidCoreFuncIndex(idx)
  }
}

///|
fn gc_abi_concrete_subtype(
  vt : @types.ValueType,
  subtypes : Array[@types.SubType?],
) -> @types.SubType? {
  match vt {
    RefStruct(idx)
    | RefNullStruct(idx)
    | RefArray(idx)
    | RefNullArray(idx)
    | RefFuncTyped(idx)
    | RefNullFuncTyped(idx)
    | RefContTyped(idx)
    | RefNullContTyped(idx) => subtypes.get(idx).bind(v => v)
    _ => None
  }
}

///|
fn gc_abi_storagetype_compatible(
  ty : @component.ValType,
  ft_types : Array[@component.TypeDef?],
  storage : @types.StorageType,
  subtypes : Array[@types.SubType?],
  string_encoding : @component.StringEncoding,
) -> Bool raise ComponentValidationError {
  let mut cur = ty
  while cur is TypeIdx(idx) {
    match ft_types.get(idx) {
      Some(Some(DefValType(p))) => cur = Prim(p)
      Some(None) => return true
      _ => break
    }
  }
  match cur {
    Prim(Bool | S8 | U8) => storage == Packed(I8)
    Prim(S16 | U16) => storage == Packed(I16)
    other => {
      guard storage is Val(vt) else { return false }
      gc_abi_valtype_compatible(other, ft_types, vt, subtypes, string_encoding)
    }
  }
}

///|
fn gc_abi_valtype_compatible(
  ty : @component.ValType,
  ft_types : Array[@component.TypeDef?],
  vt : @types.ValueType,
  subtypes : Array[@types.SubType?],
  string_encoding : @component.StringEncoding,
) -> Bool raise ComponentValidationError {
  match ty {
    Prim(Bool | S8 | U8 | S16 | U16 | S32 | U32 | Char) => vt == I32
    Prim(S64 | U64) => vt == I64
    Prim(F32) => vt == F32
    Prim(F64) => vt == F64
    Prim(ErrorContext) => vt == ExternRef || vt == RefExtern
    Prim(String) => {
      guard gc_abi_concrete_subtype(vt, subtypes) is Some(st) &&
        st.composite is Array(arr) else {
        return false
      }
      let expected_elem : @types.StorageType = match string_encoding {
        Utf16 => Packed(I16)
        Utf8 | Latin1Utf16 => Packed(I8)
      }
      arr.element.storage_type == expected_elem
    }
    TypeIdx(idx) => {
      guard ft_types.get(idx) is Some(entry) else { return false }
      guard entry is Some(td) else { return true }
      match td {
        DefValType(p) =>
          gc_abi_valtype_compatible(
            Prim(p),
            ft_types,
            vt,
            subtypes,
            string_encoding,
          )
        Flags(_) | Enum(_) => vt == I32
        Own(_) | Borrow(_) | ResourceType(_, _, _, _) | Future(_) | Stream(_) =>
          vt == ExternRef || vt == RefExtern
        List(elem) | FixedList(elem, _) => {
          guard gc_abi_concrete_subtype(vt, subtypes) is Some(st) &&
            st.composite is Array(arr) else {
            return false
          }
          gc_abi_storagetype_compatible(
            elem,
            ft_types,
            arr.element.storage_type,
            subtypes,
            string_encoding,
          )
        }
        MapType(_, _) =>
          raise SectionParseError(
            8, "GC lowering for component `map` type is not yet implemented",
          )
        Record(fields) => {
          guard gc_abi_concrete_subtype(vt, subtypes) is Some(st) &&
            st.composite is Struct(s) &&
            s.fields.length() == fields.length() else {
            return false
          }
          for i in 0..<fields.length() {
            if !gc_abi_storagetype_compatible(
                fields[i].ty,
                ft_types,
                s.fields[i].storage_type,
                subtypes,
                string_encoding,
              ) {
              return false
            }
          }
          true
        }
        Tuple(items) => {
          guard gc_abi_concrete_subtype(vt, subtypes) is Some(st) &&
            st.composite is Struct(s) &&
            s.fields.length() == items.length() else {
            return false
          }
          for i in 0..<items.length() {
            if !gc_abi_storagetype_compatible(
                items[i],
                ft_types,
                s.fields[i].storage_type,
                subtypes,
                string_encoding,
              ) {
              return false
            }
          }
          true
        }
        Variant(_) | Option(_) | Result(_, _) => {
          guard gc_abi_concrete_subtype(vt, subtypes) is Some(st) &&
            st.composite is Struct(s) else {
            return false
          }
          s.fields.is_empty()
        }
        FuncType(_) | ComponentType(_) | InstanceTypeEmpty | InstanceType(_) =>
          false
      }
    }
  }
}

///|
fn validate_gc_canon_signature(
  abi_ft : @component.FuncType,
  ft_types : Array[@component.TypeDef?],
  core_ft : @types.FuncType,
  subtypes : Array[@types.SubType?],
  string_encoding : @component.StringEncoding,
  context : String,
) -> Unit raise ComponentValidationError {
  if core_ft.params.length() != abi_ft.params.length() {
    raise CanonCoreFuncTypeMismatch("\{context} core signature mismatch")
  }
  for i in 0..<abi_ft.params.length() {
    if !gc_abi_valtype_compatible(
        abi_ft.params[i].ty,
        ft_types,
        core_ft.params[i],
        subtypes,
        string_encoding,
      ) {
      raise CanonCoreFuncTypeMismatch("\{context} core signature mismatch")
    }
  }
  match abi_ft.result {
    None =>
      if !core_ft.results.is_empty() {
        raise CanonCoreFuncTypeMismatch("\{context} core signature mismatch")
      }
    Some(rty) =>
      if core_ft.results.length() != 1 ||
        !gc_abi_valtype_compatible(
          rty,
          ft_types,
          core_ft.results[0],
          subtypes,
          string_encoding,
        ) {
        raise CanonCoreFuncTypeMismatch("\{context} core signature mismatch")
      }
  }
}

///|
fn CheckedCanonOptions::validate_realloc(
  self : CheckedCanonOptions,
  core_memory_types : Array[@types.MemoryType?],
  core_func_types : Array[CoreFuncEntry?],
) -> Unit raise ComponentValidationError {
  if self.realloc is Some(idx) {
    guard self.memory is Some(_) else { raise MissingCanonOption("memory") }
    if core_func_types[idx] is Some(core_fe) {
      let addr = core_memory_address_type(self.memory, core_memory_types)
      let expected : @types.FuncType = {
        params: [addr, addr, addr, addr],
        results: [addr],
      }
      if core_fe.ft != expected {
        raise CanonCoreFuncTypeMismatch(
          "canonical option `realloc` uses a core function with an incorrect signature",
        )
      }
    }
  }
}

///|
fn ComponentScope::validate_canon_lift(
  self : ComponentScope,
  core_func_idx : Int32,
  opts : Array[@component.CanonOpt],
  tyidx : Int32,
) -> Unit raise ComponentValidationError {
  let type_table = self.types.table
  let core_memory_types = self.core.memory_types
  let core_func_types = self.core.func_types
  let options = check_canon_options(opts)
  if options.callback is Some(_) && !options.is_async {
    raise CanonOptionNotAllowed("callback")
  }
  if options.is_async && options.post_return is Some(_) {
    raise CanonOptionNotAllowed("post-return")
  }
  if options.core_type is Some(_) {
    raise CanonOptionNotAllowed("core-type")
  }
  self.validate_canon_option_indices(options)
  if options.callback is Some(cb_idx) && core_func_types[cb_idx] is Some(cb_fe) {
    let expected_cb : @types.FuncType = {
      params: [I32, I32, I32],
      results: [I32],
    }
    if cb_fe.ft != expected_cb {
      raise CanonCoreFuncTypeMismatch(
        "canonical option `callback` uses a core function with an incorrect signature",
      )
    }
  }
  if core_func_idx < 0 || core_func_idx >= core_func_types.length() {
    raise InvalidCoreFuncIndex(core_func_idx)
  }
  check_typeidx(tyidx, type_table.length())
  match type_table[tyidx] {
    Some(FuncType(ft)) => {
      let def_scope_id = self
        .get_local_slot(tyidx)
        .map(s => s.defining_scope_id)
        .unwrap_or(self.types.slot_scope_id)
      let (abi_ft, ft_types) = self.localize_functype_for_abi(ft, def_scope_id)
      if options.is_async && !abi_ft.is_async {
        raise CanonAsyncTypeMismatch(tyidx)
      }
      options.validate_realloc(core_memory_types, core_func_types)
      if options.post_return is Some(idx) &&
        (core_func_types[core_func_idx], core_func_types[idx])
        is (Some(lifted_fe), Some(post_fe)) {
        let expected : @types.FuncType = {
          params: lifted_fe.ft.results,
          results: [],
        }
        if post_fe.ft != expected {
          raise CanonCoreFuncTypeMismatch(
            "canonical option `post-return` uses a core function with an incorrect signature",
          )
        }
      }
      if options.is_gc {
        if core_func_types[core_func_idx] is Some(core_fe) {
          validate_gc_canon_signature(
            abi_ft,
            ft_types,
            core_fe.ft,
            core_fe.subtypes,
            options.string_encoding,
            "canon lift",
          )
        }
      } else {
        let needs_memory = if options.is_async {
          functype_params_need_memory(abi_ft, ft_types)
        } else {
          functype_needs_memory(abi_ft, ft_types)
        }
        if needs_memory && options.memory is None {
          raise MissingCanonOption("memory")
        }
        if functype_needs_realloc_for_lift(abi_ft, ft_types) &&
          options.realloc is None {
          raise MissingCanonOption("realloc")
        }
        let addr = core_memory_address_type(options.memory, core_memory_types)
        let expected_core_ft_opt = if options.is_async {
          canonical_async_lift_core_func_type(
            abi_ft,
            ft_types,
            addr,
            options.callback is Some(_),
          )
        } else {
          @component.canonical_lift_core_func_type(abi_ft, ft_types, addr)
        }
        if (core_func_types[core_func_idx], expected_core_ft_opt)
          is (Some(core_fe), Some(expected_core_ft)) &&
          core_fe.ft != expected_core_ft {
          raise CanonCoreFuncTypeMismatch("canon lift core signature mismatch")
        }
      }
    }
    None => ()
    _ => raise CanonExpectedFuncType(tyidx)
  }
}

///|
fn ComponentScope::validate_canon_lower(
  self : ComponentScope,
  func_idx : Int32,
  opts : Array[@component.CanonOpt],
) -> Unit raise ComponentValidationError {
  let core_memory_types = self.core.memory_types
  let core_func_types = self.core.func_types
  let func_slots = self.items.func_slots
  let options = check_canon_options(opts)
  if options.post_return is Some(_) {
    raise CanonOptionNotAllowed("post-return")
  }
  if options.callback is Some(_) {
    raise CanonOptionNotAllowed("callback")
  }
  self.validate_canon_option_indices(options)
  if options.is_gc {
    guard options.core_type is Some(core_tyidx) else {
      raise MissingCanonOption("core-type")
    }
    match self.core.types.get(core_tyidx).bind(v => v) {
      Some(Sub(st, _, _, _)) if st.composite is Func(_) => ()
      Some(_) =>
        raise SectionParseError(
          8, "canonical option `core-type` must reference a core function type",
        )
      None => ()
    }
  }
  if func_idx < 0 || func_idx >= func_slots.length() {
    raise InvalidFuncIndex(func_idx)
  }
  let localized = match func_slots[func_idx] {
    Some(slot) if slot.td is Some(FuncType(ft)) =>
      Some(self.localize_functype_for_abi(ft, slot.defining_scope_id))
    _ => self.func_sig_at(func_idx).map(localize_funcsig_for_abi)
  }
  if localized is Some((abi_ft, ft_types)) {
    if options.is_async && !abi_ft.is_async {
      raise CanonAsyncTypeMismatch(func_idx)
    }
    options.validate_realloc(core_memory_types, core_func_types)
    if options.is_gc {
      if options.core_type is Some(core_tyidx) &&
        self.core.types.get(core_tyidx).bind(v => v)
        is Some(Sub(st, _, subtypes, _)) &&
        st.composite is Func(core_ft) {
        validate_gc_canon_signature(
          abi_ft,
          ft_types,
          core_ft,
          subtypes,
          options.string_encoding,
          "canon lower",
        )
      }
    } else {
      let needs_mem = if options.is_async {
        functype_async_lower_needs_memory(abi_ft, ft_types)
      } else {
        functype_needs_memory(abi_ft, ft_types)
      }
      if needs_mem && options.memory is None {
        raise MissingCanonOption("memory")
      }
      if functype_needs_realloc_for_lower(abi_ft, ft_types) &&
        options.realloc is None {
        raise MissingCanonOption("realloc")
      }
    }
  }
}

///|
fn functype_async_lower_needs_memory(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  if ft.result is Some(_) {
    return true
  }
  let mut param_count = 0
  for p in ft.params {
    match core_valtypes_for_component_valtype(p.ty, type_table) {
      Some(ts) => {
        param_count += ts.length()
        if param_count > 4 {
          return true
        }
      }
      None => return true
    }
  }
  false
}

///|
fn ComponentScope::validate_canon_task_return(
  self : ComponentScope,
  result : @component.ValType?,
  opts : Array[@component.CanonOpt],
) -> Unit raise ComponentValidationError {
  let options = check_canon_options(opts)
  for opt in opts {
    match opt {
      Async => raise CanonOptionNotAllowed("async")
      Callback(_) => raise CanonOptionNotAllowed("callback")
      PostReturn(_) => raise CanonOptionNotAllowed("post-return")
      Realloc(_) => raise CanonOptionNotAllowed("realloc")
      _ => ()
    }
  }
  self.validate_canon_option_indices(options)
  if result is Some(ty) {
    validate_valtype(ty, self.types.table)
  }
  let abi_types : Array[@component.TypeDef?] = []
  let abi_result = result.map(ty => {
    self.localize_valtype_for_abi(
      ty,
      self.types.slot_scope_id,
      abi_types,
      Map([]),
      Map([]),
    )
  })
  if options.is_gc {
    guard options.core_type is Some(core_tyidx) else {
      raise MissingCanonOption("core-type")
    }
    match self.core.types.get(core_tyidx).bind(v => v) {
      Some(Sub(st, _, subtypes, _)) =>
        match st.composite {
          Func(core_ft) => {
            let synthetic_ft : @component.FuncType = {
              is_async: false,
              params: match abi_result {
                Some(r) => [{ label: "result", ty: r, }]
                None => []
              },
              result: None,
            }
            validate_gc_canon_signature(
              synthetic_ft,
              abi_types,
              core_ft,
              subtypes,
              options.string_encoding,
              "canon task.return",
            )
          }
          _ =>
            raise SectionParseError(
              8, "canonical option `core-type` must reference a core function type",
            )
        }
      Some(Module(_)) =>
        raise SectionParseError(
          8, "canonical option `core-type` must reference a core function type",
        )
      None => ()
    }
  } else if options.memory is None &&
    functype_async_lift_needs_memory(
      { is_async: true, params: [], result: abi_result, },
      abi_types,
    ) {
    raise MissingCanonOption("memory")
  }
}

///|
fn ComponentScope::validate_canon(
  self : ComponentScope,
  c : @component.Canon,
) -> Unit raise ComponentValidationError {
  let type_table = self.types.table
  let local_resource_types = self.types.local_resources
  let type_bound = type_table.length()
  let counts = self.counts
  match c {
    Lift(core_func_idx, opts, tyidx) =>
      self.validate_canon_lift(core_func_idx, opts, tyidx)
    Lower(func_idx, opts) => self.validate_canon_lower(func_idx, opts)
    ResourceNew(tyidx) | ResourceRep(tyidx) => {
      if tyidx < 0 || tyidx >= type_bound || tyidx >= type_table.length() {
        raise SectionParseError(8, "type index out of bounds")
      }
      if tyidx >= local_resource_types.length() || !local_resource_types[tyidx] {
        raise SectionParseError(8, "not a local resource")
      }
      if !(type_table[tyidx] is Some(ResourceType(_, _, _, _))) {
        raise SectionParseError(8, "not a resource type")
      }
    }
    ResourceDrop(tyidx) => {
      if tyidx < 0 || tyidx >= type_bound || tyidx >= type_table.length() {
        raise SectionParseError(8, "type index out of bounds")
      }
      match type_table[tyidx] {
        Some(ResourceType(_, _, _, _)) | None => ()
        Some(_) => raise SectionParseError(8, "not a resource type")
      }
    }
    TaskReturn(result, opts) => self.validate_canon_task_return(result, opts)
    WaitableSetWait(_, mem) | WaitableSetPoll(_, mem) => {
      if mem < 0 || mem >= counts.core_memory {
        raise InvalidCoreMemoryIndex(mem)
      }
      if self.core.memory_types.get(mem).bind(v => v) is Some(mt) &&
        mt.is_shared {
        raise SectionParseError(8, "canonical memory cannot be shared")
      }
    }
    ThreadNewIndirect(ty, tbl) => {
      if ty < 0 || ty >= counts.core_type {
        raise InvalidCoreTypeIndex(ty)
      }
      if self.core.types.get(ty).bind(v => v) is Some(entry) {
        let expected_start : @types.FuncType = { params: [I32], results: [], }
        match entry {
          Sub(st, _, _, _) if st.composite is Func(ft) && ft == expected_start =>
            ()
          _ =>
            raise SectionParseError(
              8, "start function must take a single `i32` argument",
            )
        }
      }
      if tbl < 0 || tbl >= counts.core_table {
        raise InvalidCoreTableIndex(tbl)
      }
      if self.core.table_types.get(tbl).bind(v => v) is Some(te) {
        let is_funcref = match te.tt.elem_type {
          FuncRef => true
          _ => false
        }
        if te.tt.is_table64 || !is_funcref {
          raise SectionParseError(
            8, "table is not a 32-bit table of (ref null (func))",
          )
        }
      }
    }
    ErrorContextNew(opts) => {
      let options = check_canon_options(opts)
      for opt in opts {
        match opt {
          Memory(_) | Realloc(_) | StringEncoding(_) => ()
          Async => raise CanonOptionNotAllowed("async")
          Callback(_) => raise CanonOptionNotAllowed("callback")
          PostReturn(_) => raise CanonOptionNotAllowed("post-return")
          Gc => raise CanonOptionNotAllowed("gc")
          CoreType(_) => raise CanonOptionNotAllowed("core-type")
        }
      }
      self.validate_canon_option_indices(options)
      if options.memory is None {
        raise MissingCanonOption("memory")
      }
      options.validate_realloc(self.core.memory_types, self.core.func_types)
    }
    ErrorContextDebugMessage(opts) => {
      let options = check_canon_options(opts)
      for opt in opts {
        match opt {
          Memory(_) | Realloc(_) | StringEncoding(_) => ()
          Async => raise CanonOptionNotAllowed("async")
          Callback(_) => raise CanonOptionNotAllowed("callback")
          PostReturn(_) => raise CanonOptionNotAllowed("post-return")
          Gc => raise CanonOptionNotAllowed("gc")
          CoreType(_) => raise CanonOptionNotAllowed("core-type")
        }
      }
      self.validate_canon_option_indices(options)
      if options.memory is None {
        raise MissingCanonOption("memory")
      }
      if options.realloc is None {
        raise MissingCanonOption("realloc")
      }
      options.validate_realloc(self.core.memory_types, self.core.func_types)
    }
    StreamNew(ty)
    | StreamDropReadable(ty)
    | StreamDropWritable(ty)
    | StreamCancelRead(ty, _)
    | StreamCancelWrite(ty, _) => {
      check_typeidx(ty, type_bound)
      match type_table[ty] {
        Some(Stream(_)) | None => ()
        Some(_) => raise SectionParseError(8, "not a `stream` type")
      }
    }
    FutureNew(ty)
    | FutureDropReadable(ty)
    | FutureDropWritable(ty)
    | FutureCancelRead(ty, _)
    | FutureCancelWrite(ty, _) => {
      check_typeidx(ty, type_bound)
      match type_table[ty] {
        Some(Future(_)) | None => ()
        Some(_) => raise SectionParseError(8, "not a `future` type")
      }
    }
    StreamRead(ty, opts)
    | StreamWrite(ty, opts)
    | FutureRead(ty, opts)
    | FutureWrite(ty, opts) => {
      check_typeidx(ty, type_bound)
      let is_stream = c is StreamRead(_, _) || c is StreamWrite(_, _)
      let is_read = c is StreamRead(_, _) || c is FutureRead(_, _)
      let payload_opt : @component.ValType?? = match
        (is_stream, type_table[ty]) {
        (true, Some(Stream(elem))) => Some(elem)
        (false, Some(Future(elem))) => Some(elem)
        (_, None) => None
        (true, Some(_)) => raise SectionParseError(8, "not a `stream` type")
        (false, Some(_)) => raise SectionParseError(8, "not a `future` type")
      }
      let options = check_canon_options(opts)
      for opt in opts {
        match opt {
          Memory(_) | Realloc(_) | StringEncoding(_) | Async => ()
          Callback(_) => raise CanonOptionNotAllowed("callback")
          PostReturn(_) => raise CanonOptionNotAllowed("post-return")
          Gc => raise CanonOptionNotAllowed("gc")
          CoreType(_) => raise CanonOptionNotAllowed("core-type")
        }
      }
      self.validate_canon_option_indices(options)
      options.validate_realloc(self.core.memory_types, self.core.func_types)
      if payload_opt is Some(Some(elem_ty)) {
        if options.memory is None {
          raise MissingCanonOption("memory")
        }
        if is_read {
          let def_scope_id = self
            .get_local_slot(ty)
            .map(s => s.defining_scope_id)
            .unwrap_or(self.types.slot_scope_id)
          let abi_types : Array[@component.TypeDef?] = []
          let loc_elem = self.localize_valtype_for_abi(
            elem_ty,
            def_scope_id,
            abi_types,
            Map([]),
            Map([]),
          )
          if valtype_contains_list_or_string(loc_elem, abi_types, Map([])) &&
            options.realloc is None {
            raise MissingCanonOption("realloc")
          }
        }
      }
    }
    ContextGet(vt, idx) | ContextSet(vt, idx) => {
      match vt {
        I32 | I64 => ()
        _ =>
          raise SectionParseError(
            8, "`context` canonical builtins only support `i32` or `i64`",
          )
      }
      if idx != 0 && idx != 1 {
        raise SectionParseError(
          8,
          "`context` immediate must be zero or one: \{idx}",
        )
      }
      match self.core.context_type {
        None => self.core.context_type = Some(vt)
        Some(prev) =>
          if prev != vt {
            raise SectionParseError(
              8, "`context` type must match previous context type",
            )
          }
      }
    }
    _ => ()
  }
}

///|
fn functype_needs_memory(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  // Canonical ABI uses linear memory when:
  // - any param/result type itself needs memory (e.g. string/list), or
  // - the flattened parameter list is too large (>16), or
  // - the result can't be represented as a single core value.
  let mut param_count = 0
  for p in ft.params {
    match core_valtypes_for_component_valtype(p.ty, type_table) {
      Some(ts) => {
        param_count += ts.length()
        if param_count > 16 {
          return true
        }
      }
      None => return true
    }
  }
  match ft.result {
    None => false
    Some(r) =>
      match core_valtypes_for_component_valtype(r, type_table) {
        None => true
        Some(ts) => ts.length() != 1
      }
  }
}

///|
fn functype_params_need_memory(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  let mut param_count = 0
  for p in ft.params {
    match core_valtypes_for_component_valtype(p.ty, type_table) {
      Some(ts) => {
        param_count += ts.length()
        if param_count > 16 {
          return true
        }
      }
      None => return true
    }
  }
  false
}

///|
fn functype_async_lift_needs_memory(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  if functype_params_need_memory(ft, type_table) {
    return true
  }
  match ft.result {
    None => false
    Some(r) =>
      match core_valtypes_for_component_valtype(r, type_table) {
        None => true
        Some(ts) => ts.length() > 16
      }
  }
}

///|
fn valtype_contains_list_or_string(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Unit],
) -> Bool {
  match ty {
    Prim(String) => true
    Prim(_) => false
    TypeIdx(idx) =>
      if idx < 0 || idx >= type_table.length() || visiting.get(idx) is Some(_) {
        false
      } else {
        visiting.set(idx, ())
        let found = match type_table[idx] {
          None => false
          Some(td) =>
            match td {
              DefValType(String) | List(_) | MapType(_, _) => true
              DefValType(_)
              | Flags(_)
              | Enum(_)
              | Own(_)
              | Borrow(_)
              | ResourceType(_, _, _, _)
              | Stream(_)
              | Future(_)
              | InstanceTypeEmpty => false
              FixedList(element, _) =>
                valtype_contains_list_or_string(element, type_table, visiting)
              Record(fields) => {
                let mut any = false
                for field in fields {
                  if valtype_contains_list_or_string(
                      field.ty,
                      type_table,
                      visiting,
                    ) {
                    any = true
                    break
                  }
                }
                any
              }
              Variant(cases) => {
                let mut any = false
                for variant_case in cases {
                  if variant_case.ty is Some(case_ty) &&
                    valtype_contains_list_or_string(
                      case_ty, type_table, visiting,
                    ) {
                    any = true
                    break
                  }
                }
                any
              }
              Tuple(types) => {
                let mut any = false
                for element in types {
                  if valtype_contains_list_or_string(
                      element, type_table, visiting,
                    ) {
                    any = true
                    break
                  }
                }
                any
              }
              Option(inner) =>
                valtype_contains_list_or_string(inner, type_table, visiting)
              Result(ok, err) => {
                let ok_has = match ok {
                  Some(inner) =>
                    valtype_contains_list_or_string(inner, type_table, visiting)
                  None => false
                }
                let err_has = match err {
                  Some(inner) =>
                    valtype_contains_list_or_string(inner, type_table, visiting)
                  None => false
                }
                ok_has || err_has
              }
              FuncType(_) | ComponentType(_) | InstanceType(_) => false
            }
        }
        visiting.remove(idx) |> ignore
        found
      }
  }
}

///|
fn functype_needs_realloc_for_lift(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  // For canon lift, `realloc` is required when the wrapper must allocate/write
  // linear memory to pass params (strings/lists or indirect args).
  let mut param_count = 0
  for p in ft.params {
    if valtype_contains_list_or_string(p.ty, type_table, Map([])) {
      return true
    }
    match core_valtypes_for_component_valtype(p.ty, type_table) {
      Some(ts) => {
        param_count += ts.length()
        if param_count > 16 {
          return true
        }
      }
      None => return true
    }
  }
  // Results are lifted from memory written by the core callee. Reading a
  // string/list result needs `memory`, but does not allocate through the
  // component's realloc function.
  false
}

///|
fn functype_needs_realloc_for_lower(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
) -> Bool {
  // Canon lower reads parameters already written by the core caller, so
  // dynamic parameters only require `memory`. A dynamic result is written
  // back into that memory and therefore requires the supplied allocator.
  match ft.result {
    Some(result_ty) =>
      valtype_contains_list_or_string(result_ty, type_table, Map([]))
    None => false
  }
}
