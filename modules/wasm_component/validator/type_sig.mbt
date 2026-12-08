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
/// Structural signature for type imports (used to validate instantiation args).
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
  if preferred_named_types is Some(named_types) {
    for (idx, _marker) in named_types.iter() {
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
      match
        typeidx_of_typesig_prefer_named(
          sig, type_table, resource_ids, preferred_named_types,
        ) {
        Some(idx) => Some(TypeIdx(idx))
        None => None
      }
  }
}

///|
fn typedef_of_typesig(
  sig : TypeSig,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  preferred_named_types : Map[Int32, Int32]?,
) -> @component.TypeDef? {
  match sig {
    Prim(p) => Some(DefValType(p))
    Tuple(ts) => {
      let out : Array[@component.ValType] = []
      for t in ts {
        match
          valtype_of_typesig(t, type_table, resource_ids, preferred_named_types) {
          Some(v) => out.push(v)
          None => return None
        }
      }
      Some(Tuple(out))
    }
    Record(fields) => {
      let out : Array[@component.RecordField] = []
      for f in fields {
        match
          valtype_of_typesig(
            f.ty,
            type_table,
            resource_ids,
            preferred_named_types,
          ) {
          Some(v) => out.push({ label: f.name, ty: v, })
          None => return None
        }
      }
      Some(Record(out))
    }
    Variant(cases) => {
      let out : Array[@component.VariantCase] = []
      for c in cases {
        let ty = match c.ty {
          None => None
          Some(t) =>
            match
              valtype_of_typesig(
                t, type_table, resource_ids, preferred_named_types,
              ) {
              Some(v) => Some(v)
              None => return None
            }
        }
        out.push({ label: c.name, ty, refines: None, })
      }
      Some(Variant(out))
    }
    Option(t) =>
      match
        valtype_of_typesig(t, type_table, resource_ids, preferred_named_types) {
        Some(v) => Some(Option(v))
        None => None
      }
    Result(ok, err) => {
      let ok_v = match ok {
        None => None
        Some(t) =>
          match
            valtype_of_typesig(
              t, type_table, resource_ids, preferred_named_types,
            ) {
            Some(v) => Some(v)
            None => return None
          }
      }
      let err_v = match err {
        None => None
        Some(t) =>
          match
            valtype_of_typesig(
              t, type_table, resource_ids, preferred_named_types,
            ) {
            Some(v) => Some(v)
            None => return None
          }
      }
      Some(Result(ok_v, err_v))
    }
    List(t) =>
      match
        valtype_of_typesig(t, type_table, resource_ids, preferred_named_types) {
        Some(v) => Some(List(v))
        None => None
      }
    FixedList(t, len) =>
      match
        valtype_of_typesig(t, type_table, resource_ids, preferred_named_types) {
        Some(v) => Some(FixedList(v, len))
        None => None
      }
    MapType(k, v) =>
      match
        (
          valtype_of_typesig(k, type_table, resource_ids, preferred_named_types),
          valtype_of_typesig(v, type_table, resource_ids, preferred_named_types),
        ) {
        (Some(kv), Some(vv)) => Some(MapType(kv, vv))
        _ => None
      }
    Future(payload) =>
      match payload {
        None => Some(Future(None))
        Some(t) =>
          valtype_of_typesig(t, type_table, resource_ids, preferred_named_types).map(v => {
              Future(Some(v))
            },
          )
      }
    Stream(payload) =>
      match payload {
        None => Some(Stream(None))
        Some(t) =>
          valtype_of_typesig(t, type_table, resource_ids, preferred_named_types).map(v => {
              Stream(Some(v))
            },
          )
      }
    Flags(labels) => Some(Flags(labels))
    Enum(labels) => Some(Enum(labels))
    Own(rid) =>
      match
        typeidx_of_typesig_prefer_named(
          Resource(rid),
          type_table,
          resource_ids,
          preferred_named_types,
        ) {
        Some(idx) => Some(Own(idx))
        None => None
      }
    Borrow(rid) =>
      match
        typeidx_of_typesig_prefer_named(
          Resource(rid),
          type_table,
          resource_ids,
          preferred_named_types,
        ) {
        Some(idx) => Some(Borrow(idx))
        None => None
      }
    _ => None
  }
}

///|
fn typesig_contains(sig : TypeSig, hay : Array[TypeSig]) -> Bool {
  for s in hay {
    if s == sig {
      return true
    }
  }
  false
}

///|
fn typesig_valid_in_interface(sig : TypeSig, named : Array[TypeSig]) -> Bool {
  match sig {
    Prim(_) | Other => true
    Resource(_) | Flags(_) | Enum(_) => typesig_contains(sig, named)
    Own(rid) | Borrow(rid) => typesig_contains(Resource(rid), named)
    Record(fields) =>
      if !typesig_contains(sig, named) {
        false
      } else {
        for f in fields {
          if !typesig_valid_in_interface(f.ty, named) {
            return false
          }
        }
        true
      }
    Variant(cases) =>
      if !typesig_contains(sig, named) {
        false
      } else {
        for c in cases {
          match c.ty {
            None => ()
            Some(t) => if !typesig_valid_in_interface(t, named) { return false }
          }
        }
        true
      }
    Tuple(ts) => {
      for t in ts {
        if !typesig_valid_in_interface(t, named) {
          return false
        }
      }
      true
    }
    Option(t) => typesig_valid_in_interface(t, named)
    Result(ok, err) => {
      match ok {
        None => ()
        Some(t) => if !typesig_valid_in_interface(t, named) { return false }
      }
      match err {
        None => ()
        Some(t) => if !typesig_valid_in_interface(t, named) { return false }
      }
      true
    }
    List(t) | FixedList(t, _) => typesig_valid_in_interface(t, named)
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
  for p in sig.params {
    if !typesig_valid_in_interface(p.ty, named) {
      return false
    }
  }
  match sig.result {
    None => true
    Some(r) => typesig_valid_in_interface(r, named)
  }
}

///|
/// Resolves one structural signature in its index space. Nested component
/// declarations shadow enclosing definitions at the same index.
priv struct TypeSigResolver {
  locals : (Array[@component.TypeDef], Array[Int32?])?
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
      let definition = match self.locals {
        Some((types, _)) if idx < types.length() => Some(types[idx])
        _ => self.global_types.get(idx).bind(value => value)
      }
      guard definition is Some(definition) else { return Other }
      self.visiting.set(idx, 1)
      let signature = if definition is ResourceType(_, _, _, _) {
        let resource_id = match self.locals {
          Some((_, ids)) if idx < ids.length() => ids[idx]
          _ => self.global_resource_ids.get(idx).bind(value => value)
        }
        TypeSig::Resource(resource_id.unwrap_or(-1))
      } else {
        self.resolve_definition(definition)
      }
      ignore(self.visiting.remove(idx))
      signature
    }
  }
}

///|
fn TypeSigResolver::resolve_definition(
  self : TypeSigResolver,
  td : @component.TypeDef,
) -> TypeSig {
  match td {
    DefValType(p) => Prim(p)
    Tuple(types) => Tuple(types.map(ty => self.resolve(ty)))
    Record(fields) =>
      Record(
        fields.map(field => { name: field.label, ty: self.resolve(field.ty), }),
      )
    Variant(cases) =>
      Variant(
        cases.map(case_ => {
          name: case_.label,
          ty: case_.ty.map(ty => self.resolve(ty)),
        }),
      )
    Option(v) => Option(self.resolve(v))
    Result(ok, err) =>
      Result(ok.map(ty => self.resolve(ty)), err.map(ty => self.resolve(ty)))
    List(v) => List(self.resolve(v))
    FixedList(v, len) => FixedList(self.resolve(v), len)
    MapType(k, v) => MapType(self.resolve(k), self.resolve(v))
    Future(v) => Future(v.map(ty => self.resolve(ty)))
    Stream(v) => Stream(v.map(ty => self.resolve(ty)))
    Flags(labels) => Flags(labels)
    Enum(labels) => Enum(labels)
    Own(idx) => {
      let resource = self.resolve(TypeIdx(idx))
      match resource {
        Resource(rid) => Own(rid)
        _ => Other
      }
    }
    Borrow(idx) => {
      let resource = self.resolve(TypeIdx(idx))
      match resource {
        Resource(rid) => Borrow(rid)
        _ => Other
      }
    }
    _ => Other
  }
}

///|
fn TypeSigResolver::resolve_function(
  self : TypeSigResolver,
  ft : @component.FuncType,
) -> FuncSigShape {
  let params : Array[ParamShape] = []
  for p in ft.params {
    params.push({ name: p.label, ty: self.resolve(p.ty), })
  }
  {
    is_async: ft.is_async,
    params,
    result: ft.result.map(ty => self.resolve(ty)),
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
    locals: None,
    global_types: type_table,
    global_resource_ids: resource_ids,
    known_sigs: Some(known_sigs),
    visiting: Map([]),
  }
  resolver.resolve_function(ft)
}

///|
/// Cycle-free arena mapping lexical scope IDs to their resolved type slots.
/// Slots store integer scope IDs rather than owning scope references so that
/// dropping the validator leaves zero reference cycles on reference-counted
/// native backends.
priv struct SlotArena {
  scopes : Array[Array[ResolvedTypeSlot]]
}

///|
fn SlotArena::new() -> SlotArena {
  { scopes: [], }
}

///|
fn SlotArena::alloc_scope(self : SlotArena) -> Int32 {
  let id = self.scopes.length()
  self.scopes.push([])
  id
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
}

///|
priv struct ExtractedInstanceDecls {
  exported_types : Map[String, ExportedTypeInfo]?
  type_sigs : Map[String, TypeSig]?
  resource_exports : Map[String, Int32]?
  func_sigs : Map[String, FuncSigShape]?
  value_sigs : Map[String, TypeSig]?
  value_eq_ids : Map[String, Int32]?
  exported_components : Map[String, ComponentIndexEntry]?
  exported_core_modules : Map[String, CoreModuleIndexEntry]?
  nested_type_sigs : Map[String, Map[String, TypeSig]]?
  nested_func_sigs : Map[String, Map[String, FuncSigShape]]?
  nested_instances : Map[String, InstanceIndexEntry]?
  exported_slots : Map[String, ResolvedTypeSlot]
}

///|
fn ExtractedInstanceDecls::empty() -> ExtractedInstanceDecls {
  {
    exported_types: None,
    type_sigs: None,
    resource_exports: None,
    func_sigs: None,
    value_sigs: None,
    value_eq_ids: None,
    exported_components: None,
    exported_core_modules: None,
    nested_type_sigs: None,
    nested_func_sigs: None,
    nested_instances: None,
    exported_slots: Map([]),
  }
}

///|
fn build_component_slot_frames(
  arena : SlotArena,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  type_outers : Array[Array[@component.TypeDef?]],
  resource_id_outers : Array[Array[Int32?]],
) -> Array[Int32] {
  let scopes : Array[(Array[@component.TypeDef?], Array[Int32?])] = [
    (type_table, resource_ids),
  ]
  for i in 0..<type_outers.length() {
    let rids = resource_id_outers.get(i).unwrap_or([])
    scopes.push((type_outers[i], rids))
  }
  let mut frame_ids : Array[Int32] = []
  let mut s = scopes.length()
  while s > 0 {
    s -= 1
    let (types, rids) = scopes[s]
    let scope_id = arena.alloc_scope()
    let slots = arena.scopes[scope_id]
    let next_frame_ids : Array[Int32] = [scope_id, ..frame_ids]
    for idx in 0..<types.length() {
      let rid = rids.get(idx).bind(v => v)
      slots.push({
        td: types[idx],
        resource_id: rid,
        known_sig: None,
        defining_scope_id: scope_id,
        defining_idx: idx,
        outer_frame_ids_for_children: next_frame_ids,
      })
    }
    frame_ids = next_frame_ids
  }
  frame_ids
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
    return sig
  }
  let key = (slot.defining_scope_id, slot.defining_idx)
  if self.memo.get(key) is Some(sig) {
    return sig
  }
  if self.visiting.get(key) is Some(true) {
    return Other
  }
  self.visiting.set(key, true)
  let sig : TypeSig = match slot.td {
    Some(ResourceType(_, _, _, _)) => Resource(slot.resource_id.unwrap_or(-1))
    Some(td) => self.resolve_typedef(td, slot.defining_scope_id)
    None => Other
  }
  ignore(self.visiting.remove(key))
  self.memo.set(key, sig)
  sig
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
fn SlotSigResolver::resolve_typedef(
  self : SlotSigResolver,
  td : @component.TypeDef,
  scope_id : Int32,
) -> TypeSig {
  match td {
    DefValType(p) => Prim(p)
    Tuple(types) => Tuple(types.map(ty => self.resolve_valtype(ty, scope_id)))
    Record(fields) =>
      Record(
        fields.map(field => {
          name: field.label,
          ty: self.resolve_valtype(field.ty, scope_id),
        }),
      )
    Variant(cases) =>
      Variant(
        cases.map(case_ => {
          name: case_.label,
          ty: case_.ty.map(ty => self.resolve_valtype(ty, scope_id)),
        }),
      )
    Option(v) => Option(self.resolve_valtype(v, scope_id))
    Result(ok, err) =>
      Result(
        ok.map(ty => self.resolve_valtype(ty, scope_id)),
        err.map(ty => self.resolve_valtype(ty, scope_id)),
      )
    List(v) => List(self.resolve_valtype(v, scope_id))
    FixedList(v, len) => FixedList(self.resolve_valtype(v, scope_id), len)
    MapType(k, v) =>
      MapType(
        self.resolve_valtype(k, scope_id),
        self.resolve_valtype(v, scope_id),
      )
    Future(v) => Future(v.map(ty => self.resolve_valtype(ty, scope_id)))
    Stream(v) => Stream(v.map(ty => self.resolve_valtype(ty, scope_id)))
    Flags(labels) => Flags(labels)
    Enum(labels) => Enum(labels)
    Own(idx) =>
      match self.resolve_valtype(TypeIdx(idx), scope_id) {
        Resource(rid) => Own(rid)
        _ => Other
      }
    Borrow(idx) =>
      match self.resolve_valtype(TypeIdx(idx), scope_id) {
        Resource(rid) => Borrow(rid)
        _ => Other
      }
    _ => Other
  }
}

///|
fn SlotSigResolver::resolve_func_slot(
  self : SlotSigResolver,
  slot : ResolvedTypeSlot,
) -> FuncSigShape? {
  guard slot.td is Some(FuncType(ft)) else { return None }
  let params : Array[ParamShape] = []
  for p in ft.params {
    params.push({
      name: p.label,
      ty: self.resolve_valtype(p.ty, slot.defining_scope_id),
    })
  }
  Some({
    is_async: ft.is_async,
    params,
    result: ft.result.map(ty => self.resolve_valtype(ty, slot.defining_scope_id)),
  })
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

///|
fn outer_types_of_frame_ids(
  arena : SlotArena,
  frame_ids : Array[Int32],
) -> Array[Array[@component.TypeDef?]] {
  frame_ids.map(frame_id => {
    match arena.scope_slots(frame_id) {
      Some(slots) => slots.map(s => s.td)
      None => []
    }
  })
}

///|
fn extract_instancetype_decls(
  decls : Array[@component.InstanceDecl],
  outer_frame_ids : Array[Int32],
  arena : SlotArena,
  alloc_rid : () -> Int32,
  alloc_val_eq_id : () -> Int32,
  resolver : SlotSigResolver,
  type_table_for_sigs : Array[@component.TypeDef?],
  type_outers_for_sigs : Array[Array[@component.TypeDef?]],
  global_resource_ids~ : Array[Int32?] = [],
  core_type_outers~ : Array[Array[CoreModuleTypeSignature?]] = [],
) -> ExtractedInstanceDecls {
  let local_scope_id = arena.alloc_scope()
  let local_slots = arena.scopes[local_scope_id]
  let child_outer_frame_ids : Array[Int32] = [local_scope_id, ..outer_frame_ids]
  let local_core_types : Array[CoreModuleTypeSignature?] = []
  let local_instances : Array[ExtractedInstanceDecls] = []
  let local_values : Array[TypeSig] = []
  let local_value_eqs : Array[Int32] = []
  let out : Map[String, ExportedTypeInfo] = Map([])
  let type_sigs : Map[String, TypeSig] = Map([])
  let res : Map[String, Int32] = Map([])
  let fns : Map[String, FuncSigShape] = Map([])
  let vals : Map[String, TypeSig] = Map([])
  let val_eqs : Map[String, Int32] = Map([])
  let comps : Map[String, ComponentIndexEntry] = Map([])
  let core_mods : Map[String, CoreModuleIndexEntry] = Map([])
  let nested_type_sigs : Map[String, Map[String, TypeSig]] = Map([])
  let nested_func_sigs : Map[String, Map[String, FuncSigShape]] = Map([])
  let nested_instances : Map[String, InstanceIndexEntry] = Map([])
  let exported_slots : Map[String, ResolvedTypeSlot] = Map([])
  let mut any_types = false
  let mut any_fns = false
  let mut any_vals = false
  let mut any_comps = false
  let mut any_core_mods = false
  let mut any_nested_types = false
  let mut any_nested_fns = false
  let mut any_nested_insts = false

  fn lookup_core_type(idx : Int32) -> CoreModuleTypeSignature? {
    if idx >= 0 && idx < local_core_types.length() {
      local_core_types[idx]
    } else {
      core_type_outers.get(0).bind(scope => scope.get(idx)).bind(v => v)
    }
  }

  fn push_placeholder() -> ResolvedTypeSlot {
    let slot : ResolvedTypeSlot = {
      td: None,
      resource_id: None,
      known_sig: None,
      defining_scope_id: local_scope_id,
      defining_idx: local_slots.length(),
      outer_frame_ids_for_children: child_outer_frame_ids,
    }
    local_slots.push(slot)
    slot
  }

  for d in decls {
    match d {
      CoreType(bytes) => {
        let parsed = try
          parse_single_component_core_type(
            bytes,
            -1,
            local_core_types.length(),
            [],
            SignaturesOnly,
            allow_prefixed=false,
          )
        catch {
          _ => None
        } noraise {
          v => v
        }
        local_core_types.push(parsed)
      }
      Type(t) => {
        let rid = if t is ResourceType(_, _, _, _) {
          Some(alloc_rid())
        } else {
          None
        }
        local_slots.push({
          td: Some(t),
          resource_id: rid,
          known_sig: None,
          defining_scope_id: local_scope_id,
          defining_idx: local_slots.length(),
          outer_frame_ids_for_children: child_outer_frame_ids,
        })
      }
      AliasOuter(kind, count, idx) =>
        if kind == 0x03 {
          match
            resolve_outer_slot_alias(
              count, idx, local_slots, outer_frame_ids, arena,
            ) {
            Some(slot) => local_slots.push(slot)
            None => ignore(push_placeholder())
          }
        } else if kind == 0x110 {
          let aliased = if count == 0 {
            local_core_types.get(idx).bind(v => v)
          } else if count >= 1 {
            core_type_outers
            .get(count - 1)
            .bind(scope => scope.get(idx))
            .bind(v => v)
          } else {
            None
          }
          local_core_types.push(aliased)
        }
      AliasInstanceExport(kind, inst_idx, export_name) =>
        if kind == 0x03 {
          match
            local_instances
            .get(inst_idx)
            .bind(inst => inst.exported_slots.get(export_name)) {
            Some(slot) => local_slots.push(slot)
            None => ignore(push_placeholder())
          }
        } else if kind == 0x02 {
          let val_sig = local_instances
            .get(inst_idx)
            .bind(inst => inst.value_sigs)
            .bind(m => m.get(export_name))
            .unwrap_or(Other)
          let eq_id = local_instances
            .get(inst_idx)
            .bind(inst => inst.value_eq_ids)
            .bind(m => m.get(export_name))
            .unwrap_or_else(alloc_val_eq_id)
          local_values.push(val_sig)
          local_value_eqs.push(eq_id)
        } else if kind == 0x05 {
          let nested_inst = local_instances
            .get(inst_idx)
            .bind(inst => inst.nested_instances)
            .bind(m => m.get(export_name))
          let sub_extracted : ExtractedInstanceDecls = match nested_inst {
            Some(entry) =>
              {
                exported_types: entry.exported_types,
                type_sigs: entry.type_signatures,
                resource_exports: None,
                func_sigs: entry.function_signatures,
                value_sigs: entry.value_signatures,
                value_eq_ids: entry.value_eq_ids,
                exported_components: entry.exported_components,
                exported_core_modules: entry.exported_core_modules,
                nested_type_sigs: entry.nested_type_signatures,
                nested_func_sigs: entry.nested_function_signatures,
                nested_instances: entry.nested_instances,
                exported_slots: Map([]),
              }
            None => ExtractedInstanceDecls::empty()
          }
          local_instances.push(sub_extracted)
        }
      Export(name, _, Type(SubResource)) => {
        let rid = alloc_rid()
        let td : @component.TypeDef = ResourceType(-1, 0x7f, None, HostDefined)
        let slot : ResolvedTypeSlot = {
          td: Some(td),
          resource_id: Some(rid),
          known_sig: None,
          defining_scope_id: local_scope_id,
          defining_idx: local_slots.length(),
          outer_frame_ids_for_children: child_outer_frame_ids,
        }
        local_slots.push(slot)
        out.set(name, Resource(rid))
        type_sigs.set(name, Resource(rid))
        res.set(name, rid)
        exported_slots.set(name, slot)
        any_types = true
      }
      Export(name, _, Type(Eq(idx))) => {
        let slot = match local_slots.get(idx) {
          Some(src) => {
            local_slots.push(src)
            src
          }
          None => push_placeholder()
        }
        let sig = resolver.resolve_slot(slot)
        out.set(name, Opaque)
        type_sigs.set(name, sig)
        exported_slots.set(name, slot)
        any_types = true
      }
      Export(name, _, FuncType(ft_idx)) =>
        if lookup_slot_in_local_or_outer(
            ft_idx, local_slots, outer_frame_ids, arena,
          ).bind(s => resolver.resolve_func_slot(s))
          is Some(sig) {
          fns.set(name, sig)
          any_fns = true
        }
      Export(name, _, Value(Type(vt))) => {
        let sig = resolve_decl_valtype(
          vt, local_slots, outer_frame_ids, arena, resolver,
        )
        let eq_id = alloc_val_eq_id()
        local_values.push(sig)
        local_value_eqs.push(eq_id)
        vals.set(name, sig)
        val_eqs.set(name, eq_id)
        any_vals = true
      }
      Export(name, _, Value(Eq(val_idx))) => {
        let sig = local_values.get(val_idx).unwrap_or(Other)
        let eq_id = local_value_eqs.get(val_idx).unwrap_or_else(alloc_val_eq_id)
        local_values.push(sig)
        local_value_eqs.push(eq_id)
        vals.set(name, sig)
        val_eqs.set(name, eq_id)
        any_vals = true
      }
      Export(name, _, ComponentType(comp_tyidx)) =>
        if lookup_slot_in_local_or_outer(
            comp_tyidx, local_slots, outer_frame_ids, arena,
          )
          is Some(slot) &&
          slot.td is Some(ComponentType(sub_decls)) {
          let child_core_outers = [local_core_types, ..core_type_outers]
          comps.set(
            name,
            component_entry_of_decls_no_error(
              sub_decls,
              type_table_for_sigs,
              global_resource_ids,
              arena,
              slot.outer_frame_ids_for_children,
              child_core_outers,
              alloc_rid_opt=Some(alloc_rid),
            ),
          )
          any_comps = true
        }
      Export(name, _, CoreModuleType(core_tyidx)) =>
        if lookup_core_type(core_tyidx) is Some(mod_sig) {
          core_mods.set(name, {
            definition: None,
            export_kinds: Some(mod_sig.export_kinds),
            export_types: Some(mod_sig.export_types),
            import_types: Some(mod_sig.imports),
          })
          any_core_mods = true
        }
      Export(name, _, InstanceType(inst_tyidx)) => {
        let slot_opt = lookup_slot_in_local_or_outer(
          inst_tyidx, local_slots, outer_frame_ids, arena,
        )
        match slot_opt {
          Some(slot) if slot.td is Some(InstanceType(sub_decls)) => {
            let sub_sig_outers = outer_types_of_frame_ids(
              arena,
              slot.outer_frame_ids_for_children,
            )
            let sub_inst_sig = instancetype_sig_of_decls(
              sub_decls,
              type_table_for_sigs,
              Map([]),
              outer_types=sub_sig_outers,
            )
            let child_core_outers = [local_core_types, ..core_type_outers]
            let sub = extract_instancetype_decls(
              sub_decls,
              slot.outer_frame_ids_for_children,
              arena,
              alloc_rid,
              alloc_val_eq_id,
              resolver,
              type_table_for_sigs,
              type_outers_for_sigs,
              global_resource_ids~,
              core_type_outers=child_core_outers,
            )
            local_instances.push(sub)
            if sub.type_sigs is Some(ts) {
              nested_type_sigs.set(name, ts)
              any_nested_types = true
            }
            if sub.func_sigs is Some(fs) {
              nested_func_sigs.set(name, fs)
              any_nested_fns = true
            }
            nested_instances.set(name, {
              ..InstanceIndexEntry::unknown(),
              signature: Some(sub_inst_sig),
              exported_types: sub.exported_types,
              type_signatures: sub.type_sigs,
              function_signatures: sub.func_sigs,
              value_signatures: sub.value_sigs,
              value_eq_ids: sub.value_eq_ids,
              exported_components: sub.exported_components,
              exported_core_modules: sub.exported_core_modules,
              nested_type_signatures: sub.nested_type_sigs,
              nested_function_signatures: sub.nested_func_sigs,
              nested_instances: sub.nested_instances,
              in_interface: true,
            })
            any_nested_insts = true
          }
          Some(slot) if slot.td is Some(InstanceTypeEmpty) => {
            local_instances.push(ExtractedInstanceDecls::empty())
            nested_instances.set(name, {
              ..InstanceIndexEntry::unknown(),
              signature: Some(InstanceSig()),
              in_interface: true,
            })
            any_nested_insts = true
          }
          _ => local_instances.push(ExtractedInstanceDecls::empty())
        }
      }
    }
  }
  {
    exported_types: if any_types {
      Some(out)
    } else {
      None
    },
    type_sigs: if any_types {
      Some(type_sigs)
    } else {
      None
    },
    resource_exports: if any_types {
      Some(res)
    } else {
      None
    },
    func_sigs: if any_fns {
      Some(fns)
    } else {
      None
    },
    value_sigs: if any_vals {
      Some(vals)
    } else {
      None
    },
    value_eq_ids: if any_vals {
      Some(val_eqs)
    } else {
      None
    },
    exported_components: if any_comps {
      Some(comps)
    } else {
      None
    },
    exported_core_modules: if any_core_mods {
      Some(core_mods)
    } else {
      None
    },
    nested_type_sigs: if any_nested_types {
      Some(nested_type_sigs)
    } else {
      None
    },
    nested_func_sigs: if any_nested_fns {
      Some(nested_func_sigs)
    } else {
      None
    },
    nested_instances: if any_nested_insts {
      Some(nested_instances)
    } else {
      None
    },
    exported_slots,
  }
}

///|
fn type_sig_of_valtype(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  visiting : Map[Int32, Int32],
  known_sigs~ : Map[Int32, TypeSig] = Map([]),
) -> TypeSig {
  let resolver : TypeSigResolver = {
    locals: None,
    global_types: type_table,
    global_resource_ids: resource_ids,
    known_sigs: Some(known_sigs),
    visiting,
  }
  resolver.resolve(ty)
}

///|
fn type_sig_of_typeidx(
  idx : Int32,
  type_table : Array[@component.TypeDef?],
  resource_ids : Array[Int32?],
  known_sigs~ : Map[Int32, TypeSig] = Map([]),
) -> TypeSig {
  type_sig_of_valtype(
    TypeIdx(idx),
    type_table,
    resource_ids,
    Map([]),
    known_sigs~,
  )
}

///|
priv struct ComponentTypeSignatures {
  import_functions : Map[String, FuncSigShape]
  export_functions : Map[String, FuncSigShape]
  import_values : Map[String, TypeSig]
  export_values : Map[String, TypeSig]
  import_value_eq_groups : Map[String, Int32]
  export_value_eq_groups : Map[String, Int32]
  import_types : Map[String, TypeSig]
  import_bounds : Map[String, @component.TypeBound]
  export_types : Map[String, TypeSig]
  export_subresources : Map[String, Bool]
  import_instance_resource_exports : Map[String, Map[String, Int32]]
  import_instances : Map[String, InstanceIndexEntry]
  import_components : Map[String, ComponentIndexEntry]
  export_components : Map[String, ComponentIndexEntry]
  export_core_modules : Map[String, CoreModuleIndexEntry]
  export_instance_types : Map[String, Map[String, TypeSig]]
  export_instance_functions : Map[String, Map[String, FuncSigShape]]
  export_instances : Map[String, InstanceIndexEntry]
}

///|
fn component_entry_of_decls_no_error(
  decls : Array[@component.ComponentDecl],
  global_types : Array[@component.TypeDef?],
  global_resource_ids : Array[Int32?],
  arena : SlotArena,
  outer_frame_ids : Array[Int32],
  core_type_outers : Array[Array[CoreModuleTypeSignature?]],
  size~ : Int32 = 1,
  alloc_rid_opt~ : (() -> Int32)? = None,
) -> ComponentIndexEntry {
  let outer_types = outer_types_of_frame_ids(arena, outer_frame_ids)
  let (import_sorts, import_instances, export_sorts, export_instances) = componenttype_signature_of_decls(
    decls,
    global_types,
    outer_types~,
  )
  let signatures = componenttype_signatures_of_decls(
    decls,
    global_types,
    global_resource_ids,
    arena~,
    outer_frame_ids~,
    core_type_outers~,
    alloc_rid_opt~,
  )
  let core_requirements = try
    componenttype_import_core_modules(decls, core_type_outers~)
  catch {
    _ => Map([])
  } noraise {
    v => v
  }
  {
    ..ComponentIndexEntry::unknown(size),
    import_sorts: Some(import_sorts),
    import_instance_sigs: Some(import_instances),
    import_instances: Some(signatures.import_instances),
    import_components: Some(signatures.import_components),
    import_func_sigs: Some(signatures.import_functions),
    import_value_sigs: Some(signatures.import_values),
    import_value_eq_groups: Some(signatures.import_value_eq_groups),
    import_instance_resource_exports: Some(
      signatures.import_instance_resource_exports,
    ),
    import_core_modules: Some(core_requirements),
    import_type_bounds: Some(signatures.import_bounds),
    import_type_sigs: Some(signatures.import_types),
    export_sorts: Some(export_sorts),
    export_instance_sigs: Some(export_instances),
    export_instance_type_sigs: Some(signatures.export_instance_types),
    export_instance_func_sigs: Some(signatures.export_instance_functions),
    export_instances: Some(signatures.export_instances),
    export_components: Some(signatures.export_components),
    export_core_modules: Some(signatures.export_core_modules),
    export_type_sigs: Some(signatures.export_types),
    export_subresources: Some(signatures.export_subresources),
    export_func_sigs: Some(signatures.export_functions),
    export_value_sigs: Some(signatures.export_values),
    export_value_eq_groups: Some(signatures.export_value_eq_groups),
  }
}

///|
fn componenttype_signatures_of_decls(
  decls : Array[@component.ComponentDecl],
  global_types : Array[@component.TypeDef?],
  global_resource_ids : Array[Int32?],
  arena~ : SlotArena = SlotArena::new(),
  outer_frame_ids~ : Array[Int32] = [],
  core_type_outers~ : Array[Array[CoreModuleTypeSignature?]] = [],
  alloc_rid_opt~ : (() -> Int32)? = None,
) -> ComponentTypeSignatures {
  let effective_outer_frame_ids = if outer_frame_ids.is_empty() {
    build_component_slot_frames(arena, global_types, global_resource_ids, [], [])
  } else {
    outer_frame_ids
  }
  let signatures : ComponentTypeSignatures = {
    import_functions: Map([]),
    export_functions: Map([]),
    import_values: Map([]),
    export_values: Map([]),
    import_value_eq_groups: Map([]),
    export_value_eq_groups: Map([]),
    import_types: Map([]),
    import_bounds: Map([]),
    export_types: Map([]),
    export_subresources: Map([]),
    import_instance_resource_exports: Map([]),
    import_instances: Map([]),
    import_components: Map([]),
    export_components: Map([]),
    export_core_modules: Map([]),
    export_instance_types: Map([]),
    export_instance_functions: Map([]),
    export_instances: Map([]),
  }
  let mut next_rid = 0
  for rid in global_resource_ids {
    if rid is Some(value) && value >= next_rid {
      next_rid = value + 1
    }
  }
  for frame_id in effective_outer_frame_ids {
    if arena.scope_slots(frame_id) is Some(slots) {
      for slot in slots {
        if slot.resource_id is Some(value) && value >= next_rid {
          next_rid = value + 1
        }
      }
    }
  }
  let mut next_val_eq_id = 0
  let alloc_rid = match alloc_rid_opt {
    Some(ext_alloc) => ext_alloc
    None =>
      () => {
        let r = next_rid
        next_rid += 1
        r
      }
  }
  let alloc_val_eq_id = () => {
    let id = next_val_eq_id
    next_val_eq_id += 1
    id
  }

  let local_scope_id = arena.alloc_scope()
  let export_scope_id = arena.alloc_scope()
  let local_slots = arena.scopes[local_scope_id]
  let export_slots = arena.scopes[export_scope_id]
  let child_local_frame_ids : Array[Int32] = [
    local_scope_id, ..effective_outer_frame_ids,
  ]
  let child_export_frame_ids : Array[Int32] = [
    export_scope_id, ..effective_outer_frame_ids,
  ]
  let local_core_types : Array[CoreModuleTypeSignature?] = []
  let local_instances : Array[ExtractedInstanceDecls] = []
  let local_values : Array[TypeSig] = []
  let export_values_space : Array[TypeSig] = []
  let local_value_eqs : Array[Int32] = []
  let export_value_eqs : Array[Int32] = []
  let local_resolver = SlotSigResolver::new(arena)
  let export_resolver = SlotSigResolver::new(arena)

  fn lookup_core_type(idx : Int32) -> CoreModuleTypeSignature? {
    if idx >= 0 && idx < local_core_types.length() {
      local_core_types[idx]
    } else {
      core_type_outers.get(0).bind(scope => scope.get(idx)).bind(v => v)
    }
  }

  fn make_placeholder(
    scope_id : Int32,
    slots : Array[ResolvedTypeSlot],
    frame_ids : Array[Int32],
  ) -> ResolvedTypeSlot {
    {
      td: None,
      resource_id: None,
      known_sig: None,
      defining_scope_id: scope_id,
      defining_idx: slots.length(),
      outer_frame_ids_for_children: frame_ids,
    }
  }

  fn push_both_defined(t : @component.TypeDef) -> Unit {
    let rid = if t is ResourceType(_, _, _, _) {
      Some(alloc_rid())
    } else {
      None
    }
    local_slots.push({
      td: Some(t),
      resource_id: rid,
      known_sig: None,
      defining_scope_id: local_scope_id,
      defining_idx: local_slots.length(),
      outer_frame_ids_for_children: child_local_frame_ids,
    })
    export_slots.push({
      td: Some(t),
      resource_id: rid,
      known_sig: None,
      defining_scope_id: export_scope_id,
      defining_idx: export_slots.length(),
      outer_frame_ids_for_children: child_export_frame_ids,
    })
  }

  fn record_extern(
    name : String,
    desc : @component.ExternDesc,
    imported : Bool,
  ) -> Unit {
    match desc {
      Type(bound) => {
        let resolver = if imported { local_resolver } else { export_resolver }
        let active_slots = if imported { local_slots } else { export_slots }
        let out = if imported {
          signatures.import_types
        } else {
          signatures.export_types
        }
        if imported {
          signatures.import_bounds.set(name, bound)
        }
        match bound {
          SubResource => {
            let rid = alloc_rid()
            let td : @component.TypeDef = ResourceType(
              -1,
              0x7f,
              None,
              HostDefined,
            )
            local_slots.push({
              td: Some(td),
              resource_id: Some(rid),
              known_sig: None,
              defining_scope_id: local_scope_id,
              defining_idx: local_slots.length(),
              outer_frame_ids_for_children: child_local_frame_ids,
            })
            export_slots.push({
              td: Some(td),
              resource_id: Some(rid),
              known_sig: None,
              defining_scope_id: export_scope_id,
              defining_idx: export_slots.length(),
              outer_frame_ids_for_children: child_export_frame_ids,
            })
            out.set(name, Resource(rid))
            if !imported {
              signatures.export_subresources.set(name, true)
            }
          }
          Eq(idx) => {
            if active_slots.get(idx) is Some(target_slot) {
              out.set(name, resolver.resolve_slot(target_slot))
            } else {
              out.set(name, Other)
            }
            local_slots.push(
              make_placeholder(
                local_scope_id, local_slots, child_local_frame_ids,
              ),
            )
            if idx >= 0 && idx < export_slots.length() {
              export_slots.push(export_slots[idx])
            } else {
              export_slots.push(
                make_placeholder(
                  export_scope_id, export_slots, child_export_frame_ids,
                ),
              )
            }
          }
        }
      }
      FuncType(idx) => {
        let active_slots = if imported { local_slots } else { export_slots }
        let resolver = if imported { local_resolver } else { export_resolver }
        if lookup_slot_in_local_or_outer(
            idx, active_slots, effective_outer_frame_ids, arena,
          ).bind(s => resolver.resolve_func_slot(s))
          is Some(sig) {
          let out = if imported {
            signatures.import_functions
          } else {
            signatures.export_functions
          }
          out.set(name, sig)
        }
      }
      Value(bound) => {
        let active_slots = if imported { local_slots } else { export_slots }
        let active_vals = if imported {
          local_values
        } else {
          export_values_space
        }
        let active_eqs = if imported {
          local_value_eqs
        } else {
          export_value_eqs
        }
        let resolver = if imported { local_resolver } else { export_resolver }
        let (sig, eq_id) = match bound {
          Type(vt) =>
            (
              resolve_decl_valtype(
                vt, active_slots, effective_outer_frame_ids, arena, resolver,
              ),
              alloc_val_eq_id(),
            )
          Eq(val_idx) =>
            (
              active_vals.get(val_idx).unwrap_or(Other),
              active_eqs.get(val_idx).unwrap_or_else(alloc_val_eq_id),
            )
        }
        local_values.push(sig)
        export_values_space.push(sig)
        local_value_eqs.push(eq_id)
        export_value_eqs.push(eq_id)
        let out = if imported {
          signatures.import_values
        } else {
          signatures.export_values
        }
        let eq_out = if imported {
          signatures.import_value_eq_groups
        } else {
          signatures.export_value_eq_groups
        }
        out.set(name, sig)
        eq_out.set(name, eq_id)
      }
      InstanceType(idx) => {
        let active_slots = if imported { local_slots } else { export_slots }
        let resolver = if imported { local_resolver } else { export_resolver }
        let slot_opt = lookup_slot_in_local_or_outer(
          idx, active_slots, effective_outer_frame_ids, arena,
        )
        let mut inst_sig_opt : InstanceSig? = None
        let extracted = match slot_opt {
          Some(slot) if slot.td is Some(InstanceType(sub_decls)) => {
            let sub_sig_outers = outer_types_of_frame_ids(
              arena,
              slot.outer_frame_ids_for_children,
            )
            inst_sig_opt = Some(
              instancetype_sig_of_decls(
                sub_decls,
                global_types,
                Map([]),
                outer_types=sub_sig_outers,
              ),
            )
            let child_core_outers = [local_core_types, ..core_type_outers]
            extract_instancetype_decls(
              sub_decls,
              slot.outer_frame_ids_for_children,
              arena,
              alloc_rid,
              alloc_val_eq_id,
              resolver,
              global_types,
              [],
              global_resource_ids~,
              core_type_outers=child_core_outers,
            )
          }
          Some(slot) if slot.td is Some(InstanceTypeEmpty) => {
            inst_sig_opt = Some(InstanceSig())
            ExtractedInstanceDecls::empty()
          }
          _ => ExtractedInstanceDecls::empty()
        }
        local_instances.push(extracted)
        let inst_entry : InstanceIndexEntry = {
          ..InstanceIndexEntry::unknown(),
          signature: inst_sig_opt,
          exported_types: extracted.exported_types,
          type_signatures: extracted.type_sigs,
          function_signatures: extracted.func_sigs,
          value_signatures: extracted.value_sigs,
          value_eq_ids: extracted.value_eq_ids,
          exported_components: extracted.exported_components,
          exported_core_modules: extracted.exported_core_modules,
          nested_type_signatures: extracted.nested_type_sigs,
          nested_function_signatures: extracted.nested_func_sigs,
          nested_instances: extracted.nested_instances,
          in_interface: true,
        }
        if imported {
          signatures.import_instances.set(name, inst_entry)
          if extracted.resource_exports is Some(res) {
            signatures.import_instance_resource_exports.set(name, res)
          }
        } else {
          if extracted.type_sigs is Some(ts) {
            signatures.export_instance_types.set(name, ts)
          }
          if extracted.func_sigs is Some(fs) {
            signatures.export_instance_functions.set(name, fs)
          }
          signatures.export_instances.set(name, inst_entry)
        }
      }
      ComponentType(idx) => {
        let active_slots = if imported { local_slots } else { export_slots }
        if lookup_slot_in_local_or_outer(
            idx, active_slots, effective_outer_frame_ids, arena,
          )
          is Some(slot) &&
          slot.td is Some(ComponentType(sub_decls)) {
          let child_core_outers = [local_core_types, ..core_type_outers]
          let sub_comp = component_entry_of_decls_no_error(
            sub_decls,
            global_types,
            global_resource_ids,
            arena,
            slot.outer_frame_ids_for_children,
            child_core_outers,
            alloc_rid_opt=Some(alloc_rid),
          )
          if imported {
            signatures.import_components.set(name, sub_comp)
          } else {
            signatures.export_components.set(name, sub_comp)
          }
        }
      }
      CoreModuleType(idx) =>
        if !imported && lookup_core_type(idx) is Some(mod_sig) {
          signatures.export_core_modules.set(name, {
            definition: None,
            export_kinds: Some(mod_sig.export_kinds),
            export_types: Some(mod_sig.export_types),
            import_types: Some(mod_sig.imports),
          })
        }
    }
  }

  for decl in decls {
    match decl {
      CoreType(bytes) => {
        let parsed = try
          parse_single_component_core_type(
            bytes,
            -1,
            local_core_types.length(),
            [],
            SignaturesOnly,
            allow_prefixed=false,
          )
        catch {
          _ => None
        } noraise {
          v => v
        }
        local_core_types.push(parsed)
      }
      Type(t) => push_both_defined(t)
      AliasOuter(0x110, count, idx) => {
        let aliased = if count == 0 {
          local_core_types.get(idx).bind(v => v)
        } else if count >= 1 {
          core_type_outers
          .get(count - 1)
          .bind(scope => scope.get(idx))
          .bind(v => v)
        } else {
          None
        }
        local_core_types.push(aliased)
      }
      AliasOuter(0x03, count, idx) => {
        match
          resolve_outer_slot_alias(
            count, idx, local_slots, effective_outer_frame_ids, arena,
          ) {
          Some(slot) => local_slots.push(slot)
          None =>
            local_slots.push(
              make_placeholder(
                local_scope_id, local_slots, child_local_frame_ids,
              ),
            )
        }
        match
          resolve_outer_slot_alias(
            count, idx, export_slots, effective_outer_frame_ids, arena,
          ) {
          Some(slot) => export_slots.push(slot)
          None =>
            export_slots.push(
              make_placeholder(
                export_scope_id, export_slots, child_export_frame_ids,
              ),
            )
        }
      }
      AliasInstanceExport(0x03, inst_idx, export_name) =>
        match
          local_instances
          .get(inst_idx)
          .bind(inst => inst.exported_slots.get(export_name)) {
          Some(slot) => {
            local_slots.push(slot)
            export_slots.push(slot)
          }
          None => {
            local_slots.push(
              make_placeholder(
                local_scope_id, local_slots, child_local_frame_ids,
              ),
            )
            export_slots.push(
              make_placeholder(
                export_scope_id, export_slots, child_export_frame_ids,
              ),
            )
          }
        }
      AliasInstanceExport(0x02, inst_idx, export_name) => {
        let val_sig = local_instances
          .get(inst_idx)
          .bind(inst => inst.value_sigs)
          .bind(m => m.get(export_name))
          .unwrap_or(Other)
        let eq_id = local_instances
          .get(inst_idx)
          .bind(inst => inst.value_eq_ids)
          .bind(m => m.get(export_name))
          .unwrap_or_else(alloc_val_eq_id)
        local_values.push(val_sig)
        export_values_space.push(val_sig)
        local_value_eqs.push(eq_id)
        export_value_eqs.push(eq_id)
      }
      AliasInstanceExport(0x05, inst_idx, export_name) => {
        let nested_inst = local_instances
          .get(inst_idx)
          .bind(inst => inst.nested_instances)
          .bind(m => m.get(export_name))
        let sub_extracted : ExtractedInstanceDecls = match nested_inst {
          Some(entry) =>
            {
              exported_types: entry.exported_types,
              type_sigs: entry.type_signatures,
              resource_exports: None,
              func_sigs: entry.function_signatures,
              value_sigs: entry.value_signatures,
              value_eq_ids: entry.value_eq_ids,
              exported_components: entry.exported_components,
              exported_core_modules: entry.exported_core_modules,
              nested_type_sigs: entry.nested_type_signatures,
              nested_func_sigs: entry.nested_function_signatures,
              nested_instances: entry.nested_instances,
              exported_slots: Map([]),
            }
          None => ExtractedInstanceDecls::empty()
        }
        local_instances.push(sub_extracted)
      }
      Import(name, _, desc) => record_extern(name, desc, true)
      Export(name, _, desc) => record_extern(name, desc, false)
      _ => ()
    }
  }
  signatures
}

///|
fn instancetype_sig_of_typedef(
  td : @component.TypeDef,
  type_table : Array[@component.TypeDef?],
  visiting_global : Map[Int32, Int32],
  outer_types~ : Array[Array[@component.TypeDef?]] = [],
) -> InstanceSig {
  match td {
    InstanceTypeEmpty => InstanceSig()
    InstanceType(decls) =>
      instancetype_sig_of_decls(
        decls,
        type_table,
        visiting_global,
        outer_types~,
      )
    _ => InstanceSig()
  }
}

///|
fn instancetype_sig_of_global_idx(
  tyidx : Int32,
  type_table : Array[@component.TypeDef?],
  visiting_global : Map[Int32, Int32],
  outer_types~ : Array[Array[@component.TypeDef?]] = [],
) -> InstanceSig {
  if tyidx < 0 || tyidx >= type_table.length() {
    return InstanceSig()
  }
  // Avoid infinite recursion on recursive instance types; wasm-tools accepts
  // such encodings, so we conservatively stop descending.
  if visiting_global.get(tyidx) is Some(_) {
    return InstanceSig()
  }
  visiting_global.set(tyidx, 1)
  match type_table[tyidx] {
    Some(td) =>
      instancetype_sig_of_typedef(td, type_table, visiting_global, outer_types~)
    None => InstanceSig()
  }
}

///|
fn instancetype_sig_of_local_idx(
  tyidx : Int32,
  local_types : Array[@component.TypeDef?],
  type_table : Array[@component.TypeDef?],
  visiting_local : Map[Int32, Int32],
  visiting_global : Map[Int32, Int32],
  outer_types : Array[Array[@component.TypeDef?]],
) -> InstanceSig {
  if tyidx < 0 {
    return InstanceSig()
  }
  if tyidx < local_types.length() {
    if visiting_local.get(tyidx) is Some(_) {
      return InstanceSig()
    }
    visiting_local.set(tyidx, 1)
    return match local_types[tyidx] {
      Some(td) =>
        instancetype_sig_of_typedef(
          td,
          type_table,
          visiting_global,
          outer_types=[local_types, ..outer_types],
        )
      None => InstanceSig()
    }
  }
  // Fallback to the component's type index space if the index does not refer to
  // a locally declared type. This keeps the validator tolerant of different
  // toolchain encodings.
  instancetype_sig_of_global_idx(
    tyidx,
    type_table,
    visiting_global,
    outer_types~,
  )
}

///|
fn resolve_outer_typedef_for_sig(
  count : Int32,
  idx : Int32,
  local_types : Array[@component.TypeDef?],
  outer_types : Array[Array[@component.TypeDef?]],
) -> @component.TypeDef? {
  if count == 0 {
    local_types.get(idx).bind(v => v)
  } else if count >= 1 {
    outer_types.get(count - 1).bind(tbl => tbl.get(idx)).bind(v => v)
  } else {
    None
  }
}

///|
fn instancetype_sig_of_decls(
  decls : Array[@component.InstanceDecl],
  type_table : Array[@component.TypeDef?],
  visiting_global : Map[Int32, Int32],
  outer_types~ : Array[Array[@component.TypeDef?]] = [],
) -> InstanceSig {
  let effective_outers = if outer_types.is_empty() {
    [type_table]
  } else {
    outer_types
  }
  let exports : Map[String, @component.Sort] = Map([])
  let nested : Map[String, InstanceSig] = Map([])
  let local_types : Array[@component.TypeDef?] = []
  let visiting_local : Map[Int32, Int32] = Map([])
  for d in decls {
    match d {
      Type(t) => local_types.push(Some(t))
      AliasOuter(0x03, count, idx) =>
        local_types.push(
          resolve_outer_typedef_for_sig(
            count, idx, local_types, effective_outers,
          ),
        )
      AliasInstanceExport(0x03, _, _) => local_types.push(None)
      Export(name, _attributes, desc) => {
        let sort = sort_of_externdesc(desc)
        exports.set(name, sort)
        match desc {
          InstanceType(child_tyidx) => {
            let child = instancetype_sig_of_local_idx(
              child_tyidx, local_types, type_table, visiting_local, visiting_global,
              effective_outers,
            )
            nested.set(name, child)
          }
          Type(Eq(src)) => local_types.push(local_types.get(src).bind(v => v))
          Type(SubResource) => local_types.push(None)
          _ => ()
        }
      }
      _ => ()
    }
  }
  { exports, nested, }
}

///|
fn componenttype_signature_of_decls(
  decls : Array[@component.ComponentDecl],
  type_table : Array[@component.TypeDef?],
  outer_types~ : Array[Array[@component.TypeDef?]] = [],
) -> (
  Map[String, @component.Sort],
  Map[String, InstanceSig],
  Map[String, @component.Sort],
  Map[String, InstanceSig],
) {
  let effective_outers = if outer_types.is_empty() {
    [type_table]
  } else {
    outer_types
  }
  let import_sorts : Map[String, @component.Sort] = Map([])
  let import_instance_sigs : Map[String, InstanceSig] = Map([])
  let export_sorts : Map[String, @component.Sort] = Map([])
  let export_instance_sigs : Map[String, InstanceSig] = Map([])
  let local_types : Array[@component.TypeDef?] = []
  let visiting_local : Map[Int32, Int32] = Map([])
  let visiting_global : Map[Int32, Int32] = Map([])

  for d in decls {
    match d {
      Type(t) => local_types.push(Some(t))
      AliasOuter(kind, count, idx) =>
        if kind == 0x03 {
          local_types.push(
            resolve_outer_typedef_for_sig(
              count, idx, local_types, effective_outers,
            ),
          )
        }
      AliasInstanceExport(kind, _inst, _name) =>
        if kind == 0x03 {
          local_types.push(None)
        }
      Import(name, _attributes, desc) => {
        import_sorts.set(name, sort_of_externdesc(desc))
        match desc {
          InstanceType(tyidx) => {
            let sig = instancetype_sig_of_local_idx(
              tyidx, local_types, type_table, visiting_local, visiting_global, effective_outers,
            )
            import_instance_sigs.set(name, sig)
          }
          Type(_) => local_types.push(None)
          _ => ()
        }
      }
      Export(name, _attributes, desc) => {
        export_sorts.set(name, sort_of_externdesc(desc))
        match desc {
          InstanceType(tyidx) => {
            let sig = instancetype_sig_of_local_idx(
              tyidx, local_types, type_table, visiting_local, visiting_global, effective_outers,
            )
            export_instance_sigs.set(name, sig)
          }
          Type(Eq(src)) => local_types.push(local_types.get(src).bind(v => v))
          Type(SubResource) => local_types.push(None)
          _ => ()
        }
      }
      CoreType(_) => ()
    }
  }
  (import_sorts, import_instance_sigs, export_sorts, export_instance_sigs)
}

///|
fn valtype_refers_to_resource(
  ty : @component.ValType,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  match ty {
    Prim(_) => false
    TypeIdx(idx) =>
      if idx < 0 || idx >= type_table.length() {
        false
      } else if visiting.get(idx) is Some(_) {
        false
      } else {
        visiting.set(idx, 1)
        let any = match type_table[idx] {
          None => false
          Some(td) => typedef_refers_to_resource(td, type_table, visiting)
        }
        visiting.remove(idx) |> ignore
        any
      }
  }
}

///|
fn externdesc_refers_to_resource(
  desc : @component.ExternDesc,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  match desc {
    Type(b) =>
      match b {
        Eq(idx) =>
          valtype_refers_to_resource(TypeIdx(idx), type_table, visiting)
        SubResource => true
      }
    FuncType(tyidx) =>
      if tyidx < 0 || tyidx >= type_table.length() {
        false
      } else {
        match type_table[tyidx] {
          Some(FuncType(ft)) => {
            let mut any = false
            for p in ft.params {
              if valtype_refers_to_resource(p.ty, type_table, visiting) {
                any = true
                break
              }
            }
            if !any {
              match ft.result {
                None => ()
                Some(r) =>
                  if valtype_refers_to_resource(r, type_table, visiting) {
                    any = true
                  }
              }
            }
            any
          }
          _ => false
        }
      }
    InstanceType(tyidx) =>
      if tyidx < 0 || tyidx >= type_table.length() {
        false
      } else {
        match type_table[tyidx] {
          Some(InstanceType(decls)) => {
            let mut any = false
            for d in decls {
              match d {
                Type(td) =>
                  if typedef_refers_to_resource(td, type_table, visiting) {
                    any = true
                    break
                  }
                Export(_name, _attributes, desc) =>
                  if externdesc_refers_to_resource(desc, type_table, visiting) {
                    any = true
                    break
                  }
                _ => ()
              }
            }
            any
          }
          _ => false
        }
      }
    ComponentType(tyidx) =>
      if tyidx < 0 || tyidx >= type_table.length() {
        false
      } else {
        match type_table[tyidx] {
          Some(ComponentType(decls)) => {
            let mut any = false
            for d in decls {
              match d {
                Type(td) =>
                  if typedef_refers_to_resource(td, type_table, visiting) {
                    any = true
                    break
                  }
                Import(_name, _attributes, desc) =>
                  if externdesc_refers_to_resource(desc, type_table, visiting) {
                    any = true
                    break
                  }
                Export(_name, _attributes, desc) =>
                  if externdesc_refers_to_resource(desc, type_table, visiting) {
                    any = true
                    break
                  }
                _ => ()
              }
            }
            any
          }
          _ => false
        }
      }
    _ => false
  }
}

///|
fn typedef_refers_to_resource(
  td : @component.TypeDef,
  type_table : Array[@component.TypeDef?],
  visiting : Map[Int32, Int32],
) -> Bool {
  match td {
    ResourceType(_, _, _, _) => true
    Own(_) | Borrow(_) => true
    DefValType(_) => false
    Tuple(tys) =>
      tys.any(t => valtype_refers_to_resource(t, type_table, visiting))
    Record(fields) =>
      fields.any(f => valtype_refers_to_resource(f.ty, type_table, visiting))
    Variant(cases) => {
      let mut any = false
      for c in cases {
        match c.ty {
          None => ()
          Some(t) =>
            if valtype_refers_to_resource(t, type_table, visiting) {
              any = true
              break
            }
        }
      }
      any
    }
    Option(v) => valtype_refers_to_resource(v, type_table, visiting)
    Result(ok, err) => {
      let ok_any = match ok {
        None => false
        Some(v) => valtype_refers_to_resource(v, type_table, visiting)
      }
      let err_any = match err {
        None => false
        Some(v) => valtype_refers_to_resource(v, type_table, visiting)
      }
      ok_any || err_any
    }
    List(v) | FixedList(v, _) =>
      valtype_refers_to_resource(v, type_table, visiting)
    Stream(v) | Future(v) =>
      match v {
        None => false
        Some(inner) => valtype_refers_to_resource(inner, type_table, visiting)
      }
    FuncType(ft) => {
      let mut any = false
      for p in ft.params {
        if valtype_refers_to_resource(p.ty, type_table, visiting) {
          any = true
          break
        }
      }
      if !any {
        match ft.result {
          None => ()
          Some(r) =>
            if valtype_refers_to_resource(r, type_table, visiting) {
              any = true
            }
        }
      }
      any
    }
    ComponentType(decls) => {
      let mut any = false
      for d in decls {
        match d {
          Type(td2) =>
            if typedef_refers_to_resource(td2, type_table, visiting) {
              any = true
              break
            }
          Import(_name, _attributes, desc) =>
            if externdesc_refers_to_resource(desc, type_table, visiting) {
              any = true
              break
            }
          Export(_name, _attributes, desc) =>
            if externdesc_refers_to_resource(desc, type_table, visiting) {
              any = true
              break
            }
          _ => ()
        }
      }
      any
    }
    InstanceType(decls) => {
      let mut any = false
      for d in decls {
        match d {
          Type(td2) =>
            if typedef_refers_to_resource(td2, type_table, visiting) {
              any = true
              break
            }
          Export(_name, _attributes, desc) =>
            if externdesc_refers_to_resource(desc, type_table, visiting) {
              any = true
              break
            }
          _ => ()
        }
      }
      any
    }
    _ => false
  }
}

///|
/// Compute a conservative "effective type size" for component/instance types.
///
/// This is a lightweight check used to reject pathological type graphs that
/// explode when expanded (wasm-tools' `very-nested.wast`). The component-spec
/// limit is 100_000.
fn clamp_type_size(size : Int32) -> Int32 {
  if size > 100000 {
    100001
  } else {
    size
  }
}

///|
fn add_type_size(acc : Int32, delta : Int32) -> Int32 {
  if acc > 100000 {
    return 100001
  }
  let d = clamp_type_size(delta)
  let sum = acc + d
  clamp_type_size(sum)
}

///|
fn local_type_size_of(idx : Int32, local_sizes : Array[Int32]) -> Int32 {
  if idx < 0 || idx >= local_sizes.length() {
    return 1
  }
  local_sizes[idx]
}

///|
fn externdesc_type_size(
  desc : @component.ExternDesc,
  local_sizes : Array[Int32],
) -> Int32 {
  match desc {
    ComponentType(tyidx) => local_type_size_of(tyidx, local_sizes)
    InstanceType(tyidx) => local_type_size_of(tyidx, local_sizes)
    FuncType(_) => 1
    CoreModuleType(_) => 1
    Type(_) => 1
    Value(_) => 1
  }
}

///|
fn effective_typedef_size(
  td : @component.TypeDef,
  outer_sizes : Array[Int32],
) -> Int32 {
  fn valtype_size(ty : @component.ValType) -> Int32 {
    match ty {
      Prim(_) => 1
      TypeIdx(idx) => local_type_size_of(idx, outer_sizes)
    }
  }

  match td {
    ComponentType(decls) => {
      let local_sizes : Array[Int32] = []
      let mut total = 1
      for d in decls {
        match d {
          Type(t) => local_sizes.push(effective_typedef_size(t, outer_sizes))
          AliasOuter(kind, count, idx) =>
            if kind == 0x03 {
              let s = if count == 1 && idx >= 0 && idx < outer_sizes.length() {
                outer_sizes[idx]
              } else {
                1
              }
              local_sizes.push(s)
            } else {
              ()
            }
          AliasInstanceExport(kind, _inst, _name) =>
            if kind == 0x03 {
              local_sizes.push(1)
            } else {
              ()
            }
          Import(_name, _attributes, desc) | Export(_name, _attributes, desc) => {
            total = add_type_size(
              total,
              externdesc_type_size(desc, local_sizes),
            )
            // Importing/exporting a type introduces a fresh local type index.
            if desc is Type(_) {
              local_sizes.push(1)
            }
          }
          CoreType(_) => ()
        }
        if total > 100000 {
          return 100001
        }
      }
      total
    }
    InstanceType(decls) => {
      let local_sizes : Array[Int32] = []
      let mut total = 1
      for d in decls {
        match d {
          Type(t) => local_sizes.push(effective_typedef_size(t, outer_sizes))
          AliasOuter(kind, count, idx) =>
            if kind == 0x03 {
              let s = if count == 1 && idx >= 0 && idx < outer_sizes.length() {
                outer_sizes[idx]
              } else {
                1
              }
              local_sizes.push(s)
            } else {
              ()
            }
          AliasInstanceExport(kind, _inst, _name) =>
            if kind == 0x03 {
              local_sizes.push(1)
            } else {
              ()
            }
          Export(_name, _attributes, desc) => {
            total = add_type_size(
              total,
              externdesc_type_size(desc, local_sizes),
            )
            if desc is Type(_) {
              local_sizes.push(1)
            }
          }
          CoreType(_) => ()
        }
        if total > 100000 {
          return 100001
        }
      }
      total
    }
    DefValType(_) => 1
    FuncType(ft) => {
      let mut total = 1
      for p in ft.params {
        total = add_type_size(total, valtype_size(p.ty))
        if total > 100000 {
          return 100001
        }
      }
      match ft.result {
        Some(r) => add_type_size(total, valtype_size(r))
        None => total
      }
    }
    Tuple(tys) => {
      let mut total = 1
      for t in tys {
        total = add_type_size(total, valtype_size(t))
        if total > 100000 {
          return 100001
        }
      }
      total
    }
    Record(fields) => {
      let mut total = 1
      for f in fields {
        total = add_type_size(total, valtype_size(f.ty))
        if total > 100000 {
          return 100001
        }
      }
      total
    }
    Variant(cases) => {
      let mut total = 1
      for c in cases {
        match c.ty {
          Some(t) => total = add_type_size(total, valtype_size(t))
          None => ()
        }
        if total > 100000 {
          return 100001
        }
      }
      total
    }
    Option(v) => add_type_size(1, valtype_size(v))
    Result(ok, err) => {
      let mut total = 1
      match ok {
        Some(v) => total = add_type_size(total, valtype_size(v))
        None => ()
      }
      match err {
        Some(v) => total = add_type_size(total, valtype_size(v))
        None => ()
      }
      total
    }
    List(v) => add_type_size(1, valtype_size(v))
    Flags(labels) => add_type_size(1, labels.length())
    Enum(labels) => add_type_size(1, labels.length())
    _ => 1
  }
}

///|
/// Compute a conservative nesting depth for defined types.
///
/// The component-spec suite expects a rejection for overly deep nesting even
/// when effective size is small (e.g. 101 nested `list` types).
fn valtype_nesting_depth(
  ty : @component.ValType,
  type_depths : Array[Int32],
) -> Int32 {
  match ty {
    Prim(_) => 0
    TypeIdx(idx) =>
      if idx < 0 || idx >= type_depths.length() {
        0
      } else {
        type_depths[idx]
      }
  }
}

///|
fn effective_typedef_depth(
  td : @component.TypeDef,
  type_depths : Array[Int32],
) -> Int32 {
  match td {
    // Base types contribute depth=1 so that chains like 101 nested `list`
    // typedefs trip the component-spec limit.
    DefValType(_) => 1
    FuncType(_) => 1
    List(v) => 1 + valtype_nesting_depth(v, type_depths)
    Option(v) => 1 + valtype_nesting_depth(v, type_depths)
    Result(ok, err) => {
      let mut max_child = 0
      match ok {
        Some(v) => max_child = valtype_nesting_depth(v, type_depths)
        None => ()
      }
      match err {
        Some(v) => {
          let d = valtype_nesting_depth(v, type_depths)
          if d > max_child {
            max_child = d
          }
        }
        None => ()
      }
      1 + max_child
    }
    Tuple(tys) => {
      let mut max_child = 0
      for v in tys {
        let d = valtype_nesting_depth(v, type_depths)
        if d > max_child {
          max_child = d
        }
      }
      1 + max_child
    }
    Record(fields) => {
      let mut max_child = 0
      for f in fields {
        let d = valtype_nesting_depth(f.ty, type_depths)
        if d > max_child {
          max_child = d
        }
      }
      1 + max_child
    }
    Variant(cases) => {
      let mut max_child = 0
      for c in cases {
        match c.ty {
          Some(v) => {
            let d = valtype_nesting_depth(v, type_depths)
            if d > max_child {
              max_child = d
            }
          }
          None => ()
        }
      }
      1 + max_child
    }
    // Types that are represented scalarly or don't contribute additional depth
    // beyond the base `1`.
    _ => 1
  }
}
