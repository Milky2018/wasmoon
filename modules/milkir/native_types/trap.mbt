///|
/// Stable payload carried by native trap instructions on all targets.
/// Runtime embeddings decode this payload separately from host error codes;
/// dialect-specific traps use `User(payload)`.
pub fn TrapReason::native_payload(self : TrapReason) -> UInt32 {
  match self {
    Unreachable => 0U
    MemoryOutOfBounds => 1U
    InvalidConversionToInteger => 3U
    IntegerDivisionByZero => 4U
    IntegerOverflow => 5U
    UnsupportedOperation => 6U
    NullReference => 8U
    UnalignedAtomic => 9U
    StackOverflow => 10U
    User(payload) => payload.reinterpret_as_uint() & 0xFFFFU
  }
}
