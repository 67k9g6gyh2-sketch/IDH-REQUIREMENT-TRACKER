#!/usr/bin/env python3
"""End-to-end test of the vertical slice in a real browser (Chromium), on a phone viewport and on desktop:
resident request → consultant Mini-CEX (autosave, sign) → feedback release → resident acknowledgement →
Training Officer grid, plus role switching and direct-URL isolation. Screenshots go to e2e-output/.

Usage: python3 -I tests/e2e/vertical_slice.py http://127.0.0.1:8787
"""
import re
import sys
from pathlib import Path

from playwright.sync_api import sync_playwright, expect

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8787"
PW = "Demo-Portfolio-2027!"
OUT = Path("e2e-output")
OUT.mkdir(exist_ok=True)
PHONE = {"viewport": {"width": 390, "height": 844}, "device_scale_factor": 2, "is_mobile": True, "has_touch": True,
         "user_agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"}
DESKTOP = {"viewport": {"width": 1280, "height": 900}}
results = []
CURRENT = []


def check(label, fn):
    try:
        fn()
        results.append(("ok", label))
        print("ok", label, flush=True)
    except Exception as e:  # noqa: BLE001
        results.append(("FAIL", label))
        try:
            for pg in CURRENT:
                pg.screenshot(path=str(OUT / "FAILED.png"), full_page=True)
        except Exception:  # noqa: BLE001
            pass
        print("FAIL", label, "—", str(e).splitlines()[0][:300], flush=True)
        raise


def login(page, email):
    page.goto(BASE + "/#/login")
    page.get_by_label("Email").fill(email)
    page.locator("input[name=password]").fill(PW)
    page.get_by_role("button", name="Sign in").click()
    expect(page.locator(".topbar")).to_be_visible(timeout=10000)


def logout(page):
    page.get_by_role("button", name="Sign out").click()
    expect(page.get_by_role("button", name="Sign in")).to_be_visible()


def no_horizontal_scroll(page, label):
    w = page.evaluate("document.documentElement.scrollWidth - document.documentElement.clientWidth")
    assert w <= 1, f"{label}: page scrolls sideways by {w}px"


with sync_playwright() as p:
    browser = p.chromium.launch()
    errors = []

    # ------------------------------------------------------------ resident requests (phone)
    ctx = browser.new_context(**PHONE)
    page = ctx.new_page()
    CURRENT[:] = [page]
    page.on("pageerror", lambda e: errors.append(str(e)))
    check("login page shows show-password and reset", lambda: (
        page.goto(BASE + "/#/login"),
        expect(page.get_by_role("button", name="Show")).to_be_visible(),
        expect(page.get_by_role("button", name="Forgot password?")).to_be_visible()))
    check("wrong password is refused", lambda: (
        page.get_by_label("Email").fill("res2@demo.idh.test"), page.locator("input[name=password]").fill("wrong-password"),
        page.get_by_role("button", name="Sign in").click(), expect(page.get_by_text("Email or password is not correct.")).to_be_visible()))
    login(page, "res2@demo.idh.test")
    check("resident lands on Today with rotation and supervisor", lambda: (
        expect(page.get_by_role("heading", name="Cardiology")).to_be_visible(),
        expect(page.locator(".role-name")).to_have_text("Resident")))
    page.screenshot(path=str(OUT / "01-resident-today-phone.png"), full_page=True)
    check("no sideways scrolling on phone (resident)", lambda: no_horizontal_scroll(page, "resident today"))

    def request():
        row = page.locator(".row", has_text="Mini-CEX").filter(has_text="M1").first
        row.get_by_role("link", name="Request evaluation").click()
        expect(page.get_by_role("heading", name="Request evaluation")).to_be_visible()
        expect(page.locator(".prefill")).to_contain_text("Dr. Ben Villanueva (DEMO)")
        expect(page.locator(".prefill")).to_contain_text("YL II")
        expect(page.locator(".prefill")).to_contain_text("Cardiology")
        expect(page.locator(".prefill")).to_contain_text("Mini-CEX · M1")
        expect(page.get_by_text("Dr. Mina Santos (DEMO)")).to_be_visible()
        assert page.get_by_text("Dr. Paolo Lim (DEMO)").count() == 0, "unassigned consultant offered"
        page.locator("label.radio-card", has_text="Dr. Mina Santos (DEMO)").click()
        page.get_by_label("Case code (de-identified)").fill("CARD-2612-04")
        page.screenshot(path=str(OUT / "02-request-prefilled-phone.png"), full_page=True)
        page.get_by_role("button", name="Send request").click()
        expect(page.locator(".status-line")).to_contain_text("Awaiting evaluator")
        expect(page.locator(".status-line")).to_contain_text("Evaluator acts next")
    check("one tap from the requirement prefills rotation, date, resident and year; request is sent", request)
    req_code = page.locator(".title-row .code").first.inner_text()
    item_url = page.url
    logout(page)

    # ------------------------------------------------------------ another resident cannot open it by URL
    login(page, "res1@demo.idh.test")
    check("another resident opening the URL directly gets 'not found'", lambda: (
        page.goto(item_url), expect(page.get_by_text("Evaluation not found")).to_be_visible()))
    logout(page)

    # ------------------------------------------------------------ consultant evaluates (phone)
    login(page, "consultant@demo.idh.test")
    def consultant():
        expect(page.locator(".row", has_text=req_code)).to_be_visible()
        page.locator(".row", has_text=req_code).get_by_role("link", name="Respond").click()
        page.get_by_role("button", name="Accept and evaluate").click()
        expect(page.locator("#evalform")).to_be_visible()
        page.locator("label.pill", has_text="Formative Evaluation").click()
        scores = {"D1": [7, 8, 9, 8], "D2": [8, 8, 7, 7], "D3": [9, 8, 8, 9], "D4": [7, 7, 8, 8]}
        for sec, vals in scores.items():
            card = page.locator(f'section[data-section="{sec}"]')
            for i, v in enumerate(vals):
                card.locator(".item").nth(i).locator("label.pill", has_text=re.compile(rf"^{v}$")).click()
            card.locator("textarea").fill(f"Feedback for {sec}: specific and actionable.")
        expect(page.locator('.section-score[data-sec="D1"] b')).to_have_text("8.00")
        page.locator('textarea[name="next_step"]').fill("Present one case at the next CMC.")
        expect(page.locator(".save-state")).to_contain_text("Saved", timeout=8000)
        page.screenshot(path=str(OUT / "03-minicex-form-phone.png"), full_page=True)
        no_horizontal_scroll(page, "evaluation form")
    check("consultant accepts, scores four domains, autosaves (shows Saved time); 7,8,9,8 shows 8.00", consultant)

    def sign():
        page.get_by_role("button", name="Review and sign").click()
        page.locator("#attest").check()
        page.get_by_role("button", name="Sign", exact=True).click()
        expect(page.get_by_role("heading", name="Signed — version 1")).to_be_visible()
        expect(page.get_by_text("Meets MPL 7")).to_be_visible()
        page.screenshot(path=str(OUT / "04-signed-next-task-phone.png"), full_page=True)
    check("review summary, attestation and signature; next task offered", sign)
    logout(page)

    # ------------------------------------------------------------ resident acknowledges
    login(page, "res2@demo.idh.test")
    def ack():
        row = page.locator(".row", has_text=req_code)
        row.get_by_role("link", name="Acknowledge feedback").click()
        expect(page.get_by_text("Feedback for D4: specific and actionable.")).to_be_visible()
        expect(page.get_by_text("Present one case at the next CMC.")).to_be_visible()
        page.get_by_role("button", name="Acknowledge receipt").click()
        expect(page.locator(".status-line")).to_contain_text("Acknowledged")
        page.screenshot(path=str(OUT / "05-acknowledged-phone.png"), full_page=True)
    check("resident sees released feedback and next step, acknowledges receipt", ack)
    check("requirements screen shows a visible denominator", lambda: (
        page.goto(BASE + "/#/r/requirements"), expect(page.locator(".bars li", has_text="Mini-CEX")).to_contain_text("1/12 full year")))
    logout(page)
    ctx.close()

    # ------------------------------------------------------------ Training Officer (desktop)
    ctx = browser.new_context(**DESKTOP)
    page = ctx.new_page()
    CURRENT[:] = [page]
    page.on("pageerror", lambda e: errors.append(str(e)))
    login(page, "to@demo.idh.test")
    def grid():
        page.goto(BASE + "/#/o/dept")
        row = page.locator("table.grid tr", has_text="Dr. Ben Villanueva (DEMO)")
        expect(row).to_be_visible()
        cell = row.locator('[data-cell$="|MINICEX"]')
        expect(cell).to_contain_text("1/12 year")
        cell.click()
        expect(page.locator(".sheet")).to_contain_text(req_code)
        page.screenshot(path=str(OUT / "06-officer-grid-desktop.png"), full_page=True)
        page.locator(".sheet [data-close]").first.click()
    check("officer grid shows the completed Mini-CEX and drills down to the named evaluation", grid)
    def assign():
        page.locator("table.grid a", has_text="Dr. Dino Herrera (DEMO)").click()
        page.locator(".sheet summary", has_text="Assign an evaluator or mentor").click()
        page.locator("#sup select[name=supervisor_id]").select_option(label="Dr. Paolo Lim (DEMO)")
        page.locator("#sup input[name=starts_on]").fill("2026-12-01"); page.locator("#sup input[name=ends_on]").fill("2027-11-30")
        page.locator("#sup").get_by_role("button", name="Assign").click()
        expect(page.get_by_text("Saved.")).to_be_visible()
        page.locator(".sheet [data-close]").first.click()
    check("officer assigns an evaluator to a resident from the resident sheet", assign)
    def switch():
        expect(page.locator(".role-name")).to_have_text("Training Officer")
        expect(page.locator(".role-scope")).to_have_text("Whole department")
        page.locator(".role-btn").click()
        page.locator(".list-btn", has_text="Consultant / Evaluator").click()
        expect(page.locator(".role-name")).to_have_text("Consultant / Evaluator")
        expect(page.get_by_role("link", name="Department", exact=True)).to_have_count(0)
    check("a person with two roles switches workspace without a second account; active role and scope shown", switch)
    ctx.close()

    # ------------------------------------------------------------ officer on a phone: grid becomes cards
    ctx = browser.new_context(**PHONE)
    page = ctx.new_page()
    CURRENT[:] = [page]
    login(page, "to@demo.idh.test")
    page.evaluate("localStorage.setItem('idh-ws','officer')")
    def phone_grid():
        page.goto(BASE + "/#/o/dept"); page.reload()
        expect(page.locator(".grid-cards .card").first).to_be_visible()
        assert not page.locator("table.grid").is_visible(), "wide table shown on phone"
        no_horizontal_scroll(page, "officer grid phone")
        page.screenshot(path=str(OUT / "07-officer-grid-phone.png"), full_page=True)
    check("officer grid uses cards (no wide table) on a phone", phone_grid)
    ctx.close()

    browser.close()
    check("no uncaught JavaScript errors", lambda: (_ for _ in ()).throw(AssertionError("; ".join(errors))) if errors else None)

fails = [r for r in results if r[0] != "ok"]
print(f"\n{len(results) - len(fails)} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
