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
| `tests/sql/30_live.sql` | 32 / 32 checks passed (time zone, so-far counts, activity scope, live signals, who may listen) |
| `tests/sql/40_actions_reminders.sql` | 51 / 51 checks passed (To do lists, named and self-resolving notices, reminders with dedupe/quiet hours/escalation, expiry, push devices and dispatch, contract batch logging, certify-all, sign-off order, draft discard) |
| `tests/push/webpush_roundtrip.py` | 7 / 7 checks passed (payload decrypts per RFC 8291 with the subscriber's keys; VAPID JWT verifies per RFC 8292; request headers) |
| `tests/e2e/vertical_slice.py` | 15 / 15 checks passed |
| `tests/e2e/modules.py` | 8 / 8 checks passed |
| `tests/e2e/print_forms.py` | 37 / 37 checks passed |
| `tests/e2e/live.py` | 4 / 4 checks passed (dev server: 30-second fallback) |
| `tests/e2e/actions.py` | 10 / 10 checks passed (demo sign-in chips, new request banner and bell count, To do → Respond, pre-sign check, log one case on two rows, ＋1 and Undo, search/filter, sign-off order, certify all) |

### Print on the original form

Signed records of Forms 3, 4, 5, 6, 7 (one mandatory procedure, one desirable skill), 9, 10 and 11, and an ER learning
contract, were printed to real PDFs with Chromium. pdfplumber then checked each PDF:

* **Pages:** each PDF has exactly the source form's pages at the source page size (letter, 8.5×13 and 8.5×14).
* **Positions:** each checked value sits inside the box measured from the source PDF. Examples:
  * Mini-CEX 8.00 in domain 1's overall-score cell and 7.50 in domain 4's;
  * CbD and Form 4 totals 8.00;
  * DOPS step and general-assessment scores in their own procedure's column;
  * Form 11 ticks in the Consistently and Not observed columns;
  * contract counts "4 · X" and "3 ✓" and "⊗" in the tally and certified columns.
* **Phone:** the filled form fits a 390-px-wide screen and shows the Print / Save as PDF button.

### CI on GitHub (real Supabase stack)

The CI run for commit `c7527a7` on `main` passed. It started a real local Supabase stack (GoTrue sign-in, PostgREST,
Realtime, pg_cron), applied all migrations and the demo seed, and ran:

| Suite | Result |
|---|---|
| Database checks | 176 / 176 |
| Web Push encryption and signing | 7 / 7 |
| Browser: notifications, To do and contract logging | 10 / 10 |
| Browser: vertical slice | 15 / 15 |
| Browser: print on the original form | 37 / 37 |
| Browser: modules | 8 / 8 |
| Browser: live dashboard over real Realtime | 4 / 4 — another user's request appeared in Recent activity, and a changed grid cell updated and was highlighted, each in under a second, without reloading |

### Hosted project (after every deploy)

`scripts/smoke_hosted.py` ran against the live site and the hosted Supabase project: 14 / 14 checks passed. They cover
sign-in, roles, the officer grid and activity feed, refusal of public sign-up, and the live channel: the Training Officer
may join `dept`, and a resident is refused.

The deploy also calls the `push-dispatch` function: HTTP 200 with the dispatch secret, 403 with a wrong one. A one-off
pipeline test on the hosted project then created a notice for a throwaway device whose address pointed back at the
project. The database trigger called the function through pg_net within 2 seconds. The function encrypted and sent the
alert, the device answered 403 and was switched off as designed, and the test rows were removed. pg_cron runs the
push check every minute (seen succeeding), reminders at 08:00 and 13:00 Manila, and request expiry at 00:10.

### Audit of the live logs (19 Dec 2026)

| Finding in the hosted logs | Cause | Fix |
|---|---|---|
| `sign_assessment` 400 | Signing without feedback on a completed domain ("Write feedback for …") | Pre-sign check lists what is missing and jumps to the field |
| `sign_contract` 409 | Final sign-off tried before the initial one | Only the next valid line is offered, to the right person; clearer message |
| Two "Evaluate now" drafts never finished | No reminder, no way to discard | On the evaluator's To do; reminder after 48 h; **Discard draft** |
| A Mini-CEX request waited with no answer; all notices unread | Notices were only a dot on the bell | To do count, banner, push alerts, daily reminders, escalation digest |
| ~20 failed sign-ins in a minute from one phone | Typing demo credentials | One-tap demo role chips on the sign-in page (demo mode only) |
| 401 on `whoami` on every sign-in page view | The "database ready" check called a protected function | Anonymous `app_status` health check |
| 401s after the phone slept | Parallel token refreshes raced (refresh tokens rotate) | One shared refresh; renewal 2 minutes before expiry |
| Requests never expired | `expire_overdue` was never scheduled | Nightly pg_cron job; the resident is told |
| To-do query took 2.1 s | Postgres JIT compilation on a many-branch query | JIT off for the database (12 ms) |

This confirms that the local API emulator behaves like the real Supabase API for everything these tests use. The logs
and screenshots are on the `ci-results` branch.

## Not run here (gaps)

* **Edge Function `admin-invite`** and the email invitation flow: not executed (no Deno or hosted project here).
* **Push delivery to a real phone** (Apple, Google or Mozilla push service): not testable here. The encryption and
  signing match the standards (tested), and the hosted pipeline was proven up to the push service. Turn alerts on and
  tap *Send a test alert* on a real device to confirm.
* **Email reminders:** not built (needs the department's email service).
* **Real iPhone Safari:** only emulated (Chromium with an iPhone viewport and user agent).
* **No dedicated tests** for Forms 3, 4, 9 and 10, the failed-save recovery path, request expiry, ATO section scoping,
  or roster import.
* **Not built:** see [COVERAGE.md](COVERAGE.md).

**Next module to build:** Form 12 Small Group Discussion. After that: conference records linked to Form 4, the exam-result
screens, and the Configuration editing screens (settings, review-flag resolution, publishing).
