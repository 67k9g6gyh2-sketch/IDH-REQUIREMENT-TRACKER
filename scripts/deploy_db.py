#!/usr/bin/env python3
"""Apply the migrations (and, on a fresh demo project, the demo seed) to the hosted Supabase project through the
Supabase Management API, so the only credential needed is a personal access token (GitHub secret
SUPABASE_ACCESS_TOKEN). Applied versions are recorded in supabase_migrations.schema_migrations, the same table the
Supabase CLI uses, so `supabase db push` stays consistent with it. Safe to run repeatedly.

Also sets the hosted Auth settings the app needs (sign-up off, email provider on, site URL and redirect), creates the
push keys once (VAPID key pair and the dispatch secret, kept in Supabase Vault) and (re)installs the schedules.

Usage:
  SUPABASE_ACCESS_TOKEN=... python3 scripts/deploy_db.py            # hosted project from deploy/hosted.json
  python3 scripts/deploy_db.py --psql "-h 127.0.0.1 -p 54329 -U postgres -d mydb"   # same logic against a local DB
"""
import argparse
import json
import os
import re
import secrets
import shlex
import subprocess
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CFG = json.loads((ROOT / "deploy/hosted.json").read_text())
API = "https://api.supabase.com/v1"


class Api:
    def __init__(self, token, ref):
        self.token, self.ref = token, ref

    def call(self, method, path, body=None):
        req = urllib.request.Request(f"{API}{path}", method=method, data=None if body is None else json.dumps(body).encode(),
                                     headers={"Authorization": f"Bearer {self.token}", "Content-Type": "application/json",
                                              "User-Agent": "idh-im-portfolio-deploy"})
        try:
            with urllib.request.urlopen(req, timeout=300) as r:
                raw = r.read()
                return json.loads(raw) if raw else None
        except urllib.error.HTTPError as e:
            raise SystemExit(f"{method} {path} failed: HTTP {e.code} {e.read().decode()[:2000]}")

    def sql(self, query):
        return self.call("POST", f"/projects/{self.ref}/database/query", {"query": query}) or []


class Psql:
    def __init__(self, args):
        self.args = shlex.split(args)

    def sql(self, query):
        p = subprocess.run(["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1", "-t", "-A", "-F", "\t"] + self.args,
                           input=query, capture_output=True, text=True)
        if p.returncode:
            raise SystemExit(p.stderr[-3000:])
        return [{"v": line.split("\t")[0]} for line in p.stdout.splitlines() if line.strip()]


def gen_vapid():
    """P-256 key pair for VAPID with openssl: (public 65-byte point, private 32-byte scalar), both base64url."""
    pem = subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout"], capture_output=True, check=True).stdout
    txt = subprocess.run(["openssl", "ec", "-text", "-noout"], input=pem, capture_output=True, check=True).stdout.decode()
    block = lambda name: bytes.fromhex("".join(re.search(name + r":\s*\n((?:\s+[0-9a-f:]+\n)+)", txt).group(1).split()).replace(":", ""))
    priv, pub = block("priv"), block("pub")
    priv = priv.lstrip(b"\x00").rjust(32, b"\x00")
    assert len(pub) == 65 and pub[0] == 4 and len(priv) == 32
    b64u = lambda b: __import__("base64").urlsafe_b64encode(b).rstrip(b"=").decode()
    return b64u(pub), b64u(priv)


def secret_sql(name):
    return f"select app.secret('{name}') as v"


def ensure_push(db, hosted):
    """Vault secrets (created once) and the public push settings."""
    has_vault = (db.sql("select (to_regclass('vault.secrets') is not null)::text as v") or [{}])[0].get("v") == "true"
    def get(name):
        r = db.sql(secret_sql(name))
        return r[0].get("v") if r else None
    def put(name, value):
        if has_vault:
            db.sql(f"select vault.create_secret($s${value}$s$, '{name}', 'IDH IM portfolio push')")
        else:
            db.sql(f"insert into app.local_secrets values ('{name}', $s${value}$s$) on conflict (name) do nothing")
    if not get("portfolio_dispatch_secret"):
        put("portfolio_dispatch_secret", secrets.token_urlsafe(32))
        print("push: dispatch secret created")
    pub = get("portfolio_vapid_public")
    if not pub or not get("portfolio_vapid_private"):
        pub, priv = gen_vapid()
        put("portfolio_vapid_public", pub)
        put("portfolio_vapid_private", priv)
        print("push: VAPID key pair created")
    url = (CFG["supabase_url"].rstrip("/") + "/functions/v1/push-dispatch") if hosted else None
    cfg = {"public_key": pub, "subject": CFG["site_url"], **({"dispatch_url": url} if url else {})}
    db.sql(f"update app.settings set value = $j${json.dumps(cfg)}$j$::jsonb where key = 'push'")
    print("push: settings updated", "(dispatch URL " + url + ")" if url else "(no dispatch URL locally)")


def check_push(db):
    """Calls the deployed push-dispatch function with the real secret (expects 200) and a wrong one (expects 403)."""
    sec = db.sql(secret_sql("portfolio_dispatch_secret"))[0].get("v")
    url = CFG["supabase_url"].rstrip("/") + "/functions/v1/push-dispatch"
    def call(secret):
        req = urllib.request.Request(url, method="POST", data=b"{}", headers={"Content-Type": "application/json", "x-dispatch-secret": secret})
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.status, r.read().decode()[:200]
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode()[:200]
    ok, body = call(sec)
    bad, _ = call("wrong-" + secrets.token_hex(4))
    print(f"push-dispatch with the secret: HTTP {ok} {body} | with a wrong secret: HTTP {bad}")
    if ok != 200 or bad != 403:
        raise SystemExit("push-dispatch check failed")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--psql", help="apply to a local database instead of the hosted project (for testing)")
    ap.add_argument("--no-seed", action="store_true")
    ap.add_argument("--check-push", action="store_true", help="only check the deployed push-dispatch function")
    a = ap.parse_args()
    if a.psql:
        db = Psql(a.psql)
    else:
        token = os.environ.get("SUPABASE_ACCESS_TOKEN")
        if not token:
            raise SystemExit("SUPABASE_ACCESS_TOKEN is not set")
        db = Api(token, CFG["project_ref"])
    if a.check_push:
        return check_push(db)

    db.sql("""create schema if not exists supabase_migrations;
              create table if not exists supabase_migrations.schema_migrations (version text primary key, statements text[], name text);""")
    done = {r.get("v") or r.get("version") for r in db.sql("select version as v from supabase_migrations.schema_migrations")}
    files = sorted((ROOT / "supabase/migrations").glob("*.sql"))
    for f in files:
        version, name = f.stem.split("_", 1)
        if version in done:
            continue
        print(f"applying {f.name} ({f.stat().st_size // 1024} KB)", flush=True)
        db.sql("begin;\n" + f.read_text() + "\ncommit;")
        db.sql(f"insert into supabase_migrations.schema_migrations (version, name) values ('{version}', '{name}') on conflict do nothing")
    print(f"migrations: {len(files)} in repo, {len([f for f in files if f.stem.split('_', 1)[0] in done])} were already applied")

    if CFG.get("demo_seed") and not a.no_seed and not CFG.get("production_data"):
        n = db.sql("select count(*)::text as v from app.people")
        if (n[0].get("v") if n else "0") == "0":
            print("loading the DEMO seed (fictional accounts)", flush=True)
            db.sql((ROOT / "supabase/seed.sql").read_text())
        else:
            print("people already present — demo seed skipped")

    if isinstance(db, Api):
        site = CFG["site_url"]
        db.call("PATCH", f"/projects/{CFG['project_ref']}/config/auth", {
            "site_url": site, "uri_allow_list": f"{site},{site}#/set-password,{site}index.html#/set-password",
            "disable_signup": True, "external_email_enabled": True, "password_min_length": 10})
        print("auth settings: sign-up off, email provider on, site URL", site)

    ensure_push(db, isinstance(db, Api))
    sched = db.sql("select app.install_schedules() as v")
    print("schedules:", sched[0].get("v") if sched else "?")
    db.sql("notify pgrst, 'reload schema'; notify pgrst, 'reload config'")
    # Realtime owns realtime.messages; the listen policy is (re)installed on every deploy so live updates keep working.
    live = db.sql("select app.install_live_policy()::text as v")
    check = db.sql("""select concat_ws(' | ',
        'migrations recorded: ' || (select count(*) from supabase_migrations.schema_migrations),
        'people: ' || (select count(*) from app.people),
        'template versions: ' || (select count(*) from app.template_versions),
        'api ready: ' || (to_regprocedure('public.whoami(jsonb)') is not null),
        'time zone: ' || coalesce((select array_to_string(setconfig, ',') from pg_db_role_setting
                                   where setrole = 0 and setdatabase = (select oid from pg_database where datname = current_database())),
                                  current_setting('TimeZone'))) as v""")
    summary = check[0].get("v") if check else ""
    live_ok = bool(live) and live[0].get("v") == "true"
    print("check:", summary, f"| live policy: {'installed' if live_ok else 'not installed'}")
    if isinstance(db, Api) and not live_ok:
        print("::warning::Realtime is not available yet; screens fall back to refreshing every 30 seconds.")
    if "api ready: true" not in summary:
        raise SystemExit("The API functions are missing after the deploy.")


if __name__ == "__main__":
    main()
