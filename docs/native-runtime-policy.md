# Native runtime policy ownership

## State and owners

| State or operation | Current owner | Why native storage or control remains |
| --- | --- | --- |
| Wasm objects, object identities, contiguous payload, mark/sweep/compaction | Managed `GCHeapHandle` and native heap implementation | Generated code directly addresses this layout; moving payloads requires refreshing native heap pointers. Logical Store reachability is expanded by MoonBit. |
| Ordinary struct and array allocation under pressure or after failure | MoonBit `native/ffi/gc_heap.mbt::allocate` | C detects pressure against the published limit, attempts physical allocation, assembles pinned roots and reports admission. MoonBit orders collections and retries and classifies failures. |
| Collection cadence and next allocation allowance | MoonBit `native/ffi/gc_collection.mbt` | C reports generation eligibility and occupancy, maintains remembered edges and translates an allowance into a byte limit for generated code. |
| Explicit, live activation, spilled, table and parked roots | Native activation/root registrations plus MoonBit Store visitor | Native stack maps and parked stacks contain machine addresses. The Store visitor traces MoonBit wrappers, exceptions and continuations; its closure exists only during an execution/collection scope. |
| Collection/rollback protocol, visitor ownership and reentry | MoonBit `CollectionState` | Native code copies root spans and mutates physical object storage. MoonBit updates the cached precision flag outside an active collection. |
| Stable exception identity, tag layouts, payload registry, admission and reclamation | MoonBit `ExceptionState` with packed numeric metadata and an RC-retained native callback view | One RC storage owner holds fallible payload buffers and physical root/quota leases. C has no identity registry or reclamation decisions. Handler jump buffers remain a control-transfer primitive. |
| Continuation identities, admission, marks, retirement and sealing | MoonBit `ContinuationState`; an RC bridge retains it | RC physical storage owns bodies, buffers and root/quota leases. Active native cancellation scopes pin bodies directly. Saved machine stacks, platform contexts and stack transfers remain native primitives. |
| Immutable callable metadata | MoonBit registry with RC-retained native array view | Existing example of one logical owner and direct native reads without a second mutable registry. |
| Builtin/import semantics and typed values | MoonBit Store host functions plus the shared hostcall trampoline | Native code transports typed value slots and performs ABI entry/exit; import names do not select duplicate C host implementations. |
| Tests that allocate private activation layouts | `native/ffi/testing`, compiled by `native` | Test callers retain the `native_test_support` MoonBit facade. No other package allocates a copy of the private activation layout. |

## Native source ownership

The `wasmoon_jit/native` packages own quota reservations, cleanup callbacks
and fallible allocations (`ownership`), executable mappings (`exec_memory`),
host feature queries (`platform`), and debug metadata registration (`dwarf`).
The WASI and reactor packages in `wasmoon` build their own stubs and share the
descriptor code in `wasmoon/host_io`.

The JIT context, trap activation, parked roots and guest-call helpers share
private state during a single invocation. The native package builds one archive
for these C objects, executable memory, DWARF registration and the shared
allocator. GNU ld scans package archives once in dependency order. Keeping the C
call graph in one archive allows each MoonBit API package to link independently
and keeps the allocator's failure counter unique per thread. The `context`,
`control`, `memory` and `gc` directories own the corresponding layouts and
operations. `code` owns the entry trampoline, and `abi` contains the platform
assembly and generated guest bridges. Each translation unit includes the
contracts it uses. Test fixtures that inspect these layouts compile as separate
archive members in `testing`.

## Remaining native decisions after the migrations

The boundary for [#596 (ISS-635)](https://github.com/Milky2018/wasmoon/issues/596)
is the point where the caller can safely regain control. These paths still
make decisions in C.

| Path under `native/ffi` | Decision retained in C | Ownership constraint |
| --- | --- | --- |
| `control/hostcall.c`, `control/trap.c`, `control/fiber.c` | Check slot bounds, interpret resume status, deliver a pending exception before a trap, decrement and refill the poll counter, and detach or abandon activations. | MoonBit supplies the host result, cancellation predicate and scheduling settings. Native activations pin the invocation's controls across reentry. Generated polls can address the counter directly. The standalone native scheduling default of 1024 still duplicates the high-level default. |
| `control/exception.c`, `control/guest_continuation.c` | Select a handler, restore root scopes, forward a suspension, and release pins on failed transfer or cancellation. | These decisions depend on the current machine stack and its handler chain. Registry operations must return before a jump or stack switch. |
| `code/trap_code.c`, `control/trap.c` | Attribute a fault to reachable code and a guarded memory, then recover or pass the fault on. | Installation supplies code ranges and import reachability. Signal handling cannot call a managed visitor or allocate. |
| `gc/gc_type_cache.c`, `gc/gc_ops.c` | Classify encoded references, test cached subtypes and raise cast, null and bounds traps. | The Store supplies canonical types. Compiled helpers consume native words and metadata directly. These checks still need parity tests against the interpreter. |
| `memory/segment_ops.c` | Check dropped segments and bounds before admission. A packed data constructor can request one collection and must re-read the segment and layout afterward. | A visitor can change the binding. Keeping a borrowed source across collection or using the ordinary retry loop would change lifetime or trap ordering. |
| `memory/memory_ops.c`, `memory/managed_table.c`, `memory/atomic_wait.c` | Enforce growth limits, resize reservations, publish aliased table views, expire or wake waiters and release them on cancellation. | The Store sets limits and owns logical resources. Shared memory growth and waiter transitions must stay synchronized with native publication. Atomic quota counters and physical leases live in `native/ownership`. |

These are limits on the migration. In particular, the interpreter and JIT
still implement separate instruction checks. Moving those checks requires
preserving guest trap ordering, callback lifetimes and hot-path costs.

## Synchronous GC allocation call

1. Generated code spills roots according to its safepoint metadata. The native
   bridge resolves the active context, prepares arguments and selects roots.
2. A C stack request borrows the payload and root buffers. Its input format is
   one of struct words, array fill word, array words, struct slots, array fill
   slot or array slots. These formats describe native storage, not a generic
   runtime opcode dispatcher.
3. On pressure before the first attempt, or after a failed ordinary attempt,
   the heap calls a closed MoonBit `FuncRef`. It captures no Store, heap or
   closure and creates no RC cycle. The request uses `#external`: it is a
   borrowed C stack address, not an external object that MoonBit can finalize.
4. MoonBit permits a young collection before the initial attempt under
   pressure. A failed allocation requires full collection. The retry budgets
   remain three for word inputs and one for full slots, independent of any
   initial pressure collection. A collection failure returns trap 10,
   independently of allocation exhaustion (9), payload quota (25) and
   identity quota (26).
5. The callback returns either a positive object identity or a negative trap
   code. The native caller releases temporary root/default buffers before
   raising a trap. Neither allocation primitives nor the callback transfer
   control with `longjmp` or park the stack.

The request and its buffers must not escape the synchronous call. Payload
buffers reside in the bridge/caller storage, not inside the movable Wasm heap.
The context retains its heap; collection additionally retains the heap while
invoking a visitor that can retire owners. Canonical runtime type binding is
performed on every successful physical attempt, for word and slot layouts.
Activation root assembly remains in `gc_collect_for_alloc_indexed_internal`. Its
guard protects native scratch preparation before the heap-wide coordinator
is entered.
A failed visitor receives the existing abort phase before the error returns.

## Allocation allowance

The initial allowance is 64 MiB. After a successful full collection or
rollback, MoonBit allows the larger of 64 MiB and live payload bytes.
Generational collections, including periodic majors, keep a 16 MiB nursery.
If the young visitor declines, the full collection uses the live-set rule.
An aborted trace leaves the previous limit intact. Publication precedes
auxiliary cleanup and the completion visitor, which can allocate again.

The moving heap caps the resulting end offset at `INT32_MAX`. The experimental
stable heap counts live bytes without holes, adds the allowance to the end of
the payload, and debits it when recycling a hole. Both use the same MoonBit
decision even when rollback empties the heap and skips physical compaction.
Previously that path retained the old limit, including any nursery allowance
and the size of discarded objects.

## Collection and rollback protocol

A native heap retains one MoonBit `CollectionState`; that state holds the
optional Store visitor and a per-heap collection guard, without a direct heap
field. A visitor may indirectly retain the heap through its Store. The visitor
remains bound only during the existing tracing scope,
so Store ownership still relies on balanced `begin_gc_tracing`/`end_gc_tracing`
rather than a permanent RC cycle. Binding and clearing are MoonBit operations.
The public `GCHeapHandle` and `CHeap` interfaces are unchanged.

Normal collection and allocation rollback enter the same closed, synchronous
coordinator with a borrowed native stack request. Both entry paths retain the
heap until the coordinator returns, including when a visitor closes its owning
`CHeap`. A recursive collection on the same heap returns failure without
entering another phase; a different heap has its own guard and may collect.

The coordinator captures one visitor for the complete prepare/finish/abort
protocol. It requests native root seeds, expands typed Store reachability,
decides whether to abort, selects physical sweep/compaction or rollback, then
sweeps exception and continuation owners before visitor completion. Abort
clears native/auxiliary marks and invokes phase 2 on that same captured visitor.
Replacing or clearing a binding in any callback affects the next collection.
The precision flag used by native marking is held stable until this protocol
ends; otherwise an integer resembling a reference could suddenly become a
conservative edge halfway through a precise collection.

The protocol helper is non-raising and returns every outcome to one outer
cleanup point. This avoids a generated per-collection `defer` environment;
release code inspection verifies that the outer coordinator allocates none.
Native root arrays and the visitor's result retain ordinary MoonBit ownership.
The borrowed request is neither RC-managed nor retained past the callback.
No trap or stack switch occurs while a MoonBit coordinator frame is active.

Native code retains root-span copying, stack-map access, physical mark/sweep,
compaction, rollback mutation and accounting primitives. The precision flag
and limit remain in the existing heap layout. There is one managed coordinator
per heap. Private test helpers receive a
heap made by the managed constructor, so tests do not have a second collector
without its state. The raw physical constructor is now private to its C file.

`gc_heap.mbt` and `gc_collection.mbt` remain in the handle's owning package
because construction and collection methods share private state and the closed
native callback contract; no public registry/layout getters are introduced.

## Exception registry and native control transfer

`native/ffi/exceptions.mbt` owns an `Array` of unboxed identity/liveness/mark
records, immutable reference-bearing tag masks, sealing and quota admission.
Identities remain monotonic across reclamation. Lookup first estimates a slot
from monotonic identities, validates the complete live identity, then falls
back to binary search when compaction leaves identity gaps. There is no mutable
lookup cache. Retirement leaves tombstones until batch compaction; sufficiently
sparse storage shrinks, while ordinary surviving collections retain headroom.
Both metadata and physical storage track occupancy rather than historical IDs.

A closed `FuncRef` factory lets standalone contexts create the same state
lazily; Store-bound contexts retain their shared arena. The private runtime
state adds one 8-byte factory pointer on 64-bit targets. The module-shaped layout
seen by generated code is unchanged. Private C test contexts use the managed
constructor rather than a second C-only registry.

The native adapter retains state through MoonBit RC. State owns one RC physical
storage owner and never owns the adapter or a context. That storage owns the
payload buffers and root registrations, retaining each bound quota once. Each
physical record stores accepted charge amounts; close returns those units,
unregisters roots and frees its buffer exactly once. There is no per-snapshot
managed wrapper or RC external object. MoonBit decides admission; failed
physical construction returns before MoonBit rolls back the charge. Appending,
moving, truncating and closing physical slots make no identity or GC decision.
Native control borrows storage only through the retained state, without
inspecting MoonBit's private record layout.

Compiled capture creates a borrowed stack request, invokes the synchronous
MoonBit insertion callback, then checks its returned reference/status. A
failure transfers control only after that callback returns. Throw-by-reference
receives a validated one-based slot from MoonBit, checks physical bounds and
copies the borrowed payload before the native jump. Tag-mask pointers are likewise borrowed from immutable
arrays owned by that registry. Neither pointer escapes these native operations.
The adapter follows the existing typed `FuncRef` conventions; it is not a
runtime opcode dispatcher.

Native root registrations count leases that borrow a heap's exception adapter.
Only the final lease clears that borrowed pointer, including on explicit
snapshot release, collection, clear and last-owner finalization. This permits
another arena to bind safely and prevents an empty heap from retaining a stale
adapter address. Logical marks and sweep decisions live in MoonBit; native
collector calls delegate to that state. Handler chains, spilled machine locals,
active payload copies and setjmp/longjmp remain native control machinery.

## Continuation lifecycle and cancellation

`ContinuationState` owns one-shot identities, lookup, consumption, GC marks,
heap-specific sweep decisions, quota admission and sealing. Packed numeric
handle rows borrow body addresses only while its RC physical storage owns them.
IDs decrease monotonically and never revive; compaction preserves identity
validation. A found index is consumed directly rather than looked up again by a
linear scan. Ordinary publication retains amortized capacity; explicit reclaim
and clear release excess storage.

The native RC bridge retains state; state owns storage; storage owns RC physical
bodies. State and bodies never retain the bridge or context. Bodies borrow
context-owned immutable type/trampoline/root descriptors and therefore remain
inside the existing execution-context lifetime. These descriptors describe a
machine call and are not a second mutable identity registry. No continuation
factory field was added to the context: the MoonBit type-definition method
creates an arena lazily before invoking the physical descriptor setter.

| Transition | Logical decision | Physical ownership and root visibility |
| --- | --- | --- |
| Create | Admit one pending-work unit, construct, publish a fresh identity | Storage owns a body and its accepted quota lease; parameter roots are registered. Failed construction rolls admission back before returning a trap status. |
| Bind | Consume the old identity, publish a new identity for the same body | Native code copies bound inputs and registers their roots. Failure closes the consumed body before raising a trap. |
| Resume | Consume the identity before executing | A native cancellation scope pins the body. Registrations use active ownership (reference zero); spilled guest roots stay on the physical stack. Scope-allocation failure releases the transferred lease before trapping. |
| Suspend | Publish a new identity after the native fiber returns | Storage retains the parked stack and roots. The resumer disowns its temporary scope pin only after publication succeeds. |
| Switch or forward | Consume the target and publish the source when a matching handler is found | An additional native scope pins the target across forwarding/yield. A matching resumer transfers that pin; cancellation releases nested scopes. Temporary inputs are freed before preparation errors trap. |
| Return, throw or cancel | Consumed identities remain invalid | Native control closes buffers, roots and stack idempotently. Final body release returns its accepted quota once. Exception capture returns a status so the resumer can clean up before throwing. |
| GC or explicit reclaim | Retire unmarked handles for the collecting heap; invalidate metadata before releasing owners | Physical table compaction transfers/drops RC ownership. Active native scope pins remain valid until disowned or cancelled. |
| Clear or last owner | Seal before clearing metadata; no further publication | Close all physical stacks before dropping table owners, since one stack's cancellation scopes can pin another body in that table. Then free the table. |

All callbacks are closed, synchronous `FuncRef`s. Creation requests and output
buffers use borrowed `#external` views and cannot escape. Native entry points
check the returned status and only then trap, yield or switch stacks. Generated
callback adapters contain no ownership operations on these borrowed request
views. No parked stack contains a suspended MoonBit frame.

Root registration now stores an explicit owner kind. Negative continuation
identities contain the exception tag bit, so classifying a lease from that bit
could prematurely detach a still-live exception arena. Exception and
continuation leases now have separate idempotent counters; unregistering the
last lease clears only the matching borrowed adapter. The regression reproduces
the earlier defect independently of the registry migration.

## Native test ownership and shared headers

The C helpers and platform assembly that inspect private JIT layouts live
under `native/ffi/testing` without a second package declaration. Their object
files remain separate archive members. Production linking must leave their
unreferenced objects out; the local release symbol check verifies this rather
than assuming it. Their MSVC guest bridges remain a separate generated object,
so production bridge references do not pull test targets into an application.
The MoonBit facade keeps its original package and imports.

C code that crosses a package boundary includes the owner's header. Examples
include quota reservations, fallible allocations, the callable registry view
and Windows descriptor operations. The VMContext and trap activation layouts
stay inside the FFI package. Header dependency tracking is covered by
[issue #595](https://github.com/Milky2018/wasmoon/issues/595).

## Validation scope

The original migration runs passed on macOS ARM64, Linux AMD64, Linux
ASan/UBSan and Windows AMD64 with both Clang and MSVC.

| Accepted change | Historical CI | Measurements and limitations |
| --- | --- | --- |
| Initial allocation policy and exception registry | [#541, d581acd5](https://github.com/Milky2018/wasmoon/actions/runs/39189010862) | [Exception timings](https://github.com/Milky2018/wasmoon/blob/35b1d7930daa268d17d7438604fdde44829f2e37/docs/evidence/exception-performance-2026-10-16/README.md) retain overhead for snapshots and rethrows. |
| Collection, continuation lifecycle and private layouts | [#542, c6c92283](https://github.com/Milky2018/wasmoon/actions/runs/39200929903) | [Collection](https://github.com/Milky2018/wasmoon/blob/35b1d7930daa268d17d7438604fdde44829f2e37/docs/evidence/gc-coordination-2026-10-19/README.md) and [continuation](https://github.com/Milky2018/wasmoon/blob/35b1d7930daa268d17d7438604fdde44829f2e37/docs/evidence/continuation-lifecycle-2026-10-19/README.md) timings describe specific local workloads. |
| Builtin routing and x64 overflow results | [#543, 80e0994b](https://github.com/Milky2018/wasmoon/actions/runs/39207442031) | The [x64 probe](https://github.com/Milky2018/wasmoon/blob/b27debaf5907d5cdafa5a25c2b79809ea642a9af/docs/evidence/builtin-routing-2026-10-19/README.md) ran under Rosetta. Windows coverage comes from the two CI jobs. |

Those results apply only to the listed revisions. For changes to allocation
or collection, run the shared fixtures in `modules/wasmoon/sanitizer_testsuite`
and `moonx scripts/run_sanitizers.mbtx`. They cover allocation failures,
reentry, parked roots, cancellation and rollback. Exercise the Core GC suite
on both engines and repeat the allowance tests with
`WASMOON_EXPERIMENT_STABLE_HEAP=1`. The sanitizer runner instruments native
stubs and generated application C. JIT machine code and MoonBit runtime
objects are excluded. Leak detection requires Linux. Changes to callback
signatures also need fresh Windows Clang and MSVC runs.
