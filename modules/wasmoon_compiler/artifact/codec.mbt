///|
#derive(Eq, Debug)
pub suberror ArtifactEncodeError {
  InvalidArtifactField(field~ : String, message~ : String)
}

///|
#derive(Eq, Debug)
pub suberror ArtifactDecodeError {
  ArtifactTooLarge(size~ : Int64, limit~ : Int32)
  BadMagic
  UnsupportedVersion(version~ : Int32)
  Truncated(
    field~ : String,
    offset~ : Int32,
    needed~ : Int32,
    remaining~ : Int32,
  )
  InvalidTag(field~ : String, tag~ : Int32)
  InvalidValue(field~ : String, message~ : String)
  InvalidUtf8(field~ : String)
  LimitExceeded(field~ : String, count~ : Int32, limit~ : Int32)
  TrailingBytes(count~ : Int32)
}

///|
/// Resource limits applied before allocating variable-length artifact data.
#derive(Eq, Debug)
pub(all) struct DecodeLimits {
  max_artifact_bytes : Int32
  max_imports : Int32
  max_functions : Int32
  // Includes uncompiled slots in the source module function index space.
  max_function_slots : Int32
  max_cpu_features : Int32
  max_string_bytes : Int32
  max_signature_values : Int32
  max_code_bytes_per_function : Int32
  max_total_code_bytes : Int32
  max_relocations_per_function : Int32
  max_sources_per_function : Int32
  max_traps_per_function : Int32
  max_safepoints_per_function : Int32
  max_unwind_directives_per_function : Int32
  max_roots_per_safepoint : Int32
}

///|
pub fn DecodeLimits::default() -> DecodeLimits {
  {
    max_artifact_bytes: 512 * 1024 * 1024,
    max_imports: 100_000,
    max_functions: 1_000_000,
    max_function_slots: 1_100_000,
    max_cpu_features: 256,
    max_string_bytes: 1024 * 1024,
    max_signature_values: 10_000,
    max_code_bytes_per_function: 128 * 1024 * 1024,
    max_total_code_bytes: 512 * 1024 * 1024,
    max_relocations_per_function: 1_000_000,
    max_sources_per_function: 1_000_000,
    max_traps_per_function: 1_000_000,
    max_safepoints_per_function: 1_000_000,
    max_unwind_directives_per_function: 1_000_000,
    max_roots_per_safepoint: 1_000_000,
  }
}

///|
priv struct ByteWriter {
  bytes : Array[Byte]
  mut last_string : String?
  mut last_encoded : Bytes
}

///|
fn ByteWriter::with_capacity(capacity : Int32) -> ByteWriter {
  {
    bytes: Array(capacity~),
    last_string: None,
    last_encoded: Bytes::make(0, b'\x00'),
  }
}

///|
fn ByteWriter::write_u8(self : ByteWriter, value : Int32) -> Unit {
  self.bytes.push((value & 0xFF).to_byte())
}

///|
fn ByteWriter::write_u32_unchecked(self : ByteWriter, value : Int32) -> Unit {
  self.bytes.push((value & 0xFF).to_byte())
  self.bytes.push(((value >> 8) & 0xFF).to_byte())
  self.bytes.push(((value >> 16) & 0xFF).to_byte())
  self.bytes.push(((value >> 24) & 0xFF).to_byte())
}

///|
fn ByteWriter::write_u32(
  self : ByteWriter,
  value : Int32,
  field : String,
) -> Unit raise ArtifactEncodeError {
  if value < 0 {
    raise InvalidArtifactField(
      field~,
      message="expected an unsigned 32-bit value",
    )
  }
  self.write_u32_unchecked(value)
}

///|
fn ByteWriter::write_u32_suffix(
  self : ByteWriter,
  value : Int32,
  prefix : String,
  suffix : String,
) -> Unit raise ArtifactEncodeError {
  if value < 0 {
    raise InvalidArtifactField(
      field=prefix + suffix,
      message="expected an unsigned 32-bit value",
    )
  }
  self.write_u32_unchecked(value)
}

///|
fn ByteWriter::write_i64(self : ByteWriter, value : Int64) -> Unit {
  let bits = value.reinterpret_as_uint64()
  for shift in 0..<8 {
    self.write_u8((bits >> (shift * 8)).to_int())
  }
}

///|
fn ByteWriter::write_bool(self : ByteWriter, value : Bool) -> Unit {
  self.write_u8(if value { 1 } else { 0 })
}

///|
fn ByteWriter::write_bytes(self : ByteWriter, value : Bytes) -> Unit {
  for byte in value {
    self.bytes.push(byte)
  }
}

///|
fn ByteWriter::encode_string_cached(self : ByteWriter, value : String) -> Bytes {
  if self.last_string == Some(value) {
    self.last_encoded
  } else {
    let encoded = @utf8.encode(value)
    self.last_string = Some(value)
    self.last_encoded = encoded
    encoded
  }
}

///|
fn ByteWriter::write_string(
  self : ByteWriter,
  value : String,
  field : String,
) -> Unit raise ArtifactEncodeError {
  if value.is_empty() {
    self.write_u32_unchecked(0)
    return
  }
  let encoded = self.encode_string_cached(value)
  self.write_u32(encoded.length(), field)
  self.write_bytes(encoded)
}

///|
fn ByteWriter::finish(self : ByteWriter) -> Bytes {
  Bytes::from_array(self.bytes)
}

///|
priv struct ByteReader {
  data : Bytes
  mut position : Int32
  limits : DecodeLimits
}

///|
fn ByteReader::ByteReader(data : Bytes, limits : DecodeLimits) -> ByteReader {
  { data, position: 0, limits, }
}

///|
fn ByteReader::remaining(self : ByteReader) -> Int32 {
  self.data.length() - self.position
}

///|
fn ByteReader::read_u8(
  self : ByteReader,
  field : String,
) -> Int32 raise ArtifactDecodeError {
  if self.remaining() < 1 {
    raise Truncated(field~, offset=self.position, needed=1, remaining=0)
  }
  let value = self.data[self.position].to_int()
  self.position += 1
  value
}

///|
fn ByteReader::read_u32(
  self : ByteReader,
  field : String,
) -> Int32 raise ArtifactDecodeError {
  if self.remaining() < 4 {
    raise Truncated(
      field~,
      offset=self.position,
      needed=4,
      remaining=self.remaining(),
    )
  }
  let b0 = self.data[self.position].to_uint()
  let b1 = self.data[self.position + 1].to_uint()
  let b2 = self.data[self.position + 2].to_uint()
  let b3 = self.data[self.position + 3].to_uint()
  self.position += 4
  let value = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
  if value > 0x7FFF_FFFFU {
    raise InvalidValue(
      field~,
      message="unsigned 32-bit value exceeds the host Int range",
    )
  }
  value.reinterpret_as_int()
}

///|
fn ByteReader::read_i64(
  self : ByteReader,
  field : String,
) -> Int64 raise ArtifactDecodeError {
  if self.remaining() < 8 {
    raise Truncated(
      field~,
      offset=self.position,
      needed=8,
      remaining=self.remaining(),
    )
  }
  let mut bits = 0UL
  for shift in 0..<8 {
    bits = bits |
      (self.data[self.position + shift].to_int().to_uint64() << (shift * 8))
  }
  self.position += 8
  bits.reinterpret_as_int64()
}

///|
fn ByteReader::read_int_from_i64(
  self : ByteReader,
  field : String,
) -> Int32 raise ArtifactDecodeError {
  let value = self.read_i64(field)
  if value < -0x80000000L || value > 0x7FFFFFFFL {
    raise InvalidValue(
      field~,
      message="signed 64-bit value exceeds the host Int range",
    )
  }
  value.to_int()
}

///|
fn ByteReader::read_bool(
  self : ByteReader,
  field : String,
) -> Bool raise ArtifactDecodeError {
  match self.read_u8(field) {
    0 => false
    1 => true
    tag => raise InvalidTag(field~, tag~)
  }
}

///|
fn ByteReader::read_raw(
  self : ByteReader,
  count : Int32,
  field : String,
) -> Bytes raise ArtifactDecodeError {
  if count < 0 {
    raise InvalidValue(field~, message="negative byte count")
  }
  let remaining = self.remaining()
  if count > remaining {
    raise Truncated(field~, offset=self.position, needed=count, remaining~)
  }
  let start = self.position
  self.position += count
  self.data[start:self.position].to_owned()
}

///|
fn ByteReader::read_count(
  self : ByteReader,
  field : String,
  limit : Int32,
) -> Int32 raise ArtifactDecodeError {
  let count = self.read_u32(field)
  if count > limit {
    raise LimitExceeded(field~, count~, limit~)
  }
  count
}

///|
fn ByteReader::read_string(
  self : ByteReader,
  field : String,
) -> String raise ArtifactDecodeError {
  let count = self.read_count(field + ".length", self.limits.max_string_bytes)
  let raw = self.read_raw(count, field)
  @utf8.decode(raw[:]) catch {
    _ => raise InvalidUtf8(field~)
  }
}

///|
fn write_architecture(
  writer : ByteWriter,
  value : @code_object.Architecture,
) -> Unit {
  writer.write_u8(
    match value {
      AArch64 => 0
      X64 => 1
    },
  )
}

///|
fn read_architecture(
  reader : ByteReader,
) -> @code_object.Architecture raise ArtifactDecodeError {
  match reader.read_u8("manifest.target.architecture") {
    0 => AArch64
    1 => X64
    tag => raise InvalidTag(field="manifest.target.architecture", tag~)
  }
}

///|
fn write_os_abi(writer : ByteWriter, value : OperatingSystemAbi) -> Unit {
  writer.write_u8(
    match value {
      MacOS => 0
      LinuxGnu => 1
      LinuxMusl => 2
      WindowsMsvc => 3
    },
  )
}

///|
fn read_os_abi(
  reader : ByteReader,
) -> OperatingSystemAbi raise ArtifactDecodeError {
  match reader.read_u8("manifest.target.operating_system_abi") {
    0 => MacOS
    1 => LinuxGnu
    2 => LinuxMusl
    3 => WindowsMsvc
    tag => raise InvalidTag(field="manifest.target.operating_system_abi", tag~)
  }
}

///|
fn write_endianness(writer : ByteWriter, value : @native.Endianness) -> Unit {
  writer.write_u8(
    match value {
      Little => 0
      Big => 1
    },
  )
}

///|
fn read_endianness(
  reader : ByteReader,
) -> @native.Endianness raise ArtifactDecodeError {
  match reader.read_u8("manifest.target.endianness") {
    0 => Little
    1 => Big
    tag => raise InvalidTag(field="manifest.target.endianness", tag~)
  }
}

///|
fn write_pointer_width(writer : ByteWriter, value : PointerWidth) -> Unit {
  match value {
    Bits64 => writer.write_u8(0)
  }
}

///|
fn read_pointer_width(
  reader : ByteReader,
) -> PointerWidth raise ArtifactDecodeError {
  match reader.read_u8("manifest.target.pointer_width") {
    0 => Bits64
    tag => raise InvalidTag(field="manifest.target.pointer_width", tag~)
  }
}

///|
fn write_optimization_level(
  writer : ByteWriter,
  value : OptimizationLevel,
) -> Unit {
  writer.write_u8(
    match value {
      O0 => 0
      O1 => 1
      O2 => 2
      O3 => 3
    },
  )
}

///|
fn read_optimization_level(
  reader : ByteReader,
) -> OptimizationLevel raise ArtifactDecodeError {
  match reader.read_u8("manifest.policy.optimization_level") {
    0 => O0
    1 => O1
    2 => O2
    3 => O3
    tag => raise InvalidTag(field="manifest.policy.optimization_level", tag~)
  }
}

///|
fn write_code_model(writer : ByteWriter, value : CodeModel) -> Unit {
  writer.write_u8(
    match value {
      Small => 0
      Large => 1
    },
  )
}

///|
fn read_code_model(reader : ByteReader) -> CodeModel raise ArtifactDecodeError {
  match reader.read_u8("manifest.policy.code_model") {
    0 => Small
    1 => Large
    tag => raise InvalidTag(field="manifest.policy.code_model", tag~)
  }
}

///|
fn write_call_binding(writer : ByteWriter, value : CallBinding) -> Unit {
  writer.write_u8(
    match value {
      StableEntry => 0
      DirectBody => 1
    },
  )
}

///|
fn read_call_binding(
  reader : ByteReader,
) -> CallBinding raise ArtifactDecodeError {
  match reader.read_u8("manifest.policy.call_binding") {
    0 => StableEntry
    1 => DirectBody
    tag => raise InvalidTag(field="manifest.policy.call_binding", tag~)
  }
}

///|
fn write_value_type(writer : ByteWriter, value : @native.ValueType) -> Unit {
  writer.write_u8(
    match value {
      I32 => 0
      I64 => 1
      F32 => 2
      F64 => 3
      V128 => 4
      Ptr64 => 5
      GcRef64 => 6
    },
  )
}

///|
fn read_value_type(
  reader : ByteReader,
  field : String,
) -> @native.ValueType raise ArtifactDecodeError {
  match reader.read_u8(field) {
    0 => I32
    1 => I64
    2 => F32
    3 => F64
    4 => V128
    5 => Ptr64
    6 => GcRef64
    tag => raise InvalidTag(field~, tag~)
  }
}

///|
fn write_signature(
  writer : ByteWriter,
  signature : @native.Signature,
  field : String,
) -> Unit raise ArtifactEncodeError {
  writer.write_u32(signature.params.length(), field + ".params.length")
  for value in signature.params {
    write_value_type(writer, value)
  }
  writer.write_u32(signature.results.length(), field + ".results.length")
  for value in signature.results {
    write_value_type(writer, value)
  }
}

///|
fn read_signature(
  reader : ByteReader,
  field : String,
) -> @native.Signature raise ArtifactDecodeError {
  let params_count = reader.read_count(
    field + ".params.length",
    reader.limits.max_signature_values,
  )
  let params : Array[@native.ValueType] = []
  for _ in 0..<params_count {
    params.push(read_value_type(reader, field + ".params"))
  }
  let results_count = reader.read_count(
    field + ".results.length",
    reader.limits.max_signature_values,
  )
  let results : Array[@native.ValueType] = []
  for _ in 0..<results_count {
    results.push(read_value_type(reader, field + ".results"))
  }
  Signature(params, results)
}

///|
/// Parse canonical `"wasm.func.<nonnegative_decimal_int32>"` symbol names
/// without allocating intermediate substrings. Returns `None` for any
/// non-canonical or non-matching symbol name so round-tripping is lossless.
pub fn parse_default_wasm_func_symbol(name : String) -> Int32? {
  // Prefix "wasm.func." is 10 ASCII code units.
  let len = name.length()
  if len <= 10 || len > 20 {
    return None
  }
  if name.code_unit_at(0) != 'w'.to_int().to_uint16() ||
    name.code_unit_at(1) != 'a'.to_int().to_uint16() ||
    name.code_unit_at(2) != 's'.to_int().to_uint16() ||
    name.code_unit_at(3) != 'm'.to_int().to_uint16() ||
    name.code_unit_at(4) != '.'.to_int().to_uint16() ||
    name.code_unit_at(5) != 'f'.to_int().to_uint16() ||
    name.code_unit_at(6) != 'u'.to_int().to_uint16() ||
    name.code_unit_at(7) != 'n'.to_int().to_uint16() ||
    name.code_unit_at(8) != 'c'.to_int().to_uint16() ||
    name.code_unit_at(9) != '.'.to_int().to_uint16() {
    return None
  }
  let first = name.code_unit_at(10).to_int() - '0'.to_int()
  if first < 0 || first > 9 || (first == 0 && len > 11) {
    return None
  }
  let mut acc : Int64 = first.to_int64()
  for i in 11..<len {
    let digit = name.code_unit_at(i).to_int() - '0'.to_int()
    if digit < 0 || digit > 9 {
      return None
    }
    acc = acc * 10L + digit.to_int64()
    if acc > 0x7FFF_FFFFL {
      return None
    }
  }
  Some(acc.to_int())
}

///|
fn write_cold_byte_offset_mode(
  writer : ByteWriter,
  byte_offset : Int64?,
) -> Int32 {
  match byte_offset {
    None => 0
    Some(off) =>
      if off >= 0L && off <= 0x7FFF_FFFFL {
        1
      } else {
        writer |> ignore
        2
      }
  }
}

///|
fn write_cold_byte_offset_payload(
  writer : ByteWriter,
  byte_offset : Int64?,
) -> Unit {
  match byte_offset {
    None => ()
    Some(off) =>
      if off >= 0L && off <= 0x7FFF_FFFFL {
        writer.write_u32_unchecked(off.to_int())
      } else {
        writer.write_i64(off)
      }
  }
}

///|
fn read_cold_byte_offset_payload(
  reader : ByteReader,
  mode : Int32,
  field : String,
) -> Int64? raise ArtifactDecodeError {
  match mode {
    0 => None
    1 => Some(reader.read_u32(field).to_int64())
    2 => Some(reader.read_i64(field))
    tag => raise InvalidTag(field~, tag~)
  }
}

///|
fn write_cold_origin(
  writer : ByteWriter,
  field : String,
  origin : @native.InlineOrigin,
) -> Unit raise ArtifactEncodeError {
  if origin.caller is Some(caller) {
    write_cold_origin(writer, field, caller)
  }
  writer.write_u32_suffix(
    origin.function_index,
    field,
    ".inline_origin.function_index",
  )
  let mode = write_cold_byte_offset_mode(writer, origin.byte_offset)
  writer.write_u8(mode)
  write_cold_byte_offset_payload(writer, origin.byte_offset)
}

///|
fn write_cold_source(
  writer : ByteWriter,
  source : @native.SourceLocation,
  file_indices : Map[String, Int32],
  field : String,
) -> Unit raise ArtifactEncodeError {
  let file_idx = if file_indices.length() <= 1 {
    0
  } else {
    file_indices.get(source.file).unwrap_or(0)
  }
  let has_line_col = source.line != 0 || source.column != 0
  let offset_mode = write_cold_byte_offset_mode(writer, source.byte_offset)
  let mut frame = source.inline_origin
  let mut depth = 0
  while frame is Some(origin) {
    depth += 1
    if depth > 127 {
      raise InvalidArtifactField(field~, message="too many inline frames")
    }
    frame = origin.caller
  }
  let wide_file = file_idx >= 256
  let header = (if has_line_col { 1 } else { 0 }) |
    (offset_mode << 1) |
    (if depth > 0 { 8 } else { 0 }) |
    (if wide_file { 16 } else { 0 })
  writer.write_u8(header)
  if wide_file {
    writer.write_u32_suffix(file_idx, field, ".file")
  } else {
    writer.write_u8(file_idx)
  }
  if has_line_col {
    writer.write_u32_suffix(source.line, field, ".line")
    writer.write_u32_suffix(source.column, field, ".column")
  }
  write_cold_byte_offset_payload(writer, source.byte_offset)
  if depth > 0 && source.inline_origin is Some(origin) {
    writer.write_u8(depth)
    write_cold_origin(writer, field, origin)
  }
}

///|
fn read_cold_source(
  reader : ByteReader,
  source_files : Array[String],
  field : String,
) -> @native.SourceLocation raise ArtifactDecodeError {
  let header = reader.read_u8(field + ".flags")
  if (header & -32) != 0 {
    raise InvalidTag(field=field + ".flags", tag=header)
  }
  let file_idx = if (header & 16) != 0 {
    reader.read_u32(field + ".file")
  } else {
    reader.read_u8(field + ".file")
  }
  if file_idx < 0 || file_idx >= source_files.length() {
    raise InvalidValue(
      field=field + ".file",
      message="invalid file table index",
    )
  }
  let file = source_files[file_idx]
  let (line, column) = if (header & 1) != 0 {
    (reader.read_u32(field + ".line"), reader.read_u32(field + ".column"))
  } else {
    (0, 0)
  }
  let byte_offset = read_cold_byte_offset_payload(
    reader,
    (header >> 1) & 3,
    field + ".byte_offset",
  )
  let mut inline_origin = None
  if (header & 8) != 0 {
    let depth = reader.read_u8(field + ".inline_origin.depth")
    if depth <= 0 || depth > 127 {
      raise InvalidValue(
        field=field + ".inline_origin.depth",
        message="invalid inline frame depth",
      )
    }
    for _ in 0..<depth {
      let function_index = reader.read_u32(
        field + ".inline_origin.function_index",
      )
      let mode = reader.read_u8(field + ".inline_origin.byte_offset.mode")
      let frame_offset = read_cold_byte_offset_payload(
        reader,
        mode,
        field + ".inline_origin.byte_offset",
      )
      inline_origin = Some(@native.InlineOrigin::{
        function_index,
        byte_offset: frame_offset,
        caller: inline_origin,
      })
    }
  }
  SourceLocation(file, line, column, byte_offset~, inline_origin~)
}

///|
fn write_cold_optional_source(
  writer : ByteWriter,
  source : @native.SourceLocation?,
  file_indices : Map[String, Int32],
  field : String,
) -> Unit raise ArtifactEncodeError {
  match source {
    None => writer.write_bool(false)
    Some(value) => {
      writer.write_bool(true)
      write_cold_source(writer, value, file_indices, field)
    }
  }
}

///|
fn read_cold_optional_source(
  reader : ByteReader,
  source_files : Array[String],
  field : String,
) -> @native.SourceLocation? raise ArtifactDecodeError {
  if reader.read_bool(field + ".present") {
    Some(read_cold_source(reader, source_files, field))
  } else {
    None
  }
}

///|
fn encode_relocation_kind_tag(kind : @code_object.RelocationKind) -> Int32 {
  match kind {
    AArch64Call26 => 0
    AArch64Jump26 => 1
    AArch64Page21 => 2
    AArch64PageOffset12 => 3
    X64PcRelative32 => 4
    Absolute64 => 5
  }
}

///|
fn decode_relocation_kind_tag(
  tag : Int32,
) -> @code_object.RelocationKind raise ArtifactDecodeError {
  match tag {
    0 => AArch64Call26
    1 => AArch64Jump26
    2 => AArch64Page21
    3 => AArch64PageOffset12
    4 => X64PcRelative32
    5 => Absolute64
    _ => raise InvalidTag(field="function.relocation.kind", tag~)
  }
}

///|
fn write_compact_relocation(
  writer : ByteWriter,
  relocation : @code_object.Relocation,
  symbol_indices : Map[String, Int32],
) -> Unit raise ArtifactEncodeError {
  writer.write_u32(relocation.offset, "function.relocation.offset")
  let kind_bits = encode_relocation_kind_tag(relocation.kind)
  let addend_bit = if relocation.addend != 0L { 32 } else { 0 }
  match relocation.target {
    Code(symbol) =>
      match parse_default_wasm_func_symbol(symbol.name) {
        Some(func_idx) => {
          writer.write_u8(kind_bits | (0 << 3) | addend_bit)
          writer.write_u32_unchecked(func_idx)
        }
        None => {
          let sym_idx = symbol_indices.get(symbol.name).unwrap_or(0)
          writer.write_u8(kind_bits | (1 << 3) | addend_bit)
          writer.write_u32_unchecked(sym_idx)
        }
      }
    External(symbol) => {
      let sym_idx = symbol_indices.get(symbol.name).unwrap_or(0)
      writer.write_u8(kind_bits | (2 << 3) | addend_bit)
      writer.write_u32_unchecked(sym_idx)
    }
    Data(symbol) => {
      let sym_idx = symbol_indices.get(symbol.name).unwrap_or(0)
      writer.write_u8(kind_bits | (3 << 3) | addend_bit)
      writer.write_u32_unchecked(sym_idx)
    }
  }
  if relocation.addend != 0L {
    writer.write_i64(relocation.addend)
  }
}

///|
fn read_compact_relocation(
  reader : ByteReader,
  symbols : Array[String],
  code_symbol_cache : Map[Int32, @code_object.RelocationTarget],
  symbol_target_cache : FixedArray[@code_object.RelocationTarget?],
) -> @code_object.Relocation raise ArtifactDecodeError {
  let offset = reader.read_u32("function.relocation.offset")
  let packed = reader.read_u8("function.relocation.kind")
  if (packed & -64) != 0 {
    raise InvalidTag(field="function.relocation.kind", tag=packed)
  }
  let kind = decode_relocation_kind_tag(packed & 7)
  let target_tag = (packed >> 3) & 3
  let target : @code_object.RelocationTarget = if target_tag == 0 {
    let func_idx = reader.read_u32("function.relocation.target.code")
    match code_symbol_cache.get(func_idx) {
      Some(cached) => cached
      None => {
        let built = @code_object.RelocationTarget::Code(
          CodeSymbol("wasm.func.\{func_idx}"),
        )
        code_symbol_cache[func_idx] = built
        built
      }
    }
  } else {
    let sym_idx = reader.read_u32("function.relocation.target")
    if sym_idx < 0 || sym_idx >= symbols.length() {
      raise InvalidValue(
        field="function.relocation.target",
        message="invalid symbol table index",
      )
    }
    let cache_slot = sym_idx * 3 + (target_tag - 1)
    match symbol_target_cache[cache_slot] {
      Some(cached) => cached
      None => {
        let name = symbols[sym_idx]
        let built : @code_object.RelocationTarget = match target_tag {
          1 => Code(CodeSymbol(name))
          2 => External(ExternalSymbol(name))
          _ => Data(DataSymbol(name))
        }
        symbol_target_cache[cache_slot] = Some(built)
        built
      }
    }
  }
  let addend = if (packed & 32) != 0 {
    reader.read_i64("function.relocation.addend")
  } else {
    0L
  }
  Relocation(offset, kind, target, addend~)
}

///|
fn write_trap_reason(writer : ByteWriter, reason : @native.TrapReason) -> Unit {
  match reason {
    Unreachable => writer.write_u8(0)
    IntegerDivisionByZero => writer.write_u8(1)
    IntegerOverflow => writer.write_u8(2)
    InvalidConversionToInteger => writer.write_u8(3)
    MemoryOutOfBounds => writer.write_u8(4)
    NullReference => writer.write_u8(7)
    UnalignedAtomic => writer.write_u8(8)
    UnsupportedOperation => writer.write_u8(9)
    StackOverflow => writer.write_u8(10)
    User(value) => {
      writer.write_u8(11)
      writer.write_i64(value.to_int64())
    }
  }
}

///|
fn read_trap_reason(
  reader : ByteReader,
) -> @native.TrapReason raise ArtifactDecodeError {
  match reader.read_u8("function.trap.reason") {
    0 => Unreachable
    1 => IntegerDivisionByZero
    2 => IntegerOverflow
    3 => InvalidConversionToInteger
    4 => MemoryOutOfBounds
    5 => User(7)
    6 => User(2)
    7 => NullReference
    8 => UnalignedAtomic
    9 => UnsupportedOperation
    10 => StackOverflow
    11 => User(reader.read_int_from_i64("function.trap.reason.user"))
    12 => User(11)
    13 => User(12)
    14 => User(13)
    tag => raise InvalidTag(field="function.trap.reason", tag~)
  }
}

///|
fn write_safepoint_kind(
  writer : ByteWriter,
  kind : @native.SafepointKind,
) -> Unit {
  writer.write_u8(
    match kind {
      Gc => 0
      Cancellation => 1
      GcAndCancellation => 2
    },
  )
}

///|
fn read_safepoint_kind(
  reader : ByteReader,
) -> @native.SafepointKind raise ArtifactDecodeError {
  match reader.read_u8("function.safepoint.kind") {
    0 => Gc
    1 => Cancellation
    2 => GcAndCancellation
    tag => raise InvalidTag(field="function.safepoint.kind", tag~)
  }
}

///|
fn write_register_bank(
  writer : ByteWriter,
  bank : @code_object.RegisterBank,
) -> Unit {
  writer.write_u8(
    match bank {
      Int => 0
      FpVector => 1
    },
  )
}

///|
fn read_register_bank(
  reader : ByteReader,
  field : String,
) -> @code_object.RegisterBank raise ArtifactDecodeError {
  match reader.read_u8(field) {
    0 => Int
    1 => FpVector
    tag => raise InvalidTag(field~, tag~)
  }
}

///|
fn write_root_location(
  writer : ByteWriter,
  root : @code_object.RootLocation,
) -> Unit raise ArtifactEncodeError {
  match root {
    Register(bank, index) => {
      writer.write_u8(0)
      write_register_bank(writer, bank)
      writer.write_u32(index, "function.safepoint.root.register")
    }
    Stack(offset~, ty~) => {
      writer.write_u8(1)
      writer.write_i64(offset.to_int64())
      write_value_type(writer, ty)
    }
  }
}

///|
fn read_root_location(
  reader : ByteReader,
) -> @code_object.RootLocation raise ArtifactDecodeError {
  match reader.read_u8("function.safepoint.root") {
    0 =>
      Register(
        read_register_bank(reader, "function.safepoint.root.register_bank"),
        reader.read_u32("function.safepoint.root.register"),
      )
    1 =>
      Stack(
        offset=reader.read_int_from_i64("function.safepoint.root.stack_offset"),
        ty=read_value_type(reader, "function.safepoint.root.stack_type"),
      )
    tag => raise InvalidTag(field="function.safepoint.root", tag~)
  }
}

///|
fn write_unwind_operation(
  writer : ByteWriter,
  operation : @code_object.UnwindOperation,
) -> Unit raise ArtifactEncodeError {
  match operation {
    StackAlloc(size~) => {
      writer.write_u8(0)
      writer.write_u32(size, "function.unwind.stack_size")
    }
    SetFramePointer(bank, index, cfa_offset~) => {
      writer.write_u8(1)
      write_register_bank(writer, bank)
      writer.write_u32(index, "function.unwind.register")
      writer.write_i64(cfa_offset.to_int64())
    }
    SaveRegister(bank, index, cfa_offset~) => {
      writer.write_u8(2)
      write_register_bank(writer, bank)
      writer.write_u32(index, "function.unwind.register")
      writer.write_i64(cfa_offset.to_int64())
    }
  }
}

///|
fn read_unwind_operation(
  reader : ByteReader,
) -> @code_object.UnwindOperation raise ArtifactDecodeError {
  match reader.read_u8("function.unwind.operation") {
    0 => StackAlloc(size=reader.read_u32("function.unwind.stack_size"))
    1 =>
      SetFramePointer(
        read_register_bank(reader, "function.unwind.register_bank"),
        reader.read_u32("function.unwind.register"),
        cfa_offset=reader.read_int_from_i64("function.unwind.cfa_offset"),
      )
    2 =>
      SaveRegister(
        read_register_bank(reader, "function.unwind.register_bank"),
        reader.read_u32("function.unwind.register"),
        cfa_offset=reader.read_int_from_i64("function.unwind.cfa_offset"),
      )
    tag => raise InvalidTag(field="function.unwind.operation", tag~)
  }
}

///|
fn write_digest(
  writer : ByteWriter,
  digest : Digest,
  field : String,
) -> Unit raise ArtifactEncodeError {
  if digest.bytes.length() != 32 {
    raise InvalidArtifactField(
      field~,
      message="expected exactly 32 SHA-256 bytes",
    )
  }
  writer.write_bytes(digest.bytes)
}

///|
fn read_digest(
  reader : ByteReader,
  field : String,
) -> Digest raise ArtifactDecodeError {
  { bytes: reader.read_raw(32, field), }
}

///|
fn write_manifest(
  writer : ByteWriter,
  manifest : CompatibilityManifest,
) -> Unit raise ArtifactEncodeError {
  if manifest.format_version != FORMAT_VERSION {
    raise InvalidArtifactField(
      field="manifest.format_version",
      message="expected version \{FORMAT_VERSION}",
    )
  }
  write_architecture(writer, manifest.target.architecture)
  write_os_abi(writer, manifest.target.operating_system_abi)
  write_endianness(writer, manifest.target.endianness)
  write_pointer_width(writer, manifest.target.pointer_width)
  writer.write_u32(
    manifest.required_cpu_features.length(),
    "manifest.required_cpu_features.length",
  )
  for feature in manifest.required_cpu_features {
    writer.write_string(feature.name, "manifest.required_cpu_features.name")
  }
  writer.write_u32(manifest.jit_abi_version, "manifest.jit_abi_version")
  writer.write_string(manifest.codegen_revision, "manifest.codegen_revision")
  writer.write_string(
    manifest.module_identity.name,
    "manifest.module_identity.name",
  )
  write_digest(
    writer,
    manifest.module_identity.source_digest,
    "manifest.module_identity.source_digest",
  )
  write_digest(
    writer,
    manifest.module_identity.semantic_features_digest,
    "manifest.module_identity.semantic_features_digest",
  )
  write_optimization_level(writer, manifest.policy.optimization_level)
  write_code_model(writer, manifest.policy.code_model)
  write_call_binding(writer, manifest.policy.call_binding)
  writer.write_bool(manifest.policy.nan_canonicalization)
  writer.write_bool(manifest.policy.cancellation_safepoints)
  writer.write_bool(manifest.policy.debug_info)
  match manifest.context_shape {
    Legacy => writer.write_bool(false)
    Module(memories, tables, globals) => {
      writer.write_bool(true)
      writer.write_u32(memories, "context.memories")
      writer.write_u32(tables, "context.tables")
      writer.write_u32(globals, "context.globals")
    }
  }
}

///|
fn read_manifest(
  reader : ByteReader,
) -> CompatibilityManifest raise ArtifactDecodeError {
  let target : TargetSpec = {
    architecture: read_architecture(reader),
    operating_system_abi: read_os_abi(reader),
    endianness: read_endianness(reader),
    pointer_width: read_pointer_width(reader),
  }
  let feature_count = reader.read_count(
    "manifest.required_cpu_features.length",
    reader.limits.max_cpu_features,
  )
  let required_cpu_features : Array[CpuFeature] = []
  for _ in 0..<feature_count {
    required_cpu_features.push({
      name: reader.read_string("manifest.required_cpu_features.name"),
    })
  }
  let jit_abi_version = reader.read_u32("manifest.jit_abi_version")
  let codegen_revision = reader.read_string("manifest.codegen_revision")
  let module_identity : ModuleIdentity = {
    name: reader.read_string("manifest.module_identity.name"),
    source_digest: read_digest(reader, "manifest.module_identity.source_digest"),
    semantic_features_digest: read_digest(
      reader, "manifest.module_identity.semantic_features_digest",
    ),
  }
  let policy : CompilationPolicy = {
    optimization_level: read_optimization_level(reader),
    code_model: read_code_model(reader),
    call_binding: read_call_binding(reader),
    nan_canonicalization: reader.read_bool(
      "manifest.policy.nan_canonicalization",
    ),
    cancellation_safepoints: reader.read_bool(
      "manifest.policy.cancellation_safepoints",
    ),
    debug_info: reader.read_bool("manifest.policy.debug_info"),
  }
  let context_shape : @context_layout.ContextShape = if reader.read_bool(
      "context.shaped",
    ) {
    Module(
      reader.read_u32("context.memories"),
      reader.read_u32("context.tables"),
      reader.read_u32("context.globals"),
    )
  } else {
    Legacy
  }
  {
    context_shape,
    format_version: FORMAT_VERSION,
    target,
    required_cpu_features,
    jit_abi_version,
    codegen_revision,
    module_identity,
    policy,
  }
}

///|
fn write_import(
  writer : ByteWriter,
  import_ : ImportIdentity,
) -> Unit raise ArtifactEncodeError {
  writer.write_u32(import_.function_index, "import.function_index")
  writer.write_string(import_.module_name, "import.module_name")
  writer.write_string(import_.function_name, "import.function_name")
  writer.write_string(import_.symbol.name, "import.symbol")
  write_signature(writer, import_.signature, "import.signature")
}

///|
fn read_import(reader : ByteReader) -> ImportIdentity raise ArtifactDecodeError {
  {
    function_index: reader.read_u32("import.function_index"),
    module_name: reader.read_string("import.module_name"),
    function_name: reader.read_string("import.function_name"),
    symbol: ExternalSymbol(reader.read_string("import.symbol")),
    signature: read_signature(reader, "import.signature"),
  }
}

///|
fn write_function_cold(
  writer : ByteWriter,
  function : FunctionCode,
  file_indices : Map[String, Int32],
) -> (Int32, Int32) raise ArtifactEncodeError {
  let has_trap_sources = function.traps.any(t => t.source is Some(_))
  let has_sp_sources = function.safepoints.any(s => s.source is Some(_))
  if function.sources.is_empty() &&
    function.traps.is_empty() &&
    function.unwind.is_empty() &&
    !has_sp_sources {
    return (0, 0)
  }
  let start = writer.bytes.length()
  for site in function.sources {
    writer.write_u32(site.offset, "function.source.offset")
    writer.write_u32(site.length, "function.source.length")
    write_cold_source(writer, site.source, file_indices, "function.source")
  }
  if !function.traps.is_empty() {
    writer.write_bool(has_trap_sources)
    for site in function.traps {
      writer.write_u32(site.offset, "function.trap.offset")
      write_trap_reason(writer, site.reason)
      if has_trap_sources {
        write_cold_optional_source(
          writer,
          site.source,
          file_indices,
          "function.trap.source",
        )
      }
    }
  }
  writer.write_bool(has_sp_sources)
  if has_sp_sources {
    for site in function.safepoints {
      write_cold_optional_source(
        writer,
        site.source,
        file_indices,
        "function.safepoint.source",
      )
    }
  }
  for directive in function.unwind {
    writer.write_u32(directive.offset, "function.unwind.offset")
    write_unwind_operation(writer, directive.operation)
  }
  (start, writer.bytes.length() - start)
}

///|
/// Decode only the `SourceSite` records of one function's cold diagnostics
/// slice (used on demand during trap/PC symbolization without materializing
/// trap/safepoint source annotations).
pub fn decode_cold_source_sites_only(
  raw : Bytes,
  source_count : Int32,
  source_files : Array[String],
  limits~ : DecodeLimits = DecodeLimits::default(),
) -> Array[@code_object.SourceSite] raise ArtifactDecodeError {
  if source_count < 0 || source_count > limits.max_sources_per_function {
    raise LimitExceeded(
      field="function.sources.length",
      count=source_count,
      limit=limits.max_sources_per_function,
    )
  }
  if source_count == 0 || raw.length() == 0 {
    return []
  }
  let reader = ByteReader(raw, limits)
  let sources : Array[@code_object.SourceSite] = Array(capacity=source_count)
  for _ in 0..<source_count {
    let offset = reader.read_u32("function.source.offset")
    let length = reader.read_u32("function.source.length")
    sources.push(
      SourceSite(
        offset,
        read_cold_source(reader, source_files, "function.source"),
        length~,
      ),
    )
  }
  sources
}

///|
/// Decode a function's complete cold diagnostic slice, including `SourceSite`s,
/// `TrapSite`s, optional `SafepointSite` source locations, and `UnwindDirective`s.
pub fn decode_cold_function_diagnostics(
  raw : Bytes,
  source_count : Int32,
  trap_count : Int32,
  unwind_count : Int32,
  source_files : Array[String],
  safepoints : Array[@code_object.SafepointSite],
  limits~ : DecodeLimits = DecodeLimits::default(),
) -> (
  Array[@code_object.SourceSite],
  Array[@code_object.TrapSite],
  Array[@code_object.SafepointSite],
  Array[@code_object.UnwindDirective],
) raise ArtifactDecodeError {
  if source_count < 0 || source_count > limits.max_sources_per_function {
    raise LimitExceeded(
      field="function.sources.length",
      count=source_count,
      limit=limits.max_sources_per_function,
    )
  }
  if trap_count < 0 || trap_count > limits.max_traps_per_function {
    raise LimitExceeded(
      field="function.traps.length",
      count=trap_count,
      limit=limits.max_traps_per_function,
    )
  }
  if unwind_count < 0 ||
    unwind_count > limits.max_unwind_directives_per_function {
    raise LimitExceeded(
      field="function.unwind.length",
      count=unwind_count,
      limit=limits.max_unwind_directives_per_function,
    )
  }
  if raw.length() == 0 {
    if source_count != 0 || trap_count != 0 || unwind_count != 0 {
      raise Truncated(field="function.source", offset=0, needed=1, remaining=0)
    }
    return ([], [], safepoints, [])
  }
  let reader = ByteReader(raw, limits)
  let sources : Array[@code_object.SourceSite] = Array(capacity=source_count)
  for _ in 0..<source_count {
    let offset = reader.read_u32("function.source.offset")
    let length = reader.read_u32("function.source.length")
    sources.push(
      SourceSite(
        offset,
        read_cold_source(reader, source_files, "function.source"),
        length~,
      ),
    )
  }
  let full_traps : Array[@code_object.TrapSite] = if trap_count == 0 {
    []
  } else {
    let has_trap_sources = reader.read_bool("function.traps.sources.present")
    let out : Array[@code_object.TrapSite] = Array(capacity=trap_count)
    for _ in 0..<trap_count {
      let offset = reader.read_u32("function.trap.offset")
      let reason = read_trap_reason(reader)
      let source = if has_trap_sources {
        read_cold_optional_source(reader, source_files, "function.trap.source")
      } else {
        None
      }
      out.push(TrapSite(offset, reason, source?))
    }
    out
  }
  let full_safepoints = if reader.read_bool(
      "function.safepoints.sources.present",
    ) {
    let out : Array[@code_object.SafepointSite] = Array(
      capacity=safepoints.length(),
    )
    for site in safepoints {
      let source = read_cold_optional_source(
        reader, source_files, "function.safepoint.source",
      )
      out.push(
        SafepointSite(
          site.offset,
          site.kind,
          site.roots,
          source?,
          stack_map?=site.stack_map,
        ),
      )
    }
    out
  } else {
    safepoints
  }
  let unwind : Array[@code_object.UnwindDirective] = if unwind_count == 0 {
    []
  } else {
    let out : Array[@code_object.UnwindDirective] = Array(capacity=unwind_count)
    for _ in 0..<unwind_count {
      out.push(
        UnwindDirective(
          reader.read_u32("function.unwind.offset"),
          read_unwind_operation(reader),
        ),
      )
    }
    out
  }
  if reader.remaining() != 0 {
    raise InvalidValue(
      field="function.sources.extent",
      message="trailing bytes in cold function diagnostics",
    )
  }
  (sources, full_traps, full_safepoints, unwind)
}

///|
fn write_function_hot(
  writer : ByteWriter,
  function : FunctionCode,
  sig_index : Int32,
  symbol_indices : Map[String, Int32],
  cold_offset : Int32,
  cold_length : Int32,
) -> Unit raise ArtifactEncodeError {
  let func_idx = function.identity.function_index
  writer.write_u32(func_idx, "function.identity.function_index")
  if parse_default_wasm_func_symbol(function.identity.symbol.name) ==
    Some(func_idx) {
    writer.write_u8(0)
  } else {
    writer.write_u8(1)
    writer.write_string(
      function.identity.symbol.name,
      "function.identity.symbol",
    )
  }
  writer.write_u32(sig_index, "function.identity.signature_index")
  writer.write_u32(function.entry_offset, "function.entry_offset")
  writer.write_u32(function.frame_size, "function.frame_size")
  writer.write_u32(function.code.length(), "function.code.length")
  writer.write_u32(cold_offset, "function.sources.cold_offset")
  writer.write_u32(cold_length, "function.sources.cold_length")
  writer.write_u32(function.relocations.length(), "function.relocations.length")
  for relocation in function.relocations {
    write_compact_relocation(writer, relocation, symbol_indices)
  }
  writer.write_u32(function.sources.length(), "function.sources.length")
  writer.write_u32(function.traps.length(), "function.traps.length")
  writer.write_u32(function.unwind.length(), "function.unwind.length")
  writer.write_u32(function.safepoints.length(), "function.safepoints.length")
  for site in function.safepoints {
    writer.write_u32(site.offset, "function.safepoint.offset")
    write_safepoint_kind(writer, site.kind)
    writer.write_u32(site.roots.length(), "function.safepoint.roots.length")
    for root in site.roots {
      write_root_location(writer, root)
    }
    match site.stack_map {
      None => writer.write_bool(false)
      Some(stack_map) => {
        writer.write_bool(true)
        writer.write_u32(stack_map.id, "function.safepoint.stack_map.id")
        writer.write_u32(
          stack_map.argument_root_count,
          "function.safepoint.stack_map.argument_root_count",
        )
      }
    }
  }
}

///|
fn read_function_hot(
  reader : ByteReader,
  architecture : @code_object.Architecture,
  signatures : Array[@native.Signature],
  symbols : Array[String],
  code_symbol_cache : Map[Int32, @code_object.RelocationTarget],
  symbol_target_cache : FixedArray[@code_object.RelocationTarget?],
  total_code_bytes : Ref[Int32],
  lengths : Array[Int32],
  cold_slices : Array[ColdFunctionSlice],
) -> FunctionCode raise ArtifactDecodeError {
  let function_index = reader.read_u32("function.identity.function_index")
  let symbol_name = match reader.read_u8("function.identity.symbol.kind") {
    0 => "wasm.func.\{function_index}"
    1 => reader.read_string("function.identity.symbol")
    tag => raise InvalidTag(field="function.identity.symbol.kind", tag~)
  }
  let sig_idx = reader.read_u32("function.identity.signature_index")
  if sig_idx < 0 || sig_idx >= signatures.length() {
    raise InvalidValue(
      field="function.identity.signature_index",
      message="invalid signature table index",
    )
  }
  let identity : FunctionIdentity = {
    function_index,
    symbol: CodeSymbol(symbol_name),
    signature: signatures[sig_idx],
  }
  let entry_offset = reader.read_u32("function.entry_offset")
  let frame_size = reader.read_u32("function.frame_size")
  let code_count = reader.read_count(
    "function.code.length",
    reader.limits.max_code_bytes_per_function,
  )
  if code_count > reader.limits.max_total_code_bytes - total_code_bytes.val {
    raise LimitExceeded(
      field="artifact.total_code_bytes",
      count=total_code_bytes.val + code_count,
      limit=reader.limits.max_total_code_bytes,
    )
  }
  total_code_bytes.val += code_count
  lengths.push(code_count)
  let entry_alignment = if architecture == AArch64 { 4 } else { 1 }
  if entry_offset >= code_count || entry_offset % entry_alignment != 0 {
    raise InvalidValue(
      field="function.entry_offset",
      message="offset is outside code or violates target instruction alignment",
    )
  }
  let cold_offset = reader.read_u32("function.sources.cold_offset")
  let cold_length = reader.read_u32("function.sources.cold_length")
  let relocation_count = reader.read_count(
    "function.relocations.length",
    reader.limits.max_relocations_per_function,
  )
  let relocations : Array[@code_object.Relocation] = if relocation_count == 0 {
    []
  } else {
    let out = Array(capacity=relocation_count)
    for _ in 0..<relocation_count {
      out.push(
        read_compact_relocation(
          reader, symbols, code_symbol_cache, symbol_target_cache,
        ),
      )
    }
    out
  }
  let source_count = reader.read_count(
    "function.sources.length",
    reader.limits.max_sources_per_function,
  )
  let trap_count = reader.read_count(
    "function.traps.length",
    reader.limits.max_traps_per_function,
  )
  let unwind_count = reader.read_count(
    "function.unwind.length",
    reader.limits.max_unwind_directives_per_function,
  )
  cold_slices.push({
    offset: cold_offset,
    length: cold_length,
    source_count,
    trap_count,
    unwind_count,
  })
  let safepoint_count = reader.read_count(
    "function.safepoints.length",
    reader.limits.max_safepoints_per_function,
  )
  let safepoints : Array[@code_object.SafepointSite] = if safepoint_count == 0 {
    []
  } else {
    let out : Array[@code_object.SafepointSite] = Array(
      capacity=safepoint_count,
    )
    for _ in 0..<safepoint_count {
      let offset = reader.read_u32("function.safepoint.offset")
      let kind = read_safepoint_kind(reader)
      let root_count = reader.read_count(
        "function.safepoint.roots.length",
        reader.limits.max_roots_per_safepoint,
      )
      let roots : Array[@code_object.RootLocation] = Array(capacity=root_count)
      for _ in 0..<root_count {
        roots.push(read_root_location(reader))
      }
      let stack_map = if reader.read_bool(
          "function.safepoint.stack_map.present",
        ) {
        Some(
          @native.StackMapMetadata(
            reader.read_u32("function.safepoint.stack_map.id"),
            argument_root_count=reader.read_u32(
              "function.safepoint.stack_map.argument_root_count",
            ),
          ),
        )
      } else {
        None
      }
      out.push(SafepointSite(offset, kind, roots, stack_map?))
    }
    out
  }
  {
    identity,
    entry_offset,
    frame_size,
    code: [],
    relocations,
    sources: [],
    traps: [],
    safepoints,
    unwind: [],
  }
}

///|
/// Keep metadata off the executable pages. The code section extends to EOF.
fn image_start(position : Int32, target : TargetSpec) -> Int32 {
  let alignment = match target.operating_system_abi {
    MacOS => 16384
    WindowsMsvc => 65536
    LinuxGnu | LinuxMusl =>
      if target.architecture is AArch64 {
        65536
      } else {
        4096
      }
  }
  (position + alignment - 1) & -alignment
}

///|
/// Encode a v15 Cwasm artifact with hot execution metadata separated from cold
/// source diagnostics, followed by page-aligned machine code and veneers.
pub fn encode(
  artifact : Artifact,
  module_summary~ : ModuleCacheSummary = ModuleCacheSummary::default(),
) -> Bytes raise ArtifactEncodeError {
  let mut hot_estimated = 512 + artifact.imports.length() * 64
  let mut cold_estimated = 0
  for function in artifact.functions {
    hot_estimated += 48 +
      function.relocations.length() * 12 +
      function.safepoints.length() * 16
    cold_estimated += function.sources.length() * 16 +
      function.traps.length() * 12 +
      function.unwind.length() * 12
  }
  let precomputed_layout = if artifact.functions.is_empty() {
    None
  } else {
    image_layout(artifact.functions)
  }

  // Collect interned tables (source files, non-default relocation symbols, signatures).
  let source_files : Array[String] = []
  let file_indices : Map[String, Int32] = Map([])
  let mut last_interned_file = ""
  let mut has_last_file = false
  fn intern_file(file : String) -> Unit {
    if has_last_file &&
      (physical_equal(file, last_interned_file) || file == last_interned_file) {
      return
    }
    last_interned_file = file
    has_last_file = true
    if !file_indices.contains(file) {
      let idx = source_files.length()
      source_files.push(file)
      file_indices[file] = idx
    }
  }
  let symbols : Array[String] = []
  let symbol_indices : Map[String, Int32] = Map([])
  fn intern_symbol(name : String) -> Unit {
    if !symbol_indices.contains(name) {
      let idx = symbols.length()
      symbols.push(name)
      symbol_indices[name] = idx
    }
  }
  let signatures : Array[@native.Signature] = []
  let sig_indices : Map[@native.Signature, Int32] = Map([])
  let func_sig_ids : Array[Int32] = Array(capacity=artifact.functions.length())
  for function in artifact.functions {
    let sig = function.identity.signature
    let sig_id = match sig_indices.get(sig) {
      Some(id) => id
      None => {
        let id = signatures.length()
        signatures.push(sig)
        sig_indices[sig] = id
        id
      }
    }
    func_sig_ids.push(sig_id)
    for reloc in function.relocations {
      match reloc.target {
        Code(symbol) =>
          if parse_default_wasm_func_symbol(symbol.name) is None {
            intern_symbol(symbol.name)
          }
        External(symbol) => intern_symbol(symbol.name)
        Data(symbol) => intern_symbol(symbol.name)
      }
    }
    for site in function.sources {
      intern_file(site.source.file)
    }
    for site in function.traps {
      if site.source is Some(src) {
        intern_file(src.file)
      }
    }
    for site in function.safepoints {
      if site.source is Some(src) {
        intern_file(src.file)
      }
    }
  }

  let cold_writer = ByteWriter::with_capacity(cold_estimated)
  let cold_offsets : Array[Int32] = Array(capacity=artifact.functions.length())
  let cold_lengths : Array[Int32] = Array(capacity=artifact.functions.length())
  for function in artifact.functions {
    let (off, len) = write_function_cold(cold_writer, function, file_indices)
    cold_offsets.push(off)
    cold_lengths.push(len)
  }
  let cold_sources_size = cold_writer.bytes.length()

  let total_meta_est = hot_estimated + cold_sources_size
  let initial_capacity = match precomputed_layout {
    Some(layout) => {
      let aligned_est = image_start(total_meta_est, artifact.manifest.target)
      if aligned_est > 0 && layout.size <= 0x7fffffff - aligned_est {
        aligned_est + layout.size
      } else {
        total_meta_est
      }
    }
    None => total_meta_est
  }
  let writer = ByteWriter::with_capacity(initial_capacity)
  writer.write_bytes(b"cwas")
  writer.write_u32(FORMAT_VERSION, "manifest.format_version")
  writer.write_u32(0, "artifact.metadata_size")
  write_manifest(writer, artifact.manifest)
  writer.write_u32(cold_sources_size, "artifact.cold_sources_size")
  if cold_sources_size > 0 {
    let cold_digest = @sha256.sha256(Bytes::from_array(cold_writer.bytes))
    write_digest(
      writer,
      { bytes: cold_digest, },
      "artifact.cold_sources.digest",
    )
  }
  writer.write_u32(
    module_summary.required_wasm_features,
    "artifact.summary.required_wasm_features",
  )
  if module_summary.compilation_units < 0L {
    raise InvalidArtifactField(
      field="artifact.summary.compilation_units",
      message="expected non-negative compilation units",
    )
  }
  writer.write_i64(module_summary.compilation_units)
  writer.write_u32(
    module_summary.max_compilation_depth,
    "artifact.summary.max_compilation_depth",
  )
  writer.write_bool(module_summary.uses_continuation_gc_storage)
  writer.write_u32(artifact.imports.length(), "artifact.imports.length")
  for import_ in artifact.imports {
    write_import(writer, import_)
  }
  writer.write_u32(artifact.functions.length(), "artifact.functions.length")
  writer.write_u32(source_files.length(), "artifact.source_files.length")
  for file in source_files {
    writer.write_string(file, "artifact.source_files.item")
  }
  writer.write_u32(symbols.length(), "artifact.symbols.length")
  for sym in symbols {
    writer.write_string(sym, "artifact.symbols.item")
  }
  writer.write_u32(signatures.length(), "artifact.signatures.length")
  for sig in signatures {
    write_signature(writer, sig, "function.identity.signature")
  }
  for i, function in artifact.functions {
    write_function_hot(
      writer,
      function,
      func_sig_ids[i],
      symbol_indices,
      cold_offsets[i],
      cold_lengths[i],
    )
  }
  let hot_metadata_size = writer.bytes.length()
  for shift in 0..<4 {
    writer.bytes[8 + shift] = (hot_metadata_size >> (shift * 8)).to_byte()
  }
  if cold_sources_size > 0 {
    if cold_sources_size > 0x7fffffff - hot_metadata_size {
      raise InvalidArtifactField(
        field="artifact.cold_sources_size",
        message="cold diagnostic section too large",
      )
    }
    writer.bytes.append(cold_writer.bytes)
  }
  if artifact.functions.is_empty() {
    return writer.finish()
  }
  guard precomputed_layout is Some(layout) else {
    raise InvalidArtifactField(
      field="artifact.image",
      message="code image too large",
    )
  }
  let all_metadata_end = writer.bytes.length()
  let start = image_start(all_metadata_end, artifact.manifest.target)
  if start < 0 || layout.size > 0x7fffffff - start {
    raise InvalidArtifactField(
      field="artifact.image",
      message="artifact too large",
    )
  }
  writer.bytes.resize(start + layout.size, b'\x00')
  for i, function in artifact.functions {
    function.code[:].blit_to(writer.bytes, dst_offset=start + layout.offsets[i])
  }
  Bytes::from_array(writer.bytes)
}

///|
/// Decode untrusted v15 Cwasm bytes into ordinary artifact data (including cold
/// source diagnostics and function bodies).
pub fn decode(
  data : Bytes,
  limits~ : DecodeLimits = DecodeLimits::default(),
) -> Artifact raise ArtifactDecodeError {
  decode_image(data, data.length(), limits, mapped=false).0
}

///|
/// Decode only hot execution metadata. Function bodies AND cold source
/// diagnostics remain in the mapped image until requested on demand.
pub fn decode_mapped(
  size : Int64,
  read : (Int32, Int32) -> Bytes,
  limits~ : DecodeLimits = DecodeLimits::default(),
) -> (Artifact, ImageLayout) raise ArtifactDecodeError {
  if size < 0L {
    raise InvalidValue(field="artifact.size", message="negative file size")
  }
  if size > limits.max_artifact_bytes.to_int64() {
    raise ArtifactTooLarge(size~, limit=limits.max_artifact_bytes)
  }
  let size = size.to_int()
  let header = ByteReader(read(0, Int32::min(12, size)), limits)
  let count = read_header(header)
  if count < 12 || count > size {
    raise InvalidValue(
      field="artifact.metadata_size",
      message="invalid metadata extent",
    )
  }
  decode_image(read(0, count), size, limits, mapped=true)
}

///|
/// Verify the SHA-256 integrity digest of a mapped artifact's cold diagnostic
/// section before trusting lazy per-function diagnostic slices.
pub fn verify_cold_sources_digest(
  layout : ImageLayout,
  read : (Int32, Int32) -> Bytes,
) -> Unit raise ArtifactDecodeError {
  if layout.cold_sources_size <= 0 {
    return
  }
  guard layout.cold_sources_digest is Some(expected_digest) else {
    raise InvalidValue(
      field="artifact.cold_sources.digest",
      message="missing cold diagnostic digest",
    )
  }
  let cold_bytes = read(layout.hot_metadata_size, layout.cold_sources_size)
  if @sha256.sha256(cold_bytes) != expected_digest.bytes {
    raise InvalidValue(
      field="artifact.cold_sources.digest",
      message="cold diagnostic digest mismatch",
    )
  }
}

///|
fn read_header(reader : ByteReader) -> Int32 raise ArtifactDecodeError {
  let magic = reader.read_raw(4, "magic")
  if magic != Bytes::from_array([b'c', b'w', b'a', b's']) {
    raise BadMagic
  }
  let version = reader.read_u32("manifest.format_version")
  if version != FORMAT_VERSION {
    raise UnsupportedVersion(version~)
  }
  reader.read_u32("artifact.metadata_size")
}

///|
fn decode_image(
  data : Bytes,
  size : Int32,
  limits : DecodeLimits,
  mapped~ : Bool,
) -> (Artifact, ImageLayout) raise ArtifactDecodeError {
  if size > limits.max_artifact_bytes {
    raise ArtifactTooLarge(
      size=size.to_int64(),
      limit=limits.max_artifact_bytes,
    )
  }
  let reader = ByteReader(data, limits)
  let hot_metadata_size = read_header(reader)
  let manifest = read_manifest(reader)
  let cold_sources_size = reader.read_u32("artifact.cold_sources_size")
  let cold_sources_digest = if cold_sources_size > 0 {
    Some(read_digest(reader, "artifact.cold_sources.digest"))
  } else {
    None
  }
  let required_wasm_features = reader.read_u32(
    "artifact.summary.required_wasm_features",
  )
  let compilation_units = reader.read_i64("artifact.summary.compilation_units")
  if compilation_units < 0L {
    raise InvalidValue(
      field="artifact.summary.compilation_units",
      message="negative compilation units",
    )
  }
  let max_compilation_depth = reader.read_u32(
    "artifact.summary.max_compilation_depth",
  )
  let uses_continuation_gc_storage = reader.read_bool(
    "artifact.summary.uses_continuation_gc_storage",
  )
  let module_summary : ModuleCacheSummary = {
    required_wasm_features,
    compilation_units,
    max_compilation_depth,
    uses_continuation_gc_storage,
  }
  let import_count = reader.read_count(
    "artifact.imports.length",
    limits.max_imports,
  )
  let imports : Array[ImportIdentity] = Array(capacity=import_count)
  for _ in 0..<import_count {
    imports.push(read_import(reader))
  }
  let function_count = reader.read_count(
    "artifact.functions.length",
    limits.max_functions,
  )
  let max_aux_table = limits.max_functions + limits.max_imports + 1024
  let file_count = reader.read_count(
    "artifact.source_files.length", max_aux_table,
  )
  let source_files : Array[String] = Array(capacity=file_count)
  for _ in 0..<file_count {
    source_files.push(reader.read_string("artifact.source_files.item"))
  }
  let sym_count = reader.read_count("artifact.symbols.length", max_aux_table)
  let symbols : Array[String] = Array(capacity=sym_count)
  for _ in 0..<sym_count {
    symbols.push(reader.read_string("artifact.symbols.item"))
  }
  let sig_count = reader.read_count(
    "artifact.signatures.length",
    limits.max_functions,
  )
  let signatures : Array[@native.Signature] = Array(capacity=sig_count)
  for _ in 0..<sig_count {
    signatures.push(read_signature(reader, "function.identity.signature"))
  }
  let functions : Array[FunctionCode] = Array(capacity=function_count)
  let lengths : Array[Int32] = Array(capacity=function_count)
  let cold_slices : Array[ColdFunctionSlice] = Array(capacity=function_count)
  let code_symbol_cache : Map[Int32, @code_object.RelocationTarget] = Map([])
  let symbol_target_cache : FixedArray[@code_object.RelocationTarget?] = FixedArray::make(
    sym_count * 3,
    None,
  )
  let total_code_bytes = Ref(0)
  for _ in 0..<function_count {
    functions.push(
      read_function_hot(
        reader,
        manifest.target.architecture,
        signatures,
        symbols,
        code_symbol_cache,
        symbol_target_cache,
        total_code_bytes,
        lengths,
        cold_slices,
      ),
    )
  }
  if reader.position != hot_metadata_size {
    raise InvalidValue(
      field="artifact.metadata_size",
      message="incorrect metadata extent",
    )
  }
  if cold_sources_size < 0 || cold_sources_size > size - hot_metadata_size {
    if !mapped && hot_metadata_size <= size {
      raise Truncated(
        field="artifact.cold_sources",
        offset=hot_metadata_size,
        needed=cold_sources_size,
        remaining=Int32::max(0, size - hot_metadata_size),
      )
    }
    raise InvalidValue(
      field="artifact.cold_sources_size",
      message="invalid cold diagnostic extent",
    )
  }
  // Verify cold slice bounds monotonically against cold_sources_size even when mapped.
  let mut cold_cursor = 0
  for i in 0..<function_count {
    let slice = cold_slices[i]
    if slice.length == 0 {
      if slice.offset != 0 ||
        slice.source_count != 0 ||
        slice.trap_count != 0 ||
        slice.unwind_count != 0 {
        raise InvalidValue(
          field="function.sources.cold_length",
          message="inconsistent empty cold diagnostic slice",
        )
      }
      continue
    }
    if slice.offset != cold_cursor ||
      slice.length < 0 ||
      slice.length > cold_sources_size - cold_cursor {
      raise InvalidValue(
        field="function.sources.cold_offset",
        message="cold diagnostic slice out of bounds",
      )
    }
    cold_cursor += slice.length
  }
  if cold_cursor != cold_sources_size {
    raise InvalidValue(
      field="artifact.cold_sources_size",
      message="cold diagnostic slices do not cover cold section",
    )
  }
  let all_metadata_end = hot_metadata_size + cold_sources_size
  let start = if functions.is_empty() {
    all_metadata_end
  } else {
    image_start(all_metadata_end, manifest.target)
  }
  guard start >= all_metadata_end &&
    image_layout_with_lengths(
      functions,
      Some(lengths),
      hot_metadata_size~,
      cold_sources_size~,
      cold_sources_digest~,
      module_summary~,
      source_files~,
      cold_slices~,
    )
    is Some(layout) else {
    raise InvalidValue(field="artifact.image", message="code image too large")
  }
  if layout.size > size - start {
    raise Truncated(
      field="artifact.image",
      offset=start,
      needed=layout.size,
      remaining=Int32::max(0, size - start),
    )
  }
  if start + layout.size != size {
    raise TrailingBytes(count=size - start - layout.size)
  }
  if !mapped {
    for i, function in functions {
      let mut updated = function
      let slice = cold_slices[i]
      if slice.length > 0 {
        let cold_start = hot_metadata_size + slice.offset
        let cold_raw = data[cold_start:cold_start + slice.length].to_owned()
        let (sources, full_traps, full_safepoints, unwind) = decode_cold_function_diagnostics(
          cold_raw,
          slice.source_count,
          slice.trap_count,
          slice.unwind_count,
          source_files,
          function.safepoints,
          limits~,
        )
        updated = {
          ..updated,
          sources,
          traps: full_traps,
          safepoints: full_safepoints,
          unwind,
        }
      }
      let offset = start + layout.offsets[i]
      let code = data[offset:offset + lengths[i]].to_array()
      functions[i] = { ..updated, code, }
    }
  }
  ({ manifest, imports, functions, }, layout)
}
