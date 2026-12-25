name = "Milky2018/milkir"

version = "0.27.0"

readme = "README.mbt.md"

repository = "https://github.com/Milky2018/wasmoon.git"

license = "Apache-2.0"

keywords = [ "compiler", "ir", "ssa", "optimization", "vcode", "codegen" ]

description = "Reusable Cranelift-like SSA compiler backend (IR, optimization, VCode, regalloc, and native code emission)"

import {
  "Milky2018/objdump@0.27.0",
  "Milky2018/regalloc@0.27.0",
  "Milky2018/x64_target@0.27.0",
  "Milky2018/aarch64_target@0.27.0",
}

preferred_target = "wasm-gc"

supported_targets = "all"
