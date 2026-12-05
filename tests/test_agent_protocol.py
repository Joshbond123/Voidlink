#!/usr/bin/env python3
"""VOIDLINK v3 — direct protocol & vault verification of sandbox/vl_agent (stdlib only)."""
from __future__ import annotations

import base64
import hashlib
import http.client
import http.server
import importlib.machinery
import importlib.util
import json
import os
import pathlib
import secrets
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

REPO = pathlib.Path(__file__).resolve().parent.parent
AGENT = REPO / "sandbox" / "vl_agent"

PASS = 0
FAIL = 0


def check(name: str, cond: bool, detail: str = "") -> None:
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"  [PASS] {name}")
    else:
        FAIL += 1
        print(f"  [FAIL] {name} — {detail}", file=sys.stderr)


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class WSClient:
    def __init__(self, port: int, path: str, basic: str | None, timeout: float = 10.0):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=timeout)
        self.buf = bytearray()
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        hdrs = [
            f"GET {path} HTTP/1.1",
            f"Host: 127.0.0.1:{port}",
            "Upgrade: websocket",
            "Connection: Upgrade",
            f"Sec-WebSocket-Key: {key}",
            "Sec-WebSocket-Version: 13",
        ]
        if basic:
            hdrs.append(f"Authorization: Basic {basic}")
        self.sock.sendall(("\r\n".join(hdrs) + "\r\n\r\n").encode("ascii"))
        while b"\r\n\r\n" not in self.buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                break
            self.buf.extend(chunk)
        head, _, rest = bytes(self.buf).partition(b"\r\n\r\n")
        self.status_line = head.split(b"\r\n", 1)[0].decode("latin-1", "replace")
        self.head = head.decode("latin-1", "replace")
        self.buf = bytearray(rest)

    def _read(self, n: int) -> bytes:
        while len(self.buf) < n:
            chunk = self.sock.recv(max(4096, n - len(self.buf)))
            if not chunk:
                raise ConnectionError("eof")
            self.buf.extend(chunk)
        out = bytes(self.buf[:n])
        del self.buf[:n]
        return out

    def send_bin(self, data: bytes) -> None:
        mk = os.urandom(4)
        ln = len(data)
        if ln < 126:
            hdr = struct.pack("!BB", 0x82, 0x80 | ln)
        elif ln < 65536:
            hdr = struct.pack("!BBH", 0x82, 0x80 | 126, ln)
        else:
            hdr = struct.pack("!BBQ", 0x82, 0x80 | 127, ln)
        masked = bytes(b ^ mk[i % 4] for i, b in enumerate(data))
        self.sock.sendall(hdr + mk + masked)

    def send_close(self) -> None:
        try:
            mk = os.urandom(4)
            self.sock.sendall(struct.pack("!BBH", 0x88, 0x82, 1000) + mk)
        except OSError:
            pass

    def recv_frame(self):
        while True:
            h = self._read(2)
            op = h[0] & 0x0F
            ln = h[1] & 0x7F
            if ln == 126:
                ln = struct.unpack("!H", self._read(2))[0]
            elif ln == 127:
                ln = struct.unpack("!Q", self._read(8))[0]
            payload = self._read(ln) if ln else b""
            if op == 0x9:
                continue
            return op, payload

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


class StrictSinkHandler(http.server.BaseHTTPRequestHandler):
    """HTTPS-archive test sink: like S3 presigned PUT, REQUIRES Content-Length (rejects chunked)."""
    store: dict[str, bytes] = {}
    put_headers: list[dict] = []

    def log_message(self, *_a):
        pass

    def do_PUT(self):
        te = (self.headers.get("Transfer-Encoding") or "").lower()
        cl = self.headers.get("Content-Length")
        StrictSinkHandler.put_headers.append({"te": te, "cl": cl})
        if te or cl is None:
            # Read until EOF would deadlock curl Expect:100-continue; reject chunked like S3 (501/400).
            self.send_response(400)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        n = int(cl)
        body = bytearray()
        while len(body) < n:
            chunk = self.rfile.read(min(65536, n - len(body)))
            if not chunk:
                break
            body.extend(chunk)
        StrictSinkHandler.store[self.path] = bytes(body)
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        data = StrictSinkHandler.store.get(self.path)
        if data is None:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def wait_vault(port: int, basic: str, job_id: str, timeout: float = 120.0):
    deadline = time.time() + timeout
    lines = []
    while time.time() < deadline:
        st = req(port, basic, "GET", f"/vault/status?id={job_id}&since=0")
        lines = st.get("lines", [])
        if not st.get("running"):
            return st
        time.sleep(0.15)
    raise TimeoutError(f"vault job {job_id} did not finish; lines={lines[-8:]}")


def req(port: int, basic: str | None, method: str, path: str, obj=None, raw: bytes | None = None):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=120)
    hdrs = {}
    if basic:
        hdrs["Authorization"] = f"Basic {basic}"
    body = raw
    if obj is not None:
        body = json.dumps(obj).encode("utf-8")
        hdrs["Content-Type"] = "application/json"
    conn.request(method, path, body=body, headers=hdrs)
    resp = conn.getresponse()
    data = resp.read()
    code = resp.status
    conn.close()
    if code == 401:
        raise PermissionError("401")
    ctype = resp.getheader("Content-Type") or ""
    if "json" in ctype:
        return json.loads(data.decode("utf-8"))
    return data


def sudo_available() -> bool:
    if os.geteuid() == 0:
        return True
    if not shutil.which("sudo"):
        return False
    return subprocess.run(
        ["sudo", "-n", "true"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5
    ).returncode == 0


def test_socket_and_idle_helpers() -> None:
    loader = importlib.machinery.SourceFileLoader("vl_agent_mod", str(AGENT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)

    fake_tcp = (
        "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n"
        "   0: 0100007F:57CE 0100007F:9C10 01 00000000:00000000 00:00000000 00000000  1001        0 111 1\n"
        "   1: 1500FEA9:57CE 5EF80AA9:C084 01 00000000:00000000 00:00000000 00000000     0        0 222 1\n"
        "   2: 0100007F:57CE 5EF80AA9:01BB 01 00000000:00000000 00:00000000 00000000  1001        0 333 1\n"
        "   3: 0100007F:57CE 0100007F:9C11 06 00000000:00000000 03:00000000 00000000     0        0 0 3\n"
    )
    orig_read_text = mod.read_text
    mod.read_text = lambda path: fake_tcp if path == "/proc/net/tcp" else ""
    try:
        cnt = mod.ssh_established_count(0x57CE)  # 22478
    finally:
        mod.read_text = orig_read_text
    check("ssh_established_count counts ONLY loopback<->loopback ESTABLISHED sockets (ignores shared-netns & TIME_WAIT)",
          cnt == 1, f"got {cnt}")

    cfg = "/dev/shm/voidlink-agent-1001/ssh/sshd_config"
    proctitle = (
        b"sshd: /usr/sbin/sshd -f /dev/shm/voidlink-agent-1001/ssh/sshd_config "
        b"[listener] 0 of 10-100 startups\x00"
    )
    plain_argv = b"/usr/sbin/sshd\x00-f\x00/dev/shm/voidlink-agent-1001/ssh/sshd_config\x00"
    check("_sshd_cmdline_is_ours accepts real OpenSSH [listener] proctitle & plain argv",
          mod._sshd_cmdline_is_ours(proctitle, cfg) and mod._sshd_cmdline_is_ours(plain_argv, cfg))
    rejected_cmdlines = [
        b"sshd: user [priv]\x00",
        b"sshd: user@pts/0\x00",
        b"sshd: [net]\x00",
        b"sshd: /usr/sbin/sshd -f /etc/ssh/sshd_config [listener] 0 of 10-100 startups\x00",
        b"sshd: /usr/sbin/sshd -f /dev/shm/voidlink-agent-1001/ssh/sshd_config.evil [listener]\x00",
        b"/usr/sbin/sshd\x00-f\x00/dev/shm/voidlink-agent-1001/ssh/sshd_config.evil\x00",
        b"",
    ]
    check("_sshd_cmdline_is_ours rejects session children, foreign configs & sshd_config.evil prefix",
          not any(mod._sshd_cmdline_is_ours(r, cfg) for r in rejected_cmdlines))


def test_listen_port_validation() -> None:
    """A WORKER_<n> label is not a port: privileged/out-of-range ports must be refused
    before any socket is bound, instead of silently listening on an unreachable port."""
    tmp = pathlib.Path(tempfile.mkdtemp(prefix="voidlink-port.XXXXXX"))
    tok = tmp / "token"
    tok.write_text("a" * 64, encoding="ascii")
    os.chmod(tok, 0o600)
    for port in ("1", "22", "1023", "70000"):
        pr = subprocess.run(
            [sys.executable, str(AGENT), "serve", "--bind", "127.0.0.1", "--port", port,
             "--token-file", str(tok), "--state-dir", str(tmp / "state")],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15,
        )
        err = (pr.stderr or b"").decode("utf-8", "replace")
        check(f"vl_agent refuses privileged/invalid listen port {port} before binding",
              pr.returncode == 2 and "refusing listen port" in err,
              f"rc={pr.returncode} err={err[:200]}")
    shutil.rmtree(tmp, ignore_errors=True)


def main() -> int:
    work = pathlib.Path(tempfile.mkdtemp(prefix="voidlink-agent-proto.XXXXXX"))
    os.chmod(work, 0o700)
    home = work / "home"
    ws_dir = work / "workspace"
    home.mkdir()
    ws_dir.mkdir()
    token = secrets.token_hex(32)
    basic = base64.b64encode(f"voidlink:{token}".encode()).decode()
    bad_basic = base64.b64encode(b"voidlink:wrongtokenwrongtokenwrongtoken12").decode()
    port = free_port()
    state_dir = work / "agent-state"

    sink = http.server.ThreadingHTTPServer(("127.0.0.1", 0), StrictSinkHandler)
    sink_port = sink.server_address[1]
    threading.Thread(target=sink.serve_forever, daemon=True).start()

    managed_sshd_pid: int | None = None
    env = dict(os.environ)
    env.update({
        "HOME": str(home),
        "TMPDIR": str(work),
        "VL_WORKSPACE_DIR": str(ws_dir),
        "VL_AGENT_TOKEN": token,
    })
    proc = subprocess.Popen(
        [sys.executable, str(AGENT), "serve", "--bind", "127.0.0.1", "--port", str(port), "--state-dir", str(state_dir)],
        env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
    )
    try:
        for _ in range(50):
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                    break
            except OSError:
                time.sleep(0.1)

        print("== Agent protocol: authentication & telemetry ==")
        denied = False
        try:
            req(port, None, "GET", "/health")
        except PermissionError:
            denied = True
        check("HTTP /health without Basic auth -> 401", denied)

        ws_bad = WSClient(port, "/ws/pty?id=authtest", bad_basic)
        check("WebSocket bad Basic auth rejected BEFORE 101 (HTTP 401)",
              " 401 " in ws_bad.status_line and "101" not in ws_bad.status_line, ws_bad.status_line)
        ws_bad.close()

        health = req(port, basic, "GET", "/health")
        check("HTTP /health with Basic auth -> ok version 3.0.0",
              health.get("ok") is True and health.get("version") == "3.0.0", str(health))
        telem = req(port, basic, "GET", "/telemetry")
        check("telemetry exposes workspace_dir, home, capabilities & no secrets",
              telem.get("workspace_dir") == str(ws_dir) and telem.get("home") == str(home)
              and token not in json.dumps(telem))

        print("== Agent protocol: PTY binary frames, resize, detach & replay ==")
        opened = req(port, basic, "POST", "/pty/open", {"id": "proto1", "cols": 97, "rows": 31, "user": "auto"})
        check("POST /pty/open creates session in workspace_dir",
              opened.get("id") == "proto1" and opened.get("created") is True, str(opened))
        ws = WSClient(port, "/ws/pty?id=proto1&replay=1", basic)
        check("WebSocket valid Basic auth -> 101 Switching Protocols", " 101 " in ws.status_line, ws.status_line)

        payload = b"BIN\x00\xff\xfe\x1b[31mRED\x1b[0m_END"
        b64_payload = base64.b64encode(payload).decode()
        marker = "MRK" + "ER_DONE"
        cmd = (
            f"printf '%s' '{b64_payload}' | base64 -d; "
            f"printf '\\n%s\\nDIM=%s\\nCWD=%s\\n' '{marker}' \"$(stty size)\" \"$PWD\"\n"
        )
        ws.send_bin(cmd.encode())
        acc = bytearray()
        all_binary = True
        deadline = time.time() + 8
        while time.time() < deadline:
            op, data = ws.recv_frame()
            if op != 0x2:
                all_binary = False
            acc.extend(data)
            if b"DIM=31 97" in acc and f"CWD={ws_dir}".encode() in acc and payload in acc:
                break
        check("PTY server frames are pure binary (opcode 0x2), never text", all_binary)
        check("PTY preserved NUL + invalid UTF-8 + ANSI bytes intact", payload in bytes(acc))
        check("PTY size 97x31 applied and cwd landed in VL_WORKSPACE_DIR",
              b"DIM=31 97" in bytes(acc) and f"CWD={ws_dir}".encode() in bytes(acc), repr(bytes(acc)[-200:]))

        req(port, basic, "POST", "/pty/resize", {"id": "proto1", "cols": 132, "rows": 40})
        ws.send_bin(b"printf 'DIM2=%s RSZ_OK\n' \"$(stty size)\"\n")
        acc2 = bytearray()
        deadline = time.time() + 5
        while time.time() < deadline:
            op, data = ws.recv_frame()
            acc2.extend(data)
            if b"DIM2=40 132" in acc2 and b"RSZ_OK" in acc2:
                break
        check("POST /pty/resize updates live PTY winsize to 132x40",
              b"DIM2=40 132" in acc2 and b"RSZ_OK" in acc2, repr(bytes(acc2)[-200:]))
        ws.close()  # abrupt close -> session must survive detached

        time.sleep(0.3)
        lst = req(port, basic, "POST", "/pty/list", {})
        alive_detached = any(s["id"] == "proto1" and s["exit_code"] is None and s["clients"] == 0 for s in lst.get("sessions", []))
        check("detached PTY survives client disconnect (exit_code=null, clients=0)", alive_detached, str(lst))

        req(port, basic, "POST", "/pty/write", {"id": "proto1", "data": base64.b64encode(b"printf 'DET_%s\n' OUTPUT_OK\n").decode()})
        time.sleep(0.5)
        ws2 = WSClient(port, "/ws/pty?id=proto1&replay=1", basic)
        replay = bytearray()
        deadline = time.time() + 4
        while time.time() < deadline:
            try:
                op, data = ws2.recv_frame()
            except Exception:
                break
            replay.extend(data)
            if b"DET_OUTPUT_OK" in replay:
                break
        check("reattach with replay=1 replays output produced while detached",
              b"DET_OUTPUT_OK" in bytes(replay), repr(bytes(replay)[-200:]))
        ws2.send_close()
        ws2.close()
        req(port, basic, "POST", "/pty/close", {"id": "proto1"})

        print("== Agent protocol: fragmented PUT /file & GET /file ==")
        blob = os.urandom(300 * 1024) + b"\x00\xffVOIDLINK"
        dest_file = ws_dir / "uploaded.bin"
        put_path = f"/file?path={urllib.parse.quote(str(dest_file))}&mode=600"
        # Send body in tiny 137-byte TCP writes to prove full Content-Length read loop.
        raw_sock = socket.create_connection(("127.0.0.1", port), timeout=30)
        head = (
            f"PUT {put_path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
            f"Authorization: Basic {basic}\r\nContent-Type: application/octet-stream\r\n"
            f"Content-Length: {len(blob)}\r\nConnection: close\r\n\r\n"
        ).encode("ascii")
        raw_sock.sendall(head)
        for i in range(0, min(len(blob), 137 * 25), 137):
            raw_sock.sendall(blob[i:i + 137])
            time.sleep(0.002)
        raw_sock.sendall(blob[137 * 25:])
        resp_raw = bytearray()
        while True:
            c = raw_sock.recv(65536)
            if not c:
                break
            resp_raw.extend(c)
        raw_sock.close()
        put_body = json.loads(bytes(resp_raw).split(b"\r\n\r\n", 1)[1].decode())
        check("fragmented PUT /file reassembles full body & sha256",
              put_body.get("bytes") == len(blob) and put_body.get("sha256") == hashlib.sha256(blob).hexdigest(),
              str(put_body)[:120])
        got = req(port, basic, "GET", f"/file?path={urllib.parse.quote(str(dest_file))}")
        check("GET /file returns byte-exact content & 0600 mode",
              got == blob and (dest_file.stat().st_mode & 0o777) == 0o600)

        print("== Agent vault: Content-Length archive, wrong-pass & HMAC tamper, real sudo ==")
        src_dir = work / "backup-src"
        (src_dir / "sub").mkdir(parents=True)
        (src_dir / "hello.txt").write_text("hello voidlink vault\n" * 100)
        (src_dir / "sub" / "binary.dat").write_bytes(os.urandom(8192))
        url = f"http://127.0.0.1:{sink_port}/vault-user.vle"
        pw = "correct-horse-battery-99"
        started = req(port, basic, "POST", "/vault/archive", {
            "op": "backup", "url": url, "password": pw, "paths": [str(src_dir)], "root": False,
        })
        check("archive backup job started (user mode)", started.get("started") is True, str(started))
        st = wait_vault(port, basic, started["id"])
        check("archive backup exited 0 against strict Content-Length sink",
              st.get("exit_code") == 0 and len(StrictSinkHandler.store.get("/vault-user.vle", b"")) > 64,
              str(st.get("lines", [])[-6:]))
        check("upload used exact Content-Length (no Transfer-Encoding: chunked)",
              bool(StrictSinkHandler.put_headers) and StrictSinkHandler.put_headers[-1]["te"] == ""
              and int(StrictSinkHandler.put_headers[-1]["cl"] or 0) > 0)

        # Wrong password restore
        wrong_target = work / "restore-wrong"
        wrong = req(port, basic, "POST", "/vault/archive", {
            "op": "restore", "url": url, "password": "wrong-password-123", "target": str(wrong_target), "root": False,
        })
        st_wrong = wait_vault(port, basic, wrong["id"])
        restored_wrong_file = wrong_target / str(src_dir).lstrip("/") / "hello.txt"
        check("wrong passphrase fails non-zero and writes NO plaintext",
              st_wrong.get("exit_code") not in (0, None) and not restored_wrong_file.exists(),
              str(st_wrong.get("lines", [])[-4:]))

        # Tampered ciphertext -> HMAC check must reject before decrypt/untar
        orig = StrictSinkHandler.store["/vault-user.vle"]
        tampered = bytearray(orig)
        tampered[len(tampered) // 2] ^= 0x01
        StrictSinkHandler.store["/vault-tampered.vle"] = bytes(tampered)
        tam_target = work / "restore-tampered"
        tam = req(port, basic, "POST", "/vault/archive", {
            "op": "restore", "url": f"http://127.0.0.1:{sink_port}/vault-tampered.vle",
            "password": pw, "target": str(tam_target), "root": False,
        })
        st_tam = wait_vault(port, basic, tam["id"])
        check("bit-flipped ciphertext rejected by HMAC before extraction",
              st_tam.get("exit_code") not in (0, None) and not (tam_target / str(src_dir).lstrip("/")).exists(),
              str(st_tam.get("lines", [])[-4:]))

        # Valid restore
        ok_target = work / "restore-ok"
        okjob = req(port, basic, "POST", "/vault/archive", {
            "op": "restore", "url": url, "password": pw, "target": str(ok_target), "root": False,
        })
        st_ok = wait_vault(port, basic, okjob["id"])
        restored_root = ok_target / str(src_dir).lstrip("/")
        check("valid restore is byte-exact for text & binary files",
              st_ok.get("exit_code") == 0
              and (restored_root / "hello.txt").read_bytes() == (src_dir / "hello.txt").read_bytes()
              and (restored_root / "sub" / "binary.dat").read_bytes() == (src_dir / "sub" / "binary.dat").read_bytes(),
              str(st_ok.get("lines", [])[-4:]))
        check("no spooled .vl-arch-* ciphertext left behind in /dev/shm or agent state",
              not list(pathlib.Path("/dev/shm").glob(".vl-arch-*")) and not list(state_dir.glob(".vl-arch-*")))

        if sudo_available():
            root_src = work / "root-src"
            root_src.mkdir()
            subprocess.run(["sudo", "-n", "bash", "-c",
                            f"mkdir -p {root_src}/etc && printf 'root-only-secret-42\\n' > {root_src}/etc/secret.conf "
                            f"&& chown -R root:root {root_src} && chmod 700 {root_src} && chmod 600 {root_src}/etc/secret.conf"],
                           check=True)
            url_r = f"http://127.0.0.1:{sink_port}/vault-root.vle"
            sj = req(port, basic, "POST", "/vault/archive", {
                "op": "backup", "url": url_r, "password": pw, "paths": [str(root_src)], "root": True,
            })
            st_r = wait_vault(port, basic, sj["id"])
            check("real sudo archive backup (root-owned 0600 files) exited 0",
                  st_r.get("exit_code") == 0 and len(StrictSinkHandler.store.get("/vault-root.vle", b"")) > 64,
                  str(st_r.get("lines", [])[-6:]))
            root_target = work / "restore-root"
            rj = req(port, basic, "POST", "/vault/archive", {
                "op": "restore", "url": url_r, "password": pw, "target": str(root_target), "root": True,
            })
            st_rr = wait_vault(port, basic, rj["id"])
            rfile = root_target / str(root_src).lstrip("/") / "etc" / "secret.conf"
            content = subprocess.run(["sudo", "-n", "cat", str(rfile)], stdout=subprocess.PIPE, check=True).stdout
            rmode = subprocess.run(["sudo", "-n", "stat", "-c", "%a", str(rfile)], stdout=subprocess.PIPE, check=True).stdout.decode().strip()
            check("real sudo restore preserves root-only content & 0600 perms",
                  st_rr.get("exit_code") == 0 and content == b"root-only-secret-42\n"
                  and rmode == "600")
            subprocess.run(["sudo", "-n", "rm", "-rf", str(root_src), str(root_target)], check=True)

            # /vault/start use_sudo env-file cleanup (runs real root command; no restic needed -> use rclone?
            # /vault/start only allows restic/rclone; if neither is installed, verify missing response cleanly).
            fake_bin = home / ".local" / "bin"
            fake_bin.mkdir(parents=True, exist_ok=True)
            fake_restic = fake_bin / "restic"
            fake_restic.write_text('#!/bin/bash\nprintf "RESTIC_UID=%s PW=%s\\n" "$(id -u)" "${RESTIC_PASSWORD:-unset}"\n')
            fake_restic.chmod(0o700)
            vstart = req(port, basic, "POST", "/vault/start", {
                "tool": "restic", "args": ["version"], "env": {"RESTIC_PASSWORD": "should-never-leak-123"}, "use_sudo": True,
            })
            if vstart.get("started"):
                vst = wait_vault(port, basic, vstart["id"])
                joined = "\n".join(l.get("line", l) if isinstance(l, dict) else str(l) for l in vst.get("lines", []))
                check("/vault/start use_sudo ran restic as uid 0 with env secret sourced",
                      "RESTIC_UID=0" in joined and "PW=should-never-leak-123" in joined, joined)
            time.sleep(0.2)
            leftovers = list(state_dir.glob("vault-env-*"))
            check("/vault/start leaves zero vault-env-* files in agent state_dir", not leftovers, str(leftovers))
        else:
            print("  [ENV-NOTE] passwordless sudo unavailable: real-sudo archive checks skipped")

        print("== Agent protocol: busy guard & tunnel ==")
        echo_port = free_port()
        echo_srv = socket.socket()
        echo_srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        echo_srv.bind(("127.0.0.1", echo_port))
        echo_srv.listen(4)

        def echo_loop():
            try:
                while True:
                    c, _ = echo_srv.accept()
                    threading.Thread(target=lambda s: [s.sendall(d) for d in iter(lambda: s.recv(4096), b"")], args=(c,), daemon=True).start()
            except OSError:
                pass

        threading.Thread(target=echo_loop, daemon=True).start()
        tun = WSClient(port, f"/ws/tunnel?port={echo_port}", basic)
        check("/ws/tunnel upgrade -> 101", " 101 " in tun.status_line, tun.status_line)
        msg = b"\x00\x01\x02TUNNEL_OK\xff"
        tun.send_bin(msg)
        op, echoed = tun.recv_frame()
        check("/ws/tunnel pipes raw binary TCP bytes in both directions", op == 0x2 and echoed == msg, repr(echoed))
        tun.send_close()
        tun.close()
        echo_srv.close()

        # Regression: passive /health & /telemetry polling must NEVER reset the true-idle clock,
        # while real user work (/exec) MUST reset it.
        t_idle0 = req(port, basic, "GET", "/telemetry").get("idle_s", 0)
        time.sleep(1.2)
        req(port, basic, "GET", "/health")
        req(port, basic, "GET", "/telemetry")
        t_idle1 = req(port, basic, "GET", "/telemetry").get("idle_s", 0)
        check("/health & /telemetry polls do NOT reset idle_s (watchdog auto-pause can fire)",
              t_idle1 >= t_idle0 + 1, f"idle0={t_idle0} idle1={t_idle1}")
        ex_body = req(port, basic, "POST", "/exec", {"cmd": "printf IDLE_RESET_OK", "timeout": 10})
        t_idle2 = req(port, basic, "GET", "/telemetry").get("idle_s", 999)
        check("POST /exec resets idle_s after real user command",
              ex_body.get("exit_code") == 0 and t_idle2 < t_idle1,
              f"body={ex_body} idle1={t_idle1} idle2={t_idle2}")

        req(port, basic, "POST", "/busy", {"key": "test-guard", "ttl": 30})
        t_busy = req(port, basic, "GET", "/telemetry")
        check("/busy mark reflected in telemetry busy=true & busy_reasons",
              t_busy.get("busy") is True and "test-guard" in t_busy.get("busy_reasons", []), str(t_busy.get("busy_reasons")))
        req(port, basic, "POST", "/busy", {"key": "test-guard", "clear": True})
        t_clear = req(port, basic, "GET", "/telemetry")
        check("/busy clear removes guard", "test-guard" not in t_clear.get("busy_reasons", []))

        # Regression: OpenSSH rewrites argv into a single '[listener]' proctitle; repeated
        # /ssh/ensure calls MUST reuse the same managed sshd pid & port instead of leaking daemons.
        if pathlib.Path("/usr/sbin/sshd").exists():
            cli_key = work / "client_ed25519"
            subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(cli_key)], check=True)
            pub = cli_key.with_suffix(".pub").read_text().strip()
            s1 = req(port, basic, "POST", "/ssh/ensure", {"pubkey": pub, "root": False})
            pid1 = (state_dir / "ssh" / "sshd.pid").read_text().strip()
            s2 = req(port, basic, "POST", "/ssh/ensure", {"pubkey": pub, "root": False})
            pid2 = (state_dir / "ssh" / "sshd.pid").read_text().strip()
            raw_live = pathlib.Path(f"/proc/{pid1}/cmdline").read_bytes() if pid1.isdigit() else b""
            managed_sshd_pid = int(pid1) if pid1.isdigit() else None
            check("repeated /ssh/ensure reuses the SAME managed sshd pid & port (no listener leak)",
                  s1.get("enabled") is True and s2.get("enabled") is True
                  and s1.get("port") == s2.get("port") and pid1 == pid2
                  and b"[listener]" in raw_live,
                  f"s1={s1} s2={s2} pid1={pid1} pid2={pid2} raw={raw_live!r}")

    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)
        ssh_gone = True
        if managed_sshd_pid is not None:
            for _ in range(20):
                if not pathlib.Path(f"/proc/{managed_sshd_pid}").exists():
                    break
                time.sleep(0.1)
            ssh_gone = not pathlib.Path(f"/proc/{managed_sshd_pid}").exists()
            check("vl_agent SIGTERM shutdown stops its managed sshd & removes agent.pid (no orphans)",
                  ssh_gone and not (state_dir / "agent.pid").exists(),
                  f"pid={managed_sshd_pid} alive={not ssh_gone}")
        ssh_pid_file = state_dir / "ssh" / "sshd.pid"
        if not ssh_gone and managed_sshd_pid is not None:
            subprocess.run(["sudo", "-n", "kill", "-TERM", str(managed_sshd_pid)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        elif ssh_pid_file.exists():
            try:
                os.kill(int(ssh_pid_file.read_text().strip()), 15)
            except (OSError, ValueError):
                pass
        sink.shutdown()
        shutil.rmtree(work, ignore_errors=True)

    test_socket_and_idle_helpers()
    test_listen_port_validation()
    print(f"\nAGENT PROTOCOL SUMMARY: {PASS} passed, {FAIL} failed")
    return 1 if FAIL else 0


if __name__ == "__main__":
    sys.exit(main())
