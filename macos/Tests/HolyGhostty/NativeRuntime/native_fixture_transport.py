"""Small bounded transports for disposable native proofs, not product APIs."""
import base64
import hashlib
import json
import os
import pty
import select
import socket
import struct
import subprocess
import termios
import time
import fcntl

from native_runtime_probe import ProbeError


def reap(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)
    return process.returncode


class Terminal:
    """Retains the PTY wrapper across owned-child replacement. No controller input."""
    def __init__(self):
        self.master, self.slave = pty.openpty()
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
        self.process = None
        self.output = bytearray()
        self.children = []

    def start(self, argv, root, environment):
        if self.process and self.process.poll() is None:
            raise ProbeError("a terminal cannot have two live child writers")
        self.process = subprocess.Popen(argv, cwd=root, env=environment,
                                        stdin=self.slave, stdout=self.slave, stderr=self.slave,
                                        start_new_session=True)
        self.children.append(self.process)
        return self.process

    def drain(self, seconds=0.1):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if not select.select([self.master], [], [], max(0, deadline-time.monotonic()))[0]:
                break
            try:
                chunk = os.read(self.master, 65536)
            except OSError:
                break
            if not chunk:
                break
            self.output.extend(chunk)
            if len(self.output) > 2_000_000:
                raise ProbeError("terminal output exceeded fixture bound")
        return bytes(self.output)

    def close(self):
        for process in self.children:
            reap(process)
        os.close(self.master)
        os.close(self.slave)


class UnixRPC:
    """RFC6455 text frames over a private Unix socket, with bounded exact reads."""
    def __init__(self, path):
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(30)
        self.socket.connect(str(path))
        key = base64.b64encode(os.urandom(16)).decode()
        self.socket.sendall(("GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\n"
                             "Connection: Upgrade\r\nSec-WebSocket-Version: 13\r\n"
                             f"Sec-WebSocket-Key: {key}\r\n\r\n").encode())
        header = b""
        while not header.endswith(b"\r\n\r\n"):
            header += self.exact(1)
            if len(header) > 8192:
                raise ProbeError("oversized WebSocket handshake")
        expected = base64.b64encode(hashlib.sha1(
            (key+"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest())
        if not header.startswith(b"HTTP/1.1 101 ") or expected.lower() not in header.lower():
            raise ProbeError("native WebSocket upgrade failed")
        self.sequence = 0
        self.events = []

    def exact(self, size):
        data = b""
        while len(data) < size:
            chunk = self.socket.recv(size-len(data))
            if not chunk:
                raise ProbeError("native socket closed")
            data += chunk
        return data

    def frame(self, payload, opcode=1):
        mask = os.urandom(4)
        size = len(payload)
        header = bytes([0x80|opcode, 0x80|size]) if size < 126 else bytes([0x80|opcode, 0xFE])+struct.pack("!H", size)
        self.socket.sendall(header+mask+bytes(v ^ mask[i%4] for i,v in enumerate(payload)))

    def send(self, message):
        self.frame(json.dumps(message).encode())

    def receive(self):
        while True:
            a,b = self.exact(2)
            if b & 128 or not a & 128:
                raise ProbeError("masked or fragmented server frame unsupported by fixture")
            size = b & 127
            if size == 126:
                size = struct.unpack("!H", self.exact(2))[0]
            elif size == 127:
                size = struct.unpack("!Q", self.exact(8))[0]
            if size > 2_000_000:
                raise ProbeError("oversized server frame")
            payload = self.exact(size)
            if a & 15 == 9:
                self.frame(payload, 10)
                continue
            if a & 15 != 1:
                raise ProbeError("native WebSocket closed or sent non-text frame")
            return json.loads(payload)

    def request(self, method, params):
        self.sequence += 1
        request_id = self.sequence
        self.send({"id": request_id, "method": method, "params": params})
        deadline = time.monotonic()+30
        while time.monotonic() < deadline:
            message = self.receive()
            if "method" in message:
                if "id" in message:
                    raise ProbeError("unexpected callback during control request")
                self.events.append(message)
            elif message.get("id") == request_id:
                if "error" in message:
                    raise ProbeError(f"{method}: {message['error']}")
                return message["result"]
            else:
                raise ProbeError("mismatched native reply")
        raise ProbeError("native request timed out")

    def initialize(self):
        result = self.request("initialize", {"clientInfo":{"name":"holy-signed-fixture","version":"1"},
                                              "capabilities":{"experimentalApi":True}})
        self.send({"method":"initialized","params":{}})
        return result

    def close(self):
        self.socket.close()
