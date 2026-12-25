name = "Milky2018/wasmoon"

version = "0.27.0"

import {
  "Milky2018/wasmoon_compiler@0.27.0",
  "Milky2018/wasm_core@0.27.0",
  "Milky2018/wasm_component@0.27.0",
  "Milky2018/wasmoon_jit@0.27.0",
  "marianoguerra/uri@0.1.3",
}

readme = "README.mbt.md"

repository = "https://github.com/Milky2018/wasmoon.git"

license = "Apache-2.0"

keywords = [ "wasm", "webassembly", "runtime", "interpreter", "jit" ]

description = "Universal WebAssembly runtime with portable interpreter and native JIT, WASI, and Component Model support"

preferred_target = "native"

supported_targets = "native+wasm"
