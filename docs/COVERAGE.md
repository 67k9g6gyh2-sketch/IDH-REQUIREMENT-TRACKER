# Coverage matrix

Status as of 19 Dec 2026, from the code in this repository and the tests in [TEST_REPORT.md](TEST_REPORT.md).

**Key**
* **Built** — implemented in the database and the UI.
* **Tested** — covered by an automated test that passed.
* **Unverified** — built, but the source wording still carries review flags, or the build has no automated test yet.
* **Missing** — not built.

## By source document

| Source (file → template) | Printed no. | Status | Notes |
|---|---|---|---|
| Form_05 MINICEX 2020a → `F05-MINICEX` | #5 | **Built, tested** | Covered: request, accept/decline, private autosave, 4 domains × 4 items on 1–10, sum ÷ 4 per complete domain (incomplete domains stay incomplete, no composite), domain feedback, attestation, release, acknowledgement, credit, correction as a new version, print. *Flag:* the form prints signature lines per domain; one signature covers all completed domains. |
| Form_06 CBD 2020 → `F06-CBD` | #6 | **Built, tested** | Covered: the resident proposes case codes, the evaluator selects one, 10 items ÷ 10, over-all feedback, both signatures. |
| Form_07 DOPS 2020a → `F07-DOPS` | #7 | **Built, tested** | Covered: 8 mandatory procedure checklists (steps parsed from the PDF) plus the p. 11 general assessment (10 items per mandatory skill, added after the first build — flagged), 10 desirable skills (generic 10-item page), assistance level, the 4 teaching steps required before summative, a missed step means repeat, one credited summative per skill, every attempt kept, DOPS history. *Flags:* Form 2 lists 11 desirable skills (adds PD Set-up). How "7 or better" is derived from the step scores is a *proposed* rule. |
| Form_08 MSF 2020 → `F08-MSF-RES` | #8 | **Built, tested** (via Form 18 engine) | Covered: 1–5 + N/A (D.1 has no N/A, as printed), narrative, profession/position required, respondents stored apart from reports. *Not in UI:* linking a campaign to a grid requirement. |
| Form_09 SelfAssessment 2020 → `F09-SELF` | #9 | **Built, unverified** | Covered: 43 items on the frequency scale, three resident narratives, Training Core feedback and sign-off. No automated test yet. |
| Form_10 ONEMINUTE 2020 → `F10-OMT` | #10 | **Built, unverified** | Covered: background, impression, the five components, both signatures (resident = acknowledgement). Runs on the generic engine; no dedicated test. |
| Form_11 Reflection 2020 → `F11-REFLECT` | **#8** (file 11) | **Built, tested** | Covered: resident writes with autosave, explicit submission, reviewer ticks the 5 components (no grade), feedback, acknowledgement. Event-driven reflections allowed. Kept distinct from MSF #8. |
| Form_12 SMALL GROUP DISCUSSION 2020 → `F12-SGD` | **#8** (file 12) | **Missing** (template extracted) | Not built: shared session (topic, date, members, type) with private individual observations. *Flag:* printed anchors overlap (4 and 7). |
| Form_03 ORAL 2020 → `F03-ORAL` | #3 | **Built, unverified** | Covered: answer lines with Agree/Disagree, comments, 8 score lines; no total is computed, as the form prints none. No dedicated test. |
| Form_04 GR/CMC/M&M 2020 → `F04-CONF` | #4 | **Built, unverified** | Covered: 10 items ÷ 10 and evaluator signature only; completes on release. *Missing:* link to a conference record. |
| Form_18 MSF Faculty 2024 → `F18-MSF-FAC` | #18 | **Built, tested** | Covered: section E is shown and accepted only for the Chair/Training Officer; independent reviewer; minimum group size; suppression; reviewer-selected comments; the subject sees only the released summary; raw responses unreadable. Not called anonymous. |
| Form_13 × 20 learning contracts → `LC-*` | #13 | **Built, tested** (Cardiology example, plus an ER print test), **unverified** wording | Covered: the structure of each PDF kept as ordered text, case tables and schedules; ≈1,700 case rows with recommended minimum *as printed*; encountered / read only / no idea / unrecorded; a case links once per row; row-level certification; reported vs certified; additional goals; initial and final sign-off by the printed signers. *Flags:* 173 notes, mostly ranges such as "5-10 each", blanks and stitched labels. *Partial:* the "ethical issues on ___" blank has no input yet. Rheumatology was uploaded although the prompt lists 19 contracts, so it is included and flagged. |
| Form_02 Workplace Assessment → `F02-WPA` | #2 | **Reference only** | Used as the source for MPL 7, single summative and the DOPS lists. Annual tool and Final Decision not built; promotion is never inferred. |
| Form_14 POMR → `F14-POMR` | — | **Excluded** | Collects patient identifiers; registered, not built. |
| OBE Manual Rev 1.0 (Dec 2021) | — | Reference | Reflection components (p. 49). It is **not** the "IDH 2024 manual p. 51 grid", which was not supplied. |
| Annex A Terminal Competencies | — | **Missing** | No outcome mapping yet. It exists in the separate Case Tracker. |
| IDH_IM_Form_Sources.txt | — | Not supplied | Templates were extracted from the PDFs instead. |

## By requirement in the build prompt

| Requirement | Status |
|---|---|
| Login, show password, reset, sign out, invitation activation | Built. Email invitation needs the hosted Edge Function, which was not run here. |
| Roles only from approved assignments; no self-grant; multi-role workspace switch showing role and scope | **Tested** |
| Academic year, YL I–III, section, rotation dates, named supervisor, history kept on promotion | Data model and RPCs built. Rotation and evaluator assignment from the resident sheet is **tested**. Promotion has no UI (RPC `admin_set_resident`). |
| Permissions enforced in the database (resident isolation, unassigned consultant denied, Training Core and Training Officer evaluate assigned residents) | **Tested** (SQL + browser) |
| ATO scoped delegation; Section Head / Chair as assignable responsibilities | Built (role scope by section); not separately tested |
| Account administration separated from confidential feedback | **Tested** |
| Resident home (today, due, overdue, awaiting evaluator, returned, released, progress by month/rule/year, one next action, one-tap prefilled request, suggested evaluators) | **Tested** |
| Consultant queue (pending, upcoming, drafts, awaiting release, completed; urgency sort; Evaluate now; next task after signing) | **Tested** |
| Training Core: evaluator queue + mentees grid + drill-down | Built. *Missing:* agreed follow-up dates, competency gaps. |
| Training Officer: My evaluations / Department; grid with year/month/rotation/evaluator/status filters; drill-down; workload; unassigned; overdue signatures; residents needing support; no rankings | **Tested** (grid, drill-down, reassignment, phone card layout) |
| Requirement instances per resident/period/slot; repeated attempts without duplicate credit; separate requirement / assessment / outcome / release status | **Tested** |
| Declined / returned / cancelled / expired / reassigned / overdue handling; evaluator vs resident delays | Built. Reassignment and decline are **tested**; expiry is an RPC only. |
| Duplicate submissions, stale edits, locked signed versions, corrections with reason and new version | **Tested** |
| In-app notifications without sensitive content | Built. *Missing:* configurable reminders. |
| Draft grid seeded from the prompt (M1–M12) | Built as a draft ruleset. Preview and generation exist as an RPC with no UI. Not verified against the original grid. |
| Grades | Not calculated, by design; draft weights stored as *proposed* |
| Exam results (entered by authorized staff, verified by a second person) | RPC only; **missing UI** |
| Conference tracking (date, case ref, title, presenter, moderator, reactor, consultants present, evidence) | Table only; **missing** API and UI |
| Printable individual forms and resident portfolio with source references and signatures | **Tested**: printed on the original form pages for Forms 3, 4, 5, 6, 7 (each mandatory procedure page plus the p. 11 general assessment, and the desirable-skills page), 9, 10, 11 and all 20 learning contracts. Values sit in the boxes measured from the PDFs. The footer says "unofficial copy". A text summary print is also available. |
| Monthly / annual grids, rotation summaries | Grid prints from the browser. Rotation summaries **missing**. |
| DOPS history | Built |
| Restricted CSV exports with the same access checks | **Tested** |
| Settings editing, template flag resolution and publishing | RPCs `resolve_template_flag` / `publish_template` exist (publishing with open flags is **tested** as refused). **Missing:** settings-editing UI and flag-resolution UI. |
| Autosave on the server with last-saved time; no loss on failed save | Built (draft kept on the device until the server confirms). Autosave is **tested**; failed-save recovery is not. |
| Private file storage | Not used: no uploads were built |
| Audit trail | Built (`assessment_events`, `audit_log`). *Missing:* audit viewer. |

## Live dashboard (added 19 Dec 2026)

| Item | Status | Notes |
|---|---|---|
| Training Officer grid updates without reloading | **Built, tested** | Realtime Broadcast on private channel `dept`; changed cells are highlighted. CI checks it on the real Supabase stack; the dev server checks the 30-second fallback. |
| Recent activity feed (who did what, when) | **Built, tested** | Assessment events, submissions, contract certification, exam entry; last 30 days. Never scores, feedback, notes, reasons or case codes. Training Core sees assigned residents only. |
| Personal live updates (resident home, evaluator queue, bell) | **Built** | Channel `person:<id>`; covered by SQL tests of who receives which signal, not by a dedicated browser test. |
| Grid counts "so far" | **Built, tested** | Required so far = windows opened by today (current month included) + anything done ahead of time. Replaces "due to date", which showed 0/0 beside a completed item. |
| Grid columns in program order; unresolved rules listed | **Built, tested** | DOPS and short exam are named as "not tracked until the department sets the rule". |
| Manila time zone for all date logic | **Built, tested** | Database, `authenticated` and `anon` roles set to Asia/Manila. |
| Section tabs pinned on phones | **Built, tested** | The header scrolls away; the tabs stay at the top. |

## Notifications, reminders and contract logging (added 19 Dec 2026)

| Item | Status | Notes |
|---|---|---|
| To do list per person (bell count, Home Screen badge, Today/queue cards, `#/todo`) | **Built, tested** | Computed from the records; empties itself. |
| Notices name who and what; resolve themselves | **Built, tested** | e.g. "Dr. Ana Dela Cruz requests a Mini-CEX"; answered/acknowledged items stop counting as unread. |
| In-app banner when a notice arrives | **Built, tested** | Via Realtime (CI) or the 30-second fallback. |
| Push alerts (Web Push), Home Screen app (manifest, icons, service worker) | **Built, tested up to the push service** | Encryption/VAPID verified against the RFCs; hosted pipeline proven; real-device delivery to be confirmed by the user. iPhone needs Add to Home Screen (iOS 16.4+). |
| Daily reminders (08:00, 13:00 Manila), quiet hours, Training Officer escalation | **Built, tested** | Thresholds in `reminder_policy` are **proposed**. |
| Nightly request expiry | **Built, tested** | Was never run before; now scheduled; the resident is notified. |
| Email notifications | **Missing** | Needs custom SMTP or an email API key. |
| Contract: ＋1, one case on several rows, auto case codes, Undo, search and filters, progress | **Built, tested** | |
| Contract: certify all, per-entry certify, certifier notified | **Built, tested** | |
| Contract: sign-off lines only for the right person, in order; final opens in the last week | **Built, tested** | |
| Evaluation: pre-sign check (missing feedback, evaluation type, case selection) | **Built, tested** | |
| Evaluation: discard an unsigned "Evaluate now" draft | **Built, tested** | |

