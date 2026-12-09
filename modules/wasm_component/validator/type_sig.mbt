///|
/// Structural value/function type signatures and cycle-free `SlotArena`
/// lexical type resolution.

///|
fn kebab_labels_eq(a : String, b : String) -> Bool {
  a == b || ascii_lower_key(a) == ascii_lower_key(b)
}

///|
fn kebab_label_arrays_eq(xs : Array[String], ys : Array[String]) -> Bool {
  if xs.length() != ys.length() {
    return false
  }
  for i in 0..<xs.length() {
    if !kebab_labels_eq(xs[i], ys[i]) {
      return false
    }
  }
  true
}

///|
priv struct ParamShape {
  name : String
  ty : TypeSig
}

///|
impl Eq for ParamShape with fn equal(self, other) {
  kebab_labels_eq(self.name, other.name) && self.ty == other.ty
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
/// Structural signature for component types and values. Nominal value types
/// (`Record`, `Variant`, `Flags`, `Enum`) also carry their defining identity
/// `def_id` for interface-visibility checks; structural `Eq` ignores `def_id`.
#derive(Debug)
priv enum TypeSig {
  Prim(@component.PrimValType)
  Tuple(Array[TypeSig])
  Record(def_id~ : Int32, Array[TypeFieldSig])
  Variant(def_id~ : Int32, Array[TypeCaseSig])
  Option(TypeSig)
  Result(TypeSig?, TypeSig?)
  List(TypeSig)
  FixedList(TypeSig, Int32)
  MapType(TypeSig, TypeSig)
  Future(TypeSig?)
  Stream(TypeSig?)
  Flags(def_id~ : Int32, Array[String])
  Enum(def_id~ : Int32, Array[String])
  Resource(Int32, def_id~ : Int32)
  Own(Int32, def_id~ : Int32)
  Borrow(Int32, def_id~ : Int32)
  Other
}

///|
impl Eq for TypeSig with fn equal(self, other) {
  match (self, other) {
    (Prim(a), Prim(b)) => a == b
    (Tuple(a), Tuple(b)) => a == b
    (Record(fa, def_id=_), Record(fb, def_id=_)) => fa == fb
    (Variant(ca, def_id=_), Variant(cb, def_id=_)) => ca == cb
    (Option(a), Option(b)) => a == b
    (Result(oa, ea), Result(ob, eb)) => oa == ob && ea == eb
    (List(a), List(b)) => a == b
    (FixedList(a, la), FixedList(b, lb)) => la == lb && a == b
    (MapType(ka, va), MapType(kb, vb)) => ka == kb && va == vb
    (Future(a), Future(b)) => a == b
    (Stream(a), Stream(b)) => a == b
    (Flags(a, def_id=_), Flags(b, def_id=_)) => kebab_label_arrays_eq(a, b)
    (Enum(a, def_id=_), Enum(b, def_id=_)) => kebab_label_arrays_eq(a, b)
    (Resource(a, def_id=_), Resource(b, def_id=_)) => a == b
    (Own(a, def_id=_), Own(b, def_id=_)) => a == b
    (Borrow(a, def_id=_), Borrow(b, def_id=_)) => a == b
    (Other, Other) => true
    _ => false
  }
}

///|
fn typesig_with_top_def_id(sig : TypeSig, def_id : Int32) -> TypeSig {
  match sig {
    Record(fields, def_id=_) => Record(def_id~, fields)
    Variant(cases, def_id=_) => Variant(def_id~, cases)
    Flags(labels, def_id=_) => Flags(def_id~, labels)
    Enum(labels, def_id=_) => Enum(def_id~, labels)
    Resource(rid, def_id=_) => Resource(rid, def_id~)
    _ => sig
  }
}

///|
fn typesig_same_defined_type(a : TypeSig, b : TypeSig) -> Bool {
  match (a, b) {
    (Prim(x), Prim(y)) => x == y
    (Tuple(xs), Tuple(ys)) =>
      xs.length() == ys.length() &&
      ({
        let mut ok = true
        for i in 0..<xs.length() {
          if !typesig_same_defined_type(xs[i], ys[i]) {
            ok = false
            break
          }
        }
        ok
      })
    (Record(fa, def_id=da), Record(fb, def_id=db)) =>
      da == db &&
      fa.length() == fb.length() &&
      ({
        let mut ok = true
        for i in 0..<fa.length() {
          if !kebab_labels_eq(fa[i].name, fb[i].name) ||
            !typesig_same_defined_type(fa[i].ty, fb[i].ty) {
            ok = false
            break
          }
        }
        ok
      })
    (Variant(ca, def_id=da), Variant(cb, def_id=db)) =>
      da == db &&
      ca.length() == cb.length() &&
      ({
        let mut ok = true
        for i in 0..<ca.length() {
          let payload_same = match (ca[i].ty, cb[i].ty) {
            (None, None) => true
            (Some(ta), Some(tb)) => typesig_same_defined_type(ta, tb)
            _ => false
          }
          if !kebab_labels_eq(ca[i].name, cb[i].name) || !payload_same {
            ok = false
            break
          }
        }
        ok
      })
    (Option(x), Option(y)) | (List(x), List(y)) =>
      typesig_same_defined_type(x, y)
    (FixedList(x, lx), FixedList(y, ly)) =>
      lx == ly && typesig_same_defined_type(x, y)
    (Result(oa, ea), Result(ob, eb)) =>
      (match (oa, ob) {
        (None, None) => true
        (Some(x), Some(y)) => typesig_same_defined_type(x, y)
        _ => false
      }) &&
      (match (ea, eb) {
        (None, None) => true
        (Some(x), Some(y)) => typesig_same_defined_type(x, y)
        _ => false
      })
    (MapType(ka, va), MapType(kb, vb)) =>
      typesig_same_defined_type(ka, kb) && typesig_same_defined_type(va, vb)
    (Future(oa), Future(ob)) | (Stream(oa), Stream(ob)) =>
      match (oa, ob) {
        (None, None) => true
        (Some(x), Some(y)) => typesig_same_defined_type(x, y)
        _ => false
      }
    (Flags(la, def_id=da), Flags(lb, def_id=db)) =>
      da == db && kebab_label_arrays_eq(la, lb)
    (Enum(la, def_id=da), Enum(lb, def_id=db)) =>
      da == db && kebab_label_arrays_eq(la, lb)
    (Resource(ra, def_id=da), Resource(rb, def_id=db)) =>
      ra == rb && (da == 0 || db == 0 || da == db)
    (Own(ra, def_id=da), Own(rb, def_id=db)) =>
      ra == rb && (da == 0 || db == 0 || da == db)
    (Borrow(ra, def_id=da), Borrow(rb, def_id=db)) =>
      ra == rb && (da == 0 || db == 0 || da == db)
    (Other, Other) => true
    _ => false
  }
}

///|
#derive(Debug)
priv struct TypeFieldSig {
  name : String
  ty : TypeSig
}

///|
impl Eq for TypeFieldSig with fn equal(self, other) {
  kebab_labels_eq(self.name, other.name) && self.ty == other.ty
}

///|
#derive(Debug)
priv struct TypeCaseSig {
  name : String
  ty : TypeSig?
}

///|
impl Eq for TypeCaseSig with fn equal(self, other) {
  kebab_labels_eq(self.name, other.name) && self.ty == other.ty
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
    if typesig_same_defined_type(
        type_sig_of_typeidx(i, type_table, resource_ids),
        sig,
      ) {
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
        typesig_same_defined_type(
          type_sig_of_typeidx(idx, type_table, resource_ids),
          sig,
        ) {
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
    Record(fields, def_id=_) => {
      let out : Array[@component.RecordField] = []
      for f in fields {
        guard resolve_vt(f.ty) is Some(v) else { return None }
        out.push({ label: f.name, ty: v, })
      }
      Some(Record(out))
    }
    Variant(cases, def_id=_) => {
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
    Flags(labels, def_id=_) => Some(Flags(labels))
    Enum(labels, def_id=_) => Some(Enum(labels))
    Own(rid, def_id~) =>
      typeidx_of_typesig_prefer_named(
        Resource(rid, def_id~),
        type_table,
        resource_ids,
        preferred_named_types,
      ).map(idx => Own(idx))
    Borrow(rid, def_id~) =>
      typeidx_of_typesig_prefer_named(
        Resource(rid, def_id~),
        type_table,
        resource_ids,
        preferred_named_types,
      ).map(idx => Borrow(idx))
    _ => None
  }
}

///|
fn typesig_named_in_interface(sig : TypeSig, hay : Array[TypeSig]) -> Bool {
  hay.any(s => typesig_same_defined_type(sig, s))
}

///|
fn typesig_valid_in_interface(sig : TypeSig, named : Array[TypeSig]) -> Bool {
  match sig {
    Prim(_) | Other => true
    Resource(_, def_id=_) | Flags(_, def_id=_) | Enum(_, def_id=_) =>
      typesig_named_in_interface(sig, named)
    Own(rid, def_id~) | Borrow(rid, def_id~) =>
      typesig_named_in_interface(Resource(rid, def_id~), named)
    Record(fields, def_id=_) =>
      typesig_named_in_interface(sig, named) &&
      fields.all(f => typesig_valid_in_interface(f.ty, named))
    Variant(cases, def_id=_) =>
      typesig_named_in_interface(sig, named) &&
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
  def_id : Int32,
  resolve : (@component.ValType) -> TypeSig,
) -> TypeSig {
  match td {
    DefValType(p) => Prim(p)
    Tuple(types) => Tuple(types.map(resolve))
    Record(fields) =>
      Record(
        def_id~,
        fields.map(field => { name: field.label, ty: resolve(field.ty), }),
      )
    Variant(cases) =>
      Variant(
        def_id~,
        cases.map(case_ => { name: case_.label, ty: case_.ty.map(resolve), }),
      )
    Option(v) => Option(resolve(v))
    Result(ok, err) => Result(ok.map(resolve), err.map(resolve))
    List(v) => List(resolve(v))
    FixedList(v, len) => FixedList(resolve(v), len)
    MapType(k, v) => MapType(resolve(k), resolve(v))
    Future(v) => Future(v.map(resolve))
    Stream(v) => Stream(v.map(resolve))
    Flags(labels) => Flags(def_id~, labels)
    Enum(labels) => Enum(def_id~, labels)
    Own(idx) =>
      match resolve(TypeIdx(idx)) {
        Resource(rid, def_id~) => Own(rid, def_id~)
        _ => Other
      }
    Borrow(idx) =>
      match resolve(TypeIdx(idx)) {
        Resource(rid, def_id~) => Borrow(rid, def_id~)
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
        TypeSig::Resource(rid.unwrap_or(-1), def_id=-(idx + 1))
      } else {
        resolve_typedef_with(definition, -(idx + 1), v => self.resolve(v))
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
  decl_def_ids : Map[(Int32, Int32), Int32]
}

///|
fn SlotArena::new() -> SlotArena {
  { scopes: [], core_scopes: [], decl_def_ids: Map([]), }
}

///|
fn SlotArena::intern_decl_def_id(
  self : SlotArena,
  owner_def_id : Int32,
  ordinal : Int32,
  alloc_id : () -> Int32,
) -> Int32 {
  let key = (owner_def_id, ordinal)
  match self.decl_def_ids.get(key) {
    Some(existing) => existing
    None => {
      let id = alloc_id()
      self.decl_def_ids.set(key, id)
      id
    }
  }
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
  def_id : Int32
  known_sig : TypeSig?
  defining_scope_id : Int32
  defining_idx : Int32
  outer_frame_ids_for_children : Array[Int32]
  rid_subst : Map[Int32, Int32]
}

///|
/// Rebinds top-level nominal value-type identity (`Record`, `Variant`, `Flags`,
/// `Enum`) for equality-imported or exported type aliases while preserving the
/// declaration-owner identity of `InstanceType` and `ComponentType` containers.
fn slot_with_def_id(
  slot : ResolvedTypeSlot,
  def_id : Int32,
) -> ResolvedTypeSlot {
  match slot.td {
    Some(Record(_) | Variant(_) | Flags(_) | Enum(_) | ResourceType(_, _, _, _))
    | None =>
      {
        ..slot,
        def_id,
        known_sig: slot.known_sig.map(sig => {
          typesig_with_top_def_id(sig, def_id)
        }),
      }
    _ => slot
  }
}

///|
priv struct SlotSigResolver {
  arena : SlotArena
  memo : Map[(Int32, Int32, Int32), TypeSig]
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
  let visit_key = (slot.defining_scope_id, slot.defining_idx)
  let memo_key = (slot.defining_scope_id, slot.defining_idx, slot.def_id)
  let use_memo = slot.rid_subst.is_empty()
  if use_memo && self.memo.get(memo_key) is Some(sig) {
    return sig
  }
  if self.visiting.get(visit_key) is Some(true) {
    return Other
  }
  self.visiting.set(visit_key, true)
  let raw_sig : TypeSig = match slot.td {
    Some(ResourceType(_, _, _, _)) =>
      Resource(slot.resource_id.unwrap_or(-1), def_id=slot.def_id)
    Some(td) =>
      resolve_typedef_with(td, slot.def_id, v => {
        self.resolve_valtype(v, slot.defining_scope_id)
      })
    None => Other
  }
  ignore(self.visiting.remove(visit_key))
  if use_memo {
    self.memo.set(memo_key, raw_sig)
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
fn typesig_contains_borrow(sig : TypeSig) -> Bool {
  match sig {
    Borrow(_, def_id=_) => true
    Tuple(xs) => xs.any(typesig_contains_borrow)
    Record(fields, def_id=_) => fields.any(f => typesig_contains_borrow(f.ty))
    Variant(cases, def_id=_) =>
      cases.any(c => c.ty is Some(t) && typesig_contains_borrow(t))
    Option(v) | List(v) | FixedList(v, _) => typesig_contains_borrow(v)
    MapType(k, v) => typesig_contains_borrow(k) || typesig_contains_borrow(v)
    Result(ok, err) =>
      (ok is Some(v) && typesig_contains_borrow(v)) ||
      (err is Some(e) && typesig_contains_borrow(e))
    Future(Some(v)) | Stream(Some(v)) => typesig_contains_borrow(v)
    _ => false
  }
}

///|
fn typesig_collect_resource_ids(sig : TypeSig, out : Map[Int32, Bool]) -> Unit {
  match sig {
    Resource(rid, def_id=_) | Own(rid, def_id=_) | Borrow(rid, def_id=_) =>
      out.set(rid, true)
    Tuple(xs) =>
      for x in xs {
        typesig_collect_resource_ids(x, out)
      }
    Record(fields, def_id=_) =>
      for f in fields {
        typesig_collect_resource_ids(f.ty, out)
      }
    Variant(cases, def_id=_) =>
      for c in cases {
        if c.ty is Some(t) {
          typesig_collect_resource_ids(t, out)
        }
      }
    Option(v) | List(v) | FixedList(v, _) =>
      typesig_collect_resource_ids(v, out)
    MapType(k, v) => {
      typesig_collect_resource_ids(k, out)
      typesig_collect_resource_ids(v, out)
    }
    Result(ok, err) => {
      if ok is Some(v) {
        typesig_collect_resource_ids(v, out)
      }
      if err is Some(e) {
        typesig_collect_resource_ids(e, out)
      }
    }
    Future(Some(v)) | Stream(Some(v)) => typesig_collect_resource_ids(v, out)
    _ => ()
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
