#!/usr/bin/env python3
"""VOIDLINK v3 — stdlib-only WebSocket <-> stdio binary pipe (websocat -b -E -q equivalent).

Usage: VL_WS_BASIC=<base64 user:pass> python3 ws_client.py <wss://host/path>

No third-party modules: only ssl/socket/select. Credentials are read from the
environment so they never appear in argv or on disk. Binary frames are written to
stdout; diagnostics go to stderr only when VL_WS_DEBUG=1.

Environment:
  VL_WS_BASIC        base64("user:password") for `Authorization: Basic`
  VL_WS_SESSION_KEY  X-Session-API-Key header (agent-server direct mode)
  VL_WS_DETACH_KEY   "1" -> Ctrl-] (0x1d) closes locally with exit 130
  VL_WS_CLOSE_ON_EOF "1" -> close the peer when stdin ends (tunnel mode default off)
  VL_WS_DEBUG        "1" -> verbose handshake/frame logging on stderr
"""

import base64
import errno
import os
import select
import socket
import ssl
import struct
import sys
import threading
import time
from urllib.parse import urlsplit

GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
OP_CONT, OP_TEXT, OP_BIN, OP_CLOSE, OP_PING, OP_PONG = 0x0, 0x1, 0x2, 0x8, 0x9, 0xA
DETACH = 0x1D
CHUNK = 128

DEBUG = os.environ.get("VL_WS_DEBUG") == "1"


def log(msg):
    if DEBUG:
        sys.stderr.write("ws_client: %s\n" % msg)
        sys.stderr.flush()


def fail(msg, code=1):
    sys.stderr.write("ws_client: %s\n" % msg)
    sys.stderr.flush()
    sys.exit(code)


def connect(url, timeout=30):
    parts = urlsplit(url)
    if parts.scheme not in ("ws", "wss"):
        fail("only ws:// and wss:// URLs are supported (got %r)" % url, 2)
    host = parts.hostname or ""
    port = parts.port or (443 if parts.scheme == "wss" else 80)
    path = parts.path or "/"
    if parts.query:
        path += "?" + parts.query

    sock = socket.create_connection((host, port), timeout=timeout)
    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    if parts.scheme == "wss":
        ctx = ssl.create_default_context()
        sock = ctx.wrap_socket(sock, server_hostname=host)

    key = base64.b64encode(os.urandom(16)).decode()
    headers = [
        "GET %s HTTP/1.1" % path,
        "Host: %s" % (host if port in (80, 443) else "%s:%d" % (host, port)),
        "Upgrade: websocket",
        "Connection: Upgrade",
        "Sec-WebSocket-Key: %s" % key,
        "Sec-WebSocket-Version: 13",
        "User-Agent: VOIDLINK/3",
    ]
    basic = os.environ.get("VL_WS_BASIC")
    session = os.environ.get("VL_WS_SESSION_KEY")
    if basic:
        headers.append("Authorization: Basic %s" % basic)
    elif session:
        headers.append("X-Session-API-Key: %s" % session)
    request = ("\r\n".join(headers) + "\r\n\r\n").encode()
    sock.sendall(request)

    buf = b""
    while b"\r\n\r\n" not in buf:
        data = sock.recv(4096)
        if not data:
            fail("connection closed during WebSocket handshake")
        buf += data
        if len(buf) > 65536:
            fail("handshake response too large")
    head, rest = buf.split(b"\r\n\r\n", 1)
    status_line = head.split(b"\r\n", 1)[0].decode("latin-1")
    try:
        code = int(status_line.split()[1])
    except (IndexError, ValueError):
        fail("malformed handshake response: %r" % status_line)
    if code != 101:
        reason = status_line
        for line in head.split(b"\r\n")[1:]:
            if line.lower().startswith(b"www-authenticate:"):
                reason += " (%s)" % line.decode("latin-1")
        fail("WebSocket handshake rejected: %s" % reason, 3)
    log("handshake ok: %s" % status_line)
    return sock, rest


def send_frame(sock, opcode, payload):
    header = bytearray()
    header.append(0x80 | opcode)
    n = len(payload)
    if n < 126:
        header.append(0x80 | n)
    elif n < 65536:
        header.append(0x80 | 126)
        header += struct.pack("!H", n)
    else:
        header.append(0x80 | 127)
        header += struct.pack("!Q", n)
    mask = os.urandom(4)
    header += mask
    masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    sock.sendall(bytes(header) + masked)


def recv_exact(sock, n, pre):
    """Read exactly n bytes, consuming from the leftover handshake buffer first."""
    if len(pre) >= n:
        return pre[:n], pre[n:]
    parts = [pre]
    got = len(pre)
    while got < n:
        data = sock.recv(n - got)
        if not data:
            raise ConnectionError("socket closed")
        parts.append(data)
        got += len(data)
    out = b"".join(parts)
    return out[:n], out[n:]


def read_frame(sock, pre):
    head, pre = recv_exact(sock, 2, pre)
    b0, b1 = head[0], head[1]
    fin = bool(b0 & 0x80)
    opcode = b0 & 0x0F
    masked = bool(b1 & 0x80)
    length = b1 & 0x7F
    if length == 126:
        ext, pre = recv_exact(sock, 2, pre)
        length = struct.unpack("!H", ext)[0]
    elif length == 127:
        ext, pre = recv_exact(sock, 8, pre)
        length = struct.unpack("!Q", ext)[0]
    if length > 8 * 1024 * 1024:
        raise ConnectionError("frame too large: %d" % length)
    mask = b""
    if masked:
        mask, pre = recv_exact(sock, 4, pre)
    payload, pre = recv_exact(sock, length, pre)
    if masked:
        payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    return fin, opcode, payload, pre


def main():
    if len(sys.argv) < 2:
        fail("usage: ws_client.py <ws(s)://url>", 2)
    url = sys.argv[1]
    detach = os.environ.get("VL_WS_DETACH_KEY") == "1"
    close_on_eof = os.environ.get("VL_WS_CLOSE_ON_EOF") == "1"

    sock, pre = connect(url)
    sock.setblocking(False)

    stop = threading.Event()
    close_sent = threading.Event()

    def pump_stdin():
        stdin_fd = sys.stdin.fileno()
        pending = b""
        while not stop.is_set():
            try:
                ready, _, _ = select.select([stdin_fd], [], [], 0.2)
            except (OSError, ValueError):
                break
            if not ready:
                continue
            try:
                chunk = os.read(stdin_fd, CHUNK)
            except OSError as exc:
                if exc.errno == errno.EINTR:
                    continue
                break
            if not chunk:
                if close_on_eof and not close_sent.is_set():
                    close_sent.set()
                    try:
                        send_frame(sock, OP_CLOSE, struct.pack("!H", 1000))
                    except OSError:
                        pass
                break
            if detach and DETACH in chunk:
                pending = chunk.split(bytes([DETACH]))[0]
                if pending:
                    try:
                        send_frame(sock, OP_BIN, pending)
                    except OSError:
                        pass
                stop.set()
                os._exit(130)
            try:
                send_frame(sock, OP_BIN, chunk)
            except OSError:
                break
        stop.set()

    threading.Thread(target=pump_stdin, daemon=True).start()

    out_fd = sys.stdout.fileno()
    buf = pre
    fragments = b""
    frag_op = None
    try:
        while not stop.is_set():
            try:
                ready, _, _ = select.select([sock], [], [], 0.2)
            except (OSError, ValueError):
                break
            if not ready:
                continue
            fin, opcode, payload, buf = read_frame(sock, buf)
            if opcode == OP_BIN or opcode == OP_TEXT:
                if fin:
                    data = payload
                else:
                    fragments, frag_op = payload, opcode
                    continue
            elif opcode == OP_CONT:
                fragments += payload
                if not fin:
                    continue
                data = fragments
                fragments = b""
            elif opcode == OP_PING:
                send_frame(sock, OP_PONG, payload)
                continue
            elif opcode == OP_PONG:
                continue
            elif opcode == OP_CLOSE:
                log("peer closed the stream")
                break
            else:
                continue
            if data:
                os.write(out_fd, data)
    except (ConnectionError, ssl.SSLError, OSError) as exc:
        log("stream error: %s" % exc)
    finally:
        stop.set()
        try:
            sock.close()
        except OSError:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
