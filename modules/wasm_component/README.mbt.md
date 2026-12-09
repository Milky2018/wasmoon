# wasm_component

Portable syntax, binary decoding, canonical ABI modeling, validation, and text
tooling for the WebAssembly Component Model.

The module is independent of Wasmoon runtime objects, JIT execution, WASI, and
native host bindings. Product runtimes consume its validated component model
through their own adapters.

`Milky2018/wasmoon/component` is the Wasmoon runtime facade, and
`Milky2018/wasmoon/wit_binding` adapts a resolved portable WIT world to a live
Wasmoon component instance.

## Packages

- `Milky2018/wasm_component`: component types, binary decoding and encoding,
  and canonical ABI helpers.
- `Milky2018/wasm_component/model`: wire format constants, section AST, and
  binary parser.
- `Milky2018/wasm_component/encoder`: binary encoders for Component Model types,
  canonical ABI definitions, core module types, and sections.
- `Milky2018/wasm_component/validator`: component validation and immutable
  validation evidence.
- `Milky2018/wasm_component/text`: Component Model text parsing and encoding.
- `Milky2018/wasm_component/wit`: WIT parsing, resolution, formatting, and
  Component Model encoding and decoding.

## Decoding an embedded WIT package

Use `wit.decode_wit_package_from_component_strict(bytes)` when a consumer needs
a complete package, for example to compare interface contracts. The result has
the same declarations as the display decoder for accepted inputs. A
`WitError::DecodeError` means the input cannot supply an authoritative snapshot.

The supported binary contains one self-contained package. Each top-level
component type is followed by a single plain export referencing that wrapper
at the next even type index, starting at zero. Each wrapper exports an instance
type for an interface or a component type for a world under its qualified name.
The short export names must be unique and the qualified names must agree on the
package and optional full SemVer version.

The decoder validates component references, resolves the recovered WIT without
external packages, and checks that its encoder reconstructs every wrapper's
type declarations, aliases, attributes, and import/export signatures. This
admits local `use` declarations and resource methods. Each world import or
export must carry the full signature of its named interface, including its
functions and resource methods. Even valid components can fall outside this
subset, including those with custom sections, external dependencies, or a
different arrangement of types inside a wrapper. The
best-effort `wit.decode_wit_package_from_component(bytes)` remains available for
displaying partial WIT.
