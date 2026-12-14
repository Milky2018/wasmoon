///|
pub using @objdump {type Architecture, type InlineData}

///|
/// Decode emitted bytes at function-relative addresses.
pub fn UnlinkedCodeObject::disassemble(
  self : UnlinkedCodeObject,
) -> Array[(Int32, String)] raise {
  @objdump.disassemble(
    self.architecture,
    self.code,
    inline_data=self.inline_data,
  )
}

///|
/// Render assembly with the same offsets and data boundaries as disassemble.
pub fn UnlinkedCodeObject::format_assembly(
  self : UnlinkedCodeObject,
) -> String raise {
  @objdump.dump(self.architecture, self.code, inline_data=self.inline_data)
}
