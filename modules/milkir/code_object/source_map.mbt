///|
/// A single-symbol instruction range. A byte offset of -1 denotes missing
/// source information. Native offsets are relative to the end of the prologue.
#valtype
pub(all) struct CompactSourceSite {
  offset : Int32
  length : Int32
  byte_offset : Int32
  line : Int32
}

///|
pub(all) enum SourceMap {
  Full(Array[SourceSite])
  Compact(String, Int32, ReadOnlyArray[CompactSourceSite])
}

///|
fn CompactSourceSite::expand(
  self : CompactSourceSite,
  symbol : String,
  base : Int32,
) -> SourceSite {
  let byte_offset = if self.byte_offset < 0 {
    None
  } else {
    Some(self.byte_offset.to_int64())
  }
  SourceSite(
    self.offset + base,
    SourceLocation(symbol, self.line, 1, byte_offset~),
    length=self.length,
  )
}

///|
fn SourceMap::expand(self : SourceMap) -> Array[SourceSite] {
  match self {
    Full(sites) => sites.copy()
    Compact(symbol, base, sites) => sites[:].map(s => s.expand(symbol, base))
  }
}

///|
pub impl Debug for SourceMap with fn to_repr(self) {
  Debug::to_repr(self.expand())
}

///|
/// Find the last start at or before the PC, excluding gaps and synthetic code.
pub fn SourceMap::lookup(self : SourceMap, offset : Int32) -> SourceSite? {
  let mut lo = 0
  let mut hi = match self {
    Full(sites) => sites.length()
    Compact(_, _, sites) => sites.length()
  }
  while lo < hi {
    let mid = (lo + hi) / 2
    let start = match self {
      Full(sites) => sites[mid].offset
      Compact(_, base, sites) => base + sites[mid].offset
    }
    if start <= offset {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  guard lo > 0 else { return None }
  let site = match self {
    Full(sites) => sites[lo - 1]
    Compact(symbol, base, sites) => sites[lo - 1].expand(symbol, base)
  }
  if offset < site.offset + site.length {
    Some(site)
  } else {
    None
  }
}

///|
/// Attach single-symbol ranges without expanding one location per instruction.
pub fn UnlinkedCodeObject::with_compact_sources(
  self : UnlinkedCodeObject,
  symbol : String,
  base : Int32,
  sites : ArrayView[CompactSourceSite],
) -> UnlinkedCodeObject raise CodeObjectVerifyError {
  let mut end = 0
  for index, site in sites {
    let offset = base + site.offset
    if base < 0 ||
      site.offset < end ||
      !valid_code_offset(self.architecture, self.code.length(), offset) ||
      site.length < 0 ||
      site.length > self.code.length() - offset ||
      symbol.is_empty() ||
      site.line < 0 ||
      site.byte_offset < -1 {
      raise InvalidSourceSite(index~, offset~)
    }
    end = site.offset + site.length
  }
  { ..self, sources: Compact(symbol, base, ReadOnlyArray::from_array(sites)), }
}
