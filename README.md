# VOIDLINK v2.0.0

**Remote Cybersecurity Operations Terminal for GitHub Codespaces — built for Android Termux.**

VOIDLINK is a modular Bash + official GitHub REST API + `gh` CLI controller that lets you authenticate with a GitHub Personal Access Token (PAT), discover and inspect your Codespaces, start/stop/provision machines, and attach a full interactive SSH terminal from your phone — then drop cleanly back into the dashboard when you type `exit`.

> **Rebuilt from scratch (v2.0.0).** v1 was a single script with 8 menu entries that could fail with `"Unknown command"` on CRLF/whitespace input or `dialog` exit codes. v2 replaces it with a table-driven, `eval`-free dispatcher, strict `0600`/`0700` credential storage, real state polling, offline-preserving auth, v1→v2 migration, and 12 fully tested operations.

---

## Screenshots (rendered from real PTY sessions)

| Desktop / landscape (100×40) | Phone portrait (50×24) |
|---|---|
| ![Dashboard 100x40](docs/screenshots/dashboard_desktop_100x40.png) | ![Dashboard 50x24](docs/screenshots/dashboard_portrait_50x24.png) |

| First-launch PAT popup (`dialog --passwordbox`) | Live machine telemetry |
|---|---|
| ![Auth popup](docs/screenshots/auth_popup_dialog_80x24.png) | ![Machine telemetry](docs/screenshots/machine_telemetry_100x40.png) |

---

## Requirements

- **Android** with **[Termux](https://f-droid.org/en/packages/com.termux/)** (F-Droid or official GitHub build; Play Store builds are outdated).
- ARM64 (aarch64), ARM, or x86_64 Android — all dependencies come from Termux `pkg`.
- Packages installed automatically by `install.sh` if missing:
  - Required: `curl`, `jq`, `gh`, `openssh` (`ssh`), `coreutils` (`stty`), `sed`, `ncurses-utils` (`tput`)
  - Optional: `dialog` (ncurses popups; if absent, VOIDLINK uses its built-in ANSI cyberpunk TUI automatically)

---

## Installation on Termux

1. Download and extract `VOIDLINK-Termux.zip` (for example into `~/storage/downloads/VOIDLINK` or `$HOME/VOIDLINK`).
2. If extracting into shared storage for the first time, grant Termux storage access once:
   ```bash
   termux-setup-storage
   ```
3. Enter the extracted folder and run the installer **with `bash`**:
   ```bash
   cd ~/storage/downloads/VOIDLINK     # or wherever you extracted VOIDLINK/
   bash install.sh
   ```

> **Why `bash install.sh` and not `./install.sh`?**
> Android mounts `/sdcard` / `/storage/emulated/0` with `noexec`, so `./install.sh` fails with `Permission denied` (exit `126`). Running `bash install.sh` reads the script without needing an exec bit, self-heals Windows/Drive **CRLF** line endings, copies the app into Termux private storage (`$HOME/.local/share/voidlink`), rewrites shebangs to `#!$PREFIX/bin/bash` (Android has no `/usr/bin/env`), installs `$PREFIX/bin/voidlink`, verifies `--self-check`, and **auto-launches VOIDLINK**.
>
> Installer flags:
> - `bash install.sh --no-launch` — install and verify without opening the dashboard.
> - `bash install.sh --allow-non-termux` — explicit desktop-Linux compatibility install (testing only).

After installation, launch from anywhere in Termux:

```bash
voidlink
```

### Upgrading from VOIDLINK v1

If `~/.config/voidlink/github_pat` and/or `~/.config/voidlink/selected_codespace` exist from v1 and you use the default config directory:
- Legacy `github_pat` permissions are immediately tightened to `0600`.
- The token is atomically written to `~/.config/voidlink/credentials/token` (`0600`) inside a `0700` directory, verified on disk, and only then is the legacy `github_pat` removed.
- `selected_codespace` is imported into `state.json` and validated against your real GitHub Codespaces list (missing/deleted targets are cleared safely).
- A migrated token is **still validated live against GitHub** before VOIDLINK reports you as authenticated.

---

## GitHub Personal Access Token (PAT)

On first launch (or after `[11] Disconnect`), VOIDLINK shows a **hidden-input PAT popup** (`dialog --passwordbox` or native `read -s`). Nothing is saved until GitHub confirms your identity and Codespaces permission.

### Option A — Fine-grained PAT (recommended)

Create at <https://github.com/settings/personal-access-tokens>:
1. **Token name:** e.g. `VOIDLINK-Termux`
2. **Expiration:** choose the shortest practical lifetime (VOIDLINK displays GitHub’s reported expiration timestamp and warns when <24h remain).
3. **Repository access:** *All repositories*, or *Only select repositories* containing the repos whose Codespaces you want to list/connect to/create.
4. **Permissions → Account permissions → Codespaces:** **Read and write**.

> Fine-grained PATs return an **empty `X-OAuth-Scopes` header** — this is normal GitHub behavior. VOIDLINK therefore probes `GET /user/codespaces` directly instead of guessing from `X-OAuth-Scopes`.

### Option B — Classic PAT

Create at <https://github.com/settings/tokens>:
- Enable the **`codespace`** scope (required to list/start/stop/create/connect).
- Enable **`repo`** if you need to create Codespaces on **private** repositories.

### Organization repositories & SSO

If an organization enforces SAML SSO or restricts fine-grained PATs, click **Configure SSO → Authorize** on the token page for that organization (and ensure the org allows PAT access / Codespaces). VOIDLINK surfaces HTTP `403` policy/SSO errors verbatim rather than claiming success.

### What VOIDLINK checks before saving

1. `GET /user` — must return HTTP `200` and an account `login` (`401` → rejected immediately, nothing stored).
2. `GET /user/codespaces?per_page=1` — must return HTTP `200`.
   - If `/user` succeeds but `/user/codespaces` returns `403`/`404`, the token can only be used in **LIMITED** mode (live Codespaces operations stay blocked with a clear explanation).
3. Only then is the token written atomically to `~/.config/voidlink/credentials/token` with mode `0600`.

---

## Dashboard — all 12 operations

At the prompt (`VOIDLINK ::`), enter `1`–`12` (leading zeros like `01` and surrounding spaces/CRLF are normalized; `0`/`00` also exit; blank `Enter` redraws; `r` refreshes; `?` opens help; `q`/`exit`/`quit` exits).

| # | Operation | What it does |
|---|---|---|
| **1** | **Connect to Codespace** | Ensures a target is selected, starts it if stopped, polls real GitHub state until `Available`, then opens an interactive `gh codespace ssh` TTY. Typing `exit` or `Ctrl+D` returns to the dashboard. Auto-retries SSH exit `255` transport drops (with confirmation). |
| **2** | **Select Codespace** | Fetches your live Codespaces and opens a picker (native numbered list or `dialog --menu`) showing state, name, repo, and machine. Persists selection atomically. |
| **3** | **Start Codespace** | Idempotent start: reads live state first (no redundant POST if already `Available`), calls `POST /user/codespaces/{name}/start` when needed, polls until `Available`, and reports `Failed`/timeouts/`402` quota errors honestly. |
| **4** | **Stop Codespace** | Shows target, repo, branch, and GitHub-reported uncommitted/unpushed flags, asks for explicit confirmation, calls `POST /user/codespaces/{name}/stop`, and polls until `Shutdown`. |
| **5** | **Create Codespace** | Guided wizard: repository source (**[1]** pick from `/user/repos` accessible to your token, or **[2]** enter `owner/repo` manually — verified via `GET /repos/{owner}/{repo}`), machine SKU (from `GET /repos/{owner}/{repo}/codespaces/machines` — sorted by vCPU/RAM/disk, defaulting to the smallest available SKU), branch/ref (defaults to the repo’s `default_branch`), idle timeout (`5`–`240` min, default `15`), optional devcontainer path, optional location. Requires typing **`CREATE`** before `POST /user/codespaces`. Polls until `Available` and **auto-selects** the new Codespace. |
| **6** | **List all Codespaces** | Paginated live inventory (state badge, name, repo, machine, idle limit); shows `STALE/CACHED` banner and last error when offline. |
| **7** | **View machine information** | Live `GET /user/codespaces/{name}` telemetry: display name, owner/billable user, repo, branch, Git ahead/behind/dirty/unpushed, SKU, vCPU/RAM/storage, prebuild, location, idle timeout, retention, created/last-used timestamps, devcontainer, web URL. |
| **8** | **Open remote terminal** | Submenu: **[1]** interactive shell (full TTY) or **[2]** run a single remote command. Commands are staged in a `0600` temp script and piped via `gh codespace ssh … bash -s` (zero local `eval` and no shell-quoting corruption). Exact remote exit codes (e.g. `7`, `127`) are displayed unchanged. |
| **9** | **Reconnect to existing Codespace** | Resumes your last SSH session target (falling back to selected target), ensures it is `Available`, and re-attaches with transport-drop retry. |
| **10** | **GitHub authentication settings** | View masked token metadata (type, length — **never the value**), storage path/modes, expiry, scopes/permissions, last validation time; **[1]** revalidate live, **[2]** replace PAT, **[3]** permission & revocation instructions. |
| **11** | **Disconnect GitHub account** | Confirms, deletes local credential + account cache, resets selected target, and switches to a locked `DISCONNECTED` dashboard. **Does not stop or delete any GitHub Codespaces.** |
| **12** | **Exit application** | Restores terminal state, stops background spinner, cleans runtime temp dir, exits `0`. |

---

## CLI & automation reference

```text
voidlink                     Launch interactive cyberpunk dashboard
voidlink --self-check [--json]
                             Verify dependencies, gh codespace ssh, Termux & file modes
voidlink --status [--json]   Report last saved auth/target/counts from local metadata
voidlink --status --live [--json]
                             Revalidate with GitHub + refresh inventory (read-only)
voidlink --auth-stdin [--yes]
                             Read PAT from stdin, validate with GitHub, save (0600)
voidlink --disconnect --yes  Remove locally stored PAT & cached account state
voidlink --version           Print version
voidlink --help              Show usage

UI flags: --no-color | --ascii | --no-dialog
```

Example — non-interactive authentication and live status (token never appears in `ps` / argv):

```bash
voidlink --auth-stdin --yes < /path/to/protected/pat.txt
voidlink --status --json --live | jq .
```

### Environment variables

| Variable | Default | Purpose |
|---|---|---|
| `VOIDLINK_HOME` | `$XDG_CONFIG_HOME/voidlink` or `~/.config/voidlink` | Credential & auth metadata directory (`0700`) |
| `VOIDLINK_STATE_DIR` | `$XDG_STATE_HOME/voidlink` or `~/.local/state/voidlink` | `state.json`, per-user cache, redacted logs (`0700`) |
| `VOIDLINK_PAT` | unset | Supply PAT in memory without saving unless `VOIDLINK_SAVE_ENV_PAT=1` |
| `VOIDLINK_NO_DIALOG` | `0` | `1` forces native ANSI UI (same as `--no-dialog`) |
| `VOIDLINK_ASCII` | `0` | `1` forces ASCII borders |
| `VOIDLINK_NO_COLOR` / `NO_COLOR` | unset | Disable ANSI colors |
| `VOIDLINK_ANIM` | `1` | `0` disables background spinner animation |
| `VOIDLINK_SSH_RETRIES` | `3` | Max interactive SSH attempts on exit `255` |
| `VOIDLINK_START_TIMEOUT` / `VOIDLINK_STOP_TIMEOUT` / `VOIDLINK_CREATE_TIMEOUT` | `240` / `120` / `300` | State-poll timeouts (seconds) |

### Environment variables for testing only

`VOIDLINK_API_BASE`, `VOIDLINK_POLL_INTERVAL`, `VOIDLINK_API_BACKOFF`, `VOIDLINK_NO_PAUSE`, `VOIDLINK_INSTALL_DIR`, `VOIDLINK_ALLOW_NON_TERMUX`, `VOIDLINK_TEST_DIALOG`. Never point `VOIDLINK_API_BASE` at an untrusted server: it receives your PAT.

---

## Security model

- **Never in argv or process listings:** the PAT is sent to `curl -q -K -` over **stdin**. `-q` (first flag) disables `~/.curlrc` / `CURL_HOME` so local curl configs cannot inject headers or hijack URLs.
- **Strict permissions & ownership:** `umask 077`; config/state/cache/log/runtime dirs `0700`; token, `auth.json`, `state.json`, cache, logs, and staged remote scripts `0600`. Startup refuses credential files not owned by the current UID and tightens loose modes.
- **Atomic persistence:** write-to-temp + `chmod 600` + `mv`; corrupt `state.json` is backed up (`state.json.corrupt.<epoch>`) instead of crashing.
- **No `eval` anywhere:** menu dispatch uses an associative handler table with `^[0-9]{1,2}$` + base-10 (`10#$n`) validation. Shell metacharacters in menu input are rejected as data.
- **Cross-host pagination blocked:** `Link: rel="next"` URLs must stay on the configured API origin, preventing token exfiltration.
- **Mutation requests are never blindly retried:** only `GET`/`HEAD` auto-retry on transient network/`5xx`/secondary-rate-limit. If a `POST start/stop` hits a network drop or `409`, VOIDLINK reads actual live state before deciding what happened.
- **Ambient token isolation for `gh`:** `vl_gh_exec` runs `env -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN -u GITHUB_ENTERPRISE_TOKEN GH_TOKEN="$VL_TOKEN" gh …` so another token on the device cannot hijack the session.
- **Log redaction:** token patterns (`github_pat_*`, `gh[pousr]_*`, active token values) are stripped before writing logs or diagnostics.

---

## Offline behavior & data safety

- **Transient network outage / `5xx` / rate limit:** saved credentials are **kept**. If you have previously verified metadata, VOIDLINK starts in `OFFLINE` mode showing cached inventory marked stale; live mutations re-check connectivity first and refuse cleanly if GitHub is unreachable.
- **Real `401 Bad credentials` on a saved token:** the rejected token file is quarantined (`token.rejected.<epoch>`, `0600`), never silently reused, and you are prompted to authenticate again.
- **Deleted Codespaces (`404`):** selection is cleared with an explicit notice. **Deleted Codespaces and unbacked-up data cannot be recovered automatically by VOIDLINK.** Stopping a Codespace preserves its disk (subject to GitHub’s retention policy); **deleting** a Codespace destroys its disk. Commit and push important work before deletion or retention expiry.
- **Billing & quotas:** GitHub controls billing, spending limits, machine availability, maximum lifetime, and idle shutdown. HTTP `402` / `403` / `422` responses are shown verbatim with actionable context.

---

## Uninstall

From the original folder or the installed copy:

```bash
# Remove app + global launcher, KEEP credentials/state:
bash ~/.local/share/voidlink/uninstall.sh

# Remove app + global launcher AND delete local credentials, cache, state, logs:
bash ~/.local/share/voidlink/uninstall.sh --purge

# Non-interactive:
bash ~/.local/share/voidlink/uninstall.sh --yes --purge
```

To revoke access on GitHub itself, also delete/rotate the PAT at <https://github.com/settings/personal-access-tokens>.

---

## Project layout

```text
VOIDLINK/
├── bin/voidlink          # CLI entry point, self-check, --status, --auth-stdin, --disconnect
├── lib/
│   ├── core.sh           # set -u -o pipefail (no set -e), paths, perms, atomic I/O, redaction, traps
│   ├── ui.sh             # responsive ANSI cyberpunk panels, spinner, safe TTY reads, dialog adapter
│   ├── api.sh            # curl -q -K - REST client, header parsing, pagination, error taxonomy
│   ├── persist.sh        # state.json v2 + per-user cache + v1 selection migration
│   ├── auth.sh           # PAT sanitize/validate/persist, first-run popup, v1 token migration, menus 10–11
│   ├── controller.sh     # menus 1–9: list/select/start/stop/create/info + gh codespace ssh transport
│   └── dispatch.sh       # normalization + associative command table + dashboard renderer & loop
├── install.sh            # CRLF self-heal + Termux noexec-safe atomic installer
├── uninstall.sh          # CRLF self-heal + keep/--purge removal
├── VERSION               # 2.0.0
├── README.md
├── TEST_REPORT.md        # honest test results, bugs fixed, and environment limitations
├── docs/screenshots/     # real PTY-rendered PNG evidence (no secrets)
└── tests/
    ├── run_all.sh               # one-command test orchestrator
    ├── test_unit.sh             # isolated unit tests (no network)
    ├── mock_github_server.py    # stateful 127.0.0.1 GitHub REST simulator
    ├── test_api_local.sh        # real-socket HTTP protocol/lifecycle tests against simulator
    ├── termux_harness.sh        # Termux HOME/PREFIX + real kernel noexec tmpfs + CRLF builder
    ├── test_installer.sh        # install / noexec / CRLF / uninstall / --purge suite
    ├── term_screenshot.py       # pyte + Pillow terminal-to-PNG renderer (xterm ACS aware)
    ├── test_integration_pty.py  # real PTY + real OpenSSH sshd + real dialog end-to-end suite
    └── test_live_github.sh      # read-only live GitHub REST + gh CLI verification
```

---

## Running the tests

```bash
# Unit + local HTTP API + installer + (PTY/SSH if python deps installed)
bash tests/run_all.sh

# Include read-only live GitHub verification (never creates Codespaces)
VOIDLINK_LIVE_PAT_FILE=/path/to/pat bash tests/run_all.sh --with-live
```

Optional Python test dependencies (for the real-PTY/SSH/screenshot suite): `pip install pexpect pyte pillow`. Static analysis: `shellcheck -x -P . -P lib -S style -e SC1090,SC1091 install.sh uninstall.sh bin/voidlink lib/*.sh tests/*.sh`.

See **[TEST_REPORT.md](TEST_REPORT.md)** for exact results, bugs discovered and fixed during testing, and explicit environment limitations (including blocked physical-Android/emulator testing).

---

## Troubleshooting

| Symptom | Cause & fix |
|---|---|
| `./install.sh: Permission denied` (exit `126`) | Android shared storage is `noexec`. Always run `bash install.sh`. |
| `set: pipefail\r: invalid option name` | Caused by CRLF line endings. v2’s `install.sh`/`uninstall.sh` self-heal CRLF automatically; if using an old copy, run `sed -i 's/\r$//' install.sh`. |
| `HTTP 401 — token is invalid, expired, or revoked` | Regenerate/rotate your PAT on GitHub and enter it again (or use `[10] → [2] Replace`). |
| `LIMITED mode` / `lacks Codespaces permission` | Fine-grained PAT: set **Account permissions → Codespaces: Read and write**. Classic PAT: enable **`codespace`** scope. |
| `HTTP 403` on an organization repository | Authorize SAML SSO for the token (**Configure SSO**) and check org PAT/Codespaces policies. |
| `HTTP 402` on start/create | GitHub Codespaces spending limit or included quota exhausted — check GitHub Billing. |
| `SSH exit 255` / tunnel drop | Wi-Fi ↔ mobile-data handoff or VM still waking. VOIDLINK offers reconnect, re-checks `Available` state, and uses `ServerAliveInterval=30`. |
| Box-drawing characters look wrong on an unusual terminal | Run `voidlink --ascii` or `voidlink --no-color`. Termux’s default `xterm-256color` renders full Unicode. |
| SSH shell is not `root` | Expected: `gh codespace ssh` logs in as the `codespace` user; use `sudo` inside the VM if needed. VOIDLINK never claims root access. |
