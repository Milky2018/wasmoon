///|
#derive(Eq, Debug)
pub suberror CodeObjectVerifyError {
  InvalidInlineData(index~ : Int32)
  EmptyCode
  MisalignedCodeSize(size~ : Int32)
  InvalidRelocation(index~ : Int32, message~ : String)
  DuplicateRelocationOffset(offset~ : Int32)
  InvalidSourceSite(index~ : Int32, offset~ : Int32)
  InvalidTrapSite(index~ : Int32, offset~ : Int32)
  InvalidSafepointSite(index~ : Int32, offset~ : Int32)
  InvalidRootLocation(safepoint~ : Int32, root~ : Int32)
  InvalidStackMap(safepoint~ : Int32)
  InvalidUnwindDirective(index~ : Int32, message~ : String)
}

///|
pub impl Show for CodeObjectVerifyError with fn output(self, logger) {
  logger.write_string(Repr(self).to_string())
}

///|
fn instruction_alignment(architecture : Architecture) -> Int32 {
  match architecture {
    AArch64 => 4
    X64 => 1
  }
}

///|
fn relocation_width(kind : RelocationKind) -> Int32 {
  match kind {
    AArch64Call26
    | AArch64Jump26
    | AArch64Page21
    | AArch64PageOffset12
    | X64PcRelative32 => 4
    Absolute64 => 8
  }
}

///|
fn relocation_matches_architecture(
  architecture : Architecture,
  kind : RelocationKind,
) -> Bool {
  match (architecture, kind) {
    (
      AArch64,
      AArch64Call26
      | AArch64Jump26
      | AArch64Page21
      | AArch64PageOffset12
      | Absolute64,
    ) => true
    (X64, X64PcRelative32 | Absolute64) => true
    _ => false
  }
}

///|
fn valid_code_offset(
  architecture : Architecture,
  code_size : Int32,
  offset : Int32,
) -> Bool {
  offset >= 0 &&
  offset < code_size &&
  offset % instruction_alignment(architecture) == 0
}

///|
fn valid_unwind_register(
  architecture : Architecture,
  bank : RegisterBank,
  id : Int32,
) -> Bool {
  match (architecture, bank) {
    (AArch64, Int) => id >= 0 && id < 31
    (AArch64, FpVector) => id >= 0 && id < 32
    (X64, Int | FpVector) => id >= 0 && id < 16
  }
}

///|
fn verify_unwind(
  architecture : Architecture,
  code_size : Int32,
  unwind : Array[UnwindDirective],
) -> Unit raise CodeObjectVerifyError {
  let mut previous_offset = 0
  let mut stack_depth = 0
  let cfa_bias = if architecture == X64 { 8 } else { 0 }
  let mut saved_reg_mask : UInt64 = 0UL
  let mut saved_locations : Array[Int32]? = None
  let mut frame_pointer_defined = false
  for index, directive in unwind {
    if directive.offset <= 0 ||
      directive.offset > code_size ||
      directive.offset % instruction_alignment(architecture) != 0 ||
      directive.offset < previous_offset {
      raise InvalidUnwindDirective(
        index~,
        message="offset is out of range, misaligned, or not monotonic",
      )
    }
    previous_offset = directive.offset
    match directive.operation {
      StackAlloc(size~) => {
        let stack_alignment = if architecture == AArch64 { 16 } else { 8 }
        if size <= 0 || size % stack_alignment != 0 {
          raise InvalidUnwindDirective(
            index~,
            message="stack allocation violates the target stack alignment",
          )
        }
        stack_depth += size
      }
      SetFramePointer(bank, id, cfa_offset~) => {
        if frame_pointer_defined ||
          stack_depth == 0 ||
          bank != Int ||
          !valid_unwind_register(architecture, bank, id) ||
          cfa_offset != stack_depth + cfa_bias {
          raise InvalidUnwindDirective(
            index~,
            message="frame pointer register or CFA offset is invalid",
          )
        }
        frame_pointer_defined = true
      }
      SaveRegister(bank, id, cfa_offset~) => {
        let reg_bit = match bank {
          Int => id
          FpVector => 32 + id
        }
        let bit_mask = if reg_bit >= 0 && reg_bit < 64 {
          1UL << reg_bit
        } else {
          0UL
        }
        let dup_loc = match saved_locations {
          Some(locs) => locs.contains(cfa_offset)
          None => false
        }
        if stack_depth == 0 ||
          !valid_unwind_register(architecture, bank, id) ||
          cfa_offset >= 0 ||
          cfa_offset < -(stack_depth + cfa_bias) ||
          cfa_offset % 8 != 0 ||
          (saved_reg_mask & bit_mask) != 0UL ||
          dup_loc {
          raise InvalidUnwindDirective(
            index~,
            message="saved register or CFA-relative location is invalid",
          )
        }
        saved_reg_mask = saved_reg_mask | bit_mask
        match saved_locations {
          Some(locs) => locs.push(cfa_offset)
          None => saved_locations = Some([cfa_offset])
        }
      }
    }
  }
}

///|
fn read_u32_le(code : Array[Byte], offset : Int32) -> UInt32 {
  code[offset].to_uint() |
  (code[offset + 1].to_uint() << 8) |
  (code[offset + 2].to_uint() << 16) |
  (code[offset + 3].to_uint() << 24)
}

///|
fn relocation_matches_encoding(
  read_word : (Int32) -> UInt32,
  relocation : Relocation,
) -> Bool {
  match relocation.kind {
    AArch64Call26 => (read_word(relocation.offset) & 0xFC000000U) == 0x94000000U
    AArch64Jump26 => (read_word(relocation.offset) & 0xFC000000U) == 0x14000000U
    _ => true
  }
}

///|
fn verify_size(
  architecture : Architecture,
  code_size : Int32,
) -> Unit raise CodeObjectVerifyError {
  if code_size <= 0 {
    raise EmptyCode
  }
  if architecture == AArch64 && code_size % 4 != 0 {
    raise MisalignedCodeSize(size=code_size)
  }
}

///|
pub fn UnlinkedCodeObject::verify(
  self : UnlinkedCodeObject,
) -> Unit raise CodeObjectVerifyError {
  verify_range(
    self.architecture,
    self.code.length(),
    offset => read_u32_le(self.code, offset),
    relocations=self.relocations,
    // Compact tables are immutable and checked when attached.
    sources=match self.sources {
      Full(sites) => sites
      Compact(_, _, _) => []
    },
    traps=self.traps,
    safepoints=self.safepoints,
    unwind=self.unwind,
  )
  if @disasm.invalid_inline_data(self.code.length(), self.inline_data)
    is Some(index) {
    raise InvalidInlineData(index~)
  }
}

///|
/// Verify a bounded code range, reading only instructions whose encoding
/// constrains the relocation. The caller supplies a little-endian word reader.
pub fn verify_range(
  architecture : Architecture,
  code_size : Int32,
  read_word : (Int32) -> UInt32,
  relocations~ : Array[Relocation],
  sources~ : Array[SourceSite],
  traps~ : Array[TrapSite],
  safepoints~ : Array[SafepointSite],
  unwind~ : Array[UnwindDirective],
) -> Unit raise CodeObjectVerifyError {
  verify_size(architecture, code_size)
  if !relocations.is_empty() {
    let mut strictly_increasing = true
    let mut prev_offset = -1
    for index, relocation in relocations {
      let width = relocation_width(relocation.kind)
      if !relocation_matches_architecture(architecture, relocation.kind) ||
        relocation.offset < 0 ||
        relocation.offset > code_size - width ||
        (architecture == AArch64 && relocation.offset % 4 != 0) ||
        !relocation_matches_encoding(read_word, relocation) {
        raise InvalidRelocation(
          index~,
          message="kind, alignment, or range does not match the code object",
        )
      }
      if relocation.offset == prev_offset {
        raise DuplicateRelocationOffset(offset=relocation.offset)
      }
      if relocation.offset < prev_offset {
        strictly_increasing = false
      }
      prev_offset = relocation.offset
    }
    if !strictly_increasing {
      let relocation_offsets : @hashset.HashSet[Int32] = HashSet([])
      for relocation in relocations {
        if !relocation_offsets.insert_and_check(relocation.offset) {
          raise DuplicateRelocationOffset(offset=relocation.offset)
        }
      }
    }
  }
  verify_metadata(architecture, code_size, sources, traps, safepoints, unwind)
}

///|
/// Verify decoded `SourceSite` ranges for a single function of `code_size` bytes.
pub fn verify_sources(
  architecture : Architecture,
  code_size : Int32,
  sources : Array[SourceSite],
) -> Unit raise CodeObjectVerifyError {
  let mut source_end = 0L
  for index, source in sources {
    if !valid_code_offset(architecture, code_size, source.offset) ||
      source.length < 0 ||
      source.offset.to_int64() + source.length.to_int64() > code_size.to_int64() ||
      !source.source.is_valid() ||
      source.offset.to_int64() < source_end {
      raise InvalidSourceSite(index~, offset=source.offset)
    }
    source_end = source.offset.to_int64() + source.length.to_int64()
  }
}

///|
fn verify_metadata(
  architecture : Architecture,
  code_size : Int32,
  sources : Array[SourceSite],
  traps : Array[TrapSite],
  safepoints : Array[SafepointSite],
  unwind : Array[UnwindDirective],
) -> Unit raise CodeObjectVerifyError {
  if !sources.is_empty() {
    verify_sources(architecture, code_size, sources)
  }
  for index, trap in traps {
    if !valid_code_offset(architecture, code_size, trap.offset) ||
      (trap.source is Some(source) && !source.is_valid()) {
      raise InvalidTrapSite(index~, offset=trap.offset)
    }
  }
  if !safepoints.is_empty() {
    let mut stack_map_count = 0
    for index, safepoint in safepoints {
      if !valid_code_offset(architecture, code_size, safepoint.offset) ||
        (safepoint.source is Some(source) && !source.is_valid()) {
        raise InvalidSafepointSite(index~, offset=safepoint.offset)
      }
      for root_index, root in safepoint.roots {
        let valid = match root {
          Register(Int, id) => id >= 0 && id < 31
          Register(FpVector, id) => id >= 0 && id < 32
          Stack(offset~, ty~) =>
            offset >= 0 && offset % (if ty == V128 { 16 } else { 8 }) == 0
        }
        if !valid {
          raise InvalidRootLocation(safepoint=index, root=root_index)
        }
      }
      if safepoint.stack_map is Some(stack_map) {
        if stack_map.id < 0 || stack_map.argument_root_count < 0 {
          raise InvalidStackMap(safepoint=index)
        }
        stack_map_count += 1
      }
    }
    if stack_map_count > 0 {
      let seen = FixedArray::make(stack_map_count, false)
      let mut out_of_range = false
      for index, safepoint in safepoints {
        if safepoint.stack_map is Some(stack_map) {
          if stack_map.id < stack_map_count {
            if seen[stack_map.id] {
              raise InvalidStackMap(safepoint=index)
            }
            seen[stack_map.id] = true
          } else {
            out_of_range = true
          }
        }
      }
      if out_of_range {
        // Preserve duplicate-before-gap precedence when an ID >= stack_map_count repeats.
        let stack_map_ids : @hashset.HashSet[Int32] = HashSet([])
        for index, safepoint in safepoints {
          if safepoint.stack_map is Some(stack_map) &&
            !stack_map_ids.insert_and_check(stack_map.id) {
            raise InvalidStackMap(safepoint=index)
          }
        }
        raise InvalidStackMap(safepoint=0)
      }
    }
  }
  verify_unwind(architecture, code_size, unwind)
}

///|
pub fn build(
  architecture : Architecture,
  code : Array[Byte],
  inline_data~ : Array[InlineData] = [],
  relocations~ : Array[Relocation] = [],
  sources~ : Array[SourceSite] = [],
  traps~ : Array[TrapSite] = [],
  safepoints~ : Array[SafepointSite] = [],
  unwind~ : Array[UnwindDirective] = [],
) -> UnlinkedCodeObject raise CodeObjectVerifyError {
  let object = {
    architecture,
    code: code.copy(),
    inline_data: inline_data.copy(),
    relocations: relocations.copy(),
    sources: Full(sources.copy()),
    traps: traps.copy(),
    safepoints: safepoints.map(site => {
      SafepointSite(
        site.offset,
        site.kind,
        site.roots,
        source?=site.source,
        stack_map?=site.stack_map,
      )
    }),
    unwind: unwind.copy(),
  }
  object.verify()
  object
}
