///|
pub const AARCH64_INVALID_CONVERSION_BRK : UInt32 = 3U

///|
pub const AARCH64_DIVISION_BY_ZERO_BRK : UInt32 = 4U

///|
pub const AARCH64_INTEGER_OVERFLOW_BRK : UInt32 = 5U

///|
pub const STACK_ALIGNMENT_BYTES : Int32 = 16

///|
pub const IP0_REG : Int32 = 16

///|
pub const IP1_REG : Int32 = 17

///|
pub const PLATFORM_REG : Int32 = 18

///|
pub const FP_REG : Int32 = 29

///|
pub const LR_REG : Int32 = 30

///|
pub const SP_ZR_REG : Int32 = 31

///|
/// AAPCS64 integer argument registers: X0..X7.
pub let aapcs64_int_arg_regs : ReadOnlyArray[Int32] = [0, 1, 2, 3, 4, 5, 6, 7]

///|
/// AAPCS64 integer return registers: X0..X1.
pub let aapcs64_int_result_regs : ReadOnlyArray[Int32] = [0, 1]

///|
/// AAPCS64 caller-saved integer registers: X0..X17.
pub let aapcs64_caller_saved_gprs : ReadOnlyArray[Int32] = [
  0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17,
]

///|
/// AAPCS64 callee-saved general-purpose registers (excluding FP/LR): X19..X28.
pub let aapcs64_callee_saved_gprs : ReadOnlyArray[Int32] = [
  19, 20, 21, 22, 23, 24, 25, 26, 27, 28,
]
