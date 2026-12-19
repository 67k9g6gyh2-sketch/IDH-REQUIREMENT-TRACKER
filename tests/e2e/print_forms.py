#!/usr/bin/env python3
"""Print-on-the-original-form test. Creates signed records of every printable form (tests/e2e/print_fixtures.sql),
opens each one's "PDF on the original form" page as the resident, saves a real PDF with Chromium, and checks with
pdfplumber that the values landed inside the boxes measured from the source PDF (layout.json).
PDFs and page images are written to e2e-output/print/.

Usage: python3 -I tests/e2e/print_forms.py http://127.0.0.1:8787 "-h 127.0.0.1 -p 54329 -U postgres -d portfolio_test"
"""
import json
import shlex
import subprocess
import sys
from pathlib import Path

import pdfplumber
from playwright.sync_api import sync_playwright, expect

BASE, PSQL = sys.argv[1], sys.argv[2]
OUT = Path("e2e-output/print"); OUT.mkdir(parents=True, exist_ok=True)
FORMS = Path("web/forms")
results = []

out = subprocess.run(["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1", "-f", "tests/e2e/print_fixtures.sql"] + shlex.split(PSQL),
                     capture_output=True, text=True)
if out.returncode:
    print(out.stderr); sys.exit(1)
records = dict(line.split("|") for line in out.stdout.split() if "|" in line)
print("fixtures:", ", ".join(sorted(records)))

# what must appear where: (template, layout key, expected text)
EXPECT = {
    "F05-MINICEX": [("comp:D1", "8.00"), ("score:D1.c", "9"), ("comp:D4", "7.50"), ("meta.resident", "Herrera")],
    "F06-CBD": [("comp:A", "8.00"), ("score:A.2", "9")],
    "F04-CONF": [("comp:A", "8.00"), ("text:topic", "Infective")],
    "F10-OMT": [("text:working_dx", "CAP-MR")],
    "F03-ORAL": [("text:topic_area", "kidney"), ("text:I.1.line1", "Pre-renal")],
    "F07-DOPS-M1": [("score:M1.1", "8"), ("score:M1.G1", "8")],
    "F07-DOPS-D2": [("score:DSK.1", "7")],
    "F09-SELF": [("text:tcf_feedback", "reading")],
    "LC-ER": [("lc.tally:T1.1", "4"), ("lc.tally:T1.1", "X"), ("lc.cert:T1.1", "3"), ("lc.tally:T2.1", "⊗"),
                  ("lc.goals", "Holter"), ("meta.resident", "Herrera")],
    "F11-REFLECT": [("text:recommendations", "time-bound"), ("choice:C.I", "✓", "CONSISTENTLY observed"), ("choice:C.V", "✓", "NOT observed")],
}


def check(label, cond, detail=""):
    results.append(cond)
    print(("ok " if cond else "FAIL ") + label + ("" if cond else f" — {detail}"), flush=True)


def word_in_box(pdf_path, layout, key, text, page_filter=None):
    fields = [f for f in layout["fields"] if f["k"] == key and (page_filter is None or page_filter(f))]
    with pdfplumber.open(pdf_path) as pdf:
        for f in fields:
            x0, top, x1, bottom = f["b"]
            for pg in pdf.pages:
                words = pg.extract_words(x_tolerance=1.5)
                hit = [w for w in words if text.lower() in w["text"].lower()
                       and x0 - 3 <= (w["x0"] + w["x1"]) / 2 <= x1 + 3 and top - 3 <= (w["top"] + w["bottom"]) / 2 <= bottom + 3]
                if hit:
                    return True
    return False


with sync_playwright() as p:
    b = p.chromium.launch()
    ctx = b.new_context(viewport={"width": 1280, "height": 900})
    page = ctx.new_page()
    errors = []
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.goto(BASE + "/#/login")
    page.get_by_label("Email").fill("res4@demo.idh.test")
    page.locator("input[name=password]").fill("Demo-Portfolio-2027!")
    page.get_by_role("button", name="Sign in").click()
    expect(page.locator(".topbar")).to_be_visible()
    for name, rid in sorted(records.items()):
        code = "F07-DOPS" if name.startswith("F07") else name
        mode = "contract=" if name.startswith("LC-") else "sub=" if name in ("F09-SELF", "F11-REFLECT") else "form="
        page.goto(BASE + "/print.html#" + mode + rid)
        page.reload()
        page.wait_for_selector("body[data-ready=true]", timeout=20000)
        pdf_path = OUT / f"{name}.pdf"
        page.pdf(path=str(pdf_path), prefer_css_page_size=True, print_background=True)
        layout = json.loads((FORMS / code / "layout.json").read_text())
        with pdfplumber.open(pdf_path) as pdf:
            n = len(pdf.pages)
            sizes = {(round(pg.width), round(pg.height)) for pg in pdf.pages}
        expected_pages = {"F07-DOPS-M1": 2, "F07-DOPS-D2": 1, "F11-REFLECT": 2}.get(name, len(layout["pages"]))
        src_sizes = {(round(pg["w"]), round(pg["h"])) for pg in layout["pages"]}
        check(f"{name}: PDF has exactly {expected_pages} page(s), each the source PDF's size {sorted(sizes)}",
              n == expected_pages and sizes <= src_sizes | {(612, 792)}, f"{n} pages, sizes {sizes}, source {src_sizes}")
        for key, text, *val in EXPECT.get(name, []):
            flt = (lambda f, v=val[0]: f.get("v") == v) if val else None
            check(f"{name}: '{text}' printed inside the form's box for {key}{' = ' + val[0] if val else ''}", word_in_box(pdf_path, layout, key, text, flt))
        subprocess.run(["pdftoppm", "-r", "70", "-png", "-f", "1", "-l", "2", str(pdf_path), str(OUT / name)], check=True)
    # on a phone the form pages are scaled to the screen width (no sideways scrolling) and the print button is visible
    ph = b.new_context(viewport={"width": 390, "height": 844}, is_mobile=True, has_touch=True, device_scale_factor=2,
                       storage_state=ctx.storage_state())
    pp = ph.new_page()
    pp.goto(BASE + "/print.html#form=" + records["F05-MINICEX"])
    pp.wait_for_selector("body[data-ready=true]", timeout=20000)
    sw = pp.evaluate("document.documentElement.scrollWidth - document.documentElement.clientWidth")
    check("phone: the filled form fits the screen width (no sideways scrolling)", sw <= 1, f"{sw}px")
    check("phone: 'Print / Save as PDF' button is shown", pp.get_by_role("button", name="Print / Save as PDF").is_visible())
    pp.screenshot(path=str(OUT / "phone-minicex.png"), full_page=False)
    b.close()
    check("no uncaught JavaScript errors while printing", not errors, "; ".join(errors))

print(f"\n{sum(results)} passed, {len(results) - sum(results)} failed")
sys.exit(0 if all(results) else 1)
