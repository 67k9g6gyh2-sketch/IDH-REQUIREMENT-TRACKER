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
import os
import uuid
from pathlib import Path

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
            check("officer grid loads", st == 200, f"HTTP {st} {grid if st != 200 else ''}")
        st, tok = sign_in("res1@demo.idh.test", "wrong-password-xyz")
        check("wrong password is refused", st == 400, f"HTTP {st}")

    print(f"\n{'ALL SMOKE CHECKS PASSED' if not failures else str(len(failures)) + ' SMOKE CHECK(S) FAILED'}")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
