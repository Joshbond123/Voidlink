#!/usr/bin/env python3
"""Minimal GitHub API double for VOIDLINK persistence tests (stdlib only).

Implements only the endpoints lib/github.sh uses, keeps everything in memory and
records every request so tests can assert on payloads. Requires a bearer token
matching the value passed with --token.
"""
import json
import os
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

TOKEN = ""
STATE = {
    "repos": {},
    "releases": {},   # repo -> [ {id, tag_name, created_at, assets:[{id,size}]} ]
    "assets": {},     # asset_id -> bytes
    "requests": [],
    "next_id": 100,
}
LOCK = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _send(self, code, payload=None, raw=None, ctype="application/json"):
        body = raw if raw is not None else (json.dumps(payload).encode() if payload is not None else b"")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body:
            self.wfile.write(body)

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def _auth_ok(self):
        if not TOKEN:
            return True
        return (self.headers.get("Authorization") or "") == "Bearer " + TOKEN

    def _record(self, method, path, body=b""):
        with LOCK:
            STATE["requests"].append({"method": method, "path": path, "body": body.decode("utf-8", "replace")})

    def do_GET(self):
        self._route("GET")

    def do_POST(self):
        self._route("POST")

    def do_DELETE(self):
        self._route("DELETE")

    def _route(self, method):
        parsed = urlparse(self.path)
        path = parsed.path
        body = self._body()
        if path != "/_state":
            self._record(method, self.path, body)
        if not self._auth_ok():
            return self._send(401, {"message": "Bad credentials"})

        if path == "/_state":
            with LOCK:
                return self._send(200, {
                    "repos": list(STATE["repos"]),
                    "releases": {k: [{kk: vv for kk, vv in r.items() if kk != "assets"} | {"assets": len(r["assets"])}
                                     for r in v] for k, v in STATE["releases"].items()},
                    "requests": STATE["requests"],
                })

        if path == "/user" and method == "GET":
            return self._send(200, {"login": "mockuser", "id": 1})

        parts = [p for p in path.split("/") if p]
        # /repos/{owner}/{repo}
        if len(parts) == 3 and parts[0] == "repos":
            repo = f"{parts[1]}/{parts[2]}"
            with LOCK:
                exists = repo in STATE["repos"]
            if not exists:
                return self._send(404, {"message": "Not Found"})
            return self._send(200, {"full_name": repo, "private": True})

        # /user/repos
        if path == "/user/repos" and method == "POST":
            data = json.loads(body or b"{}")
            name = data.get("name") or "unnamed"
            repo = f"mockuser/{name}"
            with LOCK:
                STATE["repos"][repo] = {"private": bool(data.get("private")), "payload": data}
                STATE["releases"].setdefault(repo, [])
            return self._send(201, {"full_name": repo, "private": bool(data.get("private"))})

        # /repos/{o}/{r}/releases
        if len(parts) == 4 and parts[0] == "repos" and parts[3] == "releases":
            repo = f"{parts[1]}/{parts[2]}"
            with LOCK:
                if repo not in STATE["repos"]:
                    return self._send(404, {"message": "Not Found"})
                if method == "POST":
                    data = json.loads(body or b"{}")
                    STATE["next_id"] += 1
                    rel = {"id": STATE["next_id"], "tag_name": data.get("tag_name", ""),
                           "created_at": "2026-01-01T00:00:%02dZ" % len(STATE["releases"][repo]),
                           "assets": []}
                    STATE["releases"][repo].insert(0, rel)
                    host = self.headers.get("Host") or "127.0.0.1"
                    return self._send(201, {
                        "id": rel["id"], "tag_name": rel["tag_name"],
                        "upload_url": f"http://{host}/repos/{repo}/releases/{rel['id']}/assets{{?name,label}}",
                    })
                return self._send(200, [{"id": r["id"], "tag_name": r["tag_name"],
                                         "created_at": r["created_at"],
                                         "assets": [{"id": a["id"], "size": a["size"]} for a in r["assets"]]}
                                        for r in STATE["releases"][repo]])

        # /repos/{o}/{r}/releases/{id}/assets?name=x
        if len(parts) == 6 and parts[3] == "releases" and parts[5] == "assets" and method == "POST":
            repo = f"{parts[1]}/{parts[2]}"
            rel_id = int(parts[4])
            with LOCK:
                rel = next((r for r in STATE["releases"].get(repo, []) if r["id"] == rel_id), None)
                if rel is None:
                    return self._send(404, {"message": "Not Found"})
                STATE["next_id"] += 1
                asset = {"id": STATE["next_id"], "size": len(body)}
                STATE["assets"][asset["id"]] = body
                rel["assets"].append(asset)
            return self._send(201, {"id": asset["id"], "size": asset["size"]})

        # /repos/{o}/{r}/releases/assets/{id}
        if len(parts) == 6 and parts[3] == "releases" and parts[4] == "assets" and method == "GET":
            aid = int(parts[5])
            with LOCK:
                raw = STATE["assets"].get(aid)
            if raw is None:
                return self._send(404, {"message": "Not Found"})
            return self._send(200, raw=raw, ctype="application/octet-stream")

        # /repos/{o}/{r}/releases/{id}
        if len(parts) == 5 and parts[3] == "releases" and method == "DELETE":
            repo = f"{parts[1]}/{parts[2]}"
            rel_id = int(parts[4])
            with LOCK:
                before = len(STATE["releases"].get(repo, []))
                STATE["releases"][repo] = [r for r in STATE["releases"].get(repo, []) if r["id"] != rel_id]
                removed = before - len(STATE["releases"][repo])
            if not removed:
                return self._send(404, {"message": "Not Found"})
            return self._send(204)

        return self._send(404, {"message": "Not Found"})


def main():
    global TOKEN
    port = 0
    TOKEN = os.environ.get("MOCK_GH_TOKEN", "")
    if len(sys.argv) > 1:
        port = int(sys.argv[1])
    srv = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    print(srv.server_address[1], flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
