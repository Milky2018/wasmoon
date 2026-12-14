///|
/// Keep guest-supplied names and code in a JSON data block. Escape the HTML
/// tokenizer's tag opener even inside strings and render only as text nodes.
fn Report::html_report(self : Report, heading : String) -> String {
  let functions = self.functions.map(f => {
    let sites : Array[Json] = []
    if f.native is Some(native) && self.wants("asm") {
      for site in native.object.sources() {
        if site.source.byte_offset is Some(offset) {
          sites.push([site.offset, site.length, offset])
        }
      }
    }
    let item : Json = {
      "index": f.index,
      "name": f.name,
      "signature": f.signature,
      "wasm": f.wasm_size,
      "native": f.code_size,
      "stages": @json.to_json(f.stages),
      "sites": @json.to_json(sites),
      "error": @json.to_json(f.error),
    }
    item
  })
  let data : Json = {
    "module": self.path,
    "heading": heading,
    "errors": @json.to_json(self.errors),
    "notice": @json.to_json(self.notice),
    "functions": @json.to_json(functions),
    "stages": @json.to_json(
      self.stages.filter(stage => stage.0 != "asm" || self.notice is None),
    ),
  }
  let payload = data.stringify().replace_all(old="<", new="\\u003c")
  page +
  "\n<script type=\"application/json\" id=\"report\">" +
  payload +
  "</script>\n<script>\n" +
  explorer_script +
  "\n</script></body></html>\n"
}
