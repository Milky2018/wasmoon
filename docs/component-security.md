# Component Runtime Security Validation

Wasmoon's Component Model implementation is not a security boundary and has
not completed an independent security audit. Do not use it to execute
untrusted components in production. The checks below reduce regression risk;
they are not a certification or a sandbox guarantee.

## Threat model

The hardening lanes treat component bytes, component text, WIT-shaped
arguments, canonical ABI memory, resource handles, async events, and serialized
host state as untrusted. They check that malformed input returns structured
errors instead of aborting, timing out, or terminating by signal. They also
check that repeated resource operations release logical MoonBit state, because
native leak sanitizers cannot detect entries retained in a reachable `Map`.

The current lanes do not prove memory safety, termination, side-channel
resistance, host capability confinement, or conformance for every Component
Model proposal. The stable 0.2, current 0.3 async, and future-gated conformance
suites remain separate evidence.

## Continuous integration

Type limits are exercised by `validation_limits_wbtest.mbt` in
`wasm_component/text`: a parsed component at depth 100 or effective size 100000
is accepted, and the next value is rejected. Logical resource release is
exercised by `runtime_cleanup_wbtest.mbt`: repeated stream/future operations
return tables to baseline, cancellation/destructor callbacks run, and failed
instantiation rolls registration back. These tests run in the native suite.

The Linux AMD64 and macOS ARM64 jobs each run the stable 0.2, current 0.3
async, and future-gated suites through both JIT and interpreter execution, in
one platform job rather than separate Component Model jobs.

A separate Linux ASan/UBSan job runs `scripts/run_sanitizers.mbtx`. Its selected
test closure includes `wasmoon_jit/native_handles_test.mbt`, covering retained
owners, replacement, clearing, parked frames and teardown. The deleted JIT
context-name blacklist did not establish those lifetime properties. Public
ownership API changes still require review; behavioral tests and sanitizer
results are evidence for the cases they execute, not a general lifetime proof.

The component runtime whitebox cleanup suite runs under the ordinary native
test command; it is not itself part of that selected sanitizer closure.
Logical table release and native memory diagnostics remain distinct evidence.

## HTTP host adapter boundary

`wasmoon/wasi_http`, like `wasmoon/wasi_component`, is a Wasmoon-owned low-level
host adapter. Its embedding API accepts the implementation linker, resource
tables and asynchronous host callbacks so middleware shares resource identities
with the runtime. The portable `wasm_component` modules and the stable
`wasmoon/component` facade keep those implementation types private.
