# Component acceptance and rejection examples

These examples distinguish text conversion, validation and execution. They
cover selected cases, not every unsupported branch. From the checkout root,
save one input as `case.wat` and run the commands separately.

```sh
./wasmoon-tools wat2wasm case.wat -o case.wasm
# Only after successful conversion
./wasmoon component case.wasm --validate
```

## Text conversion

Checked at [2f44d28c](https://github.com/Milky2018/wasmoon/commit/2f44d28caa1a41ce5abc025027fcd743ebf6ccdd).
`wasm-tools parse` 1.254.0 gave the same five conversion outcomes.
`wasmtime compile` 49.0.1 also performs validation and rejected all five.

| Component text | Wasmoon conversion | Parser |
| --- | --- | --- |
| `(component (import "模块/函数" (func)))` | Accept UTF-8 bytes. Validation then rejects the external name with `InvalidKebabName`. | [Imports](../../modules/wasm_component/text/import_export.mbt) |
| `(component (type (func (result u32) (result u32))))` | Reject multiple result fields | [Types](../../modules/wasm_component/text/types.mbt) |
| `(component (type (future u32 u32)))` | Reject more than one future or stream payload | [Types](../../modules/wasm_component/text/types.mbt) |
| `(component (type (resource (rep i32) (foo 0))))` | Reject unknown resource option | [Types](../../modules/wasm_component/text/types.mbt) |
| `(component (import "a" (func) (value u32)))` | Reject multiple descriptors | [Imports](../../modules/wasm_component/text/import_export.mbt) |

## Other boundaries

These are source-level diagnostics. A malformed input may fail earlier.

| Boundary | Condition | Diagnostic |
| --- | --- | --- |
| [Validator](../../modules/wasm_component/validator/scope.mbt) | Unknown core sort in scope resolution | `UnsupportedCoreSort` |
| [Stream mapping](../../modules/wasmoon/component/runtime_impl/type_mapping.mbt) | An owned stream element does not resolve to a resource | `HostCallError` |
| [Canonical conversion](../../modules/wasmoon/component/runtime_impl/canon_convert.mbt) | Unsupported GC canonical ABI value type | `HostCallError` |
| [Test harness](../../modules/wasmoon/component_conformance/component_script_test.mbt) | Unknown JSON command such as `assert_magic_typo` | `COMP_TEST_UNSUPPORTED_COMMAND` |

For new cases record a minimal input, failure stage, versioned comparison,
decision and regression test. See [component architecture](../component-model-plan.md)
for the supported embedding surface.
