# WebAssembly Core Spec Tests (Upstream)

Source: https://github.com/WebAssembly/spec
Path: test/
License: Apache-2.0

Notes:
- This directory vendors the upstream WebAssembly core test suite for Wasmoon
  parser, validator, interpreter, and JIT conformance testing.
- The upstream repository root `LICENSE` delegates per-directory licensing; the
  upstream `test/` directory is licensed under Apache-2.0.
- The Apache-2.0 license text is copied to `tests/upstream/core-spec/LICENSE`.
- When refreshing SIMD tests, copy the upstream `simd/*.wast` files and omit
  `simd/meta/`. Wasmoon runs the checked-in WAST files directly.
