# IDH IM Residency Portfolio

Phone-first web app for the Department of Internal Medicine, Iloilo Doctors’ Hospital, Inc.: PCP OBE-CBTP workplace
assessments, learning contracts, multi-source feedback and the department requirement grid.

> **Demo status.** Fictional data only. Not an official PCP document; no claim of accreditation or legal validity.
> Production data stays disabled until the department completes its privacy and access review (see *Going live*).

| Area | Status |
|---|---|
| Vertical slice: sign-in → resident request → consultant Mini-CEX → signature → release → acknowledgement → officer grid | Built and tested |
| CbD, DOPS, One-Minute Teacher, Oral/OSCE, GR/CMC/M&M forms | Built (generic form engine); CbD and DOPS tested |
| Reflection (Form 11), self-assessment (Form 9) | Built; reflection tested end to end |
| Resident MSF (Form 8), faculty MSF (Form 18, section E rule) | Built and tested (confidentiality, minimum group size, N/A handling) |
| 20 learning contracts (Form 13), reported vs certified counts | Built and tested (Cardiology example) |
| **PDF on the original form**: signed records printed on the actual PCP/IDH form pages (scores, circles, ticks, feedback, sign-offs) | Built and tested for Forms 3, 4, 5, 6, 7, 9, 10, 11 and all 20 learning contracts |
| **Live Training Officer dashboard**: grid, activity feed and counts update by themselves within seconds when anyone acts (Supabase Realtime, private channels); falls back to refreshing every 30 s | Built and tested (CI on the real Supabase stack) |
| Small Group Discussion (Form 12), conferences, exam-result screens, Annex A mapping, rotation summaries | **Not built** — see [docs/COVERAGE.md](docs/COVERAGE.md) |

Full matrix: [docs/COVERAGE.md](docs/COVERAGE.md) · what was actually tested: [docs/TEST_REPORT.md](docs/TEST_REPORT.md).

## How it is built

* **Front end** (`web/`): plain TypeScript compiled with `tsc` to ES modules. There is no framework and nothing to install
  except TypeScript. It is a static site, so it can be hosted on GitHub Pages. The prompt preferred Next.js, but package
  installs were blocked in the build environment, so this equivalent supported stack was used so that everything could
  be compiled and tested there.
* **Back end**: Supabase Auth and PostgreSQL. Tables live in schema `app`, which the REST API does not expose.
  Clients can only call the functions in `public` (`/rest/v1/rpc/<name>`, body `{"p": {...}}`):
  * write functions are `security definer` and check the caller explicitly;
  * read functions are `security invoker`, so row-level security decides what comes back;
  * every `app` table has RLS forced on;
  * the browser holds no privileged key.
* **Edge Function** `admin-invite` sends invitation emails with the service key, server-side only.
* **Live updates**: database triggers send a change *signal* over Supabase Realtime Broadcast on private channels —
  `dept` (Training Officer and Training Core) and `person:<id>` (each person's own queue, home and bell). Who may listen
  is decided by RLS on `realtime.messages`. A signal holds no record content (only "this kind of record changed for this
  resident"); the screen then re-reads through the normal permission-checked API. An MSF response never signals the
  person being rated. Without a connection the screens refresh every 30 seconds.
* **Dates** follow the department's time zone (Asia/Manila) in the database, so "today", due and overdue are Manila
  dates, not UTC.
* **Templates** are data. Wording, items, scales, anchors and signers come from the PDFs (`scripts/build_templates.py`,
  `scripts/extract_contracts.py`). Doubtful fields carry review flags, and a template with open flags cannot be
  *published*. In demo mode, unpublished templates may be used.

```
web/                      static app (src/*.ts → dist/*.js), print.html for printable forms and portfolios
supabase/migrations/      schema, RLS, workflow, modules, generated reference data (templates, register, draft grid)
supabase/seed.sql         DEMO accounts and fictional data
supabase/functions/       admin-invite Edge Function
data/                     extracted templates (JSON) and the source register
scripts/                  extraction, reference-data generator, local dev server (Supabase API emulator)
tests/                    SQL tests (tests/sql), browser tests (tests/e2e), local runner
docs/                     coverage matrix, test report
```

## PDF on the original form

Once a record is signed, the resident (and anyone else allowed to see it) can tap **PDF on the original form**. The page
shows the real form — the source PDF page as the background — with the signed values placed where the paper form has
them: scores in the Score column, the chosen number circled (Forms 3 and 9), ticks in the observation columns, the
Formative/Summative box ticked, feedback in its space, and the electronic sign-offs on the signature lines. **Print / Save
as PDF** produces the PDF (on iPhone: Print → Share → Save to Files). Positions were measured from the PDFs by
`scripts/build_print_layouts.py` (output in `web/forms/`). Long feedback that does not fit its space continues on an
attached page; scores, names and sign-offs are never cut. Each page carries a small footer with the record number and
"unofficial copy". The resident's printable portfolio uses the same forms.

MSF (Forms 8 and 18) is never printed per respondent, by design. Form 12 is not built, and Forms 2 and 14 are reference
only.

## Demo accounts (fictional — demo databases only)

Password for all: `Demo-Portfolio-2027!`

| Email | Roles |
|---|---|
| res1@demo.idh.test … res4@demo.idh.test | Residents, YL I / II / III / II |
| consultant@demo.idh.test | Consultant, Section Head (Cardiology); supervises Wards, evaluates Cardiology rotators |
| consultant2@demo.idh.test | Consultant with no assignments (used to test denial) |
| core@demo.idh.test | Training Core Faculty and consultant; mentor of res1 and res2 |
| to@demo.idh.test | Training Officer and consultant (two workspaces, one account) |
| chair@demo.idh.test | Chair and Training Core Faculty |
| admin@demo.idh.test | Account administrator (no access to evaluations or MSF) |

## Run it locally

You need PostgreSQL 15+ (`psql`, a server you can create databases on), Python 3 and TypeScript (`tsc`).

```bash
tests/run_local.sh -h 127.0.0.1 -p 5432 -U postgres     # builds a throwaway DB, applies everything, runs the SQL tests
SKIP_SQL_TESTS=1 tests/run_local.sh -h 127.0.0.1 -p 5432 -U postgres   # fresh demo DB without running the tests
tsc -p web                                               # compile the front end
python3 -I scripts/dev_server.py --web web --port 8787 --psql "-h 127.0.0.1 -p 5432 -U postgres -d portfolio_test"
# open http://127.0.0.1:8787 and sign in with a demo account
```

`scripts/dev_server.py` stands in for the hosted Supabase API on your machine. It serves the site and handles sign-in
and `/rest/v1/rpc/*` calls the way PostgREST does: every call runs as role `authenticated` with the JWT claims set, so
the real RLS and function checks apply. Its tokens are local placeholders, so use it for testing only. CI runs the same
browser tests against a real local Supabase stack.

Browser tests (with the dev server running on a fresh demo DB): `python3 -I tests/e2e/vertical_slice.py http://127.0.0.1:8787`,
`python3 -I tests/e2e/print_forms.py http://127.0.0.1:8787 "<psql options>"` and `python3 -I tests/e2e/modules.py http://127.0.0.1:8787`.
To rebuild the form backgrounds and positions, put the source PDFs in `sources/pdf/` and run `python3 -I scripts/build_print_layouts.py .`.

## Deploy (GitHub Pages + Supabase)

The hosted project is **idh-im-residency-portfolio** (Singapore, ref `jkoyyqjlrnximhhygfem`). Its public settings are
in `deploy/hosted.json`.

1. **Database.** The workflow `.github/workflows/deploy-db.yml` applies the migrations through the Supabase Management
   API and records them like the Supabase CLI. On a fresh demo project it also loads the demo seed, then sets Auth
   (sign-up off, email provider on, site URL and redirect) and deploys `admin-invite`. It runs on every push to `main`
   that touches the database, or by hand.
   * It needs one repository secret, **`SUPABASE_ACCESS_TOKEN`**: Supabase dashboard → Account → Access Tokens →
     Generate. Then in GitHub: Settings → Secrets and variables → Actions → New repository secret.
   * A scoped token is enough: resource = this project only; **Read and write** on Database, Project settings, Auth
     config, Edge Functions and Edge function secrets.
   * Without the secret the run fails with a message saying so; a green run always means the database was deployed.
     The log ends with a `check:` line (migrations recorded, people, template versions, API ready).
   * The last step, `scripts/smoke_hosted.py`, tests the live deployment as a browser would: the site loads and points
     at this project, the API functions exist, public sign-up is refused, a demo resident and the demo Training Officer
     can sign in, the resident is refused the officer grid, and a wrong password is refused.
   * Until the database is deployed, the sign-in page shows a red notice that the database is not set up yet.
2. **Site.** Every green CI run on `main` publishes `web/` to the `gh-pages` branch. Turn Pages on once: Settings → Pages
   → Deploy from a branch → `gh-pages` / root. The site is then at https://67k9g6gyh2-sketch.github.io/IDH-REQUIREMENT-TRACKER/
3. **Email.** Supabase's built-in mailer sends only to members of the Supabase organization and is rate-limited. To
   invite residents and consultants by email, add custom SMTP (Authentication → Emails → SMTP settings).

## Going live (department decisions first)

* Settings marked **proposed** need confirmation in Configuration:
  * release policy;
  * Mini-CEX credit rule;
  * how MPL 7 is applied;
  * DOPS qualifying rule;
  * request expiry;
  * MSF minimum group size;
  * draft grade weights (no grade is ever calculated while `calculation_enabled` is false).
* The **requirement grid** is a draft. It was seeded from the build prompt's description of the IDH 2024 manual p. 51
  grid, which was not supplied. Check the column alignment first. DOPS scope and short-exam frequency are **unresolved**.
* **Templates**: resolve the review flags (173 across the 33 templates), then publish each template.
* Privacy: the app collects no patient names, chart or hospital numbers, photos or raw charts. It uses opaque case
  codes, and free-text fields carry warnings. To enable real data:
  * do it only after the departmental privacy and access review;
  * set `environment.mode` to `production` (only published templates are then usable);
  * set the repository variable `PRODUCTION_DATA=enabled`;
  * load **no** demo seed.
