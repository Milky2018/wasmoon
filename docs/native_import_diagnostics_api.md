# Native Strict Import Diagnostics API

The [executor interface](../modules/wasmoon/executor/pkg.generated.mbti) provides two operations.

- `validate_imports_with_diagnostics(store, module, imports) -> ImportDiagnosticsResult raise RuntimeError`
- `instantiate_module_with_import_diagnostics(store, module, imports) -> InstantiateWithImportDiagnosticsResult`

## Diagnostic model

`ImportDiagnosticsResult` contains:

- `ok : Bool`
- `diagnostics : Array[ImportDiagnostic]`

`ImportDiagnostic` fields:

- `import_index`
- `module_name`
- `name`
- `kind` (`MissingImport`, `ImportKindMismatch`, `ImportTypeMismatch`)
- `expected`
- `actual`
- `message`

## Strict instantiate behavior

`instantiate_module_with_import_diagnostics` is non-throwing and returns:

- `Ok(instance)` when import checks and instantiation succeed.
- `ImportError(diagnostics)` when imports are missing/mismatched.
- `RuntimeFailure(runtime_error)` for Store mismatch, resource admission or module validation errors, as well as instantiation/start failures.

## Compatibility

Legacy `instantiate_module_with_imports(...)` is unchanged and keeps raising `RuntimeError`.
