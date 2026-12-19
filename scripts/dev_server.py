#!/usr/bin/env python3
"""Local development server: serves the static site and emulates the small part of the Supabase API the app uses
(GoTrue password sign-in / refresh / user / logout / recover, and PostgREST /rest/v1/rpc/<fn>), against a real
local Postgres that has the migrations applied. Each RPC runs exactly as PostgREST runs it: in a transaction, as role
`authenticated` (or `anon` without a token), with request.jwt.claims set, so row-level security and every function's
own checks are the real ones. Python standard library + psql only.

FOR LOCAL TESTING ONLY. Tokens are random strings kept in memory, not signed JWTs.

Usage: python3 -I scripts/dev_server.py --web web --port 8787 --psql "-h 127.0.0.1 -p 54329 -U postgres -d portfolio_test"
"""
import argparse
import json
import mimetypes
import re
import secrets
import shlex
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse, parse_qs

ARGS = None
SESSIONS = {}      # access_token -> (user_id, email, expires_at)
REFRESH = {}       # refresh_token -> user_id
LOCK = threading.Lock()
FN_RE = re.compile(r"^[a-z_][a-z0-9_]{0,62}$")
STATUS_RE = re.compile(r"ERROR:\s+([0-9A-Z]{5}):\s+(.*)")


def psql(sql):
    cmd = ["psql", "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=verbose"] + shlex.split(ARGS.psql)
    p = subprocess.run(cmd, input=sql, capture_output=True, text=True, timeout=30)
    return p.returncode, p.stdout, p.stderr


def dollar(s):
    tag = "q" + secrets.token_hex(6)
    return f"${tag}${s}${tag}$"


def user_by_password(email, password):
    rc, out, err = psql(
        "select id, email from auth.users where lower(email) = lower(" + dollar(email) + ") "
        "and encrypted_password = extensions.crypt(" + dollar(password) + ", encrypted_password);")
    line = out.strip()
    if rc != 0 or not line:
        return None
    uid, em = line.split("|", 1)
    return uid, em


def issue(uid, email):
    at, rt = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
    with LOCK:
        SESSIONS[at] = (uid, email, time.time() + 3600)
        REFRESH[rt] = (uid, email)
    return {"access_token": at, "token_type": "bearer", "expires_in": 3600, "expires_at": int(time.time()) + 3600,
            "refresh_token": rt, "user": {"id": uid, "email": email, "aud": "authenticated", "role": "authenticated"}}


class Handler(BaseHTTPRequestHandler):
    server_version = "portfolio-dev"

    def log_message(self, fmt, *a):
        if ARGS.verbose:
            sys.stderr.write("%s %s\n" % (self.command, self.path))

    def send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        return json.loads(raw or b"{}")

    def session(self):
        auth = self.headers.get("Authorization", "")
        if not auth.startswith("Bearer "):
            return None
        tok = auth[7:]
        with LOCK:
            s = SESSIONS.get(tok)
        if not s or s[2] < time.time():
            return False
        return s

    # ---------------------------------------------------------------- routes
    def do_OPTIONS(self):
        self.send(204, b"")

    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/auth/v1/user":
            s = self.session()
            if not s:
                return self.send(401, {"code": 401, "msg": "invalid token"})
            return self.send(200, {"id": s[0], "email": s[1]})
        return self.static(path)

    def do_PUT(self):
        if urlparse(self.path).path == "/auth/v1/user":
            s = self.session()
            if not s:
                return self.send(401, {"msg": "invalid token"})
            b = self.body()
            if len(b.get("password", "")) < 10:
                return self.send(422, {"msg": "Password should be at least 10 characters."})
            rc, out, err = psql("update auth.users set encrypted_password = extensions.crypt(" + dollar(b["password"]) +
                                ", extensions.gen_salt('bf')) where id = '" + s[0] + "';")
            return self.send(200 if rc == 0 else 500, {"id": s[0], "email": s[1]})
        self.send(404, {})

    def do_POST(self):
        u = urlparse(self.path)
        if u.path == "/auth/v1/token":
            grant = parse_qs(u.query).get("grant_type", [""])[0]
            b = self.body()
            if grant == "password":
                found = user_by_password(b.get("email", ""), b.get("password", ""))
                if not found:
                    return self.send(400, {"error": "invalid_grant", "error_description": "Invalid login credentials"})
                return self.send(200, issue(*found))
            if grant == "refresh_token":
                with LOCK:
                    found = REFRESH.pop(b.get("refresh_token", ""), None)
                if not found:
                    return self.send(400, {"error": "invalid_grant", "error_description": "Invalid Refresh Token"})
                return self.send(200, issue(*found))
            return self.send(400, {"error": "unsupported_grant_type"})
        if u.path == "/auth/v1/logout":
            auth = self.headers.get("Authorization", "")[7:]
            with LOCK:
                SESSIONS.pop(auth, None)
            return self.send(204, b"")
        if u.path == "/auth/v1/recover":
            # Supabase emails a link; locally we only log that one would be sent (never reveal whether the email exists).
            sys.stderr.write("[dev] password recovery requested\n")
            return self.send(200, {})
        if u.path.startswith("/functions/v1/"):
            return self.send(501, {"message": "Edge Functions (e.g. sending invitation emails) run only on the hosted backend."})
        m = re.match(r"^/rest/v1/rpc/([^/]+)$", u.path)
        if m:
            return self.rpc(m.group(1))
        self.send(404, {"message": "not found"})

    def rpc(self, fn):
        if not FN_RE.match(fn):
            return self.send(404, {"message": "function not found"})
        s = self.session()
        if s is False:
            return self.send(401, {"code": "PGRST301", "message": "JWT expired"})
        try:
            raw = self.body()
            # like PostgREST: the body's keys are the function's named arguments; every API function has one, `p`
            if set(raw) - {"p"}:
                return self.send(404, {"code": "PGRST202", "message": "function not found with these argument names"})
            body = json.dumps(raw.get("p", {}))
        except json.JSONDecodeError:
            return self.send(400, {"message": "invalid JSON"})
        role = "authenticated" if s else "anon"
        claims = json.dumps({"sub": s[0], "role": role, "email": s[1]} if s else {"role": "anon"})
        sql = ("begin;\n"
               f"set local role {role};\n"
               f"select set_config('request.jwt.claims', {dollar(claims)}, true) \\g /dev/null\n"
               f"select public.{fn}({dollar(body)}::jsonb)::text;\n"
               "commit;\n")
        rc, out, err = psql(sql)
        if rc == 0:
            return self.send(200, (out.strip() or "null").encode())
        mm = STATUS_RE.search(err)
        state, msg = (mm.group(1), mm.group(2).strip()) if mm else ("XX000", err.strip()[:300])
        if state.startswith("PT") and state[2:].isdigit():
            code = int(state[2:])
        elif state == "42501":
            code = 403 if s else 401
        elif state == "42883" and f"public.{fn}(" in msg:
            # like PostgREST when the API function is not in the database (e.g. migrations never applied)
            return self.send(404, {"code": "PGRST202", "message": f"Could not find the function public.{fn}(p) in the schema cache", "details": None, "hint": None})
        elif state == "42883":
            code = 404
        elif state.startswith("22") or state.startswith("23"):
            code = 400 if not state.startswith("23505") else 409
        else:
            code = 500
        return self.send(code, {"code": state, "message": msg, "details": None, "hint": None})

    def static(self, path):
        root = Path(ARGS.web).resolve()
        rel = path.lstrip("/") or "index.html"
        target = (root / rel).resolve()
        if root not in target.parents and target != root:
            return self.send(403, {"message": "forbidden"})
        if target.is_dir():
            target = target / "index.html"
        if not target.exists():
            target = root / "index.html"
        ctype = mimetypes.guess_type(str(target))[0] or "application/octet-stream"
        if target.suffix == ".js":
            ctype = "text/javascript"
        return self.send(200, target.read_bytes(), ctype)


def main():
    global ARGS
    ap = argparse.ArgumentParser()
    ap.add_argument("--web", default="web")
    ap.add_argument("--port", type=int, default=8787)
    ap.add_argument("--psql", default="-h 127.0.0.1 -p 54329 -U postgres -d portfolio_test")
    ap.add_argument("--verbose", action="store_true")
    ARGS = ap.parse_args()
    srv = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Handler)
    print(f"dev server on http://127.0.0.1:{ARGS.port}", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
