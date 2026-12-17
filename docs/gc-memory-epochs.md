# Logical memory and physical address epochs

The compiler must preserve two independent facts about a managed object:

- A logical read depends on the values written to its alias region.
- A physical projection depends on the current address epoch as well as the
  metadata used to admit its layout.

Collection can change the second fact while preserving the first. Reentry,
heap replacement and unknown calls can change both. Neither logical value
numbering nor a successful runtime type check extends a borrowed pointer's
lifetime.

## Contract and pipeline

Dialect-validated `ExtensionEffects.invalidates_addresses` ends the address
epoch independently of `write`. An extension with `pointer_region` produces a
physical address and depends on that epoch. Ordinary raw loads depend on it
too. Missing extension contracts retain unknown memory effects; unknown writes
invalidate all logical regions and the address epoch.

Wasm allocation retains its allocation, trap and collection effects in default
compilation, while `-O formbt` (`expand_checked_leaves`) allows eliminating
zero-use non-escaping `StructNew`/`StructNewDefault` allocations in
MoonBit-generated code; in both modes allocation does
not claim to write existing logical fields. Bulk array updates retain element
writes and address invalidation. Full polls and calls retain conservative
logical writes, reentry, suspension and address invalidation. Reference identity
comparison and the two representation-preserving external-reference conversions
have the same pure contract as their native comparison/forwarding implementation.

The ordinary dominator-scoped GVN carries an address version alongside alias
versions. CFG joins and loop backedges meet these versions independently.
Address invalidation is tracked after the memory precision budget expires.
Store forwarding records the post-store address version, including unknown
writes. LICM checks both alias writes and address invalidation before moving a
physical read or projection.

The existing logical optimization runs before checked GC-memory expansion.
Consequently, an already-read scalar or stable reference can be reused across
allocation. A later access that still needs memory obtains a new checked
projection. The subsequent physical optimizer cannot merge projections across
an address epoch. The independent GC borrow verifier continues to reject stale
addresses, escapes, unsupported pointer operations and invalid control tokens.

## Validation and limits

Tests distinguish reuse of logical values from forbidden reuse of physical
addresses, including conditional collecting backedges, exhausted analysis
budgets, raw load CSE, store forwarding and LICM. Default Wasm-specific controls retain
allocations, alias-write invalidation, full polls and the independent borrow
proof. A public interpreter/JIT comparison exercises allocation pressure followed
by aliased mutation.

This contract does not add interprocedural call summaries, speculative layout
admission, broader inlining, a new GC, region budgeting or final-register stack
maps. Those decisions need separate workload evidence. In particular, removing
one redundant logical read does not establish a whole-program speedup. Codegen
revision 32 prevents reuse of artifacts produced by the previous optimizer.
