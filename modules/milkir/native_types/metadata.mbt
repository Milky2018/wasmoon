///|
/// Embedding-visible stack-map identity and argument-root contract.
#derive(Debug, Eq)
pub(all) struct StackMapMetadata {
  id : Int32
  argument_root_count : Int32
}

///|
pub fn StackMapMetadata::StackMapMetadata(
  id : Int32,
  argument_root_count~ : Int32,
) -> StackMapMetadata {
  { id, argument_root_count, }
}
