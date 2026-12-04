# VOIDLINK v2.1.0 — Verification & Test Report

**Test date:** 2026-12-04 (UTC)
**Version under test:** `2.1.0` (upgraded from `2.0.0` / `main` `23bd9d5`)
**Final orchestrator result:** `bash tests/run_all.sh --with-live` → **exit `0` — 0 failed suites**

> **Honesty statement:** No physical Android phone, tablet, or Android emulator was available in the execution sandbox. At test time, `@Joshbond123` had **0 Codespaces** on GitHub (`total_count = 0` via both REST and `gh codespace list`), and creating a live Codespace was prohibited by the user's `start_stop_only` constraint. In addition, the sandbox's TLS-intercepting egress proxy injects workspace GitHub credentials on unauthenticated/invalid requests to `api.github.com`, and outbound access to `*.rel.tunnels.api.visualstudio.com` / `ghcr.io` is blocked. Every affected item is reported below as **BLOCKED**, never claimed as verified on real Android hardware or against a live GitHub Codespace VM.

---

## 1. Results summary

| Stage | Suite / command | Assertions | Passed | Failed | Explicitly blocked | Status |
|---|---|---:|---:|---:|---:|---|
| Static analysis | `shellcheck -x -P . -P lib -S style -e SC1090,SC1091 install.sh uninstall.sh bin/voidlink lib/*.sh tests/*.sh .devcontainer/ensure-sshd.sh` (19 shell files, ShellCheck 0.11.0) | — | — | **0 issues** | 0 | **CLEAN** |
| Unit (no network) | `tests/test_unit.sh` | **98** | **98** | **0** | 0 | **PASS** |
| Local HTTP integration | `tests/test_api_local.sh` against `tests/mock_github_server.py` over real `127.0.0.1` TCP sockets | **27** | **27** | **0** | 0 | **PASS** |
| Installer / uninstaller | `tests/test_installer.sh` (Termux `$HOME`/`$PREFIX` layout + real kernel `noexec` tmpfs + CRLF/`0644` shared files) | **7** | **7** | **0** | 0 | **PASS** |
| Real PTY + real OpenSSH + `dialog` + `scp` + `git` | `tests/test_integration_pty.py` (Scenarios A, B, C: `pexpect` PTYs, real `/usr/sbin/sshd` `StrictModes yes`, compiled `dialog` 1.3-20260721, PNG captures) | **39** | **39** | **0** | 0 | **PASS** |
| Live GitHub REST + `gh` CLI | `tests/test_live_github.sh` against `https://api.github.com` using authorized Drive PAT (read-only) | **12** | **10** | **0** | **2** | **PASS (2 env/constraint blocks)** |
| **Total dynamic assertions** | | **183** | **181** | **0** | **2** | |

(v2.0.0 baseline was 153 dynamic assertions / 151 passed + 2 blocked; v2.1.0 adds **30 new assertions** across keypair repair, tunnel gating, stderr classification, devcontainer merge/commit, duplicate prevention, SIGWINCH resize, Ctrl+C/Ctrl+D, background jobs, remote identity, real Git sync, real `scp` transfer, and `sshd_missing` remediation.)

Every shell suite enforces `(( FAIL == 0 && TOTAL == PASS ))` plus a `_VL_FAILED` latch so a failed inner `assert_eq` cannot be overwritten by a later `t_ok`.

---

## 2. Root-cause analysis: `failed to start SSH server`

Upstream `cli/cli` trunk was downloaded and inspected directly (`pkg/cmd/codespace/ssh.go`, `internal/codespaces/rpc/invoker.go:214`, `internal/codespaces/ssh.go`, `internal/codespaces/codespaces.go:25`, `internal/codespaces/api/api.go:539`), along with `devcontainers/features` `src/sshd` (v1.1.0).

### 2.1 Why GitHub reports this even when the Codespace is `Available`

1. `App.SSH` (`pkg/cmd/codespace/ssh.go`) calls `selectSSHKeys` → `GetCodespaceConnection` (opens a Live Share/dev-tunnel to the **VM host agent**) → `rpc.CreateInvoker` → `invoker.StartSSHServerWithOptions`.
2. `StartRemoteServerAsync(ctx, {UserPublicKey})` asks the **host agent** to start `sshd` **inside the dev container** and install the client public key.
3. If `response.Result == false`, `gh` returns:
   `error getting ssh server details: failed to start SSH server: Please check if an SSH server is installed in the container.`
   and exits **`1` before local `ssh` is ever executed**.
4. Container-side causes: `openssh-server` not installed (custom/minimal/Alpine image or custom Dockerfile), missing host keys (`ssh-keygen -A`), missing privilege-separation directory (`/run/sshd`), PAM `pam_loginuid.so` failing without systemd/logind, invalid `sshd_config` (`sshd -t` fails), or container `postCreate`/`postStart` still running when the user connects.

### 2.2 Defects in VOIDLINK v2.0.0 that made this worse

| Defect in v2.0.0 | Evidence | v2.1.0 fix |
|---|---|---|
| **Premature success banner** | `vl_ssh_exec_raw` printed `Interactive TTY attached.` *before* running `gh`, so exit `1` still looked like an attached TTY. | `vl_ssh_preflight` → `vl_ssh_probe` runs a real `gh codespace ssh -- … -T bash -s` script and requires `VL_PROBE_OK<TAB>user<TAB>host…` from the remote machine **before** `SECURE SHELL UPLINK` is printed. |
| **Stopped polling at `Available`** | Did not check `pending_operation` or `connection.tunnelProperties` (which `gh` fetches via `?internal=true&refresh=true`). | `vl_cs_wait_tunnel_ready` matches `cli/cli`'s `connectionReady()`. If an endpoint omits `connection` entirely, a short settle (`2s`) leads into the real probe rather than hanging. Tokens are never persisted. |
| **Non-deterministic key selection** | Relied on `gh` auto-discovery, which can fall back to `ssh -G localhost` half-pairs (`id_*` without `.pub`). | `vl_ssh_ensure_keypair` validates/re-derives `.pub`, quarantines corrupt private keys (`0600`), generates Ed25519 if missing, and passes explicit `-i … -o IdentitiesOnly=yes -o BatchMode=yes`. |
| **Retries only exit `255`** | `sshd_missing` exits `1`, so post-start container races were never retried and stderr was never captured/classified. | Stderr is tee'd to a `0600` runtime file and classified (`sshd_missing`→90, `tunnel`→91, `auth`→92, `keys`→93, `timeout`→94, `drop`→255, `remote_exit`). Bounded preflight retries (`VOIDLINK_SSHD_RETRIES=4`) handle postStart races; persistent `sshd_missing` opens the repair workflow. |
| **No container config / repair path** | Repo had no `.devcontainer/` and no remediation UI. | Added official `ghcr.io/devcontainers/features/sshd:1` + idempotent `ensure-sshd.sh` (`sshd -t` gated), pre-creation devcontainer check, and `[1]` re-probe / `[2]` local export / `[3]` Contents-API commit / `[4]` `gh codespace rebuild` + re-probe. |
| **No explicit TTY / keepalive tuning** | Interactive `gh codespace ssh` lacked explicit `-tt`; keepalive was 30s×3; one-shot commands had no `-T`. | Interactive uses `-tt` (verified live `stty size` SIGWINCH resize), `ServerAliveInterval=15`, `ServerAliveCountMax=4`, `TCPKeepAlive=yes`, `ConnectTimeout=15`; one-shot commands use `-T bash -s`. |

---

## 3. Additional real bugs caught & fixed during v2.1.0 verification

All issues below were found by executing the new/expanded tests and visually inspecting the rendered PNGs, then fixed and re-verified.

### 3.1 Application bugs

| # | Bug | How it was caught | Fix |
|---|---|---|---|
| 1 | **Reconnect started the wrong VM:** `vl_cs_reconnect` pinned `VL_TARGET` to `last_session_codespace`, but `vl_cs_start` called `vl_cs_ensure_selected`, overwriting `VL_TARGET` with `selected_codespace`. The selected VM was reported running while reconnect waited on the still-stopped last-session VM. | PTY Scenario A drop-reconnect (`psychic-space-barnacle-01` vs `upgraded-voidlink-created-01`) | `vl_cs_start [with-tunnel] [EXPLICIT_NAME]` accepts an explicit target and never overwrites it; `vl_cs_ensure_ready_for_ssh`, `vl_ssh_preflight`, and `vl_ssh_with_retry` all pass `"$name"` explicitly. |
| 2 | **Cold-start false `CONNECTED`:** after a previous process was killed mid-session, `state.json` still showed `CONNECTED` on next launch even though no SSH child existed. | PTY reopen screenshot inspection | `vl_state_init` reconciles `CONNECTED`/`CONNECTING*`/`RECONNECTING*` to `IDLE (previous session closed)` + `ssh_health: UNTESTED`. |
| 3 | **Duplicate tunnel wait:** `vl_cs_ensure_ready_for_ssh` and `vl_ssh_preflight` both polled `vl_cs_wait_tunnel_ready`. | PTY `[01] Connect` transcript | Tunnel gating now runs once inside `vl_ssh_preflight`. |
| 4 | **`ShuttingDown` start failure:** calling start while VM was `Stopping`/`ShuttingDown` POSTed `/start` immediately (HTTP `409`). | Code audit against state machine | `vl_cs_start` waits for `Shutdown` first, then POSTs `/start`. |
| 5 | **`VOIDLINK_LIB_DIR` unbound when libs sourced directly** under `set -u`. | Test-harness direct sourcing | `VL_SSH_LIB_DIR` self-resolves from `${BASH_SOURCE[0]}` when `VOIDLINK_LIB_DIR` is unset. |
| 6 | **`.devcontainer/` CRLF not normalized by `install.sh`** after copy from shared storage. | Installer suite `cr_files=1` check | `install.sh` strips CR and rewrites shebangs on staged `.devcontainer/*` as well. |
| 7 | **`8→4/5/6/7` double-back navigation:** finishing Git sync / file copy / diagnostics returned into the Menu 8 loop instead of the dashboard, unlike `8→1/2/3`. | PTY Scenario C navigation check | All Menu 8 sub-actions return consistently to the dashboard when their inner `0`/Back is chosen. |
| 8 | **Foreground/bold color bleed:** `C_PANEL` set only background (`48;5;233`), so `[01]` crimson-bold bled into grid labels and truncated values inherited border/badge foregrounds. | Visual PNG inspection + pixel RGB histogram | `C_PANEL` is now a single full SGR (`22;38;5;252;48;5;233`) — normal weight + silver fg + charcoal bg; explicit `${C_TEXT}`/`${C_BRIGHT}` on menu labels. |
| 9 | **Viewport overflow at 100×40, 90×32 cards, 50×24, and 50×16:** full 9-row logo + 4 cards + 19-row grouped list = 45 lines (>40) clipped the logo; 50×16 spacer lines pushed brand off-screen; `REPO … clean` truncated to `cle…`; 50-col banner lines truncated `Opening full TTY (-tt)`. | Visual PNG inspection + unit width tests | Block logo only when `VL_LINES >= 44`; 5-row circuit wallpaper banner at `19..43` rows (and narrow widths); 1-row brand + no spacer blanks below 19 rows (15 rows total at 50×16); grid menu below 46 rows; concise card values & exact `repo_w = VL_W - 10 - ${#git_disp}`; ≤43-char uplink banner lines. |

### 3.2 Test-harness bugs caught & fixed

- **`gh` bridge boolean-flag bug:** `while [[ "$1" == -* ]]; do ssh_flags+=("$1" "$2"); shift 2; done` treated boolean `-tt`/`-T` as value options, swallowing the following `-i`. Replaced with explicit value-option vs boolean-option parsing and `-i` de-duplication.
- **Drop injection fired on preflight probe:** added `VL_TEST_SSH_DROP_MODE=interactive` so mid-session drop tests verify probe success → interactive drop → re-probe → re-attach (4 real bridge calls).
- **`sshd` multiple `SetEnv` lines:** consolidated onto a single `SetEnv GITHUB_WORKSPACE=… CODESPACES=true CODESPACE_NAME=… HISTFILE=/dev/null` line so remote env markers are all present and test shells never write to `/home/user/.bash_history`.
- **Mock transition poll consumed tunnel delay in same request:** incremented initial `_tunnel_delay` by 1 on transition so `tunnel_delay_polls=3` truly requires 3 `?internal=true&refresh=true` polls.
- **Scenario C PAT sent before `read -s` disabled echo:** caught immediately by the global zero-PAT-leak transcript assertion; test now waits for `GITHUB PAT` prompt first.

---

## 4. Coverage by requirement (v2.1.0)

| Requirement | Verified by | Result |
|---|---|---|
| **sshd-missing root cause & official `sshd:1` feature** | `.devcontainer/devcontainer.json` + `ensure-sshd.sh` parity check (`cmp`), jq feature check, `VOIDLINK_SSHD_AUTO_INSTALL=0` honest failure, real `/usr/sbin/sshd -t` config validation | **PASS** |
| **Never claim TTY attached before real remote session** | Unit: preflight rc `90` → `vl_ssh_exec_raw` never called. PTY C1: persistent `sshd_missing` ×3 → zero `Full TTY (-tt) opening` banners; export fix → `REBUILD` → verified probe → shell `POST_REBUILD_SHELL_OK`. PTY C2: transient ×2 → 2 failed probes + 1 OK probe logged *before* interactive `-tt` call. | **PASS** |
| **Tunnel readiness gating without persisting tokens** | Unit `vl_tunnel_ready_from_json` (complete/incomplete/pending/missing), cache disk check (`tunnel_ready=true`, zero `connectAccessToken`/`managePortsAccessToken`), local HTTP delayed issuance (3 internal polls) & honest timeout rc `3` | **PASS** |
| **SSH keypair generation / `.pub` repair / corrupt quarantine** | Unit subtests 1–8 + PTY explicit `-i` pass-through | **PASS** |
| **Interactive remote Linux terminal (`-tt`, resize, Ctrl+C, Ctrl+D, long jobs)** | PTY C2 against real OpenSSH `sshd`: `stty size` `32 90` → `setwinsize(36,100)` → `36 100` → `32 90`; `sleep 30` + `\x03` → `INT_STATUS=130`; detached background job wrote `BG_JOB_FINISHED`; `\x04` → `completed (exit 0)` | **PASS (real loopback OpenSSH via `gh` bridge)** |
| **Remote identity (`whoami`/`hostname`/`pwd`/`uname -a`/`ls -la`) & local-vs-remote clarity** | PTY interactive + `[8]→[3]`: `CODESPACES=true`, `CODESPACE_NAME=sim-voidlink-remote-vm`, Linux `uname -a`, remote `sshd_marker.txt`; uplink panel explicitly labels `LOCAL Termux` vs `REMOTE user@host` | **PASS** |
| **Remote file create & retrieve / upload (`gh codespace cp`)** | PTY `[8]→[5]` over real `scp`/SFTP to loopback `sshd`: `VOIDLINK_PERSIST_PROOF_7731` downloaded byte-exact; `TERMUX_TO_CODESPACE_991` uploaded byte-exact | **PASS** |
| **Git sync (status / commit+push / `--ff-only` pull)** | PTY `[8]→[4]`: remote commit pushed to real bare `remote_origin.git`, verified by cloning into `other_clone`; peer commit pulled via `--ff-only` and verified in remote workspace | **PASS** |
| **Duplicate prevention & devcontainer pre-check on `[5]`** | Local HTTP: existing repo + cancel → 0 `POST /user/codespaces`. PTY A: duplicate panel shown → continue → Alpine-without-sshd warning → `CREATE` → provisioned & auto-selected | **PASS (simulator; live creation prohibited)** |
| **Devcontainer fix commit via Contents API** | Local HTTP `PUT /repos/…/contents/…` with existing `sha` merge: preserved `alpine:3.19`, added `sshd:1` + `postStartCommand`, uploaded `ensure-sshd.sh` | **PASS** |
| **Reconnect to exact existing Codespace + network-drop recovery** | PTY A: `[9]` resumes last-session VM; mid-session `255` drop → re-probe → attempt 2/3 → `AFTER_DROP_RETRY_OK`; stop/start state transitions + offline relaunch keep token & cache | **PASS** |
| **Local link disconnect (`[8]→[7]`) & account disconnect (`[11]`)** | PTY: `DISCONNECTED (local)` leaves remote VM `Available`; `[11]` deletes token and blocks live ops | **PASS** |
| **Redesigned wallpaper, cards, navigation, animations & Termux theme** | Unit exact-width checks (panels 40–120, side-by-side 80, banner 89, wide brand 69), Termux `colors.properties` backup+apply (`0600`), 9 regenerated PNGs visually inspected + OLED wallpaper asset | **PASS** |
| **All v2.0.0 regressions (CRLF, noexec `126`, `curl -q -K -`, `08`/`09` octal, `eval`-free dispatch, 401 quarantine, pagination host guard)** | Unit 98/98, Local API 27/27, Installer 7/7, PTY Scenario A | **PASS** |
| **Live PAT auth, permissions, expiry, REST↔`gh` agreement, v1→v2 migration, zero leaks** | Live GitHub suite tests 01–08, 10, 12 (`@Joshbond123`, id `173579806`, `total=0`, `gh` count `0`, expiry `2026-12-05 04:27:33 UTC` (final run; earlier run `03:22:51 UTC`)) | **PASS** |

---

## 5. Test environment

- **OS / kernel:** Linux x86_64 container sandbox (E2B), Bash 5.x, Python 3.11 venv (`/tmp/voidlink_testenv/venv`).
- **Tools:** ShellCheck **0.11.0**, `curl`, `jq`, `gh` **2.23.0**, OpenSSH **9.2p1** (`ssh`, `scp`, `ssh-keygen`, real `/usr/sbin/sshd`), `git` **2.39.5**, `gcc`/`make`, passwordless `sudo -n` (real `noexec,nosuid,nodev` tmpfs + throwaway loopback `sshd`).
- **Compiled from upstream source for testing** (Debian `apt` mirrors unreachable): ThomasDickey `ncurses` (wide) + **`dialog` 1.3-20260721** into `/tmp/voidlink_testenv/local`.
- **Python test libs:** `pexpect`, `pyte`, `Pillow` (DejaVu Sans Mono regular/bold for PNG rendering).
- **Android / Termux availability:** **none** — no `adb` device, no `/dev/kvm`, no `qemu`/`emulator`/`docker`/`proot`, and Android/Termux mirrors are unreachable from the sandbox.

---

## 6. Explicitly BLOCKED / environment-limited items

### 6.1 Real Android device or genuine Android emulator + Termux — **BLOCKED**

- No Android device (`adb` absent), no `/dev/kvm`, no `qemu`/`emulator`/`docker`/`proot`, and `dl.google.com`, `f-droid.org`, `packages.termux.dev` are blocked by sandbox egress rules.
- **What ran instead:** `tests/termux_harness.sh` reproduces Termux's `$HOME`/`$PREFIX` layout, `$PREFIX/bin/bash`, `$PREFIX/etc/termux/termux.properties`, `TERMUX_VERSION`, logging `pkg` shim, `gh codespace ssh|cp|rebuild` bridge to a **real OpenSSH `sshd`**, Windows/Drive **CRLF + `0644`** shared-storage files, and a **real kernel `tmpfs` mounted `noexec,nosuid,nodev`**.
- **Limitation:** not an ARM64 Android runtime, Bionic libc, SELinux context, or real Termux app.
- **On-device acceptance pass (ARM64 Termux):**
  1. `termux-setup-storage`; unzip `VOIDLINK-Termux.zip`; run `bash install.sh` (confirm `./install.sh` → `Permission denied` `126`).
  2. `voidlink --self-check` → `PASS`; enter PAT → `@Joshbond123` `VERIFIED`.
  3. Select/create an SSH-enabled Codespace (with `sshd:1` + `ensure-sshd.sh` committed & rebuilt if custom image).
  4. `[1]` Connect → verify preflight probe → run `whoami; hostname; pwd; uname -a; ls -la`; rotate phone / change font size and run `stty size`; test `sleep 30` + `Ctrl+C`; `exit` or `Ctrl+D` back to dashboard.
  5. `[8]→[5]` upload/download a file; `[8]→[4]` Git status/commit/push/pull on a test branch; switch Wi-Fi ↔ mobile data mid-session and confirm `255` reconnect; `[4]` stop → `[1]` start & reconnect → verify workspace file persisted.

### 6.2 Live GitHub Codespaces start / `gh codespace ssh` / stop — **BLOCKED (2 independent reasons)**

1. **Zero existing Codespaces + no-creation constraint:** live `GET /user/codespaces?per_page=100` and `GH_TOKEN=<Drive PAT> gh codespace list` both returned **0 Codespaces** for `@Joshbond123` on 2026-12-04. Under `start_stop_only`, VOIDLINK did **not** create a live Codespace (avoiding quota/billing). Live start/SSH/stop/restart persistence on GitHub infrastructure therefore **could not be executed** in this session.
   - Once a Codespace exists on the account (and sandbox tunnel egress is available, or on your phone), `tests/test_live_github.sh` test 11 automatically runs `vl_cs_start plain "$target"` → `vl_ssh_preflight` → remote `whoami; hostname; pwd; uname -a` → restores initial `Shutdown` state when `VOIDLINK_LIVE_TARGET=<name>` is set.
2. **Codespaces tunnel & GHCR egress blocked:** `global.rel.tunnels.api.visualstudio.com`, `objects.githubusercontent.com`, and `ghcr.io` return `000` from the sandbox. Real `gh codespace ssh` requires the tunnel relay, and pulling `ghcr.io/devcontainers/features/sshd:1` requires GHCR access.

### 6.3 Live GitHub negative `401` test — **BLOCKED by sandbox TLS credential-injection proxy**

- Requests to `https://api.github.com/user` with an invalid PAT (or no auth) return **`HTTP 200` (`@Joshbond123`)** because TLS is terminated by `issuer: O=E2B; CN=E2B Proxy CA`, which injects the workspace's connected GitHub credential.
- `401`/`403`/`402`/`404`/`409`/`422`/`429`/`5xx` handling, first-run `401` rejection without saving, token quarantine, and LIMITED-mode blocking were verified over real loopback TCP sockets against `mock_github_server.py` and in PTY Scenario A.

### 6.4 Test PAT handling & expiry

- The authorized PAT was stored only at `/tmp/.voidlink_test_pat` (`0600`, outside the repository), read into shell variables/stdin only (`curl -q -K -`, `--auth-stdin`), never passed in argv, never printed, never committed, and ambient `GH_TOKEN`/`GITHUB_TOKEN` were unset during live tests. No credential value appears in any tracked file, log, screenshot, or report; the credential was **not** rotated or replaced.
- GitHub's final `GitHub-Authentication-Token-Expiration` header reported **`2026-12-05 04:27:33 UTC` (final run; earlier run `03:22:51 UTC`)**. After that timestamp, live tests require a fresh authorized PAT via `VOIDLINK_LIVE_PAT_FILE`.
- Temporary PAT/probe files and build trees were deleted at cleanup (see final delivery report); zero PAT material exists in git, screenshots, logs, or the release ZIP.

---

## 7. Reproduce

```bash
# Full local + PTY/OpenSSH/dialog stack:
PATH="/path/to/shellcheck/bin:$PATH" VOIDLINK_TEST_PYTHON=/path/to/python bash tests/run_all.sh

# Include read-only live GitHub checks (PAT file mode 600, outside git):
VOIDLINK_LIVE_PAT_FILE=/path/to/pat bash tests/run_all.sh --with-live

# Opt-in live start / verified SSH / stop on ONE existing Codespace (never creates or deletes):
VOIDLINK_LIVE_TARGET=<existing-codespace-name> VOIDLINK_LIVE_PAT_FILE=/path/to/pat \
  bash tests/test_live_github.sh
```
