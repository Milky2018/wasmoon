///|
/// Structured errors for WebAssembly Component Model validation.

///|
#derive(Debug, Eq)
pub(all) suberror ComponentValidationError {
  InvalidTypeIndex(Int32)
  TypeIndexNotFuncType(Int32)
  TypeIndexNotComponentType(Int32)
  TypeIndexNotInstanceType(Int32)
  TypeIndexNotDefinedType(Int32)
  TypeIndexNotResourceType(Int32)
  InvalidFuncIndex(Int32)
  InvalidValueIndex(Int32)
  InvalidComponentIndex(Int32)
  InvalidInstanceIndex(Int32)
  InvalidCoreFuncIndex(Int32)
  InvalidCoreModuleIndex(Int32)
  InvalidCoreInstanceIndex(Int32)
  InvalidCoreTypeIndex(Int32)
  CoreTypeIndexNotModuleType(Int32)
  InvalidCoreTableIndex(Int32)
  InvalidCoreMemoryIndex(Int32)
  InvalidCoreGlobalIndex(Int32)
  InvalidCoreTagIndex(Int32)
  DuplicateCanonOption(String)
  MissingCanonOption(String)
  CanonExpectedFuncType(Int32)
  CanonAsyncTypeMismatch(Int32)
  CanonMemoryNot32Bit(Int32)
  CanonCoreFuncTypeMismatch(String)
  CanonOptionNotAllowed(String)
  UnsupportedCoreSort(Int32)
  UnsupportedComponentImport
  UnsupportedComponentExport
  ExportedImportedFunc(Int32)
  InvalidKebabName(String)
  DuplicateImportName(String)
  DuplicateExportName(String)
  FuncParamNameConflict(String, String)
  DuplicateInstantiationArg(String)
  MissingInstanceExport(Int32, String)
  MissingCoreInstanceExport(Int32, String)
  MissingComponentImport(String)
  ComponentImportTypeMismatch(String)
  MissingExpectedExport(String)
  AscribedExportTypeIncompatible
  AliasTargetMismatch(String)
  SectionParseError(Int32, String)
  UnsupportedSection(Int32, String)
  MalformedSection(Int32, String)
  CoreModuleParseError(String)
  CoreModuleError(String)
}

///|
fn section_decode_error(
  section : Int32,
  error : @component.ComponentParseError,
  context~ : String = "",
) -> ComponentValidationError {
  let message = context + error.to_string()
  if error.is_unsupported() {
    UnsupportedSection(section, message)
  } else {
    MalformedSection(section, message)
  }
}

///|
/// Keep `Show` behavior while migrating from deprecated `derive(Show)` to
/// `derive(Debug)`.
pub impl Show for ComponentValidationError with fn output(self, logger) {
  let diagnostic = match self {
    UnsupportedSection(section, message) => SectionParseError(section, message)
    CoreModuleParseError(message) => CoreModuleError(message)
    other => other
  }
  logger.write_string(@types.compact_show_repr(Repr(diagnostic).to_string()))
}
