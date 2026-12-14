///|
fn derive_wasm_output_path(file : String) -> String {
  if file.has_suffix(".wat") {
    let sb = StringBuilder()
    for index in 0..<(file.length() - 4) {
      sb.write_char(file.code_unit_at(index).unsafe_to_char())
    }
    sb.write_string(".wasm")
    sb.to_string()
  } else {
    file + ".wasm"
  }
}

///|
async fn cmd_wat2wasm(
  file : String,
  output_opt : String?,
  features : @validator.WasmFeatures?,
) -> Unit {
  let text = read_text_file(file)
  let output_path = if output_opt is Some(path) {
    path
  } else {
    derive_wasm_output_path(file)
  }

  let component = @text_parser.is_component_wat(text) catch {
    error => {
      exit_error("reading WAT header: \{error}")
      panic()
    }
  }
  if component {
    if features is Some(_) {
      @logger.error("-W requires Core WAT")
      @env.exit(2)
    }
    let bytes = @text_parser.parse_component_wat(text) catch {
      e => {
        exit_error("parsing component WAT: \{e}")
        panic()
      }
    }
    write_bytes_file(output_path, bytes)
    println("Wrote \{bytes.length()} bytes to \{output_path}")
    return
  }

  // Parse WAT text
  let mod = @core_wat.parse(text) catch {
    e => {
      exit_error("parsing WAT: \{e}")
      panic()
    }
  }

  // Validate module
  @validator.validate_module_with_context(mod, features?) catch {
    e => {
      exit_error("module '\{file}': \{@options.validation_message(e)}")
      panic()
    }
  }

  // Encode module to binary format
  let bytes = @encoder.encode_bytes(mod)

  // Write to file
  write_bytes_file(output_path, bytes)
  println("Wrote \{bytes.length()} bytes to \{output_path}")
}
