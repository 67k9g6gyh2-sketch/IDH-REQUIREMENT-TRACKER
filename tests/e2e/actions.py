#!/usr/bin/env python3
"""Notifications, To do lists and faster learning-contract logging, on a phone.

  * demo sign-in by tapping a role; Home Screen manifest and service worker present
  * a consultant with the app open sees a new request arrive (bell count + banner) without reloading, then opens it
    from the To do list
  * the pre-sign check lists missing feedback and jumps to the field
  * a resident logs one case on several contract rows, uses ＋1 and Undo, filters and searches
  * the supervisor certifies all pending cases from the To do list; sign-off lines appear in order

Usage: python3 -I tests/e2e/actions.py http://127.0.0.1:8787   (freshly seeded database)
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

cfg = urllib.request.urlopen(BASE + "/config.js").read().decode()
m_url, m_key = re.search(r"supabaseUrl:\s*'([^']+)'", cfg), re.search(r"anonKey:\s*'([^']+)'", cfg)
API = (m_url.group(1) if m_url else BASE).rstrip("/")
ANON = m_key.group(1) if m_key else "local-dev"
REALTIME = ANON != "local-dev"


def call(path, body, token=None):
    h = {"Content-Type": "application/json", "apikey": ANON}
    if token:
        h["Authorization"] = f"Bearer {token}"
    with urllib.request.urlopen(urllib.request.Request(API + path, data=json.dumps(body).encode(), headers=h, method="POST"), timeout=30) as r:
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
        results.append(("FAIL", label)); print("FAIL", label, "—", " | ".join(str(e).splitlines()[:6])[:700], flush=True)
        page.screenshot(path=str(OUT / "FAILED-actions.png"), full_page=True)
        raise


def demo_login(page, role_label):
    page.goto(BASE + "/#/login")
    page.locator(".demo-chip", has_text=role_label).click()
    expect(page.locator(".topbar")).to_be_visible()


def sign_out(page):
    page.get_by_role("button", name="Sign out").click()
    expect(page.locator("#login")).to_be_visible()


with sync_playwright() as p:
    b = p.chromium.launch()
    ctx = b.new_context(**PHONE)
    ctx.add_init_script("localStorage.setItem('idh-poll-ms', '3000'); localStorage.setItem('idh-alert-nudge', 'no')")
    page = ctx.new_page()
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.on("dialog", lambda d: d.accept())
    wait = 15000

    def demo():
        demo_login(page, "Consultant")
        expect(page.get_by_role("heading", name=re.compile("Evaluation queue|My evaluations"))).to_be_visible()
        assert page.locator('link[rel="manifest"]').count() == 1
        reg = page.evaluate("async () => { const r = await navigator.serviceWorker?.getRegistration(); return !!r; }")
        assert reg, "service worker not registered"
    check("demo sign-in by tapping a role; Home Screen manifest and service worker are in place", demo, page)

    def request_arrives():
        page.evaluate("window.__noReload = 1")
        res = token("res1@demo.idh.test")
        rpc("request_assessment", {"template_code": "F05-MINICEX", "evaluator_id": rpc("whoami", {}, token("consultant@demo.idh.test"))["person"]["id"],
                                   "encounter_ref": "E2E-ACT", "client_token": "4b1d0c3e-1d2b-4c3d-9e4f-%012d" % int(time.time())}, res)
        expect(page.locator(".alert-banner")).to_contain_text("Dr. Ana Dela Cruz (DEMO) requests a Mini-CEX", timeout=wait)
        expect(page.locator(".topbar .count-badge")).to_be_visible()
        assert int(page.locator(".topbar .count-badge").inner_text()) >= 1
        assert page.evaluate("window.__noReload") == 1, "the page reloaded"
        page.screenshot(path=str(OUT / "30-new-request-banner-phone.png"))
    check("a new request reaches the open app: banner and bell count, without reloading", request_arrives, page)

    def todo_open():
        page.locator(".topbar [data-act='notifications']").click()
        sheet = page.locator(".sheet")
        expect(sheet).to_contain_text("To do")
        row = sheet.locator(".todo .row", has_text="requests a Mini-CEX").first
        expect(row).to_be_visible()
        expect(sheet).to_contain_text("Alerts on this device")
        page.screenshot(path=str(OUT / "31-todo-sheet-phone.png"))
        row.get_by_role("link", name="Respond").click()
        expect(page.get_by_role("button", name="Accept and evaluate")).to_be_visible()
    check("the To do list opens the request in one tap", todo_open, page)

    def presign():
        page.get_by_role("button", name="Accept and evaluate").click()
        expect(page.locator("#evalform")).to_be_visible()
        page.locator("input[name=evaluation_type][value=formative]").check(force=True)
        for item in "abcd":
            page.locator(f'input[name="s:D1.{item}"][value="8"]').check(force=True)
        page.wait_for_timeout(300)
        page.get_by_role("button", name="Review and sign").click()
        sheet = page.locator(".sheet")
        expect(sheet).to_contain_text("Before you sign")
        expect(sheet).to_contain_text("Write feedback for")
        sheet.get_by_role("button", name="Go to it").first.click()
        page.wait_for_timeout(700)
        focused = page.evaluate("document.activeElement && document.activeElement.name")
        assert focused == "t:D1.feedback", f"focus went to {focused}"
    check("the pre-sign check lists missing feedback and jumps to the field", presign, page)

    def finish_sign():
        page.locator('textarea[name="t:D1.feedback"]').fill("Clear, organised history; good rapport.")
        page.get_by_role("button", name="Review and sign").click()
        page.locator("#attest").check()
        page.get_by_role("button", name="Sign", exact=True).click()
        expect(page.locator(".done-card")).to_be_visible(timeout=wait)
    check("after adding the feedback the evaluation signs", finish_sign, page)
    sign_out(page)

    # ------------------------------------------------------------ resident: faster contract logging
    def quick_log():
        demo_login(page, "Resident (YL I)")
        page.locator("[data-quicklog]").click()
        sheet = page.locator(".sheet", has_text="Log a case")
        expect(sheet).to_be_visible()
        sheet.locator("#lcq").fill("fever")
        sheet.locator(".lc-pick input[type=checkbox]").first.check()
        sheet.locator("#lcq").fill("pain")
        sheet.locator(".lc-pick input[type=checkbox]").first.check()
        expect(sheet.locator("#lcsave")).to_have_text("Log case on 2 rows")
        page.screenshot(path=str(OUT / "32-log-a-case-phone.png"))
        sheet.locator("#lcsave").click()
        expect(page.locator(".toast", has_text=re.compile(r"Logged C\d{6}-01 to 2 rows"))).to_be_visible()
        expect(page.locator('.lc-row[data-key="T1.1"] .lc-meta')).to_contain_text("1/20 logged")
    check("one case is logged on two rows at once with an automatic case code", quick_log, page)

    def plus_one_undo():
        row = page.locator('.lc-row[data-key="T1.4"]')
        row.locator("[data-plus]").click()
        expect(row.locator(".lc-meta")).to_contain_text("1/10 logged")
        page.locator(".toast", has_text="Headache").locator(".toast-action").click()
        expect(page.locator('.lc-row[data-key="T1.4"] .lc-meta')).to_contain_text("0/10 logged")
    check("＋1 logs a case in one tap, and Undo takes it back", plus_one_undo, page)

    def filter_search():
        page.locator("[data-f=logged]").click()
        expect(page.locator(".lc-row")).to_have_count(2)
        page.locator(".lc-tools .lc-search").fill("headache")
        page.locator("[data-f=all]").click()
        expect(page.locator('.lc-row[data-key="T1.4"]')).to_be_visible()
        texts = page.locator(".lc-row .lc-title").all_inner_texts()
        assert 0 < len(texts) < 10 and all("headache" in t.lower() for t in texts), texts
        assert page.locator(".lc-tools").evaluate("e => getComputedStyle(e).position") == "sticky"
        page.locator(".lc-tools .lc-search").fill("")
        page.wait_for_timeout(300)
        page.screenshot(path=str(OUT / "33-contract-phone.png"))
    check("the contract filters (Logged) and searches rows; the search bar stays on screen", filter_search, page)

    def sign_order():
        expect(page.get_by_role("button", name="Sign as Rotator").first).to_be_visible()
    check("the resident is offered their own sign-off line first", sign_order, page)
    sign_out(page)

    def certify_all():
        demo_login(page, "Consultant")
        page.locator(".topbar [data-act='notifications']").click()
        row = page.locator(".sheet .todo .row", has_text="Certify 2 logged cases").first
        expect(row).to_be_visible()
        row.get_by_role("link", name="Certify").click()
        expect(page.locator(".lc-head")).to_be_visible()
        expect(page.get_by_role("button", name="Sign as Consultant in Charge")).to_have_count(0)
        page.get_by_role("button", name="Certify all 2").click()
        expect(page.locator(".toast", has_text="2 certified")).to_be_visible()
        expect(page.locator('.lc-row[data-key="T1.1"] .lc-meta')).to_contain_text("1 ✓")
    check("the supervisor certifies all pending cases from the To do list; no sign-off before the resident", certify_all, page)
    b.close()

fails = [r for r in results if r[0] != "ok"]
print(f"{len(results) - len(fails)} passed, {len(fails)} failed")
if errors:
    print("page errors:", errors)
sys.exit(1 if fails or errors else 0)
