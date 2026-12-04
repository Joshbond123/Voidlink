#!/usr/bin/env python3
"""Local stateful GitHub REST protocol simulator for VOIDLINK automated tests.

IMPORTANT: This server runs only on 127.0.0.1 for local protocol/unit tests.
It is NOT proof of live GitHub integration; live checks are in test_live_github.sh.
"""
from __future__ import annotations

import argparse
import base64
import copy
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

VALID_PAT = "github_pat_TESTLOCALVALID0000000000000000000000000000000000000000000000000000000000"
LIMITED_PAT = "github_pat_TESTLOCALLIMITED000000000000000000000000000000000000000000000000000000000"
REVOKED_PAT = "github_pat_TESTLOCALREVOKED000000000000000000000000000000000000000000000000000000000"
CLASSIC_PAT = "ghp_TESTLOCALCLASSIC0000000000000000000000000000"

LOCK = threading.Lock()


def initial_state() -> dict:
    return {
        "user": {"login": "termux-tester", "id": 424242, "name": "Termux Tester", "type": "User"},
        "codespaces": {
            "psychic-space-barnacle-01": {
                "name": "psychic-space-barnacle-01",
                "display_name": "psychic space barnacle",
                "state": "Shutdown",
                "repository": {"id": 101, "full_name": "termux-tester/alpha-ops", "private": False},
                "git_status": {
                    "ref": "main", "ahead": 0, "behind": 0,
                    "has_uncommitted_changes": False, "has_unpushed_changes": False,
                },
                "machine": {
                    "name": "basicLinux32gb", "display_name": "2 cores, 8 GB RAM, 32 GB storage",
                    "cpus": 2, "memory_in_bytes": 8589934592, "storage_in_bytes": 34359738368,
                    "prebuild_availability": None,
                },
                "idle_timeout_minutes": 15,
                "retention_period_minutes": 43200,
                "created_at": "2026-12-01T10:00:00Z",
                "updated_at": "2026-12-03T10:00:00Z",
                "last_used_at": "2026-12-03T12:00:00Z",
                "location": "WestUs2",
                "web_url": "https://github.com/codespaces/psychic-space-barnacle-01",
                "owner": {"login": "termux-tester"},
                "billable_owner": {"login": "termux-tester"},
                "prebuild": None,
                "devcontainer_path": None,
                "retention_expires_at": "2027-01-02T10:00:00Z",
                "pending_operation": None,
                "_transitions_left": 0,
                "_target_state": None,
                "_tunnel_delay": 0,
            },
            "fuzzy-cod-omega-02": {
                "name": "fuzzy-cod-omega-02",
                "display_name": "fuzzy cod omega",
                "state": "Available",
                "repository": {"id": 102, "full_name": "termux-tester/beta-lab-with-long-name", "private": True},
                "git_status": {
                    "ref": "dev", "ahead": 1, "behind": 0,
                    "has_uncommitted_changes": True, "has_unpushed_changes": True,
                },
                "machine": {
                    "name": "standardLinux32gb", "display_name": "4 cores, 16 GB RAM, 32 GB storage",
                    "cpus": 4, "memory_in_bytes": 17179869184, "storage_in_bytes": 34359738368,
                    "prebuild_availability": "ready",
                },
                "idle_timeout_minutes": 30,
                "retention_period_minutes": 43200,
                "created_at": "2026-11-20T08:00:00Z",
                "updated_at": "2026-12-04T08:00:00Z",
                "last_used_at": "2026-12-04T09:00:00Z",
                "location": "EuropeWest",
                "web_url": "https://github.com/codespaces/fuzzy-cod-omega-02",
                "owner": {"login": "termux-tester"},
                "billable_owner": {"login": "termux-tester"},
                "prebuild": "ready",
                "devcontainer_path": ".devcontainer/devcontainer.json",
                "retention_expires_at": None,
                "pending_operation": None,
                "_transitions_left": 0,
                "_target_state": None,
                "_tunnel_delay": 1,
            },
        },
        "repos": [
            {
                "id": 101, "full_name": "termux-tester/alpha-ops", "name": "alpha-ops",
                "private": False, "default_branch": "main", "language": "Shell",
                "pushed_at": "2026-12-03T10:00:00Z",
            },
            {
                "id": 102, "full_name": "termux-tester/beta-lab-with-long-name", "name": "beta-lab-with-long-name",
                "private": True, "default_branch": "dev", "language": "Python",
                "pushed_at": "2026-12-04T08:00:00Z",
            },
        ],
        "machines": [
            {
                "name": "standardLinux32gb", "display_name": "4 cores, 16 GB RAM, 32 GB storage",
                "cpus": 4, "memory_in_bytes": 17179869184, "storage_in_bytes": 34359738368,
            },
            {
                "name": "basicLinux32gb", "display_name": "2 cores, 8 GB RAM, 32 GB storage",
                "cpus": 2, "memory_in_bytes": 8589934592, "storage_in_bytes": 34359738368,
            },
        ],
        "repo_files": {
            "termux-tester/alpha-ops": {
                ".devcontainer/devcontainer.json": {
                    "content": '{\n  "name": "Alpine broken",\n  "image": "alpine:3.19"\n}\n',
                    "sha": "sha-alpha-dc-1",
                },
            },
            "termux-tester/beta-lab-with-long-name": {
                ".devcontainer/devcontainer.json": {
                    "content": '{\n  "image": "mcr.microsoft.com/devcontainers/base:ubuntu",\n  "features": {"ghcr.io/devcontainers/features/sshd:1": {}}\n}\n',
                    "sha": "sha-beta-dc-1",
                },
            },
        },
        "config": {
            "tunnel_delay_polls": 1,
            "hide_connection": False,
            "contents_write_http": 200,
            "user_http": 200,
            "codespaces_list_http": 200,
            "rate_limited": False,
            "start_http": 200,
            "stop_http": 200,
            "create_http": 201,
            "poll_flaps_remaining": 0,
            "next_link_host": None,
            "token_expiry": None,
        },
        "requests": [],
        "create_counter": 0,
        "last_create_payload": None,
    }


STATE = initial_state()


DUMMY_TUNNEL = {
    "connectAccessToken": "SIMULATED_ONLY_NEVER_REAL_CONNECT_TOKEN",
    "managePortsAccessToken": "SIMULATED_ONLY_NEVER_REAL_MANAGE_TOKEN",
    "serviceUri": "https://euw.rel.tunnels.api.visualstudio.com/",
    "tunnelId": "sim-tunnel-0001",
    "clusterId": "euw",
    "domain": "euw.devtunnels.ms",
}


def public_codespace(cs: dict, include_connection: bool = False) -> dict:
    out = {k: copy.deepcopy(v) for k, v in cs.items() if not k.startswith("_")}
    if cs.get("_transitions_left", 0) > 0:
        out["pending_operation"] = cs.get("state", "").lower()
    else:
        out["pending_operation"] = None
    if out.get("state") == "Shutdown" and not out.get("retention_expires_at"):
        out["retention_expires_at"] = "2027-01-03T10:00:00Z"
    if include_connection and not STATE["config"].get("hide_connection", False):
        if out.get("state") == "Available" and cs.get("_tunnel_delay", 0) <= 0:
            out["connection"] = {"tunnelProperties": copy.deepcopy(DUMMY_TUNNEL)}
        else:
            out["connection"] = {"tunnelProperties": {}}
    return out


class Handler(BaseHTTPRequestHandler):
    server_version = "VOIDLINKLocalSim/1.0"

    def log_message(self, fmt, *args):  # silence stderr noise; requests recorded in STATE
        return

    def _record(self, method: str, path: str):
        auth = self.headers.get("Authorization", "")
        STATE["requests"].append({
            "method": method,
            "path": path,
            "has_auth": bool(auth.startswith("Bearer ")),
            "user_agent": self.headers.get("User-Agent", ""),
            "api_version": self.headers.get("X-GitHub-Api-Version", ""),
            "injected": self.headers.get("X-Voidlink-Injected", ""),
        })

    def _send(self, code: int, obj, extra_headers: dict | None = None):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-RateLimit-Limit", "5000")
        self.send_header("X-RateLimit-Remaining", "0" if STATE["config"]["rate_limited"] else "4999")
        self.send_header("X-RateLimit-Reset", "1796500000")
        if extra_headers:
            for k, v in extra_headers.items():
                if v is not None:
                    self.send_header(k, str(v))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _token(self) -> str:
        h = self.headers.get("Authorization", "")
        if h.startswith("Bearer "):
            return h[7:].strip()
        if h.startswith("token "):
            return h[6:].strip()
        return ""

    def _read_body(self) -> dict:
        n = int(self.headers.get("Content-Length", "0") or "0")
        if n <= 0:
            return {}
        raw = self.rfile.read(n)
        try:
            return json.loads(raw.decode("utf-8"))
        except Exception:
            return {"_unparseable": raw.decode("utf-8", "replace")}

    def do_GET(self):  # noqa: N802
        with LOCK:
            self._record("GET", self.path)
            self._handle_get()

    def do_POST(self):  # noqa: N802
        body = self._read_body()
        with LOCK:
            self._record("POST", self.path)
            self._handle_post(body)

    def _handle_get(self):
        parsed = urlparse(self.path)
        path = parsed.path
        qs = parse_qs(parsed.query)
        cfg = STATE["config"]

        # Test control plane (no auth required, localhost only)
        if path == "/_test/state":
            snap = copy.deepcopy(STATE)
            return self._send(200, snap)
        if path == "/_test/requests":
            return self._send(200, STATE["requests"])
        if path == "/_test/slow":
            import time
            time.sleep(0.8)
            return self._send(200, {"ok": True})

        token = self._token()
        if token not in (VALID_PAT, LIMITED_PAT, CLASSIC_PAT):
            return self._send(401, {"message": "Bad credentials", "documentation_url": "https://docs.github.com/rest"})

        if cfg["rate_limited"]:
            return self._send(403, {"message": "API rate limit exceeded for user ID 424242."})

        if path == "/user":
            if cfg["user_http"] != 200:
                return self._send(cfg["user_http"], {"message": "Simulated /user failure"})
            hdrs = {}
            if token == CLASSIC_PAT:
                hdrs["X-OAuth-Scopes"] = "repo, codespace" if token != LIMITED_PAT else "repo"
                hdrs["X-Accepted-OAuth-Scopes"] = ""
            else:
                hdrs["X-OAuth-Scopes"] = ""
                hdrs["GitHub-Authentication-Token-Expiration"] = cfg["token_expiry"]
            return self._send(200, STATE["user"], hdrs)

        if path == "/user/codespaces":
            if token == LIMITED_PAT or cfg["codespaces_list_http"] == 403:
                return self._send(403, {"message": "Resource not accessible by personal access token"}, {"X-Accepted-OAuth-Scopes": "codespace"})
            if cfg["codespaces_list_http"] != 200:
                return self._send(cfg["codespaces_list_http"], {"message": "Simulated list failure"})
            per_page = int(qs.get("per_page", ["30"])[0])
            page = int(qs.get("page", ["1"])[0])
            items = [public_codespace(c) for c in STATE["codespaces"].values()]
            total = len(items)
            start = (page - 1) * per_page
            chunk = items[start:start + per_page]
            hdrs = {"X-Accepted-OAuth-Scopes": "codespace"}
            if cfg["next_link_host"]:
                hdrs["Link"] = f'<{cfg["next_link_host"]}/user/codespaces?per_page=1&page=2>; rel="next"'
            elif start + per_page < total:
                base = f"http://{self.headers.get('Host')}"
                hdrs["Link"] = f'<{base}/user/codespaces?per_page={per_page}&page={page + 1}>; rel="next"'
            return self._send(200, {"total_count": total, "codespaces": chunk}, hdrs)

        m = re.fullmatch(r"/user/codespaces/([^/]+)", path)
        if m:
            if token == LIMITED_PAT:
                return self._send(403, {"message": "Resource not accessible by personal access token"})
            if cfg["poll_flaps_remaining"] > 0:
                cfg["poll_flaps_remaining"] -= 1
                return self._send(503, {"message": "Simulated transient upstream error"})
            name = m.group(1)
            cs = STATE["codespaces"].get(name)
            if not cs:
                return self._send(404, {"message": "Not Found"})
            if cs["_transitions_left"] > 0:
                cs["_transitions_left"] -= 1
                if cs["_transitions_left"] == 0 and cs["_target_state"]:
                    cs["state"] = cs["_target_state"]
                    cs["_target_state"] = None
                    if cs["state"] == "Available":
                        cs["_tunnel_delay"] = int(cfg.get("tunnel_delay_polls", 1)) + 1
            if cs["state"] == "Available" and cs.get("_tunnel_delay", 0) > 0:
                cs["_tunnel_delay"] -= 1
            include_conn = qs.get("internal", ["false"])[0] == "true"
            return self._send(200, public_codespace(cs, include_connection=include_conn))

        if path == "/user/repos":
            return self._send(200, STATE["repos"])

        m = re.fullmatch(r"/repos/([^/]+)/([^/]+)/codespaces/machines", path)
        if m:
            full = f"{m.group(1)}/{m.group(2)}"
            if not any(r["full_name"] == full for r in STATE["repos"]):
                return self._send(404, {"message": "Not Found"})
            return self._send(200, {"total_count": len(STATE["machines"]), "machines": STATE["machines"]})

        from urllib.parse import unquote
        m = re.fullmatch(r"/repos/([^/]+)/([^/]+)/contents/(.+)", path)
        if m:
            full = f"{m.group(1)}/{m.group(2)}"
            fpath = unquote(m.group(3))
            entry = STATE.get("repo_files", {}).get(full, {}).get(fpath)
            if not entry:
                return self._send(404, {"message": "Not Found"})
            b64 = base64.b64encode(entry["content"].encode("utf-8")).decode("ascii")
            return self._send(200, {
                "name": fpath.rsplit("/", 1)[-1], "path": fpath, "sha": entry["sha"],
                "type": "file", "encoding": "base64", "content": b64,
            })

        m = re.fullmatch(r"/repos/([^/]+)/([^/]+)/branches/(.+)", path)
        if m:
            full = f"{m.group(1)}/{m.group(2)}"
            repo = next((r for r in STATE["repos"] if r["full_name"] == full), None)
            bname = unquote(m.group(3))
            if not repo or bname not in (repo["default_branch"], "main", "dev"):
                return self._send(404, {"message": "Branch not found"})
            return self._send(200, {"name": bname, "commit": {"sha": f"commit-{bname}-1"}})

        m = re.fullmatch(r"/repos/([^/]+)/([^/]+)", path)
        if m:
            full = f"{m.group(1)}/{m.group(2)}"
            for r in STATE["repos"]:
                if r["full_name"] == full:
                    out = copy.deepcopy(r)
                    out["owner"] = {"login": m.group(1)}
                    out["permissions"] = {"admin": True, "push": True, "pull": True}
                    return self._send(200, out)
            return self._send(404, {"message": "Not Found"})

        return self._send(404, {"message": "Not Found"})

    def _handle_post(self, body: dict):
        path = urlparse(self.path).path
        cfg = STATE["config"]

        if path == "/_test/reset":
            keep = body.get("keep_empty", False)
            fresh = initial_state()
            STATE.clear()
            STATE.update(fresh)
            if keep:
                STATE["codespaces"] = {}
            return self._send(200, {"ok": True})
        if path == "/_test/configure":
            cfg.update(body.get("config", {}))
            if "delete_codespace" in body:
                STATE["codespaces"].pop(body["delete_codespace"], None)
            if "set_state" in body:
                for k, v in body["set_state"].items():
                    if k in STATE["codespaces"]:
                        STATE["codespaces"][k]["state"] = v
            return self._send(200, {"ok": True, "config": cfg})

        token = self._token()
        if token not in (VALID_PAT, CLASSIC_PAT):
            if token == LIMITED_PAT:
                return self._send(403, {"message": "Resource not accessible by personal access token"})
            return self._send(401, {"message": "Bad credentials"})

        if path == "/user/codespaces":
            code = cfg["create_http"]
            if code not in (200, 201, 202):
                msg = "Payment Required: spending limit reached" if code == 402 else "Validation Failed"
                return self._send(code, {"message": msg})
            repo_id = body.get("repository_id")
            repo = next((r for r in STATE["repos"] if r["id"] == repo_id), None)
            if not repo:
                return self._send(422, {"message": "Validation Failed", "errors": [{"field": "repository_id", "code": "invalid"}]})
            idle = body.get("idle_timeout_minutes", 30)
            if not isinstance(idle, int) or idle < 5 or idle > 240:
                return self._send(422, {"message": "Validation Failed", "errors": [{"field": "idle_timeout_minutes", "code": "invalid"}]})
            machine_name = body.get("machine", "basicLinux32gb")
            machine = next((m for m in STATE["machines"] if m["name"] == machine_name), None)
            if not machine:
                return self._send(422, {"message": "Validation Failed", "errors": [{"field": "machine", "message": "Invalid machine SKU"}]})
            STATE["create_counter"] += 1
            name = f"upgraded-voidlink-created-{STATE['create_counter']:02d}"
            STATE["last_create_payload"] = copy.deepcopy(body)
            cs = {
                "name": name,
                "display_name": f"upgraded voidlink {STATE['create_counter']}",
                "state": "Queued",
                "repository": {"id": repo["id"], "full_name": repo["full_name"], "private": repo["private"]},
                "git_status": {"ref": body.get("ref", repo["default_branch"]), "ahead": 0, "behind": 0,
                               "has_uncommitted_changes": False, "has_unpushed_changes": False},
                "machine": copy.deepcopy(machine),
                "idle_timeout_minutes": idle,
                "retention_period_minutes": 43200,
                "created_at": "2026-12-04T17:00:00Z",
                "updated_at": "2026-12-04T17:00:00Z",
                "last_used_at": "2026-12-04T17:00:00Z",
                "location": body.get("location") or "WestUs2",
                "web_url": f"https://github.com/codespaces/{name}",
                "owner": {"login": "termux-tester"},
                "billable_owner": {"login": "termux-tester"},
                "prebuild": None,
                "devcontainer_path": body.get("devcontainer_path"),
                "retention_expires_at": None,
                "pending_operation": "queued",
                "_transitions_left": 2,
                "_target_state": "Available",
                "_tunnel_delay": int(cfg.get("tunnel_delay_polls", 1)),
            }
            STATE["codespaces"][name] = cs
            return self._send(201, public_codespace(cs))

        m = re.fullmatch(r"/user/codespaces/([^/]+)/(start|stop)", path)
        if m:
            name, action = m.group(1), m.group(2)
            cs = STATE["codespaces"].get(name)
            if not cs:
                return self._send(404, {"message": "Not Found"})
            code = cfg[f"{action}_http"]
            if code != 200:
                msg = "Payment required: Codespaces quota exceeded" if code == 402 else f"Simulated {action} error"
                return self._send(code, {"message": msg})
            if action == "start":
                if cs["state"] != "Available":
                    cs["state"] = "Starting"
                    cs["_transitions_left"] = 2
                    cs["_target_state"] = "Available"
            else:
                if cs["state"] != "Shutdown":
                    cs["state"] = "Stopping"
                    cs["_transitions_left"] = 1
                    cs["_target_state"] = "Shutdown"
            return self._send(200, public_codespace(cs))

        return self._send(404, {"message": "Not Found"})


    def do_PUT(self):  # noqa: N802
        import base64 as _b64
        from urllib.parse import unquote
        body = self._read_body()
        with LOCK:
            self._record("PUT", self.path)
            token = self._token()
            if token not in (VALID_PAT, CLASSIC_PAT):
                return self._send(401 if token != LIMITED_PAT else 403, {"message": "Unauthorized"})
            if STATE["config"].get("contents_write_http", 200) != 200:
                return self._send(STATE["config"]["contents_write_http"], {"message": "Simulated contents write denial"})
            path = urlparse(self.path).path
            m = re.fullmatch(r"/repos/([^/]+)/([^/]+)/contents/(.+)", path)
            if not m:
                return self._send(404, {"message": "Not Found"})
            full = f"{m.group(1)}/{m.group(2)}"
            fpath = unquote(m.group(3))
            files = STATE.setdefault("repo_files", {}).setdefault(full, {})
            existing = files.get(fpath)
            if existing and body.get("sha") != existing["sha"]:
                return self._send(409, {"message": "sha does not match"})
            try:
                content = _b64.b64decode(body.get("content", "")).decode("utf-8")
            except Exception:
                return self._send(422, {"message": "Invalid base64 content"})
            new_sha = f"sha-{len(files)}-{abs(hash(content)) % 100000}"
            files[fpath] = {"content": content, "sha": new_sha}
            return self._send(200 if existing else 201, {
                "content": {"path": fpath, "sha": new_sha},
                "commit": {"sha": f"commit-{new_sha}", "message": body.get("message", "")},
            })


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--port-file", required=True)
    args = ap.parse_args()
    srv = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    with open(args.port_file, "w", encoding="utf-8") as f:
        f.write(str(srv.server_address[1]))
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()


if __name__ == "__main__":
    main()
