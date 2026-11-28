import os
import signal
import socket
import ssl
import subprocess
import sys
import threading
import time

PROXY_VARIABLES = (
    "http_proxy",
    "https_proxy",
    "HTTP_PROXY",
    "HTTPS_PROXY",
    "all_proxy",
    "ALL_PROXY",
    "no_proxy",
    "NO_PROXY",
)
MODES = ("stall", "trickle")


class SilentTlsServer:
    def __init__(self, context, trickle):
        self.context = context
        self.trickle = trickle
        self.lock = threading.Lock()
        self.handshakes = 0
        self.requests = 0
        self.bytes_sent = 0
        self.listener = socket.create_server(("127.0.0.1", 0))
        self.port = self.listener.getsockname()[1]
        threading.Thread(target=self.accept_forever, daemon=True).start()

    def count(self, field, amount=1):
        with self.lock:
            setattr(self, field, getattr(self, field) + amount)

    def accept_forever(self):
        while True:
            try:
                raw, _ = self.listener.accept()
            except OSError:
                return
            threading.Thread(target=self.hold, args=(raw,), daemon=True).start()

    def hold(self, raw):
        try:
            connection = self.context.wrap_socket(raw, server_side=True)
        except (OSError, ssl.SSLError):
            raw.close()
            return
        self.count("handshakes")
        request = b""
        try:
            while b"\r\n\r\n" not in request:
                chunk = connection.recv(65536)
                if not chunk:
                    return
                request += chunk
            self.count("requests")
            if self.trickle:
                headers = b"HTTP/1.1 200 OK\r\nContent-Length: 1000000\r\n\r\n"
                connection.sendall(headers)
                self.count("bytes_sent", len(headers))
                while True:
                    time.sleep(0.5)
                    connection.sendall(b"x")
                    self.count("bytes_sent")
            while connection.recv(65536):
                pass
        except (OSError, ssl.SSLError):
            pass
        finally:
            connection.close()


class Case:
    def __init__(self, work, context, name, mode, shortest, longest, script):
        self.name = name
        self.mode = mode
        self.shortest = float(shortest)
        self.longest = float(longest)
        self.server = SilentTlsServer(context, mode == "trickle")
        curl_home = os.path.join(work, "curl-home-" + name)
        os.mkdir(curl_home)
        with open(os.path.join(curl_home, ".curlrc"), "w", encoding="utf-8") as handle:
            handle.write('connect-to = "::127.0.0.1:%d"\ninsecure\n' % self.server.port)
        environment = {key: value for key, value in os.environ.items() if key not in PROXY_VARIABLES}
        environment["CURL_HOME"] = curl_home
        self.log_path = os.path.join(work, name + ".log")
        self.log = open(self.log_path, "w", encoding="utf-8")
        self.started = time.monotonic()
        self.process = subprocess.Popen(
            ["bash", script],
            env=environment,
            stdin=subprocess.DEVNULL,
            stdout=self.log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        self.elapsed = None
        self.status = None

    def kill(self):
        try:
            os.killpg(self.process.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass

    def report(self):
        served = "the server completed %d TLS handshake(s), received %d request(s) and sent %d byte(s) after them" % (
            self.server.handshakes,
            self.server.requests,
            self.server.bytes_sent,
        )
        if self.status is None:
            return False, "%s was still running after %.0fs and was killed; %s" % (self.name, self.longest, served)
        if self.server.requests == 0:
            return False, "%s ended after %.1fs (exit %d) without a request reaching the server, so no stalled transfer was tested; %s" % (
                self.name,
                self.elapsed,
                self.status,
                served,
            )
        if self.elapsed < self.shortest:
            return False, "%s ended after %.1fs (exit %d), sooner than the %.0fs a %s must last; %s" % (
                self.name,
                self.elapsed,
                self.status,
                self.shortest,
                self.mode,
                served,
            )
        if self.status != 0:
            return False, "%s gave up after %.1fs but its own checks failed (exit %d); %s" % (
                self.name,
                self.elapsed,
                self.status,
                served,
            )
        return True, "%s gave up after %.1fs; %s" % (self.name, self.elapsed, served)


def first_line(command):
    try:
        output = subprocess.run(command, capture_output=True, text=True, check=False).stdout
    except OSError as error:
        return "unavailable (%s)" % error
    lines = output.splitlines()
    return lines[0] if lines else "unavailable"


def server_context(work):
    key = os.path.join(work, "server.key")
    certificate = os.path.join(work, "server.crt")
    made = subprocess.run(
        [
            "openssl",
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-days",
            "2",
            "-subj",
            "/CN=github.com",
            "-keyout",
            key,
            "-out",
            certificate,
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    if made.returncode != 0:
        print("FAIL: openssl could not make the test server's certificate: " + made.stderr.strip())
        sys.exit(1)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certificate, key)
    return context


def main(arguments):
    if len(arguments) < 6 or (len(arguments) - 1) % 5:
        print("usage: stalled_https.py WORK_DIR NAME MODE SHORTEST LONGEST SCRIPT [NAME MODE SHORTEST LONGEST SCRIPT]...")
        return 2
    work = arguments[0]
    specs = [arguments[index:index + 5] for index in range(1, len(arguments), 5)]
    for name, mode, _, _, script in specs:
        if mode not in MODES or not os.path.isfile(script):
            print("FAIL: case %s has mode %s and script %s" % (name, mode, script))
            return 2
    print("curl: " + first_line(["curl", "--version"]))
    print("bash: " + first_line(["bash", "--version"]))
    context = server_context(work)
    cases = [Case(work, context, *spec) for spec in specs]
    pending = list(cases)
    try:
        while pending:
            time.sleep(0.1)
            now = time.monotonic()
            for case in list(pending):
                status = case.process.poll()
                if status is not None:
                    case.elapsed = now - case.started
                    case.status = status
                    pending.remove(case)
                elif now - case.started > case.longest:
                    case.elapsed = now - case.started
                    case.kill()
                    case.process.wait()
                    pending.remove(case)
    finally:
        for case in cases:
            case.kill()
            if case.process.poll() is None:
                case.process.wait()
            case.log.close()
    passed = 0
    for case in cases:
        ok, message = case.report()
        passed += ok
        print(("PASS: " if ok else "FAIL: ") + message)
        with open(case.log_path, encoding="utf-8", errors="replace") as handle:
            for line in handle.read().splitlines()[-6:]:
                print("      " + line)
    print("%d of %d stalled-download checks passed" % (passed, len(cases)))
    return 0 if passed == len(cases) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
