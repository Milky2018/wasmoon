///|
/// Local reader and core-type skipping helpers used by runtime instantiation.

///|
priv struct Reader {
  data : Bytes
  mut pos : Int32
}

///|
fn Reader::Reader(data : Bytes) -> Reader {
  { data, pos: 0, }
}

///|
fn Reader::is_eof(self : Reader) -> Bool {
  self.pos >= self.data.length()
}

///|
fn Reader::read_u8(self : Reader) -> Int32 raise ComponentRuntimeError {
  if self.pos >= self.data.length() {
    raise ComponentParseError("unexpected end of input")
  }
  let b = self.data[self.pos].to_int()
  self.pos += 1
  b
}

///|
fn Reader::read_bytes(
  self : Reader,
  n : Int32,
) -> Bytes raise ComponentRuntimeError {
  let start = self.pos
  if n < 0 || n > self.data.length() - start {
    raise ComponentParseError("unexpected end of input")
  }
  let bytes = self.data[start:start + n].to_owned()
  self.pos += n
  bytes
}

///|
fn decode_utf8_validated(bytes : Bytes) -> String raise ComponentRuntimeError {
  @utf8.decode(bytes, ignore_bom=false) catch {
    _ => raise ComponentParseError("invalid utf-8")
  }
}

///|
fn Reader::read_name(self : Reader) -> String raise ComponentRuntimeError {
  let len = self.read_leb_u32()
  let bytes = self.read_bytes(len)
  decode_utf8_validated(bytes)
}

///|
fn Reader::read_label(self : Reader) -> String raise ComponentRuntimeError {
  self.read_name()
}

///|
fn Reader::read_leb_u32(self : Reader) -> Int32 raise ComponentRuntimeError {
  @binary.read_u32(self, Reader::read_u8, () => {
    ComponentParseError("invalid leb128")
  })
}

///|
fn Reader::read_s33(self : Reader) -> Int64 raise ComponentRuntimeError {
  let mut value = 0L
  let mut shift = 0
  while true {
    let byte = self.read_u8()
    let payload = byte & 0x7f
    if shift == 28 && ((byte & 0x80) != 0 || (payload > 0x0f && payload < 0x70)) {
      raise ComponentParseError("invalid s33 leb128")
    }
    value = value | (payload.to_int64() << shift)
    shift += 7
    if (byte & 0x80) == 0 {
      if (byte & 0x40) != 0 {
        value = value | (-1L << shift)
      }
      break
    }
  }
  value
}

///|
fn skip_limits(reader : Reader) -> Unit raise ComponentRuntimeError {
  let flags = reader.read_u8()
  reader.read_leb_u32() |> ignore
  if (flags & 0x01) != 0 {
    reader.read_leb_u32() |> ignore
  }
}

///|
fn skip_core_valtype(reader : Reader) -> Unit raise ComponentRuntimeError {
  let op = reader.read_u8()
  if op == 0x63 || op == 0x64 {
    reader.read_s33() |> ignore
  }
}

///|
fn skip_core_fieldtype(reader : Reader) -> Unit raise ComponentRuntimeError {
  let op = reader.read_u8()
  if op == 0x63 || op == 0x64 {
    reader.read_s33() |> ignore
  }
  let mutable = reader.read_u8()
  if mutable != 0x00 && mutable != 0x01 {
    raise ComponentParseError("invalid core type section")
  }
}

///|
fn skip_core_functype_body(reader : Reader) -> Unit raise ComponentRuntimeError {
  let nparams = reader.read_leb_u32()
  for _i in 0..<nparams {
    skip_core_valtype(reader)
  }
  let nresults = reader.read_leb_u32()
  for _i in 0..<nresults {
    skip_core_valtype(reader)
  }
}

///|
fn skip_core_composite_type(
  reader : Reader,
  op : Int32,
) -> Unit raise ComponentRuntimeError {
  match op {
    0x60 => skip_core_functype_body(reader)
    0x5f => {
      let nfields = reader.read_leb_u32()
      for _ in 0..<nfields {
        skip_core_fieldtype(reader)
      }
    }
    0x5e => skip_core_fieldtype(reader)
    0x5d => reader.read_s33() |> ignore
    _ => raise ComponentParseError("invalid core type section")
  }
}

///|
fn skip_core_subtype_after_op(
  reader : Reader,
  op : Int32,
) -> Unit raise ComponentRuntimeError {
  match op {
    0x50 | 0x4f => {
      let supertype_count = reader.read_leb_u32()
      for _ in 0..<supertype_count {
        reader.read_leb_u32() |> ignore
      }
      skip_core_composite_type(reader, reader.read_u8())
    }
    _ => skip_core_composite_type(reader, op)
  }
}

///|
fn skip_core_rec_or_subtype(
  reader : Reader,
) -> Unit raise ComponentRuntimeError {
  let op = reader.read_u8()
  if op == 0x4e {
    let count = reader.read_leb_u32()
    for _ in 0..<count {
      skip_core_subtype_after_op(reader, reader.read_u8())
    }
  } else {
    skip_core_subtype_after_op(reader, op)
  }
}

///|
fn skip_core_extern_type(
  reader : Reader,
  kind : Int32,
) -> Unit raise ComponentRuntimeError {
  match kind {
    0x00 => reader.read_leb_u32() |> ignore
    0x01 => {
      skip_core_valtype(reader)
      skip_limits(reader)
    }
    0x02 => skip_limits(reader)
    0x03 => {
      skip_core_valtype(reader)
      reader.read_u8() |> ignore
    }
    0x04 => {
      if reader.read_u8() != 0x00 {
        raise ComponentParseError("invalid core type section")
      }
      reader.read_leb_u32() |> ignore
    }
    _ => raise ComponentParseError("invalid core type section")
  }
}

///|
fn skip_core_moduletype(reader : Reader) -> Unit raise ComponentRuntimeError {
  let ndecls = reader.read_leb_u32()
  for _i in 0..<ndecls {
    let tag = reader.read_u8()
    match tag {
      0x00 => {
        reader.read_label() |> ignore
        reader.read_label() |> ignore
        let kind = reader.read_u8()
        skip_core_extern_type(reader, kind)
      }
      0x01 => skip_core_rec_or_subtype(reader)
      0x02 => {
        reader.read_u8() |> ignore
        let target = reader.read_u8()
        if target == 0x01 {
          reader.read_leb_u32() |> ignore
          reader.read_leb_u32() |> ignore
        } else {
          raise ComponentParseError("invalid core type section")
        }
      }
      0x03 => {
        reader.read_label() |> ignore
        let kind = reader.read_u8()
        skip_core_extern_type(reader, kind)
      }
      _ => raise ComponentParseError("invalid core type section")
    }
  }
}

///|
fn skip_core_typedef(reader : Reader) -> Unit raise ComponentRuntimeError {
  let op = reader.read_u8()
  match op {
    0x50 => skip_core_moduletype(reader)
    0x00 => {
      let sub_op = reader.read_u8()
      if sub_op != 0x50 && sub_op != 0x4f {
        raise ComponentParseError("invalid core type section")
      }
      skip_core_subtype_after_op(reader, sub_op)
    }
    0x4e => {
      let count = reader.read_leb_u32()
      for _ in 0..<count {
        skip_core_subtype_after_op(reader, reader.read_u8())
      }
    }
    _ => skip_core_subtype_after_op(reader, op)
  }
}

///|
fn runtime_concrete_ref_valtype(
  idx : Int32,
  nullable : Bool,
  subtypes : Array[@types.SubType?],
) -> @types.ValueType {
  match subtypes.get(idx).bind(v => v) {
    Some(st) =>
      match st.composite {
        Func(_) =>
          if nullable {
            RefNullFuncTyped(idx)
          } else {
            RefFuncTyped(idx)
          }
        Array(_) => if nullable { RefNullArray(idx) } else { RefArray(idx) }
        Cont(_) =>
          if nullable {
            RefNullContTyped(idx)
          } else {
            RefContTyped(idx)
          }
        Struct(_) => if nullable { RefNullStruct(idx) } else { RefStruct(idx) }
      }
    None => if nullable { RefNullStruct(idx) } else { RefStruct(idx) }
  }
}

///|
fn runtime_fixup_valtype(
  vt : @types.ValueType,
  subtypes : Array[@types.SubType?],
) -> @types.ValueType {
  match vt {
    RefStruct(idx) => runtime_concrete_ref_valtype(idx, false, subtypes)
    RefNullStruct(idx) => runtime_concrete_ref_valtype(idx, true, subtypes)
    _ => vt
  }
}

///|
fn runtime_fixup_fieldtype(
  ft : @types.FieldType,
  subtypes : Array[@types.SubType?],
) -> @types.FieldType {
  match ft.storage_type {
    Val(vt) =>
      {
        storage_type: Val(runtime_fixup_valtype(vt, subtypes)),
        mutable: ft.mutable,
      }
    Packed(_) => ft
  }
}

///|
fn runtime_fixup_subtype(
  st : @types.SubType,
  subtypes : Array[@types.SubType?],
) -> @types.SubType {
  let composite : @types.CompositeType = match st.composite {
    Func(ft) =>
      Func({
        params: ReadOnlyArray::from_array(
          [
            for p in ft.params => runtime_fixup_valtype(p, subtypes)
          ],
        ),
        results: ReadOnlyArray::from_array(
          [
            for r in ft.results => runtime_fixup_valtype(r, subtypes)
          ],
        ),
      })
    Struct(s) =>
      Struct({
        fields: ReadOnlyArray::from_array(
          [
            for f in s.fields => runtime_fixup_fieldtype(f, subtypes)
          ],
        ),
      })
    Array(a) =>
      Array({ element: runtime_fixup_fieldtype(a.element, subtypes), })
    Cont(idx) => Cont(idx)
  }
  { ..st, composite, }
}

///|
fn Reader::read_runtime_core_valtype_with_op(
  self : Reader,
  op : Int32,
  subtypes : Array[@types.SubType?],
) -> @types.ValueType raise ComponentRuntimeError {
  match op {
    0x7f => I32
    0x7e => I64
    0x7d => F32
    0x7c => F64
    0x7b => V128
    0x63 | 0x64 => {
      let heap = self.read_s33()
      let nullable = op == 0x63
      if heap >= 0L {
        return runtime_concrete_ref_valtype(heap.to_int(), nullable, subtypes)
      }
      match @types.ValueType::from_abstract_heap_type(heap.to_int(), nullable) {
        Some(vt) => vt
        None => raise ComponentParseError("unsupported core heap type")
      }
    }
    _ =>
      match @types.ValueType::from_abstract_heap_type(op - 128, true) {
        Some(vt) => vt
        None => raise ComponentParseError("unsupported core valtype")
      }
  }
}

///|
fn Reader::read_runtime_core_fieldtype(
  self : Reader,
  subtypes : Array[@types.SubType?],
) -> @types.FieldType raise ComponentRuntimeError {
  let op = self.read_u8()
  let storage_type : @types.StorageType = match op {
    0x78 => Packed(I8)
    0x77 => Packed(I16)
    _ => Val(self.read_runtime_core_valtype_with_op(op, subtypes))
  }
  let mutable = self.read_u8() != 0
  { storage_type, mutable, }
}

///|
fn Reader::read_runtime_core_composite(
  self : Reader,
  op : Int32,
  subtypes : Array[@types.SubType?],
) -> @types.CompositeType raise ComponentRuntimeError {
  match op {
    0x60 => {
      let nparams = self.read_leb_u32()
      let params : Array[@types.ValueType] = []
      for _ in 0..<nparams {
        params.push(
          self.read_runtime_core_valtype_with_op(self.read_u8(), subtypes),
        )
      }
      let nresults = self.read_leb_u32()
      let results : Array[@types.ValueType] = []
      for _ in 0..<nresults {
        results.push(
          self.read_runtime_core_valtype_with_op(self.read_u8(), subtypes),
        )
      }
      Func({
        params: ReadOnlyArray::from_array(params),
        results: ReadOnlyArray::from_array(results),
      })
    }
    0x5f => {
      let nfields = self.read_leb_u32()
      let fields : Array[@types.FieldType] = []
      for _ in 0..<nfields {
        fields.push(self.read_runtime_core_fieldtype(subtypes))
      }
      Struct({ fields: ReadOnlyArray::from_array(fields), })
    }
    0x5e => Array({ element: self.read_runtime_core_fieldtype(subtypes), })
    0x5d => Cont(self.read_s33().to_int())
    _ => raise ComponentParseError("unsupported core composite type")
  }
}

///|
fn Reader::read_runtime_core_subtype_entry(
  self : Reader,
  subtypes : Array[@types.SubType?],
  from_rec~ : Bool,
) -> @types.SubType? raise ComponentRuntimeError {
  let op = self.read_u8()
  if !from_rec && op == 0x50 {
    // Module type entry; not a core SubType.
    return None
  }
  let sub_op = if !from_rec && op == 0x00 { self.read_u8() } else { op }
  match sub_op {
    0x50 | 0x4f => {
      let final_ = sub_op == 0x4f
      let count = self.read_leb_u32()
      let supertypes : Array[Int32] = []
      for _ in 0..<count {
        supertypes.push(self.read_leb_u32())
      }
      let composite = self.read_runtime_core_composite(self.read_u8(), subtypes)
      Some({
        final_,
        supertypes: ReadOnlyArray::from_array(supertypes),
        composite,
      })
    }
    _ => {
      let composite = self.read_runtime_core_composite(sub_op, subtypes)
      Some({ final_: true, supertypes: [], composite, })
    }
  }
}

///|
/// Decodes stored component `core_types` entries into a `SubType` table aligned
/// 1:1 with the component's core type index space (using dummy `func ()` slots
/// for non-subtype module types).
/// Entries pushed from a `0x4e` rec group carry a leading `0x4e` marker byte on
/// the raw slice so non-final `0x50` subtypes inside `rec` are distinguished
/// from top-level `0x50` module types.
fn parse_runtime_core_subtypes(
  entries : Array[Bytes],
) -> Array[@types.SubType] raise ComponentRuntimeError {
  let raw : Array[@types.SubType?] = Array::make(entries.length(), None)
  for i, bytes in entries {
    let reader = Reader::Reader(bytes)
    let from_rec = bytes.length() > 0 && bytes[0] == b'\x4e'
    if from_rec {
      reader.read_u8() |> ignore
    }
    raw[i] = reader.read_runtime_core_subtype_entry(raw, from_rec~)
  }
  let dummy = @types.SubType::func([], [])
  [
    for entry in raw => {
      match entry {
        Some(st) => runtime_fixup_subtype(st, raw)
        None => dummy
      }
    }
  ]
}
