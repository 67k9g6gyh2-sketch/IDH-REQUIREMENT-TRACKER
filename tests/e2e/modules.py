#!/usr/bin/env python3
"""Browser test of the remaining modules on a phone viewport: reflection (write, autosave, submit, review, acknowledge),
learning contract (log, certify, reported vs certified), Form 18 survey set-up and answer (section E logic).

Usage: python3 -I tests/e2e/modules.py http://127.0.0.1:8787   (run on a freshly seeded database)
"""
import sys
from pathlib import Path
from playwright.sync_api import sync_playwright, expect

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8787"
PW = "Demo-Portfolio-2027!"
OUT = Path("e2e-output"); OUT.mkdir(exist_ok=True)
PHONE = {"viewport": {"width": 390, "height": 844}, "is_mobile": True, "has_touch": True, "device_scale_factor": 2}
results, errors = [], []


def check(label, fn, page):
    try:
        fn(); results.append(("ok", label)); print("ok", label, flush=True)
    except Exception as e:  # noqa: BLE001
        results.append(("FAIL", label)); print("FAIL", label, "—", " | ".join(str(e).splitlines()[:6])[:600], flush=True)
        page.screenshot(path=str(OUT / "FAILED-modules.png"), full_page=True)
        raise


def login(page, email):
    page.goto(BASE + "/#/login")
    page.get_by_label("Email").fill(email)
    page.locator("input[name=password]").fill(PW)
    page.get_by_role("button", name="Sign in").click()
    expect(page.locator(".topbar")).to_be_visible()


def logout(page):
    page.get_by_role("button", name="Sign out").click()
    expect(page.get_by_role("button", name="Sign in")).to_be_visible()


with sync_playwright() as p:
    b = p.chromium.launch()
    page = b.new_context(**PHONE).new_page()
    page.on("pageerror", lambda e: errors.append(str(e)))

    login(page, "res1@demo.idh.test")
    def write():
        page.goto(BASE + "/#/r/log")
        page.get_by_role("button", name="New reflection paper").click()
        page.locator("input[name=title]").fill("Family meeting in the ward")
        page.locator("textarea[name=paper]").fill("Last week I led a family meeting about goals of care. " * 4)
        expect(page.locator(".save-state")).to_contain_text("Saved", timeout=8000)
        page.screenshot(path=str(OUT / "10-reflection-phone.png"), full_page=True)
        page.get_by_role("button", name="Submit for review…").click()
        page.locator("label.radio-card", has_text="Dr. Carlo Reyes (DEMO)").click()
        page.get_by_role("button", name="Submit", exact=True).click()
        expect(page.locator(".row", has_text="Family meeting in the ward")).to_contain_text("With reviewer")
    check("resident writes a reflection (autosaved) and submits it to a reviewer", write, page)
    logout(page)

    login(page, "core@demo.idh.test")
    def review():
        page.goto(BASE + "/#/e/queue?tab=reviews")
        page.locator(".row", has_text="Dr. Ana Dela Cruz (DEMO)").get_by_role("link", name="Review").click()
        expect(page.get_by_text("Last week I led a family meeting")).to_be_visible()
        for i, choice in enumerate(["CONSISTENTLY observed", "OCCASIONALLY observed", "CONSISTENTLY observed", "CONSISTENTLY observed", "NOT observed"]):
            page.locator("#rev .item").nth(i).locator("label.pill", has_text=choice).click()
        page.locator('textarea[name="t:recommendations"]').fill("Make the plan time-bound.")
        page.locator("#attest").check()
        page.get_by_role("button", name="Sign review").click()
        expect(page.get_by_text("Review signed.")).to_be_visible()
    check("Training Core reviewer ticks the five components (no grade) and signs", review, page)
    logout(page)

    login(page, "res1@demo.idh.test")
    def ack():
        page.goto(BASE + "/#/r/log")
        page.locator(".row", has_text="Family meeting in the ward").get_by_role("link").click()
        expect(page.get_by_text("Make the plan time-bound.")).to_be_visible()
        page.get_by_role("button", name="Acknowledge receipt").click()
        expect(page.locator(".row", has_text="Family meeting in the ward")).to_contain_text("Reviewed")
    check("resident reads the reviewer's feedback and acknowledges", ack, page)
    logout(page)

    login(page, "res2@demo.idh.test")
    def contract():
        page.goto(BASE + "/#/r/log")
        page.get_by_role("button", name="Learning contract — Cardiology").click()
        expect(page.get_by_role("heading", name="Learning Contract — Cardiology")).to_be_visible()
        row = page.locator(".lc-row", has_text="Secondary Hypertension")
        expect(row).to_contain_text("Recommended minimum: 5")
        expect(row).to_contain_text("Unrecorded")
        row.get_by_role("button", name="Log").click()
        page.locator("input[name=ref]").fill("HTN-A1")
        page.locator(".sheet").get_by_role("button", name="Save").click()
        expect(row).to_contain_text("0/5 certified · 1 reported")
        row.get_by_role("button", name="Log").click()
        page.locator("label.pill", has_text="(X) Read only").click()
        page.locator(".sheet").get_by_role("button", name="Save").click()
        expect(row).to_contain_text("Read only")
        expect(row).to_contain_text("1 reported")
        page.screenshot(path=str(OUT / "11-contract-phone.png"), full_page=False)
    check("resident logs an encountered case and a read-only entry; reading is not counted", contract, page)
    logout(page)

    login(page, "consultant@demo.idh.test")
    def certify():
        page.goto(BASE + "/#/e/queue?tab=contracts")
        page.locator(".row", has_text="Dr. Ben Villanueva (DEMO)").get_by_role("link", name="Open").click()
        row = page.locator(".lc-row", has_text="Secondary Hypertension")
        row.locator("[data-cert]").check()
        page.get_by_role("button", name="Certify ticked entries").click()
        expect(row).to_contain_text("1/5 certified · 1 reported")
    check("assigned consultant certifies the entry (reported vs certified shown)", certify, page)
    logout(page)

    login(page, "to@demo.idh.test")
    def setup_msf():
        page.goto(BASE + "/#/msf")
        page.get_by_role("button", name="Set up MSF…").click()
        page.locator("select[name=template_code]").select_option("F18-MSF-FAC")
        page.locator("select[name=subject_id]").select_option(label="Dr. Carlo Reyes (DEMO)")
        page.locator("select[name=subject_capacity]").select_option("training_core")
        page.locator("input[name=period_label]").fill("Q4 2026")
        page.locator("input[name=closes_on]").fill("2027-01-15")
        page.locator("select[name=reviewer_id]").select_option(label="Dr. Celia Javier (DEMO)")
        page.locator("select[name=respondents]").select_option(label=["Dr. Ana Dela Cruz (DEMO)", "Dr. Ben Villanueva (DEMO)", "Dr. Cora Mendoza (DEMO)"])
        page.get_by_role("button", name="Create and invite").click()
        expect(page.get_by_text("MSF created and invitations sent.")).to_be_visible()
    check("Training Officer sets up Form 18 about a Training Core member with an independent reviewer", setup_msf, page)
    logout(page)

    login(page, "res1@demo.idh.test")
    def answer():
        page.goto(BASE + "/#/survey")
        expect(page.get_by_role("heading", name="MULTI-SOURCE FEEDBACK (MSF) FOR TRAINING CORE FACULTY, CHAIR AND TRAINING OFFICER")).to_be_visible()
        expect(page.get_by_text("Planner (specific for the Chair & Training Officer)")).to_have_count(0)
        expect(page.get_by_text("not anonymous", exact=False)).to_be_visible()
        page.locator('section[data-section="A"] .item').first.locator("label.pill", has_text="5").first.click()
        page.locator('section[data-section="A"] .item').nth(1).locator("label.pill", has_text="N/A").click()
        page.screenshot(path=str(OUT / "12-survey-phone.png"), full_page=False)
        page.get_by_role("button", name="Submit answers").click()
        expect(page.get_by_text("Thank you — answers submitted.")).to_be_visible()
        expect(page.get_by_text("No surveys are waiting for you.")).to_be_visible()
    check("respondent answers Form 18 (section E hidden for Training Core; N/A allowed; not called anonymous)", answer, page)
    logout(page)
    b.close()

if errors:
    print("FAIL uncaught JavaScript errors:", errors); results.append(("FAIL", "js errors"))
else:
    print("ok no uncaught JavaScript errors"); results.append(("ok", "no js errors"))
fails = [r for r in results if r[0] != "ok"]
print(f"\n{len(results) - len(fails)} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
