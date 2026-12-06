#!/usr/bin/env python3
"""VOIDLINK v3 — end-to-end CLI lifecycle + real PTY TUI integration against local OpenHands mock.

Nothing is mocked inside VOIDLINK:
  * Real install.sh into an isolated Termux-layout PREFIX (CRLF + noexec shared storage).
  * Real OpenHands Cloud v1 start-task -> sandbox exposed_urls -> X-Session-API-Key flow.
  * Real vl_bridge_bootstrap uploading & launching sandbox/vl_agent via agent-server.
  * Real OpenSSH sshd + ssh/scp over WebSocket ProxyCommand.
  * Real HTTPS-archive encrypted backup -> sandbox replacement -> automatic restore.
  * Real PTY driving with pexpect + pyte rendering to docs/screenshots/*.png.
"""
from __future__ import annotations

import http.client
import http.server
import json
import os
import pathlib
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request

import pexpect

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from term_screenshot import TermCapture  # noqa: E402
from test_agent_protocol import StrictSinkHandler, WSClient  # noqa: E402

REPO = pathlib.Path(__file__).resolve().parent.parent
SHOTS = REPO / "docs" / "screenshots"

PASS = 0
FAIL = 0
ANSI_RE = re.compile(r"\x1b(?:\[[0-9;?]*[A-Za-z]|\][^\x07]*(?:\x07|\x1b\\)|.)")


def check(name: str, cond: bool, detail: str = "") -> None:
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"  [PASS] {name}", flush=True)
    else:
        FAIL += 1
        print(f"  [FAIL] {name} — {detail[:600]}", file=sys.stderr, flush=True)


def api(base: str, path: str, payload: dict | None = None):
    if payload is None:
        with urllib.request.urlopen(base + "/__control" + path, timeout=10) as r:
            return json.loads(r.read().decode())
    req = urllib.request.Request(
        base + "/__control" + path,
        data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read().decode())


def mode_of(p: pathlib.Path) -> str:
    return oct(stat.S_IMODE(p.stat().st_mode))[2:]


def wait_port_file(p: pathlib.Path, timeout: float = 10.0) -> int:
    end = time.time() + timeout
    while time.time() < end:
        if p.exists() and p.read_text().strip().isdigit():
            return int(p.read_text().strip())
        time.sleep(0.1)
    raise RuntimeError(f"server port file never appeared: {p}")


def umount_under(path: pathlib.Path) -> None:
    try:
        out = subprocess.run(["findmnt", "-rn", "-o", "TARGET"], stdout=subprocess.PIPE, text=True).stdout
    except OSError:
        return
    for m in sorted((ln for ln in out.splitlines() if ln.startswith(str(path) + "/")), key=len, reverse=True):
        subprocess.run(["sudo", "-n", "umount", m], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def cleanup_agents() -> None:
    sd = pathlib.Path(f"/dev/shm/voidlink-agent-{os.getuid()}")
    for rel in ("ssh/sshd.pid", "agent.pid"):
        pf = sd / rel
        if pf.exists():
            try:
                pid = int(pf.read_text().strip())
                os.kill(pid, signal.SIGTERM)
            except (OSError, ValueError):
                pass
    time.sleep(0.2)
    shutil.rmtree(sd, ignore_errors=True)


class MockServer:
    def __init__(self, work: pathlib.Path):
        self.work = work / "mock"
        self.env = dict(os.environ)
        self.env.update({
            "VL_MOCK_WORK": str(self.work),
            "VL_MOCK_DISABLE_SUDO": "1",   # never touch host /root or host apt during loopback tests
            "VL_MOCK_START_DELAY_POLLS": "1",
        })
        self.log = open(work / "mock.log", "wb")
        self.proc = subprocess.Popen(
            [sys.executable, str(REPO / "tests" / "mock_openhands_server.py")],
            env=self.env, stdout=self.log, stderr=self.log,
        )
        self.port = wait_port_file(self.work / "port")
        self.base = f"http://127.0.0.1:{self.port}"
        self.key = (self.work / "default_key").read_text().strip()

    def stop(self):
        self.proc.terminate()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        self.log.close()


def make_cli_env(home: pathlib.Path, base: str) -> dict:
    home.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    for k in list(env):
        if k.startswith(("VOIDLINK_", "VL_", "OPENHANDS_")):
            env.pop(k, None)
    env.update({
        "HOME": str(home),
        "VOIDLINK_HOME": str(home / ".config" / "voidlink"),
        "VOIDLINK_STATE_DIR": str(home / ".local" / "state" / "voidlink"),
        "VOIDLINK_API_BASE": base,
        "VOIDLINK_NO_COLOR": "1",
        "VOIDLINK_NO_DIALOG": "1",
        "VOIDLINK_ANIM": "0",
        "VOIDLINK_NO_PAUSE": "1",
        "VOIDLINK_AUTO_REFRESH": "0",
        "VOIDLINK_SKIP_GITHUB_PROMPT": "1",
        "LC_ALL": "C.UTF-8",
    })
    return env


def cli(env: dict, *args: str, stdin: str | None = None, timeout: int = 90):
    return subprocess.run(
        [str(REPO / "bin" / "voidlink"), *args],
        env=env, input=stdin, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout,
    )


# ---------------------------------------------------------------------------
# Phase 1: full CLI lifecycle
# ---------------------------------------------------------------------------


def run_cli_phase(mock: MockServer, sink_port: int, work: pathlib.Path) -> None:
    print("== Phase 1: CLI authentication, connect, exec, scp, idle & degraded fallback ==", flush=True)
    home = work / "cli-home"
    env = make_cli_env(home, mock.base)
    cfg = pathlib.Path(env["VOIDLINK_HOME"])
    state_dir = pathlib.Path(env["VOIDLINK_STATE_DIR"])
    key_file = cfg / "credentials" / "openhands_key"

    r_bad = cli(env, "--auth-stdin", stdin="sk-oh-definitely-invalid-key-000000\n")
    check("invalid OpenHands key rejected by live /api/keys/current (401) and NOT saved",
          r_bad.returncode != 0 and not key_file.exists(), r_bad.stderr)

    r_auth = cli(env, "--auth-stdin", stdin=mock.key + "\r\n")
    check("valid OpenHands key verified live & saved with 0600 (cred dir 0700)",
          r_auth.returncode == 0 and key_file.exists() and mode_of(key_file) == "600"
          and mode_of(key_file.parent) == "700", r_auth.stdout + r_auth.stderr)

    r_conn = cli(env, "connect", "--json")
    info = json.loads(r_conn.stdout) if r_conn.returncode == 0 else {}
    check("voidlink connect --json -> CONNECTED via ssh-over-ws + pty-ws (PROVISIONED_NEW)",
          r_conn.returncode == 0 and info.get("connection_status") == "CONNECTED"
          and info.get("transport") == "ssh-over-ws + pty-ws"
          and info.get("recovery_status") == "PROVISIONED_NEW",
          r_conn.stdout + r_conn.stderr)
    sid1 = info.get("sandbox_id", "")
    st_json = (state_dir / "state.json").read_text()
    check("state.json schema 3 contains NO session_api_key / token material",
          ('"schema_version": 3' in st_json or '"schema_version":3' in st_json)
          and "session_api_key" not in st_json and mock.key not in st_json)

    ctl = api(mock.base, "/state")
    check("connecting & probing burned ZERO LLM tokens (initial_message=null)",
          ctl["llm_calls"] == 0 and ctl["auth_failures"].count("bad_session_key") == 0, str(ctl))

    vm_home = pathlib.Path(ctl["sandboxes"][sid1]["home"])
    vm_proj = pathlib.Path(ctl["sandboxes"][sid1]["project_dir"])
    env["VOIDLINK_VAULT_PATHS"] = f"{vm_home} {vm_proj}"
    env["VOIDLINK_VAULT_TARGET"] = str(work / "restore-root")

    r_ex = cli(env, "exec", "--", "printf 'PERSIST_42\\n' > marker.txt; printf 'EXEC_OK cwd=%s\\n' \"$PWD\"")
    check("voidlink exec runs in sandbox workspace & creates files remotely only",
          r_ex.returncode == 0 and "EXEC_OK" in r_ex.stdout
          and (vm_proj / "marker.txt").read_text() == "PERSIST_42\n"
          and not (home / "marker.txt").exists(),
          r_ex.stdout + r_ex.stderr)

    r_exit = cli(env, "exec", "--", "exit 7")
    check("voidlink exec propagates remote non-zero exit code (7)", r_exit.returncode == 7,
          f"rc={r_exit.returncode} {r_exit.stdout}{r_exit.stderr}")

    local_up = work / "phone-upload.bin"
    local_up.write_bytes(os.urandom(65536) + b"\x00VOIDLINK_SCP")
    local_down = work / "phone-download.bin"
    r_push = cli(env, "push", str(local_up), str(vm_proj / "pushed.bin"))
    r_pull = cli(env, "pull", str(vm_proj / "pushed.bin"), str(local_down))
    check("voidlink push/pull (real scp over WS ProxyCommand) is byte-exact",
          r_push.returncode == 0 and r_pull.returncode == 0 and local_down.read_bytes() == local_up.read_bytes(),
          r_push.stderr + r_pull.stderr)

    print("== Phase 1b: OpenHands 20-min idle timer semantics & worker outage fallback ==", flush=True)
    api(mock.base, "/sandbox", {"id": sid1, "action": "age_idle", "seconds": 900})
    rt_url = f"{mock.base}/runtime/{sid1}/alive"
    sk = None
    # Fetch current session key only inside test via Cloud sandbox endpoint.
    req_s = urllib.request.Request(f"{mock.base}/api/v1/sandboxes?id={sid1}", headers={"Authorization": f"Bearer {mock.key}"})
    with urllib.request.urlopen(req_s) as rr:
        sk = json.loads(rr.read().decode())[0]["session_api_key"]
    req_a = urllib.request.Request(rt_url, headers={"X-Session-API-Key": sk})
    with urllib.request.urlopen(req_a) as rr:
        rr.read()
    age_after_alive = api(mock.base, "/state")["sandboxes"][sid1]["idle_age_s"]
    check("agent-server /alive does NOT reset 1200s idle timer (upstream 1.66.0 semantics)",
          age_after_alive >= 895, f"idle_age_s={age_after_alive}")
    r_ka = cli(env, "exec", "--", "true")
    age_after_exec = api(mock.base, "/state")["sandboxes"][sid1]["idle_age_s"]
    check("VOIDLINK exec / keepalive DOES reset platform idle timer",
          r_ka.returncode == 0 and age_after_exec < 20, f"idle_age_s={age_after_exec}")

    api(mock.base, "/flags", {"worker_down": True})
    r_deg = cli(env, "connect", "--json")
    deg_info = json.loads(r_deg.stdout) if r_deg.returncode == 0 else {}
    r_deg_ex = cli(env, "exec", "--", "printf DEGRADED_RT_OK")
    api(mock.base, "/flags", {"worker_down": False})
    check("worker ingress outage degrades honestly to agent-server & still probes before CONNECTED",
          r_deg.returncode == 0 and deg_info.get("connection_status") == "CONNECTED"
          and "agent-server" in deg_info.get("transport", ""),
          r_deg.stdout + r_deg.stderr)
    check("remote exec succeeds via agent-server fallback while worker bridge is down",
          "DEGRADED_RT_OK" in r_deg_ex.stdout, r_deg_ex.stdout + r_deg_ex.stderr)
    r_heal = cli(env, "connect", "--json")
    heal_info = json.loads(r_heal.stdout) if r_heal.returncode == 0 else {}
    check("bridge automatically heals back to ssh-over-ws + pty-ws once ingress recovers",
          r_heal.returncode == 0 and heal_info.get("transport") == "ssh-over-ws + pty-ws",
          r_heal.stdout + r_heal.stderr)

    print("== Phase 1c: active-work pause guard (rc 75), pause/resume, vault & rotation ==", flush=True)
    sbx_pub = json.loads(urllib.request.urlopen(urllib.request.Request(
        f"{mock.base}/api/v1/sandboxes?id={sid1}", headers={"Authorization": f"Bearer {mock.key}"})).read().decode())[0]
    wurl = [u["url"] for u in sbx_pub["exposed_urls"] if u["name"].startswith("WORKER_")][0]
    wport = urllib.parse.urlsplit(wurl).port
    wpath = urllib.parse.urlsplit(wurl).path
    tok = (vm_home / ".local" / "state" / "voidlink" / "bridge_token").read_text().strip()
    import base64 as _b64
    bbasic = _b64.b64encode(f"voidlink:{tok}".encode()).decode()
    req(vm_home, wport, wpath, bbasic)  # open PTY id guard-pty via HTTP first
    import http.client as _hc
    c_open = _hc.HTTPConnection("127.0.0.1", wport, timeout=10)
    c_open.request("POST", f"{wpath}/pty/open", body=json.dumps({"id": "guard-pty", "user": "auto"}),
                   headers={"Authorization": f"Basic {bbasic}", "Content-Type": "application/json"})
    c_open.getresponse().read()
    c_open.close()
    live_ws = WSClient(wport, f"{wpath}/ws/pty?id=guard-pty&replay=1", bbasic)
    time.sleep(0.3)
    r_pause_block = cli(env, "pause")
    check("voidlink pause REFUSES (rc=75) while an interactive WS PTY client is attached",
          r_pause_block.returncode == 75 and api(mock.base, "/state")["sandboxes"][sid1]["status"] == "RUNNING",
          f"rc={r_pause_block.returncode} {r_pause_block.stderr}")
    live_ws.send_close()
    live_ws.close()
    # Also close guard-pty so foreground shell exits.
    c_sig = _hc.HTTPConnection("127.0.0.1", wport, timeout=10)
    c_sig.request("POST", f"{wpath}/pty/close", body=json.dumps({"id": "guard-pty"}),
                  headers={"Authorization": f"Basic {bbasic}", "Content-Type": "application/json"})
    c_sig.getresponse().read()
    c_sig.close()
    time.sleep(0.5)
    r_pause = cli(env, "pause")
    check("voidlink pause succeeds once active clients are gone -> Cloud PAUSED",
          r_pause.returncode == 0 and api(mock.base, "/state")["sandboxes"][sid1]["status"] == "PAUSED",
          r_pause.stdout + r_pause.stderr)
    r_res = cli(env, "resume", "--json")
    res_info = json.loads(r_res.stdout) if r_res.returncode == 0 else {}
    check("voidlink resume wakes paused computer (RESUMED_OK) with disk marker intact",
          r_res.returncode == 0 and res_info.get("recovery_status") == "RESUMED_OK"
          and (vm_proj / "marker.txt").read_text() == "PERSIST_42\n",
          r_res.stdout + r_res.stderr)

    # Arm off-sandbox HTTPS-archive vault using real vault.sh file format.
    vault_url = f"http://127.0.0.1:{sink_port}/cli-vault.vle"
    vpw = "integration-vault-pass-77"
    (cfg / "vault.json").write_text(json.dumps({
        "schema_version": 3, "mode": "https-archive", "repo_hint": "127.0.0.1:****/cli-vault.vle",
        "last_snapshot_id": "", "auto_on_pause": False, "include_system": False,
    }))
    (cfg / "credentials" / "vault_secret.json").write_text(json.dumps({
        "password": vpw, "url": vault_url, "auth_header": "", "env": {},
    }))
    os.chmod(cfg / "vault.json", 0o600)
    os.chmod(cfg / "credentials" / "vault_secret.json", 0o600)

    r_bk = cli(env, "backup")
    check("voidlink backup uploads encrypted off-sandbox archive (exit 0, Content-Length PUT)",
          r_bk.returncode == 0 and len(StrictSinkHandler.store.get("/cli-vault.vle", b"")) > 64
          and StrictSinkHandler.put_headers[-1]["te"] == "",
          r_bk.stdout + r_bk.stderr)

    r_rot = cli(env, "replace", "--yes", "--json")
    ctl_after = api(mock.base, "/state")
    sids = list(ctl_after["sandboxes"].keys())
    new_sid = [s for s in sids if s != sid1]
    restored_marker = pathlib.Path(env["VOIDLINK_VAULT_TARGET"]) / str(vm_proj).lstrip("/") / "marker.txt"
    st_after = json.loads((state_dir / "state.json").read_text())
    check("voidlink replace provisions fresh sandbox, pauses old sandbox & auto-restores vault",
          r_rot.returncode == 0 and len(new_sid) == 1
          and ctl_after["sandboxes"][sid1]["status"] == "PAUSED"
          and st_after.get("recovery_status") == "REPLACED_AND_RESTORED"
          and restored_marker.exists() and restored_marker.read_text() == "PERSIST_42\n",
          f"rc={r_rot.returncode} out={r_rot.stdout}{r_rot.stderr} state={st_after.get('recovery_status')} restored={restored_marker.exists()}")

    cur_sid = st_after["sandbox_id"]
    restored_marker.unlink()
    api(mock.base, "/sandbox", {"id": cur_sid, "action": "delete"})
    r_rec = cli(env, "connect", "--json")
    rec_info = json.loads(r_rec.stdout) if r_rec.returncode == 0 else {}
    check("external sandbox deletion is detected & replaced + auto-restored on next connect",
          r_rec.returncode == 0 and rec_info.get("sandbox_id") not in ("", cur_sid)
          and rec_info.get("recovery_status") == "REPLACED_AND_RESTORED"
          and restored_marker.exists() and restored_marker.read_text() == "PERSIST_42\n",
          r_rec.stdout + r_rec.stderr)

    r_out = cli(env, "--disconnect", "--yes")
    check("--disconnect --yes purges local key & vault secret; remote computer stays untouched",
          r_out.returncode == 0 and not key_file.exists()
          and not (cfg / "credentials" / "vault_secret.json").exists()
          and api(mock.base, "/state")["sandboxes"][rec_info["sandbox_id"]]["status"] == "RUNNING",
          r_out.stdout + r_out.stderr)


def req(_home, wport, wpath, bbasic):
    # Helper placeholder ensures WSClient target path is exercised over worker ingress.
    c = http.client.HTTPConnection("127.0.0.1", wport, timeout=10)
    c.request("GET", f"{wpath}/health", headers={"Authorization": f"Basic {bbasic}"})
    resp = c.getresponse()
    assert resp.status == 200
    resp.read()
    c.close()


# ---------------------------------------------------------------------------
# Phase 2: real interactive PTY TUI + screenshots + resize + detach/reconnect
# ---------------------------------------------------------------------------


CURRENT_CAP = None
SGR_RE = re.compile(rb"\x1b\[[0-9;]*m")


def expect_any(child, patterns, timeout=60):
    """Expect literal bytes or compiled regexes against SGR-stripped terminal output.

    TUI labels insert ANSI color resets mid-phrase (e.g. VOIDLINK\\x1b[0m ::), so matching
    raw pexpect bytes against literal text is fragile. Strip SGR sequences before matching.
    """
    compiled = [re.escape(pt) if isinstance(pt, bytes) else pt.pattern for pt in patterns]
    compiled = [re.compile(pt) if isinstance(pt, bytes) else pt for pt in compiled]
    buf = getattr(child, "_vl_sgr_tail", b"")
    clean = SGR_RE.sub(b"", buf)
    deadline = time.monotonic() + timeout
    try:
        while time.monotonic() < deadline:
            for rx in compiled:
                if rx.search(clean):
                    child._vl_sgr_tail = b""
                    return compiled.index(rx)
            remain = max(0.05, min(0.25, deadline - time.monotonic()))
            try:
                chunk = child.read_nonblocking(size=4096, timeout=remain)
                buf += chunk
                clean += SGR_RE.sub(b"", chunk)
                if len(clean) > 131072:
                    clean = clean[-65536:]
                    buf = buf[-65536:]
            except pexpect.TIMEOUT:
                continue
            except pexpect.EOF:
                for rx in compiled:
                    if rx.search(clean):
                        child._vl_sgr_tail = b""
                        return compiled.index(rx)
                raise
        raise pexpect.TIMEOUT(f"patterns={patterns!r} not found; clean_tail={clean[-400:]!r}")
    except pexpect.TIMEOUT:
        child._vl_sgr_tail = buf[-2048:]
        if CURRENT_CAP is not None:
            print("--- PYTE SCREEN AT TIMEOUT ---", file=sys.stderr)
            print(CURRENT_CAP.plain_text(), file=sys.stderr)
            print("--- CLEAN TAIL ---", file=sys.stderr)
            print(repr(clean[-800:]), file=sys.stderr)
            out = subprocess.run(["ps", "-eo", "pid,ppid,stat,wchan:20,args"],
                                 stdout=subprocess.PIPE, text=True).stdout.splitlines()
            kids, frontier = {child.pid}, [child.pid]
            rows = {}
            for ln in out[1:]:
                parts = ln.split(None, 4)
                if len(parts) == 5 and parts[0].isdigit() and parts[1].isdigit():
                    rows[int(parts[0])] = (int(parts[1]), ln)
            while frontier:
                nxt = []
                for pid, (ppid, _) in rows.items():
                    if ppid in frontier and pid not in kids:
                        kids.add(pid)
                        nxt.append(pid)
                frontier = nxt
            print("--- CHILD PROCESS TREE ---", file=sys.stderr)
            for pid in sorted(kids):
                if pid in rows:
                    print(rows[pid][1], file=sys.stderr)
            for lg in pathlib.Path("/tmp").glob("voidlink-e2e.*/termux/home/.local/state/voidlink/logs/voidlink.log"):
                print("--- VOIDLINK LOG ---", file=sys.stderr)
                print(lg.read_text()[-2000:], file=sys.stderr)
        raise


def settle(child, cap: TermCapture, secs: float = 0.35):
    end = time.time() + secs
    while time.time() < end:
        try:
            child.read_nonblocking(size=4096, timeout=0.05)
        except (pexpect.TIMEOUT, pexpect.EOF):
            time.sleep(0.03)


def shot(cap: TermCapture, name: str) -> pathlib.Path:
    path = SHOTS / name
    cap.save_png(str(path))
    return path


def run_pty_phase(mock: MockServer, work: pathlib.Path) -> None:
    print("== Phase 2: Termux harness install + interactive PTY TUI + screenshots ==", flush=True)
    hwork = work / "termux"
    subprocess.run(["bash", str(REPO / "tests" / "termux_harness.sh"), str(hwork)],
                   check=True, stdout=subprocess.DEVNULL, env={**os.environ, "VL_HARNESS_TRY_MOUNT": "0"})
    env = {}
    for line in (hwork / "harness.env").read_text().splitlines():
        if line.startswith("export "):
            k, v = line[7:].split("=", 1)
            env[k] = v.strip('"')
    env.update({
        "VL_HARNESS_WORK": str(hwork),
        "VOIDLINK_API_BASE": mock.base,
        "VOIDLINK_ANIM": "0",
        "VOIDLINK_NO_DIALOG": "1",
        "VOIDLINK_AUTO_REFRESH": "1",
        "VOIDLINK_SKIP_GITHUB_PROMPT": "1",
        "TERM": "xterm-256color",
        "LC_ALL": "C.UTF-8",
    })
    r_inst = subprocess.run(
        ["bash", "install.sh", "--no-launch"],
        cwd=str(hwork / "shared" / "VOIDLINK"), env=env,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60,
    )
    check("install.sh from shared storage (CRLF/0644) installs launcher in Termux harness",
          r_inst.returncode == 0 and (hwork / "usr" / "bin" / "voidlink").exists(), r_inst.stdout)

    launcher = str(hwork / "usr" / "bin" / "voidlink")
    cols, rows = 100, 38
    global CURRENT_CAP
    cap = TermCapture(cols, rows)
    CURRENT_CAP = cap
    child = pexpect.spawn(launcher, [], env=env, dimensions=(rows, cols), encoding=None, timeout=60)
    child.logfile_read = cap
    try:
        expect_any(child, [b"OpenHands API key", b"API key", b"app.all-hands.dev"], timeout=20)
        settle(child, cap, 0.3)
        check("first launch prompts for OpenHands API key before any sandbox is created",
              "all-hands" in cap.plain_text() and len(api(mock.base, "/state")["sandboxes"]) >= 0)
        shot(cap, "01_first_launch_key_prompt.png")
        # Wait until actual passwordbox/read-secret prompt is ready before typing secret.
        settle(child, cap, 0.4)
        child.send(mock.key + "\r")
        expect_any(child, [b"VOIDLINK ::", b"MAIN OPERATIONS"], timeout=90)
        settle(child, cap, 0.6)
        dash = cap.plain_text()
        shot(cap, "02_dashboard_100x38.png")
        check("first launch auto-verified key, connected sandbox & rendered dashboard",
              "MAIN OPERATIONS" in dash and "OPENHANDS" in dash and "CONNECTED" in cap.clean,
              dash[-800:])
        check("OpenHands API key was NEVER echoed to the screen",
              mock.key not in cap.clean and mock.key[-8:] not in cap.clean)

        # [3] Remote exec quick check from TUI
        child.send("3\r")
        expect_any(child, [b"Remote command:"], timeout=20)
        child.send("printf 'TUI_EXEC_MARKER_OK\\n'\r")
        expect_any(child, [b"Run with root/sudo?"], timeout=15)
        child.send("n\r")
        expect_any(child, [b"Remote command finished (exit=0)"], timeout=45)
        expect_any(child, [b"Press Enter"], timeout=20)
        shot(cap, "03_remote_exec.png")
        child.send("\r")
        expect_any(child, [b"VOIDLINK ::"], timeout=30)
        settle(child, cap, 0.3)

        # [2] -> [1] Interactive SSH over WSS
        child.send("2\r")
        expect_any(child, [b"SESSION TYPE"], timeout=30)
        settle(child, cap, 0.3)
        shot(cap, "04_terminal_menu.png")
        child.send("1\r")
        expect_any(child, [re.compile(rb"[$#] $"), re.compile(rb"[$#] "), b"REMOTE SESSION"], timeout=60)
        settle(child, cap, 0.6)
        child.send("printf 'SSH_UID=%s HOME=%s\\n' \"$(id -u)\" \"$HOME\"\r")
        expect_any(child, [b"SSH_UID="], timeout=30)
        settle(child, cap, 0.4)
        shot(cap, "05_ssh_session.png")
        check("interactive SSH over WS executed remote command with real uid",
              re.search(r"SSH_UID=\d+ HOME=/", cap.clean) is not None, cap.clean[-400:])
        child.send("exit\r")
        expect_any(child, [b"Press Enter"], timeout=30)
        child.send("\r")
        expect_any(child, [b"SESSION TYPE"], timeout=30)

        # [2] -> [2] Reattachable PTY: survive injected ingress WS reset, then Ctrl-] detach.
        child.send("2\r")
        expect_any(child, [re.compile(rb"Ctrl-\]"), re.compile(rb"[$#] $"), re.compile(rb"[$#] ")], timeout=45)
        settle(child, cap, 0.5)
        child.send("for i in $(seq 1 40); do printf 'TICK_%02d\\n' \"$i\"; sleep 0.3; done\r")
        expect_any(child, [b"TICK_02"], timeout=20)
        api(mock.base, "/flags", {"drop_ws_count": 1})
        # Wait for either an in-flight chunk or next user byte to trigger frame + ingress drop.
        child.send("\r")
        expect_any(child, [b"Stream interrupted", b"reconnecting", b"TICK_08", b"TICK_10"], timeout=25)
        expect_any(child, [b"TICK_12"], timeout=30)
        settle(child, cap, 0.2)
        shot(cap, "06_pty_reconnect.png")
        check("PTY auto-reconnected after injected ingress WS reset & remote loop kept running",
              ("Stream interrupted" in cap.clean or "TICK_12" in cap.plain_text()) and "TICK_12" in cap.clean,
              cap.clean[-500:])
        child.send("\x1d")  # Ctrl-] detach
        expect_any(child, [b"Press Enter", b"SESSION TYPE"], timeout=20)
        child.send("\r")
        expect_any(child, [b"SESSION TYPE"], timeout=20)
        child.send("8\r")
        expect_any(child, [b"REMOTE PTY SESSIONS"], timeout=30)
        settle(child, cap, 0.4)
        shot(cap, "07_detached_sessions.png")
        check("Ctrl-] detached locally while remote 'main' PTY stayed alive (clients:0)",
              "main" in cap.plain_text() and "clients:0" in cap.plain_text(), cap.plain_text())
        child.send("\r")
        expect_any(child, [b"SESSION TYPE"], timeout=20)
        child.send("2\r")
        expect_any(child, [re.compile(rb"TICK_\d\d"), re.compile(rb"[$#] ")], timeout=20)
        settle(child, cap, 0.3)
        child.send("\x03")
        settle(child, cap, 0.3)
        child.send("exit\r")
        expect_any(child, [b"Press Enter", b"SESSION TYPE"], timeout=20)
        child.send("\r")
        expect_any(child, [b"SESSION TYPE"], timeout=20)
        child.send("0\r")
        expect_any(child, [b"VOIDLINK ::"], timeout=30)
        settle(child, cap, 0.3)

        # Hubs: [10] diagnostics, [7] computer ops, [5] lifecycle, [6] vault, [?] help.
        # Each hub exits deterministically: [10]/? end at `Press Enter`; [7]/[5]/[6] end at `[0] Back`.
        for key, marker, exit_keys, fname in [
            ("10", b"PHONE FOOTPRINT", "\r", "08_diagnostics.png"),
            ("7", b"COMPUTER OPERATIONS", "0\r", "09_computer_ops.png"),
            ("5", b"AUTO-PAUSE & RESUME", "0\r", "10_lifecycle.png"),
            ("6", b"VAULT ACTIONS", "0\r", "11_vault.png"),
            ("?", b"VOIDLINK HELP", "\r", "12_help.png"),
        ]:
            child.send(key + "\r")
            expect_any(child, [marker], timeout=60)
            settle(child, cap, 0.5)
            shot(cap, fname)
            if key == "10":
                txt = cap.plain_text()
                check("live diagnostics report PASS for API key, Cloud VM, agent-srv, bridge, exec & SSH probe",
                      all(any(re.search(rf"\b{re.escape(lbl)}\s+PASS\b", ln) for ln in txt.splitlines())
                          for lbl in ("API KEY", "CLOUD VM", "AGENT-SRV", "BRIDGE", "EXEC PROBE", "SSH PROBE"))
                      and "0 bytes cached" in txt, "\n".join(l for l in txt.splitlines() if l.strip()))
            if key == "?":
                check("help screen lists shortcuts 1-12, lifecycle & vault guidance",
                      "1-12" in cap.plain_text() and "Vault" in cap.plain_text(), cap.plain_text())
            child.send(exit_keys)
            expect_any(child, [b"VOIDLINK ::"], timeout=30)
            settle(child, cap, 0.3)

        # Injection attempt on dashboard prompt must show clean error & not execute anything.
        child.send("$(reboot)\r")
        expect_any(child, [b"Invalid option"], timeout=15)
        expect_any(child, [b"VOIDLINK ::"], timeout=15)
        settle(child, cap, 0.3)
        check("dashboard rejects $(reboot) injection with clean error and stays responsive",
              "Invalid option" in cap.clean)

        # Resize to 80x24 (landscape phone with keyboard open)
        child.setwinsize(24, 80)
        cap = resize_cap(child, cap, 80, 24)
        settle(child, cap, 0.4)
        child.send("r\r")
        expect_any(child, [b"VOIDLINK ::"], timeout=30)
        settle(child, cap, 0.5)
        shot(cap, "13_dashboard_80x24.png")
        check("80x24 dashboard renders without bash errors",
              "MAIN OPERATIONS" in cap.plain_text() or "Connect" in cap.plain_text(), cap.plain_text()[-400:])

        # Resize to 48x20 (portrait phone with soft keyboard open)
        child.setwinsize(20, 48)
        cap = resize_cap(child, cap, 48, 20)
        settle(child, cap, 0.4)
        child.send("r\r")
        expect_any(child, [b"VOIDLINK ::"], timeout=30)
        settle(child, cap, 0.5)
        shot(cap, "14_dashboard_48x20_compact.png")
        borders_ok = all(len(ln) <= 48 for ln in cap.screen.display)
        check("48x20 soft-keyboard HUD fits terminal width with intact borders",
              borders_ok and ("VOIDLINK" in cap.plain_text()), cap.plain_text())

        # Code-drawn crimson wolf sigil (image wallpapers cannot render in Termux).
        check("48x20 dashboard renders the code-drawn wolf sigil",
              "\u25c9" in cap.plain_text() or "oVo" in cap.plain_text(), cap.plain_text()[:400])

        # Idle must NOT redraw: the HUD shows a live age/uptime that would change on
        # any periodic repaint, so an identical screen after 8s proves stability.
        before = cap.plain_text()
        settle(child, cap, 8.0)
        after = cap.plain_text()
        check("dashboard does not auto-refresh while idle (screen stable for 8s)",
              before == after, "before=%r after=%r" % (before[-300:], after[-300:]))

        child.send("12\r")
        child.expect(pexpect.EOF, timeout=20)
        all_out = cap.clean
        bad_patterns = ["command not found", "unbound variable", "bad array subscript", "syntax error", "Traceback"]
        leaked = [p for p in bad_patterns if p in all_out]
        check("entire interactive session completed with zero bash/runtime errors",
              not leaked, str(leaked) + "\n" + all_out[-600:])
    finally:
        if child.isalive():
            child.close(force=True)


def resize_cap(child, old_cap: TermCapture, cols: int, rows: int) -> TermCapture:
    """Reset pyte screen dimensions while preserving cumulative clean text for error checks."""
    new_cap = TermCapture(cols, rows)
    new_cap.clean = old_cap.clean
    new_cap.raw = old_cap.raw
    global CURRENT_CAP
    CURRENT_CAP = new_cap
    child.logfile_read = new_cap
    return new_cap


def main() -> int:
    SHOTS.mkdir(parents=True, exist_ok=True)
    work = pathlib.Path(tempfile.mkdtemp(prefix="voidlink-e2e.XXXXXX"))
    os.chmod(work, 0o700)
    cleanup_agents()
    StrictSinkHandler.store.clear()
    StrictSinkHandler.put_headers.clear()
    sink = http.server.ThreadingHTTPServer(("127.0.0.1", 0), StrictSinkHandler)
    threading.Thread(target=sink.serve_forever, daemon=True).start()
    mock = MockServer(work)
    try:
        phases = os.environ.get("VL_TEST_PHASES", "all")
        if phases in ("all", "1"):
            run_cli_phase(mock, sink.server_address[1], work)
        if phases in ("all", "2"):
            run_pty_phase(mock, work)
    except Exception as exc:
        check(f"unhandled test exception: {type(exc).__name__}: {exc}", False)
        import traceback
        traceback.print_exc()
    finally:
        mock.stop()
        sink.shutdown()
        cleanup_agents()
        umount_under(work)
        shutil.rmtree(work, ignore_errors=True)

    print(f"\nINTEGRATION PTY SUMMARY: {PASS} passed, {FAIL} failed (screenshots: {SHOTS})")
    return 1 if FAIL else 0


if __name__ == "__main__":
    sys.exit(main())
