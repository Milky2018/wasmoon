/// Import resolution for the native JIT.

///|
#derive(Eq, Debug)
pub(all) enum ImportFunctionResolution {
  DirectImportFunction(Int64)
  HostImportFunctionAddr(Int32)
  UnsupportedImportFunction
}
