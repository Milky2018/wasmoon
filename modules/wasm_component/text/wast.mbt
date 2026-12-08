///|
fn wast_invoke(
  expr : SExpr,
  command : Map[String, Json],
) -> Unit raise ComponentTextError {
  guard expr is List([Atom("invoke"), .. args]) else {
    raise ParseError("expected invoke")
  }
  let field = match args {
    [Atom(id), ..] if id.has_prefix("$") => {
      command["instance"] = Json(id)
      1
    }
    _ => 0
  }
  guard field < args.length() else { raise ParseError("missing invoke field") }
  command["field"] = Json(wast_string(args[field]))
  command["args"] = Json(args[field + 1:].to_owned().map(wast_value))
}

///|
/// Convert a component WAST script into the command stream consumed by the component test runner.
pub fn component_wast_to_json(input : String) -> Json raise ComponentTextError {
  let reader = TextReader(input)
  let commands : Array[Json] = []
  reader.skip_ws_and_comments()
  while !reader.is_eof() {
    let expr = parse_sexpr(reader)
    guard expr is List([Atom(kind), .. args]) else {
      raise ParseError("expected WAST directive")
    }
    let cmd : Map[String, Json] = { "type": Json(kind) }
    match (kind, args) {
      ("component", [Atom("instance"), .. ids]) => {
        guard ids.length() <= 2 else {
          raise ParseError("too many component instance identifiers")
        }
        cmd["type"] = "component_instance"
        for index, id in ids {
          guard id is Atom(name) && name.has_prefix("$") else {
            raise ParseError("expected component instance identifier")
          }
          cmd[if index == 0 { "name" } else { "component" }] = Json(name)
        }
      }
      ("component", fields) => {
        let definition = fields is [Atom("definition"), ..]
        let body = if definition { fields[1:] } else { fields }
        if definition {
          cmd["type"] = "component_definition"
        }
        if body is [Atom(id), ..] && id.has_prefix("$") {
          cmd["name"] = Json(id)
        }
        wast_subject(body, cmd)
      }
      ("invoke", _) => wast_invoke(expr, cmd)
      ("assert_return", [action, .. expected]) => {
        wast_invoke(action, cmd)
        cmd["expected"] = Json(expected.to_owned().map(wast_value))
      }
      ("assert_trap", [List([Atom("invoke"), ..]) as action, msg]) => {
        wast_invoke(action, cmd)
        cmd["text"] = Json(wast_string(msg))
      }
      (
        "assert_invalid"
        | "assert_malformed"
        | "assert_unlinkable"
        | "assert_trap",
        [List([Atom("component"), .. fields]), msg],
      ) => {
        if kind == "assert_trap" {
          cmd["type"] = "assert_uninstantiable"
        }
        wast_subject(fields, cmd)
        cmd["text"] = Json(wast_string(msg))
      }
      ("register", [name]) => cmd["name"] = Json(wast_string(name))
      ("register", [name, Atom(id)]) if id.has_prefix("$") => {
        cmd["name"] = Json(wast_string(name))
        cmd["instance"] = Json(id)
      }
      _ =>
        raise ParseError(
          "invalid or unsupported component WAST directive: " + kind,
        )
    }
    commands.push(Json::object(cmd))
    reader.skip_ws_and_comments()
  }
  { "commands": commands }
}

///|
/// Extract the test subject without decoding it. Malformed binary and quoted
/// subjects must reach the assertion runner in their original representation.
fn wast_subject(
  fields : ArrayView[SExpr],
  cmd : Map[String, Json],
) -> Unit raise ComponentTextError {
  let body = if fields is [Atom(id), .. rest] && id.has_prefix("$") {
    rest
  } else {
    fields
  }
  match body {
    [Atom("quote" | "binary" as kind), .. parts] => {
      let bytes : Array[Byte] = []
      for part in parts {
        guard part is Str(data, _) else {
          raise ParseError("expected string segment in " + kind)
        }
        bytes.push_iter(data.iter())
        if kind == "quote" {
          bytes.push(b' ')
        }
      }
      cmd[kind] = Json(@base64.encode(Bytes::from_array(bytes)))
    }
    _ => cmd["wat"] = Json(sexpr_to_wat(List([Atom("component"), ..fields])))
  }
}
