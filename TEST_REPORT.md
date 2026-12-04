# VOIDLINK v2.0.0 — Verification & Test Report

**Test date:** 2026-12-04 (UTC)
**Version under test:** `2.0.0`
**Final orchestrator result:** `bash tests/run_all.sh --with-live` → **exit `0` — 0 failed suites**

> **Honesty statement:** No real Android phone, tablet, or Android emulator was available in the execution sandbox. No live Codespace existed on the authorized GitHub account at test time, and live Codespace creation was explicitly prohibited by the user. In addition, the sandbox’s TLS-intercepting egress proxy injects workspace GitHub credentials on unauthenticated/invalid requests to `api.github.com` and blocks GitHub’s Codespaces tunnel endpoints. Every one of those items is reported below as **BLOCKED**, never as passed on real hardware or against a live Codespace VM.

---

## 1. Results summary

| Stage | Suite / command | Assertions | Passed | Failed | Explicitly blocked | Status |
|---|---|---:|---:|---:|---:|---|
| Static analysis | `shellcheck -x -P . -P lib -S style -e SC1090,SC1091 install.sh uninstall.sh bin/voidlink lib/*.sh tests/*.sh` (14 shell files) | — | — | **0 issues** | 0 | **CLEAN** |
| Unit (no network) | `tests/test_unit.sh` | **83** | **83** | **0** | 0 | **PASS** |
| Local HTTP integration | `tests/test_api_local.sh` against `tests/mock_github_server.py` over real `127.0.0.1` TCP sockets | **23** | **23** | **0** | 0 | **PASS** |
| Installer / uninstaller | `tests/test_installer.sh` (Termux `$HOME`/`$PREFIX` layout + real kernel `noexec` tmpfs + CRLF/`0644` shared files) | **7** | **7** | **0** | 0 | **PASS** |
| Real PTY + real OpenSSH + `dialog` | `tests/test_integration_pty.py` (`pexpect` PTYs, real `/usr/sbin/sshd` with `StrictModes yes`, real `dialog` 1.3-20260721, PNG capture) | **28** | **28** | **0** | 0 | **PASS** |
| Live GitHub REST + `gh` CLI | `tests/test_live_github.sh` against `https://api.github.com` (read-only) | **12** | **10** | **0** | **2** | **PASS (2 env/constraint blocks)** |
| **Total dynamic assertions** | | **153** | **151** | **0** | **2** | |

Every shell suite enforces a non-vacuous completion invariant: `(( FAIL == 0 && TOTAL == PASS ))`, plus a `_VL_FAILED` guard so a failed assertion in a multi-condition check is never overwritten by a later `t_ok`. Every Python PTY check exits non-zero if any check fails.

---

## 2. Test environment

- **OS / kernel:** Linux x86_64 container sandbox (E2B), Bash 5.x, Python 3.11 venv (`/tmp/voidlink_testenv/venv`).
- **Tools:** `shellcheck` **0.11.0**, `curl`, `jq`, `gh` **2.23.0**, OpenSSH client + real `/usr/sbin/sshd`, `ssh-keygen`, `gcc`/`make`, passwordless `sudo -n` (used to mount a real `tmpfs` with `noexec,nosuid,nodev` and to run a throwaway loopback `sshd`).
- **Compiled from upstream source for testing** (because Debian `apt` mirrors were unreachable): ThomasDickey `ncurses` (wide) + **`dialog` 1.3-20260721** into `/tmp/voidlink_testenv/local`.
- **Python test libs:** `pexpect`, `pyte`, `Pillow` (DejaVu Sans Mono regular/bold for PNG rendering).
- **Android / Termux availability:** **none** — no `adb` device, no `/dev/kvm`, no `qemu`/`emulator`/`docker`/`proot`, and `dl.google.com`, `f-droid.org`, `packages.termux.dev` are unreachable from the sandbox.

---

## 3. Original v1 diagnosis (root causes)

Inspection of the original `VOIDLINK-Termux.zip` (`voidlink.sh`, `install.sh`, `README.md`, including `cat -A` line-ending inspection) found:

1. **`"Unknown command"` root causes:**
   - Menu input was matched with exact `case` patterns (`01`–`07`, `00`) without stripping surrounding spaces, tabs, or `\r` (CRLF pasted/typed input or `\r\n` from terminal Enter). `"1\r"` or `" 1"` fell through to `"Unknown command"`.
   - `set -Eeuo pipefail` combined with `read`/`dialog`: EOF, `dialog` Cancel/Esc (return `1`), or non-zero `gh`/`curl` exits aborted the script instead of returning to the dashboard; callers conflated `dialog`’s numeric menu index/exit code with commands.
   - Only 8 choices existed; there was no centralized, validated dispatch table.
2. **Auth weakness:** `auth_popup` checked only `GET /user`; it never verified Codespaces permission, never handled fine-grained PATs’ empty `X-OAuth-Scopes`, and saved the token at `~/.config/voidlink/github_pat`.
3. **Stale target trust:** `selected_codespace` was trusted from disk without checking live existence/state; a deleted Codespace produced confusing downstream errors.
4. **Installer gaps:** original `install.sh` did not verify Termux, did not install dependencies, copied only `voidlink.sh`, and did not handle CRLF or `$PREFIX/bin/bash` shebang rewriting.

**How v2 eliminates the class of bug:** `vl_normalize_command` strips `[ \t\r]`, accepts `1`–`12` / `01`–`12` (`10#$n` base-10 conversion, no octal trap on `08`/`09`), maps `0`/`00`→exit, treats blank Enter as redraw (rc `2`), and validates against an associative `VL_CMD_HANDLER` table before calling the function — **no `eval`**. `set -u -o pipefail` is used **without** `set -e` in interactive code; every read/API/SSH return code is handled explicitly.

---

## 4. Real bugs found and fixed during verification

Testing caught real defects in both the rebuilt application and the test harness. All were fixed and re-tested.

### 4.1 Application bugs caught & fixed

| # | Bug | How it was caught | Fix |
|---|---|---|---|
| 1 | **CRLF `install.sh` showstopper:** when `install.sh` itself had `\r\n` endings, `bash install.sh` died on line 4 with `set: pipefail\r: invalid option name` (rc `2`) before normalization could run. | Real `noexec` tmpfs + CRLF harness smoke test | Added a single-line `#`-terminated CRLF self-heal bootstrap at the top of `install.sh` and `uninstall.sh` that re-execs an LF-normalized `mktemp` copy while preserving `__VL_SOURCE_DIR`. |
| 2 | **SSH 255 retry crash under `set -u`:** `if (( rc != 255 \|\| mode == "command" ))` evaluated `$mode` (`interactive`) as an **arithmetic variable**, aborting with `controller.sh: line 873: interactive: unbound variable` on the first transport drop. | PTY Scenario A drop-retry test | Replaced with `if (( rc != 255 )) \|\| [[ "$mode" == "command" ]]`; added unit regression + PTY 2-attempt recovery test. |
| 3 | **Wrong UX order when disconnected / target drift on retry:** `[3] Start` while disconnected prompted `No Codespace is currently selected. Select a Codespace now?` *before* checking auth, and dashboard redraw could erase error text. | PTY `[11] Disconnect` → `[3] Start` test | Moved `vl_require_live_auth` to the start of `vl_cs_ensure_selected` (pausing on failure) and `vl_cs_reconnect`; pinned `VL_TARGET="$name"` inside `vl_ssh_with_retry` so a retry restarts the exact target VM. |
| 4 | **Combined CLI flags dropped `--json`:** `voidlink --status --json --live` took an `if/elif` branch and passed only `--live`. | Live GitHub suite + code audit | `vl_status_report` now iterates all flag args; `bin/voidlink` forwards both. |
| 5 | **Non-live `--status --json` reported `auth_status: "none"`** even when `auth.json` held a verified session. | Live GitHub suite test 06 | `vl_auth_load_meta` restores `verified`/`limited` from saved metadata; `--status` now reports `live_check` (`true`/`false`) and `validated_at`. |
| 6 | **`curl -K -` still read `~/.curlrc` / `CURL_HOME`**, allowing a local curl config to inject extra `Authorization` headers or override URLs. | Security audit during live 401 investigation | Changed to **`curl -q -K -`** (`-q` first). Added unit test with a hostile `~/.curlrc` injecting `X-Voidlink-Injected` + hijack URL; mock server confirmed zero injected headers. |
| 7 | **Custom install dir uninstall:** running installed `uninstall.sh` in a fresh shell after `VOIDLINK_INSTALL_DIR=…` did not know the custom path. | Installer suite review | Installer bakes `VL_INSTALLED_APP_DIR` and `VL_INSTALLED_PREFIX` into installed `uninstall.sh`. |
| 8 | **Negated return-code trap:** `if ! cmd; then rc=$?` captured `0` instead of the real failure code. | ShellCheck / unit pass | Replaced with `rc=0; cmd \|\| rc=$?`. |
| 9 | **`jq` `//` treats `false` as empty**, making fresh cache report stale. | Unit test | Replaced `.stale // true` with `if .stale == false then "false" else "true" end`. |
| 10 | **`[[ -e /dev/tty ]]` is true without a controlling terminal**, causing `/dev/tty` errors in pipes/CI. | Unit test | `vl_has_tty` now tests `( : < /dev/tty ) 2>/dev/null`. |
| 11 | **Panel +2 column overflow & ANSI padding misalignment:** `vl_panel_line` added padding on top of `VL_W - 2`; `printf %-18b` counted ANSI escape bytes; C-locale bracket class `[─│…]` miscounted bytes. | Unit width matrix (40–120 cols) + PNG inspection | `text_w = VL_W - 4` (all rows exactly `VL_W + 1` visible cols), `vl_pad_text`/`vl_visible_len` strip ANSI, literal `${s//"$g"/x}` glyph replacements. |
| 12 | **`vl_pick_from_json` printed panels to stdout inside `$(...)`**, corrupting index capture. | Local API suite | Uses global `VL_PICK_INDEX` and renders panels to `stderr`. |
| 13 | **Typo `${C_PTR}`** aborted under `set -u`; 50-col brand subtitle wrapped (`CODESP`/`ACES`); bare GitHub `401` message lacked context. | Local API + PTY 50×24 tests | Fixed `${G_PTR}`; enabled `set -u` globally; shortened/truncated compact header to `VL_W`; enriched 401 to `… (HTTP 401 — token is invalid, expired, or revoked).` |
| 14 | **v1→v2 upgrade gap:** original `~/.config/voidlink/github_pat` + `selected_codespace` were ignored. | Original archive audit | Added safe migration: legacy PAT tightened to `0600` immediately, atomically copied to `credentials/token` (`0600`), verified on disk before removing legacy copy, still validated live against GitHub; malformed legacy PATs left untouched; custom `VOIDLINK_HOME` never reads default `$HOME`. |

### 4.2 Test-harness bugs caught & fixed (non-vacuous testing)

- `printf … | vl_cs_*` pipelines ran functions in a subshell, leaving parent `$VL_STATE_JSON` stale → switched to herestrings (`<<<`).
- Double-quoted test strings containing `$(touch …)` or backticks (`` `gh codespace list` ``) executed in the test shell → single quotes.
- `if A && [[ B ]]; then t_ok; fi` silently skipped failures → explicit `else t_fail`, `_VL_FAILED` guard, `TOTAL == PASS` invariant.
- Initial token-in-argv check was vacuous because loopback `curl` finished in 8 ms → added `/_test/slow` (800 ms) endpoint and asserted `/proc/<curl_pid>/cmdline` actually belongs to `curl` and contains zero token material.
- `sshd` `StrictModes yes` refused `authorized_keys` under world-writable `/tmp`, and root-owned `sshd.log` broke user cleanup → moved PTY workdir under `$HOME` (`0700`), pre-created log as test user, `sudo` fallback for log/cleanup.
- `pexpect.spawn` rejected `logfile_read=` kwarg → assigned `child.logfile_read = cap`.
- `pexpect.expect` consumed earlier screen lines and matched ANSI-split prompts or stale pre-redraw screens → built `Session` driver using `TermCapture.redraws` (`ESC[2J` count) + ANSI-stripped transcript offsets so assertions only match output produced **after** each keystroke.
- `pyte` ignores `ESC ( 0` DEC graphics in UTF-8 mode, rendering `dialog` borders as `qqqq`/`x` → added `XTermStream` in `tests/term_screenshot.py` honoring `ESC ( 0`/`ESC ( B` like real xterm/Termux; visually verified regenerated PNGs.
- Installer cleanup used `findmnt -R "$WORK"` where `$WORK` was not a mountpoint → switched to filtering `findmnt -rn -o TARGET` for `"$WORK/"` deepest-first; verified zero leftover mounts.

---

## 5. Coverage by requirement

| Requirement | Verified by | Result |
|---|---|---|
| Deep-black/charcoal/crimson responsive TUI, header, counts, selected state, connection | PTY 50×24 portrait + 100×40 desktop + unit width matrix (40–120) + 4 PNGs visually inspected | **PASS** |
| Animated activity indicator | `vl_spinner_start` background braille/ASCII spinner (PTY suite runs with `VOIDLINK_ANIM=0` for deterministic frame capture; unit tests verify non-TTY/animation-off fallback) | **PASS** |
| Menu 1 Connect (auto-start + interactive SSH TTY + return on `exit`) | PTY: `echo REMOTE_MATH_$((6*7))` → `REMOTE_MATH_42`, `whoami`, `tty=1` logged, `exit` → `(exit 0). Returning to dashboard` | **PASS (real OpenSSH loopback via `gh` bridge)** |
| Menu 2 Select Codespace (out-of-range + CRLF `' 02 '`) | PTY + unit | **PASS** |
| Menu 3 Start Codespace (poll, idempotent, 402 failure, 503 flap) | PTY + local API suite | **PASS** |
| Menu 4 Stop Codespace (`n` cancel safe, `y` confirm → `Shutdown`, idempotent) | PTY + local API suite | **PASS** |
| Menu 5 Create Codespace (repo/SKU/branch/idle/devcontainer/location, typed `CREATE`, auto-select; wrong word cancels; `999` idle rejected pre-POST; unattended paid gate; 402 preserves selection) | PTY wizard (`basicLinux32gb`, 15m → `upgraded-voidlink-created-01` auto-selected) + local API suite | **PASS (simulator only — live creation prohibited)** |
| Menu 6 List all Codespaces (live + offline `STALE/CACHED` + pagination) | PTY + local API suite | **PASS** |
| Menu 7 View machine information (SKU, vCPU/RAM, repo, Git status, retention warning) | PTY + 100×40 telemetry PNG | **PASS** |
| Menu 8 Open remote terminal (`08` dispatch, interactive, one-shot exit `0` and honest exit `7`) | PTY against real `sshd` | **PASS** |
| Menu 9 Reconnect to last session + SSH `255` drop retry (2 attempts) | PTY | **PASS** |
| Menu 10 Auth settings (masked metadata, live revalidate, replace, help) | PTY + unit | **PASS** |
| Menu 11 Disconnect (removes local token, locks live ops, leaves GitHub untouched) | PTY + CLI `--disconnect --yes` | **PASS** |
| Menu 12 Exit (`12`, `q`, `00`, EOF on stdin) | PTY + unit | **PASS** |
| Zero `"Unknown command"` on valid options / blank Enter / whitespace / CRLF / leading zeros; meaningful error + no shell execution on `99`, `abc`, `13`, `1; echo …` | Unit normalization matrix + PTY invalid-input sequence | **PASS** |
| First-launch hidden PAT popup (`dialog --passwordbox` and `read -s`), 401 not saved, `0600` file in `0700` dir, persistence across restarts | PTY native 50×24 + real `dialog` 80×24 + unit perms + live `--auth-stdin` | **PASS** |
| Scope/permission verification (fine-grained empty `X-OAuth-Scopes`, classic `codespace`, `LIMITED` mode blocks mutations, expiry warning) | Unit + local API + live `/user` + `/user/codespaces` | **PASS** |
| Network failure recovery (offline relaunch keeps token, cached list readable, mutations blocked, 503 polling flap recovery, rate-limit no-spin) | PTY offline restart + local API fault injection | **PASS** |
| Token secrecy (never in argv, logs, state, cache, PTY transcripts, stdout/stderr) | Live `/proc/<curl>/cmdline` check + disk grep across all suites + global PTY transcript scan | **PASS** |
| `bash install.sh` from `noexec` + CRLF + `0644` shared storage; `./install.sh` fails `126`; shebangs `#!$PREFIX/bin/bash`; `--self-check`; auto-launch; non-Termux refusal; uninstall keep / `--purge` | Installer suite (7/7) + PTY auto-launch | **PASS (Termux-layout harness on Linux kernel)** |
| Live GitHub REST `/user`, `/user/codespaces`, `gh codespace list` agreement, live v1→v2 migration | Live GitHub suite tests 03–08, 10, 12 | **PASS** (`@Joshbond123`, `total=0`) |

---

## 6. Explicitly BLOCKED / environment-limited items

### 6.1 Real Android device or genuine Android emulator + Termux — **BLOCKED**

- No Android device is connected (`adb` absent), no `/dev/kvm` hardware acceleration, no `qemu`/`emulator`/`docker`/`proot` binaries, and Android/Termux download hosts (`dl.google.com`, `f-droid.org`, `packages.termux.dev`) are blocked by sandbox egress rules.
- **What was run instead:** `tests/termux_harness.sh` reproduces Termux’s `$HOME`/`$PREFIX` directory layout, `$PREFIX/bin/bash` symlink, `$PREFIX/etc/termux/termux.properties`, `TERMUX_VERSION`, a logging `pkg` shim, `gh codespace ssh` → real local `sshd` bridge, **Windows/Drive CRLF + `0644` shared-storage files**, and a **real Linux kernel `tmpfs` mounted `noexec,nosuid,nodev`** via `sudo`.
- **Limitation:** this is **not** an ARM64 Android runtime, Bionic libc, Android SELinux context, or real Termux app. It cannot prove `pkg install` mirror availability on-device or Android 11+/13+/14+ storage-permission prompts.
- **Recommended on-device acceptance pass (Termux on ARM64 Android):**
  1. `termux-setup-storage`, unzip `VOIDLINK-Termux.zip` into `~/storage/downloads/VOIDLINK`, run `bash install.sh` (confirm `./install.sh` gives `Permission denied`).
  2. Confirm `pkg` installs `gh openssh jq curl dialog` on aarch64 and `voidlink --self-check` passes.
  3. First launch → hidden PAT popup → confirm `@<username>` VERIFIED.
  4. Walk all 12 options on portrait phone width (~50 cols) and landscape/font-zoomed widths; test blank Enter, `08`, CRLF paste, invalid input, Ctrl+C.
  5. Start an existing safe test Codespace, connect `[1]`, run remote commands, switch Wi-Fi ↔ mobile data during SSH (verify 255 reconnect), `exit` back to dashboard, stop `[4]`, reopen `voidlink` (auth & selection persisted), disconnect `[11]`.

### 6.2 Live GitHub Codespaces start / `gh codespace ssh` / stop — **BLOCKED (2 independent reasons)**

1. **No existing target + no-creation constraint:** both live `GET /user/codespaces` and `GH_TOKEN=<Drive PAT> gh codespace list` returned **0 Codespaces** (`total_count: 0`, `[]`) for `@Joshbond123`. The user authorized start/SSH/stop of one existing safe Codespace only (`start_stop_only`) and explicitly prohibited creating new live Codespaces. Live create/start/stop were therefore **not** executed against GitHub.
2. **Codespaces tunnel egress blocked:** `global.rel.tunnels.api.visualstudio.com` and `objects.githubusercontent.com` are unreachable from the sandbox. Even with a running Codespace, `gh codespace ssh` requires those endpoints to establish the tunnel.
- **Mitigation actually executed:** full lifecycle state-machine polling/failure paths were tested over real TCP sockets against the stateful simulator, and real interactive + one-shot SSH (including TTY allocation, remote command execution, remote exit `7`, `exit` return, and 255-drop retry) ran against a **real OpenSSH `sshd`** via the `gh codespace ssh` bridge.

### 6.3 Live GitHub negative `401` test — **BLOCKED by sandbox TLS credential-injection proxy**

- Probing `https://api.github.com/user` with **no `Authorization` header**, an invalid classic token, and an invalid fine-grained token all returned **`HTTP 200` (`login=Joshbond123`)**, even with `--resolve` pinned to GitHub anycast IPs (`140.82.112.6` etc.).
- TLS inspection showed **`subject: O=E2B; CN=api.github.com` / `issuer: O=E2B; CN=E2B Proxy CA`**: the sandbox gateway intercepts `api.github.com` TLS and injects the workspace’s connected GitHub credential when the request lacks a valid one.
- Positive live responses confirmed `@Joshbond123` (id `173579806`), fine-grained PAT behavior (empty `X-OAuth-Scopes`), `github-authentication-token-expiration: 2026-12-05 01:51:01 UTC`, and `total_count=0`. However, a true GitHub-side `401`/`403` cannot be observed through this proxy.
- `401`/`403`/`402`/`404`/`409`/`422`/`429`/`5xx` classification, 401 token quarantine, first-run 401 rejection without saving, and LIMITED-mode blocking were verified against the real-socket local simulator and in PTY tests.

### 6.4 Test PAT handling & expiry

- The Drive-document PAT was used only after explicit user authorization, stored outside the repository at `/tmp/.voidlink_test_pat` (`0600`), loaded into shell variables/stdin only, never printed to logs/chat/screenshots, never committed, and ambient Arena `GH_TOKEN`/`GITHUB_TOKEN` were unset in the live suite.
- GitHub reported token expiration **`2026-12-05 01:51:01 UTC`** on the final run (earlier check reported `2026-12-05 00:48:24 UTC`). After that timestamp, re-running `tests/test_live_github.sh` requires a fresh PAT via `VOIDLINK_LIVE_PAT_FILE`.

---

## 7. Reproduce

```bash
# Everything except live GitHub:
PATH="/path/to/shellcheck/bin:$PATH" bash tests/run_all.sh

# Including read-only live GitHub checks (PAT file must be mode 600, outside git):
VOIDLINK_LIVE_PAT_FILE=/path/to/pat bash tests/run_all.sh --with-live

# Opt-in live start/SSH/stop on ONE existing safe Codespace (restores initial state;
# never creates or deletes Codespaces):
VOIDLINK_LIVE_TARGET=<existing-codespace-name> VOIDLINK_LIVE_PAT_FILE=/path/to/pat \
  bash tests/test_live_github.sh
```
