///|
/// Minimal WIT (WebAssembly Interface Types) text parser/printer used by `wasmoon-tools`.
///
/// This parser supports the subset needed for basic inspection.

///|
pub(all) suberror WitError {
  Error(String)
}

///|
pub fn WitError::to_string(self : WitError) -> String {
  match self {
    Error(msg) => msg
  }
}

///|
pub impl Show for WitError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub extend WitError with Show::{output}

///|
