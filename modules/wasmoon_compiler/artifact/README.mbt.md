# wasmoon_compiler/artifact

Target-portable ordinary data for Wasmoon Cwasm files and persistent JIT cache
entries.

Format 16 removes the optimization level byte from the manifest. Readers reject
older versions. Recompile existing Cwasm files from the original Wasm.

The format separates hot execution metadata (manifest, imports, interned
source-file/symbol/signature tables, per-function frames, compact relocations,
and GC/cancellation safepoints) from a cold diagnostic section (`SourceSite`s,
`TrapSite`s, optional `SafepointSite` source locations, and `UnwindDirective`s)
and a contiguous page-aligned code section. The first 12 bytes contain the
`cwas` magic, version, and hot metadata extent including the header. Mapped
cache hits (`decode_mapped`) read only the hot metadata region; cold
diagnostics remain in the mapped file and are decoded and bounds-verified
lazily per function on trap symbolization or full `artifact()` /
`code_objects()` inspection. The code section starts at the next target mapping
boundary after the cold diagnostic section and extends to EOF.
Each function starts at a 64-byte boundary. Gaps and space for the target
linker's remaining veneers are zero-filled. Padding between functions is
excluded from the executable code quota.

Local calls and tail calls within branch range use relative displacements.
Function order, body lengths and veneer reservations determine those
displacements and must be preserved together. Imports, runtime symbols,
address-dependent references and out-of-range branches retain symbolic
relocations. The file contains no process addresses.

Decoding and encoding belong to this package. Compatibility checks, target
code-object verification, symbol resolution, executable-memory allocation, and
installation belong to the native `Milky2018/wasmoon_jit` facade.

`decode` treats every input as untrusted. `DecodeLimits` bounds the file,
function and import counts, strings, signatures, code, relocations, metadata,
and safepoint roots before allocation. Malformed input, incompatible versions,
invalid UTF-8, unknown tags, truncation, and limit violations are reported as
structured `ArtifactDecodeError` values.

Successful decoding authorizes no execution. Even native metadata verification
cannot establish the provenance or sandbox safety of machine code. Follow
the [native cache trust requirements](../../wasmoon_jit/README.mbt.md#persisted-artifacts)
before installation.

The format retains optional original source-byte offsets and bounded native
source ranges. A range covers `[offset, offset + length)`. Gaps and zero-length
legacy point metadata establish no instruction extent. Source offsets are
independent of native instruction offsets. Invalid, overlapping or out-of-code
ranges are rejected during code-object verification before installation. Older
artifact versions are rejected.

Source sites store the physical offset flag in the low bit and the inline
depth in the upper seven bits. Up to 127 logical frames follow in outermost
to innermost order. Sites with zero or one frame retain their previous
encoding. Readers predating codegen revision `direct-vcode-82` reject sites
with multiple frames. The JIT cache checks the codegen revision before reuse.
