# WASI component host WIT snapshots

This directory contains the exact WIT inputs used to generate the host contract
tables in `wit_contracts_generated.mbt`.

- `preview2` is copied from the official WebAssembly/WASI `v0.2.11` tag at
  commit `ed73919426173babd88ae145e31deca3d484bbd0`. `host.wit` is the local
  aggregation world; every file below `deps` is unmodified upstream text.
- `preview3` is copied from the official WebAssembly/WASI `v0.3.0` tag at
  commit `3ee2a590c766594ae44a54730fc74fc27da5c609`. Every `.wit` file below
  `deps` is unmodified upstream text.

The Moon development build runs:

```text
moonx wasi_component/tools/generate_contracts.mbtx wasi \
  wasi_component/wit \
  wasi_component/wit_contracts_generated.mbt
```

The generator reads the normalized `*.contracts.json` snapshots and records a digest of each WIT source tree. Review the WIT sources and normalized contracts together when updating a snapshot.

To verify a clean checkout without modifying generated source:

```text
moonx modules/wasmoon/wasi_component/tools/generate_contracts.mbtx wasi \
  modules/wasmoon/wasi_component/wit \
  modules/wasmoon/wasi_component/wit_contracts_generated.mbt \
  --check
```
