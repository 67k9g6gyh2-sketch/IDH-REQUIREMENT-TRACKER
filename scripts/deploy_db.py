#!/usr/bin/env python3
"""Apply the migrations (and, on a fresh demo project, the demo seed) to the hosted Supabase project through the
Supabase Management API, so the only credential needed is a personal access token (GitHub secret
SUPABASE_ACCESS_TOKEN). Applied versions are recorded in supabase_migrations.schema_migrations, the same table the
Supabase CLI uses, so `supabase db push` stays consistent with it. Safe to run repeatedly.

Also sets the hosted Auth settings the app needs (sign-up off, email provider on, site URL and redirect).

Usage:
  SUPABASE_ACCESS_TOKEN=... python3 scripts/deploy_db.py            # hosted project from deploy/hosted.json
  python3 scripts/deploy_db.py --psql "-h 127.0.0.1 -p 54329 -U postgres -d mydb"   # same logic against a local DB
"""
import argparse
import json
import os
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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--psql", help="apply to a local database instead of the hosted project (for testing)")
    ap.add_argument("--no-seed", action="store_true")
    a = ap.parse_args()
    if a.psql:
        db = Psql(a.psql)
    else:
        token = os.environ.get("SUPABASE_ACCESS_TOKEN")
        if not token:
            raise SystemExit("SUPABASE_ACCESS_TOKEN is not set")
        db = Api(token, CFG["project_ref"])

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
