///|
async test "HTTP framing rejects ambiguous lengths and invalid trailers" {
  for
    wire in [
      b"Content-Length: 1\r\nContent-Length: 2\r\n\r\n", b"Content-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n",
      b"Content-Length: -1\r\n\r\n", b"Transfer-Encoding: gzip, chunked\r\n\r\n",
      b"Content-Length: 9223372036854775808\r\n\r\n",
    ] {
    let reader = @io.MemoryReader(async fn(writer) { writer.write(wire) })
    defer reader.close()
    let input = HttpInput::{
      reader,
      buffer: b"",
      offset: 0,
      timeout: None,
      body_deadline: None,
    }
    let headers = input.fields()
    try message_framing(headers, response=false, no_body=false) catch {
      _ => ()
    } noraise {
      _ => fail("accepted ambiguous framing")
    }
  }
  for wire in [b"1\r\na\r\n0\r\nContent-Length: 1\r\n\r\n", b"2\r\na", b"z\r\n"] {
    let reader = @io.MemoryReader(async fn(writer) { writer.write(wire) })
    defer reader.close()
    let input = HttpInput::{
      reader,
      buffer: b"",
      offset: 0,
      timeout: None,
      body_deadline: None,
    }
    try input.body(Chunked, fn(_) {  }) catch {
      _ => ()
    } noraise {
      _ => fail("accepted malformed body")
    }
  }
}

///|
async test "HTTP framing accepts duplicate equal lengths and close-delimited responses" {
  let reader = @io.MemoryReader(async fn(writer) {
    writer.write(b"Content-Length: 3, 3\r\n\r\nabc")
  })
  defer reader.close()
  let input = HttpInput::{
    reader,
    buffer: b"",
    offset: 0,
    timeout: None,
    body_deadline: None,
  }
  let headers = input.fields()
  assert_true(
    message_framing(headers, response=false, no_body=false) is Length(3L),
  )
  let data : Array[Byte] = []
  input.body(UntilClose, fn(bytes) { data.append(bytes.to_array()) }) |> ignore
  assert_eq(Bytes::from_array(data), b"abc")
}

///|
test "HTTP authority validation rejects invalid setters before network access" {
  for
    invalid in [
      "host/path", "[bad]", "a:b:c", "host:bad", "host\r\nInjected: x",
    ] {
    assert_false(
      attribute_valid("authority", Variant(1, Some(String(invalid)))),
    )
  }
  for
    valid in [
      "", "user@host", "host:65536", "localhost", "localhost:80", "127.0.0.1:0",
      "[::1]:443",
    ] {
    assert_true(attribute_valid("authority", Variant(1, Some(String(valid)))))
  }
}

///|
async test "HTTP body read timeout wakes without readiness polling" {
  let reader = @io.MemoryReader(async fn(_) { @async.sleep(10000) })
  defer reader.close()
  let input = HttpInput::{
    reader,
    buffer: b"",
    offset: 0,
    timeout: Some(1),
    body_deadline: None,
  }
  try input.read(1) catch {
    HttpTransportError(9, _) => ()
    error => fail("unexpected timeout error: \{error}")
  } noraise {
    _ => fail("missing read timeout")
  }
}

///|
async test "HTTP fields, chunks and trailers survive every input split" {
  let wire = b"X-Mix: \t\xff \r\nx-mix: b\r\n\r\n3;ext=\"a;b\"\r\nabc\r\n0\r\nEnd: yes\r\n\r\nnext\r\n"
  for split in 0..<=wire.length() {
    let reader = @io.MemoryReader(async fn(writer) {
      writer.write(wire[split:])
    })
    defer reader.close()
    let input = HttpInput::{
      reader,
      buffer: wire[:split].to_owned(),
      offset: 0,
      timeout: None,
      body_deadline: None,
    }
    let fields = input.fields()
    let body = Buffer()
    let trailers = input.body(Chunked, fn(bytes) { body.write_bytesview(bytes) })
    assert_eq(ascii_text(input.line()), "next")
    assert_eq(fields.entries, [("X-Mix", b"\xff"), ("x-mix", b"b")])
    assert_eq(body.to_bytes(), b"abc")
    assert_eq(trailers.entries, [("End", b"yes")])
  }
}

///|
async test "HTTP line limit counts CR but excludes LF across refills" {
  let prefix = b"a".repeat(65535)
  for
    (suffix, expected) in [
      (b"\r\n", 0),
      (b"a\r\n", 26),
      (b"a\n", 35),
      (b"\r", 25),
    ] {
    let reader = @io.MemoryReader(async fn(writer) { writer.write(suffix[1:]) })
    defer reader.close()
    let input = HttpInput::{
      reader,
      buffer: prefix + suffix[:1].to_owned(),
      offset: 0,
      timeout: None,
      body_deadline: None,
    }
    try input.line() catch {
      HttpTransportError(code, _) => assert_eq(code, expected)
      error => raise error
    } noraise {
      line => {
        assert_eq(expected, 0)
        assert_eq(line.length(), prefix.length())
      }
    }
  }
}

///|
async test "HTTP field section limits count wire bytes and entries" {
  for
    (field, count) in [
      (b"X:" + b"v".repeat(65532) + b"\r\n", 1),
      (b"X:\r\n", 1024),
    ] {
    for extra in [b"", b"Y:\r\n"] {
      let reader = @io.MemoryReader(async fn(writer) {
        writer.write(extra + b"\r\n")
      })
      defer reader.close()
      let input = HttpInput::{
        reader,
        buffer: field.repeat(count),
        offset: 0,
        timeout: None,
        body_deadline: None,
      }
      try input.fields() catch {
        HttpTransportError(26, _) => assert_false(extra.is_empty())
        error => raise error
      } noraise {
        fields => {
          assert_true(extra.is_empty())
          assert_eq(fields.entries.length(), count)
        }
      }
    }
  }
}
