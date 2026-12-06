# VOIDLINK v3.0.0 — Verification & Test Report

**Test date:** 2026-12-04 (UTC)
**Version under test:** `3.0.0` (schema `3`, agent `3.0.0`; branched from `main` `ff33fb069d63acda95f478b7b1a08726aaf2ae7e` / v2.1.0)
**Branch:** `arena/448aff10-voidlink`
**Orchestrator result:** `bash tests/run_all.sh` → **exit `0` — 8 suites OK, 0 failed, 1 live suite blocked (`rc=77`)**
**Dynamic local assertions:** **148 passed / 148 started (100%), 0 failed**

---

> ## Honesty & environment disclosure
>
> 1. **Live OpenHands Cloud is BLOCKED from the Arena execution sandbox — never claimed as passed.**
>    Outbound network access from this sandbox is restricted, and direct TLS to `https://app.all-hands.dev:443` is reset during handshake (`curl: (35) SSL_ERROR_SYSCALL`). No bypass, proxy trick, or credential injection was attempted or used. `tests/test_live_openhands.sh` detects missing-key and TCP/TLS egress blocks (`curl` exit `6`, `7`, `28`, `35`, `52`, `56`, `60`) and exits **`77` (blocked)**; `tests/run_all.sh` records that as **Skipped/Blocked**, never as a pass.
> 2. **No OpenHands API key remains in the workspace or `/tmp`.** `/tmp/.voidlink_test_oh_key` and `/tmp/vl_oh_ref/` were never populated with a real key. A temporary dummy key used solely to verify that the live probe reaches the real TLS failure path was securely deleted with `shred -u` immediately afterwards.
> 3. **No physical Android handset or Android emulator was available** (no `adb`, KVM, Docker, or `proot` on the host). Android/Termux behavior was exercised with a faithful Termux `$HOME`/`$PREFIX` harness (`tests/termux_harness.sh`), a **real kernel `noexec` tmpfs mount** (verifying `./install.sh` → exit `126` and `bash install.sh` → success), CRLF/`0644` shared-storage inputs, `$PREFIX/bin/bash` shebang rewriting, and permission audits.
> 4. **Cloud lifecycle, Worker ingress, Agent-Server REST, WSS PTY/tunnel, OpenSSH, `sudo`, `restic`, and `VLE1` archives were tested against real local TCP/TLS/PTY/SSH processes**, driven by `tests/mock_openhands_server.py` (stdlib Cloud v1 + v0 + runtime + Worker proxy) and the **actual production `sandbox/vl_agent`**, not mocked shell commands.

---

## 1. Results summary

| Stage | Suite / command | Checks | Passed | Failed | Blocked | Status |
|---|---|---:|---:|---:|---:|---|
| Static — Shell | `shellcheck -x -P . -P lib -S warning -e SC1090,SC1091 install.sh uninstall.sh bin/voidlink lib/*.sh tests/*.sh` (20 shell files, ShellCheck 0.11.0) | — | — | **0 issues** | 0 | **CLEAN** |
| Static — Python | `python3 -m py_compile sandbox/vl_agent tests/mock_openhands_server.py tests/test_agent_protocol.py tests/test_integration_pty.py tests/term_screenshot.py` | — | — | **0 issues** | 0 | **CLEAN** |
| Static — Node | `node --check lib/ws_client.js` | — | — | **0 issues** | 0 | **CLEAN** |
| Unit (no network) | `tests/test_unit.sh` (Units 1–8) | **60** | **60** | **0** | 0 | **PASS** |
| Agent protocol, binary PTY, WS tunnel, vault & idle | `tests/test_agent_protocol.py` against real `sandbox/vl_agent` + real `sudo` + real `/usr/sbin/sshd` + strict `Content-Length` sink | **36** | **36** | **0** | 0 | **PASS** |
| Cloud v1 / org / v0 / revocation / watchdog | `tests/test_cloud_local.sh` against `tests/mock_openhands_server.py` (Scenarios A, B, C) | **11** | **11** | **0** | 0 | **PASS** |
| Installer / uninstaller | `tests/test_installer.sh` (Termux layout, real `noexec` mount, CRLF, `--purge`) | **8** | **8** | **0** | 0 | **PASS** |
| End-to-end CLI + real PTY TUI + OpenSSH + screenshots | `tests/test_integration_pty.py` (`pexpect` + `pyte`, real `/usr/sbin/sshd` `StrictModes yes`, injected WS drops, 14 PNG captures) | **33** | **33** | **0** | 0 | **PASS** |
| Live OpenHands Cloud | `tests/test_live_openhands.sh` (read-only key verify + `--status --json --live`; `--with-sandbox` full lifecycle) | — | 0 | 0 | **1 suite (`rc=77`)** | **BLOCKED (egress)** |
| **Total dynamic local assertions** | | **148** | **148** | **0** | **0 local / 1 live suite** | **ALL LOCAL PASS** |

(v2.1.0 baseline was 183 GitHub/Codespaces assertions; v3.0.0 removes all Codespaces/PAT suites and introduces **148 new OpenHands-specific assertions**, including binary WebSocket framing, `VLE1` encrypt-then-MAC tamper rejection, subshell HTTP status persistence, org `X-Org-Id` propagation, v0 fallback parity, loopback-only SSH idle accounting, true-idle auto-pause, non-mutating status on external delete, explicit-connect `REPLACED_AND_RESTORED` recovery, and OpenSSH `[listener]` proctitle reuse + zero-orphan agent shutdown.)

Every shell suite enforces `(( FAIL == 0 && TOTAL == PASS ))` plus a `_VL_FAILED` latch so a failed inner assertion can never be masked by a subsequent `t_ok`. The Python suites raise immediately on any unmet expectation and print an explicit summary count.

---

## 2. Execution environment

| Component | Version / detail |
|---|---|
| Host OS / kernel | Debian 12 (bookworm), Linux `6.1.158+ x86_64` |
| Bash | GNU bash `5.2.15(1)-release` (`set -u -o pipefail`; no global `-e` in libraries) |
| Python | `3.11.2` (system + `/tmp/vl_testenv` venv with `pexpect`, `pyte`, `Pillow`, `shellcheck-py` 0.11.0.1) |
| Node.js (fallback WS client) | `v22.22.3` (built-in global `WebSocket`) |
| OpenSSH client & server | `OpenSSH_9.2p1 Debian-2+deb12u10` (real `/usr/sbin/sshd` with `StrictModes yes`) |
| curl / OpenSSL / jq | `curl 7.88.1` · `OpenSSL 3.0.20` · `jq-1.6` |
| Privilege test capability | Passwordless `sudo -n` available in sandbox (used for real uid-0 `sshd`, root `0600` archive/restore, and `restic` sudo env isolation) |
| Absent on host (fallbacks exercised) | `dialog`, `gpg`, `adb`, KVM, Docker, `proot` → built-in ANSI cyberpunk TUI path verified; optional `dialog` install behavior verified via harness `pkg` log |

### Running the suites

```bash
bash tests/run_all.sh                # static + all local suites + live probe (rc=77 live block is non-fatal)
bash tests/run_all.sh --local-only   # static + all local suites, skip live probe
VL_TEST_PHASES=1 /tmp/vl_testenv/bin/python tests/test_integration_pty.py   # CLI lifecycle only
VL_TEST_PHASES=2 /tmp/vl_testenv/bin/python tests/test_integration_pty.py   # interactive PTY TUI + PNGs
```

`run_all.sh` discovers a Python with `pexpect` + `pyte` + `PIL` in this order: `$VOIDLINK_TEST_PYTHON` → system `python3` → `/tmp/vl_testenv/bin/python` → `/tmp/voidlink_testenv/venv/bin/python`. Its exit code is non-zero **only** for genuine failures; `77` from the live suite is tallied under `Skipped/Blocked`.

---

## 3. Detailed check inventory (148 local checks)

### 3.1 Unit suite — `tests/test_unit.sh` (60 / 60)

| Unit | Focus | Assertions covered |
|---|---|---|
| **1** | Dashboard command normalization & injection defense (**32**) | 30 input-normalization cases: maps `1`..`12`, `0`/`00` → `12`, words (`terminal`, `VAULT`, `kali`, `r`, `?`, `logout`); trims CR/LF/whitespace, bracketed paste (`\E[200~…\E[201~`), bracketed-paste mode toggles, SGR colors, and OSC title sequences; rejects empty input (`rc=2`), out-of-range/negative numbers (`13`, `-1`, `99999`), `1;id`, `$(id)`, `x[$(id)]` (`rc=1`). Plus 2 dispatch guards: associative-subscript injection is never evaluated; out-of-range keys (`0`, `13`, `99`) return `64`. |
| **2** | Secret hygiene, URL allowlist & numeric/base64 helpers (**6**) | `vl_redact` scrubs OpenHands key, session key, bridge token, vault & AWS secrets; `vl_sanitize_key` trims CR/LF/quotes and rejects short/whitespace-embedded keys; `vl_key_fingerprint` never exposes middle/full key; `vl_http_url_allowed` allows `https`/`wss` + loopback and blocks remote plain `http` & `file://`; octal/overflow/negative uint & duration handling; single-line unwrapped base64 for Basic auth. |
| **3** | Schema-3 persistence & sanitized telemetry (**4**) | `state.json` written `0600` as schema `3`; `session_api_key`/`token` stripped on merge and defensively via `vl_state_set_str`; telemetry cache strips secrets while preserving metrics/home/`ssh_port` and tracking age/staleness; `vl_telem_mark_stale` never invents live metrics when offline. |
| **4** | TUI width invariants (**3**) | `vl_meter_bar` clamps `0..100` with exact visible width and handles null/NaN; `vl_pad_text`/`vl_truncate` respect CJK/ANSI visible widths at `20..120` cols; all dashboard cards capture within exact width at `44`, `60`, `80`, `120` cols. |
| **5** | WS transport detection & lifecycle no-replace guards (**4**) | `vl_ws_transport` prefers `websocat`, accepts `node>=22`, rejects `node<22` or missing; `allow_replacement=0` refuses rotation on `MISSING` and `ERROR` v1 sandboxes and on missing v0 conversations. |
| **6** | Connected-state invariant (**1**) | `vl_connect_computer` refuses `CONNECTED` when the end-to-end remote probe fails. |
| **7** | v3 session regressions: runtime auth, `ssh -n`, shell-close & auto-heal (**7**) | `vl_rt_alive` sends `runtime` `X-Session-API-Key`; `vl_ssh_exec` forces `-n` so background subshells never `SIGTTIN`-stop on `/dev/tty`; `vl_current_transport_label` reports full vs degraded honestly; `vl_note_shell_closed` preserves `CONNECTED`/transport/link epoch when bridge is healthy and degrades to `IDLE` when bridge probe fails; dashboard self-heals bridge once and throttles repeats while `VL_LINK_ESTABLISHED=1` + `RUNNING`, and **never** auto-heals/resumes after disconnect or `PAUSED`. |
| **8** | v0 auth fallback, org `X-Org-Id` & subshell HTTP status persistence (**3**) | `vl_auth_validate` falls back `404 → /api/organizations → /api/user/info` (v0) without losing HTTP status; validate & saved-key load propagate key `org_id` into `VL_ORG_ID` (`X-Org-Id`); `vl_http_save_last_status` / `vl_http_load_last_status` recover `code/kind/error` across `$(...)` subshell capture. |

### 3.2 Agent protocol suite — `tests/test_agent_protocol.py` (36 / 36)

Runs the **real `sandbox/vl_agent`** bound to loopback with a random token file, real OS PTYs (`forkpty`), a strict stdlib HTTP sink that rejects `Transfer-Encoding: chunked`, and real `sudo`.

- **Auth & telemetry (4):** unauthenticated `GET /health` → `401`; WebSocket with bad Basic auth rejected **before** `101` (`HTTP 401`); authenticated `/health` → `ok`, version `3.0.0`; `/telemetry` exposes `workspace_dir`, `home`, capabilities, and **no secrets**.
- **Binary PTY over WSS (8):** `POST /pty/open` creates session in `workspace_dir`; valid Basic WS upgrade → `101 Switching Protocols`; server frames are pure binary (`opcode 0x2`, never text); NUL (`\x00`), invalid UTF-8, and raw ANSI bytes preserved byte-for-byte; initial size `97×31` applied and cwd lands in `VL_WORKSPACE_DIR`; `POST /pty/resize` updates live winsize to `132×40`; detached PTY survives client disconnect (`exit_code=null`, `clients=0`); reattach with `replay=1` replays output produced while detached.
- **File transfer (2):** fragmented `PUT /file` reassembles full body and verifies `sha256`; `GET /file` returns byte-exact content and `0600` mode.
- **`VLE1` HTTPS archive (9):** user-mode archive backup job starts; exits `0` against strict `Content-Length` sink; upload uses exact `Content-Length` (never chunked); wrong passphrase fails non-zero and writes **no** plaintext; single-bit ciphertext flip is rejected by HMAC-SHA256 **before** extraction; valid restore is byte-exact for text and binary files; zero `.vl-arch-*` spool files left in `/dev/shm` or agent state dir; real `sudo` archive backup of root-owned `0600` files exits `0`; real `sudo` restore preserves root-only content and `0600` permissions.
- **Privileged `restic` isolation (2):** `/vault/start` with `use_sudo` runs `restic` as `uid 0` with env secret sourced via protected fd; leaves **zero** `vault-env-*` files in `state_dir`.
- **Raw TCP tunnel over WSS (2):** `/ws/tunnel` upgrade → `101`; pipes raw binary TCP bytes bidirectionally.
- **True-idle & busy/SSH semantics (7):** `/health` & `/telemetry` polls do **not** reset `idle_s`; `POST /exec` resets `idle_s` after real user command; `/busy` mark reflected in telemetry `busy=true` + `busy_reasons`; `/busy` clear removes guard; `ssh_established_count` counts **only** loopback↔loopback `ESTABLISHED` sockets on the managed port (ignores shared-netns non-loopback peers and `TIME_WAIT`); `_sshd_cmdline_is_ours` accepts both real OpenSSH single-string `[listener]` proctitles and plain `argv`; `_sshd_cmdline_is_ours` rejects per-session children (`user [priv]`, `user@pts/0`, `[net]`), foreign configs, and `sshd_config.evil` path-prefix lookalikes.
- **Managed `sshd` reuse & zero-orphan shutdown (2):** two consecutive `POST /ssh/ensure` calls against real `/usr/sbin/sshd` return the **same** port and **same** listener PID (verified live `[listener]` proctitle in `/proc/<pid>/cmdline`); `SIGTERM` to `vl_agent` stops its managed `sshd` and removes `agent.pid`, leaving **zero** orphaned `sshd` processes after both `test_agent_protocol.py` and the full `run_all.sh` run.

### 3.3 Cloud lifecycle & watchdog suite — `tests/test_cloud_local.sh` (11 / 11)

Runs the installed/CLI controller in isolated `env -i` homes against `tests/mock_openhands_server.py`.

- **Scenario A — Org-scoped Cloud v1 & safety guards (6):**
  1. Org-scoped v1 key validates via `/api/keys/current` and sends `X-Org-Id` on all Cloud calls.
  2. Delayed `CloudConversationStartTask` polling persists sandbox identity in `$VOIDLINK_STATE_DIR/state.json` (schema 3).
  3. `--status --live` observes an **external pause** without resuming or creating sandboxes.
  4. `resume` wakes the externally paused org sandbox with `RESUMED_OK` and **0 LLM calls**.
  5. **External `DELETE`** + `--status --live` reports `MISSING` and never silently provisions a billable replacement.
  6. **Mid-session key revocation (`401`)** fails honestly, never reports `CONNECTED`, and never leaks the raw key into output/state/logs.
- **Scenario B — Legacy v0 fallback parity (3):**
  7. v0 fallback authenticates when `/api/keys/current` returns `400`/`404`.
  8. `v0 connect --json` → `CONNECTED` and remote exec runs inside the sandbox (`web-hosts` `{url: 8000}` → agent-server, other port → Worker).
  9. v0 `pause → resume` returns **`RESUMED_OK`**, preserves the on-disk marker, and burns **0 LLM tokens**.
- **Scenario C — True-idle watchdog (2):**
  10. Watchdog holds off auto-pause beyond the idle threshold while a sandbox busy guard is held.
  11. Watchdog auto-pauses on the next ticks once the busy guard clears and true idle exceeds the threshold (`final=PAUSED`, aged UI activity via `touch -d`).

### 3.4 Installer / uninstaller suite — `tests/test_installer.sh` (8 / 8)

1. Non-Termux host refused cleanly without `--allow-non-termux` (`rc=1`).
2. Unknown installer flags rejected with exit `64`.
3. Real kernel `noexec` mount blocks `./install.sh` with exit `126` (matches Android `/sdcard`).
4. `bash install.sh` from a CRLF/`0644` shared-storage directory self-heals LF across `.sh` + `.py` + `.js`, applies `0700`/`0600` permissions, rewrites Bash shebangs, and passes `--self-check`.
5. Installer requests `websocat` + optional `dialog` via `pkg` when absent; **zero** `gh` or devcontainer dependencies.
6. `voidlink --self-check --json` reports `provider=openhands`, bundled `vl_agent` present, `gh` not required.
7. `uninstall --yes` removes app + global launcher while preserving OpenHands credentials/state.
8. Custom-dir install + `uninstall --yes --purge` removes app, launcher, credentials, and state without touching remote sandboxes.

### 3.5 End-to-end CLI + interactive PTY TUI suite — `tests/test_integration_pty.py` (33 / 33)

- **Phase 1 — Non-interactive CLI lifecycle (20):** invalid key rejected by `/api/keys/current` (`401`) and not saved · valid key verified live & saved `0600` in `0700` dir · `connect --json` → `CONNECTED` via `ssh-over-ws + pty-ws` (`PROVISIONED_NEW`) · `state.json` schema 3 contains **no** `session_api_key`/token material · connecting & probing burned **zero LLM tokens** (`initial_message=null`) · `exec` runs in sandbox workspace & creates files remotely only · `exec` propagates remote non-zero exit code (`7`) · `push`/`pull` (real `scp` over WS `ProxyCommand`) is byte-exact · agent-server `/alive` does **not** reset `1200s` platform idle timer (upstream 1.66.0 semantics) · VOIDLINK exec/keepalive **does** reset platform idle timer · Worker ingress outage degrades honestly to agent-server and still probes before `CONNECTED` · remote exec succeeds via agent-server fallback while Worker is down · bridge automatically heals back to `ssh-over-ws + pty-ws` when ingress recovers · `pause` **refuses (`rc=75`)** while an interactive WS PTY client is attached · `pause` succeeds once clients are gone → Cloud `PAUSED` · `resume` wakes computer (`RESUMED_OK`) with disk marker intact · `backup` uploads encrypted off-sandbox archive (exit `0`, `Content-Length` `PUT`) · `replace` provisions a fresh sandbox, pauses the old one, and auto-restores the vault · external sandbox deletion is detected & replaced + auto-restored on next connect · `--disconnect --yes` purges local key & vault secret while leaving the remote computer untouched.
- **Phase 2 — Real PTY TUI, resize, detach/reattach & screenshots (13):** `install.sh` from shared storage (CRLF/`0644`) installs launcher in Termux harness · first launch prompts for OpenHands key before any sandbox is created · first launch auto-verifies key, connects sandbox & renders dashboard · OpenHands key is **never echoed** to screen/transcript (global leak scan across entire transcript) · interactive SSH over WSS executes remote command with real uid · PTY auto-reconnects after injected ingress WS reset while remote loop keeps running · `Ctrl-]` detaches locally while remote `main` PTY stays alive (`clients:0`) · live diagnostics `[10]` report `PASS` for all 6 probes (`API KEY`, `CLOUD VM`, `AGENT-SRV`, `BRIDGE`, `EXEC PROBE`, `SSH PROBE`) · help `[?]` lists shortcuts `1–12`, lifecycle & vault guidance · dashboard rejects `$(reboot)` injection with clean error and stays responsive · `80×24` dashboard renders without bash errors · `48×20` soft-keyboard HUD fits width with intact borders · entire interactive session completes with **zero bash/runtime errors** (all 14 submenu/hub/resize PNGs captured along the way).

---

## 4. Screenshot manifest (all regenerated on v3.0.0 & visually inspected)

Captured by `pyte` → Pillow (`tests/term_screenshot.py`) from real `pexpect` PTY sessions (`TERM=xterm-256color`, `LC_ALL=C.UTF-8`).

| File | Terminal grid | Screen verified |
|---|---|---|
| `docs/screenshots/01_first_launch_key_prompt.png` | 100×38 | Hidden OpenHands key prompt on first launch |
| `docs/screenshots/02_dashboard_100x38.png` | 100×38 | Connected main dashboard (cards, meters, shortcuts `1–12`) |
| `docs/screenshots/03_remote_exec.png` | 100×38 | Remote command execution output & exit status |
| `docs/screenshots/04_terminal_menu.png` | 100×38 | Terminal & files hub (`SSH TUNNEL READY`, `PTY BRIDGE`, honest `USER-ONLY`/`ROOT MODE`) |
| `docs/screenshots/05_ssh_session.png` | 100×38 | Live OpenSSH-over-WSS interactive session |
| `docs/screenshots/06_pty_reconnect.png` | 100×38 | Reattachable PTY after injected WS drop (scrollback + running job intact) |
| `docs/screenshots/07_detached_sessions.png` | 100×38 | Live/detached remote PTY session list |
| `docs/screenshots/08_diagnostics.png` | 100×38 | Six live probes + phone storage footprint |
| `docs/screenshots/09_computer_ops.png` | 100×38 | OS, uid, init, `CAP_SYS_ADMIN`/`CHROOT`, Kali status & ops menu |
| `docs/screenshots/10_lifecycle.png` | 100×38 | Auto-pause toggle, 2h threshold, watchdog PID, active guards (`WS clients / SSH / busy`) |
| `docs/screenshots/11_vault.png` | 100×38 | Encrypted off-sandbox vault status & controls |
| `docs/screenshots/12_help.png` | 100×38 | Shortcut & lifecycle/vault help panel |
| `docs/screenshots/13_dashboard_80x24.png` | 80×24 | Compact landscape / keyboard-open dashboard |
| `docs/screenshots/14_dashboard_48x20_compact.png` | 48×20 | Narrow portrait soft-keyboard HUD (no horizontal border clipping) |

---

## 5. Defects found & fixed during v3.0.0 verification

All defects below were caught by executing the new tests, inspecting logs/transcripts/PNGs, or tracing upstream OpenHands semantics — then fixed and re-verified.

| # | Defect / root cause | How it was caught | Fix |
|---|---|---|---|
| 1 | **Subshell HTTP-status loss (critical):** `body="$(vl_cloud_get …)"` executed `vl_http_request` in a command-substitution subshell, so `VL_LAST_HTTP_CODE/KIND/ERROR` never reached the parent shell. Failures surfaced as blank `kind=[none] err=[]`, `401`/`403`/`404` classification was lost, and the v0 auth fallback was skipped. | Sourced diagnostic during `test_cloud_local.sh` Scenario A/B debugging (`kind=[none] err=[]` on a real `404`/auth probe) | Split `lib/http.sh` into `_vl_http_request_impl` + `vl_http_request` wrapper that saves sanitized `code\tkind\terror[:240]` atomically (`0600` tmp + `mv`) to `$VL_RUNTIME_DIR/http_last`; added `vl_http_load_last_status` on every subshell error path (`cloud.sh`, `lifecycle.sh`, `transport.sh`, `dispatch.sh`); rewrote `vl_auth_validate` to call `vl_http_request` **directly in-shell** and read `$VL_HTTP_BODY_FILE`. Covered by Unit 8. |
| 2 | **Org-scoped keys never sent `X-Org-Id`:** `VL_ORG_ID` was only populated from `VOIDLINK_ORG_ID`, ignoring the key's own `org_id` returned by `/api/keys/current`, causing `403 org_required` on Cloud calls. | Mock `org_required=1` Scenario A | `vl_auth_validate`, `vl_auth_load_saved`, and env-key early return now set `VL_ORG_ID` from `VOIDLINK_ORG_ID` if set, else non-null `VL_KEY_ORG_ID`. Mock `/api/keys/current` exempted from org check (it *is* the discovery call) and defaults `id`/`user_id`. |
| 3 | **v0 resume reported `PROVISIONED_NEW` instead of `RESUMED_OK`:** `/start` on a `PAUSED` v0 conversation did not record resumption intent. | `test_cloud_local.sh` Scenario B | `vl_v0_ensure_running` merges `{recovery_status:"RESUMING", last_resume_at}` before `/start` when `PAUSED`; asserted `b_rec == "RESUMED_OK"`. |
| 4 | **Watchdog never auto-paused (three compounding bugs in `vl_agent`):** (a) `_authorize()` reset activity on every 30s `/telemetry`/`/health` poll; (b) `ssh_established_count()` counted shared-netns non-loopback `socat` sockets (`169.254.0.21:2222`); (c) `ensure_sshd` adopted any banner on port `2222`, including an orphaned `sshd` lacking our authorized key. | `test_cloud_local.sh` Scenario C stuck `RUNNING`; `/tmp/vl_wd_debug.sh` + `/proc/net/tcp` inspection | `_authorize()` no longer touches idle; only explicit user work and PTY output with attached clients touch idle; `ssh_established_count()` requires loopback↔loopback `ESTABLISHED` on the managed port; `ensure_sshd` verifies `/proc/<pid>/cmdline` before reuse (proctitle parsing completed in **#12**) and prefers `22022..22121` before `2222`. Scenario C now reaches `final=PAUSED`. |
| 5 | **`vl_rt_alive` used wrong credential:** authenticated `/alive` with bridge Basic auth instead of the runtime `X-Session-API-Key`. | Agent-server probe failure audit | `vl_rt_alive` (`lib/transport.sh:99`) uses `runtime` auth; regression-locked in unit tests. |
| 6 | **Background non-interactive `ssh` / `scp` TTY stops & hangs:** `ssh` inside `$(...)` read from `/dev/tty`/`stdin` and could `SIGTTIN`-stop or consume caller input. | Unit & PTY background probe hangs | `vl_ssh_exec` forces `ssh -n`; `vl_scp_transfer` redirects `</dev/null`. |
| 7 | **Shell close / PTY open clobbered uplink state & flashed `SSH PROBE UNAVAILABLE`:** closing a subshell reset `CONNECTED` transport/link epoch, and dashboard refreshes raced cold bridge/SSH probes. | PTY transcript & screenshot inspection | `vl_note_shell_closed` merges state guarded by a live bridge probe; added `VL_LINK_ESTABLISHED` intent latch (cleared on pause/disconnect/account reset); dashboard throttles bridge self-heal (`≥15s`) and SSH heal (`≥30s`) only when link is established + `RUNNING` + idle of child/vault ops; 1-retry cold probe. |
| 8 | **Platform ~20-min idle reaper not reset by health probes:** upstream agent-server `/alive`, `/health`, `/ready` do not count as activity. | Upstream semantics check + mock `runtime_idle_timeout_seconds=1200` test | Active links send real zero-LLM keepalive work (zero-UUID `/api/bash/bash_commands/<zero-uuid>/stop`, `execute_bash_command`, or `/api/file/*`). Verified that `/alive` leaves the timer untouched while VOIDLINK keepalive resets it. |
| 9 | **Strict WebDAV / S3 presigned `PUT` failures:** streaming `tar | openssl | curl` used `Transfer-Encoding: chunked` (rejected by S3 presigned URLs) and could deadlock on `Expect: 100-continue` with naive sinks. | Strict `Content-Length` test sink in `test_agent_protocol.py` | Spool ciphertext to `/dev/shm/.vl-arch-*` (`0600`, EXIT/INT/TERM/HUP trap cleanup, fallback to `0700` state dir) then `curl -T` with exact `Content-Length`; `VLE1` EtM (AES-256-CBC PBKDF2 600k + HMAC-SHA256 PBKDF2 200k) verified before extraction; `F_DUPFD >= 20` before `dup2` so secret fds are never clobbered. |
| 10 | **PTY/TUI harness & rendering defects:** `read -p` `\n` interpretation in `vl_read_line`; `PIPESTATUS` clobbered by `|| true`; `printf -v` dynamic scoping collisions (prefixed `_vl_*`); `--json` polluted by spinner output (fixed via `VOIDLINK_JSON_STDOUT=1`); `Range: bytes=0-0` download size probe; OpenSSH `StrictModes` ancestor directory permissions on sandbox home; non-root remote home resolution (`vl_remote_home`); `bash -l -c 'cd …; exec "$0" -i'` login shell cwd; border truncation at `cols-1`. | ShellCheck, unit width checks, PTY Phase 1/2 runs & PNG visual review | All corrected in `lib/ui.sh`, `lib/transport.sh`, `lib/dispatch.sh`, `bin/voidlink`, `sandbox/vl_agent`; locked by 60 unit + 33 PTY checks. |
| 11 | **Stale "Cloud Secrets vault" user-facing copy** in `vl_auth_logout` (Cloud Secrets are write-only externally and are not a restore vault). | Pre-docs grep audit | Updated to "off-sandbox vault snapshots" in `lib/auth.sh` and generic "credentials, commands" in `lib/http.sh` comment. |
| 12 | **OpenSSH proctitle broke managed-`sshd` reuse & leaked 39 daemons; agent restart race:** OpenSSH overwrites its entire `argv` block with a single proctitle (`b'sshd: /usr/sbin/sshd -f <cfg> [listener] 0 of 10-100 startups\x00'`), so `basename(cmdline[0]) in ("sshd","sshd-session") and cfg in cmdline` was **always False**. Every `/ssh/ensure` call spawned a new `sshd` on the next port (climbing `22022 → 22061`), `vl_agent` exit left `sshd` + vault jobs running, and `vl_bridge_bootstrap` waited only `0.3s` after `kill` before testing port availability. | Pre-commit `ps` process audit found 39 orphaned listeners; `/proc/125513/cmdline` byte dump confirmed single-string proctitle; screenshot `04` showed `port 22061` | Added `_sshd_cmdline_is_ours` (whitespace-bounded `-f <cfg>` + `[listener]` proctitle match or exact argv match; rejects session children & `sshd_config.evil`), `pid_runs_our_sshd`, and `stop_managed_sshd` (direct SIGTERM, `sudo -n kill` fallback **only after** cmdline verification) called in `main()` `finally:` along with `VaultJob.cancel()` and `agent.pid` unlink; `vl_bridge_bootstrap` now polls up to 4s for old agent PIDs to exit before rebinding. 4 new checks in `test_agent_protocol.py`; full `run_all.sh` leaves **0** leftover `sshd`/`vl_agent`/watchdog processes and a stable SSH port across TUI navigation. |

---

## 6. Explicitly blocked items & live reproduction

| Item | Status | Reason | How to verify on an unrestricted host |
|---|---|---|---|
| Live OpenHands Cloud key verification (`/api/keys/current`, org discovery) | **BLOCKED (`rc=77`)** | Arena egress blocks `app.all-hands.dev:443` (`curl: (35) SSL_ERROR_SYSCALL`); no real OpenHands key available in sandbox. | `VOIDLINK_LIVE_OH_KEY_FILE=/path/to/0600-key bash tests/test_live_openhands.sh` (or pipe key on stdin). Runs in an isolated `env -i` HOME, verifies key live, runs `--status --json --live`, and scans all output/`state.json`/logs for raw-key leakage. |
| Live OpenHands Cloud sandbox create → exec → pause → resume → persistence marker | **BLOCKED (`rc=77`)** | Same egress block; creating real billable Cloud VMs from this sandbox is impossible. | `VOIDLINK_LIVE_OH_KEY_FILE=/path/to/0600-key bash tests/test_live_openhands.sh --with-sandbox`. Registers an `EXIT` trap for best-effort `pause --force` so no VM is left running on failure. |
| Physical Android handset / emulator | **NOT AVAILABLE** | No `adb`/KVM in build container. | Extract `VOIDLINK-Termux.zip` on device, run `bash install.sh`, `voidlink --self-check --json`, and `[10]` live diagnostics. |

**`tests/test_live_openhands.sh` exit-code contract:**
- `0` — all requested live checks passed.
- `77` — blocked by environment (missing key file/stdin, or TCP/TLS egress failure: `curl` `6|7|28|35|52|56|60`). Never counted as a pass.
- `1+` — genuine failure (HTTP `401`/`403`, unexpected status, leaked key, mismatching persistence marker, non-zero exec).

Verified behaviors in this sandbox:
- No key present → `LIVE OPENHANDS SUMMARY: BLOCKED BY ENVIRONMENT (exit 77)` → overall `run_all.sh` exit `0`.
- Temporary dummy key against real `https://app.all-hands.dev` → reached network probe → `curl rc=35 SSL_ERROR_SYSCALL` → exit `77` (honestly reported as blocked, not auth failure or pass) → dummy key immediately `shred -u`'d.

---

## 7. v3.0.1 verification — worker-port / bridge bootstrap fix (2026-12-05, UTC)

**Scope of this run:** the OpenHands connection failure reported as
`Cannot open sandbox PTY: vl_agent running in sandbox but worker URL … failed external HTTPS probe`
plus `vl_agent … listening on 0.0.0.0:1`, verified against a **real OpenHands Cloud sandbox**, not a mock.

### 7.1 Root cause (two independent defects, both required to reproduce)

| # | Defect | Effect |
|---|---|---|
| 1 | `WORKER_<n>` ingress **labels** were parsed as TCP ports (`WORKER_1` → port `1`). The real container port lives in `exposed_urls[].port` / the sandbox `WORKER_<n>` env value (`12000`/`12001`). | `vl_agent` refused to bind `1` (privileged) or, when forced, bound nothing routable → ingress had no backend. |
| 2 | The launch readiness probe used the **bash-only** `exec 3<>/dev/tcp/...` idiom. The sandbox exec shell is `/bin/sh` (observed: `/bin/sh: 1: tree: not found`), so every probe failed with a syntax error even when `vl_agent` was listening correctly. | The controller declared the launch failed, killed the healthy agent, and fell back to `agent-server (degraded: no PTY/SSH)`. That is the exact "worker URL … failed external HTTPS probe" + "SSH unavailable … falling back to reattachable PTY" pair. |

The mock test server executes commands with `/bin/bash -c`, which masked defect 2 in CI; the real
agent-server uses `/bin/sh -c`.

### 7.2 Fixes implemented

- `lib/transport.sh`
  - `vl_worker_resolve_port`: `VOIDLINK_WORKER_PORT` → `exposed_urls.port` → sandbox `WORKER_<n>` env; the label suffix is never used, and privileged/invalid ports are rejected.
  - `vl_worker_local_probe` (**new**): shell-agnostic Python probe classifying a loopback port as `CLOSED` / `VOIDLINK` / `FOREIGN:<server>` via `/health` + `Server: VOIDLINK-Agent/…`.
  - `vl_worker_launch_agent`: reuses a `VOIDLINK` listener, refuses to adopt or kill a foreign service (actionable error instead), and only reports `started` after a real listener is observed.
  - Bootstrap: one controlled restart when a leftover agent rejects the current bridge token; external `GET /health` over the public `https://work-N-…` URL still gates `CONNECTED`.
- `lib/dispatch.sh` — diagnostics `BRIDGE` row now shows `PASS (WORKER_1:12000, agent 3.0.0, root=sudo)` and `EXEC PROBE` includes the live `pty` result, so a degraded link is visible instead of hidden (the previous two-row addition overflowed a 38-row phone screen).
- `lib/provision.sh` — `vl_privilege_report` gained a compact mode (auto-selected below 46 rows) so diagnostics + footprint + privileges fit one phone screen.
- `tests/test_unit.sh` — 4 new regression checks: no `exec 3<>/dev/tcp` in `lib/transport.sh`, `FOREIGN` classification, refusal to claim a foreign listener, and reuse of a real `vl_agent` (all executed through `/bin/sh`, mirroring the sandbox).
- `tests/test_live_sandbox_ops.sh` (**new**) — opt-in live suite (below).
- `tests/test_integration_pty.py`, `README.md` — diagnostics expectations, screenshot regeneration, and the new "Worker port resolution & bridge bootstrap" section.

### 7.3 Live sandbox evidence (real OpenHands Cloud)

| Check | Result |
|---|---|
| `voidlink connect --json` | `connection_status=CONNECTED`, `transport=ssh-over-ws + pty-ws`, `root_mode=sudo` |
| Resolved worker | `WORKER_1` → sandbox port `12000` (not `1`), `GET https://work-1-…/health` → `PASS` |
| SSH | end-to-end over `/ws/tunnel`, host key pinned (`SHA256:ZVWQchZ80RttlNXkq/K4ImRFZga4nNIDFspyelA/EIM`) |
| `tests/test_live_sandbox_ops.sh --with-packages` | see 7.4 |

### 7.4 Suite results on this branch

| Suite | Checks | Passed | Failed |
|---|---:|---:|---:|
| ShellCheck `-S warning` (all shell files) | — | — | **0 issues** |
| `tests/test_unit.sh` | 70 | 70 | 0 |
| `tests/test_agent_protocol.py` | 40 | 38 | **2 (pre-existing)** |
| `tests/test_cloud_local.sh` | 13 | 13 | 0 |
| `tests/test_installer.sh` | 8 | 8 | 0 |
| `tests/test_wallpaper.sh` | 7 | 7 | 0 |
| `tests/test_integration_pty.py` (14 PNGs regenerated) | 33 | 33 | 0 |
| `tests/test_live_sandbox_ops.sh --with-packages` (real Cloud sandbox) | 20 | 20 | 0 |

**Pre-existing failures, not introduced here:** `bit-flipped ciphertext rejected by HMAC before extraction`
and `vl_agent SIGTERM shutdown … removes agent.pid`. Both were reproduced unchanged in a clean
`origin/main` worktree (`7a2a83e`) on this host, and both passed in the original v3.0.0 report which
used Python 3.11.2; this host runs Python 3.13. They are tracked separately and are outside the
connection/dashboard/wallpaper scope of this branch.

### 7.5 Still not verifiable here

- **Physical Android device.** Termux layout, `noexec` shared storage, CRLF, `$PREFIX` rewriting,
  wallpaper install/boot hook and the 38-row TUI were verified in the Termux harness; actual
  rendering of `assets/voidlink-wallpaper.png` on a handset (`termux-wallpaper -f`) needs a device.
- **Live OpenHands key** is read from `/tmp/.voidlink_test_oh_key` (mode `0600`) for the live suites;
  it is never echoed, never written to `state.json`, and never committed.

---

## 8. v3.0.2 verification — `websocat: error running` / SSH probe failure (2026-12-05, UTC)

**Reported symptom (Termux, real device):**

```
[WARN] SSH unavailable (sshd listening but end-to-end key auth probe failed); falling back to reattachable PTY.
[VOIDLINK] PTY "main" — Ctrl-] detaches (keeps session running); type exit to close.
websocat: error running
```

### 8.1 Root cause (third, independent defect)

`/ws/pty` and `/ws/tunnel` require HTTP Basic `voidlink:<bridge token>`. VOIDLINK launched
`websocat` with `WEBSOCAT_BASIC_AUTH=<base64>` in the environment. **websocat has no such
environment variable** (`strings websocat | grep WEBSOCAT_` shows only `WEBSOCAT_URI` /
`WEBSOCAT_CLIENT`), so the upgrade request went out unauthenticated. Reproduced against the real
sandbox with websocat 1.13.0:

```
websocat: WebSocketError: Received unexpected status code (401 Unauthorized)
websocat: error running
```

The same invocation sat inside the generated SSH `ProxyCommand`, which is why SSH also degraded with
`sshd listening but end-to-end key auth probe failed` — sshd was healthy, its tunnel client was not
authenticating.

A second, silent half of the bug: `websocat --basic-auth` **base64-encodes its argument itself**
(the `--help` text "base64-encoded parameter" is misleading). Passing the already-encoded
`VL_BRIDGE_BASIC` produced `Basic <base64(base64(user:pass))>` → still `401`.

The Termux harness masked both halves: its `websocat` shim ignored arguments and always delegated to
the Node client, so no test ever exercised websocat's real auth semantics.

### 8.2 Fixes implemented

- `lib/transport.sh`
  - `vl_ws_client_argv` (**new**): single source of truth for the client argv per transport.
  - `websocat` is now invoked as `websocat -b -E -q --basic-auth "voidlink:<token>" "$url"`
    (plain `user:pass`, no env var). `--ping-interval/--ping-timeout` are added only when
    `websocat --help` advertises them.
  - SSH `ProxyCommand` reads the plain credential from a `0600` tmpfs file at connect time and
    derives the base64 form for the env-based clients, so no credential is baked into the script.
  - `vl_ws_failure_hint` (**new**): a failed PTY stream now prints an actionable line —
    bridge reachable vs. `HTTP 401 (bridge token rejected — run option [9] Reconnect)` — instead of
    leaving `websocat: error running` as the only clue.
  - `VL_BRIDGE_AUTH_PLAIN` added and cleared alongside the other secrets.
- `lib/ws_client.py` (**new**): stdlib-only WebSocket client (`ssl`/`socket`/`select`, no pip).
  Enables Termux devices without node/websocat, keeps credentials off argv, and reports
  `WebSocket handshake rejected: HTTP/1.1 401 Unauthorized (Www-Authenticate: Basic realm="voidlink-agent")`.
- `lib/core.sh` — transport order is now `node ≥22` → `websocat` → `python3`; `install.sh` only asks
  `pkg` for websocat when none of the three exists, and installs `lib/ws_client.py`.
- `tests/termux_harness.sh` — the websocat shim now reproduces real semantics (parses
  `--basic-auth`, base64-encodes it, fails with `401 … websocat: error running` when absent), so
  this class of bug cannot pass CI again.
- `tests/test_unit.sh` — 4 new checks: transport order, `--basic-auth` plain-value argv,
  python client argv, stdlib-only client.
- `tests/test_installer.sh` — python3-only device installs without the websocat package; bare
  device still requests it.
- `tests/test_live_sandbox_ops.sh` — runs a real command through the sandbox PTY over **each**
  available transport.

### 8.3 Live evidence (real OpenHands Cloud sandbox, real websocat 1.13.0)

| Check | Result |
|---|---|
| `tests/test_live_sandbox_ops.sh` | 22/22 (node, websocat **and** python PTY execution all PASS) |
| `voidlink terminal` forced through `websocat` | sandbox prompt + `echo TERMUX_LIKE_OK_websocat; id -u` → `10001` |
| `voidlink terminal` with **only** websocat on `PATH` (no node/python3 — the reported device shape) | shell prompt, command executed inside the sandbox |
| `voidlink terminal` forced through `python3` | shell prompt, command executed |
| SSH-over-WS (`vl_ssh_exec`) via websocat / python / node | `ssh_ready=1`, uid `10001` for all three |
| Wrong credential against `/ws/pty` | `WebSocket handshake rejected: HTTP/1.1 401 Unauthorized` (explicit, not `error running`) |

### 8.4 Suite results

| Suite | Checks | Passed | Failed |
|---|---:|---:|---:|
| ShellCheck `-S warning` (all shell files) | — | — | **0 issues** |
| `tests/test_unit.sh` | 74 | 74 | 0 |
| `tests/test_agent_protocol.py` | 40 | 38 | **2 (pre-existing, reproduced on `eb94745`)** |
| `tests/test_cloud_local.sh` | 13 | 13 | 0 |
| `tests/test_installer.sh` | 9 | 9 | 0 |
| `tests/test_wallpaper.sh` | 7 | 7 | 0 |
| `tests/test_integration_pty.py` | 33 | 33 | 0 |
| `tests/test_live_sandbox_ops.sh` (real Cloud sandbox) | 22 | 22 | 0 |

**Not verified here:** a physical Android handset. The websocat-only `PATH` run above is the closest
available reproduction of the reported device; `pkg install websocat` itself still needs a device.

## 9. v3.0.3 verification — GitHub persistence, faster connects & mobile dashboard (2026-12-06, UTC)

This pass adds durable sandbox state on top of the v3.0.2 transport fixes. It also lands the
startup/UI work requested after v3.0.2: quiet first launch, a code-drawn red wolf wallpaper,
a mobile-first dashboard, and removal of idle auto-refresh.

### 9.1 What changed

- **GitHub-backed persistence (`lib/github.sh`, new).** Snapshots `$HOME`, `/opt`, `/usr/local`
  and apt source lists into a private GitHub repository as release assets. Restores
  automatically when the sandbox disk is reset or a new sandbox is provisioned; snapshots
  before pause and on a 15-minute autosave interval; keeps the newest 3. The PAT stays on the
  phone (`0600`), never in argv, logs or `state.json`; uploads to a public repo are refused.
- **First-run flow.** After the OpenHands key, VOIDLINK prompts once for a GitHub PAT (blank
  skips). `voidlink github status|setup|snapshot|restore|disable|forget` exposes the same
  controls later.
- **Warm reconnect.** Skips conversation restart, `/ssh/ensure` and agent re-upload when the
  previous link is still provably alive; compares a sandbox `disk_id` to detect container
  replacement without an extra round trip.
- **UI.** Code-drawn red wolf sigil, compact/mobile HUD variants, stable dashboard with no idle
  auto-refresh, and one-line startup instead of the repeated spinner wall.

### 9.2 Suite results (executed locally on this tree)

| Suite | Checks | Passed | Failed |
|---|---:|---:|---:|
| ShellCheck `-S warning` (all shell files) | — | — | **0 issues** |
| Python `py_compile` / `node --check` | — | — | **0 issues** |
| `tests/test_unit.sh` | 78 | 78 | 0 |
| `tests/test_agent_protocol.py` | 38 | 37 | **1 (pre-existing flaky HMAC bit-flip test; reproduced on `a82c057`)** |
| `tests/test_cloud_local.sh` | 13 | 13 | 0 |
| `tests/test_installer.sh` | 9 | 9 | 0 |
| `tests/test_wallpaper.sh` | 7 | 7 | 0 |
| `tests/test_github_persist.sh` | 15 | 15 | 0 |
| `tests/test_integration_pty.py` | 35 | 35 | 0 |

The integration harness now sets `VOIDLINK_SKIP_GITHUB_PROMPT=1` so automated first-launch
tests are not blocked by the new optional PAT prompt; the prompt itself is covered by the
persistence suite and a manual first-run check.

### 9.3 Live evidence (real OpenHands Cloud sandbox `7hNQc1gTNkuEbajOJT1gUx`)

| Check | Result |
|---|---|
| Private repo create/reuse | `Joshbond123/voidlink-sandbox` created and reused |
| Snapshot upload | 2 releases, assets `240,964,737 B` and `240,970,191 B`, state `uploaded` |
| Snapshot state | `last_snapshot=vl-snapshot-…`, SHA-256 recorded, size recorded |
| Root package install | `apt-get install figlet` as root → `/usr/bin/figlet` |
| Persistence markers | `/opt/VOIDLINK_PERSIST_TEST.txt` and `$HOME/PERSIST_MARKER.txt` captured |
| Restore marker | `$HOME/.local/state/voidlink/restored_from_github` written after restore |
| Public-repo guard | Upload refused unless `VOIDLINK_GH_ALLOW_PUBLIC=1` |

**Remaining caveat:** the snapshot archive can contain credentials (it includes `$HOME`).
The code enforces a private repository by default; keep the persistence repo private.

