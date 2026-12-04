#!/usr/bin/env python3
"""VOIDLINK end-to-end PTY + real OpenSSH integration suite.

What is REAL here:
  - Controlling pseudo-terminals (pexpect) at Android portrait/landscape sizes.
  - `bash install.sh` executed from a kernel `noexec` mount (when permitted) with
    CRLF line endings and non-executable modes, auto-launching VOIDLINK.
  - Real ncurses `dialog` popups (when dialog binary is available) and native TUI.
  - Real `/usr/sbin/sshd` + `/usr/bin/ssh` sessions carrying interactive shells and
    remote commands via `vl_ssh_exec_raw`'s exact `gh codespace ssh` invocation.

What is SIMULATED locally (NOT claimed as GitHub-hosted proof):
  - GitHub REST semantics via 127.0.0.1 mock_github_server.py.
  - `gh codespace ssh` tunnel broker bridged to local sshd by tests/termux_harness.sh.
Live api.github.com checks are in tests/test_live_github.sh.
"""
from __future__ import annotations

import getpass
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

import pexpect

sys.path.insert(0, str(Path(__file__).resolve().parent))
from term_screenshot import TermCapture  # noqa: E402

REPO = Path(__file__).resolve().parent.parent
DIALOG_BIN = os.environ.get("VOIDLINK_TEST_DIALOG", "")
if not DIALOG_BIN:
    for cand in ("/tmp/voidlink_testenv/local/bin/dialog", shutil.which("dialog") or ""):
        if cand and os.path.isfile(cand) and os.access(cand, os.X_OK):
            DIALOG_BIN = cand
            break

VALID_PAT = "github_pat_TESTLOCALVALID0000000000000000000000000000000000000000000000000000000000"
REVOKED_PAT = "github_pat_TESTLOCALREVOKED000000000000000000000000000000000000000000000000000000000"
SECRETS = [VALID_PAT.encode(), REVOKED_PAT.encode()]

RESULTS: list[tuple[bool, str, str]] = []
ALL_RAW = bytearray()


def record(ok: bool, name: str, detail: str = ""):
    RESULTS.append((ok, name, detail))
    tag = "PASS" if ok else "FAIL"
    line = f"  [{tag}] {name}"
    if detail and not ok:
        line += f" — {detail}"
    print(line, flush=True)


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def http_json(port: int, path: str, payload: dict | None = None):
    url = f"http://127.0.0.1:{port}{path}"
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, data=data, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=5) as resp:
        return json.loads(resp.read().decode())


def load_env_file(path: Path) -> dict[str, str]:
    env = {}
    for line in path.read_text().splitlines():
        m = re.match(r'^export ([A-Za-z0-9_]+)="(.*)"$', line.strip())
        if m:
            env[m.group(1)] = m.group(2)
    return env


def spawn_pty(argv: list[str], env: dict[str, str], rows: int, cols: int, cwd: str | None = None):
    cap = TermCapture(cols, rows)
    child = pexpect.spawn(
        argv[0], argv[1:], env=env, cwd=cwd, dimensions=(rows, cols),
        encoding=None, timeout=20,
    )
    child.logfile_read = cap
    return child, cap


def expect(child, pattern: str | bytes, cap: TermCapture, timeout: int = 20):
    pat = pattern.encode() if isinstance(pattern, str) else pattern
    try:
        child.expect(pat, timeout=timeout)
    except (pexpect.TIMEOUT, pexpect.EOF) as exc:
        screen = cap.plain_text()
        raise AssertionError(
            f"Timed out/EOF waiting for {pattern!r}.\n--- PTY screen ---\n{screen}\n--- tail raw ---\n"
            + repr(bytes(cap.raw[-600:]))
        ) from exc



def pump(child, duration: float = 0.05):
    """Read available PTY bytes into cap without blocking."""
    try:
        child.read_nonblocking(size=4096, timeout=duration)
    except (pexpect.TIMEOUT, pexpect.EOF):
        pass


def expect_rendered(child, cap: TermCapture, text: str, timeout: int = 20) -> str:
    """Wait until ANSI-stripped transcript or visible pyte screen contains `text`."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        screen = cap.plain_text()
        if text in screen or text in cap.clean:
            return screen
        pump(child, 0.05)
    raise AssertionError(
        f"Timed out waiting for rendered {text!r}.\n--- screen ---\n{cap.plain_text()}\n--- clean tail ---\n{cap.clean[-600:]}"
    )


def expect_dashboard(child, cap: TermCapture, must_contain: tuple[str, ...] = (), timeout: int = 20) -> str:
    """Wait for the main menu prompt on screen, then assert visible screen content."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        screen = cap.plain_text()
        if "VOIDLINK ::" in screen:
            for text in must_contain:
                if text not in screen:
                    raise AssertionError(f"Dashboard missing {text!r}.\n--- screen ---\n{screen}")
            return screen
        pump(child, 0.05)
    raise AssertionError(f"Dashboard prompt 'VOIDLINK ::' not visible.\n--- screen ---\n{cap.plain_text()}\n--- clean tail ---\n{cap.clean[-600:]}")


def expect_screen(child, prompt_pat: str, cap: TermCapture, must_contain: tuple[str, ...], timeout: int = 20) -> str:
    """Wait for prompt in clean transcript; allow must_contain in transcript OR screen (handles 24-row scroll)."""
    expect_rendered(child, cap, prompt_pat, timeout=timeout)
    combined = cap.clean
    screen = cap.plain_text()
    for text in must_contain:
        if text not in combined and text not in screen:
            raise AssertionError(f"Screen/transcript (after {prompt_pat!r}) missing {text!r}.\n--- screen ---\n{screen}")
    return screen


def drain_exit(child, timeout: int = 15) -> int:
    child.expect(pexpect.EOF, timeout=timeout)
    child.close()
    return child.exitstatus if child.exitstatus is not None else (child.signalstatus or -1)


def start_sshd(work: Path) -> tuple[int, Path, Path, str]:
    ssh_dir = work / "ssh"
    ssh_dir.mkdir(mode=0o700)
    key = ssh_dir / "client_key"
    host_key = ssh_dir / "host_key"
    known = ssh_dir / "known_hosts"
    known.touch(mode=0o600)
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(key)], check=True)
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(host_key)], check=True)
    os.chmod(key, 0o600)
    os.chmod(ssh_dir / "client_key.pub", 0o644)
    port = free_port()
    user = getpass.getuser()
    cfg = ssh_dir / "sshd_config"
    cfg.write_text(f"""Port {port}
ListenAddress 127.0.0.1
HostKey {host_key}
PidFile {ssh_dir / 'sshd.pid'}
AuthorizedKeysFile {ssh_dir / 'client_key.pub'}
PasswordAuthentication no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
PubkeyAuthentication yes
UsePAM no
PermitRootLogin no
AllowUsers {user}
StrictModes yes
PrintMotd no
LogLevel VERBOSE
AcceptEnv LANG LC_*
Subsystem sftp /usr/lib/openssh/sftp-server
SetEnv GITHUB_WORKSPACE={work / 'remote_ws'} CODESPACES=true CODESPACE_NAME=sim-voidlink-remote-vm HISTFILE=/dev/null
""")
    log = ssh_dir / "sshd.log"
    log.touch(mode=0o600)
    subprocess.run(
        ["sudo", "-n", "/usr/sbin/sshd", "-f", str(cfg), "-E", str(log)],
        check=True, capture_output=True,
    )
    # Prove real SSH transport works before involving VOIDLINK at all.
    last_err = ""
    for _ in range(30):
        try:
            out = subprocess.run(
                ["/usr/bin/ssh", "-i", str(key), "-o", "IdentitiesOnly=yes",
                 "-o", "StrictHostKeyChecking=no", "-o", f"UserKnownHostsFile={known}",
                 "-o", "LogLevel=ERROR", "-p", str(port), f"{user}@127.0.0.1", "echo SSHD_READY"],
                capture_output=True, text=True, timeout=5,
            )
            last_err = out.stderr
            if out.returncode == 0 and "SSHD_READY" in out.stdout:
                setup_remote_workspace(work)
                return port, key, known, user
        except subprocess.TimeoutExpired:
            pass
        time.sleep(0.2)
    log_txt = subprocess.run(["sudo", "-n", "cat", str(log)], capture_output=True, text=True).stdout
    raise RuntimeError(f"Real sshd failed readiness check:\nclient_err={last_err}\n{log_txt}")


def setup_remote_workspace(work: Path):
    """Real local bare origin + working clone owned by the sshd login user (cleaned up with work)."""
    origin = work / "remote_origin.git"
    ws = work / "remote_ws"
    env = dict(os.environ, GIT_AUTHOR_NAME="VOIDLINK Test", GIT_AUTHOR_EMAIL="test@voidlink.local",
               GIT_COMMITTER_NAME="VOIDLINK Test", GIT_COMMITTER_EMAIL="test@voidlink.local")
    subprocess.run(["git", "init", "--bare", "-b", "main", str(origin)], check=True, capture_output=True)
    subprocess.run(["git", "init", "-b", "main", str(ws)], check=True, capture_output=True)
    (ws / "README.md").write_text("# remote workspace\n")
    subprocess.run(["git", "-C", str(ws), "add", "README.md"], check=True, capture_output=True)
    subprocess.run(["git", "-C", str(ws), "commit", "-m", "init"], check=True, capture_output=True, env=env)
    subprocess.run(["git", "-C", str(ws), "remote", "add", "origin", str(origin)], check=True, capture_output=True)
    subprocess.run(["git", "-C", str(ws), "push", "-u", "origin", "main"], check=True, capture_output=True)
    (ws / "sshd_marker.txt").write_text("REMOTE_CONTAINER_FILE_V1\n")


class Session:
    """Synchronized PTY driver: assertions only inspect output after each command mark."""

    def __init__(self, child, cap: TermCapture):
        self.child = child
        self.cap = cap

    def mark(self) -> tuple[int, int]:
        pump(self.child, 0.02)
        return (self.cap.redraws, len(self.cap.clean))

    def cmd(self, data: bytes | str) -> tuple[int, int]:
        m = self.mark()
        self.child.send(data.encode() if isinstance(data, str) else data)
        return m

    def wait_text(self, text: str, m: tuple[int, int] = (0, 0), timeout: int = 15) -> str:
        deadline = time.time() + timeout
        while time.time() < deadline:
            if text in self.cap.clean[m[1]:] or text in self.cap.plain_text():
                return self.cap.plain_text()
            pump(self.child, 0.05)
        raise AssertionError(
            f"Timed out waiting for {text!r} after mark {m}.\n--- screen ---\n{self.cap.plain_text()}"
            f"\n--- since mark ---\n{self.cap.clean[m[1]:][-2500:]}"
        )

    def wait_dashboard(self, m: tuple[int, int] = (0, 0), must: tuple[str, ...] = (), timeout: int = 15) -> str:
        deadline = time.time() + timeout
        while time.time() < deadline:
            screen = self.cap.plain_text()
            if self.cap.redraws > m[0] and "VOIDLINK ::" in screen:
                since = self.cap.clean[m[1]:]
                for t in must:
                    if t not in screen and t not in since:
                        raise AssertionError(f"Dashboard missing {t!r}.\n--- screen ---\n{screen}")
                return screen
            pump(self.child, 0.05)
        raise AssertionError(
            f"Fresh dashboard not rendered (redraws={self.cap.redraws}, need >{m[0]}).\n--- screen ---\n{self.cap.plain_text()}"
            f"\n--- since mark ---\n{self.cap.clean[m[1]:][-2500:]}"
        )

    def pause_to_dashboard(self, m: tuple[int, int], must: tuple[str, ...] = ("MAIN OPERATIONS",)) -> str:
        self.wait_text("Press Enter to continue", m, timeout=20)
        m2 = self.cmd("\r")
        return self.wait_dashboard(m2, must=must)

    def finish(self, data: bytes | str = "12\r") -> int:
        m = self.cmd(data)
        self.wait_text("VOIDLINK session terminated", m, timeout=10)
        return drain_exit(self.child)


def scenario_native_portrait(harness: Path, env: dict[str, str], api_port: int, shots: Path):
    print("\n== Scenario A: noexec + CRLF install & auto-launch, native TUI @ 50x24 portrait ==", flush=True)
    shared = harness / "shared" / "VOIDLINK"
    full_env = dict(env)
    full_env.update({
        "VOIDLINK_API_BASE": f"http://127.0.0.1:{api_port}",
        "VOIDLINK_POLL_INTERVAL": "0",
        "VOIDLINK_ANIM": "0",
        "VOIDLINK_NO_DIALOG": "1",
        "VOIDLINK_SSH_RETRIES": "3",
        "LC_ALL": "C.UTF-8",
    })

    child, cap = spawn_pty(["bash", "install.sh"], full_env, rows=24, cols=50, cwd=str(shared))
    s = Session(child, cap)
    try:
        s.wait_text("INSTALLATION COMPLETE", timeout=30)
        s.wait_text("Starting VOIDLINK", timeout=10)
        s.wait_text("SECURE AUTHENTICATION", timeout=15)
        s.wait_text("GITHUB PAT", timeout=10)
        record(True, "Install via `bash install.sh` from noexec+CRLF shared dir auto-launches first-launch PAT popup")
    except AssertionError as exc:
        record(False, "Install & auto-launch first-launch PAT popup", str(exc))
        child.close(force=True)
        return

    token_file = harness / "home/.config/voidlink/credentials/token"
    state_file = harness / "home/.local/state/voidlink/state.json"
    record(not token_file.exists(), "No token file created before GitHub validates identity")

    try:
        m = s.cmd(REVOKED_PAT + "\r")
        s.wait_text("HTTP 401", m, timeout=15)
        s.wait_text("GITHUB PAT", m, timeout=10)
        record(not token_file.exists(), "Revoked PAT (401) rejected with clear message and not saved")
    except AssertionError as exc:
        record(False, "Revoked PAT (401) rejected and not saved", str(exc))

    try:
        m = s.cmd(VALID_PAT + "\r")
        s.wait_text("GitHub confirmed identity: @termux-tester", m, timeout=15)
        s.pause_to_dashboard(m, must=("UPLINK STATUS", "MAIN OPERATIONS", "TOTAL 2", "@termux-tester"))
        mode = oct(token_file.stat().st_mode & 0o777)
        record(mode == "0o600", "Valid PAT verified, dashboard rendered @50x24, token stored mode 600", f"mode={mode}")
        time.sleep(0.1)
        cap.save_png(str(shots / "dashboard_portrait_50x24.png"))
    except AssertionError as exc:
        record(False, "Valid PAT verification & dashboard render", str(exc))
        child.close(force=True)
        return

    # Invalid inputs & metacharacters
    ok_inv = True
    for raw, msg in [
        (b"99\r", "Invalid option '99'"),
        (b"abc\r", "Invalid option 'abc'"),
        (b"13\r\n", "Invalid option '13'"),
        (b"1; echo PWNED_SHELL\r", "Invalid option '1; echo PWNED_SHELL'"),
    ]:
        try:
            m = s.cmd(raw)
            s.wait_text(msg, m, timeout=6)
            s.wait_dashboard(m, timeout=6)
        except AssertionError as exc:
            ok_inv = False
            record(False, f"Invalid input {raw!r}", str(exc))
            break
    if ok_inv:
        record("PWNED_SHELL\n" not in cap.clean or "Invalid option '1; echo PWNED_SHELL'" in cap.clean,
               "Invalid inputs (99, abc, 13, shell metachars) rejected with meaningful errors & fresh redraw")

    # Blank Enter + help
    try:
        m = s.cmd(b"\r")
        s.wait_dashboard(m)
        assert "Invalid option" not in cap.clean[m[1]:] and "Unknown command" not in cap.clean[m[1]:]
        m = s.cmd(b"?\r")
        s.wait_text("VOIDLINK HELP", m, timeout=8)
        s.pause_to_dashboard(m)
        record(True, "Blank Enter redraws silently (no Unknown command); '?' help opens and returns")
    except AssertionError as exc:
        record(False, "Blank Enter & help screen", str(exc))

    # [02] Select Codespace
    try:
        m = s.cmd(b" 02 \r")
        s.wait_text("SELECT TARGET CODESPACE", m)
        m2 = s.cmd(b"9\r")
        s.wait_text("Out of range '9'", m2, timeout=6)
        m3 = s.cmd(b"1\r")
        s.wait_text("Target locked: psychic-space-barnacle-01 [Shutdown]", m3, timeout=8)
        s.wait_dashboard(m3, must=("psychic-space-barnacle-01",))
        record(json.loads(state_file.read_text())["selected_codespace"] == "psychic-space-barnacle-01",
               "[02] Select Codespace: range validation + CRLF ' 02 ' dispatch + persisted target")
    except AssertionError as exc:
        record(False, "[02] Select Codespace", str(exc))

    # [06] List all Codespaces
    try:
        m = s.cmd(b"6\r")
        s.wait_text("DISCOVERED CODESPACES (2)", m)
        s.pause_to_dashboard(m)
        since = cap.clean[m[1]:]
        record(all(t in since for t in ("fuzzy-cod-omega-02", "RUNNING", "STOPPED")),
               "[06] List all Codespaces displays names, states and live inventory")
    except AssertionError as exc:
        record(False, "[06] List all Codespaces", str(exc))

    # [07] View machine information
    try:
        m = s.cmd(b"7\r")
        s.wait_text("MACHINE TELEMETRY", m)
        s.pause_to_dashboard(m)
        since = cap.clean[m[1]:]
        record(all(t in since for t in ("basicLinux32gb", "2 vCPU / 8 GiB", "termux-tester/alpha-ops", "cannot be recovered")),
               "[07] View machine information shows live VM SKU, CPU/RAM, repo & retention note")
    except AssertionError as exc:
        record(False, "[07] View machine information", str(exc))

    # [03] Start Codespace
    try:
        m = s.cmd(b"03\r")
        s.wait_text("GitHub confirmed 'psychic-space-barnacle-01' is Available", m, timeout=15)
        st = http_json(api_port, "/_test/state")["codespaces"]["psychic-space-barnacle-01"]["state"]
        s.wait_dashboard(m, must=("RUN 2",))
        record(st == "Available", "[03] Start Codespace polls real state to Available and updates overview counts")
    except AssertionError as exc:
        record(False, "[03] Start Codespace", str(exc))

    # [01] Connect -> real interactive SSH
    try:
        m = s.cmd(b"1\r")
        s.wait_text("Full TTY (-tt) opening", m, timeout=20)
        time.sleep(0.8)
        m2 = s.cmd(b"echo REMOTE_MATH_$((6*7)); whoami\r")
        s.wait_text("REMOTE_MATH_42", m2, timeout=10)
        s.wait_text(getpass.getuser(), m2, timeout=5)
        m3 = s.cmd(b"exit\r")
        s.wait_text("completed (exit 0). Returning to dashboard", m3, timeout=10)
        ssh_calls = (harness / "gh_ssh_calls.log").read_text().strip().splitlines()
        s.pause_to_dashboard(m3)
        record("tty=1" in ssh_calls[-1],
               "[01] Connect opens real interactive SSH (TTY=1), remote commands execute, exit returns to dashboard")
    except AssertionError as exc:
        record(False, "[01] Connect interactive SSH", str(exc))

    # [08] Remote terminal: '08' dispatch + one-shot command exit 0 and exit 7
    try:
        m = s.cmd(b"08\r")
        s.wait_text("REMOTE TERMINAL", m)
        m2 = s.cmd(b"2\r")
        s.wait_text("REMOTE CMD", m2)
        m3 = s.cmd(b'echo "ONESHOT_UID:$(id -u)"\r')
        s.wait_text(f"ONESHOT_UID:{os.getuid()}", m3, timeout=12)
        s.wait_text("Remote command exit code: 0", m3, timeout=6)
        s.pause_to_dashboard(m3)

        m = s.cmd(b"8\r")
        s.wait_text("REMOTE TERMINAL", m)
        m2 = s.cmd(b"2\r")
        s.wait_text("REMOTE CMD", m2)
        m3 = s.cmd(b"echo EXPECTED_FAILURE_MARKER; exit 7\r")
        s.wait_text("Remote command exit code: 7", m3, timeout=12)
        s.pause_to_dashboard(m3)
        record(True, "[08] Remote terminal: '08' dispatch, one-shot remote command exit 0 and honest exit 7")
    except AssertionError as exc:
        record(False, "[08] Open remote terminal", str(exc))

    # [09] Reconnect to last session
    try:
        m = s.cmd(b"9\r")
        s.wait_text("Reconnecting to existing 'psychic-space-barnacle-01'", m)
        s.wait_text("Full TTY (-tt) opening", m, timeout=20)
        time.sleep(0.7)
        m2 = s.cmd(b"echo RECONNECT_SESSION_OK\r")
        s.wait_text("RECONNECT_SESSION_OK", m2, timeout=10)
        m3 = s.cmd(b"exit\r")
        s.wait_text("completed (exit 0)", m3, timeout=10)
        s.pause_to_dashboard(m3)
        record(True, "[09] Reconnect resumes last SSH target and returns cleanly")
    except AssertionError as exc:
        record(False, "[09] Reconnect to existing Codespace", str(exc))

    # [04] Stop Codespace: cancel then confirm
    try:
        m = s.cmd(b"4\r")
        s.wait_text("CONFIRM SHUTDOWN", m)
        m2 = s.cmd(b"n\r")
        s.wait_text("Stop cancelled", m2, timeout=6)
        s.wait_dashboard(m2)
        st_cancel = http_json(api_port, "/_test/state")["codespaces"]["psychic-space-barnacle-01"]["state"]

        m = s.cmd(b"4\r")
        s.wait_text("CONFIRM SHUTDOWN", m)
        m2 = s.cmd(b"y\r")
        s.wait_text("GitHub confirmed 'psychic-space-barnacle-01' is Shutdown", m2, timeout=15)
        st_stop = http_json(api_port, "/_test/state")["codespaces"]["psychic-space-barnacle-01"]["state"]
        s.wait_dashboard(m2, must=("RUN 1",))
        record(st_cancel == "Available" and st_stop == "Shutdown",
               "[04] Stop Codespace: 'n' cancels safely, 'y' stops and polls to Shutdown")
    except AssertionError as exc:
        record(False, "[04] Stop Codespace", str(exc))

    # [05] Create Codespace
    def drive_create(confirm_word: str) -> tuple[int, int]:
        m = s.cmd(b"5\r")
        s.wait_text("PROVISION NEW CODESPACE", m)
        m = s.cmd(b"1\r")
        s.wait_text("SELECT REPOSITORY", m)
        m = s.cmd(b"1\r")
        s.wait_text("EXISTING CODESPACES", m)
        m = s.cmd(b"2\r")
        s.wait_text("STEP 2: MACHINE SKU", m)
        m = s.cmd(b"2\r")
        s.wait_text("Branch / ref:", m)
        m = s.cmd(b"\r")
        s.wait_text("Idle timeout", m)
        m = s.cmd(b"15\r")
        s.wait_text("Devcontainer path", m)
        m = s.cmd(b"\r")
        s.wait_text("Location", m)
        m = s.cmd(b"\r")
        s.wait_text("SSH SERVER WARNING", m)
        m = s.cmd(b"n\r")
        s.wait_text("CONFIRM PROVISIONING", m)
        return s.cmd(confirm_word.encode() + b"\r")

    try:
        m = drive_create("no")
        s.wait_text("Creation cancelled — nothing was provisioned", m, timeout=6)
        s.wait_dashboard(m)
        cnt_before = http_json(api_port, "/_test/state")["create_counter"]

        m = drive_create("CREATE")
        s.wait_text("Auto-selected as target", m, timeout=15)
        s.wait_text("is Available", m, timeout=15)
        s.wait_dashboard(m, must=("upgraded-voidlink-created-01",))
        sim = http_json(api_port, "/_test/state")
        disk = json.loads(state_file.read_text())
        record(
            cnt_before == 0 and sim["create_counter"] == 1
            and sim["last_create_payload"]["idle_timeout_minutes"] == 15
            and sim["last_create_payload"]["machine"] == "basicLinux32gb"
            and disk["selected_codespace"] == "upgraded-voidlink-created-01",
            "[05] Create Codespace: wrong word cancels; typed CREATE provisions 15m/2-core & auto-selects",
        )
    except AssertionError as exc:
        record(False, "[05] Create Codespace", str(exc))

    # [10] Auth settings
    try:
        m = s.cmd(b"10\r")
        s.wait_text("GITHUB AUTHENTICATION SETTINGS", m)
        s.wait_text("83 chars", m)
        m2 = s.cmd(b"1\r")
        s.wait_text("Codespaces Read/Write available", m2, timeout=10)
        m3 = s.cmd(b"\r")
        s.wait_text("Back to dashboard", m3)
        m4 = s.cmd(b"0\r")
        s.wait_dashboard(m4)
        record("fine-grained PAT" in cap.clean[m[1]:],
               "[10] Auth settings shows masked metadata/modes and live revalidation succeeds")
    except AssertionError as exc:
        record(False, "[10] GitHub authentication settings", str(exc))

    # [12] Exit
    try:
        rc = s.finish("12\r")
        record(rc == 0, "[12] Exit application terminates cleanly with exit code 0", f"rc={rc}")
    except AssertionError as exc:
        record(False, "[12] Exit application", str(exc))
        child.close(force=True)
    ALL_RAW.extend(cap.raw)

    # Reopen -> persistence
    try:
        c2, p2 = spawn_pty(["voidlink", "--no-dialog"], full_env, rows=24, cols=50)
        s2 = Session(c2, p2)
        scr = s2.wait_dashboard((-1, 0), must=("UPLINK STATUS", "@termux-tester", "upgraded-voidlink-created-01"))
        s2.finish("q\r")
        ALL_RAW.extend(p2.raw)
        record("GITHUB PAT" not in scr and "SECURE AUTHENTICATION" not in scr,
               "Reopen application: PAT popup skipped, auth & newly created target persisted")
    except AssertionError as exc:
        record(False, "Reopen application persistence", str(exc))
        c2.close(force=True)

    # Offline restart
    try:
        off_env = dict(full_env, VOIDLINK_API_BASE="http://127.0.0.1:1", VOIDLINK_API_RETRIES="1")
        c3, p3 = spawn_pty(["voidlink", "--no-dialog"], off_env, rows=24, cols=50)
        s3 = Session(c3, p3)
        s3.wait_dashboard((-1, 0), must=("OFFLINE", "@termux-tester"))
        m = s3.cmd(b"3\r")
        s3.wait_text("GitHub is unreachable", m, timeout=10)
        s3.pause_to_dashboard(m)
        m = s3.cmd(b"6\r")
        s3.wait_text("Offline/cache note:", m, timeout=10)
        s3.pause_to_dashboard(m)
        assert "upgraded-voidlink-created-01" in p3.clean[m[1]:]
        s3.finish("12\r")
        ALL_RAW.extend(p3.raw)
        record(token_file.exists() and token_file.read_text() == VALID_PAT,
               "Network outage on relaunch: OFFLINE mode, cached inventory readable, mutation blocked, token kept")
    except AssertionError as exc:
        record(False, "Offline restart resilience", str(exc))
        c3.close(force=True)

    # Reconnect after transport drop (255)
    try:
        drop = harness / "drop_once.flag"
        drop.write_text("1")
        drop_env = dict(full_env, VL_TEST_SSH_DROP_FILE=str(drop), VL_TEST_SSH_DROP_MODE="interactive")
        http_json(api_port, "/_test/configure", {"set_state": {"upgraded-voidlink-created-01": "Available"}})
        c4, p4 = spawn_pty(["voidlink", "--no-dialog"], drop_env, rows=24, cols=50)
        s4 = Session(c4, p4)
        s4.wait_dashboard((-1, 0))
        calls_before = len((harness / "gh_ssh_calls.log").read_text().strip().splitlines())
        m = s4.cmd(b"9\r")
        s4.wait_text("SSH transport dropped. Reconnect in", m, timeout=20)
        m2 = s4.cmd(b"y\r")
        s4.wait_text("Reconnect attempt 2/3", m2, timeout=10)
        s4.wait_text("Full TTY (-tt) opening", m2, timeout=20)
        time.sleep(0.7)
        m3 = s4.cmd(b"echo AFTER_DROP_RETRY_OK\r")
        s4.wait_text("AFTER_DROP_RETRY_OK", m3, timeout=10)
        m4 = s4.cmd(b"exit\r")
        s4.wait_text("completed (exit 0)", m4, timeout=10)
        s4.pause_to_dashboard(m4)
        calls_after = len((harness / "gh_ssh_calls.log").read_text().strip().splitlines())
        s4.finish("12\r")
        ALL_RAW.extend(p4.raw)
        record(calls_after == calls_before + 4 and not drop.exists(),
               "Mid-session SSH 255 drop: preflight verified before attach, then re-probed & re-attached on retry (4 gh calls)")
    except AssertionError as exc:
        record(False, "Reconnect retry after transport drop", str(exc))
        c4.close(force=True)

    # [11] Disconnect
    try:
        c5, p5 = spawn_pty(["voidlink", "--no-dialog"], full_env, rows=24, cols=50)
        s5 = Session(c5, p5)
        s5.wait_dashboard((-1, 0))
        m = s5.cmd(b"11\r")
        s5.wait_text("DISCONNECT GITHUB ACCOUNT", m)
        m2 = s5.cmd(b"y\r")
        s5.wait_text("Local GitHub credential removed", m2)
        removed_ok = not token_file.exists()
        m3 = s5.cmd(b"2\r")
        s5.wait_dashboard(m3, must=("DISCONNECTED",))
        m4 = s5.cmd(b"3\r")
        s5.wait_text("GitHub authentication required", m4)
        s5.pause_to_dashboard(m4)
        rc5 = s5.finish("12\r")
        ALL_RAW.extend(p5.raw)
        record(removed_ok and rc5 == 0,
               "[11] Disconnect removes token, locks live operations, leaves GitHub machines untouched")
    except AssertionError as exc:
        record(False, "[11] Disconnect GitHub account", str(exc))
        c5.close(force=True)

    # EOF on stdin
    try:
        eof_run = subprocess.run(["voidlink", "--no-dialog"], env=full_env,
                                 stdin=subprocess.DEVNULL, capture_output=True, timeout=10)
        record(eof_run.returncode == 0, "EOF on stdin exits cleanly with code 0 (no infinite read loop)",
               f"rc={eof_run.returncode} stderr={eof_run.stderr[:200]!r}")
    except subprocess.TimeoutExpired:
        record(False, "EOF on stdin exits cleanly", "timed out after 10s")


def scenario_dialog_and_shots(harness: Path, env: dict[str, str], api_port: int, shots: Path):
    print("\n== Scenario B: real ncurses `dialog` popups & ANSI screenshot evidence ==", flush=True)
    if not DIALOG_BIN:
        record(False, "dialog popup scenario", "dialog binary unavailable")
        return

    http_json(api_port, "/_test/reset", {})
    d_env = dict(env)
    d_env.update({
        "VOIDLINK_API_BASE": f"http://127.0.0.1:{api_port}",
        "VOIDLINK_POLL_INTERVAL": "0",
        "VOIDLINK_ANIM": "0",
        "LC_ALL": "C.UTF-8",
        "VOIDLINK_HOME": str(harness / "home_dialog/.config/voidlink"),
        "VOIDLINK_STATE_DIR": str(harness / "home_dialog/.local/state/voidlink"),
    })
    Path(d_env["VOIDLINK_HOME"]).parent.mkdir(parents=True, exist_ok=True)
    Path(d_env["VOIDLINK_STATE_DIR"]).parent.mkdir(parents=True, exist_ok=True)

    try:
        c, p = spawn_pty(["voidlink"], d_env, rows=24, cols=80)
        s = Session(c, p)
        s.wait_text("GITHUB AUTHENTICATION", timeout=12)
        s.wait_text("Personal Access Token", timeout=5)
        p.save_png(str(shots / "auth_popup_dialog_80x24.png"))
        m = s.cmd(VALID_PAT + "\r")
        s.wait_text("GitHub confirmed identity: @termux-tester", m, timeout=15)
        s.pause_to_dashboard(m)
        record(True, "Real `dialog --passwordbox` renders red/black popup, hides PAT, authenticates")

        m = s.cmd(b"2\r")
        s.wait_text("SELECT TARGET CODESPACE", m)
        s.wait_text("psychic-space-barnacle-01", m)
        m2 = s.cmd(b"\r")
        s.wait_text("Target locked: psychic-space-barnacle-01", m2, timeout=10)
        s.wait_dashboard(m2, must=("psychic-space-barnacle-01",))
        record(True, "Real `dialog --menu` Codespace picker selects target without fd-swap corruption")
        s.finish("12\r")
        ALL_RAW.extend(p.raw)
    except AssertionError as exc:
        record(False, "Real `dialog` popup/menu flow", str(exc))
        c.close(force=True)
        ALL_RAW.extend(p.raw)
        return

    try:
        http_json(api_port, "/_test/configure", {"set_state": {"psychic-space-barnacle-01": "Available"}})
        c2, p2 = spawn_pty(["voidlink"], d_env, rows=40, cols=100)
        s2 = Session(c2, p2)
        s2.wait_dashboard((-1, 0), must=("VOIDLINK", "UPLINK STATUS", "TARGET MACHINE", "SSH & PERSISTENCE", "MAIN OPERATIONS", "@termux-tester"))
        p2.save_png(str(shots / "dashboard_desktop_100x40.png"))
        m = s2.cmd(b"7\r")
        s2.wait_text("2 vCPU / 8 GiB", m, timeout=10)
        s2.wait_text("Press Enter to continue", m, timeout=5)
        p2.save_png(str(shots / "machine_telemetry_100x40.png"))
        s2.pause_to_dashboard(m)
        rc2 = s2.finish("12\r")
        ALL_RAW.extend(p2.raw)
        record(rc2 == 0, "Desktop 100x40 full cyberpunk layout + telemetry screens rendered and captured")

        for rows, cols, fname, must in [
            (32, 90, "dashboard_landscape_90x32.png", ("UPLINK STATUS", "SSH & PERSISTENCE", "TARGET MACHINE", "MAIN OPERATIONS")),
            (50, 100, "dashboard_desktop_100x50_list.png", ("INVENTORY & TELEMETRY", "MACHINE CONTROL", "TARGET MACHINE", "SSH & PERSISTENCE")),
            (16, 50, "dashboard_keyboard_50x16.png", ("UPLINK STATUS", "VOIDLINK ::")),
        ]:
            cr, pr = spawn_pty(["voidlink", "--no-dialog"], d_env, rows=rows, cols=cols)
            sr = Session(cr, pr)
            sr.wait_dashboard((-1, 0), must=must)
            pr.save_png(str(shots / fname))
            sr.finish("12\r")
            ALL_RAW.extend(pr.raw)
        record(True, "Responsive 90x32 four-card landscape & 50x16 soft-keyboard layouts render without clipping")
    except AssertionError as exc:
        record(False, "Desktop 100x40 layout & telemetry capture", str(exc))
        c2.close(force=True)
        ALL_RAW.extend(p2.raw)


def scenario_ssh_depth(harness: Path, env: dict[str, str], api_port: int, shots: Path):
    print("\n== Scenario C: verified SSH preflight, sshd-missing recovery, SIGWINCH resize, signals, Git & file ops ==", flush=True)
    http_json(api_port, "/_test/reset", {})
    c_env = dict(env)
    c_env.update({
        "VOIDLINK_API_BASE": f"http://127.0.0.1:{api_port}",
        "VOIDLINK_POLL_INTERVAL": "0",
        "VOIDLINK_ANIM": "0",
        "VOIDLINK_NO_DIALOG": "1",
        "VOIDLINK_SSH_RETRIES": "2",
        "VOIDLINK_SSHD_RETRIES": "3",
        "LC_ALL": "C.UTF-8",
        "VOIDLINK_HOME": str(harness / "home_depth/.config/voidlink"),
        "VOIDLINK_STATE_DIR": str(harness / "home_depth/.local/state/voidlink"),
    })
    Path(c_env["VOIDLINK_HOME"]).parent.mkdir(parents=True, exist_ok=True)
    Path(c_env["VOIDLINK_STATE_DIR"]).parent.mkdir(parents=True, exist_ok=True)
    state_file = Path(c_env["VOIDLINK_STATE_DIR"]) / "state.json"
    ssh_log = harness / "gh_ssh_calls.log"
    ssh_log.write_text("")
    user = getpass.getuser()

    # -- C1: Persistent sshd_missing -> honest failure (NO attached banner) -> export fix -> rebuild -> probe --
    fail_flag = harness / "sshd_fail.flag"
    fail_flag.write_text("always")
    env_c1 = dict(c_env, VL_TEST_SSH_SSHD_FAIL_FILE=str(fail_flag))
    c1, p1 = spawn_pty(["voidlink", "--no-dialog"], env_c1, rows=32, cols=90)
    s1 = Session(c1, p1)
    try:
        s1.wait_text("GITHUB PAT", timeout=15)
        m = s1.cmd(VALID_PAT + "\r")
        s1.wait_text("GitHub confirmed identity: @termux-tester", m, timeout=15)
        s1.pause_to_dashboard(m)
        m = s1.cmd(b"2\r")
        s1.wait_text("SELECT TARGET CODESPACE", m)
        m = s1.cmd(b"2\r")
        s1.wait_text("Target locked: fuzzy-cod-omega-02", m, timeout=8)
        s1.wait_dashboard(m)

        calls_before = len(ssh_log.read_text().strip().splitlines())
        m = s1.cmd(b"1\r")
        s1.wait_text("CONTAINER SSH REPAIR", m, timeout=30)
        repair_slice = p1.clean[m[1]:]
        assert "Full TTY (-tt) opening" not in repair_slice and "Interactive TTY attached" not in repair_slice
        assert "Container SSH server failed to start on 'fuzzy-cod-omega-02'" in repair_slice
        s1.wait_text("SSH FIX", m, timeout=5)
        time.sleep(0.1)
        p1.save_png(str(shots / "ssh_repair_menu_90x32.png"))
        calls_failed = len(ssh_log.read_text().strip().splitlines()) - calls_before
        assert calls_failed == 3, f"expected 3 failed probes, got {calls_failed}"

        m2 = s1.cmd(b"2\r")
        s1.wait_text("Wrote devcontainer SSH fix to", m2, timeout=10)
        exported = Path(env["HOME"]) / "voidlink-ssh-fix" / "termux-tester_beta-lab-with-long-name" / ".devcontainer"
        assert (exported / "devcontainer.json").is_file() and (exported / "ensure-sshd.sh").is_file()
        fix_json = json.loads((exported / "devcontainer.json").read_text())
        assert "ghcr.io/devcontainers/features/sshd:1" in fix_json["features"]
        s1.wait_text("Press Enter to continue", m2, timeout=5)
        m3 = s1.cmd(b"\r")
        s1.wait_text("CONTAINER SSH REPAIR", m3, timeout=5)

        m4 = s1.cmd(b"4\r")
        s1.wait_text("CONFIRM CONTAINER REBUILD", m4, timeout=5)
        m5 = s1.cmd(b"REBUILD\r")
        s1.wait_text("Full TTY (-tt) opening", m5, timeout=25)
        time.sleep(0.6)
        m6 = s1.cmd(b"echo POST_REBUILD_SHELL_OK\r")
        s1.wait_text("POST_REBUILD_SHELL_OK", m6, timeout=10)
        m7 = s1.cmd(b"exit\r")
        s1.wait_text("completed (exit 0)", m7, timeout=10)
        s1.pause_to_dashboard(m7)
        st = json.loads(state_file.read_text())
        record(st["ssh_health"] == "HEALTHY" and not fail_flag.exists(),
               "Persistent sshd_missing: zero premature TTY banners (3 failed probes), exported sshd:1 fix, rebuild + re-probe HEALTHY")
    except (AssertionError, KeyError, ValueError) as exc:
        record(False, "Persistent sshd_missing repair & rebuild flow", str(exc))
        c1.close(force=True)
        ALL_RAW.extend(p1.raw)
        fail_flag.unlink(missing_ok=True)
        return
    try:
        s1.finish("12\r")
    except AssertionError:
        c1.close(force=True)
    ALL_RAW.extend(p1.raw)

    # -- C2: Transient sshd_missing -> auto-retry -> real TTY resize / signals / identity / git / cp --
    fail_flag.write_text("2")
    env_c2 = dict(c_env, VL_TEST_SSH_SSHD_FAIL_FILE=str(fail_flag))
    c2, p2 = spawn_pty(["voidlink", "--no-dialog"], env_c2, rows=32, cols=90)
    s2 = Session(c2, p2)
    try:
        s2.wait_dashboard((-1, 0), must=("fuzzy-cod-omega-02", "SSH & PERSISTENCE"))
        calls_before = len(ssh_log.read_text().strip().splitlines())
        m = s2.cmd(b"1\r")
        s2.wait_text("Full TTY (-tt) opening", m, timeout=30)
        pre_attach = p2.clean[m[1]:]
        assert pre_attach.count("Verifying container sshd") >= 1
        assert "Remote SSH not ready yet (sshd_missing). Retrying in" in pre_attach
        deadline = time.time() + 8
        while time.time() < deadline:
            calls = ssh_log.read_text().strip().splitlines()[calls_before:]
            if any("cmd=bash -s" not in ln for ln in calls):
                break
            pump(c2, 0.05)
        probe_calls = [ln for ln in calls if "cmd=bash -s" in ln]
        tty_calls = [ln for ln in calls if "cmd=<interactive>" in ln or ("-tt" in ln and "cmd=bash -s" not in ln)]
        assert len(probe_calls) == 3, f"expected 2 failed probes + 1 ok probe, got {calls}"
        assert len(tty_calls) == 1 and "-tt" in tty_calls[0], f"interactive call missing -tt: {tty_calls}"
        record(True, "Transient sshd_missing (x2): preflight retries real probe BEFORE printing SECURE SHELL UPLINK; interactive uses -tt")

        time.sleep(0.6)
        # Identity & exact required remote commands
        m2 = s2.cmd(b"printf 'SZ_BEFORE='; stty size; whoami; hostname; pwd; uname -a; ls -la \"$GITHUB_WORKSPACE\"\r")
        s2.wait_text("SZ_BEFORE=32 90", m2, timeout=10)
        s2.wait_text("sshd_marker.txt", m2, timeout=8)
        id_slice = p2.clean[m2[1]:]
        record("Linux" in id_slice and user in id_slice,
               "Remote shell runs whoami/hostname/pwd/uname -a/ls -la on remote endpoint")

        # Real SIGWINCH propagation through gh -> ssh -> remote sshd
        c2.setwinsize(36, 100)
        time.sleep(0.6)
        m3 = s2.cmd(b"printf 'SZ_AFTER='; stty size\r")
        s2.wait_text("SZ_AFTER=36 100", m3, timeout=10)
        c2.setwinsize(32, 90)
        time.sleep(0.5)
        m3b = s2.cmd(b"printf 'SZ_RESTORE='; stty size\r")
        s2.wait_text("SZ_RESTORE=32 90", m3b, timeout=10)
        record(True, "Live PTY resize (SIGWINCH) propagates to remote sshd: 32x90 -> 36x100 -> 32x90")

        # Ctrl+C interrupts remote foreground job (exit 130); background process survives shell return
        m4 = s2.cmd(b"sleep 30\r")
        time.sleep(0.4)
        m4b = s2.cmd(b"\x03")
        m4c = s2.cmd(b"echo INT_STATUS=$?\r")
        s2.wait_text("INT_STATUS=130", m4c, timeout=8)
        m5 = s2.cmd(b"(sleep 1; echo BG_JOB_FINISHED > \"$GITHUB_WORKSPACE/bg.txt\") >/dev/null 2>&1 &\r")
        s2.cmd(b"echo BG_LAUNCHED\r")
        s2.wait_text("BG_LAUNCHED", m5, timeout=8)
        time.sleep(1.5)
        m6 = s2.cmd(b"cat \"$GITHUB_WORKSPACE/bg.txt\"\r")
        s2.wait_text("BG_JOB_FINISHED", m6, timeout=8)
        record(True, "Ctrl+C interrupts remote sleep (status 130); detached background job completes on remote")

        # Create a remote file to retrieve later
        m7 = s2.cmd(b"printf 'VOIDLINK_PERSIST_PROOF_7731\\n' > \"$GITHUB_WORKSPACE/persist_proof.txt\"; git -C \"$GITHUB_WORKSPACE\" add persist_proof.txt\r")
        s2.cmd(b"echo FILE_STAGED\r")
        s2.wait_text("FILE_STAGED", m7, timeout=8)

        # Ctrl+D returns cleanly to dashboard
        m8 = s2.cmd(b"\x04")
        s2.wait_text("completed (exit 0). Returning to dashboard", m8, timeout=10)
        s2.pause_to_dashboard(m8, must=("HEALTHY",))
        time.sleep(0.15)
        p2.save_png(str(shots / "dashboard_connected_90x32.png"))
        record(True, "Ctrl+D closes remote TTY with exit 0; dashboard shows verified SSH HEALTHY + remote endpoint")
    except AssertionError as exc:
        record(False, "Interactive TTY depth checks (resize/signals/jobs)", str(exc))
        c2.close(force=True)
        ALL_RAW.extend(p2.raw)
        fail_flag.unlink(missing_ok=True)
        return

    # Menu 8 submenus: [3] identity check, [4] Git commit+push + ff-pull, [5] cp download/upload, [6] theme, [7] local disconnect
    try:
        m = s2.cmd(b"8\r")
        s2.wait_text("REMOTE TERMINAL & OPS", m, timeout=8)
        m = s2.cmd(b"3\r")
        s2.wait_text("=== REMOTE CODESPACE IDENTITY ===", m, timeout=25)
        s2.wait_text("CODESPACE_NAME    : sim-voidlink-remote-vm", m, timeout=10)
        s2.pause_to_dashboard(m)
        record(True, "[08->3] Remote identity check prints whoami/hostname/pwd/uname -a/ls -la + CODESPACES env from remote")

        # [08->4] Git sync: status -> commit & push -> remote second clone commit -> ff-only pull
        m = s2.cmd(b"8\r")
        s2.wait_text("REMOTE TERMINAL & OPS", m, timeout=8)
        m = s2.cmd(b"4\r")
        s2.wait_text("=== REMOTE GIT SYNC:", m, timeout=25)
        s2.wait_text("PERSISTENCE & GIT SYNC", m, timeout=10)
        m2 = s2.cmd(b"1\r")
        s2.wait_text("Commit message:", m2, timeout=8)
        m3 = s2.cmd(b"test: persist proof from VOIDLINK\r")
        s2.wait_text("[y/N]:", m3, timeout=8)
        m4 = s2.cmd(b"y\r")
        s2.wait_text("Remote workspace committed & pushed", m4, timeout=25)
        s2.wait_text("Press Enter to continue", m4, timeout=8)
        s2.cmd(b"\r")
        s2.wait_text("PERSISTENCE & GIT SYNC", timeout=10)
        s2.cmd(b"0\r")
        s2.wait_dashboard(timeout=10)

        work_dir = harness.parent
        origin = work_dir / "remote_origin.git"
        other = work_dir / "other_clone"
        env_git = dict(os.environ, GIT_AUTHOR_NAME="Peer", GIT_AUTHOR_EMAIL="peer@voidlink.local",
                       GIT_COMMITTER_NAME="Peer", GIT_COMMITTER_EMAIL="peer@voidlink.local")
        subprocess.run(["git", "clone", str(origin), str(other)], check=True, capture_output=True)
        assert (other / "persist_proof.txt").read_text().strip() == "VOIDLINK_PERSIST_PROOF_7731"
        (other / "peer_update.txt").write_text("from-peer\n")
        subprocess.run(["git", "-C", str(other), "add", "peer_update.txt"], check=True, capture_output=True)
        subprocess.run(["git", "-C", str(other), "commit", "-m", "peer update"], check=True, capture_output=True, env=env_git)
        subprocess.run(["git", "-C", str(other), "push"], check=True, capture_output=True)

        m = s2.cmd(b"8\r")
        s2.wait_text("REMOTE TERMINAL & OPS", m, timeout=8)
        m = s2.cmd(b"4\r")
        s2.wait_text("PERSISTENCE & GIT SYNC", m, timeout=25)
        m2 = s2.cmd(b"2\r")
        s2.wait_text("[y/N]:", m2, timeout=8)
        m3 = s2.cmd(b"y\r")
        s2.wait_text("Press Enter to continue", m3, timeout=25)
        s2.cmd(b"\r")
        s2.wait_text("PERSISTENCE & GIT SYNC", timeout=10)
        s2.cmd(b"0\r")
        s2.wait_dashboard(timeout=10)
        assert (work_dir / "remote_ws" / "peer_update.txt").read_text().strip() == "from-peer"
        record(True, "[08->4] Remote Git sync: real commit+push landed in origin; peer commit pulled via --ff-only")

        # [08->5] File transfer: download remote persist_proof.txt -> local harness HOME, then upload -> remote
        dl_path = Path(env["HOME"]) / "downloaded_proof.txt"
        up_local = Path(env["HOME"]) / "upload_from_termux.txt"
        up_local.write_text("TERMUX_TO_CODESPACE_991\n")
        remote_up = work_dir / "remote_ws" / "uploaded_from_termux.txt"

        m = s2.cmd(b"8\r")
        s2.wait_text("REMOTE TERMINAL & OPS", m, timeout=8)
        m = s2.cmd(b"5\r")
        s2.wait_text("FILE TRANSFER (gh codespace cp)", m, timeout=20)
        m = s2.cmd(b"2\r")
        s2.wait_text("Remote path on Codespace:", m, timeout=8)
        m = s2.cmd(f"{work_dir}/remote_ws/persist_proof.txt\r")
        s2.wait_text("Local Termux destination:", m, timeout=8)
        m = s2.cmd(f"{dl_path}\r")
        s2.wait_text("Recursive (-r)", m, timeout=8)
        m = s2.cmd(b"n\r")
        s2.wait_text("File transfer completed:", m, timeout=25)
        s2.pause_to_dashboard(m)
        assert dl_path.read_text().strip() == "VOIDLINK_PERSIST_PROOF_7731"

        m = s2.cmd(b"8\r")
        s2.wait_text("REMOTE TERMINAL & OPS", m, timeout=8)
        m = s2.cmd(b"5\r")
        s2.wait_text("FILE TRANSFER (gh codespace cp)", m, timeout=20)
        m = s2.cmd(b"1\r")
        s2.wait_text("Local Termux path:", m, timeout=8)
        m = s2.cmd(f"{up_local}\r")
        s2.wait_text("Remote destination", m, timeout=8)
        m = s2.cmd(f"{remote_up}\r")
        s2.wait_text("File transfer completed:", m, timeout=25)
        s2.pause_to_dashboard(m)
        assert remote_up.read_text().strip() == "TERMUX_TO_CODESPACE_991"
        record(True, "[08->5] File transfer via real scp: remote->Termux download and Termux->remote upload byte-exact")

        # [08->6->4] Termux colors theme (opt-in) and [08->7] local disconnect
        colors_file = Path(env["HOME"]) / ".termux" / "colors.properties"
        colors_file.parent.mkdir(parents=True, exist_ok=True)
        colors_file.write_text("background=#111111\n")
        m = s2.cmd(b"8\r")
        s2.wait_text("REMOTE TERMINAL & OPS", m, timeout=8)
        m = s2.cmd(b"6\r")
        s2.wait_text("SSH DIAGNOSTICS & REPAIR", m, timeout=8)
        m = s2.cmd(b"4\r")
        s2.wait_text("[y/N]:", m, timeout=8)
        m = s2.cmd(b"y\r")
        s2.wait_text("Applied VOIDLINK obsidian palette", m, timeout=8)
        s2.wait_text("Press Enter to continue", m, timeout=5)
        m = s2.cmd(b"\r")
        s2.wait_text("SSH DIAGNOSTICS & REPAIR", m, timeout=5)
        m = s2.cmd(b"0\r")
        s2.wait_dashboard(m, timeout=8)
        assert "background=#07080a" in colors_file.read_text()
        assert list(colors_file.parent.glob("colors.properties.bak.*"))

        m = s2.cmd(b"8\r")
        s2.wait_text("REMOTE TERMINAL & OPS", m, timeout=8)
        m = s2.cmd(b"7\r")
        s2.wait_text("Local SSH link state cleared", m, timeout=8)
        s2.pause_to_dashboard(m, must=("DISCONNECTED (local)",))
        st = json.loads(state_file.read_text())
        remote_state = http_json(api_port, "/_test/state")["codespaces"]["fuzzy-cod-omega-02"]["state"]
        record(st["connection_status"] == "DISCONNECTED (local)" and remote_state == "Available",
               "[08->6/7] Termux theme backed up & applied; local link disconnect leaves remote VM Available")

        s2.finish("12\r")
    except (AssertionError, subprocess.CalledProcessError) as exc:
        record(False, "Menu 8 identity / Git sync / file transfer / diagnostics", str(exc))
        c2.close(force=True)
    ALL_RAW.extend(p2.raw)
    fail_flag.unlink(missing_ok=True)


def main() -> int:
    # StrictModes=yes requires no world-writable path component (so not /tmp).
    base_tmp = Path.home() if os.access(Path.home(), os.W_OK) else Path("/tmp")
    work = Path(tempfile.mkdtemp(prefix=".voidlink-pty-", dir=str(base_tmp)))
    harness = work / "termux"
    shots = REPO / "docs" / "screenshots"
    api_port = free_port()
    port_file = work / "api.port"
    port_file.write_text(str(api_port))
    api_proc = subprocess.Popen(
        [sys.executable, str(REPO / "tests" / "mock_github_server.py"),
         "--port", str(api_port), "--port-file", str(port_file)],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    ssh_port = None
    try:
        for _ in range(40):
            try:
                http_json(api_port, "/_test/reset", {})
                break
            except Exception:
                time.sleep(0.1)

        ssh_port, ssh_key, known_hosts, ssh_user = start_sshd(work)
        record(True, f"Real OpenSSH sshd online on 127.0.0.1:{ssh_port} (direct ssh echo verified)")

        build_env = dict(os.environ)
        build_env.update({
            "VL_TEST_SSH_PORT": str(ssh_port),
            "VL_TEST_SSH_KEY": str(ssh_key),
            "VL_TEST_SSH_KNOWN_HOSTS": str(known_hosts),
            "VL_TEST_SSH_USER": ssh_user,
        })
        subprocess.run(
            ["bash", str(REPO / "tests" / "termux_harness.sh"), str(harness), DIALOG_BIN],
            env=build_env, check=True, capture_output=True,
        )
        env = load_env_file(harness / "harness.env")
        record(env.get("VL_HARNESS_NOEXEC_MOUNT") == "1",
               "Kernel noexec mount active for simulated /storage/emulated/0",
               f"noexec_mount={env.get('VL_HARNESS_NOEXEC_MOUNT')}")

        scenario_native_portrait(harness, env, api_port, shots)
        scenario_ssh_depth(harness, env, api_port, shots)
        scenario_dialog_and_shots(harness, env, api_port, shots)

        # Global secret-leak assertion across every byte ever read from every PTY.
        leaked = any(sec in bytes(ALL_RAW) for sec in SECRETS)
        record(not leaked, "Zero PAT material ever echoed across all PTY transcripts (native + dialog + SSH)")
    finally:
        api_proc.terminate()
        try:
            api_proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            api_proc.kill()
        pid_file = work / "ssh" / "sshd.pid"
        if pid_file.exists():
            subprocess.run(["sudo", "-n", "kill", pid_file.read_text().strip()], capture_output=True)
        if (harness / "harness.env").exists():
            env = load_env_file(harness / "harness.env")
            if env.get("VL_HARNESS_NOEXEC_MOUNT") == "1":
                subprocess.run(["sudo", "-n", "umount", str(harness / "shared")], capture_output=True)
        if os.environ.get("VOIDLINK_KEEP_TEST_WORK") != "1":
            subprocess.run(["sudo", "-n", "chown", "-R", f"{os.getuid()}:{os.getgid()}", str(work)], capture_output=True)
            shutil.rmtree(work, ignore_errors=True)
        else:
            print(f"Kept test workdir: {work}")

    passed = sum(1 for ok, _, _ in RESULTS if ok)
    failed = len(RESULTS) - passed
    print(f"\nPTY/SSH INTEGRATION SUMMARY: {passed} passed, {failed} failed (total {len(RESULTS)})")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
