#!/usr/bin/env python3
"""Build "print on the original form" layouts: each source PDF page becomes a background image, and every answer
field gets a position (in PDF points) measured from the PDF itself (table cells, label positions). The app then prints
the signed scores, ticks, circles and feedback on top, so the result looks like the paper form filled in.

Output: web/forms/<TEMPLATE>/p<N>.png and web/forms/<TEMPLATE>/layout.json
Usage:  python3 -I scripts/build_print_layouts.py <repo root>
"""
import json
import re
import subprocess
import sys
from pathlib import Path

import pdfplumber
from PIL import Image

ROOT = Path(sys.argv[1])
PDF = ROOT / "sources/pdf"
OUT = ROOT / "web/forms"
DPI = 150
RIGHT = 575  # right text margin (pt) on these forms


def norm(s):
    return re.sub(r"[^a-z0-9]", "", s.lower())


class Pg:
    def __init__(self, page, idx):
        self.p, self.i, self.w, self.h = page, idx, float(page.width), float(page.height)
        ws = page.extract_words(x_tolerance=1.5, y_tolerance=2)
        ws.sort(key=lambda w: (round(w["top"]), w["x0"]))
        lines = []
        for w in ws:
            if lines and abs(lines[-1][0]["top"] - w["top"]) < 2.5:
                lines[-1].append(w)
            else:
                lines.append([w])
        self.lines = [sorted(l, key=lambda w: w["x0"]) for l in lines]
        self._tables = None
        self.src = str(Path(page.pdf.stream.name).resolve())

    def poppler_words(self):
        if not hasattr(self, "_pw"):
            html = subprocess.run(["pdftotext", "-f", str(self.i + 1), "-l", str(self.i + 1), "-bbox", self.src, "-"],
                                  capture_output=True, text=True, check=True).stdout
            self._pw = [{"x0": float(a), "top": float(b), "x1": float(c), "bottom": float(d), "text": t}
                        for a, b, c, d, t in re.findall(r'<word xMin="([\d.]+)" yMin="([\d.]+)" xMax="([\d.]+)" yMax="([\d.]+)">([^<]*)</word>', html)]
        return self._pw

    def numbered_rows(self, table, col, count):
        """Grid row of each printed item number 1..count (number words in the left margin of the table)."""
        x0 = table["bbox"][0]
        out = {}
        for w in self.poppler_words():
            m = re.fullmatch(r"(\d{1,2})\.", w["text"])
            if not m or not (x0 - 2 <= w["x0"] <= x0 + 30):
                continue
            n, cy = int(m.group(1)), (w["top"] + w["bottom"]) / 2
            if n > count or n in out:
                continue
            for r in table["rows"]:
                c = r["cells"][col]
                if c and c[1] <= cy <= c[3]:
                    out[n] = r
                    break
        return out

    def find_all(self, phrase, after=-1, before=1e9):
        target, out = norm(phrase), []
        for line in self.lines:
            if not (after < line[0]["top"] < before):
                continue
            joined, owner = "", []
            for wi, w in enumerate(line):
                n = norm(w["text"])
                joined += n
                owner += [wi] * len(n)
            start = 0
            while True:
                k = joined.find(target, start)
                if k < 0 or not target:
                    break
                a, b = line[owner[k]], line[owner[k + len(target) - 1]]
                x1 = b["x1"]
                if "_" in b["text"]:  # a label printed with its blank line ("Feedbacks:_____"): end at the first underscore
                    x1 = b["x0"] + (b["x1"] - b["x0"]) * b["text"].index("_") / len(b["text"])
                out.append({"x0": a["x0"], "x1": x1, "top": min(w["top"] for w in line), "bottom": max(w["bottom"] for w in line)})
                start = k + 1
        return out

    def find(self, phrase, nth=0, after=-1, before=1e9):
        r = self.find_all(phrase, after, before)
        if len(r) <= nth:
            raise LookupError(f"page {self.i + 1}: '{phrase}' (#{nth}) not found")
        return r[nth]

    def tables(self):
        if self._tables is None:
            self._tables = []
            for t in sorted(self.p.find_tables(), key=lambda t: t.bbox[1]):
                rows = []
                for r in t.rows:
                    texts = []
                    for c in r.cells:
                        texts.append("" if c is None else (self.p.crop(c).extract_text(x_tolerance=1.5) or "").replace("\n", " ").strip())
                    rows.append({"cells": [None if c is None else [round(v, 1) for v in c] for c in r.cells], "texts": texts})
                self._tables.append({"bbox": [round(v, 1) for v in t.bbox], "rows": rows})
        return self._tables


def box(x0, top, x1, bottom):
    return [round(x0, 1), round(top, 1), round(x1, 1), round(bottom, 1)]


class Layout:
    def __init__(self, code, pdf_name, pages=None):
        self.code, self.fields, self.pages = code, [], []
        self.pdf = pdfplumber.open(PDF / pdf_name)
        self.src = pdf_name
        self.page_idx = list(range(len(self.pdf.pages))) if pages is None else pages
        self.pg = {i: Pg(self.pdf.pages[i], i) for i in self.page_idx}

    def text(self, key, p, b, size=9, align="left", lines=1):
        self.fields.append({"t": "text", "k": key, "p": p, "b": box(*b), "fs": size, "al": align, "ml": lines})

    def mark(self, kind, key, value, p, b):
        self.fields.append({"t": kind, "k": key, "v": value, "p": p, "b": box(*b)})

    def after_label(self, key, pg, phrase, nth=0, until=None, until_nth=0, right=RIGHT, size=9.5, after=-1):
        a = pg.find(phrase, nth, after)
        x1 = pg.find(until, until_nth, a["top"] - 3, a["top"] + 3)["x0"] - 6 if until else right
        self.text(key, pg.i, (a["x1"] + 3, a["top"] - 2.5, x1, a["bottom"] + 1.5), size)
        return a

    def region(self, key, pg, top, bottom, x0=36, x1=RIGHT, size=9):
        self.text(key, pg.i, (x0, top, x1, bottom), size, lines=0)

    def tick_before(self, key, value, pg, phrase, nth=0):
        a = pg.find(phrase, nth)
        self.mark("tick", key, value, pg.i, (a["x0"] - 14, a["top"] - 2, a["x0"] - 2, a["bottom"] + 1))

    def write(self):
        d = OUT / self.code
        d.mkdir(parents=True, exist_ok=True)
        for old in d.glob("p*.png"):
            old.unlink()
        for n, i in enumerate(self.page_idx, start=1):
            stem = d / f"tmp{n}"
            subprocess.run(["pdftoppm", "-r", str(DPI), "-png", "-singlefile", "-f", str(i + 1), "-l", str(i + 1),
                            str(PDF / self.src), str(stem)], check=True)
            im = Image.open(f"{stem}.png").convert("RGB").quantize(colors=32)
            im.save(d / f"p{n}.png")
            Path(f"{stem}.png").unlink()
            pg = self.pdf.pages[i]
            self.pages.append({"img": f"p{n}.png", "w": float(pg.width), "h": float(pg.height), "src_page": i + 1,
                               "when": getattr(self, "page_when", {}).get(i)})
        remap = {i: n for n, i in enumerate(self.page_idx)}
        for f in self.fields:
            f["p"] = remap[f["p"]]
        (d / "layout.json").write_text(json.dumps({"template": self.code, "source_file": self.src, "pages": self.pages,
                                                   "fields": self.fields}, indent=0))
        return len(self.pages), len(self.fields)


def header(L, pg, area=True, typ=True, topic=None):
    L.after_label("meta.resident", pg, "NAME:", until="YEARLEVEL:")
    L.after_label("meta.year_level", pg, "YEARLEVEL:", until="Date:")
    a = pg.find("YEARLEVEL:")
    L.after_label("meta.date", pg, "Date:", after=a["top"] - 3)
    if typ:
        L.tick_before("type", "formative", pg, "Formative Evaluation")
        L.tick_before("type", "summative", pg, "Summative Evaluation")
    if area:
        L.after_label("meta.area", pg, "Area of Rotation:", right=RIGHT)
    if topic:
        L.after_label(topic[0], pg, topic[1])


def score_table(L, pg, table, keys, score_col="Score", fb_col=None, fb_prefix=None, numbered=False):
    """Rows of `table` whose first cell has text are matched in order to `keys`; writes into the Score (and Feedback) cells."""
    head = table["rows"][0]["texts"]
    sc = next(i for i, t in enumerate(head) if norm(t) == norm(score_col))
    fc = next((i for i, t in enumerate(head) if fb_col and norm(t).startswith(norm(fb_col))), None)
    rows = [r for r in table["rows"][1:] if r["cells"][sc] is not None]
    if numbered:
        # match by the printed item number, so wrapped rows cannot shift the alignment
        by_no = {}
        for r in table["rows"][1:]:
            m = re.search(r"(?:^|\s)(\d{1,2})\.\s", r["texts"][0] or "")
            if m and r["cells"][sc] is not None and int(m.group(1)) not in by_no:
                by_no[int(m.group(1))] = r
        rows = [by_no.get(n) for n in range(1, len(keys) + 1)]
    for key, r in zip(keys, rows):
        if r is None:
            continue
        if key is None:
            continue
        L.text(key, pg.i, r["cells"][sc], 10, "center")
        if fc is not None and r["cells"][fc] is not None and fb_prefix is not None:
            k = key.split(":", 1)[1]
            L.text(f"text:{k}.{fb_prefix}", pg.i, r["cells"][fc], 7, lines=0)
    return rows


def sig_above(L, pg, key, phrase, nth=0, width=170):
    a = pg.find(phrase, nth)
    L.text(key, pg.i, (a["x0"] - 10, a["top"] - 16, max(a["x1"] + 30, a["x0"] + width), a["top"] - 2), 8.5)


# ---------------------------------------------------------------- per form
def f05():
    L = Layout("F05-MINICEX", "PCP_OBE_Form_05_CBTP_MINICEX_RTP-ACC_2020a.pdf")
    pg = L.pg[0]
    header(L, pg)
    for n, t in enumerate(pg.tables()[:4], start=1):
        score_table(L, pg, t, [f"score:D{n}.{c}" for c in "abcd"] + [f"comp:D{n}"])
        fb = pg.find("Feedback:", n - 1)
        ev = pg.find("Evaluator’s Name/Signature/Date:", n - 1)
        L.text(f"text:D{n}.feedback", 0, (fb["x1"] + 4, fb["top"] - 2, RIGHT, ev["top"] - 2), 8, lines=0)
        L.after_label("sig:evaluator", pg, "Evaluator’s Name/Signature/Date:", n - 1, until="Resident’s", size=8)
        L.after_label("sig:resident", pg, "Resident’s Name/Signature/Date:", n - 1, size=8)
    return L


def f06():
    L = Layout("F06-CBD", "PCP_OBE_Form_06_CBTP_CBD_RTP-ACC_2020.pdf")
    pg = L.pg[0]
    header(L, pg)
    t = next(t for t in pg.tables() if any(norm(x) == "score" for x in t["rows"][0]["texts"]))
    score_table(L, pg, t, [f"score:A.{i}" for i in range(1, 11)], fb_col="Feedback", fb_prefix="feedback", numbered=True)
    total = next(r for r in t["rows"] if norm(r["texts"][0]).startswith("totalscore"))
    L.text("comp:A", 0, total["cells"][next(i for i, x in enumerate(t["rows"][0]["texts"]) if norm(x) == "score")], 10, "center")
    L.after_label("comp:A", pg, "Over-all Score / Performance:", size=10)
    fb = pg.find("Over-all Feedbacks:")
    ev = pg.find("Evaluator: Name and Signature (Date)")
    L.text("text:overall_feedback", 0, (fb["x1"] + 3, fb["top"] - 2, RIGHT, ev["top"] - 4), 8, lines=0)
    L.after_label("sig:evaluator", pg, "Evaluator: Name and Signature (Date)", until="Resident’s Signature:", size=8)
    L.after_label("sig:resident", pg, "Resident’s Signature:", size=8)
    return L


def f04():
    L = Layout("F04-CONF", "PCP_OBE_Form_04_CBTP_GR_CMC_M0M_RTP-ACC_2020.pdf")
    pg = L.pg[0]
    header(L, pg, area=False, topic=("text:topic", "TOPIC:"))
    t = next(t for t in pg.tables() if any(norm(x) == "score" for x in t["rows"][0]["texts"]))
    # the text layer of this PDF is offset from its grid, so rows are matched in order (10 items, then the total row)
    score_table(L, pg, t, [f"score:A.{i}" for i in range(1, 11)] + ["comp:A"], fb_col="Feedback", fb_prefix="feedback")
    L.after_label("comp:A", pg, "Over-all Score / Performance:", size=10)
    fb = pg.find("Over-all Feedbacks:")
    ev = pg.find("EVALUATOR: Name and Signature (Date)")
    L.text("text:overall_feedback", 0, (fb["x1"] + 3, fb["top"] - 2, RIGHT, ev["top"] - 3), 8, lines=0)
    L.after_label("sig:evaluator", pg, "EVALUATOR: Name and Signature (Date)", size=8)
    return L


def f10():
    L = Layout("F10-OMT", "PCP_OBE_Form_10_CBTP_ONEMINUTE_RTP-ACC_2020.pdf")
    pg = L.pg[0]
    header(L, pg, area=False, typ=False)
    heads = [("text:background", "Background history:", None), ("text:working_dx", "Working Diagnosis / Impression:", None),
             ("text:commitment", "1. Get a commitment:", "What do you think is going on here?"),
             ("text:evidence", "2. Probe for supporting evidence:", "What led you to that conclusion?"),
             ("text:principles", "3. Teach general rules and principles:", None),
             ("text:reinforce", "4. Reinforce what was right:", None), ("text:correct", "5. Correct mistakes:", None)]
    found = []
    for key, label, q in heads:
        hits = pg.find_all(label)
        a = hits[-1]                       # the first occurrence is the component list at the top
        start = pg.find_all(q, after=a["top"])[0] if q else a
        found.append((key, a, start))
    ev = pg.find("Evaluator: Name and Signature (Date)")
    for n, (key, a, start) in enumerate(found):
        nxt = found[n + 1][1]["top"] if n + 1 < len(found) else ev["top"]
        if key in ("text:background", "text:working_dx"):
            L.text(key, 0, (a["x1"] + 4, a["top"] - 2, RIGHT, nxt - 3), 8.5, lines=0)
        else:
            L.text(key, 0, (a["x0"] + 34, start["bottom"] + 1, RIGHT, nxt - 3), 8.5, lines=0)
    L.after_label("sig:evaluator", pg, "Evaluator: Name and Signature (Date)", until="Resident’s Signature:", size=8)
    L.after_label("sig:resident", pg, "Resident’s Signature:", size=8)
    return L


def f11():
    L = Layout("F11-REFLECT", "PCP_OBE_Form_11_CBTP_Reflection_RTP-ACC_2020.pdf")
    pg = L.pg[0]
    header(L, pg, area=False, typ=False)
    t = next(t for t in pg.tables() if any("COMPONENTS" in " ".join(r["texts"]).upper() for r in t["rows"]))
    hdr = next(r for r in t["rows"] if any("CONSISTENTLY" in x.upper() for x in r["texts"]) and any("NOT" in x.upper() for x in r["texts"]))
    colx = {}
    for v, word in (("CONSISTENTLY observed", "CONSISTENTLY"), ("OCCASIONALLY observed", "OCCASIONALLY"), ("NOT observed", "NOT")):
        i = next(i for i, x in enumerate(hdr["texts"]) if word in x.upper().split() + [x.upper().split()[-1] if x.split() else ""] and hdr["cells"][i])
        colx[v] = (hdr["cells"][i][0], hdr["cells"][i][2])
    rows = [r for r in t["rows"] if r["cells"][0] and re.match(r"^(I|II|III|IV|V)\. ", r["texts"][0] or "")]
    for key, r in zip(["I", "II", "III", "IV", "V"], rows):
        top, bottom = r["cells"][0][1], r["cells"][0][3]
        for v, (x0, x1) in colx.items():
            L.mark("check", f"choice:C.{key}", v, 0, (x0, top, x1, bottom))
    qs = [("text:clearly_stated", "Were the experience and thoughts clearly stated?"),
          ("text:components_described", "Which of the components listed are well described?"),
          ("text:plans_realistic", "Are the plans for future behavior realistic, achievable, and timebound?"),
          ("text:recommendations", "Recommendations:")]
    pos = [(k, pg.find(q)) for k, q in qs]
    end = pg.find("Evaluator’s Name/Signature/Date")["top"] - 30
    for n, (k, a) in enumerate(pos):
        nxt = pos[n + 1][1]["top"] if n + 1 < len(pos) else end
        L.text(k, 0, (40, a["bottom"] + 2, RIGHT - 10, nxt - 3), 8.5, lines=0)
    sig_above(L, pg, "sig:evaluator", "Evaluator’s Name/Signature/Date")
    sig_above(L, pg, "sig:resident", "Resident’s name/Signature/Date")
    return L


def f09():
    L = Layout("F09-SELF", "PCP_OBE_Form_09_CBTP_SelfAssessment_RTP_ACC_2020.pdf")
    pg = L.pg[0]
    header(L, pg, area=False, typ=False)
    d = json.loads((ROOT / "data/templates/forms/F09-SELF.json").read_text())
    # each item's printed 1–5 sit on the item's own line (right side); circle the chosen one
    cursor = -1
    for sec in d["sections"]:
        sec_top = pg.find(sec["title"], after=cursor)["top"]
        cursor = sec_top
        for it in sec["items"]:
            words = it["text"].split()
            phrase = " ".join(words[:6]) if len(words) > 1 else it["text"]
            try:
                a = pg.find(phrase, after=cursor - 1)
            except LookupError:
                print("  F09: no line for", sec["key"], it["key"], it["text"][:40])
                continue
            cursor = a["top"]
            line = next(l for l in pg.lines if abs(l[0]["top"] - a["top"]) < 3)
            nums = {w["text"]: w for w in line if w["x0"] > 400 and re.fullmatch(r"[1-5]", w["text"])}
            if len(nums) != 5:
                print("  F09: numbers not found on line for", sec["key"], it["key"])
                continue
            for v in "12345":
                w = nums[v]
                L.mark("circle", f"score:{sec['key']}.{it['key']}", v, 0, (w["x0"] - 2.5, w["top"] - 1.5, w["x1"] + 2.5, w["bottom"] + 1.5))
    qs = [("text:sum_up", "How would you sum-up your performance"), ("text:compare", "Compare your performance with other rotations"),
          ("text:improve", "How else do you think you can improve"), ("text:tcf_feedback", "Feedback of discussion with training core faculty:")]
    pos = [(k, pg.find(q)) for k, q in qs]
    end = pg.find("Resident’s name/Signature/Date")["top"] - 20
    for n, (k, a) in enumerate(pos):
        nxt = pos[n + 1][1]["top"] if n + 1 < len(pos) else end
        L.text(k, 0, (40, a["bottom"] + 1, RIGHT - 30, nxt - 2), 7.5, lines=0)
    sig_above(L, pg, "sig:resident", "Resident’s name/Signature/Date")
    sig_above(L, pg, "sig:reviewer", "Training Core Faculty Name/Signature/ Date")
    return L


def f03():
    L = Layout("F03-ORAL", "PCP_OBE_Form_03_CBTP_ORAL_RTP-ACC_2020.pdf")
    pg = L.pg[0]
    header(L, pg, area=False, typ=False, topic=("text:topic_area", "TOPIC / AREA:"))
    d = json.loads((ROOT / "data/templates/forms/F03-ORAL.json").read_text())
    t = max(pg.tables(), key=lambda t: len(t["rows"]))
    head = next(r for r in t["rows"] if any(norm(x) == "agree" for x in r["texts"]))
    ai = next(i for i, x in enumerate(head["texts"]) if norm(x) == "agree")
    di = next(i for i, x in enumerate(head["texts"]) if norm(x) == "disagree")
    ci = next(i for i, x in enumerate(head["texts"]) if norm(x).startswith("comments"))
    xs = {"agree": head["cells"][ai], "disagree": head["cells"][di], "comment": head["cells"][ci]}
    score_lines = pg.find_all("Score:")
    qlist = [q for s in d["sections"] for q in s["questions"]]
    cursor = -1
    for q in qlist:
        a = pg.find(q["text"][:45], after=cursor)
        cursor = a["top"]
        lines = [l for l in pg.lines if l[0]["top"] > a["top"] + 1 and re.fullmatch(r"\d\.", l[0]["text"])][:q["answer_lines"]]
        nxt_score = next((s for s in score_lines if s["top"] > a["top"]), None)
        for n, l in enumerate(lines, start=1):
            if nxt_score and l[0]["top"] > nxt_score["top"]:
                break
            k = f"{q['key']}.line{n}"
            L.text(f"text:{k}", 0, (l[0]["x1"] + 3, l[0]["top"] - 2, xs["agree"][0] - 2, l[0]["bottom"] + 1), 8)
            L.mark("check", f"agree:{k}", "Agree", 0, (xs["agree"][0], l[0]["top"] - 2, xs["agree"][2], l[0]["bottom"] + 1))
            L.mark("check", f"agree:{k}", "Disagree", 0, (xs["disagree"][0], l[0]["top"] - 2, xs["disagree"][2], l[0]["bottom"] + 1))
        if q["answer_lines"] == 0:  # single answer: written on the question's own line, after the question
            L.text(f"text:{q['key']}.line1", 0, (a["x1"] + 6, a["top"] - 1, xs["agree"][0] - 2, a["bottom"] + 1), 8)
        if nxt_score:
            L.text(f"text:{q['key']}.comment", 0, (xs["comment"][0] + 2, a["top"], xs["comment"][2] - 2, nxt_score["top"] - 1), 7, lines=0)
            if q["key"] in d["score_points"]:
                line = next(l for l in pg.lines if abs(l[0]["top"] - nxt_score["top"]) < 2.5)
                for w in line:
                    if re.fullmatch(r"\d{1,2}", w["text"]):
                        L.mark("circle", f"score:{q['key']}", w["text"], 0, (w["x0"] - 3, w["top"] - 2, w["x1"] + 3, w["bottom"] + 2))
                score_lines = [s for s in score_lines if s is not nxt_score]
    for key, label in [("text:performed_well", "1. Which dimension/s did the resident perform well?"), ("text:needs_improvement", "2. Which dimension/s need improvement?")]:
        a = pg.find(label)
        L.text(key, 0, (60, a["bottom"] + 1, RIGHT - 20, a["bottom"] + 26), 8, lines=0)
    sig_above(L, pg, "sig:evaluator", "Evaluator’s Name/Signature/Date")
    sig_above(L, pg, "sig:resident", "Resident’s name/Signature/Date")
    return L


def f07():
    L = Layout("F07-DOPS", "PCP_OBE_Form_07_CBTP_DOPS_RTP-ACC_2020a.pdf", pages=list(range(1, 11)))
    d = json.loads((ROOT / "data/templates/forms/F07-DOPS.json").read_text())
    for i, pg in L.pg.items():
        txt = " ".join(w["text"] for l in pg.lines for w in l)
        start = len(L.fields)
        header(L, pg, area=False)
        st = pg.find("Summative Evaluation")
        L.text("dops.assist", i, (360, st["top"] - 2, RIGHT, st["bottom"] + 2), 8)
        if "General assessment for DOPS" in txt:
            when = {"category": "mandatory"}
            t = next(t for t in pg.tables() if any(norm(x) == "ngt" for r in t["rows"][:2] for x in r["texts"]))
            hdr = next(r for r in t["rows"] if any(norm(x) == "ngt" for x in r["texts"]))
            skill_cols = [i2 for i2, x in enumerate(hdr["texts"]) if x.strip() and hdr["cells"][i2] and i2 > 0]
            # grid rows between the header and the signature row are items 1–10 in order (this PDF's text layer is offset)
            hi = t["rows"].index(hdr)
            sig_i = next(j for j, r in enumerate(t["rows"]) if j > hi and norm(r["texts"][0]).startswith("signatureofassessor"))
            item_rows = [r for r in t["rows"][hi + 1:sig_i] if r["cells"][skill_cols[0]]]
            if len(item_rows) != 10:
                raise RuntimeError(f"DOPS general page: expected 10 item rows, found {len(item_rows)}")
            sig_row = t["rows"][sig_i]
            fb_row = next(r for r in t["rows"] if norm(r["texts"][0]).startswith("feedback"))
            for k, col in enumerate(skill_cols, start=1):
                for n, r in enumerate(item_rows, start=1):
                    L.fields.append({"t": "text", "k": f"score:M{k}.G{n}", "p": i, "b": r["cells"][col], "fs": 9, "al": "center", "ml": 1})
                L.fields.append({"t": "text", "k": "sig:initials", "p": i, "b": sig_row["cells"][col], "fs": 6, "al": "center", "ml": 0, "when": {"skill": f"M{k}"}})
            for f in L.fields[start:]:
                if f["k"].startswith("score:M"):
                    f["when"] = {"skill": f["k"].split(":")[1].split(".")[0]}
            fb_cells = [c for c in fb_row["cells"] if c]
            L.text("text:feedback", i, (fb_cells[0][0] + 50, fb_cells[0][1] + 1, fb_cells[-1][2] - 2, fb_cells[0][3] - 1), 8, lines=0)
        elif "Desirable skills (has 2 levels" in txt:
            when = {"category": "desirable"}
            for sk in d["skills"]:
                if sk["category"] == "desirable":
                    a = pg.find(sk["title"][:22])
                    L.mark("circle", "skill", sk["key"], i, (a["x0"] - 4, a["top"] - 2, a["x1"] + 4, a["bottom"] + 2))
            t = next(t for t in pg.tables() if any(norm(x) == "score" for x in t["rows"][0]["texts"]))
            score_table(L, pg, t, [f"score:DSK.{n}" for n in range(1, 11)], fb_col="Remarks", fb_prefix="feedback", numbered=True)
            fb_row = next(r for r in t["rows"] if norm(r["texts"][0]).startswith("feedback"))
            c0 = fb_row["cells"][0]
            L.text("text:feedback", i, (c0[0] + 50, c0[1] + 1, t["bbox"][2] - 2, c0[3] - 1), 8, lines=0)
        else:
            m = re.search(r"\b([1-8])\) ", txt)
            skill = f"M{m.group(1)}"
            when = {"skill": skill}
            t = next(t for t in pg.tables() if any(norm(x) == "score" for x in t["rows"][0]["texts"]))
            n_steps = len(next(k for k in d["skills"] if k["key"] == skill)["items"]) - 10
            # one grid row per step, in order, then the "Signature of Assessor / Date" row (text layer is offset from the grid)
            head = t["rows"][0]["texts"]
            sc = next(j for j, x in enumerate(head) if norm(x) == "score")
            fc = next(j for j, x in enumerate(head) if norm(x).startswith("feedback"))
            by_no = pg.numbered_rows(t, sc, n_steps)
            missing = [n for n in range(1, n_steps + 1) if n not in by_no]
            if missing:
                raise RuntimeError(f"DOPS {skill}: no grid row for steps {missing}")
            for n, r in by_no.items():
                L.text(f"score:{skill}.{n}", i, r["cells"][sc], 10, "center")
                L.text(f"text:{skill}.{n}.feedback", i, r["cells"][fc], 6.5, lines=0)
            last = t["rows"][-1]["cells"]
            first = next(c for c in last if c)
            L.text("sig:evaluator_short", i, (first[0] + 110, first[1] + 1, last[sc][0] - 4 if last[sc] else 470, first[3] - 1), 7)
        sig_above(L, pg, "sig:evaluator", "Evaluator’s Name/Signature/Date")
        sig_above(L, pg, "sig:resident", "Resident’s name")
        for f in L.fields[start:]:
            f.setdefault("when", when)
        L.page_when = getattr(L, "page_when", {})
        L.page_when[i] = when
    return L


# ---------------------------------------------------------------- learning contracts (Form 13)
def contract(code, stem):
    sys.path.insert(0, str(ROOT / "scripts"))
    import extract_contracts as X
    L = Layout(code, f"{stem}.pdf")
    doc = json.loads((ROOT / f"data/templates/contracts/{code}.json").read_text())
    # walk the tables exactly as the extractor did, so row keys T<n>.<r> line up with the stored template
    t_no, last = 0, None
    for i, pg in L.pg.items():
        page = L.pdf.pages[i]
        for t in sorted(page.find_tables(), key=lambda t: t.bbox[1]):
            rows = t.extract()
            if rows and X.is_case_header(rows[0]):
                lay = X.header_layout(rows[0]); last = lay; body = list(zip(rows[1:], t.rows[1:]))
            elif rows and last and len(rows[0]) >= 4 and not any(w in X.clean(c).lower() for r in rows[:2] for c in r for w in ("monday", "week", "friday")):
                lay = last if last["ncols"] == len(rows[0]) else None; body = list(zip(rows, t.rows))
            else:
                last = None
                continue
            t_no += 1
            r_no = 0
            for cells_txt, rr in body:
                if not any(X.clean(c) for c in cells_txt):
                    continue
                r_no += 1
                key = f"T{t_no}.{r_no}"
                cells = rr.cells
                if lay:
                    tally, cert = cells[lay["tally_idx"]], cells[-1]
                else:  # inferred continuation layout: the last two columns
                    tally, cert = cells[-2], cells[-1]
                if tally:
                    L.text(f"lc.tally:{key}", i, tally, 8.5, "center")
                if cert and cert != tally:
                    L.text(f"lc.cert:{key}", i, cert, 7, "center", lines=0)
    # header
    for i, pg in L.pg.items():
        name_hits = pg.find_all("Name of Resident:") or [a for a in pg.find_all("NAME:") if "YEARLEVEL" in norm(" ".join(
            w["text"] for l in pg.lines if abs(l[0]["top"] - a["top"]) < 3 for w in l)).upper()]
        for a in name_hits[:1]:
            yl = pg.find_all("YEARLEVEL:", after=a["top"] - 3, before=a["top"] + 3)
            L.text("meta.resident", i, (a["x1"] + 3, a["top"] - 2.5, (yl[0]["x0"] - 6) if yl else min(a["x1"] + 230, RIGHT), a["bottom"] + 1.5), 9.5)
        for label in ("Section Head:", "Section Chief:"):
            for a in pg.find_all(label)[:1]:
                L.text("lc.head", i, (a["x1"] + 3, a["top"] - 2.5, min(a["x1"] + 230, RIGHT), a["bottom"] + 1.5), 9.5)
        for a in pg.find_all("Inclusive dates of rotation:")[:1]:
            L.text("meta.inclusive", i, (a["x1"] + 3, a["top"] - 2.5, min(a["x1"] + 230, RIGHT), a["bottom"] + 1.5), 9.5)
        for a in pg.find_all("YEARLEVEL:"):
            L.text("meta.year_level", i, (a["x1"] + 3, a["top"] - 2.5, a["x1"] + 60, a["bottom"] + 1.5), 9.5)
    # additional goals, discussion dates and signers
    for i, pg in L.pg.items():
        for a in pg.find_all("Additional cases, topics and procedures"):
            nxt = pg.find_all("Date of initial discussion", after=a["top"])
            bottom = nxt[0]["top"] - 3 if nxt else a["bottom"] + 40
            L.text("lc.goals", i, (a["x0"], a["bottom"] + 2, RIGHT, bottom), 8.5, lines=0)
        for stage, phrase in (("initial", "Date of initial discussion of this learning contract"), ("final", "Date of final discussion / assessment / feedback / completion of learning contract")):
            for a in pg.find_all(phrase):
                L.text(f"lc.date:{stage}", i, (a["x1"] + 4, a["top"] - 2.5, a["x1"] + 120, a["bottom"] + 1.5), 9)
                signers = next(s["signers"] for s in doc["signoffs"] if s["stage"] == stage)
                for slot, label in enumerate(signers, start=1):
                    hits = pg.find_all(label, after=a["top"], before=a["top"] + 90)
                    if hits:
                        h = hits[0]
                        L.text(f"lc.sign:{stage}:{slot}", i, (h["x0"] - 25, h["top"] - 15, h["x1"] + 25, h["top"] - 1), 7.5, "center")
    return L


def main():
    builders = [f05, f06, f04, f10, f11, f09, f03, f07]
    summary = {}
    sys.path.insert(0, str(ROOT / "scripts"))
    import extract_contracts as X
    builders += [(lambda c=c, st=st: contract(c, st)) for c, (st, *_rest) in X.CONTRACTS.items()]
    for b in builders:
        L = b()
        n_pages, n_fields = L.write()
        summary[L.code] = (n_pages, n_fields)
        print(f"{L.code}: {n_pages} page(s), {n_fields} fields")
    (OUT / "index.json").write_text(json.dumps(sorted(summary)))


if __name__ == "__main__":
    main()
