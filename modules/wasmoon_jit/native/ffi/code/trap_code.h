#ifndef WASMOON_TRAP_CODE_H
#define WASMOON_TRAP_CODE_H

#include "../context/jit_context.h"

jit_context_t *trap_context_for_pc(const jit_callable_registry_t *registry, uintptr_t pc);

#endif
