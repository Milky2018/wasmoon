#ifndef WASMOON_TRAP_CODE_H
#define WASMOON_TRAP_CODE_H

#include "../context/jit_context.h"

int jit_owns_pc(jit_context_t *ctx, uintptr_t pc);

#endif
