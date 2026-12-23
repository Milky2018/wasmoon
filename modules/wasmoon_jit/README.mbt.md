# wasmoon_jit

JIT integration and native runtime support for Wasmoon.

Use [`wasmoon_compiler`](../wasmoon_compiler/README.mbt.md) for portable
compilation, Wasm-to-MilkIR lowering, v16 artifact encoding/decoding,
performance metrics, and offline Explore. This native module reexports key
compiler entry points from its root package and provides native verification,
installation, and execution.

## When to use it

Use `wasmoon_jit` when integrating generated code with the Wasmoon runtime,
including VMContext layout, runtime helper symbols, trampolines, v16
artifacts, and installed-code lifecycle management.

An embedder can call `ValidatedJITInput::compile` with
`closed_table=true` if the host and its imports never modify non-exported
local tables in any instance using the artifact. The default is false.
The compiler checks each fixed-size table independently. It requires a
single active initializer at a known offset and no guest writes to that
table. A constant slot can then call a local function of the exact expected
type directly. For `table.copy`, only the destination is written.

### Migration from legacy planning APIs

The unused `CompilationMode`, `CompilationRequest`, `CompilationQueue`,
`TieredConfig`, `CompilationDecision`, `CompilationStrategy`, `Profiler`,
`CallCounter`, `HotThreshold`, `FunctionTemperature`, and `get_temperature`
APIs have been removed. Callers migrating from older releases must replace these
source-level APIs. Repository consumer inspection cannot rule out external
callers.

These APIs maintained standalone decisions and queues; the runtime never
consumed them to implement lazy or tiered compilation. The root reexports
`NativeCompiler` and `NovaCompiler`. The runtime installs [Nova](../../docs/nova.md)
entries per instance and retains their target and budget arrays in VMContext.
Core `wasmoon run` defaults to `--engine tiered` and also supports
`--engine eager`, `--engine nova` and `--engine interp`. The independent call-counting prototype was also unused;
`Milky2018/wasmoon_compiler/perf` remains the metrics API used by compilation.

`load_artifact` keeps loading separate from installation: it performs bounded
decoding, exact manifest and CPU-feature compatibility checks, symbolic target
validation, and code-object verification without resolving an address or
allocating executable memory.

The unused `make_cstring` and string-based `wasm_trap_payload` helpers are
retired. Runtime strings use the UTF-8 codec, and native trap emission uses typed
trap reasons. The unused WASI `native_read_to_memory` byte-at-a-time fallback is
also retired; active WASI reads use checked guest-memory ranges and buffered IO.

## Example: plan MilkIR through the Wasmoon JIT pipeline

`NativeCompiler::compile_core` runs platform-entry MilkIR through target lowering, register allocation, and emission, retaining the full symbolic code object and frame size. Dialect verification failures are returned as `JitPipelineError` before register allocation or emission.

```moonbit check
///|
test "compile a small MilkIR function for x64" {
  let signature = @milkir.Signature([I64, I64], [I64])
  let milk = @milkir.Function::with_signature("add64", signature)
  let lhs = milk.param(0).unwrap()
  let rhs = milk.param(1).unwrap()
  let sum = milk.new_value(I64)
  let entry = milk.new_block([])
  entry.append_inst(milk.new_inst(Scalar(IntBinary(Add)), [lhs, rhs], [sum]))
  entry.set_terminator(Return([sum]))
  let compiler = @wasmoon_jit.NativeCompiler(X64)
  let (object, frame_size) = compiler.compile_core(milk)
  debug_inspect(object.architecture(), content="X64")
  inspect(frame_size, content="0")
  inspect(object.code().length() > 0, content="true")
}
```

## Native bridge layout

The compiler, hostcall trampolines, and generated entry trampolines share the same
Wasm-internal call planner. Overflow integer slots precede aligned floating
point and vector slots for both arguments and result areas. Platform C register
assignments and stack alignment remain target-specific.

Host entries with up to two parameters and one result use statically linked
bridges when every slot is an integer or reference. These bridges use fixed
register assignments that follow the same Wasm-internal ABI. Other signatures use
entry trampolines generated on first use. Instances of one `LoadedArtifact`
reuse those trampolines by normalized parameter and result ABI.
To share across artifacts, pass the same
`EntryTrampolineCache` as `entry_cache` to the runtime's module loaders on one
execution thread. Component sessions do this for their Core instances.
Each context reserves its own logical code bytes on first use. Closing the
context returns that charge. The cache retains only executable code and
signature metadata until it is cleared or dropped. Clearing it leaves active
bindings valid. Each instance installs its generated host import trampolines
together in one executable mapping. Direct native imports use their supplied
addresses.

`plan_hostcall_import_trampoline_layout` now takes only parameter and result
types and describes the values buffer. Its unused register-limit parameters,
`int_overflow_count`, and `float_overflow_types` fields have been removed;
physical register placement belongs to the internal call planner.

The legacy `Array[Int32]` trampoline helpers (`HostcallImportTrampolineCode`,
`build_entry_trampoline_for_target`, `build_hostcall_import_trampoline_for_target`,
and `JitCodeInstaller::install_trampoline`), `entry_trampoline_value_type_code`,
`entry_trampoline_type_codes`, `entry_trampoline_signature_hash`,
negative-pointer import lookup helpers (`get_import_trampoline`,
`is_jit_supported_module`, `resolve_import_function_ptr`,
`classify_import_function_ptr`, and `resolve_import_function`), thread-local
hostcall slot getters and frameless registration (`get_hostcall_func_addr`,
`hostcall_value_slot_read`, `hostcall_value_slot_write`,
`get_hostcall_num_arg_slots`, `get_hostcall_num_result_slots`, and
`NativeJITContext::set_hostcall_callback`), `Milky2018/wasmoon_jit/native/ffi`
exports `c_jit_get_hostcall_func_idx`, `c_jit_get_hostcall_values_ptr`,
`c_jit_get_hostcall_num_args`, `c_jit_get_hostcall_num_results`,
`c_jit_read_i64`, and `c_jit_write_i64`, and the deprecated
`alloc_wasm_stack` / `has_wasm_stack` aliases have been retired. Use
`build_entry_trampoline_bytes`, `build_hostcall_import_bytes`,
`JitCodeInstaller::install_trampoline_bytes`, `EntryTrampolineCache`, typed
`ImportFunctionResolution` resolvers, `HostcallFrame` via
`set_hostcall_frame_callback`, `native_value_slot_read` /
`native_value_slot_write` for owned native ABI slots, and
`configure_native_fiber_stack_size` / `has_configured_native_fiber_stack_size`.

## Persisted artifacts

**Only execute code from a trusted producer.** Protect the cache directory,
including `.cwasm.func` entries, from untrusted writers for the lifetime of
the mappings. Structural checks cannot authenticate native instructions or
prove that they enforce Wasm isolation. If provenance is unknown, compile
the original Wasm using a trusted toolchain and a fresh private cache.

The [portable codec](../wasmoon_compiler/artifact/README.mbt.md) defines v16.
The cache namespace follows the format version. Reuse also requires matching
JIT ABI, codegen revision (including layout), target, module identity,
policy and context shape. The host must provide all required CPU features.
Supply independently expected values when loading persisted code.
Copying identity fields from a manifest
cannot establish that the file corresponds to a particular source module.

The module compiler fixes local relative branches after ordering the functions. Single-function
compilation and `explore` still expose the symbolic code object before linking.
Recompile the original Wasm to replace older artifacts.

`load_artifact` decodes bytes in memory. `load_artifact_file` pins the opened
file and verifies its metadata and remaining fixups. `load_jit_cache` uses
this path and removes rejected cache entries. Each install maps the code
section privately, patches individual relocation fields and any required
veneers, and publishes the mapping after enabling execution. On Linux, files
on noexec mounts are treated as unavailable during lookup. Use a trusted
cache directory on a filesystem that permits executable mappings. Publish by atomic rename,
as `save_jit_cache` does. Never truncate or overwrite a mapped file in place.

Source ranges for inlined loads retain the logical callee and the physical
caller so that a cached artifact can report both locations on a trap.
See [current compatibility and release evidence](https://github.com/Milky2018/wasmoon/blob/main/docs/support.md#source-and-release).

`wasmoon run` caches binary preloads and the main module separately.
[Tiered](../../docs/nova.md) checks the complete image first. On a miss it
reads ordinary MilkIR promotions from a separate `.cwasm.tiered` file for the
unchanged binary. A command shares one `TieredCaches` across instances.
Each instance links cached callers and their direct dependencies against
its own targets, replacing baseline callees when a cached promotion is
available. At exit, `TieredCache::flush` atomically replaces each changed
file once. Concurrent writers can overwrite each other's additions.
Use `-D logging` to see lookup and write times and the number of cached bodies.

On a module miss, the JIT engine and `ValidatedJITInput::load_or_compile` can reuse large
scalar functions from the same module or related binaries in the same trusted
cache directory. Functions with at least 256 Wasm instructions are candidates.
Identical keys share a single lookup, compilation and write. A unique body
that emits fewer than 64 native code bytes skips the separate file write.
The `.cwasm.func` files contain unlinked baseline code without relocations or
safepoints. Their keys include the function signature, locals, body, memory
layout (including imported memories), numeric globals, instruction spacing
and compilation policy. Loading rebinds the function index and original byte
positions before module verification.
The CLI's cache report describes the whole module. Use `run -D logging` to see
how many functions were reused on a miss. `load_or_compile_binary_jit`,
`load_or_compile_skeleton_jit`, and `ValidatedJITInput::load_or_compile_bytes`
probe the module cache directly from validated declaration headers
(`parse_module_skeleton`) without decoding Section-10 function bodies on a
verified hit whose persisted `ModuleCacheSummary` satisfies the active feature
policy, while `load_or_compile_validated_jit` bypasses both caches for AST
inputs without original binary bytes, trap dumps and compiler diagnostics.

Instances created from the same native `LoadedArtifact` share linked function
bodies and lazily installed entry trampolines. Each instance has its own
VMContext and import bindings. Each budget pays once for the shared image and
for each entry signature it uses. Instance-bound callables and import batches
are charged separately. Store-bound modules remain callable by sibling modules
until the last binding closes. Close modules and Stores on the registering
thread after calls and continuations have finished. This
withdraws trap ranges before releasing executable memory.

The root package's `LoadedArtifact` also retains immutable prepared native
safepoints, shared by contexts bound from that artifact. Modules with no
safepoints allocate no native descriptor table. Pass `loaded.verified()` to
`installer.install`. The lower-level loader exposes `metadata`, where mapped
functions have empty code arrays, including those with fixups. Use `artifact()` and
`code_objects()` to materialize complete bodies for inspection or re-encoding.
Contexts retain safepoints after the loaded artifact is released. Compatibility
setters detach a private table before replacing a shared entry; bind metadata
only outside execution, including suspended execution of that context.

## Compiler pipeline

JIT compilation composes `wasmoon_compiler/wasm_milkir` (`frontend`, `optimize`,
`native`) with `milkir` (`milkir/optimize`, `milkir/native`,
`milkir/{x64,aarch64}`, `milkir/vcode_regalloc`, and `milkir/code_object`),
emitting machine code through `x64_target` and `aarch64_target`. The resulting
code object is combined with VMContext metadata, runtime symbols, and
trampolines before it is installed and executed by `wasmoon_jit` or bound to a
Store in `Milky2018/wasmoon/jit/execution`.

## Native resource handles

Memory descriptors (`MemoryDescriptor`), GC heaps (`GCHeapHandle`),
and indirect tables (`NativeTableHandle`) are managed opaque `type` values.
Each native descriptor is allocated directly with `moonbit_make_external_object`;
its finalizer releases its backing allocations. Copying a handle retains the
resource through MoonBit RC, without a separate native owner counter or pointer
wrapper. FFI operations borrow their arguments.

`Memory::desc_ptr()`, `NativeJITContext::memory_descriptor()`,
`CHeap::get_ptr()`, and `JITTable::raw_ptr()` return retaining
handles. The owning Store can close while independently retained handles remain
valid. Closing a CHeap or JITTableOwner invalidates aliases of that logical view
and releases its reference; it does not invalidate another context's binding.
Memory close similarly releases its descriptor. Explicit descriptor retain/free
functions are no longer part of the MoonBit API.

JIT contexts retain every bound memory, table and heap. Exception and parked
continuation root registrations retain their heap until unregistration; the
heap's registration list is non-owning. Table descriptors stay at a stable
address as their entry arrays grow, and publish the new layout to all registered
contexts. These context backlinks are non-owning and are unlinked before
releasing the descriptor. Atomic wait registrations retain memory until
cancellation or finalization. Native test workers acquire/release their RC
references on the calling/joining thread, never on the worker thread.

`null()` creates a managed empty handle, not a C NULL pointer.
`is_null()` identifies an empty handle; descriptor equality compares live pointer
identity and treats empty descriptors as equal. Native entrypoints normalize
empty memory/heap handles to NULL before invoking internal helpers.
There is no public integer-to-handle cast. Machine-code addresses, relocation
values, raw byte addresses used for address arithmetic, and encoded guest values
remain integers; callers must keep the relevant owner alive while using raw
addresses. Lexical scope alone does not retain an owner past its last use;
prefer descriptor-based operations over extracting an integer address.

`DWARFBuilder` is a managed opaque `type`: its complete native state is allocated
by `moonbit_make_external_object`, without a separate pointer wrapper or manual
reference count. MoonBit aliases and capturing closures retain the same object.
The finalizer unregisters debug information, frees the object buffer and clears
the borrowed active-builder pointer. `destroy()` performs the same cleanup early
and is idempotent; the MoonBit allocation survives until its last reference is
released. After close, mutations are ignored and lookup returns None. Repeated
registration is idempotent; unregister releases the generated buffer and permits
registration again while the builder remains open.


### Checked linear-memory access

Public descriptor read, write, copy, move and fill operations return 0 on
success and -1 for invalid descriptors, negative offsets/lengths, or ranges
outside the current committed memory. Reads and writes also reject lengths
larger than their MoonBit buffer. Rejection leaves the destination unchanged.
Copies support overlapping ranges.

A zero-length operation succeeds at any in-bounds position, including the end
of a live zero-byte allocation. It never dereferences a pointer. Empty handles
and positions past the end are rejected even for zero-length operations.
The descriptor argument retains the allocation throughout each operation.

The unused raw-address memory_read and memory_init APIs have been removed.
Use memory_descriptor_read and memory_descriptor_write_bytes instead.
alloc_memory/free_memory remain low-level unmanaged allocation operations for
native ABI fixtures; callers must track ownership, capacity and alias lifetime.
They are not substitutes for checked linear-memory access.

The legacy `JitIntegrationPlan`, `JitCodeObject`, `GcSafepoint`, integration
planners, and the one-shot `plan_wasm_body_aarch64_code_object` and
`plan_wasm_body_x64_code_object` adapters have been removed. Use `NativeCompiler::compile_core` for platform-entry code objects,
or `NativeCompiler::compile_wasm_body_artifact_function` for Wasm artifacts;
the target link plans and artifact installer retain full symbolic metadata.

The unused `decode_i31`, `is_i31`, and `take_pending_trap_message` convenience
helpers are also retired. Store-aware value decoding and structured trap
handling remain part of the runtime entry-call path.
