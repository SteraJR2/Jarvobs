"""Minimal obs-websocket v5 client, standard library only.

Only what the helper needs: connect, authenticate, send one request, read the
answer. No event subscription, no reconnect logic (the caller decides).

Protocol reference: obs-websocket 5.x, opcodes 0/1/2/6/7.
"""

from __future__ import annotations

import base64
import hashlib
import itertools
import json
import os
import socket
import struct
import time

OP_HELLO = 0
OP_IDENTIFY = 1
OP_IDENTIFIED = 2
OP_EVENT = 5
OP_REQUEST = 6
OP_REQUEST_RESPONSE = 7
OP_PING = 9
OP_PONG = 10
OP_CLOSE = 8

DEFAULT_HOST = "127.0.0.1"
DEFAULT_PORT = 4455
DEFAULT_TIMEOUT = 5.0

# Handy when the user forgets to enable the server: this is the exact wording OBS
# uses for the menu item.
_ENABLE_HINT = (
    "In OBS: Tools -> WebSocket Server Settings -> tick 'Enable WebSocket server'."
)


class OBSWebSocketError(RuntimeError):
    """Any failure talking to OBS. `code` is obs-websocket's status code, if any."""

    def __init__(self, message: str, code: int | None = None):
        super().__init__(message)
        self.code = code


def _xor(data: bytes, mask: bytes) -> bytes:
    """Apply the websocket mask. Frames here are tiny (JSON), so clarity wins."""
    if not data:
        return b""
    key = (mask * (len(data) // 4 + 1))[: len(data)]
    return bytes(a ^ b for a, b in zip(data, key))


def obs_websocket_config() -> dict:
    """Read OBS's own obs-websocket config so the user does not retype the password.

    Returns {} when the file is missing (e.g. OBS never ran on this machine).
    """
    appdata = os.environ.get("APPDATA")
    if not appdata:
        return {}
    path = os.path.join(
        appdata, "obs-studio", "plugin_config", "obs-websocket", "config.json"
    )
    try:
        with open(path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


class OBSClient:
    def __init__(
        self,
        host: str = DEFAULT_HOST,
        port: int = DEFAULT_PORT,
        password: str | None = None,
        timeout: float = DEFAULT_TIMEOUT,
    ):
        self.host = host
        self.port = port
        self.password = password
        self.timeout = timeout
        self.websocket_version: str | None = None
        self.rpc_version: int | None = None
        self._sock: socket.socket | None = None
        self._buf = b""
        self._ids = itertools.count(1)

    # -- context manager so callers can use `with` -------------------------
    def __enter__(self) -> "OBSClient":
        return self.connect()

    def __exit__(self, *exc) -> None:
        self.close()

    # -- public ------------------------------------------------------------
    def connect(self) -> "OBSClient":
        try:
            self._sock = socket.create_connection(
                (self.host, self.port), timeout=self.timeout
            )
        except OSError as exc:
            raise OBSWebSocketError(
                f"cannot reach OBS at {self.host}:{self.port} ({exc}). {_ENABLE_HINT}"
            ) from exc
        self._sock.settimeout(self.timeout)
        try:
            self._handshake()
            self._identify()
        except Exception:
            self.close()
            raise
        return self

    def request(self, request_type: str, request_data: dict | None = None,
                timeout: float | None = None) -> dict:
        """Send one request; return responseData or raise OBSWebSocketError."""
        if self._sock is None:
            raise OBSWebSocketError("not connected")
        request_id = str(next(self._ids))
        body = {"requestType": request_type, "requestId": request_id}
        if request_data is not None:
            body["requestData"] = request_data
        self._send_json({"op": OP_REQUEST, "d": body})

        deadline = time.monotonic() + (timeout if timeout is not None else self.timeout)
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise OBSWebSocketError(f"timed out waiting for {request_type}")
            self._sock.settimeout(remaining)
            message = json.loads(self._recv_message())
            op = message.get("op")
            if op != OP_REQUEST_RESPONSE:
                # Events can arrive between our request and its answer; ignore them.
                continue
            data = message.get("d", {})
            if data.get("requestId") != request_id:
                continue
            status = data.get("requestStatus", {})
            if not status.get("result", False):
                raise OBSWebSocketError(
                    status.get("comment") or f"{request_type} was rejected",
                    code=status.get("code"),
                )
            return data.get("responseData") or {}

    def close(self) -> None:
        sock, self._sock = self._sock, None
        if sock is None:
            return
        try:
            sock.sendall(b"\x88\x80" + os.urandom(4))  # empty close frame, masked
        except OSError:
            pass
        try:
            sock.close()
        except OSError:
            pass

    # -- websocket plumbing ------------------------------------------------
    def _handshake(self) -> None:
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        request = (
            "GET / HTTP/1.1\r\n"
            f"Host: {self.host}:{self.port}\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            "Sec-WebSocket-Version: 13\r\n"
            "\r\n"
        )
        self._sock.sendall(request.encode("ascii"))

        head = b""
        while b"\r\n\r\n" not in head:
            chunk = self._sock.recv(4096)
            if not chunk:
                raise OBSWebSocketError("OBS closed the connection during handshake")
            head += chunk
        raw_head, _, self._buf = head.partition(b"\r\n\r\n")
        status_line = raw_head.split(b"\r\n", 1)[0].decode("latin-1")
        if "101" not in status_line:
            raise OBSWebSocketError(f"websocket handshake refused: {status_line}")

        expected = base64.b64encode(
            hashlib.sha1(
                (key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode("ascii")
            ).digest()
        ).decode("ascii")
        headers = raw_head.decode("latin-1").lower()
        if f"sec-websocket-accept: {expected}".lower() not in headers:
            raise OBSWebSocketError("websocket handshake: bad Sec-WebSocket-Accept")

    def _identify(self) -> None:
        hello = json.loads(self._recv_message())
        if hello.get("op") != OP_HELLO:
            raise OBSWebSocketError(f"expected Hello from OBS, got op {hello.get('op')}")
        data = hello.get("d", {})
        self.websocket_version = data.get("obsWebSocketVersion")
        self.rpc_version = data.get("rpcVersion")

        identify: dict = {"rpcVersion": 1}
        auth = data.get("authentication")
        if auth:
            if not self.password:
                raise OBSWebSocketError(
                    "OBS requires a password; pass --password or set OBS_WS_PASSWORD"
                )
            secret = base64.b64encode(
                hashlib.sha256((self.password + auth["salt"]).encode("utf-8")).digest()
            ).decode("ascii")
            identify["authentication"] = base64.b64encode(
                hashlib.sha256((secret + auth["challenge"]).encode("utf-8")).digest()
            ).decode("ascii")
        self._send_json({"op": OP_IDENTIFY, "d": identify})

        answer = json.loads(self._recv_message())
        if answer.get("op") != OP_IDENTIFIED:
            raise OBSWebSocketError(f"OBS rejected the connection: {answer}")
        self.rpc_version = answer.get("d", {}).get("negotiatedRpcVersion", self.rpc_version)

    def _read(self, count: int) -> bytes:
        while len(self._buf) < count:
            chunk = self._sock.recv(max(4096, count - len(self._buf)))
            if not chunk:
                raise OBSWebSocketError("OBS closed the connection")
            self._buf += chunk
        out, self._buf = self._buf[:count], self._buf[count:]
        return out

    def _recv_frame(self) -> tuple[bool, int, bytes]:
        first, second = self._read(2)
        fin = bool(first & 0x80)
        opcode = first & 0x0F
        length = second & 0x7F
        if length == 126:
            length = struct.unpack("!H", self._read(2))[0]
        elif length == 127:
            length = struct.unpack("!Q", self._read(8))[0]
        mask = self._read(4) if second & 0x80 else None
        payload = self._read(length) if length else b""
        if mask:
            payload = _xor(payload, mask)
        return fin, opcode, payload

    def _recv_message(self) -> str:
        chunks: list[bytes] = []
        while True:
            fin, opcode, payload = self._recv_frame()
            if opcode == OP_PING:
                self._send_frame(OP_PONG, payload)
                continue
            if opcode == OP_PONG:
                continue
            if opcode == OP_CLOSE:
                raise OBSWebSocketError("OBS closed the connection")
            chunks.append(payload)
            if fin:
                return b"".join(chunks).decode("utf-8")

    def _send_frame(self, opcode: int, payload: bytes = b"") -> None:
        header = bytearray([0x80 | opcode])
        length = len(payload)
        if length < 126:
            header.append(0x80 | length)
        elif length < 65536:
            header.append(0x80 | 126)
            header += struct.pack("!H", length)
        else:
            header.append(0x80 | 127)
            header += struct.pack("!Q", length)
        mask = os.urandom(4)
        header += mask
        self._sock.sendall(bytes(header) + _xor(payload, mask))

    def _send_json(self, obj: dict) -> None:
        self._send_frame(0x1, json.dumps(obj).encode("utf-8"))
