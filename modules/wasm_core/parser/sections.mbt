// ============================================================
// Section Parsing
// ============================================================

///|
/// Parse WebAssembly module from bytes
pub fn parse_module(
  data : Bytes,
  limits? : ParseLimits,
  admit_work~ : ((Int64) -> Bool)? = None,
) -> @types.Module raise ParserError {
  parse_module_impl(data, limits?, admit_work~, capture_sources=false).0
}

///|
/// Parse a binary and retain original instruction positions for each defined
/// function. Neither re-encoding an AST nor native code offsets can recover
/// these positions, including non-canonical LEBs and custom sections.
pub fn parse_module_with_sources(
  data : Bytes,
  limits? : ParseLimits,
  admit_work~ : ((Int64) -> Bool)? = None,
) -> (@types.Module, Array[Array[@types.InstructionSource]]) raise ParserError {
  parse_module_impl(data, limits?, admit_work~, capture_sources=true)
}

///|
fn resolve_parse_limits(limits : ParseLimits?) -> ParseLimits raise ParserError {
  let resolved = limits.unwrap_or({
    max_input_bytes: 0x7FFF_FFFF_FFFF_FFFFL,
    max_work: 0x7FFF_FFFF_FFFF_FFFFL,
    max_depth: 0x7FFF_FFFF,
  })
  guard resolved.max_input_bytes >= 0L &&
    resolved.max_work >= 0L &&
    resolved.max_depth >= 0 else {
    raise InvalidParseLimits
  }
  resolved
}

///|
fn section_canonical_order(id : Int32) -> Int32 {
  // Canonical order: 1->2->3->4->5->13->6->7->8->9->12->10->11
  match id {
    1 => 1 // Type
    2 => 2 // Import
    3 => 3 // Function
    4 => 4 // Table
    5 => 5 // Memory
    13 => 6 // Tag (exception handling, before Global)
    6 => 7 // Global
    7 => 8 // Export
    8 => 9 // Start
    9 => 10 // Elem
    12 => 11 // DataCount (before Code)
    10 => 12 // Code
    11 => 13 // Data
    _ => id // Custom (0) or unknown
  }
}

///|
fn prune_invalid_func_names(mod : @types.Module) -> Unit {
  // Debug indices have no validation authority and may precede definitions.
  let function_count = @types.count_func_imports(mod.imports) +
    mod.funcs.length()
  let invalid = mod.func_names
    .iter()
    .filter_map(pair => {
      if pair.0 < 0 || pair.0 >= function_count {
        Some(pair.0)
      } else {
        None
      }
    })
    .to_array()
  for index in invalid {
    mod.func_names.remove(index) |> ignore
  }
}

///|
fn Parser::read_function_locals(
  self : Parser,
  locals : Array[@types.ValueType],
) -> Unit raise ParserError {
  let local_groups = self.read_u32()
  let mut total_locals : Int64 = 0L
  for _ in 0..<local_groups {
    let n = self.read_u32()
    let vt = self.read_value_type()
    let n_unsigned = n.reinterpret_as_uint().to_int64()
    total_locals = total_locals + n_unsigned
    if total_locals > 1000000L {
      raise TooManyLocals
    }
    self.charge(n_unsigned)
    for _ in 0..<n {
      locals.push(vt)
    }
  }
}

///|
fn parse_one_function_body(
  parser : Parser,
  body_start : Int32,
  body_len : Int32,
  capture_sources : Bool,
) -> (@types.FunctionCode, Array[@types.InstructionSource]) raise ParserError {
  parser.pos = body_start
  let body_end = body_start + body_len
  let locals : Array[@types.ValueType] = []
  parser.read_function_locals(locals)
  if capture_sources {
    parser.instruction_sources = Some([])
  }
  let body = parser.read_expr()
  let sources = match parser.instruction_sources {
    Some(s) => {
      parser.instruction_sources = None
      s
    }
    None => []
  }
  if parser.pos != body_end {
    raise SectionSizeMismatch
  }
  (
    {
      locals: ReadOnlyArray::from_array(locals),
      body: ReadOnlyArray::from_array(body),
    },
    sources,
  )
}

///|
priv struct ParsedSections {
  mod : @types.Module
  function_sources : Array[Array[@types.InstructionSource]]
  code_ranges : FixedArray[Int32]
  has_data_count : Bool
  name_ranges : Array[(Int32, Int32)]
  remaining_work : Ref[Int64]
  max_depth : Int32
  admit_work : ((Int64) -> Bool)?
}

///|
fn parse_sections_internal(
  data : Bytes,
  limits? : ParseLimits,
  admit_work~ : ((Int64) -> Bool)?,
  decode_bodies~ : Bool,
  capture_sources~ : Bool,
) -> ParsedSections raise ParserError {
  let function_sources : Array[Array[@types.InstructionSource]] = []
  let resolved = resolve_parse_limits(limits)
  guard data.length().to_int64() <= resolved.max_input_bytes else {
    raise InputLimitExceeded
  }
  let parser : Parser = {
    data,
    pos: 0,
    instruction_sources: None,
    has_data_count: false,
    types: [],
    remaining_work: resolved.max_work,
    max_depth: resolved.max_depth,
    admit_work,
  }

  let magic = parser.read_bytes(4)
  if magic != b"\x00asm" {
    raise InvalidMagicNumber
  }
  let version = parser.read_bytes(4)
  if version != b"\x01\x00\x00\x00" {
    raise UnsupportedVersion
  }
  let mod = @types.Module()
  let mut last_section_id = 0
  let mut data_count : Int32? = None
  let mut code_ranges : FixedArray[Int32] = []
  let mut code_count = 0
  let name_ranges : Array[(Int32, Int32)] = []

  while !parser.is_eof() {
    let section_id = parser.read_byte()
    let section_size = parser.read_u32()
    let section_end = parser.pos + section_size
    if section_end > parser.data.length() {
      raise LengthOutOfBounds
    }
    if section_id != 0 {
      let current_order = section_canonical_order(section_id)
      let last_order = section_canonical_order(last_section_id)
      if current_order <= last_order {
        raise DuplicateSection(section_id)
      }
      last_section_id = section_id
    }
    match section_id {
      1 => {
        let group_count = parser.read_u32()
        for group_id in 0..<group_count {
          let group = parser.read_rec_group()
          for subtype in group {
            mod.types.push(subtype)
            mod.type_rec_groups.push(group_id)
          }
        }
      }
      2 => {
        let count = parser.read_u32()
        for _ in 0..<count {
          let mod_name = parser.read_string()
          let name = parser.read_string()
          let kind = parser.read_byte()
          let desc = match kind {
            0x00 => @types.ImportDesc::Func(parser.read_u32())
            0x01 => Table(parser.read_table_type())
            0x02 => Memory(parser.read_memory_type())
            0x03 => Global(parser.read_global_type())
            0x04 => {
              parser.read_byte() |> ignore
              Tag(parser.read_u32())
            }
            _ => raise InvalidImportKind(kind)
          }
          mod.imports.push({ mod_name, name, desc, })
        }
      }
      3 => {
        let count = parser.read_u32()
        for _ in 0..<count {
          mod.funcs.push(parser.read_u32())
        }
      }
      4 => {
        let count = parser.read_u32()
        for _ in 0..<count {
          mod.tables.push(parser.read_table())
        }
      }
      5 => {
        let count = parser.read_u32()
        for _ in 0..<count {
          mod.memories.push(parser.read_memory_type())
        }
      }
      6 => {
        let count = parser.read_u32()
        for _ in 0..<count {
          let type_ = parser.read_global_type()
          let init = parser.read_expr()
          mod.globals.push({ type_, init: ReadOnlyArray::from_array(init), })
        }
      }
      7 => {
        let count = parser.read_u32()
        for _ in 0..<count {
          let name = parser.read_string()
          let kind = parser.read_byte()
          let desc = match kind {
            0x00 => @types.ExportDesc::Func(parser.read_u32())
            0x01 => Table(parser.read_u32())
            0x02 => Memory(parser.read_u32())
            0x03 => Global(parser.read_u32())
            0x04 => Tag(parser.read_u32())
            _ => raise InvalidExportKind(kind)
          }
          mod.exports.push({ name, desc, })
        }
      }
      8 => mod.start = Some(parser.read_u32())
      9 => {
        let count = parser.read_u32()
        for _ in 0..<count {
          let flags = parser.read_u32()
          let (mode, elem_type, init) = parser.read_elem_segment(flags)
          mod.elems.push({
            mode,
            type_: elem_type,
            init: ReadOnlyArray::from_array(init),
          })
        }
      }
      10 => {
        let count = parser.read_u32()
        if count < 0 || count > section_end - parser.pos {
          raise LengthOutOfBounds
        }
        code_count = count
        if decode_bodies {
          for _ in 0..<count {
            let code_size = parser.read_u32()
            if code_size < 0 || parser.pos + code_size > section_end {
              raise LengthOutOfBounds
            }
            let body_start = parser.pos
            let (code, sources) = parse_one_function_body(
              parser, body_start, code_size, capture_sources,
            )
            if capture_sources {
              function_sources.push(sources)
            }
            mod.codes.push(code)
          }
        } else {
          code_ranges = FixedArray::make(count * 2, 0)
          for i in 0..<count {
            let code_size = parser.read_u32()
            if code_size < 0 || parser.pos + code_size > section_end {
              raise LengthOutOfBounds
            }
            let body_start = parser.pos
            // Skip raw body bytes without charging body work twice: lazy
            // `decode_function_body` charges the visited bytes on demand.
            parser.pos = parser.pos + code_size
            code_ranges[2 * i] = body_start
            code_ranges[2 * i + 1] = code_size
          }
        }
      }
      11 => {
        let count = parser.read_u32()
        for _ in 0..<count {
          let flags = parser.read_u32()
          let (memory_idx, offset) : (Int32, Array[@types.Instruction]) = match
            flags {
            0 => (0, parser.read_expr())
            1 => (-1, [])
            2 => {
              let memory_idx = parser.read_u32()
              (memory_idx, parser.read_expr())
            }
            _ => raise MalformedDataSegmentFlags(flags)
          }
          let size = parser.read_u32()
          let init = parser.read_bytes(size)
          mod.datas.push({
            memory_idx,
            offset: ReadOnlyArray::from_array(offset),
            init,
          })
        }
      }
      0 => {
        if section_size == 0 {
          raise UnexpectedEnd
        }
        let name = parser.read_string()
        guard parser.pos <= section_end else { raise SectionSizeMismatch }
        let len = section_end - parser.pos
        if name == "name" {
          if decode_bodies {
            let payload = parser.read_bytes(len)
            let names = parser.read_function_names(payload) catch {
              error => {
                if error.is_resource_exhaustion() {
                  raise error
                }
                Map([])
              }
            }
            for index, function_name in names {
              mod.func_names.set(index, function_name)
            }
          } else {
            name_ranges.push((parser.pos, len))
            parser.pos = parser.pos + len
          }
        } else {
          parser.skip(len)
        }
      }
      12 => {
        data_count = Some(parser.read_u32())
        parser.has_data_count = true
      }
      13 => {
        let count = parser.read_u32()
        for _ in 0..<count {
          parser.read_byte() |> ignore
          let type_idx = parser.read_u32()
          mod.tags.push({ type_idx, })
        }
      }
      _ => raise MalformedSectionId(section_id)
    }
    if parser.pos != section_end {
      raise SectionSizeMismatch
    }
  }

  if mod.funcs.length() != code_count {
    raise FunctionCodeMismatch
  }
  if data_count is Some(count) && count != mod.datas.length() {
    raise DataCountMismatch
  }
  if !parser.is_eof() {
    raise UnexpectedContent
  }
  if decode_bodies {
    prune_invalid_func_names(mod)
  }
  {
    mod,
    function_sources,
    code_ranges,
    has_data_count: parser.has_data_count,
    name_ranges,
    remaining_work: Ref(parser.remaining_work),
    max_depth: resolved.max_depth,
    admit_work,
  }
}

///|
fn parse_module_impl(
  data : Bytes,
  limits? : ParseLimits,
  admit_work~ : ((Int64) -> Bool)?,
  capture_sources~ : Bool,
) -> (@types.Module, Array[Array[@types.InstructionSource]]) raise ParserError {
  let parsed = parse_sections_internal(
    data,
    limits?,
    admit_work~,
    decode_bodies=true,
    capture_sources~,
  )
  (parsed.mod, parsed.function_sources)
}

///|
/// Parsed WebAssembly module declarations with raw Section-10 function body
/// byte ranges (`[offset_0, len_0, offset_1, len_1, ...]`), `"name"` custom
/// section slices, and retained `ParseLimits` / work admission budget for
/// on-demand decoding.
struct ModuleSkeleton {
  module_ : @types.Module
  types_snapshot : Array[@types.SubType]
  bytes : Bytes
  code_ranges : FixedArray[Int32]
  has_data_count : Bool
  name_ranges : Array[(Int32, Int32)]
  remaining_work : Ref[Int64]
  max_depth : Int32
  admit_work : ((Int64) -> Bool)?
  mut name_work_charged : Bool
  mut measured_name_units : Int64?
}

///|
/// Return a detached editable copy of the module's non-code declarations.
pub fn ModuleSkeleton::declarations(self : ModuleSkeleton) -> @types.Module {
  self.module_.snapshot()
}

///|
pub fn ModuleSkeleton::bytes(self : ModuleSkeleton) -> Bytes {
  self.bytes
}

///|
pub fn ModuleSkeleton::local_function_count(self : ModuleSkeleton) -> Int32 {
  self.code_ranges.length() / 2
}

///|
/// Raw Section-10 byte length of a defined function body (0 if out of range).
pub fn ModuleSkeleton::function_body_byte_length(
  self : ModuleSkeleton,
  index : Int32,
) -> Int32 {
  let count = self.code_ranges.length() / 2
  if index >= 0 && index < count {
    self.code_ranges[2 * index + 1]
  } else {
    0
  }
}

///|
const UNBOUNDED_PARSE_WORK : Int64 = 9223372036854775807L

///|
/// Re-scan prevalidated Section-10 function bodies without allocating ASTs or
/// re-charging the skeleton's shared parse budget, stopping early as soon as
/// any callback returns `false`.
pub fn ModuleSkeleton::scan_prevalidated_function_bodies(
  self : ModuleSkeleton,
  on_body : (
    Int32,
    ((ScannedControlOp) -> Bool, (@types.Instruction) -> Bool) -> Bool,
  ) -> Bool,
) -> Bool {
  let count = self.code_ranges.length() / 2
  if count == 0 {
    return true
  }
  let parser : Parser = {
    data: self.bytes,
    pos: 0,
    instruction_sources: None,
    has_data_count: self.has_data_count,
    types: self.types_snapshot,
    remaining_work: UNBOUNDED_PARSE_WORK,
    max_depth: self.max_depth,
    admit_work: None,
  }
  let locals : Array[@types.ValueType] = []
  let if_mask : Array[Bool] = []
  for i in 0..<count {
    let body_start = self.code_ranges[2 * i]
    let body_len = self.code_ranges[2 * i + 1]
    let body_end = body_start + body_len
    parser.pos = body_start
    locals.clear()
    parser.read_function_locals(locals) catch {
      _ => return false
    }
    let cont = on_body(i, fn(on_control, on_leaf) {
      let ok = parser.scan_expr_until(if_mask, on_control, on_leaf) catch {
        _ => return false
      }
      if !ok {
        return false
      }
      parser.pos == body_end
    })
    if !cont {
      return false
    }
  }
  true
}

///|
/// Decode a single local function body by 0-based defined-function index,
/// optionally capturing original instruction byte offsets. When `charge_work`
/// is false (for bodies already admitted by `scan_all_function_bodies`), it
/// avoids charging the skeleton's shared work budget a second time.
pub fn ModuleSkeleton::decode_function_body_with_sources(
  self : ModuleSkeleton,
  index : Int32,
  capture_sources~ : Bool = true,
  charge_work~ : Bool = true,
) -> (@types.FunctionCode, Array[@types.InstructionSource]) raise ParserError {
  let parser = self.body_parser(index, charge_work)
  defer (if charge_work { self.remaining_work.val = parser.remaining_work })
  parse_one_function_body(
    parser,
    parser.pos,
    self.code_ranges[2 * index + 1],
    capture_sources,
  )
}

///|
fn ModuleSkeleton::body_parser(
  self : ModuleSkeleton,
  index : Int32,
  charge_work : Bool,
) -> Parser raise ParserError {
  let count = self.code_ranges.length() / 2
  guard index >= 0 && index < count else { raise UnexpectedEndOfInput }
  {
    data: self.bytes,
    pos: self.code_ranges[2 * index],
    instruction_sources: None,
    has_data_count: self.has_data_count,
    types: self.types_snapshot,
    remaining_work: if charge_work {
      self.remaining_work.val
    } else {
      UNBOUNDED_PARSE_WORK
    },
    max_depth: self.max_depth,
    admit_work: if charge_work {
      self.admit_work
    } else {
      None
    },
  }
}

///|
/// Stream all Section-10 function bodies without allocating AST arrays or
/// `InstructionSource` tables, enforcing `ParseLimits` and `admit_work`.
pub fn ModuleSkeleton::scan_all_function_bodies(
  self : ModuleSkeleton,
  on_body : (
    Int32,
    ArrayView[@types.ValueType],
    (
      (ScannedControlOp) -> Unit raise Error,
      (@types.Instruction) -> Unit raise Error,
    ) -> Unit raise Error,
  ) -> Unit raise Error,
) -> Unit raise Error {
  let count = self.code_ranges.length() / 2
  if count == 0 {
    return
  }
  let parser : Parser = {
    data: self.bytes,
    pos: 0,
    instruction_sources: None,
    has_data_count: self.has_data_count,
    types: self.types_snapshot,
    remaining_work: self.remaining_work.val,
    max_depth: self.max_depth,
    admit_work: self.admit_work,
  }
  defer {
    self.remaining_work.val = parser.remaining_work
  }
  let locals : Array[@types.ValueType] = []
  let if_mask : Array[Bool] = []
  for i in 0..<count {
    let body_start = self.code_ranges[2 * i]
    let body_len = self.code_ranges[2 * i + 1]
    let body_end = body_start + body_len
    parser.pos = body_start
    locals.clear()
    parser.read_function_locals(locals)
    if_mask.clear()
    let mut expr_finished = false
    on_body(i, locals[:], fn(on_control, on_leaf) raise Error {
      parser.scan_expr(if_mask, on_control, on_leaf)
      expr_finished = true
      if parser.pos != body_end {
        raise SectionSizeMismatch
      }
    }) catch {
      ParserError::_ as parse_err => raise parse_err
      err => {
        if !expr_finished {
          parser.drain_remaining_expr_fast(if_mask, body_end)
        }
        for j in (i + 1)..<count {
          parser.drain_one_function_body_fast(
            self.code_ranges[2 * j],
            self.code_ranges[2 * j + 1],
            locals,
            if_mask,
          )
        }
        raise err
      }
    }
  }
}

///|
/// Decode a single local function body by 0-based defined-function index,
/// enforcing the skeleton's retained `ParseLimits` and work admission budget.
pub fn ModuleSkeleton::decode_function_body(
  self : ModuleSkeleton,
  index : Int32,
) -> @types.FunctionCode raise ParserError {
  self.decode_function_body_with_sources(
    index,
    capture_sources=false,
    charge_work=true,
  ).0
}

///|
/// Look up one function's debug name from `"name"` custom sections without
/// decoding unrelated names into a map.
pub fn ModuleSkeleton::lookup_function_name(
  self : ModuleSkeleton,
  target_index : Int32,
) -> String? {
  if self.name_ranges.is_empty() {
    return None
  }
  let total_funcs = @types.count_func_imports(self.module_.imports) +
    self.module_.funcs.length()
  if target_index < 0 || target_index >= total_funcs {
    return None
  }
  let mut result : String? = None
  for (start, len) in self.name_ranges {
    let found = lookup_function_name_in_slice(
      self.bytes,
      start,
      len,
      target_index,
    ) catch {
      _ => None
    }
    if found is Some(_) {
      result = found
    }
  }
  result
}

///|
/// Measure `(func_names.length() + sum(name.length()))` across valid function
/// indices in `"name"` custom sections without retaining decoded `String` maps.
pub fn ModuleSkeleton::measure_function_name_units(
  self : ModuleSkeleton,
) -> Int64 raise ParserError {
  if self.measured_name_units is Some(cached) {
    return cached
  }
  if self.name_ranges.is_empty() {
    self.measured_name_units = Some(0L)
    return 0L
  }
  let total_funcs = @types.count_func_imports(self.module_.imports) +
    self.module_.funcs.length()
  let charge = !self.name_work_charged
  let parser : Parser = {
    data: self.bytes,
    pos: 0,
    instruction_sources: None,
    has_data_count: self.has_data_count,
    types: self.types_snapshot,
    remaining_work: if charge {
      self.remaining_work.val
    } else {
      UNBOUNDED_PARSE_WORK
    },
    max_depth: self.max_depth,
    admit_work: if charge {
      self.admit_work
    } else {
      None
    },
  }
  defer (if charge { self.remaining_work.val = parser.remaining_work })
  let lengths : Map[Int32, Int32] = Map([])
  for (start, len) in self.name_ranges {
    let section_lengths = parser.read_function_name_lengths_in_slice(start, len) catch {
      error => {
        if error.is_resource_exhaustion() {
          raise error
        }
        Map([])
      }
    }
    for index, name_len in section_lengths {
      lengths.set(index, name_len)
    }
  }
  self.name_work_charged = true
  let mut units = 0L
  for index, name_len in lengths {
    if index >= 0 && index < total_funcs {
      units += 1L + name_len.to_int64()
    }
  }
  self.measured_name_units = Some(units)
  units
}

///|
fn ModuleSkeleton::decode_all_function_names_with_budget(
  self : ModuleSkeleton,
  work_ref : Ref[Int64],
  work_cb : ((Int64) -> Bool)?,
  force_charge~ : Bool,
) -> Map[Int32, String] raise ParserError {
  let result : Map[Int32, String] = Map([])
  if self.name_ranges.is_empty() {
    return result
  }
  let total_funcs = @types.count_func_imports(self.module_.imports) +
    self.module_.funcs.length()
  let charge = force_charge || !self.name_work_charged
  let parser : Parser = {
    data: self.bytes,
    pos: 0,
    instruction_sources: None,
    has_data_count: self.has_data_count,
    types: self.types_snapshot,
    remaining_work: if charge {
      work_ref.val
    } else {
      UNBOUNDED_PARSE_WORK
    },
    max_depth: self.max_depth,
    admit_work: if charge {
      work_cb
    } else {
      None
    },
  }
  defer (if charge { work_ref.val = parser.remaining_work })
  for (start, len) in self.name_ranges {
    parser.pos = start
    let payload = parser.read_bytes(len)
    let names = parser.read_function_names(payload) catch {
      error => {
        if error.is_resource_exhaustion() {
          raise error
        }
        Map([])
      }
    }
    for index, name in names {
      if index >= 0 && index < total_funcs {
        result.set(index, name)
      }
    }
  }
  if !force_charge {
    self.name_work_charged = true
  }
  result
}

///|
/// Decode all valid function names from retained `"name"` custom sections.
pub fn ModuleSkeleton::decode_all_function_names(
  self : ModuleSkeleton,
) -> Map[Int32, String] raise ParserError {
  self.decode_all_function_names_with_budget(
    self.remaining_work,
    self.admit_work,
    force_charge=false,
  )
}

///|
/// Materialize all Section-10 function bodies, original instruction positions,
/// and `"name"` custom section entries (used when a cache lookup misses).
pub fn ModuleSkeleton::decode_all_bodies_with_sources(
  self : ModuleSkeleton,
  limits? : ParseLimits,
  admit_work? : (Int64) -> Bool,
) -> (@types.Module, Array[Array[@types.InstructionSource]]) raise ParserError {
  let has_override_limits = limits is Some(_)
  let (work_ref, max_depth, work_cb) = match limits {
    Some(override_limits) => {
      let resolved = resolve_parse_limits(Some(override_limits))
      guard self.bytes.length().to_int64() <= resolved.max_input_bytes else {
        raise InputLimitExceeded
      }
      (
        Ref(resolved.max_work),
        resolved.max_depth,
        match admit_work {
          Some(cb) => Some(cb)
          None => self.admit_work
        },
      )
    }
    None =>
      (
        self.remaining_work,
        self.max_depth,
        match admit_work {
          Some(cb) => Some(cb)
          None => self.admit_work
        },
      )
  }
  let parser : Parser = {
    data: self.bytes,
    pos: 0,
    instruction_sources: None,
    has_data_count: self.has_data_count,
    types: self.types_snapshot,
    remaining_work: work_ref.val,
    max_depth,
    admit_work: work_cb,
  }
  let count = self.code_ranges.length() / 2
  let codes : Array[@types.FunctionCode] = Array(capacity=count)
  let function_sources : Array[Array[@types.InstructionSource]] = Array(
    capacity=count,
  )
  {
    errdefer {
      work_ref.val = parser.remaining_work
    }
    for i in 0..<count {
      let (code, sources) = parse_one_function_body(
        parser,
        self.code_ranges[2 * i],
        self.code_ranges[2 * i + 1],
        true,
      )
      codes.push(code)
      function_sources.push(sources)
    }
    work_ref.val = parser.remaining_work
  }
  let func_names = self.decode_all_function_names_with_budget(
    work_ref,
    work_cb,
    force_charge=has_override_limits,
  )
  let full_mod : @types.Module = {
    ..self.module_.snapshot(),
    codes,
    func_names,
  }
  (full_mod, function_sources)
}

///|
/// Parse all WebAssembly declaration sections and validate section structure
/// while recording Section-10 function body ranges without decoding locals or
/// instructions.
pub fn parse_module_skeleton(
  data : Bytes,
  limits? : ParseLimits,
  admit_work~ : ((Int64) -> Bool)? = None,
) -> ModuleSkeleton raise ParserError {
  let parsed = parse_sections_internal(
    data,
    limits?,
    admit_work~,
    decode_bodies=false,
    capture_sources=false,
  )
  {
    types_snapshot: parsed.mod.types.copy(),
    module_: parsed.mod,
    bytes: data,
    code_ranges: parsed.code_ranges,
    has_data_count: parsed.has_data_count,
    name_ranges: parsed.name_ranges,
    remaining_work: parsed.remaining_work,
    max_depth: parsed.max_depth,
    admit_work: parsed.admit_work,
    name_work_charged: false,
    measured_name_units: None,
  }
}
