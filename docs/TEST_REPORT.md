# Test report — 19 Dec 2026

## Test environment

* **Database:** PostgreSQL 16 with a small stand-in for Supabase roles, `auth.users` and `auth.uid()`
  (`tests/supabase_stub.sql`). It runs every migration, the demo seed and the SQL tests on a fresh database.
* **Browser:** Chromium 158 via Playwright, against `scripts/dev_server.py`. That script emulates GoTrue password
  sign-in and PostgREST RPC: each call runs as role `authenticated` with JWT claims, so RLS and the function checks are
  the real ones.
* **Devices:**
  * phone viewport 390×844 with an iPhone Safari user agent, touch and mobile emulation;
  * desktop 1280×900.
* **Front end:** compiled with TypeScript in strict mode, with no errors.

## Results

| Suite | Result |
|---|---|
| `tests/sql/10_minicex_workflow.sql` | 44 / 44 checks passed |
| `tests/sql/20_modules.sql` | 49 / 49 checks passed |
| `tests/e2e/vertical_slice.py` | 15 / 15 checks passed |
| `tests/e2e/modules.py` | 8 / 8 checks passed |

### SQL suites

**Isolation and access**
* A resident cannot open another resident's evaluation by id (404) or load their portfolio (403).
* Direct table reads return no rows; direct writes are refused (42501).
* An unassigned consultant is not offered as an evaluator. They cannot be requested, open the request, start an
  evaluation, or open a contract.
* Training Core (mentor) and the Training Officer can evaluate their assigned residents. The Training Officer is
  refused for unassigned residents.

**Mini-CEX**
* 7, 8, 9, 8 → **8.00**.
* An incomplete domain has no score, and no composite score exists.
* A domain of (6, 6, 7, 6) → 6.25, which marks the attempt below MPL. A reassessment is indicated.
* Credit is given only after acknowledgement.

**Workflow integrity**
* A duplicate tap returns the same request; a second open request is rejected (409).
* A stale row version is rejected (409). Out-of-range and unknown items are rejected by the server.
* Signed records are locked and cannot be signed twice.
* Reopening needs a reason and withdraws credit. Re-signing creates version 2; version 1 is kept.

**DOPS**
* A summative attempt is refused until the 4 teaching steps are recorded.
* A missed step is detected, marked "repeat" and never credited.
* An assisted mandatory skill earns no credit.
* A qualifying unassisted summative is credited; a second qualifying one adds no credit. All 4 attempts are kept.

**Reassignment**
* Reassigning to an unassigned person is refused.
* The officer sees the declined request as unassigned and reassigns it.
* The previous evaluator loses access; the new one sees it as pending.

**CbD and reflection**
* CbD: only a proposed case can be selected; 81 ÷ 10 = 8.10.
* Reflection: an empty one cannot be submitted, and a numeric grade is rejected. A reviewed reflection completes its
  requirement.

**Learning contract (Cardiology, secondary hypertension, recommended minimum 5)**
* 4 reported, 3 certified, 1 read-only → 3/5 certified. Reading is not counted.
* Duplicate case links are refused, and residents cannot certify their own entries.
* A row with no entries stays unrecorded.

**MSF**
* Form 18 about Training Core: section E is hidden and an E answer is rejected. About the Training Officer: E is shown.
* Answering twice is refused.
* The subject (the Training Officer, who also holds a consultant role) cannot open the report before release, cannot
  read raw responses (42501), and cannot see invitations.
* Fewer than 3 responses → suppressed.
* N/A is excluded from the mean and counted separately; unanswered items count as missing, never as zero.
* The reviewer releases only selected comments: an identifying comment was withheld. No respondent id appears.

**Exports and administration**
* A consultant cannot export.
* A resident's CSV holds only their own rows, and files are labelled UNOFFICIAL-DRAFT.
* The account administrator sees no evaluations and cannot open the grid.
* Nobody can grant themselves a role, and the Training Officer cannot create account administrators.
* A template with open review flags cannot be published.

### Browser suites (vertical slice and modules)

**Sign-in**
* The login page has show-password and reset; a wrong password is refused.

**Resident request (phone)**
* The resident's Today screen shows the rotation and supervisor.
* One tap from a requirement prefills resident, year level, rotation and requirement. The unassigned consultant is not
  offered.
* Another resident opening the request URL gets "Evaluation not found".

**Consultant evaluation (phone)**
* The consultant accepts and scores all four domains. Autosave shows "Saved <time>", and the screen shows 8.00 for
  7, 8, 9, 8.
* The review sheet, attestation and signature work; the next task is offered.

**Resident acknowledgement (phone)**
* The resident sees the released feedback and next step and acknowledges it.
* Requirements show "1/12 full year".

**Officer**
* The Department grid (desktop) shows the result and drills down to the named request.
* The officer assigns an evaluator from the resident sheet.
* Switching from Training Officer to Consultant uses the same account and shows the new role and scope.
* On a phone, the grid is shown as cards: no wide table and no sideways scrolling.

**Modules (phone)**
* Reflection: write, autosave, submit, review (five components, no grade), acknowledge.
* Contract: log one encountered and one read-only entry; the consultant certifies → "1/5 certified · 1 reported".
* Form 18: set up by the Training Officer, answered by a resident. Section E is hidden, N/A is accepted, and the survey
  states it is not anonymous.

No uncaught JavaScript errors occurred in either browser suite.

## Not run here (gaps)

* **Real Supabase API.** PostgREST and GoTrue were emulated locally. The same browser suites are wired to run against
  `supabase start` in CI (`.github/workflows/ci.yml`), but CI has not run yet because the repository does not exist.
* **Edge Function `admin-invite`** and the email invitation flow: not executed (no Deno or hosted project here).
* **Real iPhone Safari:** only emulated (Chromium with an iPhone viewport and user agent).
* **No dedicated tests** for Forms 3, 4, 9 and 10, the failed-save recovery path, request expiry, ATO section scoping,
  or roster import.
* **Not built:** see [COVERAGE.md](COVERAGE.md).

**Next module to build:** Form 12 Small Group Discussion. After that: conference records linked to Form 4, the exam-result
screens, and the Configuration editing screens (settings, review-flag resolution, publishing).
