// Register-only guest calls. The outer x64 wrapper supplies the private
// SysV ABI even on Windows. Each value occupies one 64-bit buffer slot.
#if defined(__APPLE__)
#define SYMBOL(name) _##name
#else
#define SYMBOL(name) name
#endif

.text
.macro integer_entry name, nargs, nresults
    .p2align 4
    .globl \name
\name:
#if defined(__aarch64__) || defined(_M_ARM64)
    stp x19, x30, [sp, #-16]!
    mov x19, x1
    mov x16, x2
    .if \nargs > 0
    ldr x1, [x19]
    .endif
    .if \nargs > 1
    ldr x2, [x19, #8]
    .endif
    blr x16
    .if \nresults
    str x0, [x19, #(8 * \nargs)]
    .endif
    mov w0, wzr
    ldp x19, x30, [sp], #16
    ret
#elif defined(__x86_64__) || defined(_M_X64)
    pushq %r14
    movq %rsi, %r14
    movq %rdx, %r11
    .if \nargs > 0
    movq (%r14), %rsi
    .endif
    .if \nargs > 1
    movq 8(%r14), %rdx
    .endif
    call *%r11
    .if \nresults
    movq %rax, (8 * \nargs)(%r14)
    .endif
    xorl %eax, %eax
    popq %r14
    ret
#endif
.endm

integer_entry SYMBOL(wasmoon_entry_00), 0, 0
integer_entry SYMBOL(wasmoon_entry_01), 0, 1
integer_entry SYMBOL(wasmoon_entry_10), 1, 0
integer_entry SYMBOL(wasmoon_entry_11), 1, 1
integer_entry SYMBOL(wasmoon_entry_20), 2, 0
integer_entry SYMBOL(wasmoon_entry_21), 2, 1

#if !defined(__APPLE__) && !defined(_WIN32)
.section .note.GNU-stack,"",@progbits
#endif
