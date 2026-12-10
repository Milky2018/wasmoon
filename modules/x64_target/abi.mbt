///|
pub const X64_INVALID_CONVERSION_BRK : UInt32 = 3U

///|
pub const X64_DIVISION_BY_ZERO_BRK : UInt32 = 4U

///|
pub const X64_INTEGER_OVERFLOW_BRK : UInt32 = 5U

///|
pub const STACK_ALIGNMENT_BYTES : Int32 = 16

///|
pub const RSP_REG : Int32 = 4

///|
pub const RBP_REG : Int32 = 5

///|
/// System V AMD64 integer parameter registers: RDI, RSI, RDX, RCX, R8, R9.
pub let sysv_int_arg_regs : ReadOnlyArray[Int32] = [7, 6, 2, 1, 8, 9]

///|
/// System V AMD64 integer return registers: RAX, RDX.
pub let sysv_int_result_regs : ReadOnlyArray[Int32] = [0, 2]

///|
/// System V AMD64 caller-saved GPRs: RAX, RCX, RDX, RSI, RDI, R8, R9, R10, R11.
pub let sysv_caller_saved_gprs : ReadOnlyArray[Int32] = [
  0, 1, 2, 6, 7, 8, 9, 10, 11,
]

///|
/// System V AMD64 callee-saved GPRs (excluding RSP): RBX, RBP, R12, R13, R14, R15.
pub let sysv_callee_saved_gprs : ReadOnlyArray[Int32] = [3, 5, 12, 13, 14, 15]

///|
/// Windows x64 integer parameter registers: RCX, RDX, R8, R9.
pub let win64_int_arg_regs : ReadOnlyArray[Int32] = [1, 2, 8, 9]

///|
/// Windows x64 integer return register: RAX.
pub let win64_int_result_regs : ReadOnlyArray[Int32] = [0]

///|
/// Whether a 64-bit value fits in a sign-extended 32-bit x64 immediate.
pub fn fits_signed_imm32(value : Int64) -> Bool {
  value >= -0x80000000L && value <= 0x7FFFFFFFL
}

///|
/// Whether a 32-bit displacement fits in a sign-extended 8-bit x64 immediate.
pub fn fits_signed_imm8(value : Int32) -> Bool {
  value >= -128 && value <= 127
}
