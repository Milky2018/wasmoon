// Keep the HTTPS client in the blackbox executable so blocking initialization
// has its own event loop. A local Python TLS peer serves the test certificate.

///|
fn test_fixture(name : String) -> String raise {
  for directory in ["modules/wasmoon/wasi_http", "wasi_http", "."] {
    let path = directory + "/" + name
    if @fs.path_exists(path) {
      return path
    }
  }
  fail("missing HTTP test fixture")
}

///|
async test "HTTPS verifies custom trust roots and rejects untrusted certificates" {
  @async.with_timeout(10000, async fn() {
    for trusted in [true, false] {
      let address = @socket.Addr::resolve("localhost", port=0)
      @async.with_task_group(async fn(group) {
        let peer = @process.spawn(
          group,
          if @async.platform is Windows {
            "python"
          } else {
            "python3"
          },
          [
            test_fixture("tls_test_peer.py"),
            address.ip.to_string(),
            if trusted {
              "trusted"
            } else {
              "untrusted"
            },
          ],
          stdout=Collect,
          stderr=Inherit,
        )
        guard peer.stdout.text.read_line() is Some(port) else {
          return fail("HTTPS test peer did not announce its port")
        }
        if trusted &&
          @env.get_env_var("WASMOON_TEST_BLOCKING_TLS_SETUP") == Some("1") {
          let stop = @async.now() + 3200L
          while @async.now() < stop {
            ()
          }
        }
        let linker = @runtime_impl.ComponentLinker()
        defer linker.close()
        let host = @wasi_http.HttpHost(linker)
        host.add_types()
        host.add_network_client(
          _ => true,
          trust=if trusted {
            CustomPemFile(test_fixture("test_keys/cert.pem"))
          } else {
            SystemRoot
          },
        )
        host.run(async fn() {
          guard linker.get_import("wasi:http/types@0.3.0")
            is Some(Instance(types)) else {
            return fail("missing HTTP types")
          }
          guard types.get_export("[static]request.new")
            is Some(Func(Host(signature, type_space, _))) &&
            signature.params[2].ty is TypeIdx(index) &&
            type_space[index] is Some(Future(Some(payload))) else {
            return fail("missing request trailer type")
          }
          let headers = types.call_exported_func("[constructor]fields", [])[0]
          let trailers = linker
            .host_runtime_state()
            .new_host_value_future(
              types.resource_table,
              payload,
              type_space,
              Variant(0, Some(Variant(0, None))),
            )
          guard types.call_exported_func("[static]request.new", [
              headers,
              Variant(0, None),
              U32(trailers),
              Variant(0, None),
            ])
            is [Tuple([request, _])] else {
            return fail("missing request")
          }
          assert_eq(
            types.call_exported_func("[method]request.set-authority", [
              request,
              Variant(1, Some(String("localhost:\{port}"))),
            ]),
            [Variant(0, None)],
          )
          assert_eq(
            types.call_exported_func("[method]request.set-scheme", [
              request,
              Variant(1, Some(Variant(1, None))),
            ]),
            [Variant(0, None)],
          )
          guard linker.get_import("wasi:http/client@0.3.0")
            is Some(Instance(client)) else {
            return fail("missing client")
          }
          let result = host.invoke(client, "send", [request])
          if trusted {
            guard result is [Variant(0, Some(_))] else {
              fail("trusted HTTPS failed: \{repr(result)}")
            }
          } else {
            guard result is [Variant(1, Some(Variant(12, _)))] else {
              fail("untrusted HTTPS was accepted: \{repr(result)}")
            }
          }
        })
        assert_eq(peer.wait(), 0)
      })
    }
  })
}
