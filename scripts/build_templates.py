#!/usr/bin/env python3
"""Build structured template definitions for the PCP OBE-CBTP forms (all forms except the Form 13 contracts,
which come from extract_contracts.py) plus the source register.

Wording is copied from the PDFs (text re-extracted with pdfplumber x_tolerance=1, which restores the word spacing
that the default extraction loses). Long item lists are parsed from that text; short forms are written out here.
Nothing in a template is invented: workflow rules that the forms do not state are kept in rules.json as
*proposed* settings, never inside the template.

Usage: python3 -I scripts/build_templates.py <sources_dir> <out_dir>
"""
import json
import re
import sys
from pathlib import Path

SRC = Path(sys.argv[1])
OUT = Path(sys.argv[2])
TXT = SRC / "text_xt1"

S10 = {"min": 1, "max": 10, "anchors": [
    {"from": 1, "to": 4, "label": "UNSATISFACTORY"},
    {"from": 5, "to": 7, "label": "SATISFACTORY"},
    {"from": 8, "to": 10, "label": "EXCELLENT"}]}
S10_SGD = {"min": 1, "max": 10, "anchors": [
    {"from": 1, "to": 4, "label": "UNSATISFACTORY"},
    {"from": 4, "to": 7, "label": "SATISFACTORY"},
    {"from": 7, "to": 10, "label": "EXCELLENT"}],
    "flags": ["Printed anchors overlap: 4 appears under UNSATISFACTORY and SATISFACTORY, 7 under SATISFACTORY "
              "and EXCELLENT. Kept as printed; confirm which band 4 and 7 belong to."]}
AGREE5 = {"min": 1, "max": 5, "labels": {"5": "Strongly Agree", "4": "Agree", "3": "Neutral", "2": "Disagree",
                                         "1": "Strongly Disagree"}, "na_label": "N/A"}
FREQ5 = {"min": 1, "max": 5, "labels": {"5": "Always", "4": "Usually", "3": "Neutral", "2": "Sometimes", "1": "Never"}}
OBS3 = {"choices": ["CONSISTENTLY observed", "OCCASIONALLY observed", "NOT observed"]}
FORM_TYPE = {"key": "evaluation_type", "label": "Evaluation", "type": "choice",
             "options": ["Formative Evaluation", "Summative Evaluation"], "required": True}
NAME_YL_DATE = [{"key": "resident_name", "label": "NAME:", "type": "auto_resident"},
                {"key": "year_level", "label": "YEARLEVEL:", "type": "auto_year_level"},
                {"key": "date", "label": "Date:", "type": "date", "required": True}]


def read(stem):
    return (TXT / f"{stem}.txt").read_text()


def strip_scale(line):
    """Remove a trailing '1 2 3 4 5 [N/A]' scale; return (text, had_scale, na_allowed)."""
    m = re.search(r"\s*\b1 2 3 4 5( N/A)?\s*$", line)
    if not m:
        return line, False, False
    return line[:m.start()].rstrip(), True, bool(m.group(1))


def parse_scale_sections(text, start_marker, end_marker, section_re, item_re):
    """Parse letter sections with numbered items that end in a 1-5 scale (Forms 8, 9, 18)."""
    body = text[text.index(start_marker):text.index(end_marker)]
    lines = [l.strip() for l in body.splitlines() if l.strip() and l.strip() != "\f"]
    sections, cur, item = [], None, None
    for ln in lines:
        sm = section_re.match(ln)
        if sm:
            cur = {"key": sm.group(1), "title": sm.group(2).strip(), "items": [], "fields": []}
            sections.append(cur)
            item = None
            continue
        if ln.startswith("Feedback:") and cur is not None:
            cur["fields"].append({"key": "feedback", "label": "Feedback:", "type": "text"})
            item = None
            continue
        txt, had_scale, na = strip_scale(ln)
        im = item_re.match(txt)
        if im and cur is not None:
            item = {"key": im.group(1).rstrip("."), "text": im.group(2).strip(), "has_scale": had_scale,
                    "na_allowed": na}
            cur["items"].append(item)
        elif item is not None:
            if had_scale:
                item["has_scale"], item["na_allowed"] = True, na
            if txt:
                item["text"] = (item["text"] + " " + txt).strip()
    return sections


def form08():
    t = read("PCP_OBE_Form_08_CBTP_MSF_RTP_ACC_2020")
    secs = parse_scale_sections(t, "A. Work Ethics", "What I admire most",
                                re.compile(r"^([A-D])\. (.+)$"), re.compile(r"^(\d+)\. (.+)$"))
    for s in secs:
        for it in s["items"]:
            it["scale"] = "agree5"
    return {
        "template_code": "F08-MSF-RES", "form_no": "08", "printed_label": "PCP OBE-CBTP RTP-ACC Form # 8 2019",
        "title": "MULTI-SOURCE FEEDBACK (MSF) FOR MEDICAL RESIDENTS", "kind": "survey_resident",
        "source_file": "PCP_OBE_Form_08_CBTP_MSF_RTP_ACC_2020.pdf", "edition": "2020", "pages": 1,
        "header_fields": NAME_YL_DATE,
        "instructions": [
            "Directions: Below are set of questions that will provide assessment of the medical resident. A range of "
            "numbers (from 1 to 5) will follow each statement. Encircle the number corresponding to your response as "
            "follows: 5 – Strongly Agree; 4 – Agree; 3 – Neutral; 2 – Disagree; 1 – Strongly Disagree",
            "Encircle N/A (not applicable or not assessed) for items that you have not had the chance to observe the "
            "medical resident.",
            "By providing us your feedback, you are helping us assess the performance of our medical resident. The aim "
            "is to provide a fair and balanced view of the doctor's behavior and abilities, particularly in areas such "
            "as communication skills, leadership, team working, punctuality and reliability."],
        "scales": {"agree5": AGREE5},
        "sections": secs,
        "narrative": [{"key": "admire", "label": "What I admire most about the medical resident…"},
                      {"key": "improve", "label": "What I think that the resident should improve on…"}],
        "respondent_fields": [{"key": "evaluator", "label": "Evaluator:"},
                              {"key": "profession_position", "label": "Profession/Position:", "required": True},
                              {"key": "date", "label": "Date:"}],
        "scoring": {"method": "mean_excluding_na", "note": "N/A and unanswered items are excluded from denominators "
                    "and reported separately; no zero is ever stored for them."},
        "signatures": [],
        "flags": ["Printed number #8 is shared with the Reflection Paper (file 11) and Small Group Discussion "
                  "(file 12) forms; kept as separate templates."],
    }


def form09():
    t = read("PCP_OBE_Form_09_CBTP_SelfAssessment_RTP_ACC_2020")
    body = t[t.index("A. Knowledge and Skills"):t.index("How would you sum-up")]
    lines = [l.strip() for l in body.splitlines() if l.strip() and l.strip() != "\f"]
    sections, cur, parent, last = [], None, None, None
    for ln in lines:
        sm = re.match(r"^([A-D])\. (.+?)$", ln)
        txt, had, _ = strip_scale(ln)
        if sm and not had:
            cur = {"key": sm.group(1), "title": sm.group(2).strip(), "items": [], "fields": []}
            sections.append(cur)
            parent = None
            continue
        # 'n. Stem: a. sub-item' or 'Stem: a. sub' or 'n. item' or 'b. sub'
        m_num = re.match(r"^(\d+)\. (.+)$", txt)
        if m_num:
            rest = m_num.group(2)
            m_sub = re.match(r"^(.*?)\s+([a-d])\. (.+)$", rest)
            if m_sub and not re.match(r"^[a-d]\. ", rest):
                parent = {"key": m_num.group(1), "text": m_sub.group(1).strip()}
                last = {"key": f"{m_num.group(1)}{m_sub.group(2)}", "parent": parent["text"],
                        "text": m_sub.group(3).strip(), "scale": "freq5"}
            else:
                parent = None
                last = {"key": m_num.group(1), "text": rest.strip(), "scale": "freq5"}
            cur["items"].append(last)
            continue
        m_sub = re.match(r"^([a-d])\. (.+)$", txt)
        if m_sub and parent is not None:
            last = {"key": f"{parent['key']}{m_sub.group(1)}", "parent": parent["text"], "text": m_sub.group(2).strip(),
                    "scale": "freq5"}
            cur["items"].append(last)
            continue
        if last is not None and txt:
            last["text"] = (last["text"] + " " + txt).strip()
    return {
        "template_code": "F09-SELF", "form_no": "09", "printed_label": "PCP OBE-CBTP RTP-ACC Form # 9 2019",
        "title": "SELF ASSESSMENT FOR MEDICAL RESIDENTS", "kind": "self_assessment",
        "source_file": "PCP_OBE_Form_09_CBTP_SelfAssessment_RTP_ACC_2020.pdf", "edition": "2020", "pages": 1,
        "header_fields": NAME_YL_DATE,
        "instructions": [
            "Directions: Below are set of questions that will provide assessment of the medical resident. A range of "
            "numbers (from 1 to 5) will follow each statement. Encircle the number corresponding to your response as "
            "follows: 5 – Always; 4 – Usually; 3 – Neutral; 2 – Sometimes; 1 – Never",
            "By providing us your feedback, you are helping us assess your portfolio that aims to evaluate professional "
            "and personal goals, achievements and methods of achieving set goals."],
        "scales": {"freq5": FREQ5},
        "sections": sections,
        "narrative": [
            {"key": "sum_up", "label": "How would you sum-up your performance as a medical resident in this area of rotation?", "owner": "resident"},
            {"key": "compare", "label": "Compare your performance with other rotations or previous year level.", "owner": "resident"},
            {"key": "improve", "label": "How else do you think you can improve as a medical resident?", "owner": "resident"},
            {"key": "tcf_feedback", "label": "Feedback of discussion with training core faculty:", "owner": "reviewer"}],
        "scoring": {"method": "none", "note": "The form prints no total; none is computed."},
        "signatures": [{"role": "resident", "label": "Resident’s name/Signature/Date"},
                       {"role": "reviewer", "label": "Training Core Faculty Name/Signature/ Date",
                        "eligible": ["training_core", "training_officer"]}],
    }


def form18():
    t = read("PCP_OBE_Form_18_CBTP_MSF_Faculty_RTP-ACC_2024")
    secs = parse_scale_sections(t, "A. Facilitator", "I can identify the following",
                                re.compile(r"^([A-E])\. (.+)$"),
                                re.compile(r"^([A-E]\.\d+(?:\.\d+)*\.?) (.+)$"))
    for s in secs:
        for it in s["items"]:
            it["scale"] = "agree5"
            it["label"] = it["key"]                       # printed number, e.g. D.1.1.2
            it["key"] = it["key"].split(".", 1)[1]         # stored as <section>.<rest> → 'D.1.1.2'
        if s["key"] == "E":
            s["applies_to"] = ["chair", "training_officer"]
    return {
        "template_code": "F18-MSF-FAC", "form_no": "18", "printed_label": "PCP OBE-CBTP RTP-ACC Form # 18 2019",
        "title": "MULTI-SOURCE FEEDBACK (MSF) FOR TRAINING CORE FACULTY, CHAIR AND TRAINING OFFICER",
        "kind": "survey_faculty", "source_file": "PCP_OBE_Form_18_CBTP_MSF_Faculty_RTP-ACC_2024.pdf",
        "edition": "2024", "pages": 1,
        "header_fields": [{"key": "subject_name", "label": "NAME:", "type": "auto_subject"},
                          {"key": "date", "label": "Date:", "type": "date"}],
        "instructions": [
            "Directions: Below are set of questions that will assess the training core faculty’s performance in each of "
            "the given key areas that exemplify the roles, behaviors and characteristics of an effective teacher. A "
            "range of numbers (from 1 to 5) will follow each statement. Encircle the best answer that best describes "
            "your response to the following statements: 5 – Strongly Agree; 4 – Agree; 3 – Neutral; 2 – Disagree; "
            "1 – Strongly Disagree",
            "Item E is specific only for the Chair and Training Officer."],
        "scales": {"agree5": AGREE5},
        "sections": secs,
        "narrative": [
            {"key": "strengths", "label": "I can identify the following characteristics and behavior in this faculty member that strengthens his/her teaching skills…"},
            {"key": "improve", "label": "In my opinion, the following aspects should be improved in this faculty member to make him/her a more effective teacher…"}],
        "respondent_fields": [{"key": "evaluator", "label": "Evaluator(Optional):"},
                              {"key": "profession_position", "label": "Profession/Position:"},
                              {"key": "date", "label": "Date:"}],
        "scoring": {"method": "mean_excluding_na"},
        "signatures": [],
        "flags": ["The form labels the evaluator's name optional, but this system records which signed-in account "
                  "answered (to stop duplicate answers). Responses are therefore confidential, not anonymous."],
    }


def form07():
    t = read("PCP_OBE_Form_07_CBTP_DOPS_RTP-ACC_2020a")
    pages = t.split("\f")
    procedures = []
    for pg in pages:
        m = re.search(r"\n\s*(\d)\) (.+?)\s+Score\s+Feedback\s*\n", pg)
        if not m:
            continue
        body = pg[m.end():]
        body = body[:re.search(r"Signature of Assessor", body).start()]
        steps, cur = [], None
        for ln in body.splitlines():
            s = ln.strip()
            if not s:
                continue
            sm = re.match(r"^(\d+)\.\s*(.+)$", s)
            if sm and (cur is None or int(sm.group(1)) == int(cur["key"]) + 1):
                cur = {"key": sm.group(1), "text": sm.group(2).strip(), "scale": "s10"}
                steps.append(cur)
            elif cur is not None:
                cur["text"] += ("\n" if re.match(r"^([a-z]\.|[ivx]+\.|\d+\.\d+)", s) else " ") + s
        procedures.append({"key": f"M{m.group(1)}", "title": m.group(2).strip(), "category": "mandatory",
                           "items": steps})
    mandatory_names = ["NGT insertion", "Foley catheter insertion", "Technique for getting ECG tracing",
                       "Arterial puncture for ABG", "Abdominal paracentesis", "Thoracentesis",
                       "Endotracheal intubation", "Setting up of Mechanical ventilator"]
    desirable = ["Central venous line insertion", "Joint aspiration", "Thyroid gland aspiration / FNAB",
                 "Bone marrow aspiration", "Pleurodesis", "Proctosigmoidoscopy", "Gram stain", "AFB smear",
                 "Lumbar tap", "Urinalysis (microscopic interpretation of sediments)"]
    generic = ["Conduct yourself in a professional and appropriate manner.",
               "State the indications and contraindications of the procedure.",
               "Explain procedure to patient and ‘immediate responsible person’ including benefits and risks; get consent; ensure patient’s privacy.",
               "Prepare all necessary equipment / instruments / consumables including containers for specimen and waste disposals.",
               "Observe aseptic technique; prepare and position the patient.",
               "Follow each step and proper sequence of the procedure.",
               "Show dexterity and ease during the procedure.",
               "Able to perform the procedure without causing undue discomfort or complications to the patient.",
               "Show proper handling of specimens and waste material",
               "Give adequate advice to the patient on post-procedure care and instruction on possible complications."]
    general_head = "A. General assessment for DOPS (applicable for all the procedural skills)."
    general_mand = list(generic)
    general_mand[5] = "Follow each step and proper sequence of the procedure. (see below)."
    skills = []
    for i, p in enumerate(procedures):
        p["skill_name"] = mandatory_names[i]
        for it in p["items"]:
            it["group"] = "Steps and proper sequence for each procedure: " + p["title"]
        p["items"] = [{"key": f"G{n}", "text": g, "scale": "s10", "group": general_head} for n, g in enumerate(general_mand, start=1)] + p["items"]
        p["general_items_source_page"] = 11
        skills.append(p)
    for i, d in enumerate(desirable, start=1):
        skills.append({"key": f"D{i}", "title": d, "skill_name": d, "category": "desirable",
                       "items": [{"key": str(n), "text": g, "scale": "s10"} for n, g in enumerate(generic, start=1)],
                       "item_feedback_label": "Remarks/Comments"})
    return {
        "template_code": "F07-DOPS", "form_no": "07", "printed_label": "PCP OBE-CBTP RTP-ACC Form # 7 2019",
        "title": "ASSESSMENT TOOL FOR DIRECT OBSERVATION OF PROCEDURAL SKILLS (DOPS)", "kind": "dops",
        "source_file": "PCP_OBE_Form_07_CBTP_DOPS_RTP-ACC_2020a.pdf", "edition": "2020a", "pages": 11,
        "header_fields": NAME_YL_DATE + [FORM_TYPE],
        "instructions": [
            "There are two (2) categories of procedural skills that the medical residents have to acquire and be assessed.",
            "a. Mandatory skills (must be able to do competently without assist with a score of ‘satisfactory’)",
            "b. Desirable skills (has 2 levels of competencies: able to do competently with or without assist with a score of ‘satisfactory’)",
            "Four-step approach to teaching procedures: This approach allows residents to learn both the cognitive and psychomotor steps in performing a procedure. The teacher must explain the resident’s and teacher’s role in performing the procedure. An informed consent must be obtained from the patient.",
            "The resident can only undertake the summative assessment after undergoing the four-step approach to teaching procedures (as describe above).",
            "It is preferable that summative assessment for all the procedural skills be done early during the training, preferably YL I and II.",
            "Only one (1) summative assessment with a score of 7 or better is recorded in the Workplace Performance Assessment tool. The four-step approach to teaching procedures will serve as the formative assessment.",
            "Instruction: Assess the resident for each of the steps for DOPS utilizing the rating scale below. Provide ample feedback. No step must be missed. MPL for each step is 5-7 or ‘satisfactory’. If for any reason a step is missed, then the assessment must be repeated."],
        "teaching_steps": [
            {"key": "1", "text": "First step: Break down the procedure into its component parts: i. Indications and contraindications for the procedure. ii. Necessary equipment / instruments / consumables. iii. Proper preparation and positioning of the patient. iv. Individual steps of the actual procedure."},
            {"key": "2", "text": "Second step: The teacher demonstrates the procedure to the resident slowly – talking through each step."},
            {"key": "3", "text": "Third step: The teacher performs the procedure, but the resident will talk through each part of the procedure."},
            {"key": "4", "text": "Fourth step: The resident actually perform the procedure, talking through each step that he is taking."}],
        "assistance_levels": [{"key": "without_assist", "label": "Done satisfactorily without assist"},
                              {"key": "with_assist", "label": "Done with assist"}],
        "scales": {"s10": S10},
        "skills": skills,
        "item_fields": [{"key": "feedback", "label": "Feedback", "type": "text"}],
        "fields": [{"key": "feedback", "label": "Feedback", "type": "text"}],
        "signatures": [{"role": "evaluator", "label": "Evaluator’s Name/Signature/Date"},
                       {"role": "resident", "label": "Resident’s name/ Signature/ Date", "kind": "acknowledgement"}],
        "flags": ["Form 2 (Workplace Assessment) lists 11 desirable skills including '6.2.5. PD Set-up'; Form 7 lists 10 "
                  "and has no PD Set-up. Ten are used here, following Form 7; confirm.",
                  "The form does not print how 'a score of 7 or better' is derived from the step scores. The qualifying "
                  "rule is a separate proposed setting (rules.json) awaiting Training Officer confirmation.",
                  "Desirable skills share the generic 10-item 'Assessment for procedural skills' page (p. 10).",
                  "Page 11 'A. General assessment for DOPS' (10 items, one column per mandatory skill) is included for each mandatory "
                  "skill (keys G1–G10) and is treated as required like the steps; confirm."],
    }


def simple_scored(code, no, label, title, stem, edition, items, divisor, total_label, extra_header=(),
                  guidelines=(), item_feedback=True, signatures=None, kind="assessment"):
    return {
        "template_code": code, "form_no": no, "printed_label": label, "title": title, "kind": kind,
        "source_file": f"{stem}.pdf", "edition": edition, "pages": 1,
        "header_fields": NAME_YL_DATE + list(extra_header),
        "instructions": list(guidelines) + [
            "Instruction: Assess the resident for each of the categories utilizing the rating scale below. Provide ample "
            "feedback that will help the resident identify his strengths and improve on his weaknesses."],
        "scales": {"s10": S10},
        "sections": [{"key": "A", "title": "", "items": [{"key": str(i), "text": t, "scale": "s10"} for i, t in
                                                         enumerate(items, start=1)],
                      "item_fields": [{"key": "feedback", "label": "Feedback", "type": "text"}] if item_feedback else [],
                      "scoring": {"method": "sum_divided", "divisor": divisor, "label": total_label,
                                  "requires_all_items": True}}],
        "fields": [{"key": "overall_feedback", "label": "Over-all Feedbacks:", "type": "text", "required": True}],
        "signatures": signatures or [{"role": "evaluator", "label": "Evaluator: Name and Signature (Date)"}],
    }


def build():
    T = []
    # ---- Form 5 Mini-CEX
    domains = [
        ("Medical Interviewing Skills / Professionalism", [
            "Facilitates patient’s telling of story and applies patient-centered interviewing skills.",
            "Gathers pertinent, complete and accurate medical history.",
            "Shows respect, compassion and empathy.",
            "Able to summarize concisely information gathered during the interview."]),
        ("Physical Examination Skills", [
            "Attends to patient’s comfort and privacy.",
            "Performs efficient, gentle and logical sequence of PE techniques.",
            "Keeps the patient at ease and responsive to non-verbal cues.",
            "Able to summarize, interpret and correlate findings during physical examination."]),
        ("Clinical Judgment", [
            "Provides rational, logical formation of initial impression.",
            "Proposes at least 3 differential diagnosis based on salient features.",
            "Offers justification for cost effective and appropriate diagnostic studies.",
            "Able to correctly interpret diagnostic studies and come up with final diagnosis."]),
        ("Management Acumen", [
            "Explains the rationale for an appropriate therapeutic management.",
            "Obtains an informed consent for the diagnostic and therapeutic management.",
            "Counsels regarding management with care and empathy.",
            "Able to convey to patient his condition, management and prognosis."]),
    ]
    T.append({
        "template_code": "F05-MINICEX", "form_no": "05", "printed_label": "PCP OBE-CBTP RTP-ACC Form #5 2019",
        "title": "Mini-Clinical Evaluation Exercise (MINI-CEX)", "kind": "assessment",
        "source_file": "PCP_OBE_Form_05_CBTP_MINICEX_RTP-ACC_2020a.pdf", "edition": "2020a", "pages": 1,
        "header_fields": NAME_YL_DATE + [FORM_TYPE, {"key": "area_of_rotation", "label": "Area of Rotation:",
                                                     "type": "auto_rotation", "required": True}],
        "instructions": [],
        "scales": {"s10": S10},
        "sections": [{
            "key": f"D{n}", "title": title,
            "items": [{"key": "abcd"[i], "text": t, "scale": "s10"} for i, t in enumerate(items)],
            "scoring": {"method": "sum_divided", "divisor": 4, "requires_all_items": True,
                        "label": "Over-all score / Performance: Add scores divided by 4:"},
            "fields": [{"key": "feedback", "label": "Feedback:", "type": "text"}],
            "signatures": [{"role": "evaluator", "label": "Evaluator’s Name/Signature/Date"},
                           {"role": "resident", "label": "Resident’s Name/ Signature/ Date", "kind": "acknowledgement"}],
        } for n, (title, items) in enumerate(domains, start=1)],
        "composite": None,
        "signatures": [{"role": "evaluator", "label": "Evaluator’s Name/Signature/Date"},
                       {"role": "resident", "label": "Resident’s Name/ Signature/ Date", "kind": "acknowledgement"}],
        "flags": ["The form prints a score per domain only; no overall Mini-CEX score is computed.",
                  "Each domain carries its own evaluator and resident signature lines; one signature applies to all "
                  "completed domains of an attempt and is printed on each domain."],
    })
    # ---- Form 6 CbD
    T.append(simple_scored(
        "F06-CBD", "06", "PCP OBE-CBTP RTP-ACC Form # 6 2019", "ASSESSMENT TOOL FOR CASE-BASED DISCUSSION (CbD)",
        "PCP_OBE_Form_06_CBTP_CBD_RTP-ACC_2020", "2020",
        ["Concise and pertinent medical history and PE.",
         "Sound initial impression with at least (3) DDx.",
         "Appropriate and cost effective diagnostic tests including rationale for each.",
         "Accurate interpretation and correlation of lab results with patient’s condition.",
         "Logical diagnosis based on salient features and diagnostic tests.",
         "Prioritized principles of management based on available CPGs or other recommendations.",
         "Recognized limitations of competence / appropriate referrals made / anticipated complications.",
         "Systematic and accurate discharge advices highlighting prevention and maintenance of good health. Able to defend the length of hospital stay of the patient.",
         "Organized and well documented medical records including clear and legible doctor’s orders.",
         "High level of confidence and focused discussion."],
        10, "Total Score (divide score by 10)",
        extra_header=[FORM_TYPE, {"key": "area_of_rotation", "label": "Area of Rotation:", "type": "auto_rotation",
                                  "required": True}],
        guidelines=[
            "Guidelines for the conduct of Case-Based Discussion (CbD):",
            "1. The resident selects several case records in which he/she had made entries regarding patients seen recently in the area of rotation.",
            "2. The evaluator selects one patient record and explores aspects of it with the resident.",
            "3. The assessment is designed to assess application of knowledge, decision making and ethical issues as well as medical record keeping.",
            "4. Dimensions assessed include the resident's clinical assessment of the patient, investigations and referrals, treatment, follow-up and future planning, professionalism and overall clinical judgement.",
            "5. Each dimension is scored on a 10 point scale.",
            "6. Allow +/- 15 minutes for the discussion followed by immediate feedback."],
        signatures=[{"role": "evaluator", "label": "Evaluator: Name and Signature (Date)"},
                    {"role": "resident", "label": "Resident’s Signature:", "kind": "acknowledgement"}]))
    T[-1]["case_selection"] = {"resident_proposes": True, "evaluator_selects_one": True}
    # ---- Form 4 GR / CMC / M&M
    t4 = simple_scored(
        "F04-CONF", "04", "PCP OBE-CBTP RTP-ACC Form # 4 2019",
        "ASSESSMENT TOOL FOR GRAND ROUNDS / CASE MANAGEMENT CONFERENCE / M & M)",
        "PCP_OBE_Form_04_CBTP_GR_CMC_M0M_RTP-ACC_2020", "2020",
        ["Clear objectives which attainable for the allotted time of 1 hour.",
         "Concise medical history. Uses a concept map to correlate medical history and pertinent PE, progress, pathophysiology, diagnosis and DDx.",
         "Logical impression and other DDx.",
         "Correlated management plans with the concept map.",
         "Clear rationale on what were done well, what were missed or lapses in the actual management.",
         "Well-defined comparison of actual management with CPGs and other recommendations (recent journals).",
         "Comprehensive summary with take home messages.",
         "Pleasant slides / not crowded / adequate illustrations.",
         "Accurate responses to questions.",
         "Confident / articulate / expresses himself well."],
        10, "Total Score (Divide by 10)",
        extra_header=[{"key": "topic", "label": "TOPIC:", "type": "text", "required": True}, FORM_TYPE],
        guidelines=["Guidelines for the conduct of Grand Rounds / Case Management Conference / M&M: (see source page 1, sections A–H)"])
    t4["guidelines_verbatim_page"] = 1
    t4["flags"] = ["Only the evaluator signs this form (no resident signature line)."]
    T.append(t4)
    # ---- Form 3 Oral / OSCE
    oral = [("I", "Primary clinical impression", [
        ("I.1", "What is your primary clinical impression?", 0, False),
        ("I.2", "What are your bases for your impression?", 3, True),
        ("I.3", "Give at least (3) differential diagnoses:", 3, True)]),
        ("II", "Diagnostic Approach", [("II.1", "What diagnostic tests will you request and the indications?", 5, True)]),
        ("III", "Interpretation of available tests:", [("III.1", "What are your interpretations of the available tests?", 5, True)]),
        ("IV", "Complete Diagnosis", [("IV.1", "What is your complete diagnosis?", 0, True)]),
        ("V", "Principles of Management", [("V.1", "What are your principles of management for this case?", 5, True)]),
        ("VI", "Specific treatment", [("VI.1", "What specific treatment will you administer based on your principles of management?", 5, True)]),
        ("VII", "Prognosis / Anticipated complications", [("VII.1", "What is the prognosis of the patient? Do you anticipate any complications?", 0, True)])]
    T.append({
        "template_code": "F03-ORAL", "form_no": "03", "printed_label": "PCP OBE-CBTP RTP-ACC Form # 3 2019",
        "title": "ASSESSMENT TOOL FOR ORAL EXAMINATION / OSCE", "kind": "assessment",
        "source_file": "PCP_OBE_Form_03_CBTP_ORAL_RTP-ACC_2020.pdf", "edition": "2020", "pages": 1,
        "header_fields": NAME_YL_DATE + [{"key": "topic_area", "label": "TOPIC / AREA:", "type": "text", "required": True}],
        "instructions": [], "scales": {"s10": S10},
        "sections": [{"key": k, "title": f"{k}. {title}", "questions": [
            {"key": qk, "text": qt, "answer_lines": n, "agree_disagree": True, "scored_after": scored}
            for qk, qt, n, scored in qs]} for k, title, qs in oral],
        "score_points": ["I.2", "I.3", "II.1", "III.1", "IV.1", "V.1", "VI.1", "VII.1"],
        "fields": [{"key": "performed_well", "label": "1. Which dimension/s did the resident perform well?", "type": "text"},
                   {"key": "needs_improvement", "label": "2. Which dimension/s need improvement?", "type": "text"}],
        "scoring": {"method": "none", "note": "The form prints a 1–10 score after each block but no total; none is computed."},
        "signatures": [{"role": "evaluator", "label": "Evaluator’s Name/Signature/Date"},
                       {"role": "resident", "label": "Resident’s name/Signature/Date", "kind": "acknowledgement"}],
        "flags": ["Each answer line has Agree / Disagree columns and a Comments / Feedback column (confirmed on the PDF image).",
                  "Eight score lines are printed (two in section I); no overall score is printed."],
    })
    # ---- Form 10 One-Minute Teacher
    T.append({
        "template_code": "F10-OMT", "form_no": "10", "printed_label": "PCP OBE-CBTP RTP-ACC Form #10 2019",
        "title": "THE ONE-MINUTE TEACHER", "kind": "assessment",
        "source_file": "PCP_OBE_Form_10_CBTP_ONEMINUTE_RTP-ACC_2020.pdf", "edition": "2020", "pages": 1,
        "header_fields": NAME_YL_DATE,
        "instructions": ["The one-minute teacher works well on a ward round, and is a fairly quick and effective way of getting the trainee to give a view and then receive constructive feedback.",
                         "Focus on just one issue at a time."],
        "fields": [
            {"key": "background", "label": "Background history:", "type": "text", "required": True},
            {"key": "working_dx", "label": "Working Diagnosis / Impression:", "type": "text", "required": True},
            {"key": "commitment", "label": "1. Get a commitment: What do you think is going on here?", "type": "text", "required": True},
            {"key": "evidence", "label": "2. Probe for supporting evidence: What led you to that conclusion?", "type": "text", "required": True},
            {"key": "principles", "label": "3. Teach general rules and principles: When this happens, do this…", "type": "text", "required": True},
            {"key": "reinforce", "label": "4. Reinforce what was right: Specifically, you did well on....", "type": "text", "required": True},
            {"key": "correct", "label": "5. Correct mistakes: Next time this happens, try this instead….", "type": "text", "required": True}],
        "scoring": {"method": "none"},
        "signatures": [{"role": "evaluator", "label": "Evaluator: Name and Signature (Date)"},
                       {"role": "resident", "label": "Resident’s Signature:", "kind": "acknowledgement", "required_for_completion": True}],
    })
    # ---- Form 11 Reflection (printed #8)
    T.append({
        "template_code": "F11-REFLECT", "form_no": "11", "printed_label": "PCP OBE-CBTP RTP-ACC Form # 8 2019",
        "title": "REFLECTION PAPER", "kind": "reflection",
        "source_file": "PCP_OBE_Form_11_CBTP_Reflection_RTP-ACC_2020.pdf", "edition": "2020", "pages": 1,
        "header_fields": NAME_YL_DATE,
        "instructions": [
            "What is ‘reflection’? Reflection is the process of analyzing, questioning, and reframing an experience in order to make an assessment of it for the purposes of learning (reflective learning) and/or to improve practice (reflective practice)",
            "Why is reflection important? 1. Thinking about your learning and writing things down helps to clarify your thoughts and emotions. 2. Reflection helps you to focus on your development as an effective independent learner, and on the strategies you use to work towards this. 3. Reflection helps you to identify your learning needs and how you can meet these needs. 4. Your notes will become a record of your progress throughout your study. 5. Reflection is a way of learning, not a method of assessment.",
            "Instructions: Read the ‘reflection paper’ of the medical resident. Assess whether the (5) ‘Components of a Good Critical Reflection are included in the paper. Put a ‘tick’ on the corresponding column. Then provide feedback."],
        "resident_guide": ["Links the past, present and future experience.", "Integrates cognitive and emotional experience.",
                           "Considers the experience from multiple perspectives.", "States the lesson learned from the experience.",
                           "Plan for future learning or behavior."],
        "resident_guide_source": "PCP OBE Manual Rev 1.0 (Dec 2021), p. 49, 'Components of a Reflection Paper'",
        "scales": {"obs3": OBS3},
        "sections": [{"key": "C", "title": "COMPONENTS", "items": [
            {"key": "I", "text": "Links the past, present, and future experience.", "scale": "obs3"},
            {"key": "II", "text": "Integrates cognitive and emotional experience.", "scale": "obs3"},
            {"key": "III", "text": "Considers the experience from multiple perspectives.", "scale": "obs3"},
            {"key": "IV", "text": "States explicitly the lessons learned from the experience.", "scale": "obs3"},
            {"key": "V", "text": "Plans for future learning or behavior.", "scale": "obs3"}]}],
        "fields": [
            {"key": "clearly_stated", "label": "Were the experience and thoughts clearly stated?", "type": "text"},
            {"key": "components_described", "label": "Which of the components listed are well described? Which components are missing?", "type": "text"},
            {"key": "plans_realistic", "label": "Are the plans for future behavior realistic, achievable, and timebound?", "type": "text"},
            {"key": "recommendations", "label": "Recommendations:", "type": "text"}],
        "scoring": {"method": "none", "note": "No numerical grade."},
        "signatures": [{"role": "evaluator", "label": "Evaluator’s Name/Signature/Date"},
                       {"role": "resident", "label": "Resident’s name/ Signature/ Date", "kind": "acknowledgement"}],
        "flags": ["Printed form number is #8 (file name 11); kept distinct from resident MSF (#8) and SGD (file 12).",
                  "The paper itself has no printed layout; the resident writes it in the app, guided by the manual's five components."],
    })
    # ---- Form 12 SGD (printed #8)
    teacher = ["Defines the problem and objectives of the session",
               "Communicates effectively the materials to be covered (provides content and identifies areas of interest).",
               "Abstracts and condenses relevant information",
               "Encourages and guides the group through stages of development (Forming→Storming→Norming→Performing→Mourning)",
               "Able to handle conflicts, diagnose group problems and apply intervention strategies when needed",
               "Provides regular and timely feedback"]
    leader = ["Encourages everyone to participate, giving recognition for participation.",
              "Stresses the value of diversity of opinions and respect for peers.",
              "Facilitates learner interaction (enhance understanding, promoting teamwork).",
              "Works within a defined time frame."]
    members = [
        ("Group Member Task Roles (These are roles related to the task of selecting, defining, and solving a problem)", [
            "As Information Seeker: Asks for facts and information from other group members.",
            "As Opinion Giver: Offers opinions, ideas, and feelings from the group members.",
            "As Elaborator: Clarifies, interpret ideas, gives suggestions, clears confusions, defines necessary terms, gives examples, makes generalization, and indicates alternative and possible consequences.",
            "As Summarizer: Re-states suggestions after the group has discussed them, offers decisions or conclusions for the group to accept or reject.",
            "As Evaluator: Examines practicality and workability of ideas, evaluates alternative solutions and applies them to the real situation to see how they will work, compares group discussions and accomplishments with group standards and goals."]),
        ("Group Building and Maintenance Roles (These roles are oriented to the functioning of the group and participation, help to strengthen, regulate, and perpetuate group-centered attitudes and behaviors)", [
            "As a Harmonizer: Persuades members to analyze their differences constructively, searches for common elements in conflicts, tries to reconcile disagreement, eases tensions and increases enjoyment of group members.",
            "As a Gate Keeper: Keeps communication channels open, facilitates participation of others, and suggests procedures for discussing group problems."]),
        ("Individual Roles (These are roles that members perform to satisfy individual needs and are irrelevant to both task and function of the group)", [
            "As an Aggressor: Deflates status of other members by expressing disapproval of their values, acts on feelings by attacking group of varied problems or joking aggressively",
            "As a Blocker: Tends to be negative and stubborn, attempts to maintain or bring back issues after group has reported or passed them."])]
    mem_items = []
    for gi, (grp, its) in enumerate(members, start=1):
        for ii, txt in enumerate(its, start=1):
            mem_items.append({"key": f"{gi}.{ii}", "group": grp, "text": txt, "scale": "obs3"})
    T.append({
        "template_code": "F12-SGD", "form_no": "12", "printed_label": "PCP OBE-CBTP RTP-ACC Form # 8 2019",
        "title": "SMALL GROUP DISCUSSION", "kind": "group",
        "source_file": "PCP_OBE_Form_12_CBTP_SMALL_GROUP_DISCUSSION_RTP-ACC_2020.pdf", "edition": "2020", "pages": 1,
        "session_fields": [
            {"key": "topic", "label": "Topic / issue to be resolved:", "type": "text", "required": True},
            {"key": "date", "label": "Date:", "type": "date", "required": True},
            {"key": "members", "label": "Group members:", "type": "residents", "required": True},
            {"key": "sgd_type", "label": "Type of SGD conducted:", "type": "choice", "required": True,
             "options": ["Buzz group", "Brainstorming", "Free group discussion", "Round table discussion", "Role-playing."]}],
        "header_fields": NAME_YL_DATE,
        "instructions": ["I. Instructions: Identify during the small group activity if the following roles of the performers are Consistently, Occasionally or Not Observed."],
        "scales": {"obs3": OBS3, "s10": S10_SGD},
        "sections": [
            {"key": "T", "title": "I. Roles of the Teacher:", "items": [{"key": str(i), "text": t, "scale": "obs3"} for i, t in enumerate(teacher, 1)], "shared": True},
            {"key": "L", "title": "II. Roles of Group Leader:", "items": [{"key": str(i), "text": t, "scale": "obs3"} for i, t in enumerate(leader, 1)]},
            {"key": "M", "title": "III. Roles of Group Members:", "items": mem_items},
            {"key": "S", "title": "Assessment (1–10)", "items": [
                {"key": "I.a", "group": "I. Assessment of the SGD:", "text": "How did the group process go? (group dynamics and individual roles)", "scale": "s10"},
                {"key": "I.b", "group": "I. Assessment of the SGD:", "text": "Were the objectives of the SGD attained?", "scale": "s10"},
                {"key": "I.c", "group": "I. Assessment of the SGD:", "text": "Did the group give significant summaries and take home lessons for the topic?", "scale": "s10"},
                {"key": "II.a", "group": "II. End of SGD activities:", "text": "Submission of reflection paper.", "scale": "s10"},
                {"key": "II.b", "group": "II. End of SGD activities:", "text": "Short quiz (to assess cognitive aspect of the SGD) if any.", "scale": "s10", "optional": True},
                {"key": "III", "group": "III. Over-all Assessment:", "text": "Over-all Assessment", "scale": "s10"}]}],
        "fields": [{"key": "went_well", "label": "a. What went well during the SGD?", "type": "text"},
                   {"key": "improve", "label": "b. How may the SGD be further improved?", "type": "text"}],
        "scoring": {"method": "none", "note": "Over-all Assessment is entered by the evaluator; nothing is averaged."},
        "signatures": [{"role": "evaluator", "label": "Evaluator: Name and Signature (Date)"},
                       {"role": "resident", "label": "Resident’s Signature:", "kind": "acknowledgement"}],
        "flags": ["Printed form number is #8 (file name 12); kept distinct.",
                  "Section I (Roles of the Teacher) describes the facilitator; it is recorded once per session, not per resident.",
                  "Scale anchors printed with overlaps at 4 and 7 (see scale flags)."],
    })
    # ---- Forms 8, 9, 18, 7
    T.extend([form08(), form09(), form18(), form07()])
    # ---- Form 2 annual workplace assessment (structure kept as a reference record, entered by the Training Officer)
    T.append({
        "template_code": "F02-WPA", "form_no": "02", "printed_label": "PCP OBE-CBTP RTP-ACC Form # 2 2019",
        "title": "ANNUAL WORKPLACE ASSESSMENT TOOL FOR IM RESIDENT", "kind": "annual_record",
        "source_file": "PCP_OBE_Form_02_CBTP_Workplace_Assessment.pdf", "edition": "2019", "pages": 5,
        "header_fields": NAME_YL_DATE + [{"key": "topic_area", "label": "TOPIC / AREA:", "type": "text"},
                                         {"key": "inclusive_period", "label": "(INCLUSIVE PERIOD)", "type": "text"}],
        "instructions": ["This workplace assessment tool must be accomplished annually for each IM resident prior to completion of a particular Year Level rotation.",
                         "All spaces must be filled-up. Write N/A when appropriate."],
        "final_decision_options": ["Completed the 3yrs training program (date)", "For Promotion to YL (date of effectivity)",
                                   "For Extension (duration / inclusive dates)", "For Suspension (duration / inclusive dates)",
                                   "For Termination (date of effectivity)",
                                   "For lateral entry to another institution (effective date / specify name of institution)"],
        "signatures": [{"role": "training_officer", "label": "(Name / Training Officer / Signature) Date"},
                       {"role": "chair", "label": "(Name / Department Chair / Signature) Date"},
                       {"role": "medical_director", "label": "(Name / Medical Director / Signature) Date"},
                       {"role": "resident", "label": "Conforme: Name / Resident / Signature / Date"}],
        "review_status_override": "reference_only",
        "flags": ["Used as the source for promotion-related requirements (MPL 7, single summative, DOPS lists). The app never fills "
                  "'Final Decision'; that remains a manual, signed decision.",
                  "Not yet built as an interactive form (see coverage matrix)."],
    })
    T.append({
        "template_code": "F14-POMR", "form_no": "14", "printed_label": None,
        "title": "Problem-Oriented Medical Record (IDH)", "kind": "reference_only",
        "source_file": "PCP_OBE_Form_14_CBTP_Problem_Oriented_Medical_Records.pdf", "edition": "IDH", "pages": 1,
        "review_status_override": "excluded_patient_identifiers",
        "flags": ["This IDH sheet collects patient name, address, birthdate, contact number and hospital number. The app "
                  "must not collect these; it is listed in the register but not built."],
    })
    return T


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    templates = build()
    for t in templates:
        t.setdefault("version", 1)
        t.setdefault("flags", [])
        st = t.pop("review_status_override", None)
        t["review_status"] = st or ("extracted_unverified" if not t["flags"] else "needs_review")
        (OUT / f"{t['template_code']}.json").write_text(json.dumps(t, ensure_ascii=False, indent=1))
        n = sum(len(s.get("items", s.get("questions", []))) for s in t.get("sections", [])) + \
            sum(len(s["items"]) for s in t.get("skills", []))
        print(t["template_code"], t["review_status"], "items:", n,
              "sections:", [(s["key"], len(s.get("items", s.get("questions", [])))) for s in t.get("sections", [])][:8])


if __name__ == "__main__":
    main()
