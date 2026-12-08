///|
fn wast_string(expr : SExpr) -> String raise ComponentTextError {
  guard expr is Str(_, _) else { raise ParseError("expected string literal") }
  parse_name_text(expr, "WAST string")
}

///|
fn wast_value(expr : SExpr) -> Json raise ComponentTextError {
  guard expr is List([Atom(op), .. args]) else {
    raise ParseError("expected component value")
  }
  match (op, args) {
    ("list.const" | "tuple.const", items) =>
      {
        "type": if op == "list.const" {
          "list"
        } else {
          "tuple"
        },
        "items": items.to_owned().map(wast_value),
      }
    ("record.const", fields) => {
      let items = []
      for field in fields {
        guard field is List([Atom("field"), name, .. body]) &&
          wast_value(List(body.to_owned())) is Object(value) else {
          raise ParseError("expected record field and value")
        }
        value["label"] = Json(wast_string(name))
        items.push(Json::object(value))
      }
      { "type": "record", "items": items }
    }
    ("flags.const", names) =>
      { "type": "flags", "labels": names.to_owned().map(wast_string) }
    ("variant.const", [name, .. payload]) if payload.length() <= 1 =>
      {
        "type": "variant",
        "value": wast_string(name),
        "items": payload.to_owned().map(wast_value),
      }
    ("option.none", []) => { "type": "option", "value": "none", "items": [] }
    ("option.some", [v]) =>
      { "type": "option", "value": "some", "items": [wast_value(v)] }
    ("result.ok" | "result.err", payload) if payload.length() <= 1 =>
      {
        "type": "result",
        "value": if op == "result.ok" {
          "ok"
        } else {
          "err"
        },
        "items": payload.to_owned().map(wast_value),
      }
    ("enum.const" | "str.const" | "char.const", [v]) =>
      {
        "type": op.strip_suffix(".const").unwrap().to_owned(),
        "value": wast_string(v),
      }
    ("bool.const", [Atom("true" | "false" as v)]) =>
      { "type": "bool", "value": v }
    ("f32.const", [Atom(v)]) => {
      let n = @wat.parse_float32(v) catch {
        e => raise ParseError(e.to_string())
      }
      { "type": "f32", "bits": n.reinterpret_as_uint().to_string() }
    }
    ("f64.const", [Atom(v)]) => {
      let n = @wat.parse_float64(v) catch {
        e => raise ParseError(e.to_string())
      }
      { "type": "f64", "bits": n.reinterpret_as_uint64().to_string() }
    }
    (
      "s8.const"
      | "u8.const"
      | "s16.const"
      | "u16.const"
      | "s32.const"
      | "u32.const"
      | "s64.const"
      | "u64.const",
      [Atom(v)],
    ) => {
      let width = match op {
        "u8.const" | "s8.const" => 8
        "u16.const" | "s16.const" => 16
        "u32.const" | "s32.const" => 32
        _ => 64
      }
      let signed = op.has_prefix("s")
      let bits = @wat.parse_integer_bits(v, width~, signed~) catch {
        e => raise ParseError(e.to_string())
      }
      let raw = if signed {
        (bits << (64 - width) >> (64 - width)).to_string()
      } else {
        bits.reinterpret_as_uint64().to_string()
      }
      { "type": op.strip_suffix(".const").unwrap().to_owned(), "value": raw }
    }
    _ => raise ParseError("invalid or unsupported component value: " + op)
  }
}
