#!/usr/bin/env python3
"""Extract the Form 13 learning contracts into structured, reviewable JSON.

Every word of the source is kept: text between tables is stored as ordered text blocks, case tables become
structured rows (number, label, recommended minimum), any other table (weekly schedules) is kept cell by cell.
Rows whose label had to be stitched from several PDF cells, rows without a minimum, and continuation tables
are flagged for human review instead of being silently trusted.

Usage: python3 -I scripts/extract_contracts.py <pdf_dir> <out_dir>
"""
import json
import re
import sys
from pathlib import Path

import pdfplumber

CONTRACTS = {
    # code: (filename stem, display title, edition, scope)
    "LC-APC": ("PCP_OBE_Form_13_LC_ADULT_PRIMARY_CARE_2020", "Adult Primary Care Practice", "2020", "general"),
    "LC-ER": ("PCP_OBE_Form_13_LC_EMERGENCY_ROOM_2024", "Emergency Room", "2024", "general"),
    "LC-GER": ("PCP_OBE_Form_13_LC_GERIATRIC_2020", "Geriatrics", "2020", "general"),
    "LC-ICU": ("PCP_OBE_Form_13_LC_ICU_2024", "Intensive Care Unit", "2024", "general"),
    "LC-MRA": ("PCP_OBE_Form_13_LC_MEDICAL_RISK_ASSESSMENT_2020", "Medical Risk Assessment", "2020", "general"),
    "LC-OPD": ("PCP_OBE_Form_13_LC_OPD_2024", "Out-Patient Department", "2024", "general"),
    "LC-PS": ("PCP_OBE_Form_13_LC_PATIENT_SAFETY_2020", "Patient Safety", "2020", "general"),
    "LC-WARDS": ("PCP_OBE_Form_13_LC_WARDS_2020", "Wards", "2020", "general"),
    "LC-ALLERGY": ("PCP_OBE_Form_13_LEARNING_CONTRACT_ALLERGOLOGY_2024", "Allergology", "2024", "subspecialty"),
    "LC-CARDIO": ("PCP_OBE_Form_13_LEARNING_CONTRACT_CARDIOLOGY_2024", "Cardiology", "2024", "subspecialty"),
    "LC-DERMA": ("PCP_OBE_Form_13_LEARNING_CONTRACT_DERMATOLOGY_2024", "Dermatology", "2024", "subspecialty"),
    "LC-ENDO": ("PCP_OBE_Form_13_LEARNING_CONTRACT_ENDOCRINOLOGY_2024", "Endocrinology", "2024", "subspecialty"),
    "LC-GI": ("PCP_OBE_Form_13_LEARNING_CONTRACT_GASTROENTEROLOGY_2024", "Gastroenterology", "2024", "subspecialty"),
    "LC-HEMA": ("PCP_OBE_Form_13_LEARNING_CONTRACT_HEMATOLOGY_2024", "Hematology", "2024", "subspecialty"),
    "LC-IDS": ("PCP_OBE_Form_13_LEARNING_CONTRACT_INFECTIOUS_2024", "Infectious Diseases", "2024", "subspecialty"),
    "LC-NEPHRO": ("PCP_OBE_Form_13_LEARNING_CONTRACT_NEPHROLOGY_2024", "Nephrology", "2024", "subspecialty"),
    "LC-NEURO": ("PCP_OBE_Form_13_LEARNING_CONTRACT_NEUROLOGY_2024", "Neurology", "2024", "subspecialty"),
    "LC-ONCO": ("PCP_OBE_Form_13_LEARNING_CONTRACT_ONCOLOGY_2024", "Oncology", "2024", "subspecialty"),
    "LC-PULMO": ("PCP_OBE_Form_13_LEARNING_CONTRACT_PULMONOLOGY_2024", "Pulmonology", "2024", "subspecialty"),
    "LC-RHEUMA": ("PCP_OBE_Form_13_LEARNING_CONTRACT_RHEUMATOLOGY_2024", "Rheumatology", "2024", "subspecialty"),
}

LETTERHEAD = re.compile(
    r"^(ILOILO DOCTORS.? HOSPITAL, INC\.|DEPARTMENT OF INTERNAL MEDICINE|West Avenue, Molo, Iloilo City|\d+\s*\|?\s*P\s*a\s*g\s*e|\d+)$",
    re.I,
)


def clean(s):
    return re.sub(r"\s+", " ", (s or "").replace("\n", " ")).strip()


def stitch(fragments):
    """Join label fragments that pdfplumber split across phantom columns."""
    out = ""
    pieces = [clean(f) for f in fragments if clean(f)]
    for p in pieces:
        if not out:
            out = p
        elif len(p) <= 2 and p.isalpha() and p.islower() and out[-1:].isalpha():
            out += p  # 'Hypertensio' + 'n'
        else:
            out += " " + p
    return out, len(pieces) > 1


def is_case_header(row):
    return any("recommended" in (c or "").lower() for c in row)


def header_layout(row):
    """Column indices of the minimum and of the (#)/(X)/(⊗) tally column in a case-table header."""
    cells = [(c or "").lower() for c in row]
    min_idx = next(i for i, c in enumerate(cells) if "recommended" in c)
    tally_idx = next((i for i, c in enumerate(cells) if "actually" in c or "read only" in c), len(cells) - 2)
    return {"ncols": len(row), "min_idx": min_idx, "tally_idx": tally_idx}


def parse_case_row(row, layout):
    cells = [clean(c) for c in row]
    if layout and layout["ncols"] == len(cells):
        min_idx, tally_idx = layout["min_idx"], layout["tally_idx"]
    else:
        # unknown layout: the minimum is the last non-empty cell that is a number, the label is everything before
        nums = [i for i, c in enumerate(cells) if i > 0 and re.fullmatch(r"\d+", c)]
        min_idx = nums[-1] if nums else len(cells)
        tally_idx = min_idx + 1
    num = cells[0]
    label, stitched = stitch(cells[1:min_idx])
    raw_min = " ".join(c for c in cells[min_idx:tally_idx] if c)
    m = re.fullmatch(r"(\d+)", raw_min)
    flags = []
    if stitched:
        flags.append("label_stitched_from_cells")
    if raw_min and not m:
        flags.append("minimum_not_numeric")
    if any(cells[tally_idx:]):
        flags.append("unexpected_filled_cells")
    sub = re.match(r"^(\d+\.\d+\.?)\s*(.*)$", label)
    if sub and not num:
        num, label = sub.group(1), sub.group(2)
    return {
        "no": num.rstrip(".") if num else "",
        "label": label,
        "recommended_min": int(m.group(1)) if m else None,
        "raw_min": raw_min,
        "kind": "item" if (num or raw_min) else "subheading",
        "flags": flags,
    }


def text_lines(page, top, bottom):
    if bottom - top < 2:
        return []
    region = page.crop((0, max(0, top), page.width, min(page.height, bottom)))
    txt = region.extract_text(layout=False) or ""
    lines = []
    for ln in txt.splitlines():
        s = clean(ln)
        if not s or LETTERHEAD.match(s) or s.startswith("PCP OBE-CBTP RTP-ACC Form"):
            continue
        lines.append(s)
    return lines


def extract(pdf_path):
    blocks = []
    last_case_header = None  # (min_idx, columns) of the previous case table, for continuations
    with pdfplumber.open(pdf_path) as pdf:
        for pno, page in enumerate(pdf.pages, start=1):
            tables = sorted(page.find_tables(), key=lambda t: t.bbox[1])
            cursor = 0
            for t in tables:
                x0, top, x1, bottom = t.bbox
                for ln in text_lines(page, cursor, top):
                    blocks.append({"type": "text", "page": pno, "text": ln})
                rows = t.extract()
                if rows and is_case_header(rows[0]):
                    layout = header_layout(rows[0])
                    columns = [clean(c) for c in rows[0] if clean(c)]
                    last_case_header = (layout, columns)
                    parsed = [parse_case_row(r, layout) for r in rows[1:] if any(clean(c) for c in r)]
                    blocks.append({"type": "case_table", "page": pno, "columns": columns, "rows": parsed,
                                   "continuation": False})
                elif rows and last_case_header and len(rows[0]) >= 4 and not any(
                        w in clean(c).lower() for r in rows[:2] for c in r for w in ("monday", "week", "friday")):
                    # headerless table right after a case table: a page-break continuation
                    layout = last_case_header[0] if last_case_header[0]["ncols"] == len(rows[0]) else None
                    parsed = [parse_case_row(r, layout) for r in rows if any(clean(c) for c in r)]
                    if layout is None:
                        for r in parsed:
                            r["flags"].append("continuation_table_layout_inferred")
                    blocks.append({"type": "case_table", "page": pno, "columns": last_case_header[1],
                                   "rows": parsed, "continuation": True})
                else:
                    last_case_header = None
                    blocks.append({"type": "table", "page": pno,
                                   "rows": [[clean(c) for c in r] for r in rows]})
                cursor = bottom
            for ln in text_lines(page, cursor, page.height):
                blocks.append({"type": "text", "page": pno, "text": ln})
        pages = len(pdf.pages)
    return blocks, pages


def signoffs(layout_text):
    """Find the initial and final discussion sign-off rows and their signer labels as printed."""
    lines = [l.rstrip() for l in layout_text.splitlines()]
    found = []
    for i, l in enumerate(lines):
        low = l.lower()
        if "date of initial discussion" in low or "date of final discussion" in low:
            stage = "initial" if "initial" in low else "final"
            signers = []
            for j in range(i + 1, min(i + 8, len(lines))):
                s = lines[j].strip()
                if not s or s.lower().startswith("signed"):
                    continue
                parts = [p.strip() for p in re.split(r"\s{3,}", s) if p.strip()]
                if len(parts) >= 2:
                    signers = parts
                    break
            found.append({"stage": stage, "date_label": clean(l).rstrip("_: "), "signers": signers})
    return found


def main():
    pdf_dir, out_dir = Path(sys.argv[1]), Path(sys.argv[2])
    text_dir = pdf_dir.parent / "text"
    out_dir.mkdir(parents=True, exist_ok=True)
    summary = []
    for code, (stem, title, edition, scope) in CONTRACTS.items():
        blocks, pages = extract(pdf_dir / f"{stem}.pdf")
        layout = (text_dir / f"{stem}.txt").read_text()
        printed = re.search(r"PCP OBE-CBTP RTP-ACC Form\s*#\s*(\d+)\s*(\d{4})", layout)
        so = signoffs(layout)
        items = [r for b in blocks if b["type"] == "case_table" for r in b["rows"] if r["kind"] == "item"]
        flagged = [r for r in items if r["flags"]]
        review = []
        if len(so) != 2 or any(len(s["signers"]) < 2 for s in so):
            review.append("signoff_rows_not_detected_cleanly")
        if any(r["recommended_min"] is None for r in items):
            review.append("rows_without_recommended_minimum")
        if flagged:
            review.append(f"{len(flagged)}_rows_flagged_for_extraction_check")
        doc = {
            "template_code": code,
            "form_no": "13",
            "title": f"Learning Contract — {title}",
            "area": title,
            "scope": scope,
            "edition": edition,
            "source_file": f"{stem}.pdf",
            "printed_form_label": printed.group(0) if printed else None,
            "pages": pages,
            "signoffs": so,
            "blocks": blocks,
            "review_status": "needs_review" if review else "extracted_unverified",
            "review_notes": review,
        }
        # stable row keys: T<case table number>.<row number>, used to link logged cases to a printed row
        t_no = 0
        for b in blocks:
            if b["type"] == "case_table":
                t_no += 1
                for r_no, r in enumerate(b["rows"], start=1):
                    r["key"] = f"T{t_no}.{r_no}"
        (out_dir / f"{code}.json").write_text(json.dumps(doc, ensure_ascii=False, indent=1))
        summary.append((code, pages, sum(1 for b in blocks if b["type"] == "case_table"), len(items),
                        len(flagged), [len(s["signers"]) for s in so], review))
    for s in summary:
        print(*s, sep=" | ")


if __name__ == "__main__":
    main()
