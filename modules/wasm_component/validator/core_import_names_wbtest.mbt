///|
test "core module type import identities retain punctuation and UTF-8" {
  validate_component(
    @component.parse_component(
      Bytes::from_array([
        0x00, 0x61, 0x73, 0x6d, 0x0d, 0x00, 0x01, 0x00, 0x03, 0x19, 0x01, 0x50, 0x03,
        0x01, 0x60, 0x00, 0x00, 0x00, 0x03, 0x61, 0x3a, 0x62, 0x01, 0x63, 0x00, 0x00,
        0x00, 0x01, 0x61, 0x03, 0x62, 0x3a, 0x63, 0x00, 0x00,
      ]),
    ),
  )
  validate_component(
    @component.parse_component(
      Bytes::from_array([
        0x00, 0x61, 0x73, 0x6d, 0x0d, 0x00, 0x01, 0x00, 0x03, 0x1d, 0x01, 0x50, 0x03,
        0x01, 0x60, 0x00, 0x00, 0x00, 0x03, 0xe7, 0x94, 0xb2, 0x03, 0x6f, 0x6e, 0x65,
        0x00, 0x00, 0x00, 0x03, 0xe4, 0xb9, 0x99, 0x03, 0x6f, 0x6e, 0x65, 0x00, 0x00,
      ]),
    ),
  )
}

///|
test "core module type names reject malformed UTF-8" {
  let rejected = try {
    validate_component(
      @component.parse_component(
        Bytes::from_array([
          0x00, 0x61, 0x73, 0x6d, 0x0d, 0x00, 0x01, 0x00, 0x03, 0x0e, 0x01, 0x50,
          0x02, 0x01, 0x60, 0x00, 0x00, 0x00, 0x01, 0xff, 0x01, 0x79, 0x00, 0x00,
        ]),
      ),
    )
    false
  } catch {
    SectionParseError(3, _) => true
    _ => false
  }
  assert_true(rejected)
}

///|
test "embedded core module validation drops Section-10 AST bodies while retaining header declarations" {
  // Minimal core module: (module (func (export "answer") (result i32) i32.const 42))
  let core_bytes = Bytes::from_array([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, // magic + v1
     0x01, 0x05, 0x01, 0x60, 0x00, 0x01, 0x7f, // type 0: () -> i32
     0x03, 0x02, 0x01, 0x00, // func 0 -> type 0
     0x07, 0x0a, 0x01, 0x06, 0x61, 0x6e, 0x73, 0x77, 0x65, 0x72, 0x00, 0x00, // export "answer"
     0x0a, 0x06, 0x01, 0x04, 0x00, 0x41, 0x2a, 0x0b, // code: i32.const 42; end
  ])
  let comp_buf : Array[Byte] = [
    0x00,
    0x61,
    0x73,
    0x6d,
    0x0d,
    0x00,
    0x01,
    0x00,
    0x01,
    core_bytes.length().to_byte(),
  ]
  for i in 0..<core_bytes.length() {
    comp_buf.push(core_bytes[i])
  }
  let component = @component.parse_component(Bytes::from_array(comp_buf))
  let scope = ComponentScope::root(ComponentValidationConfig::default())
  ignore(validate_component_with_scope(component, scope))
  let accepted = scope.validated_core_by_bytes.get(core_bytes).unwrap()
  let nested = scope.nested_scope()
  ignore(validate_component_with_scope(component, nested))
  assert_true(
    physical_equal(
      accepted,
      nested.validated_core_by_bytes.get(core_bytes).unwrap(),
    ),
  )
  assert_eq(scope.core.modules.length(), 1)
  assert_eq(nested.core.modules.length(), 1)
  let header = scope.core.modules[0].definition.unwrap()
  inspect(header.funcs.length(), content="1")
  inspect(header.exports.length(), content="1")
  inspect(header.codes.length(), content="0")
}

///|
test "embedded core module preserves parse-before-validate and duplicate-import error precedence" {
  fn wrap_core_in_component(core_bytes : Bytes) -> @component.Component raise {
    let buf : Array[Byte] = [
      0x00, 0x61, 0x73, 0x6d, 0x0d, 0x00, 0x01, 0x00, 0x01,
    ]
    let mut size = core_bytes.length()
    while size >= 128 {
      buf.push(((size & 127) | 128).to_byte())
      size = size >> 7
    }
    buf.push(size.to_byte())
    for i in 0..<core_bytes.length() {
      buf.push(core_bytes[i])
    }
    @component.parse_component(Bytes::from_array(buf))
  }

  // 1. Duplicate import ("m":"f" twice) + malformed Section-10 opcode (0xFF)
  //    must surface `CoreModuleParseError`, matching `parse_module` precedence.
  let dup_import_and_malformed_code = Bytes::from_array([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, // magic + v1
     0x01, 0x04, 0x01, 0x60, 0x00, 0x00, // type 0: () -> ()
     0x02, 0x0d, 0x02, // import section: 2 imports
     0x01, 0x6d, 0x01, 0x66, 0x00, 0x00, // (import "m" "f" (func (type 0)))
     0x01, 0x6d, 0x01, 0x66, 0x00, 0x00, // duplicate (import "m" "f" (func (type 0)))
     0x03, 0x02, 0x01, 0x00, // 1 defined func -> type 0
     0x0a, 0x05, 0x01, 0x03, 0x00, 0xff, 0x0b, // malformed body: 0xFF; end
  ])
  let outcome1 = try {
    validate_component(wrap_core_in_component(dup_import_and_malformed_code))
    "ok"
  } catch {
    CoreModuleParseError(_) => "parse_error"
    CoreModuleError(msg) => "validate_error:\{msg}"
    other => "other:\{other}"
  }
  inspect(outcome1, content="parse_error")

  // 2. Duplicate import + invalid local function type index (99) with a
  //    well-formed Section-10 body must report duplicate import first.
  let dup_import_and_bad_decl = Bytes::from_array([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, // magic + v1
     0x01, 0x04, 0x01, 0x60, 0x00, 0x00, // type 0: () -> ()
     0x02, 0x0d, 0x02, // import section: 2 duplicate imports
     0x01, 0x6d, 0x01, 0x66, 0x00, 0x00, 0x01, 0x6d, 0x01, 0x66, 0x00, 0x00, 0x03,
    0x02, 0x01, 0x63, // func 0 -> invalid type 99
     0x0a, 0x04, 0x01, 0x02, 0x00, 0x0b, // valid empty body
  ])
  let outcome2 = try {
    validate_component(wrap_core_in_component(dup_import_and_bad_decl))
    "ok"
  } catch {
    CoreModuleError(msg) => msg
    other => "other:\{other}"
  }
  inspect(outcome2, content="duplicate import name `m:f`")
}
