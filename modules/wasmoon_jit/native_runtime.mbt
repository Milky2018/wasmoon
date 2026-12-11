///|
pub using @global_cell {type NativeGlobalCell}

/// Wasmoon-owned native JIT runtime primitives and managed handles.

///|
pub using @runtime_bridge {native_value_slot_read, native_value_slot_write}

///|
/// Low-level trap detail captured by the JIT signal handlers (best-effort).
pub struct TrapDetails {
  signal : Int32
  pc : Int64
  link_register : Int64
  fp : Int64
  frame_return_address : Int64
  fault_addr : Int64
  trap_immediate : Int32
  func_idx : Int32
  registers : Array[(String, Int64)]
}

///|
pub fn TrapDetails::TrapDetails() -> TrapDetails {
  {
    signal: 0,
    pc: 0L,
    link_register: 0L,
    fp: 0L,
    frame_return_address: 0L,
    fault_addr: 0L,
    trap_immediate: 0,
    func_idx: -1,
    registers: [],
  }
}

///|
/// Get the last captured trap details (best-effort).
/// These fields are reset at the start of each JIT call.
pub fn get_last_trap_details() -> TrapDetails {
  let names = match (Some(host_native_target()) catch { _ => None }) {
    Some(X64) =>
      [
        "rax", "rcx", "rdx", "rbx", "rsi", "rdi", "r8", "r9", "r10", "r11", "r15",
      ]
    Some(AArch64) =>
      ["x0", "x1", "x2", "x3", "x6", "x7", "x8", "x9", "x10", "x11", "x15"]
    _ => []
  }
  let slots = [0, 1, 2, 3, 6, 7, 8, 9, 10, 11, 15]
  let registers = Array::makei(names.length(), i => {
    (names[i], c_jit_get_trap_xreg(slots[i]))
  })
  {
    signal: c_jit_get_trap_signal(),
    pc: c_jit_get_trap_pc(),
    link_register: c_jit_get_trap_lr(),
    fp: c_jit_get_trap_fp(),
    frame_return_address: c_jit_get_trap_frame_lr(),
    fault_addr: c_jit_get_trap_fault_addr(),
    trap_immediate: c_jit_get_trap_brk_imm(),
    func_idx: c_jit_get_trap_func_idx(),
    registers,
  }
}

///|
pub fn format_signal_name(sig : Int32) -> String {
  match sig {
    5 => "SIGTRAP(5)"
    10 => "SIGBUS(10)"
    11 => "SIGSEGV(11)"
    7 => "SIGBUS(7)"
    _ => "SIG(\{sig})"
  }
}

///|
/// The native runtime reports guest traps and runtime failures in one ABI.
#derive(Debug, Eq)
pub(all) enum JITTrapKind {
  MemoryOutOfBounds
  StackExhaustion
  Unreachable
  IndirectCallTypeMismatch
  InvalidConversionToInteger
  IntegerDivisionByZero
  IntegerOverflow
  BackendFailure
  OutOfMemory
  GcRootsUnavailable
  InvocationCancelled
  UncaughtException
  TableOutOfBounds
  NullReference
  UnalignedAtomic
  CastFailure
  ArrayOutOfBounds
  UninitializedElement
  UndefinedElement
  AllocationSizeTooLarge
  AtomicWaitNonSharedMemory
  AllocationFailed
  ContinuationConsumed
  UnhandledSuspension
  GcByteQuotaExceeded
  GcIdentityQuotaExceeded
  PendingWorkQuotaExceeded
  Unknown
}

///|
pub fn JITTrapKind::from_code(code : Int32) -> JITTrapKind {
  match code {
    1 => MemoryOutOfBounds
    2 => StackExhaustion
    3 => Unreachable
    4 => IndirectCallTypeMismatch
    5 => InvalidConversionToInteger
    6 => IntegerDivisionByZero
    7 => IntegerOverflow
    8 => BackendFailure
    9 => OutOfMemory
    10 => GcRootsUnavailable
    11 => InvocationCancelled
    12 => UncaughtException
    13 => TableOutOfBounds
    14 => NullReference
    15 => UnalignedAtomic
    16 => CastFailure
    17 => ArrayOutOfBounds
    18 => UninitializedElement
    19 => UndefinedElement
    20 => AllocationSizeTooLarge
    21 => AtomicWaitNonSharedMemory
    22 => AllocationFailed
    23 => ContinuationConsumed
    24 => UnhandledSuspension
    25 => GcByteQuotaExceeded
    26 => GcIdentityQuotaExceeded
    27 => PendingWorkQuotaExceeded
    _ => Unknown
  }
}

///|
pub fn JITTrapKind::message(self : JITTrapKind) -> String {
  match self {
    MemoryOutOfBounds => "out of bounds memory access"
    StackExhaustion => "call stack exhausted"
    Unreachable => "unreachable"
    IndirectCallTypeMismatch => "indirect call type mismatch"
    InvalidConversionToInteger => "invalid conversion to integer"
    IntegerDivisionByZero => "integer divide by zero"
    IntegerOverflow => "integer overflow"
    BackendFailure => "jit backend trap"
    OutOfMemory => "out of memory"
    GcRootsUnavailable => "gc precise roots unavailable"
    InvocationCancelled => "invocation cancelled"
    UncaughtException => "uncaught exception"
    TableOutOfBounds => "undefined element: out of bounds table access"
    NullReference => "null reference"
    UnalignedAtomic => "unaligned atomic"
    CastFailure => "cast failure"
    ArrayOutOfBounds => "out of bounds array access"
    UninitializedElement => "uninitialized element"
    UndefinedElement => "undefined element: out of bounds table access"
    AllocationSizeTooLarge => "allocation size too large"
    AtomicWaitNonSharedMemory => "atomic wait on non-shared memory"
    AllocationFailed => "failed to allocate"
    ContinuationConsumed => "continuation already consumed"
    UnhandledSuspension => "unhandled suspension"
    GcByteQuotaExceeded => "host GC byte quota exceeded"
    GcIdentityQuotaExceeded => "host GC identity quota exceeded"
    PendingWorkQuotaExceeded => "pending work quota exceeded"
    Unknown => "unknown trap"
  }
}

///|
pub fn jit_trap_message(code : Int32) -> String {
  JITTrapKind::from_code(code).message()
}

///|
pub fn is_cancelled_trap_code(code : Int32) -> Bool {
  code == 11
}

///|
pub fn is_wasi_exit_trap_code(code : Int32) -> Bool {
  code == 100
}

///|
/// Owned PCs already captured on the trapped activation before its fiber closes.
/// Frame zero is the fault PC; subsequent entries are caller return addresses.
pub fn get_last_trap_pcs() -> ReadOnlyArray[Int64] {
  ReadOnlyArray::from_array(
    Array::makei(c_jit_get_trap_frame_count(), c_jit_get_trap_frame_pc),
  )
}
