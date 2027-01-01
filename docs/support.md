# Current documentation and evidence

## Source and release

The [README](../modules/wasmoon/README.mbt.md) and guides follow the checkout.
The first two rows compare [2f44d28c](https://github.com/Milky2018/wasmoon/commit/2f44d28caa1a41ce5abc025027fcd743ebf6ccdd)
with the Mooncakes archives inspected on 2026-12-15. Both reported runtime
version `0.23.0`.

| Source | Compilation and tools | Cwasm format | JIT ABI | Codegen base |
| --- | --- | --- | --- | --- |
| Mooncakes `Milky2018/wasmoon_jit@0.23.0` | Compiler and codec in `wasmoon_jit` | 14 | 8 | `direct-vcode-83` |
| Checkout at 2f44d28c | Separate `wasmoon_compiler` and `objdump` modules | 14 | 9 | `direct-vcode-85` |
| Wasmoon 0.24.0 | Separate `wasmoon_compiler` and `objdump` modules | 14 | 9 | `direct-vcode-88` |
| Wasmoon 0.25.0 | [Nova and tiered execution](nova.md) available alongside the optimizing JIT | 15 | 10 | `direct-vcode-92` |
| Wasmoon 0.26.0 | [Tiered execution by default](cli.md), with `--engine eager` replacing `--engine jit` | 16 | 10 | `direct-vcode-95` |
| Wasmoon 0.27.0 | [Tiered WAST tests](cli.md) and `--formbt` support for tiered execution | 16 | 10 | `direct-vcode-100` |
| Wasmoon 0.27.1 | Natural alignment for scalar and SIMD memory instructions in WAT | 16 | 10 | `direct-vcode-103` |

The [format](../modules/wasmoon_compiler/artifact/types.mbt) determines
the [cache namespace](../modules/wasmoon_jit/artifact_cache.mbt).
The [ABI and code generator](../modules/wasmoon_compiler/artifact_producer.mbt)
also changed. Recompile from original Wasm across this boundary. Never edit
the manifest to force reuse. Follow the [native code trust contract](../modules/wasmoon_jit/README.mbt.md#persisted-artifacts).

### Upgrading from 0.26.0

- `wasmoon test` now defaults to `tiered`. Pass `--engine eager` to keep the
  previous behavior. For Core `run` and `test`, replace `--no-jit` with
  `--engine interp`.
- The WAST batch runner now tests all four engines. To keep the previous
  selection, pass `--engine interp --engine eager`.
- Update imports from `Milky2018/wasm_core/wat/parser` to `Milky2018/wasm_core/wat`
  and from `Milky2018/wasmoon_jit/artifact` to `Milky2018/wasmoon_compiler/artifact`.
  The runtime capability helpers, including `runtime_capabilities()` and
  `runtime_version()`, have been removed.
- The code generator revision changed. Expect a cold cache on the first run
  even though the artifact format and JIT ABI are unchanged.

### Verifying an installation

For main, clone the entire [workspace](../moon.work) and run `./install.sh`
from its root. Installing a single package by Git URL can require workspace
dependencies that have yet to reach the registry. To verify the published
packages, run these commands outside the checkout on a native host.

```sh
moon view Milky2018/wasmoon@0.27.1
moon view Milky2018/wasmoon_jit@0.27.1
moon install Milky2018/wasmoon/cmd/wasmoon@0.27.1 --bin .
moon install Milky2018/wasmoon/cmd/wasmoon-tools@0.27.1 --bin .
echo '(module (func (export "add") (param i32 i32) (result i32) local.get 0 local.get 1 i32.add))' > add.wat
./wasmoon-tools validate add.wat
./wasmoon run add.wat --invoke add --arg 5 --arg 3
./wasmoon run add.wat --invoke add --arg 5 --arg 3 --engine interp
./wasmoon run --engine nova add.wat --invoke add --arg 5 --arg 3
./wasmoon run --engine eager add.wat --invoke add --arg 5 --arg 3
```

All four commands should return `8`. In the 0.23.0 comparison above, the JIT and interpreter returned
`8` on macOS AArch64 with the published CLIs and the checkout build.
In a separate Mooncakes consumer the four numeric
README tests and the async import example also passed on native. These
checks used `moon 0.1.20261207` and `moonc v1.0.0-rc2+ca74ebe6d`.
They do not establish platform-wide release acceptance.

## Where to update a claim

| Current documentation | Owning sources and checks |
| --- | --- |
| [Module READMEs](../modules/README.md), [architecture](architecture.md), [compiler terminology](../CONTEXT.md) | `moon.work`, module manifests, package imports and generated `pkg.generated.mbti` interfaces |
| [CLI](cli.md), [feature policy](feature-control.md) | Subcommand help, [CLI tests](../scripts/cli_behavior_test.mbtx) and [validator](../modules/wasm_core/validator) |
| [Core embedding](core-embedding.md), [import checks](core-embedding.md#strict-import-diagnostics), [controlled calls](core-embedding.md#controlled-calls-and-cancellation), [budgets](resource-budgets.md) | [Store and Linker](../modules/wasmoon/runtime/pkg.generated.mbti), [executor](../modules/wasmoon/executor/pkg.generated.mbti), [native calls](../modules/wasmoon/jit/execution/pkg.generated.mbti), [portable example](portable-interpreter.md) |
| [Compilation](core-embedding.md#compile-progress-and-artifact-caching), [ABI](jit-abi.md), [traps](core-embedding.md#native-guest-trap-frames), [metrics](compile-metrics.md) | [Compiler](../modules/wasmoon_compiler/pkg.generated.mbti), [codec](../modules/wasmoon_compiler/artifact/README.mbt.md), [loader](../modules/wasmoon_jit/artifact/loader/loader.mbt) and [cache tests](../scripts/run_jit_cache.mbtx) |
| [Preview 1](wasip1-support.md), [rights](wasip1-rights.md), [Windows](windows.md) | [WASI host](../modules/wasmoon/wasi), [descriptor adapter](../modules/wasmoon/host_io) and platform probes |
| [Components](component-model-plan.md), [limitations](component/unsupported-matrix.md), [validation scope](component-security.md) | [Facade](../modules/wasmoon/component/pkg.generated.mbti), [WIT pins](../modules/wasmoon/wasi_component/wit/README.md), [HTTP](../modules/wasmoon/wasi_http/README.md) and [reactor](../modules/wasmoon/async_native/README.mbt.md) |

## Test evidence

The [CI configuration](../.github/workflows/check.yml) describes intended
coverage. Cite a run and revision for a pass. Native jobs target Linux AMD64,
macOS AArch64 and Windows AMD64 (Clang and MSVC). The wasm job uses
`moonrun` for Core interpretation. Native Component Async and WASI 0.3
are implemented on the three native platforms. Host grants, OS privileges
and the exercised cases limit what a green run establishes.

- [Core spec](../tests/upstream/core-spec/UPSTREAM.md) runs checked-in WAST.
  The recursive runner accepts files with zero failures, even with no
  assertions. Report skipped checks separately. [Local regressions](../tests/core/README.md)
  and [component examples](../examples/component-model/README.md) are separate.
- [Wasmtime misc](../tests/upstream/wasmtime/misc/README.md) retains 49.0.1
  inputs byte-for-byte. Wasmoon supplies a compatibility harness. Report
  `script_only` separately and identify high-memory deferrals in local runs.
- [Preview 1](../tests/wasi-p1/README.md) uses MoonBit ports in every
  profile, including `upstream`. CI uses `capabilities`. Report the fuel
  exclusion and [platform guards](wasip1-support.md#platform-specific-fixture-coverage).
- The [retired Preview 3 audit](https://github.com/Milky2018/wasmoon/blob/39f2e858a3917fd88065f18f71ea8004866d70ad/docs/wasi03-acceptance.md)
  records 53 passes and two HTTP failures per engine on unchanged guests at
  runtime `ff98fb9b`, including both Windows builds. The later
  [macOS HTTP profile](https://github.com/Milky2018/wasmoon/blob/39f2e858a3917fd88065f18f71ea8004866d70ad/docs/evidence/http-contract-2026-09-30/README.md)
  passed 110 executions with two patched guests. Current WIT checks, reactor
  tests and package tests do not rerun that external suite.

## Review with the change

1. Update the owning guide and its entry points in the same PR as an API,
   default, platform, ABI or profile change. Compare generated interfaces
   and CLI help. Keep the root README symlink intact.
2. Run [README tests](../modules/README.md#tested-readmes), follow changed
   links and execute examples on their stated targets. Record the revision,
   toolchain, engine, OS, profile, modifications and exclusions with results.
3. Before release, run `moonx scripts/test_packaged_install.mbtx` from the
   repository root. It tests extracted local archives. After publication,
   repeat the isolated registry check above with the exact released versions.
4. Keep [release notes](releases/0.18.0.md) and [archived measurements](https://github.com/Milky2018/wasmoon/tree/39f2e858a3917fd88065f18f71ea8004866d70ad/docs/evidence)
   tied to their original inputs. Link superseding runs in the issue or PR.
   Keep one-off performance reports outside the repository.
