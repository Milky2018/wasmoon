name = "Milky2018/objdump"

version = "0.27.0"

readme = "disasm/README.mbt.md"

repository = "https://github.com/Milky2018/wasmoon.git"

license = "Apache-2.0"

keywords = [ "disassembler", "objdump", "x64", "aarch64" ]

description = "Portable x64 and AArch64 machine code disassembler and command-line tool"

import {
  "Milky2018/x64_target@0.27.0",
  "Milky2018/aarch64_target@0.27.0",
}

preferred_target = "native"

supported_targets = "all"
