"""Serve one HTTPS request for the native WASI HTTP integration test."""
from pathlib import Path
import socket
import ssl
import sys


def main():
    address, mode = sys.argv[1:]
    address = address.strip("[]")
    keys = Path(__file__).with_name("test_keys")
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(keys / "cert.pem", keys / "key.pem")
    family = socket.AF_INET6 if ":" in address else socket.AF_INET
    with socket.socket(family) as listener:
        listener.bind((address, 0))
        listener.listen(1)
        print(listener.getsockname()[1], flush=True)
        raw, _ = listener.accept()
        with raw:
            raw.settimeout(5)
            try:
                tls = context.wrap_socket(raw, server_side=True)
            except (ssl.SSLError, ConnectionResetError):
                if mode == "untrusted":
                    return
                raise
            with tls, tls.makefile("rb") as request:
                if mode == "untrusted":
                    return
                assert request.readline() == b"GET / HTTP/1.1\r\n"
                headers = []
                while (line := request.readline()) != b"\r\n":
                    assert line
                    headers.append(line)
                assert b"Transfer-Encoding: chunked\r\n" in headers
                assert request.readline() == b"0\r\n"
                assert request.readline() == b"\r\n"
                tls.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")


if __name__ == "__main__":
    main()
