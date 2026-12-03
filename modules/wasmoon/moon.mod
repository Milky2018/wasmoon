name = "Milky2018/wasmoon"

version = "0.20.0"

import {
  "Milky2018/wasmoon_runtime@0.20.0",
  "moonbitlang/x@0.5.9",
  "Milky2018/wasm_core@0.20.0",
  "Milky2018/wasm_component@0.20.0",
  "Milky2018/wasm_milkir@0.20.0",
  "Milky2018/milkir@0.20.0",
  "Milky2018/vcode@0.20.0",
  "Milky2018/vcode_regalloc@0.20.0",
  "Milky2018/x64_target@0.20.0",
  "Milky2018/aarch64_target@0.20.0",
  "Milky2018/wasmoon_jit@0.20.0",
  "marianoguerra/uri@0.1.3",
}

readme = "README.mbt.md"

repository = "https://github.com/Milky2018/wasmoon.git"

license = "Apache-2.0"

keywords = [ "wasm", "webassembly", "runtime", "jit" ]

description = "WebAssembly runtime with native JIT, interpreter, WASI and Component Model support"

preferred_target = "native"

supported_targets = "native"
