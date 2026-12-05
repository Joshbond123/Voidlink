#!/usr/bin/env python3
"""VOIDLINK v3 test double: OpenHands Cloud v1 (+v0) + Agent-Server 1.66.0 + Worker ingress.

Self-contained Python 3.8+ stdlib. Never mocks bash on the client: `vl_bridge_bootstrap`
uploads and launches the REAL `sandbox/vl_agent` via /api/file/upload + /api/bash/execute_bash_command,
and /worker/<sid>/* proxies HTTP & WebSockets to that real in-sandbox agent over loopback.

Wire semantics mirrored from @openhands/typescript-client 1.66.0 and openhands-agent-server 1.66.0:
  * Cloud: Bearer <key> (+ optional X-Org-Id). /api/v1/* routes.
  * Agent-Server: X-Session-API-Key required. /alive & /health do NOT refresh the 1200s idle timer;
    /api/bash/* (even 404 stop) and /api/file/* DO refresh it.
  * Worker ingress: routes exposed WORKER_<port> directly to vl_agent (Basic auth pre-101).
"""
from __future__ import annotations

import base64
import hashlib
import json
import mimetypes
import os
import re
import secrets
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VALID_KEYS: dict[str, dict] = {}


def _free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


# ---------------------------------------------------------------------------
# Minimal RFC 6455 WebSocket framing (server side unmasked, client side masked)
# ---------------------------------------------------------------------------

_WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def _ws_accept(key: str) -> str:
    return base64.b64encode(hashlib.sha1((key + _WS_GUID).encode("ascii")).digest()).decode("ascii")


def _recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("eof")
        buf.extend(chunk)
    return bytes(buf)


def ws_recv_frame(sock: socket.socket, pong_mask: bool = False):
    """Return (opcode, payload) handling fragmentation & control frames internally where trivial."""
    frags = bytearray()
    frag_op = None
    while True:
        hdr = _recv_exact(sock, 2)
        fin = bool(hdr[0] & 0x80)
        op = hdr[0] & 0x0F
        masked = bool(hdr[1] & 0x80)
        ln = hdr[1] & 0x7F
        if ln == 126:
            ln = struct.unpack("!H", _recv_exact(sock, 2))[0]
        elif ln == 127:
            ln = struct.unpack("!Q", _recv_exact(sock, 8))[0]
        mask = _recv_exact(sock, 4) if masked else b""
        payload = _recv_exact(sock, ln) if ln else b""
        if masked:
            payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        if op == 0x8:
            return (0x8, payload)
        if op == 0x9:
            ws_send_frame(sock, 0xA, payload, mask=pong_mask)
            continue
        if op == 0xA:
            continue
        if op == 0x0 and frag_op is not None:
            frags.extend(payload)
            if fin:
                return (frag_op, bytes(frags))
            continue
        if not fin:
            frag_op = op
            frags = bytearray(payload)
            continue
        return (op, payload)


def ws_send_frame(sock: socket.socket, op: int, payload: bytes, mask: bool) -> None:
    b0 = 0x80 | (op & 0x0F)
    ln = len(payload)
    mbit = 0x80 if mask else 0
    if ln < 126:
        hdr = struct.pack("!BB", b0, mbit | ln)
    elif ln < 65536:
        hdr = struct.pack("!BBH", b0, mbit | 126, ln)
    else:
        hdr = struct.pack("!BBQ", b0, mbit | 127, ln)
    if mask:
        mk = os.urandom(4)
        data = bytes(b ^ mk[i % 4] for i, b in enumerate(payload))
        sock.sendall(hdr + mk + data)
    else:
        sock.sendall(hdr + payload)


def ws_pump(client: socket.socket, upstream: socket.socket, should_drop: callable) -> None:
    """Bidirectional WS proxy: browser(client) <-> vl_agent(upstream)."""
    stop = threading.Event()

    def pump_a_to_b(src, dst, mask_out):
        try:
            while not stop.is_set():
                op, data = ws_recv_frame(src, pong_mask=mask_out)
                if should_drop():
                    raise ConnectionError("injected ingress reset")
                if op == 0x8:
                    try:
                        ws_send_frame(dst, 0x8, data[:125], mask_out)
                    except OSError:
                        pass
                    break
                ws_send_frame(dst, op, data, mask_out)
        except Exception:
            pass
        finally:
            stop.set()
            try:
                dst.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                src.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    t1 = threading.Thread(target=pump_a_to_b, args=(client, upstream, True), daemon=True)
    t2 = threading.Thread(target=pump_a_to_b, args=(upstream, client, False), daemon=True)
    t1.start()
    t2.start()
    t1.join()
    t2.join()


# ---------------------------------------------------------------------------
# Cloud + Runtime state
# ---------------------------------------------------------------------------


class CloudState:
    def __init__(self, work_dir: str, base_url_ref: list):
        self.work_dir = work_dir
        self.base_url_ref = base_url_ref
        self.lock = threading.RLock()
        self.user = os.environ.get("VL_MOCK_REMOTE_USER") or os.environ.get("USER") or "openhands"
        self.sandboxes: dict[str, dict] = {}
        self.conversations: dict[str, dict] = {}
        self.tasks: dict[str, dict] = {}
        self.v0_convs: dict[str, dict] = {}
        self.used_ports: set[int] = set()
        self.llm_calls = 0
        self.exec_count = 0
        self.auth_failures: list[str] = []
        self.flags = {
            "force_v0": os.environ.get("VL_MOCK_FORCE_V0") == "1",
            "worker_down": False,
            "worker_omit_port": os.environ.get("VL_MOCK_WORKER_OMIT_PORT") == "1",
            "runtime_down": False,
            "drop_ws_count": 0,
            "start_delay_polls": int(os.environ.get("VL_MOCK_START_DELAY_POLLS", "1")),
            "org_required": os.environ.get("VL_MOCK_ORG_ID", ""),
            "revoke_all": False,
        }

    def _alloc_port(self) -> int:
        while True:
            p = _free_port()
            if p not in self.used_ports and p > 18772:
                self.used_ports.add(p)
                return p

    def map_remote_path(self, vm: dict, p: str) -> str:
        p = os.path.expanduser(p) if not p.startswith("~") else vm["home"] + p[1:]
        if p.startswith(vm["home"] + "/") or p == vm["home"]:
            return p
        if p.startswith(f"/home/{self.user}/") or p == f"/home/{self.user}":
            return vm["home"] + p[len(f"/home/{self.user}"):]
        if p.startswith("/workspace/") or p == "/workspace":
            return vm["workspace_root"] + p[len("/workspace"):]
        rel = p.lstrip("/")
        return os.path.normpath(os.path.join(vm["fsroot"], rel))

    def create_sandbox(self, status: str = "STARTING") -> dict:
        sid = "sbx-" + secrets.token_hex(8)
        vm_dir = os.path.join(self.work_dir, "vms", sid)
        home = os.path.join(vm_dir, "home", self.user)
        ws_root = os.path.join(vm_dir, "workspace")
        proj = os.path.join(ws_root, "project")
        for d in (home, proj, os.path.join(vm_dir, "tmp"), os.path.join(vm_dir, "fsroot")):
            os.makedirs(d, mode=0o700, exist_ok=True)
        port = self._alloc_port()
        base = self.base_url_ref[0]
        vm = {
            "id": sid,
            "status": status,
            "sandbox_spec_id": "default-small",
            "session_api_key": secrets.token_urlsafe(32),
            "created_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "created_by_user_id": "user-test",
            "home": home,
            "vm_dir": vm_dir,
            "workspace_root": ws_root,
            "project_dir": proj,
            "fsroot": os.path.join(vm_dir, "fsroot"),
            "tmp": os.path.join(vm_dir, "tmp"),
            "worker_port": port,
            "agent_url": f"{base}/runtime/{sid}",
            "worker_url": f"{base}/worker/{sid}",
            "last_event_time": time.time(),
            "boot_at": time.time(),
        }
        self.sandboxes[sid] = vm
        return vm

    def sandbox_public(self, vm: dict) -> dict:
        running = vm["status"] == "RUNNING"
        return {
            "id": vm["id"],
            "created_by_user_id": vm["created_by_user_id"],
            "sandbox_spec_id": vm["sandbox_spec_id"],
            "status": vm["status"],
            "session_api_key": vm["session_api_key"] if running else None,
            "exposed_urls": [
                {"name": "AGENT_SERVER", "url": vm["agent_url"], "port": 8000},
                {"name": "VSCODE", "url": vm["agent_url"] + "/vscode", "port": 8001},
                # Production shape: WORKER_1 is an ingress label; the listen port is separate.
                {"name": "WORKER_1", "url": vm["worker_url"]}
                if CLOUD.flags["worker_omit_port"]
                else {"name": "WORKER_1", "url": vm["worker_url"], "port": vm["worker_port"]},
            ] if running else [],
            "created_at": vm["created_at"],
        }


CLOUD: CloudState


def parse_multipart(content_type: str, body: bytes) -> bytes:
    m = re.search(r'boundary=(?:"([^"]+)"|([^;]+))', content_type)
    if not m:
        raise ValueError("missing multipart boundary")
    boundary = (m.group(1) or m.group(2)).strip().encode("ascii")
    delim = b"--" + boundary
    for part in body.split(delim):
        part = part.strip(b"\r\n")
        if not part or part == b"--":
            continue
        if part.endswith(b"--"):
            part = part[:-2].rstrip(b"\r\n")
        head, sep, data = part.partition(b"\r\n\r\n")
        if not sep:
            continue
        if b'name="file"' in head or b"filename=" in head:
            return data
    raise ValueError("no file field in multipart body")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "OpenHandsMock/1.66.0"

    def log_message(self, fmt, *args):  # quiet unless debug
        if os.environ.get("VL_MOCK_HTTP_LOG") == "1":
            sys.stderr.write("[mock-oh] " + (fmt % args) + "\n")

    def _send(self, code: int, obj=None, raw: bytes | None = None, ctype: str = "application/json"):
        body = raw if raw is not None else json.dumps(obj if obj is not None else {}).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _read_body(self) -> bytes:
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n > 0 else b""

    def _check_cloud_auth(self) -> bool:
        auth = self.headers.get("Authorization", "")
        org = self.headers.get("X-Org-Id", "")
        if not auth.startswith("Bearer "):
            with CLOUD.lock:
                CLOUD.auth_failures.append("missing_bearer")
            self._send(401, {"detail": "Not authenticated"})
            return False
        key = auth[7:].strip()
        info = None if CLOUD.flags.get("revoke_all") else VALID_KEYS.get(key)
        if info is None:
            with CLOUD.lock:
                CLOUD.auth_failures.append("bad_key")
            self._send(401, {"detail": "Invalid API key"})
            return False
        req_org = CLOUD.flags.get("org_required") or ""
        # /api/keys/current is the discovery endpoint that returns org_id; it does not require X-Org-Id.
        if req_org and org != req_org and info.get("org_id") and self.path != "/api/keys/current":
            with CLOUD.lock:
                CLOUD.auth_failures.append("wrong_org")
            self._send(403, {"detail": "X-Org-Id required for org key"})
            return False
        return True

    def _check_session(self, vm: dict) -> bool:
        sk = self.headers.get("X-Session-API-Key", "")
        if vm["status"] != "RUNNING":
            self._send(503, {"detail": f"sandbox is {vm['status']}"})
            return False
        if not sk or not secrets.compare_digest(sk, vm["session_api_key"]):
            with CLOUD.lock:
                CLOUD.auth_failures.append("bad_session_key")
            self._send(401, {"detail": "Invalid X-Session-API-Key"})
            return False
        return True

    # -- Cloud v1 handlers -------------------------------------------------
    def _cloud(self, method: str, path: str, q: dict) -> bool:
        if CLOUD.flags["force_v0"] and path.startswith("/api/v1/"):
            self._send(404, {"detail": "v1 disabled in v0 test mode"})
            return True
        if not self._check_cloud_auth():
            return True

        if path == "/api/user/info" and method == "GET":
            self._send(200, {"id": "user-v0", "user_id": "user-v0", "login": "openhands-user", "name": "OpenHands User"})
            return True

        if path == "/api/keys/current" and method == "GET":
            if CLOUD.flags["force_v0"]:
                self._send(404, {"detail": "scoped keys endpoint not present on v0"})
                return True
            auth = self.headers.get("Authorization", "")[7:].strip()
            info = dict(VALID_KEYS[auth])
            info.setdefault("id", info.get("key_id", "key-default"))
            info.setdefault("user_id", "user-test")
            self._send(200, info)
            return True

        if path == "/api/organizations" and method == "GET":
            if CLOUD.flags["force_v0"]:
                self._send(404, {"detail": "organizations endpoint not present on v0"})
                return True
            self._send(200, [{"id": "org-personal", "name": "Personal", "is_personal": True}])
            return True

        if path == "/api/v1/app-conversations" and method == "POST":
            req = json.loads(self._read_body() or b"{}")
            if req.get("initial_message"):
                with CLOUD.lock:
                    CLOUD.llm_calls += 1
            sid = req.get("sandbox_id") or ""
            cid = req.get("conversation_id") or req.get("app_conversation_id") or ""
            with CLOUD.lock:
                if sid and sid in CLOUD.sandboxes:
                    vm = CLOUD.sandboxes[sid]
                    if vm["status"] == "PAUSED":
                        vm["status"] = "STARTING"
                else:
                    vm = CLOUD.create_sandbox("STARTING")
                    sid = vm["id"]
                if not cid or cid not in CLOUD.conversations:
                    cid = "conv-" + secrets.token_hex(8)
                    CLOUD.conversations[cid] = {
                        "id": cid,
                        "title": req.get("title") or "VOIDLINK Computer",
                        "sandbox_id": sid,
                        "sandbox_status": vm["status"],
                        "session_api_key": vm["session_api_key"],
                        "created_at": vm["created_at"],
                        "updated_at": vm["created_at"],
                    }
                else:
                    CLOUD.conversations[cid]["sandbox_id"] = sid
                tid = "task-" + secrets.token_hex(8)
                CLOUD.tasks[tid] = {
                    "id": tid,
                    "status": "WORKING",
                    "app_conversation_id": cid,
                    "sandbox_id": sid,
                    "agent_server_url": vm["agent_url"],
                    "detail": "Preparing sandbox",
                    "polls_left": CLOUD.flags["start_delay_polls"],
                    "request": req,
                }
                task_pub = {k: v for k, v in CLOUD.tasks[tid].items() if k != "polls_left"}
            self._send(201, task_pub)
            return True

        if path == "/api/v1/app-conversations/start-tasks" and method == "GET":
            ids = (q.get("ids") or [""])[0].split(",")
            out = []
            with CLOUD.lock:
                for tid in ids:
                    t = CLOUD.tasks.get(tid)
                    if not t:
                        continue
                    if t["polls_left"] > 0:
                        t["polls_left"] -= 1
                    else:
                        vm = CLOUD.sandboxes.get(t["sandbox_id"])
                        if vm and vm["status"] in ("STARTING", "PAUSED"):
                            vm["status"] = "RUNNING"
                            vm["boot_at"] = time.time()
                            vm["last_event_time"] = time.time()
                        t["status"] = "READY"
                        t["detail"] = None
                    out.append({k: v for k, v in t.items() if k != "polls_left"})
            self._send(200, out)
            return True

        if path == "/api/v1/app-conversations" and method == "GET":
            ids = [x for x in (q.get("ids") or [""])[0].split(",") if x]
            out = []
            with CLOUD.lock:
                for cid in ids:
                    c = CLOUD.conversations.get(cid)
                    if c:
                        vm = CLOUD.sandboxes.get(c["sandbox_id"])
                        if vm:
                            c["sandbox_status"] = vm["status"]
                            c["session_api_key"] = vm["session_api_key"] if vm["status"] == "RUNNING" else None
                        out.append(dict(c))
            self._send(200, out)
            return True

        if path == "/api/v1/app-conversations/search" and method == "GET":
            out = []
            with CLOUD.lock:
                for c in CLOUD.conversations.values():
                    vm = CLOUD.sandboxes.get(c["sandbox_id"])
                    row = dict(c)
                    if vm:
                        row["sandbox_status"] = vm["status"]
                    else:
                        row["sandbox_status"] = "MISSING"
                    out.append(row)
            self._send(200, {"items": out, "next_page_id": None})
            return True

        if path == "/api/v1/sandboxes" and method == "GET":
            ids = [x for x in (q.get("id") or q.get("ids") or [""])[0].split(",") if x]
            with CLOUD.lock:
                if ids:
                    out = [CLOUD.sandbox_public(CLOUD.sandboxes[s]) for s in ids if s in CLOUD.sandboxes]
                else:
                    out = [CLOUD.sandbox_public(v) for v in CLOUD.sandboxes.values()]
            self._send(200, out)
            return True

        m = re.match(r"^/api/v1/sandboxes/([^/]+)/(pause|resume)$", path)
        if m and method == "POST":
            sid, act = m.group(1), m.group(2)
            with CLOUD.lock:
                vm = CLOUD.sandboxes.get(sid)
                if not vm:
                    self._send(404, {"detail": "sandbox not found"})
                    return True
                vm["status"] = "PAUSED" if act == "pause" else "RUNNING"
                if act == "resume":
                    vm["last_event_time"] = time.time()
            self._send(200, {"id": sid, "status": vm["status"]})
            return True

        # --- v0 compatibility surface (OpenHands 0.59.0 shape) ---
        if path == "/api/conversations" and method == "GET" and CLOUD.flags["force_v0"]:
            with CLOUD.lock:
                results = []
                for c_id, s_id in CLOUD.v0_convs.items():
                    vm = CLOUD.sandboxes.get(s_id)
                    if vm:
                        results.append({
                            "conversation_id": c_id,
                            "title": "VOIDLINK Computer · v3.0.0",
                            "status": "STOPPED" if vm["status"] == "PAUSED" else vm["status"],
                        })
            self._send(200, {"results": list(reversed(results))})
            return True
        if path == "/api/conversations" and method == "POST":
            req = json.loads(self._read_body() or b"{}")
            if req.get("initial_user_msg"):
                with CLOUD.lock:
                    CLOUD.llm_calls += 1
            with CLOUD.lock:
                vm = CLOUD.create_sandbox("RUNNING")
                cid = "v0c-" + secrets.token_hex(8)
                CLOUD.v0_convs[cid] = vm["id"]
            self._send(200, {"conversation_id": cid, "status": "ok"})
            return True
        m = re.match(r"^/api/conversations/([^/]+)(?:/(start|stop|web-hosts))?$", path)
        if m and CLOUD.flags["force_v0"]:
            cid, sub = m.group(1), m.group(2)
            with CLOUD.lock:
                sid = CLOUD.v0_convs.get(cid)
                vm = CLOUD.sandboxes.get(sid or "")
                if not vm:
                    self._send(404, {"status": "error", "msg": "conversation not found"})
                    return True
                if sub == "web-hosts":
                    self._send(200, {"hosts": {vm["agent_url"]: 8000, vm["worker_url"]: vm["worker_port"]}})
                    return True
                if sub == "start":
                    vm["status"] = "RUNNING"
                    self._send(200, {"status": "ok", "conversation_id": cid, "conversation_status": "RUNNING"})
                    return True
                if sub == "stop":
                    vm["status"] = "PAUSED"
                    self._send(200, {"status": "ok"})
                    return True
                self._send(200, {
                    "conversation_id": cid,
                    "title": "VOIDLINK Computer · v3",
                    "status": "STOPPED" if vm["status"] == "PAUSED" else ("ERROR" if vm["status"] == "ERROR" else "RUNNING"),
                    "runtime_status": vm["status"],
                    "session_api_key": vm["session_api_key"],
                })
            return True

        return False

    # -- Agent-Server 1.66.0 runtime --------------------------------------
    def _runtime(self, method: str, sid: str, sub: str, q: dict) -> None:
        vm = CLOUD.sandboxes.get(sid)
        if not vm:
            self._send(404, {"detail": "runtime not found"})
            return
        if CLOUD.flags["runtime_down"]:
            self._send(502, {"detail": "runtime ingress down"})
            return
        if not self._check_session(vm):
            return

        if sub in ("/alive", "/health", "/ready") and method == "GET":
            # Intentionally DO NOT update vm["last_event_time"] (1.66.0 semantics).
            if sub == "/alive":
                self._send(200, {"status": "ok"})
            else:
                self._send(200, {"status": "healthy"})
            return

        if sub == "/server_info" and method == "GET":
            self._send(200, {
                "version": "1.66.0",
                "runtime_idle_timeout_seconds": 1200,
                "uptime_seconds": max(0, int(time.time() - vm["boot_at"])),
                "username": CLOUD.user,
                "oidc_providers": [],
                "web_url": None,
            })
            return

        if sub == "/api/bash/execute_bash_command" and method == "POST":
            req = json.loads(self._read_body() or b"{}")
            vm["last_event_time"] = time.time()
            cmd = str(req.get("command") or "")
            cwd = req.get("cwd") or vm["project_dir"]
            if isinstance(cwd, str) and cwd.startswith("/") and not os.path.isdir(cwd):
                mapped = CLOUD.map_remote_path(vm, cwd)
                if os.path.isdir(mapped):
                    cwd = mapped
                else:
                    cwd = vm["project_dir"]
            timeout = min(1900, max(1, int(req.get("timeout") or 300)))
            env = {
                "PATH": os.environ.get("PATH", "/usr/local/bin:/usr/bin:/bin"),
                "HOME": vm["home"],
                "TMPDIR": vm["tmp"],
                "USER": CLOUD.user,
                "LOGNAME": CLOUD.user,
                "SHELL": "/bin/bash",
                "LANG": "C.UTF-8",
                "LC_ALL": "C.UTF-8",
                "TERM": "xterm-256color",
                "VL_MOCK_SANDBOX_ID": sid,
                "VL_MOCK_VM_DIR": vm["vm_dir"],
                "VL_MOCK_FSROOT": vm["fsroot"],
                "VL_WORKSPACE_DIR": vm["project_dir"],
                # OpenHands injects WORKER_<n> = in-sandbox listen port (authoritative).
                "WORKER_1": str(vm["worker_port"]),
            }
            if os.environ.get("VL_MOCK_DISABLE_SUDO") == "1":
                env["VL_AGENT_DISABLE_SUDO"] = "1"
            cmd_id = str(__import__("uuid").uuid4())
            try:
                pr = subprocess.run(
                    ["/bin/bash", "-c", cmd], cwd=cwd, env=env,
                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout,
                )
                code, out, err = pr.returncode, pr.stdout.decode("utf-8", "replace"), pr.stderr.decode("utf-8", "replace")
            except subprocess.TimeoutExpired as exc:
                code = None
                out = (exc.stdout or b"").decode("utf-8", "replace")
                err = "Command timed out"
            vm["last_event_time"] = time.time()
            with CLOUD.lock:
                CLOUD.exec_count += 1
            self._send(200, {
                "command_id": cmd_id,
                "order": [],
                "exit_code": code,
                "stdout": out,
                "stderr": err,
            })
            return

        m = re.match(r"^/api/bash/bash_commands/([^/]+)/stop$", sub)
        if m and method == "POST":
            # Upstream BashEventService.stop calls update_last_execution_time() BEFORE lookup!
            vm["last_event_time"] = time.time()
            self._send(404, {"detail": f"Command {m.group(1)} not found"})
            return

        if sub == "/api/file/upload" and method == "POST":
            vm["last_event_time"] = time.time()
            raw_path = (q.get("path") or [""])[0]
            if not raw_path:
                self._send(400, {"detail": "path query parameter required"})
                return
            dest = CLOUD.map_remote_path(vm, raw_path)
            try:
                data = parse_multipart(self.headers.get("Content-Type", ""), self._read_body())
                os.makedirs(os.path.dirname(dest), exist_ok=True)
                with open(dest, "wb") as fh:
                    fh.write(data)
                os.chmod(dest, 0o600)
                self._send(200, {"path": raw_path, "size": len(data)})
            except Exception as exc:
                self._send(500, {"detail": str(exc)[:160]})
            return

        if sub == "/api/file/download" and method == "GET":
            vm["last_event_time"] = time.time()
            raw_path = (q.get("path") or [""])[0]
            src = CLOUD.map_remote_path(vm, raw_path)
            if not os.path.isfile(src):
                self._send(404, {"detail": "file not found"})
                return
            with open(src, "rb") as fh:
                data = fh.read()
            self._send(200, raw=data, ctype=mimetypes.guess_type(src)[0] or "application/octet-stream")
            return

        self._send(404, {"detail": f"unknown runtime route {sub}"})

    # -- Worker ingress (reverse proxy to real vl_agent) -------------------
    def _worker(self, sid: str, sub_path: str) -> None:
        vm = CLOUD.sandboxes.get(sid)
        if not vm or vm["status"] != "RUNNING" or CLOUD.flags["worker_down"]:
            self._send(502, {"error": "worker ingress unavailable"})
            return
        host = f"127.0.0.1:{vm['worker_port']}"
        if (self.headers.get("Upgrade") or "").lower() == "websocket":
            up = socket.create_connection(("127.0.0.1", vm["worker_port"]), timeout=10)
            key = self.headers.get("Sec-WebSocket-Key", "")
            lines = [
                f"GET {sub_path} HTTP/1.1",
                f"Host: {host}",
                "Upgrade: websocket",
                "Connection: Upgrade",
                f"Sec-WebSocket-Key: {key}",
                "Sec-WebSocket-Version: 13",
            ]
            for h in ("Authorization", "Origin", "Sec-WebSocket-Protocol"):
                v = self.headers.get(h)
                if v:
                    lines.append(f"{h}: {v}")
            up.sendall(("\r\n".join(lines) + "\r\n\r\n").encode("latin-1"))
            resp = bytearray()
            while b"\r\n\r\n" not in resp:
                b = up.recv(1)
                if not b:
                    break
                resp.extend(b)
            # Forward upstream status line & headers verbatim (101 on valid Basic auth, 401 otherwise).
            self.connection.sendall(bytes(resp))
            if not resp.startswith(b"HTTP/1.1 101"):
                up.close()
                self.close_connection = True
                return

            drop_budget = [0]
            with CLOUD.lock:
                if CLOUD.flags["drop_ws_count"] > 0:
                    CLOUD.flags["drop_ws_count"] -= 1
                    drop_budget[0] = 1
            dropped = [False]

            def should_drop():
                if drop_budget[0] and not dropped[0]:
                    dropped[0] = True
                    return True
                return False

            self.close_connection = True
            ws_pump(self.connection, up, should_drop)
            return

        # Plain HTTP proxy preserving method, path, query, Basic auth, and exact body length.
        length = int(self.headers.get("Content-Length") or 0)
        up = socket.create_connection(("127.0.0.1", vm["worker_port"]), timeout=30)
        up.settimeout(650.0)
        hdrs = [f"{self.command} {sub_path} HTTP/1.1", f"Host: {host}", "Connection: close"]
        for h, v in self.headers.items():
            if h.lower() in ("host", "connection", "upgrade", "content-length"):
                continue
            hdrs.append(f"{h}: {v}")
        hdrs.append(f"Content-Length: {length}")
        up.sendall(("\r\n".join(hdrs) + "\r\n\r\n").encode("latin-1"))
        remaining = length
        while remaining > 0:
            chunk = self.rfile.read(min(65536, remaining))
            if not chunk:
                break
            up.sendall(chunk)
            remaining -= len(chunk)
        try:
            while True:
                data = up.recv(65536)
                if not data:
                    break
                self.connection.sendall(data)
        except (BrokenPipeError, ConnectionResetError, socket.timeout):
            pass
        finally:
            up.close()
            self.close_connection = True

    # -- Test control plane ------------------------------------------------
    def _control(self, method: str, sub: str) -> bool:
        if method == "GET" and sub == "/state":
            with CLOUD.lock:
                self._send(200, {
                    "llm_calls": CLOUD.llm_calls,
                    "exec_count": CLOUD.exec_count,
                    "auth_failures": list(CLOUD.auth_failures),
                    "flags": dict(CLOUD.flags),
                    "sandboxes": {
                        s["id"]: {
                            "status": s["status"],
                            "worker_port": s["worker_port"],
                            "idle_age_s": round(time.time() - s["last_event_time"], 2),
                            "home": s["home"],
                            "project_dir": s["project_dir"],
                        } for s in CLOUD.sandboxes.values()
                    },
                })
            return True
        if method == "POST" and sub == "/flags":
            req = json.loads(self._read_body() or b"{}")
            with CLOUD.lock:
                for k, v in req.items():
                    if k in CLOUD.flags:
                        CLOUD.flags[k] = v
            self._send(200, {"ok": True})
            return True
        if method == "POST" and sub == "/sandbox":
            req = json.loads(self._read_body() or b"{}")
            sid = req.get("id", "")
            act = req.get("action", "")
            with CLOUD.lock:
                vm = CLOUD.sandboxes.get(sid)
                if not vm:
                    self._send(404, {"error": "no sandbox"})
                    return True
                if act == "delete":
                    shutil.rmtree(vm["vm_dir"], ignore_errors=True)
                    CLOUD.sandboxes.pop(sid, None)
                elif act in ("pause", "error", "run"):
                    vm["status"] = {"pause": "PAUSED", "error": "ERROR", "run": "RUNNING"}[act]
                elif act == "age_idle":
                    vm["last_event_time"] = time.time() - float(req.get("seconds", 3600))
            self._send(200, {"ok": True})
            return True
        return False

    def _route(self, method: str) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path
        q = urllib.parse.parse_qs(parsed.query)
        if path.startswith("/__control"):
            if self._control(method, path[len("/__control"):]):
                return
            self._send(404, {"error": "unknown control route"})
            return
        m = re.match(r"^/runtime/([^/]+)(/.*)?$", path)
        if m:
            self._runtime(method, m.group(1), m.group(2) or "/", q)
            return
        m = re.match(r"^/worker/([^/]+)(/.*)$", self.path)
        if m:
            self._worker(m.group(1), m.group(2))
            return
        if path.startswith("/api/"):
            if self._cloud(method, path, q):
                return
            self._send(404, {"detail": f"unknown cloud route {path}"})
            return
        self._send(404, {"detail": "not found"})

    def do_GET(self):
        self._route("GET")

    def do_POST(self):
        self._route("POST")

    def do_PUT(self):
        self._route("PUT")


def main() -> int:
    global CLOUD
    work = os.environ.get("VL_MOCK_WORK") or tempfile.mkdtemp(prefix="voidlink-mock-oh-")
    os.makedirs(work, mode=0o700, exist_ok=True)
    port_file = os.environ.get("VL_MOCK_PORT_FILE") or os.path.join(work, "port")
    keys_env = os.environ.get("VL_MOCK_KEYS", "")
    for item in filter(None, keys_env.split(",")):
        kid, _, raw = item.partition(":")
        if raw:
            VALID_KEYS[raw] = {
                "key_id": kid,
                "name": f"termux-{kid}",
                "created_at": "2026-01-01T00:00:00Z",
                "org_id": os.environ.get("VL_MOCK_ORG_ID") or None,
            }
    if not VALID_KEYS:
        default_key = "oh_test_" + "a" * 40
        VALID_KEYS[default_key] = {
            "key_id": "key-default",
            "name": "termux-default",
            "created_at": "2026-01-01T00:00:00Z",
            "org_id": None,
        }
        with open(os.path.join(work, "default_key"), "w", encoding="utf-8") as fh:
            fh.write(default_key + "\n")
        os.chmod(os.path.join(work, "default_key"), 0o600)

    base_ref = [""]
    CLOUD = CloudState(work, base_ref)
    srv = ThreadingHTTPServer(("127.0.0.1", int(os.environ.get("VL_MOCK_PORT", "0"))), Handler)
    srv.daemon_threads = True
    port = srv.server_address[1]
    base_ref[0] = f"http://127.0.0.1:{port}"
    with open(port_file, "w", encoding="ascii") as fh:
        fh.write(str(port) + "\n")
    sys.stderr.write(f"mock_openhands_server ready at {base_ref[0]} work={work}\n")
    sys.stderr.flush()

    def stop(_s, _f):
        threading.Thread(target=srv.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    try:
        srv.serve_forever(poll_interval=0.2)
    finally:
        srv.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
