"""Self-test for obs_ws.py / save_clip.py without OBS.

Runs a fake obs-websocket 5.x server (same framing + auth rules as the real one,
taken from obs-websocket's src/utils/Crypto.cpp) and drives the client against it.

    python tests/selftest_ws.py
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import socket
import struct
import subprocess
import sys
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

from obs_ws import OBSClient, OBSWebSocketError  # noqa: E402

GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
PASSWORD = "supersecretpassword"


def xor(data: bytes, mask: bytes) -> bytes:
    if not data:
        return b""
    key = (mask * (len(data) // 4 + 1))[: len(data)]
    return bytes(a ^ b for a, b in zip(data, key))


class MockOBS:
    """Just enough obs-websocket to exercise the client."""

    def __init__(
        self,
        password: str = PASSWORD,
        require_auth: bool = True,
        buffer_active: bool = True,
        refuse_save: bool = False,
        record_active: bool = False,
        stream_active: bool = False,
        keep_buffer_active: bool = False,
        refuse_status: bool = False,
        stop_delay: float = 0.0,
    ):
        self.password = password
        self.require_auth = require_auth
        self.buffer_active = buffer_active
        self.refuse_save = refuse_save
        self.record_active = record_active
        self.stream_active = stream_active
        self.keep_buffer_active = keep_buffer_active
        self.refuse_status = refuse_status
        self.stop_delay = stop_delay
        self.requests: list[str] = []
        self.auth_ok: bool | None = None
        self.error: BaseException | None = None
        self._listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._listener.bind(("127.0.0.1", 0))
        self._listener.listen(1)
        self.port = self._listener.getsockname()[1]
        self._thread = threading.Thread(target=self._run, daemon=True)

    def __enter__(self) -> "MockOBS":
        self._thread.start()
        return self

    def __exit__(self, *exc) -> None:
        try:
            self._listener.close()
        except OSError:
            pass
        self._thread.join(timeout=3)

    # -- server --------------------------------------------------------------
    def _run(self) -> None:
        try:
            conn, _ = self._listener.accept()
        except OSError:
            return
        with conn:
            conn.settimeout(5)
            try:
                self._serve(conn)
            except BaseException as exc:  # keep the test output clean
                self.error = exc

    def _serve(self, conn: socket.socket) -> None:
        key = self._handshake(conn)
        salt = base64.b64encode(os.urandom(32)).decode()
        challenge = base64.b64encode(os.urandom(32)).decode()

        hello = {
            "op": 0,
            "d": {
                "obsStudioVersion": "30.2.2",
                "obsWebSocketVersion": "5.5.2",
                "rpcVersion": 1,
            },
        }
        if self.require_auth:
            hello["d"]["authentication"] = {"challenge": challenge, "salt": salt}
        self._send_json(conn, hello)

        identify = self._recv_json(conn)
        if identify is None or identify.get("op") != 1:
            self.error = AssertionError(f"bad Identify: {identify}")
            return
        if self.require_auth:
            secret = base64.b64encode(
                hashlib.sha256((self.password + salt).encode()).digest()
            ).decode()
            expected = base64.b64encode(
                hashlib.sha256((secret + challenge).encode()).digest()
            ).decode()
            self.auth_ok = identify["d"].get("authentication") == expected
            if not self.auth_ok:
                self._send_close(conn, 4009)
                return
        self._send_json(conn, {"op": 2, "d": {"negotiatedRpcVersion": 1}})

        while True:
            message = self._recv_json(conn)
            if message is None:
                return
            if message.get("op") != 6:
                continue
            request_type = message["d"]["requestType"]
            request_id = message["d"]["requestId"]
            self.requests.append(request_type)

            if request_type in ("GetRecordStatus", "GetStreamStatus"):
                if self.refuse_status:
                    self._respond(
                        conn, request_type, request_id, None,
                        result=False, code=204, comment="Unsupported request type",
                    )
                else:
                    active = (self.record_active if request_type == "GetRecordStatus"
                              else self.stream_active)
                    self._respond(conn, request_type, request_id, {"outputActive": active})
            elif request_type == "GetReplayBufferStatus":
                self._respond(conn, request_type, request_id, {"outputActive": self.buffer_active})
            elif request_type == "StopReplayBuffer":
                if self.stop_delay:
                    time.sleep(self.stop_delay)
                if not self.keep_buffer_active:
                    self.buffer_active = False
                self._respond(conn, request_type, request_id, {})
            elif request_type == "StartReplayBuffer":
                self.buffer_active = True
                self._respond(conn, request_type, request_id, {})
            elif request_type == "SaveReplayBuffer":
                if self.refuse_save:
                    self._respond(
                        conn,
                        request_type,
                        request_id,
                        None,
                        result=False,
                        code=501,
                        comment="Replay buffer is not active",
                    )
                else:
                    self._respond(conn, request_type, request_id, {})
            else:
                self._respond(
                    conn, request_type, request_id, None,
                    result=False, code=204, comment="Unknown request type",
                )

    def _handshake(self, conn: socket.socket) -> str:
        head = b""
        while b"\r\n\r\n" not in head:
            chunk = conn.recv(4096)
            if not chunk:
                raise AssertionError("client hung up during handshake")
            head += chunk
        lines = head.split(b"\r\n")
        headers = {}
        for line in lines[1:]:
            if b":" in line:
                name, _, value = line.partition(b":")
                headers[name.strip().lower()] = value.strip()
        key = headers[b"sec-websocket-key"].decode()
        accept = base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()
        conn.sendall(
            (
                "HTTP/1.1 101 Switching Protocols\r\n"
                "Upgrade: websocket\r\n"
                "Connection: Upgrade\r\n"
                f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
            ).encode()
        )
        return key

    def _respond(self, conn, request_type, request_id, data, result=True, code=100, comment=None):
        status = {"result": result, "code": code}
        if comment:
            status["comment"] = comment
        payload = {
            "op": 7,
            "d": {
                "requestType": request_type,
                "requestId": request_id,
                "requestStatus": status,
            },
        }
        if data is not None:
            payload["d"]["responseData"] = data
        self._send_json(conn, payload)

    def _send_json(self, conn, obj) -> None:
        self._send_frame(conn, 0x1, json.dumps(obj).encode())

    def _send_frame(self, conn, opcode: int, payload: bytes = b"") -> None:
        header = bytearray([0x80 | opcode])
        length = len(payload)
        if length < 126:
            header.append(length)
        elif length < 65536:
            header.append(126)
            header += struct.pack("!H", length)
        else:
            header.append(127)
            header += struct.pack("!Q", length)
        conn.sendall(bytes(header) + payload)

    def _send_close(self, conn, code: int) -> None:
        self._send_frame(conn, 0x8, struct.pack("!H", code))

    def _recv_json(self, conn):
        chunks = []
        while True:
            try:
                first, second = self._read_exact(conn, 2)
            except ConnectionError:
                return None
            fin = first & 0x80
            opcode = first & 0x0F
            length = second & 0x7F
            if length == 126:
                length = struct.unpack("!H", self._read_exact(conn, 2))[0]
            elif length == 127:
                length = struct.unpack("!Q", self._read_exact(conn, 8))[0]
            mask = self._read_exact(conn, 4) if second & 0x80 else b"\x00\x00\x00\x00"
            payload = xor(self._read_exact(conn, length), mask) if length else b""
            if opcode == 0x8:
                return None
            if opcode == 0x9:  # ping
                self._send_frame(conn, 0xA, payload)
                continue
            chunks.append(payload)
            if fin:
                return json.loads(b"".join(chunks).decode())

    @staticmethod
    def _read_exact(conn: socket.socket, count: int) -> bytes:
        buf = b""
        while len(buf) < count:
            chunk = conn.recv(count - len(buf))
            if not chunk:
                raise ConnectionError("peer closed")
            buf += chunk
        return buf


# -- tests -------------------------------------------------------------------
results: list[tuple[bool, str]] = []


def check(name: str, ok: bool, detail: str = "") -> None:
    results.append((ok, name))
    print(("PASS  " if ok else "FAIL  ") + name + (f"  [{detail}]" if detail and not ok else ""))


def test_auth_roundtrip() -> None:
    with MockOBS() as mock:
        with OBSClient(port=mock.port, password=PASSWORD) as obs:
            status = obs.request("GetReplayBufferStatus")
        check("auth round trip", mock.auth_ok is True and status.get("outputActive") is True,
              f"auth_ok={mock.auth_ok} status={status} err={mock.error}")


def test_wrong_password() -> None:
    with MockOBS() as mock:
        try:
            with OBSClient(port=mock.port, password="wrong") as obs:
                obs.request("GetReplayBufferStatus")
            check("wrong password is rejected", False, "client believed it was connected")
        except OBSWebSocketError as exc:
            check("wrong password is rejected", mock.auth_ok is False, str(exc))


def test_no_auth() -> None:
    with MockOBS(require_auth=False) as mock:
        with OBSClient(port=mock.port, password=None) as obs:
            obs.request("GetReplayBufferStatus")
        check("server without password", mock.auth_ok is None and not mock.requests == [],
              f"requests={mock.requests}")


def run_cli(port: int, *extra: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, os.path.join(ROOT, "save_clip.py"), "--port", str(port),
         "--password", PASSWORD, *extra],
        capture_output=True, text=True, timeout=20,
    )


def test_cli_saves() -> None:
    with MockOBS() as mock:
        proc = run_cli(mock.port)
    ok = (
        proc.returncode == 0
        and "Clip saved." in proc.stdout
        and mock.requests == ["GetReplayBufferStatus", "SaveReplayBuffer"]
    )
    check("save_clip.py saves a clip", ok, f"rc={proc.returncode} out={proc.stdout!r} err={proc.stderr!r}")


def test_cli_refusal() -> None:
    with MockOBS(buffer_active=False, refuse_save=True) as mock:
        proc = run_cli(mock.port)
    ok = (
        proc.returncode == 2
        and "not running" in proc.stdout
        and "Replay buffer is not active" in proc.stdout
    )
    check("save_clip.py reports a refused save", ok, f"rc={proc.returncode} out={proc.stdout!r}")


def test_cli_unreachable() -> None:
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    proc = run_cli(port)
    ok = proc.returncode == 1 and "Enable WebSocket server" in proc.stdout
    check("save_clip.py explains a closed port", ok, f"rc={proc.returncode} out={proc.stdout!r}")


if __name__ == "__main__":
    test_auth_roundtrip()
    test_wrong_password()
    test_no_auth()
    test_cli_saves()
    test_cli_refusal()
    test_cli_unreachable()
    failed = [name for ok, name in results if not ok]
    print(f"\n{len(results) - len(failed)}/{len(results)} passed")
    sys.exit(1 if failed else 0)
