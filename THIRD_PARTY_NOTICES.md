# Third-Party Notices

Wasmoon itself is licensed under Apache-2.0. Some directories contain vendored
test suites, benchmark workloads, or generated diagnostic artifacts from other
projects. Their original licenses are preserved below.

## WebAssembly Core Spec Tests

- Path: `tests/upstream/core-spec/`
- Source: https://github.com/WebAssembly/spec
- Upstream path: `test/`
- License: Apache-2.0
- Local license file: `tests/upstream/core-spec/LICENSE`

## WebAssembly Component Model Tests

- Path: `tests/upstream/component-model/`
- Source: https://github.com/WebAssembly/component-model
- Upstream commit: `e1fdcd10003c2570c77cbd9f6dbcb9db629ecb6a`
- Upstream path: `test/`
- License: Apache-2.0
- Local license files: `tests/upstream/component-model/LICENSE`,
  `tests/upstream/component-model/LICENSE-APACHE`

## Wasmtime Component Tests

- Path: `tests/upstream/wasmtime/misc/upstream/tests/misc_testsuite/component-model/`
- Source: https://github.com/bytecodealliance/wasmtime
- License: Apache-2.0 WITH LLVM-exception
- Local license file:
  `tests/upstream/wasmtime/misc/upstream/LICENSE`

## Libsodium WebAssembly Benchmarks

- Path: `examples/algorithms/`
- Source: https://github.com/jedisct1/webassembly-benchmarks
- Upstream commit: `7e86d68e99e60130899fbe3b3ab6e9dce9187a7c`
- License: ISC
- Local license file: `examples/algorithms/LICENSE`

## Wasmtime Explorer Artifact

- Path:
  `docs/perf/baselines/darwin-arm64/2026-02-09-main-e45fec3/wasmtime_aead.explore.html`
- Source: https://github.com/bytecodealliance/wasmtime
- License: Apache-2.0 WITH LLVM-exception
- Local license file:
  `docs/perf/baselines/darwin-arm64/2026-02-09-main-e45fec3/LICENSE-Apache-2.0_WITH_LLVM-exception`

## Wasmtime WASIp1 Guest Programs

- Path: `tests/upstream/wasmtime/wasi-p1/upstream/`
- Source: https://github.com/bytecodealliance/wasmtime
- Upstream commit: `46c23a87dac1465986a8ad53ba6a7ae49372857b`
- License: Apache-2.0 WITH LLVM-exception
- Local license file: `tests/upstream/wasmtime/wasi-p1/upstream/LICENSE`
- Guest sources and host reference files are preserved unchanged; hashes are
  recorded in `tests/upstream/wasmtime/wasi-p1/SNAPSHOT.json`.

The checked-in WASIp1 binaries include the Rust 1.97.0 standard library
([notices](tests/upstream/wasmtime/wasi-p1/licenses/rust-library.html)),
libc 0.2.185 ([MIT license](tests/upstream/wasmtime/wasi-p1/licenses/libc-MIT))
and [wasip1 1.0.0](https://crates.io/crates/wasip1/1.0.0) (Apache-2.0 with
LLVM exception, Apache-2.0, or MIT).

## Wasmtime Miscellaneous Regression Tests

- Path: `tests/upstream/wasmtime/misc/upstream/`
- Source: https://github.com/bytecodealliance/wasmtime
- Upstream commit: `668016926adfd1b8a79dbce894f1e203d8892599`
- Upstream path: `tests/misc_testsuite/` and the host references in the snapshot
- License: Apache-2.0 WITH LLVM-exception
- Local license file: `tests/upstream/wasmtime/misc/upstream/LICENSE`
- Complete original inventory and hashes: `tests/upstream/wasmtime/misc/SNAPSHOT.json`

## MoonBit Dependencies

The repository does not vendor `.mooncakes/` in git. Declared package
dependencies are:

- `moonbitlang/x` - Apache-2.0
- `marianoguerra/uri` - Apache-2.0; derived from MIT-licensed `fluent-uri`.
  The dependency includes its upstream notice in `THIRD-PARTY-NOTICES.md`.

## WASI HTTP and Preview 3 WIT

- Path: `modules/wasmoon/wasi_http/wit/deps/`
- Source: https://github.com/WebAssembly/WASI
- Upstream tag: `v0.3.0`
- Upstream commit: `3ee2a590c766594ae44a54730fc74fc27da5c609`
- License notice: W3C Community Contributor License Agreement
- Local notice: `modules/wasmoon/wasi_http/wit/LICENSE.md`
- The WIT files are preserved unchanged. `host.wit` is a local aggregation world.
