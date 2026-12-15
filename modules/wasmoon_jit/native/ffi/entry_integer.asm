; MASM counterpart of entry_integer.S, called with the private SysV ABI.
option casemap:none
.code
integer_entry MACRO entry_name, nargs, nresults
    ALIGN 16
    PUBLIC entry_name
entry_name:
    push r14
    mov r14, rsi
    mov r11, rdx
    IF nargs GT 0
        mov rsi, [r14]
    ENDIF
    IF nargs GT 1
        mov rdx, [r14+8]
    ENDIF
    call r11
    IF nresults
        mov [r14+8*nargs], rax
    ENDIF
    xor eax, eax
    pop r14
    ret
ENDM

integer_entry wasmoon_entry_00, 0, 0
integer_entry wasmoon_entry_01, 0, 1
integer_entry wasmoon_entry_10, 1, 0
integer_entry wasmoon_entry_11, 1, 1
integer_entry wasmoon_entry_20, 2, 0
integer_entry wasmoon_entry_21, 2, 1
END
