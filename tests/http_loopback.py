"""Exercise the Zig Schannel transport without contacting external services."""
import contextlib
import json
import os
import http.server
import pathlib
import socket
import ssl
import subprocess
import sys
import threading
import tempfile
import time
import uuid


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/followed")
            self.end_headers()
        elif self.path == "/followed":
            self.server.followed.set()
            self.send_response(200)
            self.end_headers()
        elif self.path in ("/stream", "/cancel"):
            self.send_response(200)
            self.send_header("Content-Length", "13")
            self.end_headers()
            self.wfile.write(b"first\n")
            self.wfile.flush()
            if self.path == "/stream":
                if self.server.release.wait(10):
                    self.wfile.write(b"second\n")
            else:
                self.connection.settimeout(10)
                if self.connection.recv(1) == b"":
                    self.server.cancelled.set()
        elif self.path == "/large":
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"exceeds the response limit\n")
        elif self.path == "/timeout":
            self.server.release_timeout.wait(10)
        else:
            self.send_error(404)

    def log_message(self, *args):
        pass


def run(exe, url, limit=1024, budget=8000, mode="read", pinned=()):
    return subprocess.run(
        [exe, url, str(limit), str(budget), mode, *pinned],
        capture_output=True,
        check=True,
        timeout=10,
    ).stdout


def main(exe):
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.release = threading.Event()
        server.cancelled = threading.Event()
        server.followed = threading.Event()
        server.release_timeout = threading.Event()
        worker = threading.Thread(target=server.serve_forever)
        worker.start()
        base = f"http://127.0.0.1:{server.server_port}"
        try:
            with subprocess.Popen(
                [exe, base + "/stream", "1024", "8000", "read"],
                stdout=subprocess.PIPE,
            ) as proc:
                observed = threading.Event()
                lines = []

                def read_head():
                    lines.extend(proc.stdout.readline() for _ in range(2))
                    observed.set()

                reader = threading.Thread(target=read_head)
                reader.start()
                try:
                    assert observed.wait(5), "the first chunk was buffered until EOF"
                    assert lines == [b"status:200\n", b"first\n"], lines
                    server.release.set()
                    assert proc.communicate(timeout=5)[0] == b"second\nresult:ok\n"
                    assert proc.returncode == 0
                finally:
                    server.release.set()
                    if proc.poll() is None:
                        with contextlib.suppress(OSError):
                            proc.kill()
                    reader.join(timeout=5)
            actual = run(exe, base + "/cancel", mode="cancel")
            assert actual == b"status:200\nfirst\nresult:Cancelled\n", actual
            assert server.cancelled.wait(3), "cancel did not release the connection"
            assert run(exe, base + "/redirect") == b"result:RedirectRejected\n"
            assert not server.followed.is_set()
            assert run(exe, base + "/large", limit=2).endswith(b"result:ResponseTooLarge\n")
            assert run(exe, base + "/timeout", budget=250) == b"result:TimedOut\n"
            assert run(exe, base.replace("127.0.0.1", "127.1")) == b"result:InvalidRequest\n"
            print("Schannel loopback: incremental, cancel, redirect, limit, timeout, URL policy")
        finally:
            server.release.set()
            server.release_timeout.set()
            server.shutdown()
            worker.join()

def verify_tls(exe):
    with tempfile.TemporaryDirectory() as directory:
        root = pathlib.Path(directory)
        cert = root / "cert.pem"
        key = root / "key.pem"
        subprocess.run(
            [
                "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                "-subj", "/CN=probe.invalid", "-keyout", str(key), "-out", str(cert),
            ],
            check=True,
            capture_output=True,
            timeout=10,
        )
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        names = []

        def capture_name(_socket, name, _context):
            names.append(name)

        context.set_servername_callback(capture_name)
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
            server.socket = context.wrap_socket(server.socket, server_side=True)
            worker = threading.Thread(target=server.serve_forever)
            worker.start()
            try:
                port = str(server.server_port)
                url = f"https://probe.invalid:{port}/tls"
                result = run(exe, url, pinned=("127.0.0.1", port))
                assert result == b"result:TlsFailed\n", result
                assert names == ["probe.invalid"], names
                print("Schannel TLS: pinned loopback reached with original SNI; bad CA refused")
            finally:
                server.shutdown()
                worker.join()



def verify_tls_cancellation(exe):
    with socket.create_server(("127.0.0.1", 0)) as listener:
        listener.settimeout(5)
        port = listener.getsockname()[1]
        cmd = [exe, f"https://127.0.0.1:{port}/", "1024", "8000", "stdin"]
        with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
            try:
                conn, _ = listener.accept()
                with conn:
                    conn.settimeout(5)
                    assert conn.recv(4096).startswith(b"\x16"), "missing TLS ClientHello"
                    data, _ = proc.communicate(input=b"x", timeout=3)
                    assert data == b"result:Cancelled\n", data
                    assert proc.returncode == 0
            finally:
                if proc.poll() is None:
                    proc.kill()
    print("Schannel TLS: external cancel while the handshake is stalled")


def verify_dns_cleanup(exe, cancel):
    host = f"a04-{uuid.uuid4().hex}.invalid"
    question = b"".join(bytes([len(label)]) + label.encode("ascii") for label in host.split("."))
    question += b"\0"
    budget = 8000 if cancel else 2000
    mode = "stdin" if cancel else "read"
    expected = b"result:Cancelled\n" if cancel else b"result:TimedOut\n"
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as dns, \
            socket.create_server(("127.0.0.1", 0)) as http:
        dns.bind(("127.0.0.1", 0))
        dns.settimeout(5)
        http.setblocking(False)
        url = f"https://{host}.:{http.getsockname()[1]}/"
        cmd = [exe, url, "1024", str(budget), mode, str(dns.getsockname()[1])]
        senders = set()

        def receive_question():
            packet, sender = dns.recvfrom(4096)
            assert sender[0] == "127.0.0.1", sender
            assert packet[2] & 0xF8 == 0 and packet[4:6] == b"\0\1", packet
            assert packet[12:12 + len(question)].lower() == question, packet
            qtype = packet[12 + len(question):16 + len(question)]
            assert qtype in (b"\0\x01\0\x01", b"\0\x1c\0\x01"), packet
            senders.add(sender)

        started = time.monotonic()
        with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
            done = threading.Event()
            result = []

            def read_result():
                result.append((proc.stdout.readline(), time.monotonic()))
                done.set()

            reader = threading.Thread(target=read_result)
            reader.start()
            try:
                receive_question()  # Never reply, including to retransmissions.
                if cancel:
                    started = time.monotonic()
                    proc.stdin.write(b"x")
                    proc.stdin.flush()
                latest = started + (0 if cancel else budget / 1000) + 3
                assert done.wait(max(0, latest - time.monotonic())), "DNS cleanup exceeded bound"
                outcome, returned = result[0]
                assert outcome == expected, outcome
                assert returned <= latest, "DNS cleanup exceeded bound"
                if not cancel:
                    assert returned - started >= (budget - 100) / 1000, "deadline fired early"
                assert proc.poll() is None, "process exited before socket release could be checked"

                dns.setblocking(False)
                with contextlib.suppress(BlockingIOError):
                    while True:
                        receive_question()
                for sender in senders:
                    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as rebound:
                        rebound.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
                        rebound.bind(sender)  # OS cannot be relying on child exit for cleanup.
                with contextlib.suppress(BlockingIOError):
                    conn, _ = http.accept()
                    with conn:
                        raise AssertionError("connected to HTTP listener before DNS completed")
                assert proc.communicate(input=b"q", timeout=3)[0] == b""
                assert proc.returncode == 0
            finally:
                if proc.poll() is None:
                    proc.kill()
                reader.join()
    print(f"c-ares UDP: observed {host}, never answered, {mode} released sockets without HTTP")


def verify_worker_start_failure(exe):
    marker = "synthetic-private-request"
    with tempfile.TemporaryDirectory() as root, socket.create_server(("127.0.0.1", 0)) as listener:
        listener.setblocking(False)
        url = f"http://127.0.0.1:{listener.getsockname()[1]}/{marker}"
        proc = subprocess.run(
            [exe, url, "1024", "8000", "fail-start"],
            env=dict(os.environ, ZIG_KIT_HTTP_PROBE_LOG_DIR=root),
            capture_output=True,
            check=True,
            timeout=5,
        )
        assert proc.stdout == b"result:WorkerStartFailed\n", proc.stdout
        assert proc.stderr == b"", proc.stderr
        with contextlib.suppress(BlockingIOError):
            conn, _ = listener.accept()
            with conn:
                raise AssertionError("opened a connection after worker startup failed")
        raw = (pathlib.Path(root) / "app.log").read_text(encoding="utf-8")
        assert marker not in raw
        started, failed = map(json.loads, raw.splitlines())
        assert started["trace_id"] == failed["trace_id"]
        assert started["event"] == failed["event"] == "transport.probe.execute"
        assert started["status"] == "started"
        assert (failed["status"], failed["code"]) == ("failed", "worker_start_failed")
    print("Worker start failure: no connection; one correlated terminal; no request path in log")


if __name__ == "__main__":
    main(sys.argv[1])
    verify_tls(sys.argv[1])
    verify_tls_cancellation(sys.argv[1])
    verify_dns_cleanup(sys.argv[1], cancel=True)
    verify_dns_cleanup(sys.argv[1], cancel=False)
    verify_worker_start_failure(sys.argv[1])
