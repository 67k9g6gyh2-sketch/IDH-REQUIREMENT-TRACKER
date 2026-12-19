#!/usr/bin/env python3
"""Live Training Officer dashboard. The officer keeps the Department screen open on a phone while OTHER users act
(through the API, as their own devices would). Without reloading, the screen must show the new activity and the
changed grid cell. With Supabase Realtime (CI, hosted) the pill must read "Live"; on the plain dev server it falls
back to re-reading on a timer. Also: the section tabs stay reachable after scrolling on a phone.

Usage: python3 -I tests/e2e/live.py http://127.0.0.1:8787
"""
import json
import re
import sys
import time
import urllib.request
from pathlib import Path
from playwright.sync_api import sync_playwright, expect

BASE = sys.argv[1].rstrip("/") if len(sys.argv) > 1 else "http://127.0.0.1:8787"
PW = "Demo-Portfolio-2027!"
OUT = Path("e2e-output"); OUT.mkdir(exist_ok=True)
PHONE = {"viewport": {"width": 390, "height": 844}, "is_mobile": True, "has_touch": True, "device_scale_factor": 2}
results, errors = [], []

# Where the API is: the site's config.js (CI and hosted) or the dev server itself.
cfg = urllib.request.urlopen(BASE + "/config.js").read().decode()
m_url, m_key = re.search(r"supabaseUrl:\s*'([^']+)'", cfg), re.search(r"anonKey:\s*'([^']+)'", cfg)
API = (m_url.group(1) if m_url else BASE).rstrip("/")
ANON = m_key.group(1) if m_key else "local-dev"
REALTIME = ANON != "local-dev"
print("mode:", "Supabase Realtime" if REALTIME else "dev server (timer fallback)", flush=True)


def call(path, body, token=None):
    h = {"Content-Type": "application/json", "apikey": ANON}
    if token:
        h["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(API + path, data=json.dumps(body).encode(), headers=h, method="POST")
    with urllib.request.urlopen(req, timeout=30) as r:
        raw = r.read()
        return json.loads(raw) if raw else None


def token(email):
    return call("/auth/v1/token?grant_type=password", {"email": email, "password": PW})["access_token"]


def rpc(fn, args, tok):
    return call(f"/rest/v1/rpc/{fn}", {"p": args}, tok)


def check(label, fn, page):
    try:
        fn(); results.append(("ok", label)); print("ok", label, flush=True)
    except Exception as e:  # noqa: BLE001
        results.append(("FAIL", label)); print("FAIL", label, "—", " | ".join(str(e).splitlines()[:6])[:600], flush=True)
        page.screenshot(path=str(OUT / "FAILED-live.png"), full_page=True)
        raise


with sync_playwright() as p:
    b = p.chromium.launch()
    ctx = b.new_context(**PHONE)
    page = ctx.new_page()
    page.on("pageerror", lambda e: errors.append(str(e)))
    if not REALTIME:
        page.add_init_script("localStorage.setItem('idh-poll-ms', '3000')")
    page.goto(BASE + "/#/login")
    page.get_by_label("Email").fill("to@demo.idh.test")
    page.locator("input[name=password]").fill(PW)
    page.get_by_role("button", name="Sign in").click()
    expect(page.locator(".topbar")).to_be_visible()
    page.goto(BASE + "/#/o/dept")
    expect(page.locator(".grid-cards .card").first).to_be_visible()
    wait = 12000 if REALTIME else 15000

    def pill():
        expect(page.locator("[data-live-pill]")).to_have_text("Live" if REALTIME else "Auto-refresh every 30 s", timeout=15000)
    check("the screen says whether it is live" + (" (Realtime connected)" if REALTIME else " (timer fallback)"), pill, page)

    page.evaluate("window.__noReload = 1")
    to_tok, res_tok = token("to@demo.idh.test"), token("res2@demo.idh.test")

    def activity():
        ev = rpc("eligible_evaluators", {}, res_tok)
        rpc("request_assessment", {"template_code": "F05-MINICEX", "evaluator_id": ev[0]["id"], "encounter_ref": "LIVE-E2E",
                                   "client_token": "8f0c6a8e-1d2b-4c3d-9e4f-%012d" % int(time.time())}, res_tok)
        item = page.locator(".activity li", has_text="requested").filter(has_text="Ben Villanueva").first
        expect(item).to_be_visible(timeout=wait)
        expect(item.locator("time")).to_have_text(re.compile("just now|min ago"))
        assert page.evaluate("window.__noReload") == 1, "the page reloaded"
    check("a resident's new request appears in Recent activity without reloading", activity, page)

    def cell():
        rid = rpc("whoami", {}, token("res1@demo.idh.test"))["person"]["id"]
        rows = rpc("officer_cell", {"resident_id": rid, "rule_code": "OMT"}, to_tok)
        target = [r for r in rows if r["status"] == "open"][-1]
        card = page.locator(".grid-cards .card", has_text="Ana Dela Cruz")
        chip = card.locator('[data-cell$="|OMT"]')
        before = chip.inner_text()
        rpc("exempt_requirement", {"id": target["requirement_id"], "reason": "Live dashboard test (fictional)"}, to_tok)
        expect(chip).not_to_have_text(before, timeout=wait)
        expect(chip).to_have_class(re.compile("flash"))
        assert page.evaluate("window.__noReload") == 1, "the page reloaded"
        page.screenshot(path=str(OUT / "20-officer-live-phone.png"), full_page=False)
    check("a changed grid cell updates in place and is highlighted", cell, page)

    def tabs():
        page.mouse.wheel(0, 1500); page.wait_for_timeout(400)
        box = page.locator("nav.tabs").bounding_box()
        assert box and box["y"] <= 1 and page.locator("nav.tabs").is_visible(), f"tabs not pinned: {box}"
        page.locator("nav.tabs a", has_text="Reports").click()
        expect(page.get_by_role("heading", name="Reports")).to_be_visible()
    check("section tabs stay pinned and usable after scrolling on a phone", tabs, page)
    b.close()

fails = [r for r in results if r[0] != "ok"]
print(f"{len(results) - len(fails)} passed, {len(fails)} failed")
if errors:
    print("page errors:", errors)
sys.exit(1 if fails or errors else 0)
