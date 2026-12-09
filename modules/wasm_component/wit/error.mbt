///|
/// Structured diagnostics for WIT parsing, resolution, and component codecs.

///|
#derive(Debug, Eq)
pub(all) suberror WitError {
  LexError(line~ : Int32, col~ : Int32, message~ : String)
  ParseError(line~ : Int32?, col~ : Int32?, message~ : String)
  ResolveError(String)
  EncodeError(String)
  DecodeError(String)
}

///|
pub fn WitError::to_string(self : WitError) -> String {
  match self {
    LexError(line~, col~, message~) => "\{message} at \{line}:\{col}"
    ParseError(line=Some(line), col=Some(col), message~) =>
      "\{message} at \{line}:\{col}"
    ParseError(line=_, col=_, message~) => "\{message} at EOF"
    ResolveError(msg) | EncodeError(msg) | DecodeError(msg) => msg
  }
}

///|
pub impl Show for WitError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub extend WitError with Debug::{to_repr}

///|
pub extend WitError with Eq::{not_equal, equal}

///|
pub extend WitError with Show::{output}
