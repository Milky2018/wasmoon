///|
/// Structural value/function type signatures and cycle-free `SlotArena`
/// lexical type resolution.

///|
#derive(Eq)
priv struct ParamShape {
  name : String
  ty : TypeSig
}

///|
#derive(Eq)
priv struct FuncSigShape {
  is_async : Bool
  params : Array[ParamShape]
  result : TypeSig?
}

///|
priv enum ExportedTypeInfo {
  Existing(Int32)
  Resource(Int32)
  Opaque
}

///|
/// Structural signature for component types and values.
#derive(Debug, Eq)
priv enum TypeSig {
  Prim(@component.PrimValType)
  Tuple(Array[TypeSig])
  Record(Array[TypeFieldSig])
  Variant(Array[TypeCaseSig])
  Option(TypeSig)
  Result(TypeSig?, TypeSig?)
  List(TypeSig)
  FixedList(TypeSig, Int32)
  MapType(TypeSig, TypeSig)
  Future(TypeSig?)
  Stream(TypeSig?)
  Flags(Array[String])
  Enum(Array[String])
  Resource(Int32)
  Own(Int32)
  Borrow(Int32)
  Other
}

///|
#derive(Debug, Eq)
priv struct TypeFieldSig {
  name : String
  ty : TypeSig
}

///|
#derive(Debug, Eq)
priv struct TypeCaseSig {
  name : String
  ty : TypeSig?
}

///|
fn typeidx_of_typesig(
  sig : TypeSig,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
) -> Int32? {
  if sig is Other {
    return None
  }
  for i in 0..<type_table.length() {
    if type_sig_of_typeidx(i, type_table, resource_ids) == sig {
      return Some(i)
    }
  }
  None
}

///|
fn typeidx_of_typesig_prefer_named(
  sig : TypeSig,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  preferred_named_types : Map[Int32, Int32]?,
) -> Int32? {
  if sig is Other {
    return None
  }
  if preferred_named_types is Some(named_types) {
    for (idx, _) in named_types.iter() {
      if idx >= 0 &&
        idx < type_table.length() &&
        type_sig_of_typeidx(idx, type_table, resource_ids) == sig {
        return Some(idx)
      }
    }
  }
  typeidx_of_typesig(sig, type_table, resource_ids)
}

///|
fn valtype_of_typesig(
  sig : TypeSig,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  preferred_named_types : Map[Int32, Int32]?,
) -> @component.ValType? {
  match sig {
    Prim(p) => Some(Prim(p))
    _ =>
      typeidx_of_typesig_prefer_named(
        sig, type_table, resource_ids, preferred_named_types,
      ).map(idx => TypeIdx(idx))
  }
}

///|
fn opt_valtype_of_typesig(
  sig : TypeSig?,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  preferred_named_types : Map[Int32, Int32]?,
) -> @component.ValType?? {
  match sig {
    None => Some(None)
    Some(t) =>
      valtype_of_typesig(t, type_table, resource_ids, preferred_named_types).map(v => {
          Some(v)
        },
      )
  }
}

///|
fn typedef_of_typesig(
  sig : TypeSig,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  preferred_named_types : Map[Int32, Int32]?,
) -> @component.TypeDef? {
  let resolve_vt = (s : TypeSig) => {
    valtype_of_typesig(s, type_table, resource_ids, preferred_named_types)
  }
  let resolve_opt_vt = (s : TypeSig?) => {
    opt_valtype_of_typesig(s, type_table, resource_ids, preferred_named_types)
  }
  match sig {
    Prim(p) => Some(DefValType(p))
    Tuple(ts) => {
      let out : Array[@component.ValType] = []
      for t in ts {
        guard resolve_vt(t) is Some(v) else { return None }
        out.push(v)
      }
      Some(Tuple(out))
    }
    Record(fields) => {
      let out : Array[@component.RecordField] = []
      for f in fields {
        guard resolve_vt(f.ty) is Some(v) else { return None }
        out.push({ label: f.name, ty: v, })
      }
      Some(Record(out))
    }
    Variant(cases) => {
      let out : Array[@component.VariantCase] = []
      for c in cases {
        guard resolve_opt_vt(c.ty) is Some(ty) else { return None }
        out.push({ label: c.name, ty, refines: None, })
      }
      Some(Variant(out))
    }
    Option(t) => resolve_vt(t).map(v => Option(v))
    Result(ok, err) =>
      match (resolve_opt_vt(ok), resolve_opt_vt(err)) {
        (Some(ok_v), Some(err_v)) => Some(Result(ok_v, err_v))
        _ => None
      }
    List(t) => resolve_vt(t).map(v => List(v))
    FixedList(t, len) => resolve_vt(t).map(v => FixedList(v, len))
    MapType(k, v) =>
      match (resolve_vt(k), resolve_vt(v)) {
        (Some(kv), Some(vv)) => Some(MapType(kv, vv))
        _ => None
      }
    Future(payload) => resolve_opt_vt(payload).map(v => Future(v))
    Stream(payload) => resolve_opt_vt(payload).map(v => Stream(v))
    Flags(labels) => Some(Flags(labels))
    Enum(labels) => Some(Enum(labels))
    Own(rid) =>
      typeidx_of_typesig_prefer_named(
        Resource(rid),
        type_table,
        resource_ids,
        preferred_named_types,
      ).map(idx => Own(idx))
    Borrow(rid) =>
      typeidx_of_typesig_prefer_named(
        Resource(rid),
        type_table,
        resource_ids,
        preferred_named_types,
      ).map(idx => Borrow(idx))
    _ => None
  }
}

///|
fn typesig_contains(sig : TypeSig, hay : Array[TypeSig]) -> Bool {
  hay.any(s => s == sig)
}

///|
fn typesig_valid_in_interface(sig : TypeSig, named : Array[TypeSig]) -> Bool {
  match sig {
    Prim(_) | Other => true
    Resource(_) | Flags(_) | Enum(_) => typesig_contains(sig, named)
    Own(rid) | Borrow(rid) => typesig_contains(Resource(rid), named)
    Record(fields) =>
      typesig_contains(sig, named) &&
      fields.all(f => typesig_valid_in_interface(f.ty, named))
    Variant(cases) =>
      typesig_contains(sig, named) &&
      cases.all(c => {
        match c.ty {
          None => true
          Some(t) => typesig_valid_in_interface(t, named)
        }
      })
    Tuple(ts) => ts.all(t => typesig_valid_in_interface(t, named))
    Option(t) | List(t) | FixedList(t, _) =>
      typesig_valid_in_interface(t, named)
    Result(ok, err) =>
      (match ok {
        None => true
        Some(t) => typesig_valid_in_interface(t, named)
      }) &&
      (match err {
        None => true
        Some(t) => typesig_valid_in_interface(t, named)
      })
    MapType(k, v) =>
      typesig_valid_in_interface(k, named) &&
      typesig_valid_in_interface(v, named)
    Future(payload) | Stream(payload) =>
      match payload {
        None => true
        Some(t) => typesig_valid_in_interface(t, named)
      }
  }
}

///|
fn funcsig_valid_in_interface(
  sig : FuncSigShape,
  named : Array[TypeSig],
) -> Bool {
  if !sig.params.all(p => typesig_valid_in_interface(p.ty, named)) {
    return false
  }
  match sig.result {
    None => true
    Some(r) => typesig_valid_in_interface(r, named)
  }
}

///|
fn resolve_typedef_with(
  td : @component.TypeDef,
  resolve : (@component.ValType) -> TypeSig,
) -> TypeSig {
  match td {
    DefValType(p) => Prim(p)
    Tuple(types) => Tuple(types.map(resolve))
    Record(fields) =>
      Record(fields.map(field => { name: field.label, ty: resolve(field.ty), }))
    Variant(cases) =>
      Variant(
        cases.map(case_ => { name: case_.label, ty: case_.ty.map(resolve), }),
      )
    Option(v) => Option(resolve(v))
    Result(ok, err) => Result(ok.map(resolve), err.map(resolve))
    List(v) => List(resolve(v))
    FixedList(v, len) => FixedList(resolve(v), len)
    MapType(k, v) => MapType(resolve(k), resolve(v))
    Future(v) => Future(v.map(resolve))
    Stream(v) => Stream(v.map(resolve))
    Flags(labels) => Flags(labels)
    Enum(labels) => Enum(labels)
    Own(idx) =>
      match resolve(TypeIdx(idx)) {
        Resource(rid) => Own(rid)
        _ => Other
      }
    Borrow(idx) =>
      match resolve(TypeIdx(idx)) {
        Resource(rid) => Borrow(rid)
        _ => Other
      }
    _ => Other
  }
}

///|
fn resolve_functype_with(
  ft : @component.FuncType,
  resolve : (@component.ValType) -> TypeSig,
) -> FuncSigShape {
  {
    is_async: ft.is_async,
    params: ft.params.map(p => { name: p.label, ty: resolve(p.ty), }),
    result: ft.result.map(resolve),
  }
}

///|
/// Resolves one structural signature in a flat `type_table` + `resource_ids`.
priv struct TypeSigResolver {
  global_types : Array[@component.TypeDef?]
  global_resource_ids : Array[Int32?]
  known_sigs : Map[Int32, TypeSig]?
  visiting : Map[Int32, Int32]
}

///|
fn TypeSigResolver::resolve(
  self : TypeSigResolver,
  ty : @component.ValType,
) -> TypeSig {
  match ty {
    Prim(p) => Prim(p)
    TypeIdx(idx) => {
      if self.known_sigs is Some(known) && known.get(idx) is Some(signature) {
        return signature
      }
      if idx < 0 || self.visiting.get(idx) is Some(_) {
        return Other
      }
      guard self.global_types.get(idx).bind(v => v) is Some(definition) else {
        return Other
      }
      self.visiting.set(idx, 1)
      let signature = if definition is ResourceType(_, _, _, _) {
        let rid = self.global_resource_ids.get(idx).bind(v => v)
        TypeSig::Resource(rid.unwrap_or(-1))
      } else {
        resolve_typedef_with(definition, v => self.resolve(v))
      }
      ignore(self.visiting.remove(idx))
      signature
    }
  }
}

///|
fn funcsig_of_functype(
  ft : @component.FuncType,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  known_sigs~ : Map[Int32, TypeSig] = Map([]),
) -> FuncSigShape {
  let resolver : TypeSigResolver = {
    global_types: type_table,
    global_resource_ids: resource_ids,
    known_sigs: Some(known_sigs),
    visiting: Map([]),
  }
  resolve_functype_with(ft, v => resolver.resolve(v))
}

///|
fn type_sig_of_typeidx(
  idx : Int32,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  known_sigs~ : Map[Int32, TypeSig] = Map([]),
) -> TypeSig {
  let resolver : TypeSigResolver = {
    global_types: type_table,
    global_resource_ids: resource_ids,
    known_sigs: Some(known_sigs),
    visiting: Map([]),
  }
  resolver.resolve(TypeIdx(idx))
}

///|
/// Cycle-free arena mapping lexical scope IDs to their resolved component-type
/// slots and core-type entries. Slots store integer scope IDs rather than
/// owning scope references so that dropping the validator leaves zero reference
/// cycles on reference-counted native backends.
priv struct SlotArena {
  scopes : Array[Array[ResolvedTypeSlot]]
  core_scopes : Array[Array[CoreTypeEntry?]]
}

///|
fn SlotArena::new() -> SlotArena {
  { scopes: [], core_scopes: [], }
}

///|
fn SlotArena::alloc_scope(self : SlotArena) -> Int32 {
  let id = self.scopes.length()
  self.scopes.push([])
  self.core_scopes.push([])
  id
}

///|
fn SlotArena::core_outers_for_frames(
  self : SlotArena,
  frame_ids : Array[Int32],
) -> Array[Array[CoreTypeEntry?]] {
  let out : Array[Array[CoreTypeEntry?]] = []
  for fid in frame_ids {
    if self.core_scopes.get(fid) is Some(scope) {
      out.push(scope)
    }
  }
  out
}

///|
fn SlotArena::scope_slots(
  self : SlotArena,
  scope_id : Int32,
) -> Array[ResolvedTypeSlot]? {
  self.scopes.get(scope_id)
}

///|
fn SlotArena::get_slot(
  self : SlotArena,
  scope_id : Int32,
  idx : Int32,
) -> ResolvedTypeSlot? {
  self.scopes.get(scope_id).bind(slots => slots.get(idx))
}

///|
priv struct ResolvedTypeSlot {
  td : @component.TypeDef?
  resource_id : Int32?
  known_sig : TypeSig?
  defining_scope_id : Int32
  defining_idx : Int32
  outer_frame_ids_for_children : Array[Int32]
  rid_subst : Map[Int32, Int32]
}

///|
priv struct SlotSigResolver {
  arena : SlotArena
  memo : Map[(Int32, Int32), TypeSig]
  visiting : Map[(Int32, Int32), Bool]
}

///|
fn SlotSigResolver::new(arena : SlotArena) -> SlotSigResolver {
  { arena, memo: Map([]), visiting: Map([]), }
}

///|
fn SlotSigResolver::resolve_slot(
  self : SlotSigResolver,
  slot : ResolvedTypeSlot,
) -> TypeSig {
  if slot.known_sig is Some(sig) {
    return type_sig_subst_resources(sig, slot.rid_subst)
  }
  let key = (slot.defining_scope_id, slot.defining_idx)
  let use_memo = slot.rid_subst.is_empty()
  if use_memo && self.memo.get(key) is Some(sig) {
    return sig
  }
  if self.visiting.get(key) is Some(true) {
    return Other
  }
  self.visiting.set(key, true)
  let raw_sig : TypeSig = match slot.td {
    Some(ResourceType(_, _, _, _)) => Resource(slot.resource_id.unwrap_or(-1))
    Some(td) =>
      resolve_typedef_with(td, v => {
        self.resolve_valtype(v, slot.defining_scope_id)
      })
    None => Other
  }
  ignore(self.visiting.remove(key))
  if use_memo {
    self.memo.set(key, raw_sig)
    raw_sig
  } else {
    type_sig_subst_resources(raw_sig, slot.rid_subst)
  }
}

///|
fn SlotSigResolver::resolve_valtype(
  self : SlotSigResolver,
  ty : @component.ValType,
  scope_id : Int32,
) -> TypeSig {
  match ty {
    Prim(p) => Prim(p)
    TypeIdx(idx) =>
      match self.arena.get_slot(scope_id, idx) {
        Some(slot) => self.resolve_slot(slot)
        None => Other
      }
  }
}

///|
fn SlotSigResolver::resolve_func_slot(
  self : SlotSigResolver,
  slot : ResolvedTypeSlot,
) -> FuncSigShape? {
  guard slot.td is Some(FuncType(ft)) else { return None }
  let raw = resolve_functype_with(ft, v => {
    self.resolve_valtype(v, slot.defining_scope_id)
  })
  Some(funcsig_subst_resources(raw, slot.rid_subst))
}

///|
fn lookup_slot_in_local_or_outer(
  idx : Int32,
  local_slots : Array[ResolvedTypeSlot],
  outer_frame_ids : Array[Int32],
  arena : SlotArena,
) -> ResolvedTypeSlot? {
  if idx >= 0 && idx < local_slots.length() {
    Some(local_slots[idx])
  } else {
    outer_frame_ids.get(0).bind(frame_id => arena.get_slot(frame_id, idx))
  }
}

///|
fn resolve_outer_slot_alias(
  count : Int32,
  idx : Int32,
  local_slots : Array[ResolvedTypeSlot],
  outer_frame_ids : Array[Int32],
  arena : SlotArena,
) -> ResolvedTypeSlot? {
  if count == 0 {
    local_slots.get(idx)
  } else if count >= 1 {
    outer_frame_ids
    .get(count - 1)
    .bind(frame_id => arena.get_slot(frame_id, idx))
  } else {
    None
  }
}

///|
fn resolve_decl_valtype(
  ty : @component.ValType,
  local_slots : Array[ResolvedTypeSlot],
  outer_frame_ids : Array[Int32],
  arena : SlotArena,
  resolver : SlotSigResolver,
) -> TypeSig {
  match ty {
    Prim(p) => Prim(p)
    TypeIdx(idx) =>
      match
        lookup_slot_in_local_or_outer(idx, local_slots, outer_frame_ids, arena) {
        Some(slot) => resolver.resolve_slot(slot)
        None => Other
      }
  }
}
