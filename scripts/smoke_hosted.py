#!/usr/bin/env python3
"""Smoke test of the HOSTED app after a deploy: the site, Auth and the API, as a browser would use them.

Reads deploy/hosted.json. Sign-in checks use the fictional DEMO accounts and run only while demo_seed is true and
production_data is false. Exits non-zero on any failure. Needs no secret (it uses the public anon key, like the site).
"""
import json
import re
import sys
import urllib.error
import urllib.request
import base64
import os
import socket
import ssl
import struct
import uuid
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parent.parent
CFG = json.loads((ROOT / "deploy/hosted.json").read_text())
# SMOKE_URL lets the same checks run against the local dev server (site and API on one origin) before a push.
LOCAL = os.environ.get("SMOKE_URL")
URL = (LOCAL or CFG["supabase_url"]).rstrip("/")
ANON = "local-dev" if LOCAL else CFG["anon_key"]
failures = []


def req(method, url, body=None, token=None, headers=None):
    h = {"apikey": ANON, "Content-Type": "application/json", "User-Agent": "idh-im-portfolio-smoke"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    h.update(headers or {})
    r = urllib.request.Request(url, method=method, data=None if body is None else json.dumps(body).encode(), headers=h)
    try:
        with urllib.request.urlopen(r, timeout=60) as resp:
            raw = resp.read()
            return resp.status, raw
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + (f" — {detail}" if detail and not ok else ""))
    if not ok:
        failures.append(name)


def rpc(fn, token=None, p=None):
    st, raw = req("POST", f"{URL}/rest/v1/rpc/{fn}", {"p": p or {}}, token)
    try:
        return st, json.loads(raw) if raw else None
    except json.JSONDecodeError:
        return st, raw.decode(errors="replace")[:300]


def sign_in(email, pw):
    st, raw = req("POST", f"{URL}/auth/v1/token?grant_type=password", {"email": email, "password": pw})
    return st, (json.loads(raw).get("access_token") if st == 200 else raw.decode(errors="replace")[:300])


class MiniWebSocket:
    """Just enough RFC 6455 to join a Supabase Realtime channel (text frames, client masking, ping/pong)."""

    def __init__(self, url):
        u = urlparse(url)
        port = u.port or (443 if u.scheme == "wss" else 80)
        raw = socket.create_connection((u.hostname, port), timeout=20)
        self.s = ssl.create_default_context().wrap_socket(raw, server_hostname=u.hostname) if u.scheme == "wss" else raw
        key = base64.b64encode(os.urandom(16)).decode()
        path = u.path + ("?" + u.query if u.query else "")
        self.s.sendall((f"GET {path} HTTP/1.1\r\nHost: {u.hostname}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                        f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        head = b""
        while b"\r\n\r\n" not in head:
            chunk = self.s.recv(1)
            if not chunk:
                raise ConnectionError("closed during handshake")
            head += chunk
        if b" 101 " not in head.split(b"\r\n")[0]:
            raise ConnectionError(head.split(b"\r\n")[0].decode(errors="replace"))

    def send(self, obj, opcode=1):
        data = json.dumps(obj).encode() if opcode == 1 else obj
        mask = os.urandom(4)
        n = len(data)
        hdr = bytes([0x80 | opcode]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + struct.pack(">H", n) if n < 65536
                                         else bytes([0x80 | 127]) + struct.pack(">Q", n))
        self.s.sendall(hdr + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def _exact(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.s.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("closed")
            buf += chunk
        return buf

    def recv(self):
        while True:
            b1, b2 = self._exact(2)
            op, n = b1 & 0x0F, b2 & 0x7F
            if n == 126:
                n = struct.unpack(">H", self._exact(2))[0]
            elif n == 127:
                n = struct.unpack(">Q", self._exact(8))[0]
            data = self._exact(n)
            if op == 9:
                self.send(data, opcode=10)
            elif op == 8:
                raise ConnectionError("closed by server")
            elif op == 1:
                return json.loads(data)

    def close(self):
        try:
            self.s.close()
        except OSError:
            pass


def realtime_join(access_token, topic):
    """Returns the join reply status ('ok' or 'error') for a private Broadcast channel."""
    ws = MiniWebSocket(URL.replace("https://", "wss://").replace("http://", "ws://") + f"/realtime/v1/websocket?apikey={ANON}&vsn=1.0.0")
    try:
        ws.send({"topic": f"realtime:{topic}", "event": "phx_join", "ref": "1", "join_ref": "1", "payload": {
            "config": {"broadcast": {"ack": False, "self": False}, "presence": {"key": "", "enabled": False},
                       "postgres_changes": [], "private": True}, "access_token": access_token}})
        while True:
            m = ws.recv()
            if m.get("event") == "phx_reply" and m.get("ref") == "1":
                return m.get("payload", {}).get("status")
    finally:
        ws.close()


def main():
    site = (LOCAL.rstrip("/") + "/") if LOCAL else CFG["site_url"]
    st, raw = req("GET", site, headers={"apikey": ""})
    check("site loads", st == 200 and b"IDH IM Residency Portfolio" in raw, f"HTTP {st}")
    if not LOCAL:
        st, raw = req("GET", site + "config.js", headers={"apikey": ""})
        check("site points at this project", st == 200 and CFG["project_ref"].encode() in raw, f"HTTP {st}")

    st, body = rpc("whoami")
    check("API functions deployed (anon call is refused, not missing)", st in (401, 403), f"HTTP {st} {body}")

    st, raw = req("POST", f"{URL}/auth/v1/signup", {"email": f"smoke-{uuid.uuid4().hex[:8]}@example.invalid", "password": "Smoke-Test-Only-123!"})
    check("public sign-up is off", st >= 400, f"HTTP {st} {raw[:200]!r}")

    if not CFG.get("demo_seed") or CFG.get("production_data"):
        print("demo sign-in checks skipped (not a demo deployment)")
    else:
        pw = re.search(r"pw text := '([^']+)'", (ROOT / "supabase/seed.sql").read_text()).group(1)
        st, tok = sign_in("res1@demo.idh.test", pw)
        check("demo resident signs in", st == 200, f"HTTP {st} {tok}")
        res_tok = tok if st == 200 else None
        if st == 200:
            st, me = rpc("whoami", tok)
            roles = {r.get("role") for r in (me or {}).get("roles", [])} if isinstance(me, dict) else set()
            check("resident sees own identity and role", st == 200 and "resident" in roles, f"HTTP {st} {me}")
            st, home = rpc("resident_home", tok)
            check("resident home loads", st == 200, f"HTTP {st} {home}")
            st, q = rpc("officer_grid", tok)
            check("resident cannot open the officer grid", st in (401, 403), f"HTTP {st}")
        st, tok = sign_in("to@demo.idh.test", pw)
        check("demo training officer signs in", st == 200, f"HTTP {st} {tok}")
        if st == 200:
            st, grid = rpc("officer_grid", tok)
            check("officer grid loads", st == 200 and "so_far" in json.dumps(grid), f"HTTP {st} {grid if st != 200 else ''}")
            st, act = rpc("officer_activity", tok)
            check("officer activity feed loads", st == 200 and isinstance(act, list), f"HTTP {st} {act}")
            if not LOCAL:
                try:
                    check("Training Officer can join the live department channel", realtime_join(tok, "dept") == "ok")
                    if res_tok:
                        check("a resident is refused the live department channel", realtime_join(res_tok, "dept") == "error")
                except Exception as e:  # noqa: BLE001
                    check("live channel reachable", False, str(e))
        st, tok = sign_in("res1@demo.idh.test", "wrong-password-xyz")
        check("wrong password is refused", st == 400, f"HTTP {st}")

    print(f"\n{'ALL SMOKE CHECKS PASSED' if not failures else str(len(failures)) + ' SMOKE CHECK(S) FAILED'}")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
