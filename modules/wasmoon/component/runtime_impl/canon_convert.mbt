///|
fn lift_component_value_from_flat(
  ty : ValType,
  flat_vals : Array[@types.Value],
  types : Array[TypeDef?],
  mem : @runtime.Memory?,
  mem_is_64 : Bool,
  encoding : StringEncoding,
  resource_table : ResourceTable,
  budget? : CanonicalCopyBudget,
  borrow_strings~ : Bool = false,
) -> ComponentValue raise ComponentRuntimeError {
  let mut idx = 0
  fn take(
    vals : Array[@types.Value],
  ) -> @types.Value raise ComponentRuntimeError {
    if idx < 0 || idx >= vals.length() {
      raise HostCallError("type mismatch")
    }
    let v = vals[idx]
    idx += 1
    v
  }

  fn lift_inner(
    ty : ValType,
    vals : Array[@types.Value],
  ) -> ComponentValue raise ComponentRuntimeError {
    match resolve_valtype(ty, types) {
      Prim(p) =>
        match p {
          String => {
            let m = match mem {
              Some(m) => m
              None => raise MissingCanonMemory
            }
            let (ptr, len) = if mem_is_64 {
              match (take(vals), take(vals)) {
                (I64(p), I64(l)) => (p, l)
                _ => raise HostCallError("type mismatch")
              }
            } else {
              match (take(vals), take(vals)) {
                (I32(p), I32(l)) =>
                  (p.to_int64() & 0xffffffffL, l.to_int64() & 0xffffffffL)
                _ => raise HostCallError("type mismatch")
              }
            }
            if borrow_strings {
              check_canonical_string_span(m, ptr, len, encoding) |> ignore
              return GuestString({ memory: m, ptr, len, encoding, })
            }
            let s = read_string_from_memory_with_encoding(
              m,
              ptr,
              len,
              encoding,
              budget?,
            )
            if encoding == Utf8 {
              String(s)
            } else {
              EncodedString(s, encoding, len.to_int())
            }
          }
          ErrorContext => {
            guard take(vals) is I32(handle) else {
              raise HostCallError("type mismatch")
            }
            guard resource_table.error_contexts.get(handle) is Some(message) else {
              raise CanonCallError("unknown handle index \{handle}")
            }
            ErrorContext(message)
          }
          _ =>
            match (p, take(vals)) {
              (Bool, I32(n)) => Bool(n != 0)
              (S8, I32(n)) => S8(trunc_s8(n))
              (U8, I32(n)) => U8(trunc_u8(n))
              (S16, I32(n)) => S16(trunc_s16(n))
              (U16, I32(n)) => U16(trunc_u16(n))
              (S32, I32(n)) => S32(n)
              (U32, I32(n)) => U32(trunc_u32(n))
              (Char, I32(n)) => Char(char_from_canon_i32(n))
              (S64, I64(n)) => S64(n)
              (U64, I64(n)) => U64(n)
              (F32, F32(f)) => F32(f)
              (F64, F64(f)) => F64(f)
              _ => raise HostCallError("type mismatch")
            }
        }
      TypeIdx(ti) =>
        match types.get(ti) {
          Some(Some(FixedList(element, length))) => {
            if budget is Some(budget) {
              budget.consume(length, 32)
            }
            let items : Array[ComponentValue] = []
            for _ in 0..<length {
              items.push(lift_inner(element, vals))
            }
            List(items)
          }
          Some(Some(Tuple(tys))) => {
            let items : Array[ComponentValue] = [
              for t in tys => lift_inner(t, vals)
            ]
            Tuple(items)
          }
          Some(Some(Record(fields))) => {
            let items : Array[ComponentValue] = [
              for f in fields => lift_inner(f.ty, vals)
            ]
            Tuple(items)
          }
          Some(Some(List(elem_ty))) => {
            let m = match mem {
              Some(m) => m
              None => raise MissingCanonMemory
            }
            let (ptr, len) = if mem_is_64 {
              match (take(vals), take(vals)) {
                (I64(p), I64(l)) => (p, l)
                _ => raise HostCallError("type mismatch")
              }
            } else {
              match (take(vals), take(vals)) {
                (I32(p), I32(l)) =>
                  (p.to_int64() & 0xffffffffL, l.to_int64() & 0xffffffffL)
                _ => raise HostCallError("type mismatch")
              }
            }
            let (elem_size, elem_align) = canonical_memory_layout(
              elem_ty, types, mem_is_64,
            )
            let stride = align_to(elem_size, elem_align)
            let offset = ptr
            if len < 0L ||
              offset < 0L ||
              offset > m.byte_len() ||
              (stride != 0 && len > (m.byte_len() - offset) / stride.to_int64()) {
              raise CanonCallError(
                "list pointer/length out of bounds of memory",
              )
            }
            if len > 2147483647L {
              raise CanonCallError("list length exceeds host allocation limit")
            }
            let len = len.to_int()
            if offset % elem_align.to_int64() != 0L {
              raise CanonCallError("unaligned pointer")
            }
            if budget is Some(budget) {
              budget.consume(len, 32)
            }
            let items : Array[ComponentValue] = []
            for i in 0..<len {
              let base = ptr + stride.to_int64() * i.to_int64()
              let elem_vals = load_flat_component_value_from_memory(
                m, base, elem_ty, types, mem_is_64,
              )
              items.push(
                lift_component_value_from_flat(
                  elem_ty,
                  elem_vals,
                  types,
                  mem,
                  mem_is_64,
                  encoding,
                  resource_table,
                  budget?,
                  borrow_strings~,
                ),
              )
            }
            List(items)
          }
          Some(Some(Stream(_))) | Some(Some(Future(_))) =>
            match take(vals) {
              I32(n) => U32(n)
              _ => raise HostCallError("type mismatch")
            }
          Some(Some(Variant(cases))) => {
            let tag = match take(vals) {
              I32(n) => n
              _ => raise HostCallError("type mismatch")
            }
            if tag < 0 || tag >= cases.length() {
              raise CanonCallError(
                "invalid variant discriminant: discriminant \{tag.reinterpret_as_uint()} out of range [0..\{cases.length()})",
              )
            }
            let all_flat = core_types_for_valtype(TypeIdx(ti), types, mem_is_64)
            let joined_types : Array[@types.ValueType] = []
            for i in 1..<all_flat.length() {
              joined_types.push(all_flat[i])
            }
            let joined_vals : Array[@types.Value] = []
            for vt in joined_types {
              let v = take(vals)
              joined_vals.push(coerce_flat_value(v, vt, vt))
            }
            match cases[tag].ty {
              None => Variant(tag, None)
              Some(payload_ty) => {
                let payload_flat_types = core_types_for_valtype(
                  payload_ty, types, mem_is_64,
                )
                let payload_vals : Array[@types.Value] = []
                for i in 0..<payload_flat_types.length() {
                  payload_vals.push(
                    coerce_flat_value(
                      joined_vals[i],
                      joined_types[i],
                      payload_flat_types[i],
                    ),
                  )
                }
                let payload = lift_component_value_from_flat(
                  payload_ty,
                  payload_vals,
                  types,
                  mem,
                  mem_is_64,
                  encoding,
                  resource_table,
                  budget?,
                  borrow_strings~,
                )
                Variant(tag, Some(payload))
              }
            }
          }
          Some(Some(Option(payload_ty))) => {
            let tag = match take(vals) {
              I32(n) => n
              _ => raise HostCallError("type mismatch")
            }
            if tag != 0 && tag != 1 {
              raise CanonCallError("invalid variant discriminant")
            }
            let all_flat = core_types_for_valtype(TypeIdx(ti), types, mem_is_64)
            let joined_types : Array[@types.ValueType] = []
            for i in 1..<all_flat.length() {
              joined_types.push(all_flat[i])
            }
            let joined_vals : Array[@types.Value] = []
            for vt in joined_types {
              let v = take(vals)
              joined_vals.push(coerce_flat_value(v, vt, vt))
            }
            if tag == 0 {
              Variant(0, None)
            } else {
              let payload_flat_types = core_types_for_valtype(
                payload_ty, types, mem_is_64,
              )
              let payload_vals : Array[@types.Value] = []
              for i in 0..<payload_flat_types.length() {
                payload_vals.push(
                  coerce_flat_value(
                    joined_vals[i],
                    joined_types[i],
                    payload_flat_types[i],
                  ),
                )
              }
              let payload = lift_component_value_from_flat(
                payload_ty,
                payload_vals,
                types,
                mem,
                mem_is_64,
                encoding,
                resource_table,
                budget?,
                borrow_strings~,
              )
              Variant(1, Some(payload))
            }
          }
          Some(Some(Result(ok_ty, err_ty))) => {
            let tag = match take(vals) {
              I32(n) => n
              _ => raise HostCallError("type mismatch")
            }
            if tag != 0 && tag != 1 {
              raise CanonCallError("invalid variant discriminant")
            }
            let all_flat = core_types_for_valtype(TypeIdx(ti), types, mem_is_64)
            let joined_types : Array[@types.ValueType] = []
            for i in 1..<all_flat.length() {
              joined_types.push(all_flat[i])
            }
            let joined_vals : Array[@types.Value] = []
            for vt in joined_types {
              let v = take(vals)
              joined_vals.push(coerce_flat_value(v, vt, vt))
            }
            let payload_ty = if tag == 0 { ok_ty } else { err_ty }
            match payload_ty {
              None => Variant(tag, None)
              Some(pt) => {
                let payload_flat_types = core_types_for_valtype(
                  pt, types, mem_is_64,
                )
                let payload_vals : Array[@types.Value] = []
                for i in 0..<payload_flat_types.length() {
                  payload_vals.push(
                    coerce_flat_value(
                      joined_vals[i],
                      joined_types[i],
                      payload_flat_types[i],
                    ),
                  )
                }
                let payload = lift_component_value_from_flat(
                  pt,
                  payload_vals,
                  types,
                  mem,
                  mem_is_64,
                  encoding,
                  resource_table,
                  budget?,
                  borrow_strings~,
                )
                Variant(tag, Some(payload))
              }
            }
          }
          Some(Some(Flags(labels))) => {
            let nbits = labels.length()
            if nbits <= 32 {
              let raw = match take(vals) {
                I32(n) => n.reinterpret_as_uint()
                _ => raise HostCallError("type mismatch")
              }
              let masked = if nbits == 32 {
                raw
              } else {
                raw & ((1U << nbits) - 1U)
              }
              U32(masked.reinterpret_as_int())
            } else {
              let raw = match take(vals) {
                I64(n) => n.reinterpret_as_uint64()
                _ => raise HostCallError("type mismatch")
              }
              let masked = if nbits == 64 {
                raw
              } else {
                raw & ((1UL << nbits) - 1UL)
              }
              U64(masked.reinterpret_as_int64())
            }
          }
          Some(Some(Enum(labels))) => {
            let n = match take(vals) {
              I32(n) => n
              _ => raise HostCallError("type mismatch")
            }
            if n < 0 || n >= labels.length() {
              raise CanonCallError("invalid variant discriminant")
            }
            U32(n)
          }
          Some(Some(Own(_)))
          | Some(Some(Borrow(_)))
          | Some(Some(ResourceType(_, _, _, _))) =>
            match take(vals) {
              I32(handle) => U32(handle)
              _ => raise HostCallError("type mismatch")
            }
          _ => raise HostCallError("type mismatch")
        }
    }
  }

  let v = lift_inner(ty, flat_vals)
  if idx != flat_vals.length() {
    raise HostCallError("type mismatch")
  }
  v
}

///|
fn concrete_gc_type_idx(vt : @types.ValueType) -> Int32? {
  match vt {
    RefStruct(idx) | RefNullStruct(idx) | RefArray(idx) | RefNullArray(idx) =>
      Some(idx)
    _ => None
  }
}

///|
fn extract_component_string_text(
  val : ComponentValue,
) -> String raise ComponentRuntimeError {
  match val {
    String(s) | EncodedString(s, _, _) => s
    GuestString(g) =>
      read_string_from_memory_with_encoding(g.memory, g.ptr, g.len, g.encoding)
    _ => raise HostCallError("argument type mismatch")
  }
}

///|
fn gc_array_elem_storage(
  arr_idx : Int32,
  core_instance : @runtime.ModuleInstance?,
) -> @types.StorageType? {
  core_instance.bind(inst => {
    if arr_idx >= 0 && arr_idx < inst.types.length() {
      match inst.types[arr_idx].composite {
        Array(a) => Some(a.element.storage_type)
        _ => None
      }
    } else {
      None
    }
  })
}

///|
fn pin_gc_temp_value(
  store : @runtime.Store,
  v : @types.Value,
  gc_leases : Array[@runtime.GcRootLease],
) -> @types.Value raise ComponentRuntimeError {
  match v {
    ArrayRef(_) | StructRef(_) => {
      let lease = store.pin_gc_roots([v]) catch {
        e => raise ComponentRuntimeError::from_core(e)
      }
      gc_leases.push(lease)
      v
    }
    _ => v
  }
}

///|
fn lower_component_value_to_gc(
  val : ComponentValue,
  ty : ValType,
  types : Array[TypeDef?],
  store : @runtime.Store,
  tables : (ResourceTable, ResourceTable),
  expected_storage : @types.StorageType?,
  core_instance : @runtime.ModuleInstance?,
  encoding : StringEncoding,
  gc_leases : Array[@runtime.GcRootLease],
) -> @types.Value raise ComponentRuntimeError {
  let (caller_table, callee_table) = tables
  match resolve_valtype(ty, types) {
    Prim(p) =>
      match (p, val) {
        (Bool, Bool(b)) => I32(if b { 1 } else { 0 })
        (S8, S8(n)) | (U8, U8(n)) =>
          if expected_storage == Some(Packed(I8)) {
            I32(n & 0xff)
          } else {
            I32(n)
          }
        (S16, S16(n)) | (U16, U16(n)) =>
          if expected_storage == Some(Packed(I16)) {
            I32(n & 0xffff)
          } else {
            I32(n)
          }
        (S32, S32(n)) | (U32, U32(n)) => I32(n)
        (S64, S64(n)) | (U64, U64(n)) => I64(n)
        (F32, F32(f)) => F32(f)
        (F64, F64(f)) => F64(f)
        (Char, Char(c)) => I32(c.to_int())
        (ErrorContext, ErrorContext(message)) =>
          ExternRef(callee_table.alloc_error_context(message))
        (String, String(_) | EncodedString(_, _, _) | GuestString(_)) => {
          guard expected_storage is Some(Val(vt)) &&
            concrete_gc_type_idx(vt) is Some(arr_idx) else {
            raise HostCallError("missing concrete GC array type for string")
          }
          let s = extract_component_string_text(val)
          let elem_storage = gc_array_elem_storage(arr_idx, core_instance)
          let use_utf16 = encoding == Utf16 || elem_storage == Some(Packed(I16))
          let elems : Array[@types.Value] = if use_utf16 {
            [
              for i in 0..<s.length() => {
                I32(s.code_unit_at(i).to_int() & 0xffff)
              }
            ]
          } else {
            let utf8 = @utf8.encode(s)
            [
              for b in utf8 => I32(b.to_int())
            ]
          }
          let ref_idx = store.alloc_array(
            arr_idx,
            elems,
            instance?=core_instance,
          ) catch {
            e => raise ComponentRuntimeError::from_core(e)
          }
          pin_gc_temp_value(store, ArrayRef(ref_idx), gc_leases)
        }
        _ => raise HostCallError("argument type mismatch")
      }
    TypeIdx(ti) =>
      match types.get(ti) {
        Some(Some(Flags(labels))) => {
          let nbits = labels.length()
          let raw = match val {
            U32(n) | S32(n) => n.reinterpret_as_uint()
            _ => raise HostCallError("argument type mismatch")
          }
          let masked = if nbits >= 32 {
            raw
          } else if nbits == 0 {
            0U
          } else {
            raw & ((1U << nbits) - 1U)
          }
          I32(masked.reinterpret_as_int())
        }
        Some(Some(Enum(labels))) => {
          let n = match val {
            U32(n) | S32(n) => n
            _ => raise HostCallError("argument type mismatch")
          }
          if n < 0 || n >= labels.length() {
            raise HostCallError("invalid variant discriminant")
          }
          I32(n)
        }
        Some(Some(Borrow(resource_tyidx))) => {
          let expected_type_id = match types.get(resource_tyidx) {
            Some(Some(ResourceType(id, _, _, _))) => id
            _ => raise HostCallError("unsupported param type")
          }
          let handle = match val {
            U32(h) | S32(h) => h
            _ => raise HostCallError("argument type mismatch")
          }
          match caller_table.get(handle) {
            Some(entry) =>
              if entry.type_id != expected_type_id {
                raise CanonCallError(
                  "handle index \{resource_handle_index_text(handle)} used with the wrong type",
                )
              } else {
                ExternRef(handle)
              }
            None =>
              raise CanonCallError(
                "lower borrow: unknown handle index \{resource_handle_index_text(handle)} in resource table \{caller_table.id}",
              )
          }
        }
        Some(Some(Own(resource_tyidx))) => {
          let expected_type_id = match types.get(resource_tyidx) {
            Some(Some(ResourceType(id, _, _, _))) => id
            _ => raise HostCallError("unsupported param type")
          }
          let handle = match val {
            U32(h) | S32(h) => h
            _ => raise HostCallError("argument type mismatch")
          }
          let entry = match caller_table.get(handle) {
            Some(e) => e
            None =>
              raise CanonCallError(
                "lower own: unknown handle index \{resource_handle_index_text(handle)} in resource table \{caller_table.id}",
              )
          }
          if entry.type_id != expected_type_id {
            raise CanonCallError(
              "handle index \{resource_handle_index_text(handle)} used with the wrong type",
            )
          }
          if !entry.own || entry.num_lends.val > 0 {
            raise CanonCallError("cannot remove owned resource while borrowed")
          }
          if caller_table.id == callee_table.id {
            ExternRef(handle)
          } else {
            caller_table.free(handle) |> ignore
            ExternRef(callee_table.alloc(entry))
          }
        }
        Some(Some(ResourceType(_, _, _, _)))
        | Some(Some(Stream(_)))
        | Some(Some(Future(_))) =>
          match val {
            U32(handle) | S32(handle) => ExternRef(handle)
            _ => raise HostCallError("argument type mismatch")
          }
        Some(Some(List(elem_ty))) => {
          guard val is List(items) else {
            raise HostCallError("argument type mismatch")
          }
          guard expected_storage is Some(Val(vt)) &&
            concrete_gc_type_idx(vt) is Some(arr_idx) else {
            raise HostCallError("missing concrete GC array type for list")
          }
          let elem_storage = core_instance.bind(inst => {
            if arr_idx >= 0 && arr_idx < inst.types.length() {
              match inst.types[arr_idx].composite {
                Array(a) => Some(a.element.storage_type)
                _ => None
              }
            } else {
              None
            }
          })
          let elems : Array[@types.Value] = [
            for item in items => {
              lower_component_value_to_gc(
                item, elem_ty, types, store, tables, elem_storage, core_instance,
                encoding, gc_leases,
              )
            }
          ]
          let ref_idx = store.alloc_array(
            arr_idx,
            elems,
            instance?=core_instance,
          ) catch {
            e => raise ComponentRuntimeError::from_core(e)
          }
          pin_gc_temp_value(store, ArrayRef(ref_idx), gc_leases)
        }
        Some(Some(FixedList(elem_ty, expected_len))) => {
          guard val is List(items) && items.length() == expected_len else {
            raise HostCallError("argument type mismatch")
          }
          guard expected_storage is Some(Val(vt)) &&
            concrete_gc_type_idx(vt) is Some(arr_idx) else {
            raise HostCallError("missing concrete GC array type for fixed-list")
          }
          let elem_storage = core_instance.bind(inst => {
            if arr_idx >= 0 && arr_idx < inst.types.length() {
              match inst.types[arr_idx].composite {
                Array(a) => Some(a.element.storage_type)
                _ => None
              }
            } else {
              None
            }
          })
          let elems : Array[@types.Value] = [
            for item in items => {
              lower_component_value_to_gc(
                item, elem_ty, types, store, tables, elem_storage, core_instance,
                encoding, gc_leases,
              )
            }
          ]
          let ref_idx = store.alloc_array(
            arr_idx,
            elems,
            instance?=core_instance,
          ) catch {
            e => raise ComponentRuntimeError::from_core(e)
          }
          pin_gc_temp_value(store, ArrayRef(ref_idx), gc_leases)
        }
        Some(Some(Record(fields))) => {
          guard val is Tuple(items) && items.length() == fields.length() else {
            raise HostCallError("argument type mismatch")
          }
          guard expected_storage is Some(Val(vt)) &&
            concrete_gc_type_idx(vt) is Some(struct_idx) else {
            raise HostCallError("missing concrete GC struct type for record")
          }
          let struct_fields = core_instance.bind(inst => {
            if struct_idx >= 0 && struct_idx < inst.types.length() {
              match inst.types[struct_idx].composite {
                Struct(s) => Some(s.fields)
                _ => None
              }
            } else {
              None
            }
          })
          let field_vals : Array[@types.Value] = []
          for i in 0..<fields.length() {
            let f_storage = struct_fields.bind(fs => {
              if i < fs.length() {
                Some(fs[i].storage_type)
              } else {
                None
              }
            })
            field_vals.push(
              lower_component_value_to_gc(
                items[i],
                fields[i].ty,
                types,
                store,
                tables,
                f_storage,
                core_instance,
                encoding,
                gc_leases,
              ),
            )
          }
          let ref_idx = store.alloc_struct(
            struct_idx,
            field_vals,
            instance?=core_instance,
          ) catch {
            e => raise ComponentRuntimeError::from_core(e)
          }
          pin_gc_temp_value(store, StructRef(ref_idx), gc_leases)
        }
        Some(Some(Tuple(tys))) => {
          guard val is Tuple(items) && items.length() == tys.length() else {
            raise HostCallError("argument type mismatch")
          }
          guard expected_storage is Some(Val(vt)) &&
            concrete_gc_type_idx(vt) is Some(struct_idx) else {
            raise HostCallError("missing concrete GC struct type for tuple")
          }
          let struct_fields = core_instance.bind(inst => {
            if struct_idx >= 0 && struct_idx < inst.types.length() {
              match inst.types[struct_idx].composite {
                Struct(s) => Some(s.fields)
                _ => None
              }
            } else {
              None
            }
          })
          let field_vals : Array[@types.Value] = []
          for i in 0..<tys.length() {
            let f_storage = struct_fields.bind(fs => {
              if i < fs.length() {
                Some(fs[i].storage_type)
              } else {
                None
              }
            })
            field_vals.push(
              lower_component_value_to_gc(
                items[i],
                tys[i],
                types,
                store,
                tables,
                f_storage,
                core_instance,
                encoding,
                gc_leases,
              ),
            )
          }
          let ref_idx = store.alloc_struct(
            struct_idx,
            field_vals,
            instance?=core_instance,
          ) catch {
            e => raise ComponentRuntimeError::from_core(e)
          }
          pin_gc_temp_value(store, StructRef(ref_idx), gc_leases)
        }
        Some(Some(Option(payload_ty))) =>
          lower_gc_sum_value(
            val,
            [None, Some(payload_ty)],
            types,
            store,
            tables,
            expected_storage,
            core_instance,
            encoding,
            gc_leases,
          )
        Some(Some(Result(ok_ty, err_ty))) =>
          lower_gc_sum_value(
            val,
            [ok_ty, err_ty],
            types,
            store,
            tables,
            expected_storage,
            core_instance,
            encoding,
            gc_leases,
          )
        Some(Some(Variant(vcases))) =>
          lower_gc_sum_value(
            val,
            [
              for c in vcases => c.ty
            ],
            types,
            store,
            tables,
            expected_storage,
            core_instance,
            encoding,
            gc_leases,
          )
        _ => raise HostCallError("unsupported GC canonical ABI value type")
      }
  }
}

///|
fn gc_storage_compatible(
  storage : @types.StorageType,
  ty : ValType,
  types : Array[TypeDef?],
  subtypes : ArrayView[@types.SubType],
  encoding : StringEncoding,
) -> Bool {
  let resolved = resolve_valtype(ty, types) catch { _ => return false }
  match resolved {
    Prim(Bool | S8 | U8) => storage == Packed(I8)
    Prim(S16 | U16) => storage == Packed(I16)
    other => {
      guard storage is Val(vt) else { return false }
      match other {
        Prim(Bool | S8 | U8 | S16 | U16 | S32 | U32 | Char) => vt == I32
        Prim(S64 | U64) => vt == I64
        Prim(F32) => vt == F32
        Prim(F64) => vt == F64
        Prim(ErrorContext) => vt == ExternRef || vt == RefExtern
        Prim(String) => {
          guard concrete_gc_type_idx(vt) is Some(idx) &&
            idx >= 0 &&
            idx < subtypes.length() &&
            subtypes[idx].composite is Array(a) else {
            return false
          }
          let expected_elem : @types.StorageType = if encoding == Utf16 {
            Packed(I16)
          } else {
            Packed(I8)
          }
          a.element.storage_type == expected_elem
        }
        TypeIdx(ti) =>
          match types.get(ti) {
            Some(Some(Flags(_))) | Some(Some(Enum(_))) => vt == I32
            Some(Some(Own(_)))
            | Some(Some(Borrow(_)))
            | Some(Some(ResourceType(_, _, _, _)))
            | Some(Some(Future(_)))
            | Some(Some(Stream(_))) => vt == ExternRef || vt == RefExtern
            Some(Some(List(elem))) | Some(Some(FixedList(elem, _))) => {
              guard concrete_gc_type_idx(vt) is Some(idx) &&
                idx >= 0 &&
                idx < subtypes.length() &&
                subtypes[idx].composite is Array(a) else {
                return false
              }
              gc_storage_compatible(
                a.element.storage_type,
                elem,
                types,
                subtypes,
                encoding,
              )
            }
            Some(Some(Record(fields))) => {
              guard concrete_gc_type_idx(vt) is Some(idx) &&
                idx >= 0 &&
                idx < subtypes.length() &&
                subtypes[idx].composite is Struct(s) &&
                s.fields.length() == fields.length() else {
                return false
              }
              for i in 0..<fields.length() {
                if !gc_storage_compatible(
                    s.fields[i].storage_type,
                    fields[i].ty,
                    types,
                    subtypes,
                    encoding,
                  ) {
                  return false
                }
              }
              true
            }
            Some(Some(Tuple(items))) => {
              guard concrete_gc_type_idx(vt) is Some(idx) &&
                idx >= 0 &&
                idx < subtypes.length() &&
                subtypes[idx].composite is Struct(s) &&
                s.fields.length() == items.length() else {
                return false
              }
              for i in 0..<items.length() {
                if !gc_storage_compatible(
                    s.fields[i].storage_type,
                    items[i],
                    types,
                    subtypes,
                    encoding,
                  ) {
                  return false
                }
              }
              true
            }
            Some(Some(Option(_)))
            | Some(Some(Result(_, _)))
            | Some(Some(Variant(_))) => {
              guard concrete_gc_type_idx(vt) is Some(idx) &&
                idx >= 0 &&
                idx < subtypes.length() &&
                subtypes[idx].composite is Struct(s) else {
                return false
              }
              s.fields.is_empty()
            }
            _ => false
          }
      }
    }
  }
}

///|
fn is_strict_canonical_subtype(
  actual_id : Int32,
  base_id : Int32,
  parents : Array[Int32],
) -> Bool {
  if actual_id < 0 || base_id < 0 || actual_id == base_id {
    return false
  }
  for cur = actual_id; cur >= 0 && cur < parents.length(); {
    let p = parents[cur]
    if p == base_id {
      return true
    }
    if p < 0 || p == cur {
      return false
    }
    continue p
  }
  false
}

///|
fn find_sum_cases_in_graph(
  subtypes : ArrayView[@types.SubType],
  rec_groups : ArrayView[Int32],
  canonical_ids : ArrayView[Int32],
  parents : Array[Int32],
  base_canonical_id : Int32,
  case_payload_tys : Array[ValType?],
  types : Array[TypeDef?],
  encoding : StringEncoding,
  preferred_local_supertype~ : Int32? = None,
  preferred_rec_group~ : Int32? = None,
) -> Array[(Int32, @types.StorageType?)]? {
  let num_cases = case_payload_tys.length()
  fn rec_group_end(start : Int32) -> Int32 {
    let mut g_end = start + 1
    if !rec_groups.is_empty() && start < rec_groups.length() {
      let gid = rec_groups[start]
      while g_end < subtypes.length() &&
            g_end < rec_groups.length() &&
            rec_groups[g_end] == gid {
        g_end += 1
      }
    }
    g_end
  }

  fn match_complete_group(
    g_start : Int32,
    g_end : Int32,
  ) -> Array[(Int32, @types.StorageType?)]? {
    if g_end - g_start != num_cases {
      return None
    }
    let out : Array[(Int32, @types.StorageType?)] = []
    for c in 0..<num_cases {
      let tidx = g_start + c
      guard subtypes[tidx].composite is Struct(cs) else { return None }
      match case_payload_tys[c] {
        None => {
          if !cs.fields.is_empty() {
            return None
          }
          out.push((tidx, None))
        }
        Some(pty) => {
          if cs.fields.length() != 1 ||
            !gc_storage_compatible(
              cs.fields[0].storage_type,
              pty,
              types,
              subtypes,
              encoding,
            ) {
            return None
          }
          out.push((tidx, Some(cs.fields[0].storage_type)))
        }
      }
    }
    Some(out)
  }

  if preferred_local_supertype is Some(local_base_idx) {
    let mut i = 0
    while i < subtypes.length() {
      let g_end = rec_group_end(i)
      if g_end - i == num_cases {
        let mut all_sub = true
        for t in i..<g_end {
          if !subtypes[t].supertypes.contains(local_base_idx) {
            all_sub = false
            break
          }
        }
        if all_sub && match_complete_group(i, g_end) is Some(res) {
          return Some(res)
        }
      }
      i = g_end
    }
  }

  if preferred_rec_group is Some(target_gid) && !rec_groups.is_empty() {
    let mut i = 0
    while i < subtypes.length() {
      let g_end = rec_group_end(i)
      if i < rec_groups.length() && rec_groups[i] == target_gid {
        if g_end - i == num_cases {
          let mut all_sub = true
          for t in i..<g_end {
            if t >= canonical_ids.length() ||
              !is_strict_canonical_subtype(
                canonical_ids[t],
                base_canonical_id,
                parents,
              ) {
              all_sub = false
              break
            }
          }
          if all_sub && match_complete_group(i, g_end) is Some(res) {
            return Some(res)
          }
        }
        break
      }
      i = g_end
    }
  }

  let mut i = 0
  while i < subtypes.length() {
    let g_end = rec_group_end(i)
    if g_end - i == num_cases {
      let mut all_sub = true
      for t in i..<g_end {
        if t >= canonical_ids.length() ||
          !is_strict_canonical_subtype(
            canonical_ids[t],
            base_canonical_id,
            parents,
          ) {
          all_sub = false
          break
        }
      }
      if all_sub && match_complete_group(i, g_end) is Some(res) {
        return Some(res)
      }
    }
    i = g_end
  }
  None
}

///|
fn append_synthesized_gc_storage_type(
  ty : ValType,
  types : Array[TypeDef?],
  encoding : StringEncoding,
  builder_types : Array[@types.SubType],
  builder_groups : Array[Int32],
  next_gid : Ref[Int32],
) -> @types.StorageType raise ComponentRuntimeError {
  fn push_singleton(st : @types.SubType) -> Int32 {
    let idx = builder_types.length()
    let gid = next_gid.val
    next_gid.val += 1
    builder_types.push(st)
    builder_groups.push(gid)
    idx
  }

  fn push_sum(
    case_tys : Array[ValType?],
  ) -> @types.StorageType raise ComponentRuntimeError {
    let base_idx = push_singleton({
      final_: false,
      supertypes: [],
      composite: Struct({ fields: [], }),
    })
    let field_storages : Array[@types.StorageType?] = []
    for opt_pty in case_tys {
      match opt_pty {
        None => field_storages.push(None)
        Some(pty) =>
          field_storages.push(
            Some(
              append_synthesized_gc_storage_type(
                pty, types, encoding, builder_types, builder_groups, next_gid,
              ),
            ),
          )
      }
    }
    let cases_gid = next_gid.val
    next_gid.val += 1
    for c in 0..<case_tys.length() {
      let fields : ReadOnlyArray[@types.FieldType] = match field_storages[c] {
        None => []
        Some(st) => [{ storage_type: st, mutable: false, }]
      }
      builder_types.push({
        final_: true,
        supertypes: [base_idx],
        composite: Struct({ fields, }),
      })
      builder_groups.push(cases_gid)
    }
    Val(RefStruct(base_idx))
  }

  match resolve_valtype(ty, types) {
    Prim(Bool | S8 | U8) => Packed(I8)
    Prim(S16 | U16) => Packed(I16)
    Prim(S32 | U32 | Char) => Val(I32)
    Prim(S64 | U64) => Val(I64)
    Prim(F32) => Val(F32)
    Prim(F64) => Val(F64)
    Prim(ErrorContext) => Val(ExternRef)
    Prim(String) => {
      let elem_st : @types.StorageType = if encoding == Utf16 {
        Packed(I16)
      } else {
        Packed(I8)
      }
      let arr_idx = push_singleton(
        @types.SubType::simple(
          Array({ element: { storage_type: elem_st, mutable: false, }, }),
        ),
      )
      Val(RefArray(arr_idx))
    }
    TypeIdx(ti) =>
      match types.get(ti) {
        Some(Some(Flags(_))) | Some(Some(Enum(_))) => Val(I32)
        Some(Some(Own(_)))
        | Some(Some(Borrow(_)))
        | Some(Some(ResourceType(_, _, _, _)))
        | Some(Some(Future(_)))
        | Some(Some(Stream(_))) => Val(ExternRef)
        Some(Some(List(elem))) | Some(Some(FixedList(elem, _))) => {
          let elem_st = append_synthesized_gc_storage_type(
            elem, types, encoding, builder_types, builder_groups, next_gid,
          )
          let arr_idx = push_singleton(
            @types.SubType::simple(
              Array({ element: { storage_type: elem_st, mutable: false, }, }),
            ),
          )
          Val(RefArray(arr_idx))
        }
        Some(Some(Record(fields))) => {
          let fs : Array[@types.FieldType] = []
          for f in fields {
            let fst = append_synthesized_gc_storage_type(
              f.ty,
              types,
              encoding,
              builder_types,
              builder_groups,
              next_gid,
            )
            fs.push({ storage_type: fst, mutable: false, })
          }
          let s_idx = push_singleton(
            @types.SubType::simple(
              Struct({ fields: ReadOnlyArray::from_array(fs), }),
            ),
          )
          Val(RefStruct(s_idx))
        }
        Some(Some(Tuple(items))) => {
          let fs : Array[@types.FieldType] = []
          for item in items {
            let fst = append_synthesized_gc_storage_type(
              item, types, encoding, builder_types, builder_groups, next_gid,
            )
            fs.push({ storage_type: fst, mutable: false, })
          }
          let s_idx = push_singleton(
            @types.SubType::simple(
              Struct({ fields: ReadOnlyArray::from_array(fs), }),
            ),
          )
          Val(RefStruct(s_idx))
        }
        Some(Some(Option(inner))) => push_sum([None, Some(inner)])
        Some(Some(Result(ok_ty, err_ty))) => push_sum([ok_ty, err_ty])
        Some(Some(Variant(vcases))) => push_sum([ for c in vcases => c.ty ])
        _ => raise HostCallError("unsupported GC canonical ABI value type")
      }
  }
}

///|
fn synthesize_gc_sum_carrier(
  store : @runtime.Store,
  base_inst : @runtime.ModuleInstance,
  base_idx : Int32,
  case_payload_tys : Array[ValType?],
  types : Array[TypeDef?],
  encoding : StringEncoding,
) -> (@runtime.ModuleInstance, Array[(Int32, @types.StorageType?)]) raise ComponentRuntimeError {
  let mut prefix_end = base_idx + 1
  if !base_inst.type_rec_groups.is_empty() &&
    base_idx < base_inst.type_rec_groups.length() {
    let base_gid = base_inst.type_rec_groups[base_idx]
    while prefix_end < base_inst.types.length() &&
          prefix_end < base_inst.type_rec_groups.length() &&
          base_inst.type_rec_groups[prefix_end] == base_gid {
      prefix_end += 1
    }
  }
  let builder_types : Array[@types.SubType] = [
    for i in 0..<prefix_end => base_inst.types[i]
  ]
  let builder_groups : Array[Int32] = []
  let mut max_gid = -1
  if base_inst.type_rec_groups.is_empty() {
    for i in 0..<prefix_end {
      builder_groups.push(i)
      max_gid = i
    }
  } else {
    for i in 0..<prefix_end {
      let g = if i < base_inst.type_rec_groups.length() {
        base_inst.type_rec_groups[i]
      } else {
        max_gid + 1
      }
      builder_groups.push(g)
      if g > max_gid {
        max_gid = g
      }
    }
  }
  let next_gid : Ref[Int32] = Ref(max_gid + 1)
  let field_storages : Array[@types.StorageType?] = []
  for opt_pty in case_payload_tys {
    match opt_pty {
      None => field_storages.push(None)
      Some(pty) =>
        field_storages.push(
          Some(
            append_synthesized_gc_storage_type(
              pty, types, encoding, builder_types, builder_groups, next_gid,
            ),
          ),
        )
    }
  }
  let cases_gid = next_gid.val
  next_gid.val += 1
  let cases_out : Array[(Int32, @types.StorageType?)] = []
  for c in 0..<case_payload_tys.length() {
    let c_idx = builder_types.length()
    let fields : ReadOnlyArray[@types.FieldType] = match field_storages[c] {
      None => []
      Some(st) => [{ storage_type: st, mutable: false, }]
    }
    builder_types.push({
      final_: true,
      supertypes: [base_idx],
      composite: Struct({ fields, }),
    })
    builder_groups.push(cases_gid)
    cases_out.push((c_idx, field_storages[c]))
  }
  let carrier = store.type_carrier_instance(
    ReadOnlyArray::from_array(builder_types),
    type_rec_groups=ReadOnlyArray::from_array(builder_groups),
  ) catch {
    e => raise ComponentRuntimeError::from_core(e)
  }
  (carrier, cases_out)
}

///|
fn validate_discarded_gc_payload(
  val : ComponentValue,
  ty : ValType,
  types : Array[TypeDef?],
  tables : (ResourceTable, ResourceTable),
) -> Unit raise ComponentRuntimeError {
  let (caller_table, callee_table) = tables
  match resolve_valtype(ty, types) {
    Prim(p) =>
      match (p, val) {
        (Bool, Bool(_))
        | (S8, S8(_))
        | (U8, U8(_))
        | (S16, S16(_))
        | (U16, U16(_))
        | (S32, S32(_))
        | (U32, U32(_))
        | (S64, S64(_))
        | (U64, U64(_))
        | (F32, F32(_))
        | (F64, F64(_))
        | (Char, Char(_)) => ()
        (ErrorContext, ErrorContext(message)) =>
          callee_table.alloc_error_context(message) |> ignore
        (String, String(_) | EncodedString(_, _, _) | GuestString(_)) =>
          extract_component_string_text(val) |> ignore
        _ => raise HostCallError("argument type mismatch")
      }
    TypeIdx(ti) =>
      match types.get(ti) {
        Some(Some(Flags(_))) =>
          match val {
            U32(_) | S32(_) => ()
            _ => raise HostCallError("argument type mismatch")
          }
        Some(Some(Enum(labels))) => {
          let n = match val {
            U32(n) | S32(n) => n
            _ => raise HostCallError("argument type mismatch")
          }
          if n < 0 || n >= labels.length() {
            raise HostCallError("invalid variant discriminant")
          }
        }
        Some(Some(Borrow(resource_tyidx))) => {
          let expected_type_id = match types.get(resource_tyidx) {
            Some(Some(ResourceType(id, _, _, _))) => id
            _ => raise HostCallError("unsupported param type")
          }
          let handle = match val {
            U32(h) | S32(h) => h
            _ => raise HostCallError("argument type mismatch")
          }
          match caller_table.get(handle) {
            Some(entry) =>
              if entry.type_id != expected_type_id {
                raise CanonCallError(
                  "handle index \{resource_handle_index_text(handle)} used with the wrong type",
                )
              }
            None =>
              raise CanonCallError(
                "lower borrow: unknown handle index \{resource_handle_index_text(handle)} in resource table \{caller_table.id}",
              )
          }
        }
        Some(Some(Own(resource_tyidx))) => {
          let expected_type_id = match types.get(resource_tyidx) {
            Some(Some(ResourceType(id, _, _, _))) => id
            _ => raise HostCallError("unsupported param type")
          }
          let handle = match val {
            U32(h) | S32(h) => h
            _ => raise HostCallError("argument type mismatch")
          }
          let entry = match caller_table.get(handle) {
            Some(e) => e
            None =>
              raise CanonCallError(
                "lower own: unknown handle index \{resource_handle_index_text(handle)} in resource table \{caller_table.id}",
              )
          }
          if entry.type_id != expected_type_id {
            raise CanonCallError(
              "handle index \{resource_handle_index_text(handle)} used with the wrong type",
            )
          }
          if !entry.own || entry.num_lends.val > 0 {
            raise CanonCallError("cannot remove owned resource while borrowed")
          }
          if caller_table.id != callee_table.id {
            caller_table.free(handle) |> ignore
            callee_table.alloc(entry) |> ignore
          }
        }
        Some(Some(ResourceType(_, _, _, _)))
        | Some(Some(Stream(_)))
        | Some(Some(Future(_))) =>
          match val {
            U32(_) | S32(_) => ()
            _ => raise HostCallError("argument type mismatch")
          }
        Some(Some(List(elem_ty))) => {
          guard val is List(items) else {
            raise HostCallError("argument type mismatch")
          }
          for item in items {
            validate_discarded_gc_payload(item, elem_ty, types, tables)
          }
        }
        Some(Some(FixedList(elem_ty, expected_len))) => {
          guard val is List(items) && items.length() == expected_len else {
            raise HostCallError("argument type mismatch")
          }
          for item in items {
            validate_discarded_gc_payload(item, elem_ty, types, tables)
          }
        }
        Some(Some(Record(fields))) => {
          guard val is Tuple(items) && items.length() == fields.length() else {
            raise HostCallError("argument type mismatch")
          }
          for i in 0..<fields.length() {
            validate_discarded_gc_payload(items[i], fields[i].ty, types, tables)
          }
        }
        Some(Some(Tuple(tys))) => {
          guard val is Tuple(items) && items.length() == tys.length() else {
            raise HostCallError("argument type mismatch")
          }
          for i in 0..<tys.length() {
            validate_discarded_gc_payload(items[i], tys[i], types, tables)
          }
        }
        Some(Some(Option(payload_ty))) => {
          guard val is Variant(tag, inner_opt) else {
            raise HostCallError("argument type mismatch")
          }
          match (tag, inner_opt) {
            (0, None) => ()
            (1, Some(inner_val)) =>
              validate_discarded_gc_payload(
                inner_val, payload_ty, types, tables,
              )
            (0, Some(_)) | (1, None) =>
              raise HostCallError("argument type mismatch")
            _ => raise HostCallError("invalid variant discriminant")
          }
        }
        Some(Some(Result(ok_ty, err_ty))) => {
          guard val is Variant(tag, inner_opt) else {
            raise HostCallError("argument type mismatch")
          }
          if tag != 0 && tag != 1 {
            raise HostCallError("invalid variant discriminant")
          }
          let expected_pty = if tag == 0 { ok_ty } else { err_ty }
          match (expected_pty, inner_opt) {
            (None, None) => ()
            (Some(pty), Some(inner_val)) =>
              validate_discarded_gc_payload(inner_val, pty, types, tables)
            _ => raise HostCallError("argument type mismatch")
          }
        }
        Some(Some(Variant(vcases))) => {
          guard val is Variant(tag, inner_opt) else {
            raise HostCallError("argument type mismatch")
          }
          if tag < 0 || tag >= vcases.length() {
            raise HostCallError("invalid variant discriminant")
          }
          match (vcases[tag].ty, inner_opt) {
            (None, None) => ()
            (Some(pty), Some(inner_val)) =>
              validate_discarded_gc_payload(inner_val, pty, types, tables)
            _ => raise HostCallError("argument type mismatch")
          }
        }
        _ => raise HostCallError("unsupported GC canonical ABI value type")
      }
  }
}

///|
fn lower_gc_sum_value(
  val : ComponentValue,
  case_payload_tys : Array[ValType?],
  types : Array[TypeDef?],
  store : @runtime.Store,
  tables : (ResourceTable, ResourceTable),
  expected_storage : @types.StorageType?,
  core_instance : @runtime.ModuleInstance?,
  encoding : StringEncoding,
  gc_leases : Array[@runtime.GcRootLease],
) -> @types.Value raise ComponentRuntimeError {
  guard val is Variant(tag, payload_opt) else {
    raise HostCallError("argument type mismatch")
  }
  if tag < 0 || tag >= case_payload_tys.length() {
    raise HostCallError("invalid variant discriminant")
  }
  match (case_payload_tys[tag], payload_opt) {
    (None, Some(_)) | (Some(_), None) =>
      raise HostCallError("argument type mismatch")
    _ => ()
  }
  guard expected_storage is Some(Val(vt)) &&
    concrete_gc_type_idx(vt) is Some(base_idx) &&
    core_instance is Some(base_inst) &&
    base_idx >= 0 &&
    base_idx < base_inst.types.length() else {
    raise HostCallError("missing concrete GC struct type for sum value")
  }
  let base_cids = store.native_type_indices(base_inst)
  guard base_idx < base_cids.length() else {
    raise HostCallError("missing canonical GC type identity for sum value")
  }
  let base_cid = base_cids[base_idx]
  let parents = store.native_type_parents()

  if find_sum_cases_in_graph(
      base_inst.types[:],
      base_inst.type_rec_groups[:],
      base_cids[:],
      parents,
      base_cid,
      case_payload_tys,
      types,
      encoding,
      preferred_local_supertype=Some(base_idx),
    )
    is Some(local_cases) {
    let (case_idx, f_storage) = local_cases[tag]
    let field_vals : Array[@types.Value] = match
      (case_payload_tys[tag], payload_opt) {
      (Some(pty), Some(pval)) =>
        [
          lower_component_value_to_gc(
            pval,
            pty,
            types,
            store,
            tables,
            f_storage,
            Some(base_inst),
            encoding,
            gc_leases,
          ),
        ]
      _ => []
    }
    let ref_idx = store.alloc_struct(case_idx, field_vals, instance=base_inst) catch {
      e => raise ComponentRuntimeError::from_core(e)
    }
    return pin_gc_temp_value(store, StructRef(ref_idx), gc_leases)
  }

  if base_inst.types[base_idx].final_ {
    if (case_payload_tys[tag], payload_opt) is (Some(pty), Some(pval)) {
      validate_discarded_gc_payload(pval, pty, types, tables)
    }
    let ref_idx = store.alloc_struct(base_idx, [], instance=base_inst) catch {
      e => raise ComponentRuntimeError::from_core(e)
    }
    return pin_gc_temp_value(store, StructRef(ref_idx), gc_leases)
  }

  let total_instances = store.instance_count()
  for k in 0..<total_instances {
    let cand_inst = store.get_instance(k) catch { _ => continue }
    let cand_cids = store.native_type_indices(cand_inst)
    let refreshed_parents = store.native_type_parents()
    if find_sum_cases_in_graph(
        cand_inst.types[:],
        cand_inst.type_rec_groups[:],
        cand_cids[:],
        refreshed_parents,
        base_cid,
        case_payload_tys,
        types,
        encoding,
      )
      is Some(found_cases) {
      let (case_idx, f_storage) = found_cases[tag]
      let field_vals : Array[@types.Value] = match
        (case_payload_tys[tag], payload_opt) {
        (Some(pty), Some(pval)) =>
          [
            lower_component_value_to_gc(
              pval,
              pty,
              types,
              store,
              tables,
              f_storage,
              Some(cand_inst),
              encoding,
              gc_leases,
            ),
          ]
        _ => []
      }
      let ref_idx = store.alloc_struct(case_idx, field_vals, instance=cand_inst) catch {
        e => raise ComponentRuntimeError::from_core(e)
      }
      return pin_gc_temp_value(store, StructRef(ref_idx), gc_leases)
    }
  }

  let (carrier, synth_cases) = synthesize_gc_sum_carrier(
    store, base_inst, base_idx, case_payload_tys, types, encoding,
  )
  let (case_idx, f_storage) = synth_cases[tag]
  let field_vals : Array[@types.Value] = match
    (case_payload_tys[tag], payload_opt) {
    (Some(pty), Some(pval)) =>
      [
        lower_component_value_to_gc(
          pval,
          pty,
          types,
          store,
          tables,
          f_storage,
          Some(carrier),
          encoding,
          gc_leases,
        ),
      ]
    _ => []
  }
  let ref_idx = store.alloc_struct(case_idx, field_vals, instance=carrier) catch {
    e => raise ComponentRuntimeError::from_core(e)
  }
  pin_gc_temp_value(store, StructRef(ref_idx), gc_leases)
}

///|
fn decode_utf16_gc_array(
  store : @runtime.Store,
  arr_idx : Int32,
  len : Int32,
) -> String raise ComponentRuntimeError {
  let sb = StringBuilder()
  let mut i = 0
  while i < len {
    let elem = store.array_get(arr_idx, i) catch {
      e => raise ComponentRuntimeError::from_core(e)
    }
    guard elem is I32(raw) else { raise HostCallError("type mismatch") }
    let u = raw & 0xffff
    i += 1
    if u >= 0xD800 && u <= 0xDBFF {
      if i >= len {
        raise CanonCallError("invalid utf-16")
      }
      let next_elem = store.array_get(arr_idx, i) catch {
        e => raise ComponentRuntimeError::from_core(e)
      }
      guard next_elem is I32(raw2) else { raise HostCallError("type mismatch") }
      let u2 = raw2 & 0xffff
      if u2 < 0xDC00 || u2 > 0xDFFF {
        raise CanonCallError("invalid utf-16")
      }
      i += 1
      let cp = 0x10000 + ((u - 0xD800) << 10) + (u2 - 0xDC00)
      match cp.to_char() {
        Some(ch) => sb.write_char(ch)
        None => raise CanonCallError("invalid utf-16")
      }
    } else if u >= 0xDC00 && u <= 0xDFFF {
      raise CanonCallError("invalid utf-16")
    } else {
      match u.to_char() {
        Some(ch) => sb.write_char(ch)
        None => raise CanonCallError("invalid utf-16")
      }
    }
  }
  sb.to_string()
}

///|
fn lift_gc_sum_value(
  core_val : @types.Value,
  case_payload_tys : Array[ValType?],
  types : Array[TypeDef?],
  store : @runtime.Store,
  resource_table : ResourceTable,
  encoding : StringEncoding,
  budget : CanonicalCopyBudget,
  expected_base_canonical_id : Int32?,
) -> ComponentValue raise ComponentRuntimeError {
  guard core_val is StructRef(ref_idx) else {
    raise HostCallError("type mismatch")
  }
  guard store.gc_reference_type_graph(ref_idx)
    is Some((g_types, g_groups, g_cids, actual_tidx)) &&
    actual_tidx >= 0 &&
    actual_tidx < g_cids.length() else {
    raise CanonCallError("unrecognized GC reference type in variant lift")
  }
  let parents = store.native_type_parents()
  let actual_cid = g_cids[actual_tidx]
  let base_cid = match expected_base_canonical_id {
    Some(bcid) => {
      if !is_strict_canonical_subtype(actual_cid, bcid, parents) {
        raise CanonCallError(
          "GC sum value is not a case subtype of expected base struct",
        )
      }
      bcid
    }
    None =>
      if actual_cid >= 0 &&
        actual_cid < parents.length() &&
        parents[actual_cid] >= 0 {
        parents[actual_cid]
      } else {
        raise CanonCallError("GC sum value has no declared base supertype")
      }
  }
  let pref_gid = if !g_groups.is_empty() && actual_tidx < g_groups.length() {
    Some(g_groups[actual_tidx])
  } else {
    None
  }
  guard find_sum_cases_in_graph(
      g_types,
      g_groups,
      g_cids,
      parents,
      base_cid,
      case_payload_tys,
      types,
      encoding,
      preferred_rec_group=pref_gid,
    )
    is Some(matched_cases) else {
    raise CanonCallError("GC sum value does not match expected case rec group")
  }
  let mut found_tag = -1
  let mut found_storage : @types.StorageType? = None
  for c in 0..<matched_cases.length() {
    let (c_tidx, f_st) = matched_cases[c]
    if c_tidx >= 0 && c_tidx < g_cids.length() && g_cids[c_tidx] == actual_cid {
      found_tag = c
      found_storage = f_st
      break
    }
  }
  if found_tag < 0 {
    raise CanonCallError("GC sum value did not match any variant case")
  }
  budget.consume(1, 32)
  match case_payload_tys[found_tag] {
    None => Variant(found_tag, None)
    Some(pty) => {
      let fv = store.struct_get(ref_idx, 0) catch {
        e => raise ComponentRuntimeError::from_core(e)
      }
      let nested_base_cid = match found_storage {
        Some(Val(vt)) =>
          concrete_gc_type_idx(vt).bind(tidx => {
            if tidx >= 0 && tidx < g_cids.length() {
              Some(g_cids[tidx])
            } else {
              None
            }
          })
        _ => None
      }
      let payload = lift_component_value_from_gc(
        fv,
        pty,
        types,
        store,
        resource_table,
        encoding,
        budget,
        expected_base_canonical_id=nested_base_cid,
      )
      Variant(found_tag, Some(payload))
    }
  }
}

///|
fn lift_component_value_from_gc(
  core_val : @types.Value,
  ty : ValType,
  types : Array[TypeDef?],
  store : @runtime.Store,
  resource_table : ResourceTable,
  encoding : StringEncoding,
  budget : CanonicalCopyBudget,
  expected_base_canonical_id~ : Int32? = None,
) -> ComponentValue raise ComponentRuntimeError {
  if core_val is Null {
    raise CanonCallError("null GC reference passed across canonical boundary")
  }
  match resolve_valtype(ty, types) {
    Prim(p) =>
      match p {
        String => {
          guard core_val is ArrayRef(arr_idx) else {
            raise HostCallError("type mismatch")
          }
          let len = store.array_len(arr_idx) catch {
            e => raise ComponentRuntimeError::from_core(e)
          }
          if encoding == Utf16 {
            budget.consume(len, 2)
            String(decode_utf16_gc_array(store, arr_idx, len))
          } else {
            budget.consume(len, 1)
            let bytes : FixedArray[Byte] = FixedArray::make(len, b'\x00')
            for i in 0..<len {
              let elem = store.array_get(arr_idx, i) catch {
                e => raise ComponentRuntimeError::from_core(e)
              }
              guard elem is I32(b) else { raise HostCallError("type mismatch") }
              bytes[i] = (b & 0xff).to_byte()
            }
            let decoded = @utf8.decode(
              Bytes::from_array(bytes),
              ignore_bom=false,
            ) catch {
              _ => raise CanonCallError("invalid utf-8")
            }
            String(decoded)
          }
        }
        ErrorContext => {
          guard core_val is ExternRef(handle) else {
            raise HostCallError("type mismatch")
          }
          guard resource_table.error_contexts.get(handle) is Some(message) else {
            raise CanonCallError("unknown handle index \{handle}")
          }
          ErrorContext(message)
        }
        _ =>
          match (p, core_val) {
            (Bool, I32(n)) => Bool(n != 0)
            (S8, I32(n)) => S8(trunc_s8(n))
            (U8, I32(n)) => U8(trunc_u8(n))
            (S16, I32(n)) => S16(trunc_s16(n))
            (U16, I32(n)) => U16(trunc_u16(n))
            (S32, I32(n)) => S32(n)
            (U32, I32(n)) => U32(trunc_u32(n))
            (Char, I32(n)) => Char(char_from_canon_i32(n))
            (S64, I64(n)) => S64(n)
            (U64, I64(n)) => U64(n)
            (F32, F32(f)) => F32(f)
            (F64, F64(f)) => F64(f)
            _ => raise HostCallError("type mismatch")
          }
      }
    TypeIdx(ti) =>
      match types.get(ti) {
        Some(Some(Flags(labels))) => {
          guard core_val is I32(n) else { raise HostCallError("type mismatch") }
          let nbits = labels.length()
          let raw = n.reinterpret_as_uint()
          let masked = if nbits >= 32 {
            raw
          } else if nbits == 0 {
            0U
          } else {
            raw & ((1U << nbits) - 1U)
          }
          U32(masked.reinterpret_as_int())
        }
        Some(Some(Enum(labels))) => {
          guard core_val is I32(n) else { raise HostCallError("type mismatch") }
          if n < 0 || n >= labels.length() {
            raise CanonCallError("invalid variant discriminant")
          }
          U32(n)
        }
        Some(Some(Own(_)))
        | Some(Some(Borrow(_)))
        | Some(Some(ResourceType(_, _, _, _)))
        | Some(Some(Stream(_)))
        | Some(Some(Future(_))) => {
          guard core_val is ExternRef(handle) else {
            raise HostCallError("type mismatch")
          }
          U32(handle)
        }
        Some(Some(List(elem_ty))) => {
          guard core_val is ArrayRef(arr_idx) else {
            raise HostCallError("type mismatch")
          }
          let elem_base_cid = match store.gc_reference_type_graph(arr_idx) {
            Some((g_types, _, g_cids, a_tidx)) =>
              if a_tidx >= 0 &&
                a_tidx < g_types.length() &&
                g_types[a_tidx].composite is Array(a) &&
                a.element.storage_type is Val(vt) &&
                concrete_gc_type_idx(vt) is Some(etidx) &&
                etidx >= 0 &&
                etidx < g_cids.length() {
                Some(g_cids[etidx])
              } else {
                None
              }
            None => None
          }
          let len = store.array_len(arr_idx) catch {
            e => raise ComponentRuntimeError::from_core(e)
          }
          budget.consume(len, 32)
          let items : Array[ComponentValue] = []
          for i in 0..<len {
            let elem = store.array_get(arr_idx, i) catch {
              e => raise ComponentRuntimeError::from_core(e)
            }
            items.push(
              lift_component_value_from_gc(
                elem,
                elem_ty,
                types,
                store,
                resource_table,
                encoding,
                budget,
                expected_base_canonical_id=elem_base_cid,
              ),
            )
          }
          List(items)
        }
        Some(Some(FixedList(elem_ty, expected_len))) => {
          guard core_val is ArrayRef(arr_idx) else {
            raise HostCallError("type mismatch")
          }
          let elem_base_cid = match store.gc_reference_type_graph(arr_idx) {
            Some((g_types, _, g_cids, a_tidx)) =>
              if a_tidx >= 0 &&
                a_tidx < g_types.length() &&
                g_types[a_tidx].composite is Array(a) &&
                a.element.storage_type is Val(vt) &&
                concrete_gc_type_idx(vt) is Some(etidx) &&
                etidx >= 0 &&
                etidx < g_cids.length() {
                Some(g_cids[etidx])
              } else {
                None
              }
            None => None
          }
          let len = store.array_len(arr_idx) catch {
            e => raise ComponentRuntimeError::from_core(e)
          }
          if len != expected_len {
            raise CanonCallError("fixed-list length mismatch")
          }
          budget.consume(len, 32)
          let items : Array[ComponentValue] = []
          for i in 0..<len {
            let elem = store.array_get(arr_idx, i) catch {
              e => raise ComponentRuntimeError::from_core(e)
            }
            items.push(
              lift_component_value_from_gc(
                elem,
                elem_ty,
                types,
                store,
                resource_table,
                encoding,
                budget,
                expected_base_canonical_id=elem_base_cid,
              ),
            )
          }
          List(items)
        }
        Some(Some(Record(fields))) => {
          guard core_val is StructRef(struct_idx) else {
            raise HostCallError("type mismatch")
          }
          let graph_info = store.gc_reference_type_graph(struct_idx)
          budget.consume(fields.length(), 32)
          let items : Array[ComponentValue] = []
          for i in 0..<fields.length() {
            let field_base_cid = match graph_info {
              Some((g_types, _, g_cids, s_tidx)) =>
                if s_tidx >= 0 &&
                  s_tidx < g_types.length() &&
                  g_types[s_tidx].composite is Struct(s) &&
                  i < s.fields.length() &&
                  s.fields[i].storage_type is Val(vt) &&
                  concrete_gc_type_idx(vt) is Some(ftidx) &&
                  ftidx >= 0 &&
                  ftidx < g_cids.length() {
                  Some(g_cids[ftidx])
                } else {
                  None
                }
              None => None
            }
            let fv = store.struct_get(struct_idx, i) catch {
              e => raise ComponentRuntimeError::from_core(e)
            }
            items.push(
              lift_component_value_from_gc(
                fv,
                fields[i].ty,
                types,
                store,
                resource_table,
                encoding,
                budget,
                expected_base_canonical_id=field_base_cid,
              ),
            )
          }
          Tuple(items)
        }
        Some(Some(Tuple(tys))) => {
          guard core_val is StructRef(struct_idx) else {
            raise HostCallError("type mismatch")
          }
          let graph_info = store.gc_reference_type_graph(struct_idx)
          budget.consume(tys.length(), 32)
          let items : Array[ComponentValue] = []
          for i in 0..<tys.length() {
            let field_base_cid = match graph_info {
              Some((g_types, _, g_cids, s_tidx)) =>
                if s_tidx >= 0 &&
                  s_tidx < g_types.length() &&
                  g_types[s_tidx].composite is Struct(s) &&
                  i < s.fields.length() &&
                  s.fields[i].storage_type is Val(vt) &&
                  concrete_gc_type_idx(vt) is Some(ftidx) &&
                  ftidx >= 0 &&
                  ftidx < g_cids.length() {
                  Some(g_cids[ftidx])
                } else {
                  None
                }
              None => None
            }
            let fv = store.struct_get(struct_idx, i) catch {
              e => raise ComponentRuntimeError::from_core(e)
            }
            items.push(
              lift_component_value_from_gc(
                fv,
                tys[i],
                types,
                store,
                resource_table,
                encoding,
                budget,
                expected_base_canonical_id=field_base_cid,
              ),
            )
          }
          Tuple(items)
        }
        Some(Some(Option(payload_ty))) =>
          lift_gc_sum_value(
            core_val,
            [None, Some(payload_ty)],
            types,
            store,
            resource_table,
            encoding,
            budget,
            expected_base_canonical_id,
          )
        Some(Some(Result(ok_ty, err_ty))) =>
          lift_gc_sum_value(
            core_val,
            [ok_ty, err_ty],
            types,
            store,
            resource_table,
            encoding,
            budget,
            expected_base_canonical_id,
          )
        Some(Some(Variant(vcases))) =>
          lift_gc_sum_value(
            core_val,
            [
              for c in vcases => c.ty
            ],
            types,
            store,
            resource_table,
            encoding,
            budget,
            expected_base_canonical_id,
          )
        _ => raise HostCallError("unsupported GC canonical ABI value type")
      }
  }
}

///|
fn component_args_to_core(
  args : Array[ComponentValue],
  func_type : FuncType,
  types : Array[TypeDef?],
  resources : CanonResources,
  store : @runtime.Store,
  caller_table : ResourceTable,
  callee_table : ResourceTable,
  core_instance? : @runtime.ModuleInstance,
  core_func_type? : @types.FuncType,
) -> Array[@types.Value] raise ComponentRuntimeError {
  if resources.gc_abi {
    let gc_leases : Array[@runtime.GcRootLease] = []
    defer (for l in gc_leases {
      l.release()
    })
    let out : Array[@types.Value] = []
    for i, param in func_type.params {
      let val = if i < args.length() {
        args[i]
      } else {
        raise InvalidValueIndex(i)
      }
      let expected_storage = core_func_type.bind(ft => {
        if i < ft.params.length() {
          Some(@types.StorageType::Val(ft.params[i]))
        } else {
          None
        }
      })
      out.push(
        lower_component_value_to_gc(
          val,
          param.ty,
          types,
          store,
          (caller_table, callee_table),
          expected_storage,
          core_instance,
          resources.encoding,
          gc_leases,
        ),
      )
    }
    return out
  }
  // Cache memory/realloc handles (if provided) for canonical ABI operations.
  let mut mem : @runtime.Memory? = None
  let mut mem_is_64 = false
  if resources.mem_addr is Some(addr) {
    let m = store.get_mem(addr) catch {
      e => raise CanonCallError(e.to_string())
    }
    mem_is_64 = m.is_memory64()
    mem = Some(m)
  }
  // Determine whether we must pass a pointer to the flattened arguments.
  let flat_param_types : Array[@types.ValueType] = []
  for p in func_type.params {
    flat_param_types.append(
      core_types_for_valtype(p.ty, types, mem_is_64, max_flat=17),
    )
  }
  let indirect_params = flat_param_types.length() > 16
  let param_values : Array[Array[@types.Value]] = []
  let flat_vals : Array[@types.Value] = []
  for i, param in func_type.params {
    let val = if i < args.length() {
      args[i]
    } else {
      raise InvalidValueIndex(i)
    }
    let values = lower_component_value_to_flat(
      val,
      param.ty,
      types,
      resources,
      store,
      (caller_table, callee_table),
    )
    param_values.push(values)
    flat_vals.append(values)
  }
  if !indirect_params {
    return flat_vals
  }
  let m = match mem {
    Some(m) => m
    None => raise MissingCanonMemory
  }
  let realloc = match resources.realloc {
    Some(r) => r
    None => raise MissingCanonRealloc
  }
  let (offsets, size, struct_align) = canonical_param_layout(
    func_type.params,
    types,
    mem_is_64,
  )
  let ptr = alloc_realloc_area(
    store,
    m,
    realloc,
    mem_is_64,
    size.to_int64(),
    struct_align,
  )
  if ptr % struct_align.to_int64() != 0L {
    raise CanonCallError("unaligned pointer")
  }
  for i, param in func_type.params {
    store_flat_component_value_to_memory(
      m,
      ptr + offsets[i].to_int64(),
      param.ty,
      param_values[i],
      types,
      mem_is_64,
    )
  }
  if mem_is_64 {
    [I64(ptr)]
  } else {
    [I32(ptr.to_int())]
  }
}

///|
fn core_results_to_component(
  results : Array[@types.Value],
  func_type : FuncType,
  types : Array[TypeDef?],
  resources : CanonResources,
  store : @runtime.Store,
  resource_table : ResourceTable,
  core_instance? : @runtime.ModuleInstance,
  core_func_type? : @types.FuncType,
) -> Array[ComponentValue] raise ComponentRuntimeError {
  match func_type.result {
    None => []
    Some(ty) =>
      core_args_to_component(
        results,
        [{ label: "result", ty, }],
        types,
        resources,
        store,
        resource_table,
        if results.length() == 1 {
          1
        } else {
          2147483647
        },
        "core result",
        core_instance?,
        expected_core_types?=core_func_type.map(ft => ft.results[:]),
      )
  }
}

///|
fn core_args_to_component(
  args : Array[@types.Value],
  params : Array[@component.Param],
  types : Array[TypeDef?],
  resources : CanonResources,
  store : @runtime.Store,
  resource_table : ResourceTable,
  max_flat_params : Int32,
  context : String,
  borrow_strings~ : Bool = false,
  core_instance? : @runtime.ModuleInstance,
  expected_core_types? : ArrayView[@types.ValueType],
) -> Array[ComponentValue] raise ComponentRuntimeError {
  fn resource_type_info(
    tyidx : Int32,
    types : Array[TypeDef?],
  ) -> (Int32, ResourceKind) raise ComponentRuntimeError {
    match types.get(tyidx) {
      Some(Some(ResourceType(id, _, _, kind))) => (id, kind)
      _ => raise HostCallError("invalid resource type")
    }
  }

  fn validate_resource_handle(
    handle : Int32,
    expected_type_id : Int32,
    expected_kind : ResourceKind,
    table : ResourceTable,
  ) -> Unit raise ComponentRuntimeError {
    match table.get(handle) {
      None =>
        raise CanonCallError(
          "\{context}: unknown handle index \{resource_handle_index_text(handle)}; index \{resource_handle_index_text(handle)} is not a resource",
        )
      Some(entry) =>
        if entry.type_id < 0 {
          raise CanonCallError(
            "unknown handle index \{resource_handle_index_text(handle)}; index \{resource_handle_index_text(handle)} is not a resource",
          )
        } else if entry.type_id != expected_type_id {
          let expected_desc = if expected_kind == GuestDefined {
            "guest-defined resource"
          } else {
            "host-defined resource"
          }
          let found_desc = if entry.kind == GuestDefined {
            "guest-defined resource"
          } else {
            "host-defined resource"
          }
          let suffix = if entry.kind == expected_kind {
            "a different \{found_desc}"
          } else {
            found_desc
          }
          raise CanonCallError(
            "handle index \{resource_handle_index_text(handle)} used with the wrong type, expected \{expected_desc} but found \{suffix}",
          )
        }
    }
  }

  if resources.gc_abi {
    if args.length() != params.length() {
      raise HostCallError("argument type mismatch")
    }
    let top_cids = core_instance.map(inst => store.native_type_indices(inst))
    let budget = CanonicalCopyBudget()
    let values : Array[ComponentValue] = []
    for i, p in params {
      let expected_base_cid = match (expected_core_types, top_cids) {
        (Some(core_tys), Some(cids)) =>
          if i < core_tys.length() {
            concrete_gc_type_idx(core_tys[i]).bind(tidx => {
              if tidx >= 0 && tidx < cids.length() {
                Some(cids[tidx])
              } else {
                None
              }
            })
          } else {
            None
          }
        _ => None
      }
      let v = lift_component_value_from_gc(
        args[i],
        p.ty,
        types,
        store,
        resource_table,
        resources.encoding,
        budget,
        expected_base_canonical_id=expected_base_cid,
      )
      map_canonical_handles(p.ty, v, types, (definition, value) => {
        match definition {
          Own(resource_tyidx) => {
            let (type_id, kind) = resource_type_info(resource_tyidx, types)
            match value {
              U32(handle) | S32(handle) => {
                validate_resource_handle(handle, type_id, kind, resource_table)
                if resource_table.get(handle) is Some(entry) &&
                  (!entry.own || entry.num_lends.val > 0) {
                  raise CanonCallError(
                    "cannot remove owned resource while borrowed",
                  )
                }
              }
              _ => ()
            }
          }
          Borrow(resource_tyidx) => {
            let (type_id, kind) = resource_type_info(resource_tyidx, types)
            match value {
              U32(handle) | S32(handle) =>
                validate_resource_handle(handle, type_id, kind, resource_table)
              _ => ()
            }
          }
          _ => ()
        }
        value
      })
      |> ignore
      values.push(v)
    }
    return values
  }

  let mut mem_is_64 = false
  let mut mem : @runtime.Memory? = None
  if resources.mem_addr is Some(addr) {
    let m = store.get_mem(addr) catch {
      e => raise CanonCallError(e.to_string())
    }
    mem_is_64 = m.is_memory64()
    mem = Some(m)
  }
  let flat_param_types : Array[@types.ValueType] = []
  for p in params {
    flat_param_types.append(
      core_types_for_valtype(p.ty, types, mem_is_64, max_flat=17),
    )
  }
  let indirect_params = flat_param_types.length() > max_flat_params
  let arg_limit = args.length()
  let flat_vals : Array[@types.Value] = if indirect_params {
    if arg_limit < 1 {
      raise HostCallError("argument type mismatch")
    }
    let ptr = match args[0] {
      I32(n) => n.to_int64() & 0xffffffffL
      I64(n) => n
      _ => raise HostCallError("argument type mismatch")
    }
    let m = match mem {
      Some(m) => m
      None => raise MissingCanonMemory
    }
    let (offsets, _, struct_align) = canonical_param_layout(
      params, types, mem_is_64,
    )
    if struct_align > 1 && ptr % struct_align.to_int64() != 0L {
      raise CanonCallError("unaligned pointer")
    }
    let out : Array[@types.Value] = []
    for i, param in params {
      for
        value in load_flat_component_value_from_memory(
          m,
          ptr + offsets[i].to_int64(),
          param.ty,
          types,
          mem_is_64,
        ) {
        out.push(value)
      }
    }
    out
  } else {
    let out : Array[@types.Value] = []
    for i in 0..<arg_limit {
      out.push(args[i])
    }
    out
  }
  let values : Array[ComponentValue] = []
  let mut pos = 0
  for p in params {
    let flat_types = core_types_for_valtype(p.ty, types, mem_is_64)
    let n = flat_types.length()
    if pos + n > flat_vals.length() {
      raise HostCallError("argument type mismatch")
    }
    let seg : Array[@types.Value] = []
    for i in 0..<n {
      seg.push(flat_vals[pos + i])
    }
    let v = lift_component_value_from_flat(
      p.ty,
      seg,
      types,
      mem,
      mem_is_64,
      resources.encoding,
      resource_table,
      borrow_strings~,
    )
    map_canonical_handles(p.ty, v, types, (definition, value) => {
      match definition {
        Own(resource_tyidx) | Borrow(resource_tyidx) => {
          let (type_id, kind) = resource_type_info(resource_tyidx, types)
          match value {
            U32(handle) | S32(handle) =>
              validate_resource_handle(handle, type_id, kind, resource_table)
            _ => ()
          }
        }
        _ => ()
      }
      value
    })
    |> ignore
    values.push(v)
    pos += n
  }
  if pos != flat_vals.length() {
    raise HostCallError("argument type mismatch")
  }
  values
}

///|
fn component_results_to_core(
  results : Array[ComponentValue],
  func_type : FuncType,
  types : Array[TypeDef?],
  resources : CanonResources,
  store : @runtime.Store,
  retptr : Int64?,
  resource_table : ResourceTable,
  core_instance? : @runtime.ModuleInstance,
  core_func_type? : @types.FuncType,
) -> Array[@types.Value] raise ComponentRuntimeError {
  guard func_type.result is Some(ty) else { return [] }
  guard results is [value] else {
    raise HostCallError("missing or excess result")
  }
  if resources.gc_abi {
    let gc_leases : Array[@runtime.GcRootLease] = []
    defer (for l in gc_leases {
      l.release()
    })
    let expected_storage = core_func_type.bind(ft => {
      if ft.results.length() > 0 {
        Some(@types.StorageType::Val(ft.results[0]))
      } else {
        None
      }
    })
    return [
      lower_component_value_to_gc(
        value,
        ty,
        types,
        store,
        (resource_table, resource_table),
        expected_storage,
        core_instance,
        resources.encoding,
        gc_leases,
      ),
    ]
  }
  let mem_is_64 = match resources.mem_addr {
    Some(_) => require_memory(resources, store).is_memory64()
    None => false
  }
  let flat_types = core_types_for_valtype(ty, types, mem_is_64, max_flat=2)
  let values = lower_component_value_to_flat(
    value,
    ty,
    types,
    resources,
    store,
    (resource_table, resource_table),
  )
  if flat_types.length() <= 1 {
    return values
  }
  guard retptr is Some(ptr) else { raise HostCallError("missing retptr") }
  let mem = require_memory(resources, store)
  store_flat_component_value_to_memory(mem, ptr, ty, values, types, mem_is_64)
  []
}

///|
fn lower_component_value_to_flat(
  val : ComponentValue,
  ty : ValType,
  types : Array[TypeDef?],
  resources : CanonResources,
  store : @runtime.Store,
  tables : (ResourceTable, ResourceTable),
) -> Array[@types.Value] raise ComponentRuntimeError {
  let (caller_table, callee_table) = tables
  // Cache memory/realloc handles (if provided) for canonical ABI operations.
  let mut mem : @runtime.Memory? = None
  let mut mem_is_64 = false
  if resources.mem_addr is Some(addr) {
    let m = store.get_mem(addr) catch {
      e => raise CanonCallError(e.to_string())
    }
    mem_is_64 = m.is_memory64()
    mem = Some(m)
  }
  fn lower_value(
    val : ComponentValue,
    ty : ValType,
  ) -> Array[@types.Value] raise ComponentRuntimeError {
    match resolve_valtype(ty, types) {
      Prim(p) =>
        match (p, val) {
          (Bool, Bool(b)) => [I32(if b { 1 } else { 0 })]
          (S8, S8(n))
          | (U8, U8(n))
          | (S16, S16(n))
          | (U16, U16(n))
          | (S32, S32(n))
          | (U32, U32(n)) => [I32(n)]
          (S64, S64(n)) | (U64, U64(n)) => [I64(n)]
          (F32, F32(f)) => [F32(f)]
          (F64, F64(f)) => [F64(f)]
          (Char, Char(c)) => [I32(c.to_int())]
          (ErrorContext, ErrorContext(message)) =>
            [I32(callee_table.alloc_error_context(message))]
          (String, String(_) | EncodedString(_, _, _) | GuestString(_)) => {
            let m = match mem {
              Some(m) => m
              None => raise MissingCanonMemory
            }
            let realloc = match resources.realloc {
              Some(r) => r
              None => raise MissingCanonRealloc
            }
            let (ptr, canon_len) = lower_canonical_string(
              val,
              resources.encoding,
              store,
              m,
              realloc,
              mem_is_64,
            )
            if mem_is_64 {
              [I64(ptr), I64(canon_len.to_int64() & 0xffffffffL)]
            } else {
              [I32(ptr.to_int()), I32(canon_len)]
            }
          }
          _ => raise HostCallError("argument type mismatch")
        }
      TypeIdx(ti) =>
        match types.get(ti) {
          Some(Some(FixedList(element, length))) => {
            guard val is List(items) && items.length() == length else {
              raise HostCallError("argument type mismatch")
            }
            let out : Array[@types.Value] = []
            for item in items {
              out.append(lower_value(item, element))
            }
            out
          }
          Some(Some(Tuple(tys))) =>
            match val {
              Tuple(items) =>
                if items.length() != tys.length() {
                  raise HostCallError("argument type mismatch")
                } else {
                  let out : Array[@types.Value] = []
                  for i in 0..<tys.length() {
                    out.append(lower_value(items[i], tys[i]))
                  }
                  out
                }
              _ => raise HostCallError("argument type mismatch")
            }
          Some(Some(Record(fields))) =>
            match val {
              Tuple(items) =>
                if items.length() != fields.length() {
                  raise HostCallError("argument type mismatch")
                } else {
                  let out : Array[@types.Value] = []
                  for i in 0..<fields.length() {
                    out.append(lower_value(items[i], fields[i].ty))
                  }
                  out
                }
              _ => raise HostCallError("argument type mismatch")
            }
          Some(Some(List(elem_ty))) =>
            match val {
              List(items) => {
                let m = match mem {
                  Some(m) => m
                  None => raise MissingCanonMemory
                }
                let realloc = match resources.realloc {
                  Some(r) => r
                  None => raise MissingCanonRealloc
                }
                let (elem_size, elem_align) = canonical_memory_layout(
                  elem_ty, types, mem_is_64,
                )
                let stride = align_to(elem_size, elem_align)
                let total_size = stride.to_int64() * items.length().to_int64()
                let ptr = alloc_realloc_area(
                  store, m, realloc, mem_is_64, total_size, elem_align,
                )
                for i in 0..<items.length() {
                  let elem_vals = lower_value(items[i], elem_ty)
                  let base = ptr + stride.to_int64() * i.to_int64()
                  store_flat_component_value_to_memory(
                    m, base, elem_ty, elem_vals, types, mem_is_64,
                  )
                }
                let len = items.length()
                if mem_is_64 {
                  [I64(ptr), I64(len.to_int64())]
                } else {
                  [I32(ptr.to_int()), I32(len)]
                }
              }
              _ => raise HostCallError("argument type mismatch")
            }
          Some(Some(Variant(cases))) => {
            let all_flat = core_types_for_valtype(TypeIdx(ti), types, mem_is_64)
            let joined_types : Array[@types.ValueType] = []
            for i in 1..<all_flat.length() {
              joined_types.push(all_flat[i])
            }
            match val {
              Variant(tag, payload_opt) => {
                if tag < 0 || tag >= cases.length() {
                  raise HostCallError("invalid variant discriminant")
                }
                let payload_vals : Array[@types.Value] = match cases[tag].ty {
                  None =>
                    match payload_opt {
                      None => []
                      Some(_) => raise HostCallError("argument type mismatch")
                    }
                  Some(payload_ty) =>
                    match payload_opt {
                      None => raise HostCallError("argument type mismatch")
                      Some(pv) => lower_value(pv, payload_ty)
                    }
                }
                let out : Array[@types.Value] = [I32(tag)]
                for i in 0..<joined_types.length() {
                  if i < payload_vals.length() {
                    let actual = payload_vals[i]
                    let actual_vt = match actual {
                      I32(_) => @types.ValueType::I32
                      I64(_) => I64
                      F32(_) => F32
                      F64(_) => F64
                      _ => I32
                    }
                    out.push(
                      coerce_flat_value(actual, actual_vt, joined_types[i]),
                    )
                  } else {
                    out.push(zero_flat_value(joined_types[i]))
                  }
                }
                out
              }
              _ => raise HostCallError("argument type mismatch")
            }
          }
          Some(Some(Option(payload_ty))) =>
            match val {
              Variant(tag, payload_opt) =>
                match tag {
                  0 => {
                    // none
                    if payload_opt is Some(_) {
                      raise HostCallError("argument type mismatch")
                    }
                    // tag + payload slots (same as payload flat types)
                    let out : Array[@types.Value] = [I32(0)]
                    let payload_flat = core_types_for_valtype(
                      payload_ty, types, mem_is_64,
                    )
                    for vt in payload_flat {
                      out.push(zero_flat_value(vt))
                    }
                    out
                  }
                  1 => {
                    let payload = match payload_opt {
                      Some(p) => p
                      None => raise HostCallError("argument type mismatch")
                    }
                    let payload_vals = lower_value(payload, payload_ty)
                    [I32(1)] + payload_vals
                  }
                  _ => raise HostCallError("invalid variant discriminant")
                }
              _ => raise HostCallError("argument type mismatch")
            }
          Some(Some(Result(ok_ty, err_ty))) =>
            match val {
              Variant(tag, payload_opt) => {
                let payload_ty = match tag {
                  0 => ok_ty
                  1 => err_ty
                  _ => raise HostCallError("invalid variant discriminant")
                }
                let payload_vals : Array[@types.Value] = match payload_ty {
                  None =>
                    match payload_opt {
                      None => []
                      Some(_) => raise HostCallError("argument type mismatch")
                    }
                  Some(pt) =>
                    match payload_opt {
                      Some(p) => lower_value(p, pt)
                      None => raise HostCallError("argument type mismatch")
                    }
                }
                // Join ok/err payload slots by using the result's flattened payload types.
                let all_flat = core_types_for_valtype(
                  TypeIdx(ti),
                  types,
                  mem_is_64,
                )
                let joined_types : Array[@types.ValueType] = []
                for i in 1..<all_flat.length() {
                  joined_types.push(all_flat[i])
                }
                let out : Array[@types.Value] = [I32(tag)]
                for i in 0..<joined_types.length() {
                  if i < payload_vals.length() {
                    let actual = payload_vals[i]
                    let actual_vt = match actual {
                      I32(_) => @types.ValueType::I32
                      I64(_) => I64
                      F32(_) => F32
                      F64(_) => F64
                      _ => I32
                    }
                    out.push(
                      coerce_flat_value(actual, actual_vt, joined_types[i]),
                    )
                  } else {
                    out.push(zero_flat_value(joined_types[i]))
                  }
                }
                out
              }
              _ => raise HostCallError("argument type mismatch")
            }
          Some(Some(Flags(labels))) => {
            let nbits = labels.length()
            if nbits <= 32 {
              let raw = match val {
                U32(n) | S32(n) => n.reinterpret_as_uint()
                _ => raise HostCallError("argument type mismatch")
              }
              let masked = if nbits == 32 {
                raw
              } else {
                raw & ((1U << nbits) - 1U)
              }
              [I32(masked.reinterpret_as_int())]
            } else {
              let raw = match val {
                U64(n) | S64(n) => n.reinterpret_as_uint64()
                _ => raise HostCallError("argument type mismatch")
              }
              let masked = if nbits == 64 {
                raw
              } else {
                raw & ((1UL << nbits) - 1UL)
              }
              [I64(masked.reinterpret_as_int64())]
            }
          }
          Some(Some(Enum(labels))) => {
            let n = match val {
              U32(n) | S32(n) => n
              _ => raise HostCallError("argument type mismatch")
            }
            if n < 0 || n >= labels.length() {
              raise HostCallError("invalid variant discriminant")
            }
            [I32(n)]
          }
          Some(Some(Borrow(resource_tyidx))) => {
            let expected_type_id = match types.get(resource_tyidx) {
              Some(Some(ResourceType(id, _, _, _))) => id
              _ => raise HostCallError("unsupported param type")
            }
            let handle = match val {
              U32(h) | S32(h) => h
              ResourceValue(rep) => return [I32(rep)]
              _ => raise HostCallError("argument type mismatch")
            }
            match caller_table.get(handle) {
              Some(entry) =>
                if entry.type_id != expected_type_id {
                  raise CanonCallError(
                    "handle index \{resource_handle_index_text(handle)} used with the wrong type",
                  )
                } else if entry.impl_component_id == callee_table.id {
                  [I32(entry.rep)]
                } else {
                  [I32(handle)]
                }
              None =>
                raise CanonCallError(
                  "lower borrow: unknown handle index \{resource_handle_index_text(handle)} in resource table \{caller_table.id}",
                )
            }
          }
          Some(Some(Own(resource_tyidx))) => {
            let expected_type_id = match types.get(resource_tyidx) {
              Some(Some(ResourceType(id, _, _, _))) => id
              _ => raise HostCallError("unsupported param type")
            }
            let handle = match val {
              U32(h) | S32(h) => h
              _ => raise HostCallError("argument type mismatch")
            }
            if caller_table.id == callee_table.id {
              [I32(handle)]
            } else {
              let entry = match caller_table.get(handle) {
                Some(e) => e
                None =>
                  raise CanonCallError(
                    "lower own: unknown handle index \{resource_handle_index_text(handle)} in resource table \{caller_table.id}",
                  )
              }
              if entry.type_id != expected_type_id {
                raise CanonCallError(
                  "handle index \{resource_handle_index_text(handle)} used with the wrong type",
                )
              }
              caller_table.free(handle) |> ignore
              let new_handle = callee_table.alloc(entry)
              [I32(new_handle)]
            }
          }
          Some(Some(ResourceType(_, _, _, _))) =>
            match val {
              U32(handle) | S32(handle) => [I32(handle)]
              _ => raise HostCallError("argument type mismatch")
            }
          Some(Some(Stream(_))) | Some(Some(Future(_))) =>
            match val {
              U32(handle) | S32(handle) => [I32(handle)]
              _ => raise HostCallError("argument type mismatch")
            }
          _ => raise HostCallError("unsupported param type")
        }
    }
  }

  lower_value(val, ty)
}
