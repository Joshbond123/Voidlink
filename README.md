# VOIDLINK v3.0.0

**Remote Cybersecurity Operations Terminal for OpenHands Cloud sandboxes — built for Android Termux.**

VOIDLINK turns your Android phone into a lightweight cyberpunk controller for a full Linux computer running in **OpenHands Cloud**. All shells, packages, compilers, security tools, Kali rootfs operations, and file transfers execute **inside the remote OpenHands sandbox** — never on your phone's CPU. Termux only renders the TUI, manages keys, and maintains encrypted transports.

> **What changed in v3.0.0 — OpenHands replaces GitHub Codespaces**
> - **GitHub Codespaces, PATs, `.devcontainer/`, and the `gh` CLI are completely removed.** No `gh` binary, repository, or devcontainer feature is installed or required. On upgrade, VOIDLINK automatically purges legacy `github_pat`, `credentials/token`, `selected_codespace*`, and `cache/codespaces.json` files and migrates local state to **schema 3**.
> - **OpenHands Cloud v1 API with honest v0 fallback:** authenticates with an OpenHands API key (`/api/keys/current`, falling back to `/api/organizations` / `/api/user/info` for legacy v0 keys), provisions sandboxes via asynchronous `app-conversations` start-tasks with `initial_message: null` (**zero LLM tokens burned to boot a shell**), propagates `X-Org-Id` for organization-scoped keys, and discovers per-sandbox `session_api_key` + `AGENT_SERVER` / `WORKER_*` URLs.
> - **In-sandbox bridge (`sandbox/vl_agent`):** a dependency-free Python 3 agent uploaded into the sandbox exposes authenticated HTTP + binary WebSockets over the Worker's WSS ingress:
>   - **Real OpenSSH / SFTP / SCP** tunneled over `/ws/tunnel` to a loopback-only `sshd` (`StrictModes yes`, pinned Ed25519 host key, controller Ed25519 identity).
>   - **Reattachable PTY** over `/ws/pty`: survives network drops, replays up to 64 KiB of scrollback on reattach, tracks `SIGWINCH` resizes, and detaches cleanly with `Ctrl-]`.
> - **Honest degraded fallbacks:** if SSH cannot start, you still get the WSS PTY bridge (labeled `PTY-ONLY`, never `SSH READY`). If Worker WSS ingress is down, remote commands and file copy fall back to the **Agent-Server REST API** (`execute_bash_command`, multipart `/api/file/upload`, `/api/file/download`) and explicitly label the degraded transport.
> - **Safe lifecycle & true-idle watchdog:** active sessions send real platform keepalives (OpenHands' ~20-minute idle reaper is *not* reset by `/alive` or `/health`). Locally, a watchdog pauses the computer after **2 hours of true inactivity** — and never while a PTY client, loopback SSH session, package install, file transfer, or vault job is active.
> - **Off-sandbox encrypted vault:** snapshot to **restic** (S3 / B2 / SFTP / WebDAV / rclone / GDrive) or a streamed **`VLE1` encrypt-then-MAC HTTPS archive** (WebDAV / Nextcloud / S3 presigned URL) before pause or computer replacement, with read-back verification.
> - **Mutation & rotation guards:** read-only `--status --live`, dashboard background refresh, and the watchdog **never** create, resume, or rotate a VM after an external pause, deletion, or `ERROR`. Revoked keys (`401`) and API/network failures never trigger replacement. Only an explicit user action (`connect` / `resume` / `[1]` / `[8] replace`) recovers a missing or errored computer — provisioning a fresh sandbox, pausing the old one when reachable, and auto-restoring the latest vault snapshot before reporting `CONNECTED`.

---

## Architecture

```text
┌─────────────────────────── ANDROID · TERMUX ───────────────────────────┐
│  bin/voidlink (TUI + CLI, Bash)                                        │
│    ├─ lib/auth.sh       OpenHands key verify (0600) + X-Org-Id         │
│    ├─ lib/cloud.sh      Cloud v1 start-tasks / sandboxes + v0 fallback │
│    ├─ lib/lifecycle.sh  Keepalive, safe pause/resume, true-idle guard  │
│    ├─ lib/transport.sh  WSS SSH/SFTP/SCP, reattachable PTY, REST exec  │
│    ├─ lib/vault.sh      restic / VLE1 HTTPS archive orchestration      │
│    └─ node≥22 / websocat / python3 WS client    env Basic auth        │
└──────┬──────────────────────────┬──────────────────────────┬───────────┘
       │ HTTPS Bearer + X-Org-Id  │ X-Session-API-Key        │ WSS Basic (TLS)
       ▼                          ▼                          ▼
┌──────────────┐   ┌───────────────────────┐   ┌───────────────────────────────┐
│ OpenHands    │   │ Agent-Server (:8000)  │   │ Worker WSS → sandbox/vl_agent │
│ Cloud API    │──▶│ /alive, /server_info  │   │  /ws/pty    reattachable PTY  │
│ app.all-     │   │ /api/bash/execute_…   │   │  /ws/tunnel loopback sshd     │
│ hands.dev    │   │ /api/file/upload|dl   │   │  /exec /file /vault /telemetry│
└──────────────┘   └───────────────────────┘   └──────────────┬────────────────┘
                                                              │
                                    ┌─────────────────────────┼─────────────────┐
                                    ▼                         ▼                 ▼
                              127.0.0.1 sshd            bash / Kali       restic / VLE1
                              (22022+, StrictModes)     (chroot/proot)    off-sandbox vault
```

---

## Screenshots (captured from real PTY test sessions)

| Main dashboard (100×38) | Terminal & file hub |
|---|---|
| ![Dashboard 100x38](docs/screenshots/02_dashboard_100x38.png) | ![Terminal menu](docs/screenshots/04_terminal_menu.png) |

| Real SSH over WSS | Live diagnostics (6 real probes) |
|---|---|
| ![SSH session](docs/screenshots/05_ssh_session.png) | ![Diagnostics](docs/screenshots/08_diagnostics.png) |

| Lifecycle & true-idle auto-pause | Off-sandbox encrypted vault |
|---|---|
| ![Lifecycle](docs/screenshots/10_lifecycle.png) | ![Vault](docs/screenshots/11_vault.png) |

| Phone portrait (80×24) | Soft-keyboard compact HUD (48×20) |
|---|---|
| ![80x24](docs/screenshots/13_dashboard_80x24.png) | ![48x20 compact](docs/screenshots/14_dashboard_48x20_compact.png) |

Additional captures in [`docs/screenshots/`](docs/screenshots/): [`01_first_launch_key_prompt.png`](docs/screenshots/01_first_launch_key_prompt.png), [`03_remote_exec.png`](docs/screenshots/03_remote_exec.png), [`06_pty_reconnect.png`](docs/screenshots/06_pty_reconnect.png), [`07_detached_sessions.png`](docs/screenshots/07_detached_sessions.png), [`09_computer_ops.png`](docs/screenshots/09_computer_ops.png), [`12_help.png`](docs/screenshots/12_help.png).
Optional matching OLED phone wallpaper: [`assets/voidlink-wallpaper.png`](assets/voidlink-wallpaper.png).

---

## Requirements

- **Android** running **[Termux](https://f-droid.org/en/packages/com.termux/)** (F-Droid or official GitHub release; Play Store builds are unmaintained). Supports `aarch64`, `arm`, and `x86_64`.
- An **OpenHands Cloud account** and API key (<https://app.all-hands.dev/settings/api-keys>), or a compatible self-hosted OpenHands API base.
- Packages installed automatically by `install.sh` when missing:
  - **Required:** `curl`, `jq`, `openssh` (`ssh`, `ssh-keygen`, `sftp`, `scp`), `coreutils` (`stty`, `base64`), `tar`, `sed`, `ncurses-utils` (`tput`)
  - **WebSocket client:** `node` ≥ 22 (`lib/ws_client.js`) is used first when present, then `websocat`, then `python3` (`lib/ws_client.py`, stdlib only). All three speak the same binary pipe, so any one of them is enough for SSH-over-WS and PTY.
  - **Optional:** `dialog` (ncurses popups; if absent or `--no-dialog` is set, VOIDLINK uses its built-in ANSI cyberpunk TUI).
  - **Not required:** `gh`, `git`, Python, root, or `proot-distro` on the phone. Python 3 runs **inside** the OpenHands sandbox.

---

## Installation on Termux

1. Download and extract `VOIDLINK-Termux.zip`. To extract from Android shared storage (e.g. `Download/`), grant storage access once:
   ```bash
   termux-setup-storage
   unzip ~/storage/downloads/VOIDLINK-Termux.zip -d ~/storage/downloads/
   ```
2. Enter the extracted folder and run the installer **with `bash`**:
   ```bash
   cd ~/storage/downloads/VOIDLINK
   bash install.sh
   ```
3. On first launch, paste your OpenHands API key into the hidden prompt. VOIDLINK verifies it live against OpenHands, saves it with `0600` permissions, provisions (or resumes) your computer, verifies a real end-to-end round-trip, and opens the dashboard.

> **Why `bash install.sh` and not `./install.sh`?**
> Android mounts `/sdcard` / `/storage/emulated/0` with `noexec`, so `./install.sh` fails with `Permission denied` (exit `126`).
> `bash install.sh`:
> 1. Self-heals **CRLF** line endings introduced by Windows/Drive editors.
> 2. Stages files atomically into Termux private storage (`~/.local/share/voidlink`).
> 3. Rewrites Bash shebangs to `#!$PREFIX/bin/bash` (Android has no `/usr/bin/env`) while keeping `#!/usr/bin/env python3` on `sandbox/vl_agent` because it executes inside Linux.
> 4. Enforces `0700` on directories/executables and `0600` on data files before swapping into place.
> 5. Installs the global `$PREFIX/bin/voidlink` launcher and runs `--self-check`.
> 6. Purges legacy v1/v2 Codespaces PAT/selection artifacts and launches VOIDLINK (unless `--no-launch` is passed).
>
> **Installer flags:**
> - `bash install.sh --no-launch` — install and verify without opening the dashboard.
> - `bash install.sh --allow-non-termux` — explicit desktop-Linux compatibility install (for testing).
> - `VOIDLINK_SKIP_OPTIONAL_DEPS=1 bash install.sh` — skip installing optional `dialog`.

---

## OpenHands API key & authentication

Create a key at **<https://app.all-hands.dev/settings/api-keys>**.

### What VOIDLINK checks before saving anything
1. **Cloud v1:** `GET /api/keys/current` with `Authorization: Bearer <key>`. Extracts key ID, name, user ID, and `org_id`. If `org_id` is present (or `VOIDLINK_ORG_ID` is set), all subsequent Cloud calls send `X-Org-Id`.
2. **Legacy v0 fallback:** if `/api/keys/current` returns HTTP `400`/`404`, VOIDLINK probes `/api/organizations` (object or array) and `/api/user/info` (or `/api/v1/settings` on `404`) to confirm the key is valid for v0 `/api/conversations*`.
3. **Failure:** `401` → rejected immediately, nothing saved (`auth` error, exit `91`). `403` → reported as `forbidden` verbatim. Network/TLS failures are reported as such — never treated as success.
4. **Success:** written atomically via `0600` temp file + `mv` to `~/.config/voidlink/credentials/openhands_key` inside a `0700` directory. On startup, a saved key that fails with a transient network error is kept (`OFFLINE` mode), whereas a real HTTP `401` quarantines it to `openhands_key.rejected.<epoch>` (`0600`) so a revoked key is never silently reused. Key files not owned by the current UID are refused.

### Non-interactive / environment keys
```bash
printf '%s\n' "$OPENHANDS_API_KEY" | voidlink --auth-stdin
# Or ephemeral env override (never saved unless VOIDLINK_SAVE_ENV_KEY=1):
OPENHANDS_API_KEY="oh_..." voidlink --status --live
```

Organization-scoped keys automatically send `X-Org-Id` from `/api/keys/current`. Override explicitly with `VOIDLINK_ORG_ID` or menu `[11] → [3]`.

---

## Using the interactive dashboard

Run `voidlink` from anywhere in Termux. The dashboard adapts to desktop (`100×38`), portrait (`80×24`), and soft-keyboard (`48×20`) viewports without clipping borders or prompts.

| Key | Hub | What it does |
|---|---|---|
| `[1]` | Connect / resume | Discover or wake the bound sandbox, verify agent-server + bridge + real exec probe before claiming `CONNECTED`. |
| `[2]` | Terminal & files | `[1]` OpenSSH shell over WSS (`~.` to detach) · `[2]` Reattachable WSS PTY (`Ctrl-]`) · `[3]` Root shell (verified `uid 0`) · `[4]` Kali rootfs · `[5]` Interactive SFTP (zero local cache) · `[6]` Push file · `[7]` Pull file · `[8]` List/reattach live & detached PTYs. |
| `[3]` | Run remote command | Execute a command inside the sandbox and stream stdout/stderr + exit code. |
| `[4]` | Disconnect local | Close local link/watchdog. **Sandbox stays RUNNING** (use `[5]` to pause). |
| `[5]` | Lifecycle | Toggle 2-hour true-idle auto-pause, set threshold, safe pause now, resume/wake, or replace + restore. |
| `[6]` | Vault & recovery | Configure restic or HTTPS archive, backup now (with repository/upload verification), restore latest, auto-backup on pause toggle, forget saved passphrase, disable. |
| `[7]` | Computer ops | Live privilege/capability report, install `apt` packages (streamed + pause-protected), full OS upgrade, cybersec toolkit (`nmap`, `nikto`, `sqlmap`, `hydra`, `gobuster`, …), Kali install/enter, service control, user/sudo management, `~/.voidlink/on-restore.sh` hook. |
| `[8]` | Replace computer | Snapshot current computer → provision fresh sandbox → pause old sandbox → restore latest vault snapshot → verify live. Refuses silently if vault is unarmed. |
| `[9]` | Reconnect / repair | Re-probe runtime session key, bridge, loopback `sshd`, and SSH pinned host key without rotating the VM. |
| `[10]` | Diagnostics | Six **real** probes (`API KEY`, `CLOUD VM`, `AGENT-SRV`, `BRIDGE`, `EXEC PROBE`, `SSH PROBE`) plus phone config/state/app storage footprint. |
| `[11]` | Key & security | Revalidate key live, replace key, set API base / `X-Org-Id`, rotate controller Ed25519 keypair, apply Termux color palette (with backup), or clear local credentials. |
| `[12]` | Exit | Stop local UI/watchdog cleanly (does not pause a busy session). |
| `[r]` / `[?]` | Refresh / Help | Force live refresh (non-mutating) / keyboard shortcuts & lifecycle guide. |

Menu input is hardened against command/associative-array injection (`$(reboot)`, ANSI/OSC sequences, bracketed paste, leading zeros, and out-of-range numbers are rejected without executing anything).

---

## Command-line interface

```text
voidlink                          Interactive cyberpunk dashboard
voidlink connect [--json]         Discover/resume sandbox, verify live round-trip
voidlink terminal [--root]        Interactive remote shell (SSH over WSS or PTY WSS)
voidlink terminal --pty [--root]  Force reattachable WebSocket PTY
voidlink exec [--root] [-t SEC] [--cwd DIR] -- <cmd...>
                                  Run a command inside the sandbox; returns its exit code
voidlink sftp                     Interactive SFTP file manager (no local cache)
voidlink push <local> <remote>    Upload a file to the sandbox (scp / streaming PUT)
voidlink pull <remote> <local>    Explicitly export one file from sandbox to phone
voidlink pause [--force]          Pause computer (refuses if work/sessions active unless --force)
voidlink resume                   Wake paused computer & verify live
voidlink backup                   Encrypted off-sandbox snapshot (restic / HTTPS archive)
voidlink restore [snapshot]       Restore off-sandbox snapshot into current sandbox
voidlink replace [--yes]          Provision fresh sandbox & restore latest snapshot
voidlink kali                     Install/enter Kali Linux rootfs inside the sandbox
voidlink vault | lifecycle | ops | doctor | auth
                                  Open focused TUI hub / live diagnostics
voidlink --status [--json] [--live]
                                  Local state only by default; --live queries Cloud read-only
voidlink --self-check [--json]    Verify Termux deps, WS transport & 0600/0700 perms
voidlink --auth-stdin             Read OpenHands API key on stdin, verify live, save 0600
voidlink --disconnect --yes       Delete local key/state only (remote computer untouched)
voidlink --version | --help
```

**Global UI flags:** `--no-color`, `--ascii`, `--no-dialog`, `--yes` / `-y`.
**Examples:**
```bash
voidlink exec -- uname -a
voidlink exec --root --cwd /workspace -- apt-cache policy nmap
voidlink push ./wordlist.txt /workspace/wordlists/rockyou.txt
voidlink pull /workspace/reports/nmap.xml ~/storage/downloads/nmap.xml
voidlink --status --json --live
```

---

## Transports, root, and honest degradation

VOIDLINK never prints `CONNECTED`, `SSH READY`, or `ROOT` based on wishful thinking:

1. **`vl_rt_alive`** authenticates `GET /alive` on the Agent-Server using `X-Session-API-Key` (never the OpenHands account key).
2. **`vl_bridge_probe`** authenticates `GET /health` + `/telemetry` on `vl_agent` over WSS-capable Worker HTTPS using per-sandbox HTTP Basic credentials (`voidlink:<random bridge token>`).
3. **End-to-end exec probe** must return the expected marker from inside Linux before status becomes `CONNECTED`.
4. **SSH over WSS:** `vl_agent` reuses an existing `sshd` **only** when `/proc/<pid>/cmdline` proves it is the `[listener]` running our exact `sshd_config` (handling OpenSSH's single-string `argv[0]` proctitle rewrite; never adopting a foreign listener or per-session child by banner alone). It binds `127.0.0.1` preferring ports `22022..22121` (then `2222`), generates Ed25519 host keys, installs only the controller public key in `authorized_keys` (`0600`), bridges raw binary TCP over `/ws/tunnel`, and stops its managed `sshd` + running vault jobs cleanly when `vl_agent` shuts down so restarts/upgrades never leak daemons. Termux pins the remote host key fingerprint.
5. **Degradation ladder:**
   - **Full:** `SSH + PTY over WSS` — interactive `ssh`, `sftp`, `scp`, and reattachable PTY.
   - **PTY-only:** `sshd` unavailable → `vl_pty_interactive` still provides a full terminal with resize/reattach; `sftp`/`scp` explain that SSH is unavailable and offer streaming file upload/download.
   - **Agent-Server REST:** Worker ingress down → commands run via `POST /api/bash/execute_bash_command`, uploads stream multipart to `/api/file/upload`, downloads stream from `/api/file/download` (using a `Range: bytes=0-0` probe for size). UI labels show the REST/degraded path and self-heal back to WSS when ingress recovers.
6. **Root & Kali:** root shells verify `id -u == 0` via non-interactive or interactive `sudo`. If `sudo` is unavailable, VOIDLINK reports `USER-ONLY (no root)`. Kali uses `chroot` only when capabilities permit; otherwise it installs and enters an unprivileged PRoot rootfs.

### Worker port resolution & bridge bootstrap

The `vl_agent` bridge is reached through a **Worker ingress**, and the two are easy to confuse:

| Source | Meaning |
|---|---|
| `WORKER_1`, `WORKER_2` (sandbox env) | **Ingress labels**, not TCP ports. `WORKER_1` can route to container port `12000`. |
| `exposed_urls[].port` (Cloud API) | The container port that ingress proxies to — authoritative. |
| `VOIDLINK_WORKER_PORT` | Explicit operator override, used first when set. |

Binding `1` (or any port `<1024`) because the label ends in `_1` is the classic failure
(`vl_agent ... listening on 0.0.0.0:1`). VOIDLINK resolves the port from the table above and
**refuses** privileged/invalid ports before launching anything.

Bootstrap also verifies *what* is listening before trusting it:

1. **Shell-agnostic probe.** The sandbox exec shell is `/bin/sh`; `/dev/tcp` is a bashism, so the
   loopback probe runs in Python and classifies the port as `CLOSED`, `VOIDLINK` (our
   `VOIDLINK-Agent/3.0.0` `/health` responder) or `FOREIGN:<server>`.
2. **Foreign services are reported, never adopted or killed.** A leftover `python -m http.server`
   on `12000` produces an actionable message instead of a false "bridge failed" or a killed
   unrelated process.
3. **Token continuity.** The bridge token is read from the sandbox side (`bridge_token`), so a
   reattach after `Termux` restart authenticates against the agent that is already running; if that
   agent holds a stale token, it is restarted once with the current one.
4. **External verification.** Success is only declared after `GET /health` over the public
   `https://work-N-...` URL returns `PASS` — a loopback listener alone is never enough.

Diagnostics ([10]) shows the resolved `BRIDGE` line as `PASS (WORKER_1:12000, agent 3.0.0,
root=sudo)` plus a live `pty` probe, so a degraded link is visible instead of hidden.

### Reconnect speed (warm resume)

A reconnect used to cost ~20–30 s even when nothing had changed. Three avoidable round trips
were responsible, and each is now skipped when the previous state is still provably valid:

| Step | Before | Now |
|---|---|---|
| Conversation start (`POST /conversations`) on every connect | Sandbox re-enters `SETTING_UP_SKILLS` for ~17 s | Skipped when `GET /alive` on the agent-server already answers: the conversation is serving, restarting it only re-initializes skills |
| `/ssh/ensure` re-provision on every connect | reinstalls/restarts `sshd` (~4 s) | One live `ssh` round trip when the cached SSH coordinates belong to this sandbox; `/ssh/ensure` only on mismatch |
| Agent re-upload on every connect | streams `vl_agent` again (~2 s) | Cached `agent_sha` + healthy `/health` on the known worker port reuses the running agent |

Measured on a real Cloud sandbox (Termux-equivalent shell): **25.7 s → 1.8 s** warm connect,
**7.4 s** to resume a paused sandbox. Cold provisioning is unchanged (it must create the
sandbox). `VOIDLINK_DEBUG=1` plus `~/.local/state/voidlink/logs/voidlink.log` shows which
path was taken (`Warm resume: agent-server already serving`, `Reused healthy vl_agent`).

### Sandbox disk resets (container replacement)

The platform can replace a sandbox's container (node drain, runtime upgrade, pod restart) while
keeping the same sandbox id. Everything installed inside the previous writable layer is gone,
which is exactly the "my installs disappeared" symptom.

VOIDLINK now writes a random `disk_id` marker to
`$HOME/.local/state/voidlink/disk_id` inside the sandbox and stores the same value locally.
Every connect compares them (in the same exec it already uses, so no extra round trip):

* **Same id** → nothing to do.
* **Marker missing or different** → the writable layer was reset. VOIDLINK logs
  `Sandbox disk was reset (container replaced)`, reports `recovery_status=CONTAINER_REPLACED`
  in `status --json` and the dashboard, and — when a vault is configured — runs the same
  encrypted auto-restore used for replacement sandboxes. Without a vault it says so plainly
  instead of pretending the environment is intact.

The notice is reported once; the next clean connect clears it.

### GitHub-backed sandbox persistence

A sandbox's writable layer is not durable. When the platform replaces the container, `$HOME`,
installed packages and files disappear even though the sandbox id is unchanged. `voidlink
github` keeps a versioned snapshot in a **private** GitHub repository (`voidlink-sandbox`) as
release assets and restores it automatically into a reset or newly provisioned sandbox.

- **First run:** after the OpenHands key, VOIDLINK offers GitHub setup. A classic PAT with
  `repo` scope is enough; the token stays on the phone (`0600`) and never enters the sandbox,
  argv, logs or `state.json`. A private repo is created or reused automatically.
- **What is captured:** `$HOME`, `/opt`, `/usr/local` and apt source lists by default
  (override with `VOIDLINK_PERSIST_PATHS`). Caches and `node_modules` are excluded.
- **When it runs:** after a connect when the last snapshot is older than 15 minutes, before a
  pause, and on demand. The newest 3 snapshots are kept.
- **Restore:** on a new sandbox, a reset disk, or an explicit `voidlink replace`, the newest
  snapshot is downloaded and extracted as root before the connection is reported.
- **Commands:** `voidlink github status | setup | snapshot [note] | restore [tag] | disable |
  forget`.
- **Safety:** snapshots can contain credentials, so uploads to a public repo are refused
  (`VOIDLINK_GH_ALLOW_PUBLIC=1` overrides only if you accept that risk). The archive is capped
  at 900 MB (`VOIDLINK_PERSIST_MAX_MB`).

### WebSocket client selection (why `websocat: error running` happened)

`/ws/pty` and `/ws/tunnel` are protected by HTTP Basic (`voidlink:<bridge token>`). Each client
takes that credential differently, and getting it wrong produces the same opaque error:

| Client | Credential transport | Notes |
|---|---|---|
| `node` ≥ 22 (`lib/ws_client.js`) | `VL_WS_BASIC` env (base64 `user:pass`) | preferred; nothing secret on argv |
| `python3` (`lib/ws_client.py`) | `VL_WS_BASIC` env (base64 `user:pass`) | stdlib only, no pip installs |
| `websocat` | `--basic-auth user:password` **on argv** | websocat base64-encodes it itself; there is **no** `WEBSOCAT_BASIC_AUTH` env hook |

`websocat` was previously launched with a `WEBSOCAT_BASIC_AUTH` environment variable, which
websocat ignores — the handshake went out unauthenticated, the ingress answered
`401 Unauthorized`, and websocat reported only `websocat: error running`. The same broken
invocation sat in the SSH `ProxyCommand`, which is why SSH also degraded to PTY-only with
`sshd listening but end-to-end key auth probe failed`.

Selection order is `node` → `websocat` → `python3`. A failed PTY stream now prints an actionable
line (bridge reachable vs. `HTTP 401` token rejection) instead of leaving the raw client error as
the only clue, and `VOIDLINK_WS_DEBUG=1` turns on the handshake trace
(`VOIDLINK_TEST_WS_TRANSPORT=websocat|node|python` pins a specific client).

---

## Lifecycle, keepalive, and safe replacement

### Platform keepalive (~20-minute reaper)
OpenHands pauses idle sandboxes after roughly 20 minutes (`runtime_idle_timeout_seconds`, default `1200`). Probing `/alive`, `/health`, or `/ready` **does not** reset that timer. While you intentionally hold an active link (`VL_LINK_ESTABLISHED=1`), VOIDLINK periodically performs real agent-server work (zero-UUID bash stop / lightweight command or file call) so your active terminal is never reaped underneath you.

### True-idle auto-pause watchdog
- **Default:** pause after `7200` seconds (2 hours) of true inactivity.
- **Active guards** (any one blocks auto-pause): attached WS PTY clients (`active_clients > 0`), established **loopback↔loopback** TCP connections on the managed `sshd` port (`active_ssh > 0`), explicit busy guard (`apt` install, package upgrade, foreground command, file transfer, or vault job), or recent Termux UI interaction.
- **Idle accounting:** `/health`, `/telemetry`, `/busy`, `/ssh/ensure`, and authentication **never** reset `idle_s`. Only real user work (exec, PTY input/output while attached, file/vault ops, loopback SSH) counts as activity. Shared network-namespace sockets to non-loopback addresses are ignored.
- **Safe pause:** `voidlink pause` refuses with exit `75` while work or sessions are active unless `--force` is given. If the vault is armed and credentials are loaded, an encrypted snapshot is taken before pausing.

### Mutation, deletion & rotation guards
- **Read-only paths never mutate:** `--status --live`, dashboard background refresh (`[r]`), diagnostics, and the watchdog only observe Cloud state or heal an already-established transport. If your sandbox was paused or deleted externally, they report `PAUSED` / `MISSING` / `ERROR` and **never** resume or create a VM. `allow_replacement=0` guards hard-fail with `sandbox_missing` / `sandbox_error` rather than rotating.
- **Auth & network failures never rotate:** mid-session `401` key revocation, `403`, or Cloud/TLS failures fail honestly, never claim `CONNECTED`, and never provision a replacement.
- **Explicit connect recovery (`allow_replacement=1`):** when you explicitly run `voidlink connect`, `voidlink resume`, or `[1]` and the bound Cloud v1 sandbox is `MISSING` (externally deleted) or `ERROR`, VOIDLINK provisions a fresh sandbox, pauses the old one if still reachable, **auto-restores the latest vault snapshot** (running optional `~/.voidlink/on-restore.sh`), records `REPLACED_AND_RESTORED`, and verifies a live round-trip before `CONNECTED`.
- **Explicit computer replacement:** `voidlink replace` / `[8]` warns if no off-sandbox vault is armed, snapshots the current computer first when armed, provisions a fresh computer, pauses the old one, restores the latest snapshot, and verifies live.
- **Legacy v0:** background/guard paths (`allow_replacement=0`) refuse to recreate a missing v0 conversation; v0 `pause → resume` on an existing conversation preserves the workspace and burns **0 LLM tokens**.

---

## Off-sandbox encrypted vault

OpenHands sandboxes preserve `/home` and `/workspace` across pause/resume, but VM replacement or account deletion destroys local disk. VOIDLINK backs up **off-sandbox** (never into OpenHands Cloud Secrets, which are write-only from outside and cannot be read back for restore).

| Backend | Destination examples | Encryption | Notes |
|---|---|---|---|
| **restic** (runs inside sandbox) | S3 / MinIO, Backblaze B2, SFTP, WebDAV, rclone remotes (Google Drive, etc.) | Native restic AES-256-CTR + Poly1305 | Auto-installs `restic` in sandbox; deduplicated, incremental snapshots; optional system paths when root is available. |
| **HTTPS archive (`VLE1`)** | Nextcloud / WebDAV `PUT` URL, S3 presigned `PUT` URL | OpenSSL `aes-256-cbc` (`pbkdf2`, 600,000 iterations, SHA-256) + HMAC-SHA256 (PBKDF2 200,000 iterations) **encrypt-then-MAC** | Pure Python 3 + `openssl` inside sandbox; no extra SDKs needed. Spools to `/dev/shm` (`0600`, cleaned on exit) and uploads with exact `Content-Length` (strict WebDAV servers reject chunked encoding). HMAC is verified **before** any file is extracted on restore. |

- **Verification:** restic independently re-queries `snapshots --json --last 1` from the remote repository after every backup and fails if the snapshot cannot be confirmed. HTTPS archives seal ciphertext with `VLE1` HMAC-SHA256, require an HTTP `2xx` on `PUT` (compatible with `PUT`-only presigned URLs), and verify HMAC **before** decrypting/extracting on probe or restore. Only confirmed backups update `verified_at`.
- Passphrases live in RAM by default; you may opt in to saving them in `~/.config/voidlink/credentials/vault_secret.json` (`0600`) so unattended pre-pause backups can run.
- Default paths (both backends, filtered to those that exist): `/home`, `/workspace`, `/etc`, `/usr/local`, `/opt`, `/var/spool/cron`, `/root`, excluding package caches (`pip`/`uv`/`npm`/Trash/Kali apt cache) and pseudo-filesystems. HTTPS archives also embed a machine manifest (`dpkg --get-selections`, `apt-mark showmanual`, `pip freeze`, global `npm ls`, enabled systemd units, crontab).
- Override HTTPS-archive paths with `VOIDLINK_VAULT_PATHS="/home/user /workspace /etc/myapp"`.

---

## Security model & local file layout

- **No secrets in `argv` or logs:** `curl` reads headers/bodies via `--config -` on stdin, so API keys, `X-Session-API-Key`, Basic tokens, and vault passphrases never appear in `/proc/<pid>/cmdline` or `ps`. `ws_client.js` / `ws_client.py` receive Basic credentials through the environment, and the SSH `ProxyCommand` re-reads them from a `0600` file at connect time. `websocat` is the one exception: it has no env/header-file hook, so it must be handed `--basic-auth user:password` on argv (per-process, same-uid readable only); prefer `node`/`python3` when either is installed. `vl_redact` scrubs keys, tokens, `AWS_*`, `RESTIC_PASSWORD`, and URL credentials before writing logs or errors.
- **RAM/tmpfs-only session material:** `session_api_key` and the per-sandbox bridge token are **never** written to `state.json` or telemetry caches (defensive key-stripping on every state merge). Telemetry caches are marked stale instead of inventing live metrics when offline.
- **Subshell-safe HTTP errors:** `vl_http_request` persists sanitized status (`code`, `kind`, `error[:240]`) to `$VL_RUNTIME_DIR/http_last` (`0600`, atomic `mv` inside a private `0700` `mktemp -d` directory) so errors captured through `$(...)` subshells still surface accurate `401`/`403`/`404`/TLS diagnostics and trigger v0 fallback correctly.
- **Strict URL allowlist:** only `https://` / `wss://` remote endpoints (and `http://` / `ws://` on loopback for local tests) are permitted.
- **Strict permissions:**

| Path | Mode | Contents |
|---|---|---|
| `~/.local/share/voidlink/` | `0700` | Installed app (`bin/`, `lib/`, `sandbox/vl_agent`) |
| `~/.config/voidlink/` (`VOIDLINK_HOME`) | `0700` | Configuration & key store root |
| `~/.config/voidlink/credentials/openhands_key` | `0600` | Verified OpenHands API key |
| `~/.config/voidlink/credentials/vault_secret.json` | `0600` | Optional remembered vault passphrase/env |
| `~/.config/voidlink/keys/controller_ed25519` | `0600` | Local controller SSH identity (`.pub` `0644`) |
| `~/.config/voidlink/vault.json` | `0600` | Vault metadata (redacted URLs, no passphrase) |
| `~/.local/state/voidlink/state.json` | `0600` | Schema-3 non-secret state (sandbox ID, status, guards) |
| `~/.local/state/voidlink/telemetry*.json` | `0600` | Sanitized cached telemetry + age/staleness |
| `${TMPDIR:-$PREFIX/tmp or /tmp}/voidlink.XXXXXXXX` | `0700` | Per-process runtime dir (`http_last`, locks, probes — `0600` files, removed on exit) |

---

## Environment variables

| Variable | Default | Purpose |
|---|---|---|
| `OPENHANDS_API_KEY` / `VOIDLINK_OH_KEY` | unset | Ephemeral key override (not saved unless `VOIDLINK_SAVE_ENV_KEY=1`). |
| `VOIDLINK_SAVE_ENV_KEY` | `0` | Set `1` to persist an environment-provided key after live verification. |
| `VOIDLINK_API_BASE` | `https://app.all-hands.dev` | OpenHands Cloud or self-hosted API base (`https://` or loopback). |
| `VOIDLINK_ORG_ID` | auto from key | Explicit `X-Org-Id` override for org-scoped keys. |
| `VOIDLINK_HOME` | `~/.config/voidlink` | Config, credentials, and controller SSH keys directory. |
| `VOIDLINK_STATE_DIR` | `~/.local/state/voidlink` | State, sanitized telemetry cache, and logs directory. |
| `VOIDLINK_SSH_KEY` | `$VOIDLINK_HOME/keys/controller_ed25519` | Override controller SSH private key path. |
| `VOIDLINK_WATCHDOG_INTERVAL` | `30` (min `5`) | Seconds between watchdog ticks. |
| `VOIDLINK_VAULT_PATHS` | existing `/home /workspace /etc /usr/local /opt /var/spool/cron /root` | Space/newline-separated absolute paths for HTTPS archive backups. |
| `VOIDLINK_NO_COLOR` / `VOIDLINK_ASCII` / `VOIDLINK_NO_DIALOG` | `0` | Force plain/ASCII/built-in TUI rendering. |
| `VOIDLINK_ANIM` / `VOIDLINK_AUTO_REFRESH` / `VOIDLINK_NO_PAUSE` | `1` / `1` / `0` | Boot animation, dashboard auto-refresh, suppress "Press Enter" pauses. |
| `VOIDLINK_ALLOW_NON_TERMUX` | `0` | Allow `--self-check` / installer on desktop Linux. |

---

## Uninstall

```bash
# Removes app + $PREFIX/bin/voidlink; keeps credentials/state; NEVER touches remote sandboxes or backups:
bash ~/.local/share/voidlink/uninstall.sh

# Also delete local OpenHands key, vault config, SSH keypair, state, and logs:
bash ~/.local/share/voidlink/uninstall.sh --yes --purge
```

---

## Verification & testing

Run the complete local verification stack from the repository root:

```bash
bash tests/run_all.sh              # local suites + live probe (rc=77 live block is non-fatal)
bash tests/run_all.sh --local-only # skip live OpenHands probe entirely
bash tests/run_all.sh --with-live  # same explicit opt-in for live probe
```

| Suite | Checks | What it exercises |
|---|---:|---|
| ShellCheck (`-S warning`) | all shell files | `install.sh`, `uninstall.sh`, `bin/voidlink`, `lib/*.sh`, `tests/*.sh` — 0 warnings/errors |
| Syntax (`py_compile`, `node --check`) | 3 + 1 | `sandbox/vl_agent`, mock server, Python suites, `lib/ws_client.js` |
| `tests/test_unit.sh` | **70** | Input normalization/injection defense, redaction, schema-3 secret stripping, width/clamping, Cloud guards, subshell HTTP status, org `X-Org-Id`, v0 auth fallback, link self-heal gating |
| `tests/test_agent_protocol.py` | **36** | Real sockets + binary WSS frames, NUL/invalid-UTF-8 PTY bytes, resize, detach/replay, fragmented PUT, `/ws/tunnel` TCP piping, `VLE1` tamper/wrong-pass rejection, real `sudo` restic/archive, true-idle & loopback-only SSH counting, OpenSSH `[listener]` proctitle reuse & zero-orphan shutdown |
| `tests/test_cloud_local.sh` | **13** | Org-scoped v1 lifecycle, delayed start-task poll, non-mutating external pause/delete, `401` revocation, v0 connect/exec/pause/resume (0 LLM), watchdog busy guard → true-idle auto-pause |
| `tests/test_installer.sh` | **8** | Non-Termux refusal, bad flags, real kernel `noexec` mount (`126`), CRLF shared-storage install, `0700`/`0600` perms, zero `gh` deps, uninstall & `--purge` |
| `tests/test_integration_pty.py` | **33** | Real `pexpect` PTY TUI + real `/usr/sbin/sshd` + real CLI lifecycle, ingress drop/reconnect, `Ctrl-]` detach, pause refusal (`75`), backup/replace/external-delete restore, `80×24` & `48×20` layouts, 14 PNG screenshots |
| `tests/test_live_sandbox_ops.sh` | **20** | Opt-in live sandbox ops against a real OpenHands sandbox: API-key auth, sandbox discovery, in-process bridge bootstrap, real port resolution, exec inside the sandbox, root (`sudo`) escalation, file upload/download checksums, `apt-get` install as root, PTY open/write/read, forced reconnect + session reattach, post-reconnect exec (`--with-packages` adds the package test) |
| `tests/test_live_openhands.sh` | live / `77` | Real `app.all-hands.dev` read-only key verify + `--status --json --live` + leak scan; `--with-sandbox` runs full connect/exec/pause/resume/marker with EXIT-trap cleanup |

**Latest result:** **148 / 148 local checks passed, 0 failed, all static checks clean.** Live OpenHands Cloud egress from the Arena build sandbox is blocked at the TLS layer (`curl: (35) SSL_ERROR_SYSCALL` on `app.all-hands.dev:443`), so the live suite honestly exits **`77` (blocked)** and is never claimed as passed. No physical Android handset was available; Termux layout, `noexec` shared storage, CRLF, and `$PREFIX` shebang rewriting were verified in a kernel `noexec` Termux harness.

To run the live suite on an unrestricted machine (key read from a `0600` file or stdin, never `argv`):
```bash
VOIDLINK_LIVE_OH_KEY_FILE=/path/to/keyfile bash tests/test_live_openhands.sh
VOIDLINK_LIVE_OH_KEY_FILE=/path/to/keyfile bash tests/test_live_openhands.sh --with-sandbox
```

Full methodology, defect log, wire contracts, and blocked-item disclosure: **[`TEST_REPORT.md`](TEST_REPORT.md)**.
