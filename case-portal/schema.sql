-- Case portal schema (Cloudflare D1 / SQLite).
--
--   npx wrangler d1 execute api-case-portal --remote --file=case-portal/schema.sql
--
-- Applying this twice is safe: every object is created IF NOT EXISTS.

-- Staff accounts. There is no self-signup — an admin creates every account,
-- and deactivating is preferred over deleting so a case keeps showing who it
-- was assigned to.
CREATE TABLE IF NOT EXISTS users (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  username      TEXT    NOT NULL UNIQUE,
  display_name  TEXT    NOT NULL DEFAULT '',
  pass_hash     TEXT    NOT NULL,           -- PBKDF2-SHA256, hex
  pass_salt     TEXT    NOT NULL,           -- per-user, hex
  iterations    INTEGER NOT NULL,           -- recorded per user so it can be raised later
  role          TEXT    NOT NULL CHECK (role IN ('admin','investigator')),
  active        INTEGER NOT NULL DEFAULT 1,
  created_at    TEXT    NOT NULL,
  last_login_at TEXT
);

-- Server-side sessions. Only the SHA-256 of the cookie value is stored, so a
-- leaked database still does not hand anyone a usable session cookie.
CREATE TABLE IF NOT EXISTS sessions (
  token_hash TEXT PRIMARY KEY,
  user_id    INTEGER NOT NULL REFERENCES users(id),
  created_at TEXT NOT NULL,
  expires_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_sessions_user ON sessions(user_id);

-- Every intake submission. payload holds the form exactly as submitted; the
-- columns beside it are denormalised copies so the case list can be filtered
-- and searched without parsing JSON on every row.
CREATE TABLE IF NOT EXISTS submissions (
  id           INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no      TEXT    NOT NULL UNIQUE,
  kind         TEXT    NOT NULL CHECK (kind IN ('consumer','claims')),
  service      TEXT,
  status       TEXT    NOT NULL DEFAULT 'new'
                 CHECK (status IN ('new','assigned','in_progress','closed')),
  assigned_to  INTEGER REFERENCES users(id),
  client_name  TEXT,
  client_email TEXT,
  client_phone TEXT,
  subject_name TEXT,
  carrier      TEXT,
  claim_number TEXT,
  payload      TEXT    NOT NULL,
  created_at   TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_sub_created  ON submissions(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_sub_assigned ON submissions(assigned_to);
CREATE INDEX IF NOT EXISTS idx_sub_claim    ON submissions(claim_number);
CREATE INDEX IF NOT EXISTS idx_sub_kind     ON submissions(kind);

-- Login throttling, keyed by username. Counting in the database rather than in
-- memory means the lockout survives the Worker being recycled between requests.
CREATE TABLE IF NOT EXISTS login_fails (
  username     TEXT PRIMARY KEY,
  fails        INTEGER NOT NULL DEFAULT 0,
  locked_until TEXT
);

-- Invitations. There is no way to create an account except by redeeming one of
-- these, and only an admin can issue them. The invitee chooses their own
-- password when they redeem it, so nobody — including the admin who invited
-- them — ever knows it. Only the SHA-256 of the token is stored, so the
-- database does not contain a redeemable link.
CREATE TABLE IF NOT EXISTS invites (
  token_hash   TEXT PRIMARY KEY,
  username     TEXT    NOT NULL,
  display_name TEXT    NOT NULL DEFAULT '',
  email        TEXT,
  role         TEXT    NOT NULL CHECK (role IN ('admin','investigator')),
  created_by   INTEGER NOT NULL REFERENCES users(id),
  created_at   TEXT    NOT NULL,
  expires_at   TEXT    NOT NULL,
  used_at      TEXT,
  revoked_at   TEXT
);
CREATE INDEX IF NOT EXISTS idx_invites_user ON invites(username);

-- Ingest rate limiting, one row per minute. The intake form is public, so its
-- ingest key is public too; this is what actually stops the table being
-- flooded. Losing a minute of portal writes never costs a client anything —
-- the form delivers by email independently of this.
CREATE TABLE IF NOT EXISTS ingest_rate (
  minute TEXT PRIMARY KEY,
  n      INTEGER NOT NULL DEFAULT 0
);

-- ---------------------------------------------------------------------------
-- Case workspace (HANDOFF.md priorities 1-4 and 7). All additions are NEW
-- tables keyed by case_no, never ALTERs of existing ones, so applying this
-- file to a live database is still safe and still idempotent.

-- Case categories. Seeded below, and admins can add more from the portal —
-- the application reads this table rather than hard-coding the list.
CREATE TABLE IF NOT EXISTS case_types (
  id     INTEGER PRIMARY KEY AUTOINCREMENT,
  label  TEXT    NOT NULL UNIQUE,
  side   TEXT    NOT NULL CHECK (side IN ('insurance','private')),
  active INTEGER NOT NULL DEFAULT 1
);
INSERT OR IGNORE INTO case_types (label, side) VALUES
  ('Workers'' Compensation Surveillance','insurance'),
  ('Liability / Bodily Injury Surveillance','insurance'),
  ('Disability Surveillance','insurance'),
  ('SIU / Fraud','insurance'),
  ('Field Investigation / Canvass','insurance'),
  ('Recorded Statement','insurance'),
  ('Scene Investigation','insurance'),
  ('Background / Social Media','insurance'),
  ('Asset / Business Investigation','insurance'),
  ('Adultery / Infidelity','private'),
  ('Child Custody','private'),
  ('Domestic / Cohabitation','private'),
  ('Background Investigation','private'),
  ('Locate / Skip Trace','private'),
  ('Civil Investigation','private'),
  ('Asset Investigation','private'),
  ('Other / Custom','private');

-- Operational metadata a case accumulates after intake. Kept beside the
-- submission rather than inside it so the original intake row is never
-- rewritten. authorized_hours/budget are the numeric authorization the
-- admin confirms — the intake's free-text authorization stays in the payload
-- as what the carrier asked for.
CREATE TABLE IF NOT EXISTS case_meta (
  case_no           TEXT PRIMARY KEY,
  case_type_id      INTEGER REFERENCES case_types(id),
  authorized_hours  REAL,
  authorized_budget REAL,
  updated_by        INTEGER REFERENCES users(id),
  updated_at        TEXT
);

-- An investigation day: START INVESTIGATION opens one, END INVESTIGATION DAY
-- closes it with the totals. Nothing here is ever sent anywhere by itself —
-- it is the raw material an admin reviews.
CREATE TABLE IF NOT EXISTS case_days (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no         TEXT    NOT NULL,
  investigator_id INTEGER NOT NULL REFERENCES users(id),
  day_date        TEXT    NOT NULL,   -- YYYY-MM-DD, investigator-local
  start_time      TEXT    NOT NULL,   -- HH:MM, investigator-local
  end_time        TEXT,
  start_mileage   REAL,
  end_mileage     REAL,
  hours           REAL,               -- computed at day end
  miles           REAL,               -- computed at day end
  summary         TEXT,
  created_at      TEXT    NOT NULL,
  ended_at        TEXT
);
CREATE INDEX IF NOT EXISTS idx_days_case ON case_days(case_no, day_date);
CREATE INDEX IF NOT EXISTS idx_days_open ON case_days(investigator_id) WHERE end_time IS NULL;
/* AT MOST ONE OPEN DAY PER CASE PER INVESTIGATOR, enforced by the database
   rather than by a check in the route (owner, 2026-09-03). `startDay` reads
   for an open day and then inserts, and nothing sat between the two: two taps
   on a flaky connection, or two devices, could both read "none open" and both
   insert. The cost is not cosmetic — each row stores its own full `hours`, so
   one worked day would be counted twice by the authorization SUM and by any
   invoice built from it, while End and Pause only ever reach the newer row and
   the older one stays open for ever. `case_day_pauses` has carried exactly
   this guard, for exactly this reason, since the day it was written.

   PARTIAL on `end_time IS NULL`, so it constrains only what is RUNNING: a case
   keeps as many closed days as it has had, and two investigators may still be
   out on one case at once — the pair is (case_no, investigator_id), which is
   the scope `startDay` itself checks.

   Added only after production was read: 0 open days, no duplicate pairs. That
   order is load-bearing — `portal-setup.yml` applies this file as ONE
   transaction, so a failing CREATE UNIQUE INDEX would abort the whole apply,
   not just itself. Check before adding one of these, always. */
CREATE UNIQUE INDEX IF NOT EXISTS idx_days_open_one
  ON case_days(case_no, investigator_id) WHERE end_time IS NULL;

-- The activity log: the timestamped field timeline. Append-only in spirit —
-- entries are edited with an audit stamp, never silently overwritten, and
-- there is no delete. `kind` powers the quick-add buttons; photo/video
-- entries record the observation now and link to stored media when evidence
-- management lands (HANDOFF priority 6).
CREATE TABLE IF NOT EXISTS activity_log (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no         TEXT    NOT NULL,
  day_id          INTEGER REFERENCES case_days(id),
  investigator_id INTEGER NOT NULL REFERENCES users(id),
  at_date         TEXT    NOT NULL,   -- YYYY-MM-DD
  at_time         TEXT    NOT NULL,   -- HH:MM
  kind            TEXT    NOT NULL DEFAULT 'activity'
                    CHECK (kind IN ('activity','photo','video','location',
                                    'vehicle','note','mileage','expense')),
  description     TEXT    NOT NULL,
  location        TEXT,
  vehicle         TEXT,
  internal_note   TEXT,
  created_at      TEXT    NOT NULL,
  created_by      INTEGER NOT NULL REFERENCES users(id),
  edited_at       TEXT,
  edited_by       INTEGER REFERENCES users(id)
);
CREATE INDEX IF NOT EXISTS idx_activity_case ON activity_log(case_no, at_date, at_time);

-- What was captured at a timeline moment. A 1:1 side-table rather than new
-- columns so schema.sql never needs an ALTER: the flags record THAT the
-- subject was documented or footage acquired at that entry; the files
-- themselves attach when evidence storage (priority 6) lands.
CREATE TABLE IF NOT EXISTS activity_media (
  entry_id           INTEGER PRIMARY KEY REFERENCES activity_log(id),
  subject_documented INTEGER NOT NULL DEFAULT 0,
  video_acquired     INTEGER NOT NULL DEFAULT 0,
  photo_acquired     INTEGER NOT NULL DEFAULT 0
);

-- Daily reports (HANDOFF priority 5). A report is drafted FROM the activity
-- log and then belongs to whoever is writing it — the generated chronology is
-- a starting point, never a finished document, so `body` is plain editable
-- text from the moment it is created. One report per investigation day.
CREATE TABLE IF NOT EXISTS case_reports (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no         TEXT    NOT NULL,
  day_id          INTEGER REFERENCES case_days(id),
  investigator_id INTEGER NOT NULL REFERENCES users(id),
  report_date     TEXT    NOT NULL,
  status          TEXT    NOT NULL DEFAULT 'draft'
                    CHECK (status IN ('draft','submitted','needs_revision','approved','delivered')),
  body            TEXT    NOT NULL DEFAULT '',
  review_note     TEXT,
  created_at      TEXT    NOT NULL,
  updated_at      TEXT,
  updated_by      INTEGER REFERENCES users(id),
  status_at       TEXT,
  status_by       INTEGER REFERENCES users(id)
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_reports_day ON case_reports(day_id) WHERE day_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_reports_case ON case_reports(case_no, report_date DESC);

-- Expenses and mileage (HANDOFF priority 12). An investigator records what a
-- case cost them; an admin reviews it and sets the three classifications,
-- which are deliberately separate concepts: money owed back to the
-- investigator, money billable to the client, and money the company eats are
-- three different decisions about the same receipt. NULL means undecided —
-- the review is what sets them. Receipt images wait for evidence storage
-- (priority 6); until then the description carries what the receipt says.
CREATE TABLE IF NOT EXISTS case_expenses (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no         TEXT    NOT NULL,
  day_id          INTEGER REFERENCES case_days(id),
  investigator_id INTEGER NOT NULL REFERENCES users(id),
  expense_date    TEXT    NOT NULL,
  category        TEXT    NOT NULL
                    CHECK (category IN ('mileage','tolls','parking','hotel','airfare',
                                        'rental','records','database','equipment','meals','other')),
  amount          REAL,               -- claimed; mileage may carry miles instead
  miles           REAL,
  description     TEXT    NOT NULL,
  reimbursable    INTEGER,            -- 1/0, NULL until reviewed
  billable        INTEGER,            -- 1/0, NULL until reviewed
  internal        INTEGER,            -- 1/0, NULL until reviewed
  reviewed_at     TEXT,
  reviewed_by     INTEGER REFERENCES users(id),
  created_at      TEXT    NOT NULL,
  created_by      INTEGER NOT NULL REFERENCES users(id),
  edited_at       TEXT,
  edited_by       INTEGER REFERENCES users(id)
);
CREATE INDEX IF NOT EXISTS idx_expenses_case ON case_expenses(case_no, expense_date DESC);
CREATE INDEX IF NOT EXISTS idx_expenses_pending ON case_expenses(reviewed_at) WHERE reviewed_at IS NULL;

-- Categorised case notes with visibility (HANDOFF priority 15). Visibility is
-- enforced in the query that reads them, never by the page: admin-only notes
-- do not leave the Worker for an investigator. client_eligible only marks a
-- note as allowed into a future client-facing record — nothing sends it.
CREATE TABLE IF NOT EXISTS case_notes (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no    TEXT    NOT NULL,
  author_id  INTEGER NOT NULL REFERENCES users(id),
  note_type  TEXT    NOT NULL
               CHECK (note_type IN ('investigator','admin','client_comm','strategy',
                                    'subject','evidence','billing')),
  visibility TEXT    NOT NULL DEFAULT 'team'
               CHECK (visibility IN ('admin','team','client_eligible')),
  body       TEXT    NOT NULL,
  created_at TEXT    NOT NULL,
  edited_at  TEXT,
  edited_by  INTEGER REFERENCES users(id)
);
CREATE INDEX IF NOT EXISTS idx_notes_case ON case_notes(case_no, id DESC);

-- What the firm pays an investigator (HANDOFF priority 11). Deliberately a
-- different number in a different table from anything a client is billed:
-- CLIENT RATE and INVESTIGATOR COMPENSATION never share a field.
CREATE TABLE IF NOT EXISTS user_rates (
  user_id    INTEGER PRIMARY KEY REFERENCES users(id),
  hourly     REAL,               -- what the investigator is paid per hour
  mileage    REAL,               -- their mileage reimbursement per mile
  updated_by INTEGER REFERENCES users(id),
  updated_at TEXT
);

-- Per-case commercial settings, admin-set. client_hourly overrides the
-- standard rate for billing arithmetic on this one case; show_client_identity
-- is priority 10's toggle — default NO, and revealing it shows the
-- investigator who the client is, never what the case bills or who to call.
CREATE TABLE IF NOT EXISTS case_settings (
  case_no              TEXT PRIMARY KEY,
  client_hourly        REAL,
  client_mileage       REAL,
  show_client_identity INTEGER NOT NULL DEFAULT 0,
  updated_by           INTEGER REFERENCES users(id),
  updated_at           TEXT
);

-- Password resets, invitation-style: an admin issues a one-time link and the
-- person chooses their own new password, so nobody — the admin included —
-- ever knows it. Only the token's SHA-256 is stored. 24-hour expiry.
CREATE TABLE IF NOT EXISTS password_resets (
  token_hash TEXT PRIMARY KEY,
  user_id    INTEGER NOT NULL REFERENCES users(id),
  created_by INTEGER NOT NULL REFERENCES users(id),
  created_at TEXT NOT NULL,
  expires_at TEXT NOT NULL,
  used_at    TEXT
);

-- Assignment offers (HANDOFF priority 13). An admin offers a case; the
-- investigator accepts or declines. BEFORE acceptance they see the shape of
-- the job — date, hours, general location, their compensation — and nothing
-- that identifies the subject or the client. Acceptance is what assigns the
-- case and opens the (redacted) workspace.
CREATE TABLE IF NOT EXISTS case_offers (
  id                  INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no             TEXT    NOT NULL,
  investigator_id     INTEGER NOT NULL REFERENCES users(id),
  offered_by          INTEGER NOT NULL REFERENCES users(id),
  offered_at          TEXT    NOT NULL,
  investigation_date  TEXT,
  expected_hours      REAL,
  general_location    TEXT,
  instructions        TEXT,               -- revealed only after acceptance
  compensation_hourly REAL,               -- the investigator's pay, never a client rate
  mileage_terms       TEXT,
  status              TEXT    NOT NULL DEFAULT 'offered'
                        CHECK (status IN ('offered','accepted','declined','withdrawn')),
  responded_at        TEXT,
  decline_reason      TEXT
);
CREATE INDEX IF NOT EXISTS idx_offers_case ON case_offers(case_no, status);
CREATE INDEX IF NOT EXISTS idx_offers_inv  ON case_offers(investigator_id, status);

-- Small configuration values (authorization warning thresholds and whatever
-- comes next), so numbers like 75/90/100 are configuration, not code.
CREATE TABLE IF NOT EXISTS app_config (
  key        TEXT PRIMARY KEY,
  value      TEXT NOT NULL,
  updated_by INTEGER REFERENCES users(id),
  updated_at TEXT
);
INSERT OR IGNORE INTO app_config (key, value) VALUES ('auth_warn_thresholds', '75,90,100');

-- Per-type operational details for private cases (HANDOFF priority 16).
-- One row per case: a JSON bag holding the fields that case's type calls
-- for — custody schedule, suspected companion, court dates and so on. The
-- Worker allow-lists the keys by case type, so nothing lands here that the
-- active set does not name. Claims cases never get a row: a carrier
-- assignment carries its own claim details in the intake payload.
CREATE TABLE IF NOT EXISTS case_details (
  case_no     TEXT PRIMARY KEY,
  detail_json TEXT NOT NULL DEFAULT '{}',
  created_by  INTEGER REFERENCES users(id),
  created_at  TEXT,
  updated_by  INTEGER REFERENCES users(id),
  updated_at  TEXT
);

-- Structured subject and vehicle records (HANDOFF priority 17). A case can
-- carry several subjects (a custody case watches two households; an
-- insurance case sometimes adds an associate), and a subject several
-- vehicles. Fieldwork facts, so both roles read and write them on cases
-- they can open; every write stamps who and when, and there is no delete —
-- corrections are edits, the way the activity log works. The DOB, phone and
-- registered-owner labels carry the handoff's "if legitimately obtained"
-- qualifiers on the form. Photographs join when evidence storage lands.
CREATE TABLE IF NOT EXISTS case_subjects (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no         TEXT    NOT NULL,
  name            TEXT    NOT NULL,
  alias           TEXT,
  dob             TEXT,
  height          TEXT,
  weight          TEXT,
  hair            TEXT,
  descriptors     TEXT,
  addresses       TEXT,
  employer        TEXT,
  phone           TEXT,
  social_accounts TEXT,
  notes           TEXT,
  created_by      INTEGER REFERENCES users(id),
  created_at      TEXT,
  updated_by      INTEGER REFERENCES users(id),
  updated_at      TEXT
);
CREATE INDEX IF NOT EXISTS idx_subjects_case ON case_subjects(case_no);

CREATE TABLE IF NOT EXISTS subject_vehicles (
  id               INTEGER PRIMARY KEY AUTOINCREMENT,
  subject_id       INTEGER NOT NULL REFERENCES case_subjects(id),
  year             TEXT,
  make             TEXT,
  model            TEXT,
  color            TEXT,
  plate            TEXT,
  plate_state      TEXT,
  registered_owner TEXT,
  notes            TEXT,
  created_by       INTEGER REFERENCES users(id),
  created_at       TEXT,
  updated_by       INTEGER REFERENCES users(id),
  updated_at       TEXT
);
CREATE INDEX IF NOT EXISTS idx_vehicles_subject ON subject_vehicles(subject_id);

-- Communication log (HANDOFF priority 18). Per-case record of who was
-- spoken to, when, how, and what was said — email, phone, text, client
-- update, investigator communication, authorization request, internal.
-- Version 1 documents communication; it sends nothing. Office-authored:
-- admins write, and visibility decides what the assigned investigator can
-- see, the same three levels the notes use. Client-eligible only marks a
-- row as safe for a future client-facing record — nothing is auto-sent.
CREATE TABLE IF NOT EXISTS case_comms (
  id             INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no        TEXT    NOT NULL,
  comm_type      TEXT    NOT NULL CHECK (comm_type IN
                   ('email','phone','text','client_update','investigator','authorization_request','internal')),
  at_date        TEXT    NOT NULL,   -- YYYY-MM-DD
  at_time        TEXT,               -- HH:MM, 24h storage like everything else
  person         TEXT,               -- who the communication was with
  summary        TEXT    NOT NULL,
  follow_up_date TEXT,               -- when this needs another touch
  visibility     TEXT    NOT NULL DEFAULT 'admin'
                   CHECK (visibility IN ('admin','team','client_eligible')),
  author_id      INTEGER REFERENCES users(id),
  created_at     TEXT
);
CREATE INDEX IF NOT EXISTS idx_comms_case ON case_comms(case_no, at_date);

-- Follow-up tasks (HANDOFF priority 19). Simple case to-dos — call the
-- adjuster, request more authorization, confirm the surveillance date, send
-- the invoice. Admin-created; a task may be assigned to an investigator, and
-- that assignment is the only way one ever sees it. Overdue open tasks show
-- on the dashboard. Done/cancelled keep the row — the record of what was
-- asked and when it was resolved is the point.
CREATE TABLE IF NOT EXISTS case_tasks (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no     TEXT    NOT NULL,
  task        TEXT    NOT NULL,
  assigned_to INTEGER REFERENCES users(id),   -- NULL = the office generally
  due_date    TEXT,                           -- YYYY-MM-DD
  priority    TEXT    NOT NULL DEFAULT 'normal'
                CHECK (priority IN ('low','normal','high','urgent')),
  status      TEXT    NOT NULL DEFAULT 'open'
                CHECK (status IN ('open','done','cancelled')),
  created_by  INTEGER REFERENCES users(id),
  created_at  TEXT,
  done_by     INTEGER REFERENCES users(id),
  done_at     TEXT
);
CREATE INDEX IF NOT EXISTS idx_tasks_case ON case_tasks(case_no, status);
CREATE INDEX IF NOT EXISTS idx_tasks_due  ON case_tasks(status, due_date);

-- Case closure and extended statuses (HANDOFF priority 20). submissions.status
-- is CHECK-constrained to four coarse values and ALTERs are off the table, so
-- the nine operational stages live here and the coarse column is kept in sync
-- (closed/cancelled -> closed, open -> new, assigned -> assigned, the rest ->
-- in_progress) for everything that already reads it.
CREATE TABLE IF NOT EXISTS case_status (
  case_no TEXT PRIMARY KEY,
  stage   TEXT NOT NULL CHECK (stage IN
            ('open','assigned','in_progress','report_review','awaiting_client',
             'complete','on_hold','cancelled','closed')),
  set_by  INTEGER REFERENCES users(id),
  set_at  TEXT
);

-- The closing checklist: eight human attestations, and the only door to the
-- closed stage. The row keeps who closed the case and when; reopening clears
-- the stamp but keeps the ticks as history.
-- ---------------------------------------------------------------------------
-- THE REFUND LEDGER (owner brief 2026-09-06).
--
-- A REFUND IS ITS OWN EVENT AND THE PAYMENT IT REFUNDS IS NEVER TOUCHED. The
-- owner's rule, in their own words: "Do NOT modify the original payment to
-- pretend less money was received." So this is a separate table rather than a
-- column on `retainer_payment` or an edit to its amount — and that is what
-- makes the promise structural rather than remembered. Money received stays
-- +$1,000 forever; a refund is -$600 recorded here; net retained is arithmetic
-- over the two, computed on every read like every other figure in this portal.
--
-- `amount` IS POSITIVE. The direction is in the table's name, not in a sign
-- somebody has to remember to apply — a negative row here would be a refund of
-- a refund, which is not a thing the office does.
--
-- `method` carries no CHECK: the Worker validates it against the same list the
-- payment methods use, for the standing reason a CHECK cannot be widened
-- idempotently by a file that is re-applied on every setup run.
CREATE TABLE IF NOT EXISTS case_refund (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no     TEXT    NOT NULL,
  amount      REAL    NOT NULL,
  method      TEXT,
  reference   TEXT,
  refunded_on TEXT,               -- the calendar date the CLIENT was refunded
  reason      TEXT,
  recorded_by INTEGER REFERENCES users(id),
  recorded_at TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_refund_case ON case_refund(case_no, id);

-- ---------------------------------------------------------------------------
-- THE FINANCIAL CLOSEOUT — what the office decided when it closed the case.
--
-- SEPARATE FROM `case_closure`, which is the eight-tick checklist and the
-- closing stamp. This is the money side: how much of the retainer was earned,
-- how much went back, why the case closed, and whether a Final Closeout
-- Statement was generated and emailed. Two concerns, two tables, so neither
-- has to grow a column meaning the other's business.
--
-- NOTHING HERE IS THE LEDGER. `retained` and `refunded` are what was AGREED at
-- closeout; the money itself lives in `retainer_payment` and `case_refund`,
-- and every figure a person or a client sees is summed from those. A stored
-- total would be a second answer to a question the ledger already answers.
--
-- `emailed_at` is what makes a second send a deliberate act rather than a
-- double tap: the route refuses to send again unless it is explicitly asked.
-- PERSONAL, PER-USER PORTAL STATE (owner addendum 2026-09-06): Corey and
-- Trever sign in separately and must not share personal layout decisions,
-- CEO Bot suggestions, or usage metrics. One row per user, one JSON blob —
-- quick-action order, hidden features, dismissed suggestions, usage counters.
-- SHARED business data (cases, pricing, statuses, permissions) lives where it
-- always did; nothing case-scoped is duplicated here, and the sweep ignores
-- this table because it carries no case_no.
CREATE TABLE IF NOT EXISTS user_pref (
  user_id    INTEGER PRIMARY KEY REFERENCES users(id),
  prefs      TEXT NOT NULL DEFAULT '{}',
  updated_at TEXT
);

-- Everything the closeout records that the LIVE case_closeout table cannot
-- hold (it shipped 2026-09-06 and CREATE TABLE IF NOT EXISTS cannot widen
-- it): the refund's STATE in the owner's own vocabulary ("requested" and
-- "completed" are NOT interchangeable — a case_refund row is the record of a
-- refund COMPLETED outside the portal, and everything short of that is a
-- word here), the WORK PERFORMED statement, and the custom text behind an
-- "Other" reason. One companion row per closeout.
CREATE TABLE IF NOT EXISTS case_closeout_detail (
  case_no        TEXT PRIMARY KEY,
  refund_status  TEXT,
  refund_date    TEXT,
  work_performed TEXT,
  reason_detail  TEXT,
  set_by         INTEGER REFERENCES users(id),
  set_at         TEXT
);

CREATE TABLE IF NOT EXISTS case_closeout (
  case_no      TEXT PRIMARY KEY,
  retained     REAL,
  refunded     REAL,
  reason       TEXT,
  note         TEXT,
  prepared_by  INTEGER REFERENCES users(id),
  prepared_at  TEXT,
  closed_at    TEXT,
  statement_at TEXT,
  emailed_at   TEXT,
  emailed_to   TEXT
);

CREATE TABLE IF NOT EXISTS case_closure (
  case_no        TEXT PRIMARY KEY,
  checklist_json TEXT NOT NULL DEFAULT '{}',
  closed_by      INTEGER REFERENCES users(id),
  closed_at      TEXT,
  updated_by     INTEGER REFERENCES users(id),
  updated_at     TEXT
);

-- ---------------------------------------------------------------------------
-- ARCHIVED (owner, WORKFLOW-SIMPLIFICATION §2): "Archive preserves everything
-- and is restorable." A REAL state, separate from Completed and Cancelled — a
-- case leaves the active lists and is found under Archived, with nothing about
-- the case itself altered.
--
-- A COMPANION TABLE, NOT A STATUS. `submissions.status` carries a CHECK
-- constraint and `case_status.stage` is validated against STAGES; widening
-- either means rebuilding the table, which schema.sql — re-applied on every
-- portal-setup run — cannot do idempotently. Editing the CHECK in place would
-- leave a FRESH database able to store the new value while the LIVE one, made
-- before the edit, still refused it: a divergence that passes every test and
-- fails only in production. Same reasoning as `activity_removed` and
-- `build_custom`.
--
-- It also means archiving is orthogonal to the stage. A case can be archived
-- while closed, complete or on hold, and restoring puts back exactly the stage
-- it had — because the stage was never touched.
--
-- Restoring DELETES the row, the way `activity_removed` does. What is preserved
-- is the CASE; the archive marker is not itself history.
CREATE TABLE IF NOT EXISTS case_archive (
  case_no     TEXT PRIMARY KEY,
  archived_by INTEGER REFERENCES users(id),
  archived_at TEXT NOT NULL
);

-- ---------------------------------------------------------------------------
-- DELETE CASE (owner, WORKFLOW-SIMPLIFICATION §2 answer): "an Admin-only
-- soft-delete/tombstone that removes it from normal views but preserves
-- records", and "a true irreversible data purge is NOT needed now."
--
-- SO NOTHING IS DESTROYED. Not the submission, not evidence, not reports, not
-- invoices, not payment history, not the send or audit logs. This table is a
-- marker and the ONLY thing a delete writes — exactly like `case_archive`, and
-- for the same reason: a tombstone that deleted rows would not be a tombstone.
--
-- WHY IT IS NOT JUST ARCHIVE. Archived is a normal end state and browsable
-- under its own lens; deleted means the case should not be in the working set
-- at all, so it leaves EVERY ordinary view including Archived. An admin can
-- still find it under Deleted and put it back — nothing the office does in the
-- portal is unrecoverable in the portal, which is the promise `activity_removed`,
-- the invoice void and evidence `deleted_at` all already make.
--
-- `reason` is optional and free text, kept because "why is this case gone" is
-- the question a tombstone exists to answer.
-- ---------------------------------------------------------------------------
-- PHONE NUMBERS, PLURAL (owner, 2026-08-16). A client has a mobile and a work
-- line; a subject has whatever is known. One row per number, so each carries
-- its own label and can be added or removed without rewriting a delimited
-- string — the same reasoning that made `notify_recipient` one row per
-- recipient rather than a comma-separated column.
--
-- `owner_kind` says whose number it is. A client number hangs off the case;
-- a subject number hangs off that subject, because a case can watch more than
-- one person and their numbers must not pool.
--
-- THE EXISTING SINGLE NUMBERS ARE NOT LOST AND ARE NOT MIGRATED BY A SCRIPT.
-- `submissions.client_phone` and `case_subjects.phone` stay exactly where they
-- are and keep working for everything that already reads them. The Worker reads
-- THROUGH: with no rows here, the legacy value IS the list, so a case nobody has
-- edited reads the same as it always did. When the office saves a list, the
-- first number is mirrored back into the legacy column so redaction, alerts and
-- every other existing reader keep seeing a primary number. Nothing has to be
-- backfilled and nothing can be dropped by a migration that half-ran.
CREATE TABLE IF NOT EXISTS case_phone (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no    TEXT    NOT NULL,
  owner_kind TEXT    NOT NULL CHECK (owner_kind IN ('client','subject')),
  subject_id INTEGER,                     -- set only when owner_kind = 'subject'
  label      TEXT,                        -- mobile | work | home | other
  number     TEXT    NOT NULL,            -- as the office typed it
  position   INTEGER NOT NULL DEFAULT 0,  -- the order they were entered
  created_at TEXT    NOT NULL,
  updated_at TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_case_phone ON case_phone(case_no, owner_kind, position);

-- ---------------------------------------------------------------------------
-- WHO THE OFFICE WANTS TOLD, and about what.
--
-- One row per recipient, so "multiple phone numbers" is rows rather than a
-- delimited column: each number carries its OWN enable switch and its own
-- choice of alerts. The owner's phone can take payments and packages while a
-- second number takes intakes only, and switching one off never touches the
-- other. A comma-separated column could not do that, and would have to be
-- parsed on every read.
--
-- NOTHING HERE IS HARDCODED. Every number and address is entered by an admin
-- through the portal and lives only in this table. There is no default
-- recipient in the source, and there is no provider credential anywhere near
-- it — delivery reads its configuration from the environment, the way
-- RESEND_API_KEY already does.
--
-- `email` and `phone` are both optional individually, and the Worker requires
-- at least one: a recipient with neither is a row that can never be told
-- anything.
CREATE TABLE IF NOT EXISTS notify_recipient (
  id             INTEGER PRIMARY KEY AUTOINCREMENT,
  label          TEXT    NOT NULL,            -- who this is, in the office's own words
  email          TEXT,
  phone          TEXT,                        -- as the admin typed it; never a literal in source
  enabled        INTEGER NOT NULL DEFAULT 1,  -- the master switch for this recipient
  alert_intakes  INTEGER NOT NULL DEFAULT 0,
  alert_payments INTEGER NOT NULL DEFAULT 0,
  alert_reports  INTEGER NOT NULL DEFAULT 0,
  alert_packages INTEGER NOT NULL DEFAULT 0,
  alert_tasks    INTEGER NOT NULL DEFAULT 0,
  created_by     INTEGER REFERENCES users(id),
  created_at     TEXT    NOT NULL,
  updated_at     TEXT    NOT NULL
);

CREATE TABLE IF NOT EXISTS case_deleted (
  case_no    TEXT PRIMARY KEY,
  reason     TEXT,
  deleted_by INTEGER REFERENCES users(id),
  deleted_at TEXT NOT NULL
);

-- Private retainer tracking (RATESHEETS.md admin side). One row per private
-- case: the required retainer, and whether it has been received. What the
-- work has consumed is computed from case_days at the case's rate — never
-- stored, so it cannot drift. Internal only; no client-facing surface reads
-- this, and the claims side never touches it (the two pricing models never
-- share a calculation).
CREATE TABLE IF NOT EXISTS case_retainer (
  case_no         TEXT PRIMARY KEY,
  retainer_amount REAL    NOT NULL DEFAULT 1500,
  received        INTEGER NOT NULL DEFAULT 0,
  received_at     TEXT,
  updated_by      INTEGER REFERENCES users(id),
  updated_at      TEXT
);

-- ------------------------------------------------------------------ invoices
-- The invoice system (INVOICING.md). The portal is the operational record;
-- BILL is the payment system — version 1 is the manual handoff, and the
-- provider fields are deliberately generic (billing_provider +
-- external_* ids) so a live integration later plugs in without a rebuild.
-- Totals are computed from lines and payments on read, never stored, so
-- they cannot drift. Finalized invoices are never deleted: void keeps the
-- row, and invoice_events is the audit trail.
CREATE TABLE IF NOT EXISTS invoices (
  id                   INTEGER PRIMARY KEY AUTOINCREMENT,
  invoice_no           TEXT    NOT NULL UNIQUE,
  case_no              TEXT    NOT NULL,
  invoice_type         TEXT    NOT NULL CHECK (invoice_type IN ('insurance','private')),
  status               TEXT    NOT NULL DEFAULT 'draft' CHECK (status IN
                         ('draft','ready','sent_to_bill','sent_to_client',
                          'partially_paid','paid','void')),
  issue_date           TEXT,
  due_date             TEXT,
  payment_terms        TEXT,
  currency             TEXT    NOT NULL DEFAULT 'USD',
  bill_to              TEXT,             -- the addressee block, as it should print
  billing_email        TEXT,
  refs_json            TEXT    NOT NULL DEFAULT '{}',  -- claim/PO/auth/vendor…; only values print
  client_notes         TEXT,
  internal_notes       TEXT,             -- never printed on the document
  adjustments          REAL    NOT NULL DEFAULT 0,
  billing_provider     TEXT    NOT NULL DEFAULT 'manual',
  external_customer_id TEXT,
  external_invoice_id  TEXT,
  external_status      TEXT,
  sent_to_bill_at      TEXT,
  last_synced_at       TEXT,
  created_by           INTEGER REFERENCES users(id),
  created_at           TEXT,
  updated_by           INTEGER REFERENCES users(id),
  updated_at           TEXT
);
CREATE INDEX IF NOT EXISTS idx_invoices_case   ON invoices(case_no);
CREATE INDEX IF NOT EXISTS idx_invoices_status ON invoices(status);

CREATE TABLE IF NOT EXISTS invoice_lines (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  invoice_id  INTEGER NOT NULL,
  sort        INTEGER NOT NULL DEFAULT 0,
  description TEXT    NOT NULL,
  qty         REAL    NOT NULL DEFAULT 1,
  rate        REAL,              -- NULL on a flat package line: no per-hour math prints
  amount      REAL    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_invlines ON invoice_lines(invoice_id, sort);

CREATE TABLE IF NOT EXISTS invoice_payments (
  id                  INTEGER PRIMARY KEY AUTOINCREMENT,
  invoice_id          INTEGER NOT NULL,
  amount              REAL    NOT NULL,
  paid_date           TEXT    NOT NULL,
  method              TEXT    NOT NULL DEFAULT 'other' CHECK (method IN
                        ('ach','card','check','wire','other')),
  reference           TEXT,
  provider            TEXT    NOT NULL DEFAULT 'manual',
  external_payment_id TEXT,
  notes               TEXT,
  recorded_by         INTEGER REFERENCES users(id),
  recorded_at         TEXT
);
CREATE INDEX IF NOT EXISTS idx_invpay ON invoice_payments(invoice_id);

CREATE TABLE IF NOT EXISTS invoice_events (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  invoice_id INTEGER NOT NULL,
  action     TEXT    NOT NULL,
  detail     TEXT,
  user_id    INTEGER REFERENCES users(id),
  at         TEXT
);
CREATE INDEX IF NOT EXISTS idx_invevents ON invoice_events(invoice_id);

-- Evidence (HANDOFF priority 6), stored in the private case-evidence R2
-- bucket and metered here. size_bytes is what the free-plan failsafe sums —
-- the Worker refuses uploads before the account could ever owe Cloudflare a
-- cent. Originals are never overwritten (keys are unique per upload) and
-- never silently deleted: an admin delete removes the object but keeps this
-- row with who and when, which is the audit the handoff requires.
CREATE TABLE IF NOT EXISTS case_evidence (
  id             INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no        TEXT    NOT NULL,
  r2_key         TEXT    NOT NULL UNIQUE,
  filename       TEXT    NOT NULL,
  content_type   TEXT,
  size_bytes     INTEGER NOT NULL,
  classification TEXT    NOT NULL DEFAULT 'needs_review' CHECK (classification IN
                   ('client_deliverable','internal_only','do_not_use','needs_review','needs_redaction')),
  entry_id       INTEGER,             -- optional: the activity moment it documents
  subject_id     INTEGER,             -- optional: a subject photograph
  note           TEXT,
  uploaded_by    INTEGER REFERENCES users(id),
  uploaded_at    TEXT,
  classified_by  INTEGER REFERENCES users(id),
  classified_at  TEXT,
  deleted_by     INTEGER REFERENCES users(id),
  deleted_at     TEXT
);
CREATE INDEX IF NOT EXISTS idx_evidence_case ON case_evidence(case_no);

-- Case Build (CASEBUILD.md priority 0): the client package. A build selects
-- an approved report plus client-deliverable photos, videos and attachments,
-- previews as one document, and finalizes behind hard gates. Versioned per
-- case; reopening keeps the version and the trail. Admin-only territory —
-- an investigator never selects client deliverables.
CREATE TABLE IF NOT EXISTS case_builds (
  id           INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no      TEXT    NOT NULL,
  version      INTEGER NOT NULL DEFAULT 1,
  status       TEXT    NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','finalized')),
  package_type TEXT    NOT NULL DEFAULT 'report_photos' CHECK (package_type IN
                 ('report_only','report_photos','report_photos_video','full')),
  report_id    INTEGER,
  created_by   INTEGER REFERENCES users(id),
  created_at   TEXT,
  finalized_by INTEGER REFERENCES users(id),
  finalized_at TEXT,
  delivered_by INTEGER REFERENCES users(id),
  delivered_at TEXT,
  updated_by   INTEGER REFERENCES users(id),
  updated_at   TEXT
);
CREATE INDEX IF NOT EXISTS idx_builds_case ON case_builds(case_no);

CREATE TABLE IF NOT EXISTS build_items (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  build_id    INTEGER NOT NULL,
  evidence_id INTEGER NOT NULL,
  role        TEXT    NOT NULL CHECK (role IN ('photo','video','attachment')),
  sort        INTEGER NOT NULL DEFAULT 0,
  added_by    INTEGER REFERENCES users(id),
  added_at    TEXT
);
CREATE INDEX IF NOT EXISTS idx_bitems ON build_items(build_id);

-- Delivery copies on an external provider (CASEBUILD.md). GENERIC fields on
-- purpose: dropbox is the first provider, never the architecture. A row here
-- is a CLIENT DELIVERY COPY — the evidentiary original stays in case_evidence
-- and R2, and revoking or deleting a share can never touch it.
CREATE TABLE IF NOT EXISTS external_files (
  id               INTEGER PRIMARY KEY AUTOINCREMENT,
  evidence_id      INTEGER NOT NULL,
  storage_provider TEXT    NOT NULL CHECK (storage_provider IN
                     ('local_private_storage','dropbox','google_drive','onedrive','s3','other')),
  delivery_name    TEXT,               -- the professional client-facing filename
  external_file_id TEXT,
  external_folder_id TEXT,
  external_path    TEXT,
  external_share_id TEXT,
  external_share_url TEXT,
  share_created_at TEXT,
  share_expires_at TEXT,
  share_revoked_at TEXT,
  upload_status    TEXT    NOT NULL DEFAULT 'pending' CHECK (upload_status IN
                     ('pending','uploading','uploaded','failed')),
  upload_error     TEXT,
  external_metadata TEXT,
  created_by       INTEGER REFERENCES users(id),
  created_at       TEXT,
  updated_by       INTEGER REFERENCES users(id),
  updated_at       TEXT
);
CREATE INDEX IF NOT EXISTS idx_extfiles ON external_files(evidence_id);

CREATE TABLE IF NOT EXISTS build_events (
  id       INTEGER PRIMARY KEY AUTOINCREMENT,
  build_id INTEGER NOT NULL,
  action   TEXT    NOT NULL,
  detail   TEXT,
  user_id  INTEGER REFERENCES users(id),
  at       TEXT
);
CREATE INDEX IF NOT EXISTS idx_bevents ON build_events(build_id);

-- A submitted report is never overwritten (UIBUILD P11): submitting snapshots
-- the exact text with its moment and author, and later edits touch only the
-- working copy. There is deliberately no delete: like the activity log, a
-- report history that can be quietly erased is worth less in a hearing.
CREATE TABLE IF NOT EXISTS report_versions (
  id           INTEGER PRIMARY KEY AUTOINCREMENT,
  report_id    INTEGER NOT NULL,
  body         TEXT    NOT NULL,
  submitted_at TEXT    NOT NULL,
  submitted_by INTEGER REFERENCES users(id)
);
CREATE INDEX IF NOT EXISTS idx_repvers ON report_versions(report_id);

-- Removing an activity entry (owner's request, 2026-08-14). It is a STAMPED
-- soft delete, never an erase: a timeline that can be quietly rewritten is
-- worth less in a hearing than one that shows its corrections, and the same
-- rule already governs evidence. The office can still see what was removed
-- and by whom; the report and the client package simply skip it.
--
-- A separate table rather than columns on activity_log ON PURPOSE: schema.sql
-- is re-applied by portal-setup.yml on every run and must stay idempotent.
-- ALTER TABLE ADD COLUMN is not — the second run fails on a duplicate column
-- and takes the whole apply with it.
CREATE TABLE IF NOT EXISTS activity_removed (
  entry_id   INTEGER PRIMARY KEY,
  removed_at TEXT    NOT NULL,
  removed_by INTEGER REFERENCES users(id),
  reason     TEXT
);

-- ---------------------------------------------------------------------------
-- CASE BUILD, multi-day (MASTER §13: "Do not assume one case = one day.")
--
-- A surveillance case runs three days and produces three approved daily
-- reports. `case_builds.report_id` holds one, so a package built from it
-- shipped the LAST day and silently dropped the first two. This table is the
-- ordered set of reports a package carries; `report_id` stays as the primary
-- report so nothing that already reads it breaks.
--
-- A side table rather than more columns, for the reason recorded above
-- `activity_removed`: schema.sql is re-applied on every portal-setup run and
-- ALTER TABLE ADD COLUMN is not idempotent.
CREATE TABLE IF NOT EXISTS build_reports (
  id        INTEGER PRIMARY KEY AUTOINCREMENT,
  build_id  INTEGER NOT NULL,
  report_id INTEGER NOT NULL,
  sort      INTEGER NOT NULL DEFAULT 0,
  added_by  INTEGER REFERENCES users(id),
  added_at  TEXT
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_breports ON build_reports(build_id, report_id);

-- The Combined Summary of a multi-day package (MASTER §13). The factual
-- synopsis above it — dates, days, hours, exhibit counts — is DERIVED and
-- never stored, because a stored copy goes stale the moment a day is added.
-- This holds only the narrative paragraph an admin writes themselves.
CREATE TABLE IF NOT EXISTS build_summary (
  build_id   INTEGER PRIMARY KEY,
  body       TEXT    NOT NULL DEFAULT '',
  updated_at TEXT,
  updated_by INTEGER REFERENCES users(id)
);

-- "Custom Package" (MASTER §13) — the admin controls the exact contents, so
-- the type-based content gate does not apply to it.
--
-- A marker table rather than a fifth value in `case_builds.package_type` ON
-- PURPOSE: that column carries a CHECK constraint, and widening a CHECK in
-- SQLite means rebuilding the table. schema.sql cannot do that idempotently,
-- and editing the constraint in place would leave a fresh database able to
-- store 'custom' while the live one — created before the edit — still refuses
-- it. That divergence would pass every test and fail only in production.
CREATE TABLE IF NOT EXISTS build_custom (
  build_id INTEGER PRIMARY KEY,
  at       TEXT NOT NULL,
  by       INTEGER REFERENCES users(id)
);

-- ---------------------------------------------------------------------------
-- Pausing an investigation day (owner, 2026-08-14). A break for lunch, or the
-- subject going into a building for two hours, should stop the clock — and
-- the client should not be billed for it.
--
-- Recorded as SPANS ON THE SERVER, never as a client-side counter, for the
-- same reason the timer itself derives from `case_days.created_at`: a phone
-- that sleeps, reloads or has a wrong clock must not be able to move the
-- number. Elapsed is (now - started) - the paused spans, and while a pause is
-- open the display freezes at the instant it opened.
--
-- A companion table rather than columns on `case_days`, for the reason
-- recorded above `activity_removed`: schema.sql is re-applied on every
-- portal-setup run and ALTER TABLE ADD COLUMN is not idempotent.
CREATE TABLE IF NOT EXISTS case_day_pauses (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  day_id     INTEGER NOT NULL,
  started_at TEXT    NOT NULL,
  ended_at   TEXT,
  reason     TEXT,
  by_user    INTEGER REFERENCES users(id)
);
CREATE INDEX IF NOT EXISTS idx_daypause ON case_day_pauses(day_id);
-- At most one pause open per day. Enforced by the database rather than by a
-- check in the route, so two taps on a flaky connection cannot open two.
CREATE UNIQUE INDEX IF NOT EXISTS idx_daypause_open
  ON case_day_pauses(day_id) WHERE ended_at IS NULL;

-- ---------------------------------------------------------------------------
-- Lead statuses (MASTER §5). A lead's lifecycle is NOT a case's: "rate sheet
-- sent" and "intake received" are sales-desk facts with no meaning on a case,
-- and reusing case stages for them is what the 2026-08-14 audit flagged.
-- A side table keyed by case_no, for the standing idempotency reason.
CREATE TABLE IF NOT EXISTS lead_status (
  case_no TEXT PRIMARY KEY,
  status  TEXT NOT NULL CHECK (status IN
            ('lead','rate_sheet_sent','intake_sent','intake_received','contacted',
             'more_info_requested','converted','declined','closed_lead')),
  set_by  INTEGER REFERENCES users(id),
  set_at  TEXT
);

-- ---------------------------------------------------------------------------
-- Send history (audit, 2026-08-14). Nothing recorded who was emailed a rate
-- sheet or an intake link, or when — the lead's status was current-state
-- only, so "we sent that on the 3rd" was unanswerable and a second send to
-- the same adjuster was invisible.
--
-- One row per send ATTEMPT, written whether or not the provider took it: a
-- send that failed is exactly the one an office needs to see. `door` records
-- WHICH intake went, so the carrier/private pairing is auditable after the
-- fact rather than only enforced at the moment of sending.
CREATE TABLE IF NOT EXISTS send_log (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no    TEXT,                       -- null when a sheet is sent with no case
  kind       TEXT    NOT NULL CHECK (kind IN ('rate_sheet','intake')),
  sheet_id   TEXT,                       -- insurance_assignment | private_retainer
  door       TEXT,                       -- the intake URL actually sent, if any
  recipient  TEXT    NOT NULL,
  ok         INTEGER NOT NULL DEFAULT 1, -- 0 when the provider refused it
  detail     TEXT,                       -- the failure reason, when it failed
  sent_by    INTEGER REFERENCES users(id),
  sent_at    TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_sendlog_case ON send_log(case_no, id DESC);

-- ---------------------------------------------------------------------------
-- Which invoice IS the retainer (audit, 2026-08-14). The retainer is a
-- DEPOSIT, and billing it is asking for that deposit — it is not work done.
-- `retainerBlock` sums every live invoice's lines as "amount applied", so
-- without this marker the retainer invoice consumed the retainer it was
-- billing: the client's own document read "Applied $1,500 · Remaining $0" on
-- the very invoice requesting it, and the next one said "Beyond the retainer"
-- while money was still in hand.
--
-- A marker table rather than a column, for the standing idempotency reason.
CREATE TABLE IF NOT EXISTS invoice_retainer (
  invoice_id INTEGER PRIMARY KEY,
  amount     REAL    NOT NULL,
  at         TEXT    NOT NULL
);

-- ---------------------------------------------------------------------------
-- PRIVATE-CLIENT PAYMENT METHODS (PAYMENTS.md, owner 2026-08-14).
--
-- Admin-only configuration so a handle is entered ONCE and never duplicated
-- across templates. What is stored is deliberately the whole of it: whether the
-- method is offered, the name a client sees, the handle, an OPTIONAL
-- admin-entered payment URL, and optional instructions.
--
-- NO CREDENTIALS. No password, access token, account login or payment secret
-- belongs in this table, and none is stored. Everything here is information the
-- firm hands a client on purpose; if a value would be damaging to read, it does
-- not go here.
--
-- `method` carries NO CHECK constraint, deliberately. schema.sql is re-applied
-- on every portal-setup run and CREATE TABLE IF NOT EXISTS is a no-op against a
-- database that already has the table — so a CHECK edited here would bind a
-- FRESH database while the LIVE one kept the old one, which passes every test
-- and fails only in production. The allowed methods live in the Worker, where
-- adding a third one is an ordinary change. Same reasoning as build_custom.
CREATE TABLE IF NOT EXISTS payment_methods (
  method       TEXT PRIMARY KEY,          -- cash_app | venmo (validated in the Worker)
  enabled      INTEGER NOT NULL DEFAULT 0,
  display_name TEXT    NOT NULL DEFAULT '',
  handle       TEXT    NOT NULL DEFAULT '',
  url          TEXT    NOT NULL DEFAULT '',  -- admin-entered only; NEVER derived from the handle
  instructions TEXT    NOT NULL DEFAULT '',
  updated_by   INTEGER REFERENCES users(id),
  updated_at   TEXT
);

-- Payment instructions that were actually sent. A companion table rather than a
-- new `send_log.kind`, for the reason written above: send_log.kind carries a
-- CHECK, and widening it in schema.sql would bind only fresh databases.
--
-- This is what the sent-confirmation reads back from, so the client is told what
-- WENT rather than what was asked for — the same class of mistake as marking a
-- retainer paid because instructions were sent. Failures are kept and marked,
-- because a send that vanished silently is how "I sent that last week" goes
-- wrong.
CREATE TABLE IF NOT EXISTS payment_send (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no    TEXT,                        -- null when sent with no case or lead
  recipient  TEXT    NOT NULL,
  methods    TEXT    NOT NULL DEFAULT '', -- the method ids actually included, comma-separated
  with_sheet INTEGER NOT NULL DEFAULT 0,  -- 1 when it rode along with a rate sheet
  ok         INTEGER NOT NULL DEFAULT 1,
  detail     TEXT,
  sent_by    INTEGER REFERENCES users(id),
  sent_at    TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_paysend_case ON payment_send(case_no, id DESC);

-- ---------------------------------------------------------------------------
-- WHAT WAS ACTUALLY RECEIVED against a private client's retainer (PAYMENTS.md
-- §5/§11, owner 2026-08-15).
--
-- `case_retainer.received` is a 0/1 flag: it can say that money arrived, and
-- nothing about WHICH money. The office needs the amount, how it came, the day
-- the client paid and a reference, or "the retainer is in" is a claim nobody
-- can check against a bank statement six weeks later.
--
-- A companion table rather than columns on case_retainer, for the standing
-- idempotency reason: schema.sql is re-applied on every portal-setup run and
-- ALTER TABLE ADD COLUMN is not idempotent, so columns added there would bind
-- a FRESH database while the live one kept the old shape. Same reasoning as
-- activity_removed, build_custom and invoice_retainer.
--
-- `method` deliberately carries NO CHECK constraint. A CHECK cannot be widened
-- in place for exactly the same reason, and the owner's list of payment methods
-- is the kind of thing that gains an entry. The allowed values live in the
-- Worker.
--
-- SENDING INSTRUCTIONS NEVER WRITES THIS ROW. It is created only when an admin
-- records the money, which is the whole point: payment_send records that the
-- firm asked, this records that the client paid, and the two must never be
-- confused for one another.
-- ---------------------------------------------------------------------------
-- RETAINER PAYMENTS, ADDITIVE (owner confirmation 2026-08-15).
--
-- A private client may pay a retainer in instalments: agreed $3,000, then
-- $1,000 and $1,000, giving RECEIVED $2,000 and OUTSTANDING $1,000. So payments
-- are a LOG keyed by id, never one row per case — a second payment must not
-- overwrite the first, and TOTAL RECEIVED is the sum across the case.
--
-- This supersedes retainer_receipt below, which is keyed by case_no and can
-- therefore hold only the latest instalment. That table is left in place rather
-- than dropped: schema.sql is re-applied on every portal-setup run and cannot
-- drop anything idempotently. Any row already written there is still counted,
-- once, by the read — see the Worker.
--
-- HISTORY IS NOT REWRITTEN. A payment recorded in error is VOIDED, never edited
-- or deleted, so the record still shows what was believed at the time and who
-- corrected it. Same reasoning as activity_removed and the invoice void path.
CREATE TABLE IF NOT EXISTS retainer_payment (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no     TEXT    NOT NULL,
  amount      REAL    NOT NULL,
  method      TEXT,               -- validated in the Worker, no CHECK (see above)
  paid_on     TEXT,               -- the calendar date the CLIENT paid
  reference   TEXT,
  recorded_by INTEGER REFERENCES users(id),
  recorded_at TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_retpay_case ON retainer_payment(case_no, id);



-- A RETRY MUST NOT CHARGE THE CLIENT TWICE. A dropped response, a double tap or
-- an offline replay delivers the same recorded payment again, and an additive
-- ledger takes every arrival at face value — two rows, twice the money, a total
-- nobody can reconcile against the bank.
--
-- A COMPANION TABLE, NOT A COLUMN, and this one was learned the hard way: the
-- token began life as `retainer_payment.client_token`, which never reached the
-- live database. CREATE TABLE IF NOT EXISTS does nothing to a table that
-- already exists, so the column existed only in fresh databases while
-- portal-setup failed outright on the real one — "no such column: client_token"
-- — and the deployed Worker was left inserting a column that was not there.
-- That is the exact failure this file warns about in four other places.
--
-- The token is CLAIMED before the payment is written: the primary key is the
-- gate, so exactly one caller can claim a token and the loser writes nothing.
CREATE TABLE IF NOT EXISTS retainer_payment_token (
  token      TEXT PRIMARY KEY,
  case_no    TEXT    NOT NULL,
  payment_id INTEGER,           -- filled in once the payment it guards exists
  claimed_at TEXT    NOT NULL
);

-- A voided payment stays in the log and stops counting. Companion table, not a
-- column, for the standing idempotency reason.
CREATE TABLE IF NOT EXISTS retainer_payment_void (
  payment_id INTEGER PRIMARY KEY,
  reason     TEXT,
  voided_by  INTEGER REFERENCES users(id),
  voided_at  TEXT NOT NULL
);

-- ---------------------------------------------------------------------------
-- SUPERSEDED by retainer_payment above. Kept because schema.sql cannot drop a
-- table idempotently, and because a row written here before the log existed is
-- still real money that must keep counting.
CREATE TABLE IF NOT EXISTS retainer_receipt (
  case_no     TEXT PRIMARY KEY,
  amount      REAL,
  method      TEXT,      -- cash_app | venmo | check | cash | ach_bill (Worker validates)
  paid_on     TEXT,      -- the calendar date the CLIENT paid, not when it was typed
  reference   TEXT,      -- cheque number, transaction note, whatever identifies it
  recorded_by INTEGER REFERENCES users(id),
  recorded_at TEXT
);

-- ------------------------------------------------------- video timestamping
-- VIDEO IS DEVICE-FIRST (owner, 2026-08-17). The original stays on the
-- investigator's phone or computer, the timestamped derivative is generated in
-- their browser and saved back to their device, and NEITHER SET OF BYTES IS
-- STORED HERE OR IN R2. This table is metadata and audit only — there is no
-- blob column and there must never be one.
--
-- `start_utc` is the instant the footage begins, stored as UTC so it cannot be
-- ambiguous; `tz` is the zone it was ENTERED in, kept so the burned-in wording
-- (EST or EDT) can be re-derived exactly rather than remembered.
--
-- A correction does not edit a row: it inserts a new one and stamps the old
-- one `superseded_at`, so the audit history of what was generated and when
-- survives. `saved_at` is only written once the operator's device save has
-- actually completed — a generated derivative that was never saved must be
-- visibly not-saved rather than assumed.
CREATE TABLE IF NOT EXISTS video_stamp (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no         TEXT    NOT NULL,
  original_name   TEXT    NOT NULL,
  original_size   INTEGER,
  original_hash   TEXT,               -- when the browser could compute one
  start_utc       TEXT    NOT NULL,   -- the selected first-frame instant, UTC
  tz              TEXT    NOT NULL DEFAULT 'America/New_York',
  derivative_name TEXT,
  generated_by    INTEGER REFERENCES users(id),
  generated_at    TEXT,
  saved_at        TEXT,               -- null until the device save completed
  superseded_at   TEXT,               -- null = this is the active derivative
  dropbox_path    TEXT,               -- reserved; nothing writes it yet
  created_at      TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_vstamp_case ON video_stamp(case_no, id DESC);

/* ------------------------------------------------------------ Dropbox OAuth

   The company Dropbox connection, made by an admin through the connect and
   callback flow. ONE ROW, id pinned to 1 — this is the firm's single App Folder
   connection, not a per-user login, and a CHECK keeps it that way rather than
   trusting every writer to remember.

   WHAT IS AND IS NOT HERE. The app key and app secret are Worker SECRETS and
   never touch this table, this file or the repository. What is stored is the
   refresh token the flow returns, because a refresh token is the only part that
   has to outlive the request — access tokens are minted from it on demand and
   are never written down.

   That refresh token is a long-lived credential at rest in D1, and that is worth
   saying out loud rather than burying: anyone with the database has the firm's
   Dropbox App Folder. It is scoped to the App Folder, it can be revoked from
   the Dropbox account page or by Disconnect here, and nothing reads it back out
   over the API — no route returns it, and `/dropbox/status` deliberately reports
   the account and the moment, never the token.

   `account_email` is stored because a connection nobody can identify is a
   connection nobody can audit; it is read from Dropbox at callback time, which
   also proves the token works before anything claims to be connected. */
CREATE TABLE IF NOT EXISTS dropbox_auth (
  id             INTEGER PRIMARY KEY CHECK (id = 1),
  refresh_token  TEXT NOT NULL,
  account_id     TEXT,
  account_email  TEXT,
  account_name   TEXT,
  scopes         TEXT,
  connected_by   INTEGER REFERENCES users(id),
  connected_at   TEXT NOT NULL,
  last_checked_at TEXT
);

/* HOW AN ACTIVITY ENTRY WAS CAPTURED (SURVEILLANCE-VOICE.md §3).

   A COMPANION TABLE, on the owner's instruction (2026-08-18): "track
   voice-created activity entries with an idempotent companion metadata table
   instead of altering the existing activity_log table". That is also what this
   file can actually do — it is re-applied on every portal-setup run and
   `ALTER TABLE ADD COLUMN` is not idempotent, so a column added here would
   bind a fresh database and not the live one. Same shape as activity_removed,
   activity_media and build_custom.

   `source` is a MARKER, never a privilege. §11 is explicit that voice entries
   use the same Edit / Remove system as any other, and §12 that voice and the
   quick buttons converge on the same canonical types. Nothing may read this
   column and decide an entry is more, or less, editable for it.

   `heard` is the raw transcript, which §5 permits to be kept as internal
   diagnostic metadata — it exists to answer "the entry says X, what did they
   actually say?" and must never replace the standardized text. Nothing
   surfaces it yet, deliberately. */
CREATE TABLE IF NOT EXISTS activity_source (
  entry_id   INTEGER PRIMARY KEY REFERENCES activity_log(id),
  source     TEXT NOT NULL CHECK (source IN ('voice')),
  command_id TEXT,                    -- the canonical command, when one matched
  heard      TEXT,                    -- raw transcript, diagnostic only
  at         TEXT NOT NULL
);

/* ONE SPOKEN COMMAND, ONE RECORD — THE HALF THE CLIENT CANNOT DO (§8).

   The loop already guards against a speech engine re-emitting a final result,
   but §8 also names "retries caused by connection/offline synchronisation",
   and those cross a network the browser cannot reason about: a POST that
   actually landed and whose response was lost looks identical to one that
   never arrived. Only the server can tell those apart, and only if the client
   names the utterance.

   The client mints an event id per utterance and keeps it across every retry.
   A second arrival with the same id returns the entry that already exists
   rather than writing another.

   A COMPANION TABLE, like activity_source beside it: schema.sql is re-applied
   on every portal-setup run and ALTER TABLE ADD COLUMN is not idempotent. */
CREATE TABLE IF NOT EXISTS activity_voice_event (
  event_id TEXT    PRIMARY KEY,
  entry_id INTEGER NOT NULL REFERENCES activity_log(id),
  case_no  TEXT    NOT NULL,
  at       TEXT    NOT NULL
);

/* THE TIMESTAMPED PHOTOGRAPH — ORIGINAL AND DERIVATIVE, NAMED AS A PAIR.

   The owner's video brief is explicit that "the system must distinguish
   ORIGINAL EVIDENCE from TIMESTAMPED COPY", and that the original is never
   modified. Both of those are properties of the PAIR, not of either row, so
   the pair is what is recorded: two ordinary `case_evidence` rows, and this
   table saying which is which and what instant was burned into the second.

   A COMPANION TABLE FOR THE USUAL REASON — `case_evidence` cannot gain a
   column, because schema.sql is re-applied on every portal-setup run and
   ALTER TABLE ADD COLUMN is not idempotent. Same reasoning as
   activity_removed, build_custom, case_archive and activity_source.

   `stamped_id` is nullable so the record can exist for the moment between the
   Dropbox upload and the evidence insert, and so a derivative that is later
   deleted leaves the pairing legible rather than dangling.

   `source` is PROVENANCE and it matters: 'exif' means the camera's own
   DateTimeOriginal, 'operator' means a person typed it. An evidence
   timestamp whose origin is unrecorded is an evidence timestamp nobody can
   defend, and this column is the difference between the two.

   A CORRECTION SUPERSEDES rather than overwrites — a new row, and the
   previous one stamped `superseded_at`, matched on `original_id` so no caller
   can supersede another photograph's stamp by naming it. The superseded
   derivative's own evidence row is untouched: removing it would be a purge,
   and nothing in this portal purges. */
CREATE TABLE IF NOT EXISTS photo_stamp (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no       TEXT    NOT NULL,
  original_id   INTEGER NOT NULL REFERENCES case_evidence(id),
  stamped_id    INTEGER REFERENCES case_evidence(id),
  taken_utc     TEXT    NOT NULL,   -- the instant burned into the pixels, UTC
  tz            TEXT    NOT NULL DEFAULT 'America/New_York',
  source        TEXT    NOT NULL CHECK (source IN ('exif','operator')),
  generated_by  INTEGER REFERENCES users(id),
  generated_at  TEXT    NOT NULL,
  superseded_at TEXT                -- null = this is the active derivative
);
CREATE INDEX IF NOT EXISTS idx_pstamp_case ON photo_stamp(case_no, id DESC);
CREATE INDEX IF NOT EXISTS idx_pstamp_orig ON photo_stamp(original_id, id DESC);

-- LEGAL / LAW FIRM intake (Unit 6, owner brief in case-portal/LEGAL-INTAKE.md).
-- A COMPANION TABLE, not a third value in submissions.kind: that CHECK cannot
-- widen idempotently (the build_custom reasoning), and keeping legal cases
-- typed 'consumer' is what makes the pricing rule STRUCTURAL — the retainer
-- selector, agreedRetainer() and the invoice retainer block all key off
-- consumer, so Legal reflects Private pricing because it IS the private
-- pricing path. The marker of record is payload.assignment='legal' on the
-- submission row itself; this table carries the structured firm/matter detail.
-- payment_arrangement is validated in the Worker, no CHECK (the
-- retainer_payment.method precedent) — the four values are the owner's, and a
-- fifth must not need a table rebuild.
CREATE TABLE IF NOT EXISTS legal_intake (
  id                  INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no             TEXT    NOT NULL UNIQUE,
  firm_name           TEXT,
  firm_address        TEXT,
  firm_phone          TEXT,
  firm_email          TEXT,
  attorney_name       TEXT,
  attorney_email      TEXT,
  attorney_phone      TEXT,
  paralegal_name      TEXT,
  paralegal_email     TEXT,
  paralegal_phone     TEXT,
  billing_name        TEXT,
  billing_email       TEXT,
  billing_phone       TEXT,
  billing_reference   TEXT,
  matter_number       TEXT,
  court_case_number   TEXT,
  court_jurisdiction  TEXT,
  assignment_type     TEXT,
  conflict_names      TEXT,
  hearing_date        TEXT,
  trial_date          TEXT,
  deadline            TEXT,
  other_date          TEXT,
  other_date_label    TEXT,
  payment_arrangement TEXT,
  created_at          TEXT    NOT NULL,
  updated_by          INTEGER REFERENCES users(id),
  updated_at          TEXT
);
CREATE INDEX IF NOT EXISTS idx_legal_case ON legal_intake(case_no);

/* ------------------------------------------ REPEAT CLIENT / FIRM PROFILES
   (Unit 7, owner brief and derivations in case-portal/PROFILES.md.)

   A PROFILE IS A REUSABLE DEFAULT. A CASE IS A SNAPSHOT. Selecting a profile
   PREFILLS a new assignment; the case is then written from the form body the
   way it always was, into `submissions` and `legal_intake`, and nothing in any
   case read path joins back to these tables. So "editing a firm must not
   rewrite prior cases" is STRUCTURAL — there is no code path by which it
   could — rather than a rule someone has to keep remembering.

   `kind` CARRIES NO CHECK CONSTRAINT, deliberately. schema.sql is re-applied
   on every portal-setup run and CREATE TABLE IF NOT EXISTS is a no-op against
   a database that already has the table, so a CHECK edited here would bind a
   FRESH database while the LIVE one kept the old one — passing every test and
   failing only in production. `submissions.kind` is this project's own proof
   of the cost: it could not widen for Legal, so a legal case had to be stored
   as 'consumer' with a payload marker. A fourth client category must be an
   ordinary Worker edit. Same reasoning as payment_methods.method,
   retainer_payment.method and legal_intake.payment_arrangement.

   NO PRICE LIVES HERE AND NOTHING CAN BE MARKED PAID FROM A PROFILE. There is
   deliberately no retainer, rate, matter number or amount column anywhere in
   these four tables: agreedRetainer(), case_retainer and RATES stay the only
   pricing sources, and a per-firm figure would be a second answer to them that
   goes stale the moment the real one moves. `payment_arrangement` is a legal
   ARRANGEMENT preference and never a payment — the same word the case panel
   uses, and it means the same thing there: a request.

   The address is ONE block rather than city/state/ZIP columns, because every
   surface it prefills or is saved from already stores one block
   (legal_intake.firm_address, the payload's client_address, invoices.bill_to).
   Splitting it here would mean parsing on the way in and composing on the way
   out — two places to be wrong about the same string. */
CREATE TABLE IF NOT EXISTS profile (
  id                  INTEGER PRIMARY KEY AUTOINCREMENT,
  kind                TEXT    NOT NULL,   -- law_firm | insurance_org | private_client (Worker-validated, no CHECK)
  name                TEXT    NOT NULL,   -- the firm, the carrier, or the person: ONE searched column
  name_norm           TEXT    NOT NULL,   -- computed in the Worker; D1 has no regex
  email               TEXT,               -- the office inbox, or the private client's own
  address             TEXT,
  address_norm        TEXT    NOT NULL DEFAULT '',  -- the same address normalised, for the duplicate check
  billing_name        TEXT,               -- an AP desk that is not one of the contacts
  billing_email       TEXT,
  payment_arrangement TEXT,               -- law_firm only; validated against LEGAL_ARRANGEMENTS
  notes               TEXT,               -- admin-only, never sent anywhere
  active              INTEGER NOT NULL DEFAULT 1,
  created_by          INTEGER REFERENCES users(id),
  created_at          TEXT    NOT NULL,
  updated_by          INTEGER REFERENCES users(id),
  updated_at          TEXT
);
CREATE INDEX IF NOT EXISTS idx_profile_dir  ON profile(active, kind, name);
CREATE INDEX IF NOT EXISTS idx_profile_norm ON profile(name_norm);
CREATE INDEX IF NOT EXISTS idx_profile_addr ON profile(address_norm);

/* The organisation's people. first_name and last_name are separate columns —
   the owner's rule is that a firm's attorneys, paralegals and billing contact
   must not be crammed into one concatenated text field — and nothing stores a
   composed display string, so there is none to drift.

   `role` carries no CHECK for the reason above and one more: the vocabulary
   DIFFERS BY PROFILE KIND (Attorney/Paralegal/Legal Assistant/Billing/Office
   Manager against Adjuster/Claims Examiner/SIU/Attorney/Billing), which a
   single-column CHECK cannot express at all — it could only be the union, and
   would then permit Adjuster on a law firm while still refusing to widen. */
CREATE TABLE IF NOT EXISTS profile_contact (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  profile_id INTEGER NOT NULL,
  first_name TEXT,
  last_name  TEXT,
  name_norm  TEXT    NOT NULL DEFAULT '', -- the two names normalised, for search
  role       TEXT,                        -- per-kind vocabulary, validated in the Worker
  email      TEXT,
  preferred  INTEGER NOT NULL DEFAULT 0,  -- the one contact a new assignment defaults to
  active     INTEGER NOT NULL DEFAULT 1,
  position   INTEGER NOT NULL DEFAULT 0,
  notes      TEXT,
  created_by INTEGER REFERENCES users(id),
  created_at TEXT    NOT NULL,
  updated_by INTEGER REFERENCES users(id),
  updated_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_pcontact      ON profile_contact(profile_id, active, position);
CREATE INDEX IF NOT EXISTS idx_pcontact_norm ON profile_contact(name_norm);
/* At most one preferred contact per profile, enforced by the DATABASE rather
   than by a check in the route — so two taps on a flaky connection cannot
   crown two. The case_day_pauses open-pause index is the same shape. */
CREATE UNIQUE INDEX IF NOT EXISTS idx_pcontact_pref
  ON profile_contact(profile_id) WHERE preferred = 1;

/* Numbers are ROWS, one per number with its own label — the case_phone rule,
   and the owner's approved multiple-number direction. `contact_id` NULL means
   the number belongs to the ORGANISATION itself (the main office line, or a
   private client's own numbers), which columns hanging off a contact could not
   have carried. `position` 0 is the primary and 1 the secondary, so "secondary
   phone" needed no second column.

   `digits` is the number reduced to its digits, written by the Worker at save
   time: phone search has to match (540) 555-1212 against 5405551212 and D1 has
   no regex, so the canonical form is stored beside the one the office typed.
   It is a search key and is never displayed. */
CREATE TABLE IF NOT EXISTS profile_phone (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  profile_id INTEGER NOT NULL,
  contact_id INTEGER,                     -- NULL = the organisation's own line
  label      TEXT,                        -- mobile | work | home | other
  number     TEXT    NOT NULL,            -- exactly as the office typed it
  digits     TEXT    NOT NULL DEFAULT '', -- the same number, digits only, for search
  position   INTEGER NOT NULL DEFAULT 0,
  created_at TEXT    NOT NULL,
  updated_at TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_pphone     ON profile_phone(profile_id, contact_id, position);
CREATE INDEX IF NOT EXISTS idx_pphone_dig ON profile_phone(digits);

/* THE ONE CONNECTION BETWEEN A PROFILE AND A CASE, and it is written only by
   an explicit act: creating an assignment from a selected profile, an admin
   pressing Use this profile on a submission, or Save as profile from a case.
   Never inferred from a matching name, an address or an email — the
   recipientIsCarrier() lesson is standing policy here.

   `case_no` is the primary key: one profile per case, so re-associating
   REPLACEs rather than accumulating, and the case screen has one answer to
   show. Recent matters is the reverse read, indexed and LIMITed.

   Case-scoped, so DEMO_SWEEP deletes it with the case. The other three tables
   are NOT swept: a link is case data and a profile is reference data, and
   clearing a test case must not delete a real firm. And no REFERENCES clause
   on profile_id, deliberately — a foreign key here invites ON DELETE CASCADE,
   which is the exact thing the owner forbade ("do not delete a historical case
   because a client profile was removed"). Cross-boundary ids validated in the
   Worker are already the house norm (build_items.evidence_id,
   case_phone.subject_id). */
CREATE TABLE IF NOT EXISTS case_profile (
  case_no      TEXT PRIMARY KEY,
  profile_id   INTEGER NOT NULL,
  contact_id   INTEGER,                   -- the person the assignment was started from
  /* THE PROVENANCE IS A SNAPSHOT TOO. Reading the contact's name back through
     the live contact list meant removing that person from the firm blanked a
     line on a case that had not changed — while the screen said "no case
     changed", which was true of the data and false of what the office saw.
     The name of who the assignment was started from is a fact about the
     assignment; it is written once and never re-resolved. */
  contact_name TEXT,
  source       TEXT,                      -- prefill | linked | saved_from_case
  linked_by    INTEGER REFERENCES users(id),
  linked_at    TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_caseprof_recent ON case_profile(profile_id, linked_at DESC);

/* ------------------------------------------- WHICH REPORT TEMPLATE (Unit 9)

   Six report STYLES over ONE report engine. A template is presentation — the
   document's title, its section headings, their order, and which optional
   sections appear — and it decides nothing about the facts: the report body,
   the evidence selection, the timestamps and the activity entries are the same
   records whichever template is chosen.

   A MARKER TABLE, not a column on `case_builds`, for the reason written above
   `build_custom` a few tables up: schema.sql is re-applied on every
   portal-setup run, `ALTER TABLE ADD COLUMN` is not idempotent, and a column
   added here would bind a FRESH database while the LIVE one kept the old
   shape. Same family as build_custom, build_summary and activity_removed.

   `template` carries NO CHECK, deliberately — a seventh style must cost an
   ordinary Worker edit, never a table rebuild. The allowed ids live in the
   Worker beside the other validated vocabularies.

   ABSENT MEANS GENERAL. Every report that exists today has no row here and
   must keep rendering exactly as it does, so the reader treats a missing row
   as the general format rather than as a problem. That is also what stops a
   later change to the template definitions from rewriting historical
   documents: a finalized build keeps the id it was finalized with, and a
   build that never chose one keeps the format it was always printed in. */
CREATE TABLE IF NOT EXISTS build_template (
  build_id INTEGER PRIMARY KEY,
  template TEXT    NOT NULL,          -- validated in the Worker, no CHECK
  set_by   INTEGER REFERENCES users(id),
  set_at   TEXT    NOT NULL
);

/* ------------------------------------------------------- EVIDENCE INTEGRITY

   Unit 11 (owner brief verbatim in case-portal/EVIDENCE-INTEGRITY.md). Enough
   metadata to answer, for one artifact: what file is this, whose case, who put
   it here, when it was captured / filed / generated, whether it is an original
   or a derivative of something, what its SHA-256 is, where the authoritative
   copy lives, and whether the bytes still match.

   WHAT THIS IS NOT. It is an INTEGRITY RECORD, not a chain of custody: nothing
   here records a custody transfer, because the portal does not observe one. The
   wording everywhere reads "current bytes match the hash recorded by this
   portal", never "verified" in the sense a court means it.

   ONE ROW PER FILING, NOT PER FILE. `artifact_kind` + `artifact_id` name the
   thing; the live record is the newest row for that pair with `superseded_at`
   null. That is `photo_stamp`'s shape and it is here for the same reason — a
   correction must not erase what was recorded before it, so a re-record
   supersedes and the earlier hash stays readable. Nothing in this portal
   replaces stored bytes (Dropbox uploads are `add` + autorename and there is no
   replace route), so a superseding row is a re-READING of the same file, and
   the history is what shows that the answer changed.

   `sha256` IS NULLABLE AND THAT IS THE POINT. A file whose bytes cannot be read
   gets no row at all rather than a placeholder — "do not invent a hash" — and
   the column is nullable only so a future artifact class that is genuinely
   size-exempt can be recorded without one. Nothing writes a null today.

   `hash_origin` IS PROVENANCE, the same idea as `photo_stamp.source`. 'worker'
   means this Worker held the bytes and hashed them. 'device' means the browser
   that GENERATED the file hashed it there and sent the digest — the only
   honest answer for a timestamped video, whose bytes never exist in one piece
   anywhere but that device. An integrity record whose origin is unrecorded is
   one nobody can weigh.

   NO CHECK CONSTRAINTS, per the standing rule: `artifact_kind`, `artifact_role`
   and `derivative_type` are validated in the Worker so a new artifact class is
   an ordinary edit rather than a table rebuild schema.sql cannot do
   idempotently.

   NO MEDIA LIVES HERE. No blob column, no thumbnail, no copy — the bytes stay
   in exactly one place and this table only describes them. */
CREATE TABLE IF NOT EXISTS evidence_integrity (
  id               INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no          TEXT    NOT NULL,
  artifact_kind    TEXT    NOT NULL,   -- evidence | video_stamp | report_pdf (Worker-validated)
  artifact_id      INTEGER NOT NULL,   -- the id within that kind
  filename         TEXT,
  content_type     TEXT,
  byte_size        INTEGER,
  sha256           TEXT,               -- 64 lowercase hex
  hash_origin      TEXT    NOT NULL,   -- worker | device
  artifact_role    TEXT    NOT NULL,   -- original | derivative
  derivative_type  TEXT,               -- timestamped_photo | timestamped_video | report_pdf | other_generated
  source_kind      TEXT,               -- evidence | build | external
  source_id        INTEGER,            -- the id, when the source is held by the portal
  source_ref       TEXT,               -- the name/reference, when it is not
  storage_provider TEXT,               -- dropbox | r2 | device
  storage_ref      TEXT,               -- dropbox path or r2 key; admin-only on the way out
  capture_at       TEXT,               -- when the material was captured, if authoritative
  generated_at     TEXT,               -- when a derivative was made
  filed_at         TEXT,               -- when the portal received/filed it
  recorded_by      INTEGER REFERENCES users(id),
  recorded_at      TEXT    NOT NULL,
  superseded_at    TEXT                -- null = the live record for this artifact
);
CREATE INDEX IF NOT EXISTS idx_eint_case ON evidence_integrity(case_no, id DESC);
CREATE INDEX IF NOT EXISTS idx_eint_art  ON evidence_integrity(artifact_kind, artifact_id, id DESC);

/* ---------------------------------------------------- DAILY SUMMARY (Unit 12)

   The owner's brief is verbatim in case-portal/DAILY-SUMMARY.md. One authored
   narrative paragraph per INVESTIGATION DAY — the professional prose the
   report builder assembles from the day's own recorded facts and the writer
   then edits freely.

   A COMPANION TABLE KEYED BY day_id, for the standing reason (schema.sql is
   re-applied on every portal-setup run; case_reports and case_days cannot gain
   a column idempotently) — and day_id as PRIMARY KEY is the same shape as
   idx_reports_day: a day has one report and one summary, and "do not carry
   yesterday's selections into another day" is structural because the row IS
   per-day.

   `narrative` is the authored text — a SNAPSHOT, like every narrative here.
   Editing the activity log later rewrites nothing stored in this row; the
   builder offers a rebuild and a person decides. `config` is the builder's
   selections (chosen opening, vehicle ids, included activity entries, wording
   modes), stored so reopening the builder restores the writer's choices
   instead of guessing them — selections and prose kept apart so regenerating
   one sentence never has to parse the paragraph.

   NOTHING HERE DUPLICATES THE ACTIVITY LOG. The log stays the authoritative
   source record; this is downstream authored material, the same relationship
   `case_reports.body` already has to it. */
/* WHO ENDED THE INVESTIGATION DAY — owner decision, 2026-08-21, at closeout.

   "If Admin or another authorized user ends someone else's surveillance day,
   the UI/history must clearly say Ended by Admin or Ended by [name]. Never
   make it appear the original investigator ended it."

   A COMPANION TABLE rather than columns on `case_days`: schema.sql is
   re-applied on every portal-setup run and ALTER TABLE ADD COLUMN is not
   idempotent — editing the table in place would leave a FRESH database with
   the column while the LIVE one, created before the edit, still lacked it. The
   same reasoning produced `activity_removed`, `build_custom`, `build_template`
   and `case_day_summary`.

   `ended_role` is the actor's role AT THE MOMENT THEY ENDED IT, stored rather
   than re-derived from `users` later: an account demoted next month must not
   retroactively rewrite what a day's history says happened. That is
   `photo_stamp.source` and `evidence_integrity.hash_origin` again — a record
   whose provenance is re-derived later is one nobody can weigh.

   WHETHER THE DAY WAS SELF-ENDED IS DELIBERATELY NOT STORED. It is exactly
   `ended_by = case_days.investigator_id`, and a second copy of a derivable
   fact is a second thing that can drift.

   `case_no` is carried like `case_day_summary` carries it — it is what makes
   the DEMO_SWEEP drift guard cover this table automatically, since that guard
   derives its list from the schema's own `case_no` columns. */
CREATE TABLE IF NOT EXISTS case_day_end (
  day_id     INTEGER PRIMARY KEY,     -- one end per day; a day ends once
  case_no    TEXT    NOT NULL,
  ended_by   INTEGER NOT NULL REFERENCES users(id),
  ended_role TEXT    NOT NULL,        -- 'admin' | 'investigator', as it was then
  at         TEXT    NOT NULL         -- server instant of the press
);
CREATE INDEX IF NOT EXISTS idx_day_end_case ON case_day_end(case_no);

CREATE TABLE IF NOT EXISTS case_day_summary (
  day_id     INTEGER PRIMARY KEY,     -- the investigation day this narrates
  case_no    TEXT    NOT NULL,
  narrative  TEXT    NOT NULL DEFAULT '',
  config     TEXT    NOT NULL DEFAULT '{}',
  created_by INTEGER REFERENCES users(id),
  created_at TEXT    NOT NULL,
  updated_by INTEGER REFERENCES users(id),
  updated_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_dsummary_case ON case_day_summary(case_no);

/* ----------------------------------------------- STORAGE FAILURES (Unit 14)

   The owner's brief names "failed uploads" as part of the storage-health
   system, so a refused storage write leaves a ROW — until this table, a
   refusal was reported only to the person holding the file at that moment,
   and the office had no way to see a bad afternoon in the field.

   FAILURES ONLY. A successful upload is its own record (the evidence row),
   and success rows here would just be a second copy that drifts. The write is
   BEST-EFFORT at the refusal site: a failed log write never changes what the
   caller is told, and with this table absent every refusal answers exactly as
   it did before — asserted, because a health feature that can break the thing
   it watches is worse than none.

   `reason` is the same code the caller was given (provider_not_configured,
   dropbox_disconnected, dropbox_unreachable, dropbox_refused_upload …), so
   the panel and the person who was refused read one vocabulary. */
CREATE TABLE IF NOT EXISTS storage_failure (
  id       INTEGER PRIMARY KEY AUTOINCREMENT,
  at       TEXT    NOT NULL,
  kind     TEXT    NOT NULL,        -- evidence | photo_stamp | video_stamp | report_pdf
  case_no  TEXT,
  filename TEXT,
  reason   TEXT    NOT NULL,
  user_id  INTEGER REFERENCES users(id)
);
CREATE INDEX IF NOT EXISTS idx_stfail_at ON storage_failure(id DESC);

/* ------------------------------------------------ RETENTION CONTROLS (Unit 17)

   The owner's seven decisions are verbatim in case-portal/RETENTION.md; read
   them before changing any of this. The five retention states are DERIVED —
   Active is the absence of markers, Archived and Deleted are the tables that
   already exist — so these three tables add only what the record lacked: the
   manual retain-until date, the scheduled-for-deletion INTENT, the current
   legal hold, and the prior/new/actor/reason audit trail.

   NOTHING HERE DESTROYS ANYTHING. Scheduling deletion is a record of intent
   (decision 2: no true purge; decision 6: no Dropbox byte deletion); the only
   writer that removes bytes anywhere in this Worker remains the existing
   per-file evidence delete, and a hold now blocks even that. */
CREATE TABLE IF NOT EXISTS case_retention (
  case_no        TEXT PRIMARY KEY,
  retain_until   TEXT,               -- YYYY-MM-DD, set and cleared by hand (decision 3)
  schedule_state TEXT,               -- null | 'scheduled' (worker-validated, no CHECK)
  scheduled_by   INTEGER REFERENCES users(id),
  scheduled_at   TEXT,
  updated_by     INTEGER REFERENCES users(id),
  updated_at     TEXT
);

/* THE CURRENT HOLD — one active per case; released_at null means active. The
   HISTORY of holds lives in retention_event, so re-placing a hold does not
   overwrite the record of the last one. */
CREATE TABLE IF NOT EXISTS legal_hold (
  case_no     TEXT PRIMARY KEY,
  reason      TEXT    NOT NULL,
  placed_by   INTEGER REFERENCES users(id),
  placed_at   TEXT    NOT NULL,
  released_by INTEGER REFERENCES users(id),
  released_at TEXT
);

/* The audit record the Unit 17 audit found missing everywhere: prior value,
   new value, actor, reason, moment — append-only, per case. */
CREATE TABLE IF NOT EXISTS retention_event (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  case_no     TEXT    NOT NULL,
  action      TEXT    NOT NULL,      -- retain_until_set|retain_until_cleared|scheduled|unscheduled|hold_placed|hold_released
  prior_value TEXT,
  new_value   TEXT,
  reason      TEXT,
  user_id     INTEGER REFERENCES users(id),
  at          TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_retev_case ON retention_event(case_no, id DESC);

/* ---------------------------------------------- invoice payments (Unit 18)

   Two companion tables, the retainer-payment pattern exactly: `case_evidence`
   could not gain a column and neither can `invoice_payments`, because
   schema.sql is re-applied on every portal-setup run and ALTER TABLE is not
   idempotent. The same reasoning that produced `retainer_payment_token` and
   `retainer_payment_void`, one subsystem later. */

/* The idempotency claim. `token` is the PRIMARY KEY and deliberately has no
   ON CONFLICT clause at its insert site: a repeat token must RAISE so the
   transaction rolls back and the payment is not written twice. `payment_id` is
   filled by the same batch that writes the payment, so a claim never exists
   without the money it guards — the state the retainer version was rebuilt to
   remove. */
CREATE TABLE IF NOT EXISTS invoice_payment_token (
  token      TEXT PRIMARY KEY,
  invoice_id INTEGER NOT NULL,
  payment_id INTEGER,
  claimed_at TEXT    NOT NULL
);

/* A void is a MARKER, never a delete: the payment row stays, the audit trail
   stays, and every sum simply stops counting it. Financial history is not
   rewritten in this portal — the same promise `activity_removed`, the invoice
   void and evidence `deleted_at` already make. */
CREATE TABLE IF NOT EXISTS invoice_payment_void (
  payment_id INTEGER PRIMARY KEY,
  reason     TEXT,
  voided_by  INTEGER REFERENCES users(id),
  voided_at  TEXT    NOT NULL
);

/* -------------------------------------------------- alert failures (Unit 20)

   THE MINIMUM THAT MAKES A FAILED ALERT NON-SILENT, and deliberately not more.
   INTAKE-OPS.md §1 asks for a queued/sent/failed/retried status log; the owner
   deferred that by name ("Do NOT invent a retry system or retry policy"), and
   this is not it: there is no queue, no attempt model, no retry and no
   redelivery. It records only that a send did not reach anyone, so an admin can
   see it rather than believing the office was told.

   Written best-effort at the one chokepoint — a failed row can never change
   what the caller was told, the `storage_failure` rule. */
CREATE TABLE IF NOT EXISTS alert_failure (
  id       INTEGER PRIMARY KEY AUTOINCREMENT,
  event    TEXT    NOT NULL,     -- intakes|payments|reports|packages|tasks
  case_no  TEXT,                 -- admin-only surface; null on a pre-case send
  reason   TEXT    NOT NULL,     -- not_configured|no_recipients|send_failed|error|not_set_up
  of_count INTEGER NOT NULL DEFAULT 0,
  at       TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_alertfail ON alert_failure(id DESC);

/* ------------------------------- case content removal (Unit 39)

   ONE TOMBSTONE TABLE FOR THE RECORDS THAT HAD NO WAY OUT. Activity already
   had `activity_removed` and evidence already had `case_evidence.deleted_at`;
   everything else in a case — the investigation day itself, the day's written
   summary, an internal note, a comm-log line, an expense, a subject, a
   vehicle, a task — could be created and then sat in the working case for
   ever. That is the owner's own description of the problem this closes.

   ONE TABLE RATHER THAN SEVEN, keyed by (kind, ref_id), because seven
   near-identical companion tables is seven places for the same rule to drift
   and seven guards to remember. The two that already exist keep their own
   shape: rewriting them would be a migration this schema cannot do
   idempotently, and they work.

   `kind` CARRIES NO CHECK, deliberately — Unit 7's rule, learned from
   `submissions.kind`, which could not widen for Legal and cost a payload
   marker instead. `schema.sql` is re-applied on every portal-setup run, so a
   CHECK edited in place would leave a FRESH database accepting a new kind
   while the LIVE one still refused it: a divergence that passes every test and
   fails only in production. An eighth kind must be an ordinary Worker edit.

   THIS IS STATE, NOT HISTORY. Restoring deletes the row, which is what makes
   "is it removed?" one indexed lookup rather than a max-by-time scan — so the
   trail lives beside it in `case_content_event`, and history survives the
   answer changing. Unit 17's `case_retention` + `retention_event` shape. */
CREATE TABLE IF NOT EXISTS case_content_removed (
  kind       TEXT    NOT NULL,   -- day|day_summary|note|comm|expense|subject|vehicle|task|evidence
  ref_id     INTEGER NOT NULL,   -- the row's own id, in ITS table
  case_no    TEXT    NOT NULL,
  removed_by INTEGER REFERENCES users(id),
  removed_at TEXT    NOT NULL,
  reason     TEXT,
  PRIMARY KEY (kind, ref_id)
);
CREATE INDEX IF NOT EXISTS idx_content_removed_case ON case_content_removed(case_no, kind);

/* THE TRAIL, APPEND-ONLY. Every removal and every restore, with who and when,
   so an audit survives a record being put back — and so evidence, whose state
   lives in its own columns and is CLEARED by a restore, still has a history.

   `kind='evidence'` rows here serve a second purpose the storage meter needs:
   their presence is what says the bytes were PRESERVED rather than destroyed.
   Evidence deleted before Unit 39 had its file removed from Dropbox or R2 at
   the moment of deletion, so those bytes are genuinely gone; evidence deleted
   from Unit 39 onward keeps its file. The meter has to tell those apart or it
   reports the wrong number in one direction or the other. */
CREATE TABLE IF NOT EXISTS case_content_event (
  id      INTEGER PRIMARY KEY AUTOINCREMENT,
  kind    TEXT    NOT NULL,
  ref_id  INTEGER NOT NULL,
  case_no TEXT    NOT NULL,
  action  TEXT    NOT NULL,      -- removed|restored
  reason  TEXT,
  actor   INTEGER REFERENCES users(id),
  at      TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_content_event_case ON case_content_event(case_no, id DESC);
CREATE INDEX IF NOT EXISTS idx_content_event_ref ON case_content_event(kind, ref_id, id DESC);

/* ------------------------------------------- DASHBOARD FEED HIDES (DASH-DELETE)

   Recent activity is COMPOSED at read time from six real tables — there are no
   feed rows — and its sources include money, reports and package events, which
   are non-deletable by the owner's own limits. So "remove from the feed" is a
   marker here, never a touch on a source row: the line stops rendering, the
   record it described is untouched, and the marker says who hid it and when.

   `kind` carries no CHECK (the Unit 7 rule — widening a CHECK is the rebuild
   `schema.sql` cannot do idempotently); the Worker validates it against the
   feed's own arm list. PRIMARY KEY (kind, ref_id) makes a double tap
   idempotent. `case_no` is kept so the TEST- sweep can clear markers with the
   case they pointed at, and so the record answers whose case the line was
   about after the fact. */
CREATE TABLE IF NOT EXISTS feed_hidden (
  kind      TEXT    NOT NULL,   -- intake | day | report | evidence | payment | package
  ref_id    INTEGER NOT NULL,   -- the source row's own id in that arm's table
  case_no   TEXT    NOT NULL,
  hidden_by INTEGER REFERENCES users(id),
  hidden_at TEXT    NOT NULL,
  PRIMARY KEY (kind, ref_id)
);

/* --------------------------------- ASSISTANT BETA AUDIT LOG (ASSISTANT.md §26)

   Every Assistant SIMULATION is recorded here and NOWHERE the real history
   lives: a dry run must never look like a send, so nothing about this table
   touches `send_log`, `payment_send` or the lead ladder, and nothing that
   reads those ever reads this. `outcome` is written by the Worker — the
   literal 'SIMULATED — NOT SENT' — so every row states on its face that no
   message left the building.

   `case_no` follows the send_log rule: null unless the reference actually
   resolved to a case, so a typed reference cannot credit a future case with
   a rehearsal. `action` carries no CHECK (the Unit 7 rule); the Worker's own
   allow-list is the validation, so a later unit's simulation kind is an
   ordinary edit. */
CREATE TABLE IF NOT EXISTS assistant_log (
  id        INTEGER PRIMARY KEY AUTOINCREMENT,
  action    TEXT    NOT NULL,   -- what was rehearsed: 'intake_send', later units add their own
  outcome   TEXT    NOT NULL,   -- 'SIMULATED — NOT SENT', stated per row, never implied
  case_no   TEXT,               -- null unless the reference resolved to a real case
  recipient TEXT    NOT NULL,   -- a rehearsal: who WOULD have received it, and nobody
                               -- did. A Command Center row addresses nobody and
                               -- stores '' — empty because there is no recipient,
                               -- never a placeholder standing in for one.
  detail    TEXT,               -- JSON: door, context, subject line
  done_by   INTEGER REFERENCES users(id),
  done_at   TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_asstlog_case ON assistant_log(case_no, id DESC);

-- ---------------------------------------------------------------------------
-- THE EXACT DOCUMENT THAT WAS SENT (owner brief 2026-09-07 §1).
--
-- `send_log` records that a send HAPPENED — who, when, which product, whether
-- the provider took it. It was never a record of WHAT WENT, and the owner's
-- question is the second one: "which exact rate sheet and terms did this
-- client receive and sign?" That cannot be answered by re-rendering today's
-- template, because the template is the thing that changes.
--
-- SO THIS TABLE STORES THE RENDERED BYTES, not a recipe for them. `subject`,
-- `body_text` and `body_html` are the exact strings handed to the mail
-- provider, and `content_hash` is their SHA-256 — an identifier of the
-- CONTENT rather than of the product. The sheet's display name ("Private
-- Client — $1,500") is deliberately NOT the version: two documents with
-- different non-refundable amounts wear that same name.
--
-- `send_log` IS UNTOUCHED AND STAYS THE SEND LOG. Nothing here replaces it,
-- its CHECK is not widened, and no existing row is rewritten — the two are
-- joinable through `case_no` and `sent_at` and neither needs the other to
-- exist. That is what makes this a safe addition rather than a migration.
--
-- `kind` carries NO CHECK (the Unit 7 rule): a fourth document type is an
-- ordinary Worker edit, not the non-idempotent table rebuild `schema.sql`
-- cannot perform.
--
-- `case_no` follows the send_log rule exactly: NULL unless the office's typed
-- reference actually resolved to a case, so a pre-case send can never be
-- adopted by a later case of the same name. `case_ref` keeps what was typed.
CREATE TABLE IF NOT EXISTS sent_document (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  doc_id          TEXT    NOT NULL UNIQUE,  -- stable public id, 128-bit random
  kind            TEXT    NOT NULL,         -- rate_sheet | intake | payment_options
  sheet_id        TEXT,                     -- private_retainer | insurance_assignment | …
  send_context    TEXT,                     -- private | insurance | legal
  legal_service   TEXT,                     -- the fixed/retainer service, when named
  case_no         TEXT,                     -- NULL unless it resolved to a real case
  case_ref        TEXT,                     -- what the office typed, verbatim
  client_name     TEXT,                     -- survives a PRE-CASE send: §5
  client_email    TEXT,
  client_phone    TEXT,
  recipient       TEXT    NOT NULL,         -- where it actually went
  retainer_amount REAL,                     -- the agreed figure this document carried
  non_refundable  REAL,                     -- the owner-selected portion, exactly
  flat_fee        REAL,                     -- the legal fixed fee, when that is the model
  terms_json      TEXT,                     -- the engagement lines as rendered, verbatim
  intake_included INTEGER NOT NULL DEFAULT 0,
  intake_kind     TEXT,                     -- private | legal | insurance
  intake_label    TEXT,
  intake_door     TEXT,                     -- the URL that was actually sent
  subject         TEXT    NOT NULL,
  body_text       TEXT    NOT NULL,
  body_html       TEXT    NOT NULL,
  content_hash    TEXT    NOT NULL,         -- SHA-256 of subject + text + html
  ok              INTEGER NOT NULL DEFAULT 0,
  detail          TEXT,                     -- the provider's reason, when it refused
  record_copy     INTEGER NOT NULL DEFAULT 0,
  record_reason   TEXT,
  record_at       TEXT,
  sent_by         INTEGER REFERENCES users(id),
  sent_at         TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_sentdoc_case ON sent_document(case_no, id DESC);
CREATE INDEX IF NOT EXISTS idx_sentdoc_kind ON sent_document(kind, id DESC);

-- THE FULL CUSTOM PRIVATE AGREEMENT'S OWN FIGURES (owner brief 2026-09-23 §13).
-- A COMPANION TABLE, not columns on sent_document: schema.sql is re-applied on
-- every portal-setup run and ALTER TABLE ADD COLUMN is not idempotent, which is
-- the reasoning behind build_custom, activity_removed, legal_intake and every
-- other companion in this file.
--
-- sent_document ALREADY preserves the document itself — subject, body_text,
-- body_html and content_hash are the bytes the provider was handed, so "never
-- rebuilt from current settings" is structural and does not depend on this
-- table existing. What this adds is the BUILDER'S OWN INPUTS: the figures the
-- office typed, which of them were overridden, and which terms were ticked, so
-- the record can answer "what did we quote and why does it say that" rather
-- than only "what did it say".
--
-- agreement_type carries NO CHECK (the Unit 7 rule) — a second custom
-- agreement shape must be an ordinary Worker edit, not a table rebuild.
CREATE TABLE IF NOT EXISTS sent_document_custom (
  doc_id                  TEXT PRIMARY KEY,   -- the sent_document this belongs to
  agreement_type          TEXT NOT NULL,      -- full_custom
  title                   TEXT,               -- the document's own name
  hourly_rate             REAL,
  scheduled_days          REAL,
  hours_per_day           REAL,
  total_hours             REAL,               -- as sent: the override where there was one
  total_due               REAL,               -- as sent
  computed_total_hours    REAL,               -- what the arithmetic said, kept beside it
  computed_total_due      REAL,
  hours_overridden        INTEGER NOT NULL DEFAULT 0,
  total_overridden        INTEGER NOT NULL DEFAULT 0,
  payment_label_kind      TEXT,               -- total_due | retainer | custom
  payment_label_custom    TEXT,               -- the owner's own words, verbatim
  payment_label           TEXT,               -- as printed
  minimum_hours_included  INTEGER NOT NULL DEFAULT 0,
  minimum_hours           REAL,
  non_refundable_included INTEGER NOT NULL DEFAULT 0,
  non_refundable          REAL,
  terms_included          TEXT,               -- JSON array of the term keys shown
  payment_methods         TEXT,               -- JSON array of the ids that rode with it
  spec_json               TEXT,               -- the whole resolved spec, verbatim
  recorded_at             TEXT NOT NULL
);

-- ONE ATTEMPT KEY PER SEND (§10). The page mints a key per attempt, reuses it
-- across a failure and mints a new one for a deliberate new send — the shape
-- `retainer_payment_token` already has, and for the same reason: a dropped
-- response is indistinguishable from a lost request, and emailing a client
-- twice because the first answer never arrived is the failure that costs the
-- firm its credibility rather than a row.
--
-- THE KEY IS CLAIMED BEFORE THE PROVIDER IS CALLED. A repeat key whose
-- document row exists returns that record and sends nothing. A repeat key with
-- NO document row means the previous attempt died between the claim and the
-- record — genuinely indeterminate, and the honest answer is to say so and
-- point at the send history, never to send again and hope.
CREATE TABLE IF NOT EXISTS document_send_attempt (
  attempt_key TEXT PRIMARY KEY,
  doc_id      TEXT,               -- filled in once the document it guards exists
  kind        TEXT,
  claimed_at  TEXT    NOT NULL
);

-- WHICH EXACT DOCUMENT A CLIENT SIGNED (§2).
--
-- No acknowledgement checkbox was added and none may be: the owner's decision
-- is that the client's existing signature covers the whole document. What was
-- missing is not consent, it is the LINK — the intake carried no reference to
-- the rate sheet that produced it, so "which terms did they sign?" could only
-- be answered by re-rendering today's template over yesterday's send.
--
-- The link is written when a submission arrives carrying the token its own
-- intake door was issued with. Nothing is inferred: no name matching, no email
-- matching, no nearest-in-time guess — the `recipientIsCarrier` lesson, which
-- this project has already paid for four times. A submission with no token
-- links to nothing and says so.
CREATE TABLE IF NOT EXISTS document_acceptance (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  doc_id        TEXT    NOT NULL,
  case_no       TEXT,               -- the submission's own case number
  submission_id INTEGER,            -- submissions.id
  signed_name   TEXT,               -- what they typed, verbatim
  signed        INTEGER NOT NULL DEFAULT 0,  -- a signature image is present
  accepted_at   TEXT,               -- the submission's own instant
  linked_at     TEXT    NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_docaccept_pair
  ON document_acceptance(doc_id, submission_id);
CREATE INDEX IF NOT EXISTS idx_docaccept_case ON document_acceptance(case_no, id DESC);

-- EVERY ATTEMPT TO PUT THE OFFICE'S RECORD COPY IN ITS INBOX (§8/§9).
-- Append-only, and it keeps FAILURES: "the client was sent this and the office
-- copy did not arrive" is exactly the state the owner asked to be able to see
-- and act on, and a table that only kept successes could not show it.
CREATE TABLE IF NOT EXISTS document_record_copy (
  id      INTEGER PRIMARY KEY AUTOINCREMENT,
  doc_id  TEXT    NOT NULL,
  ok      INTEGER NOT NULL,
  reason  TEXT,
  sent_to TEXT,
  resend  INTEGER NOT NULL DEFAULT 0,   -- 0 = rode with the send, 1 = asked for later
  sent_by INTEGER REFERENCES users(id),
  sent_at TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_doccopy_doc ON document_record_copy(doc_id, id DESC);

-- ===========================================================================
-- EVERY CLIENT RECORD PACKET THAT WAS GENERATED (owner brief 2026-09-08 §16)
--
-- APPEND-ONLY, AND A REGENERATION IS A NEW ROW. "Never overwrite historical
-- packet-generation records" is the owner's own line, and it is the whole
-- reason this is a table rather than a column on the case: two packets built
-- from the same case a month apart are two different documents, and the second
-- one existing must not erase the fact that the first was handed to a bank.
--
-- IT RECORDS THE PACKET, NOT THE PACKET'S CONTENTS. The source IDs say which
-- records the document was compiled from — the exact rate-sheet document, the
-- submission, the payments, the closeout — so a packet can be tied back to the
-- rows it reproduced without this table storing a second copy of any of them.
-- The PDF itself is composed in the operator's own browser and downloaded; the
-- hash is of the file they actually received.
--
-- `status` carries no CHECK, the Unit 7 rule: a fifth outcome is an ordinary
-- Worker edit rather than the non-idempotent table rebuild schema.sql cannot
-- perform on a live database.
CREATE TABLE IF NOT EXISTS packet_generation (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  packet_id     TEXT    NOT NULL UNIQUE,  -- stable public id, 128-bit random
  case_no       TEXT    NOT NULL,
  filename      TEXT    NOT NULL,
  content_hash  TEXT,                     -- SHA-256 of the PDF the owner received
  status        TEXT    NOT NULL,         -- generated | failed
  detail        TEXT,                     -- why, when it failed
  doc_id        TEXT,                     -- the exact rate-sheet document reproduced
  doc_hash      TEXT,                     -- that document's own content hash
  submission_id INTEGER,                  -- the intake / acceptance record
  source_json   TEXT,                     -- payment, refund, day and evidence ids
  sections_json TEXT,                     -- what the packet said it contained
  generated_by  INTEGER REFERENCES users(id),
  generated_name TEXT,                    -- who, as the packet itself printed it
  generated_at  TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_packetgen_case ON packet_generation(case_no, id DESC);

-- ===========================================================================
-- PRIVATE CLIENT INTAKE LINKS (owner brief 2026-11-04)
--
-- The office prepares a private client's intake with the retainer already
-- chosen, sends the client a secure link, and the client completes and signs
-- the form on their own phone. One row per prepared intake.
--
-- THE MONEY IS INTEGER CENTS. The non-refundable portion is the office's own
-- typed figure for this client (owner, 2026-11-04 final revision — never a
-- percentage of the retainer), stored beside it exactly. NULL only on a draft;
-- a link cannot be created without it. A row's terms are
-- fixed once its link exists: changing them means revoking the link and
-- preparing a new one, so a client can never sign figures they were not shown.
--
-- `token` is 256 bits of randomness, NULL on a draft. It is the only thing a
-- client's link carries — it names no client, case or amount — and the public
-- routes accept it only while the row is unrevoked, unexpired and unsubmitted.
--
-- The `accepted_*` / `signed_*` columns are the signature audit record,
-- written ONCE by the conditional UPDATE that claims the submission. The
-- intake itself is an ordinary `submissions` row (case_no), so it appears on
-- the Intakes desk like every other intake.
--
-- No CHECK constraints, the Unit 7 rule: a status is derived in the Worker,
-- never stored, and a new column value is an ordinary Worker edit.
CREATE TABLE IF NOT EXISTS client_intake_link (
  id                 TEXT    PRIMARY KEY,        -- CIL-<128-bit hex>, admin addressing
  token              TEXT    UNIQUE,             -- 256-bit hex; NULL while a draft
  client_name        TEXT    NOT NULL,
  client_phone       TEXT,
  client_email       TEXT,
  retainer_choice    TEXT    NOT NULL,           -- a preset's dollars, or 'custom'
  retainer_cents     INTEGER NOT NULL,
  nonref_cents       INTEGER,                    -- typed by the office; NULL only on a draft
  hourly_cents       INTEGER NOT NULL,
  min_hours          INTEGER NOT NULL,
  terms_version      TEXT    NOT NULL,
  terms_confirmed_by INTEGER REFERENCES users(id),
  terms_confirmed_at TEXT,
  created_by         INTEGER REFERENCES users(id),
  created_at         TEXT    NOT NULL,
  updated_at         TEXT    NOT NULL,
  link_created_at    TEXT,
  expires_at         TEXT,
  shared_at          TEXT,                       -- last time the office shared the link
  shared_via         TEXT,                       -- text | copy | email
  first_viewed_at    TEXT,
  last_viewed_at     TEXT,
  view_count         INTEGER NOT NULL DEFAULT 0,
  submitted_at       TEXT,
  case_no            TEXT,                       -- the submission this link produced
  submit_attempt     TEXT,                       -- the client's attempt key, for a safe retry
  accepted_terms     TEXT,                       -- the exact terms shown, as JSON
  accepted_terms_hash TEXT,                      -- SHA-256 of that JSON
  signed_name        TEXT,
  signed_at          TEXT,
  signature_hash     TEXT,                       -- SHA-256 of the signature image data
  reviewed_at        TEXT,
  reviewed_by        INTEGER REFERENCES users(id),
  revoked_at         TEXT,
  revoked_by         INTEGER REFERENCES users(id)
);
CREATE INDEX IF NOT EXISTS idx_cil_created ON client_intake_link(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_cil_case    ON client_intake_link(case_no);

-- What happened to each prepared intake, append-only: created, link created,
-- shared, emailed, opened, submitted, reviewed, revoked. Nothing in it is the
-- client's content.
CREATE TABLE IF NOT EXISTS client_intake_event (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  link_id    TEXT    NOT NULL,
  action     TEXT    NOT NULL,
  detail     TEXT,
  actor      INTEGER REFERENCES users(id),
  at         TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_cie_link ON client_intake_event(link_id, id);

-- PAYMENT OPTIONS WITH A PREPARED INTAKE (owner brief 2026-11-05). One row per
-- link that the office chose to send with its payment options: which methods.
-- The handles and links are NOT copied here: they are read live from the
-- firm's payment configuration, the one place they are set. Absent row means
-- the intake carries no payment options. Nothing here records a payment.
CREATE TABLE IF NOT EXISTS client_intake_payopt (
  link_id    TEXT    PRIMARY KEY,
  methods    TEXT    NOT NULL,                   -- comma list of payment method ids
  set_by     INTEGER REFERENCES users(id),
  set_at     TEXT    NOT NULL
);

-- A FLAT-FEE INTAKE'S SERVICE AND SCOPE (owner, 2026-12-21). One row per link
-- billed as a flat fee: which service, its name as the client reads it, and
-- what the fee covers. The fee itself is the link's own retainer_cents, with
-- retainer_choice = 'flat'. Absent row means the link is billed by retainer.
CREATE TABLE IF NOT EXISTS client_intake_flat (
  link_id       TEXT    PRIMARY KEY,
  service       TEXT    NOT NULL,                -- background | locate | process | civil | other
  service_label TEXT    NOT NULL,
  scope         TEXT    NOT NULL,                -- '' only on a draft
  set_by        INTEGER REFERENCES users(id),
  set_at        TEXT    NOT NULL
);

-- PUBLIC-FORM SPAM QUARANTINE (owner brief 2026-11-15). A public submission
-- that scores as spam is filed here for the office to review instead of being
-- written to submissions, and no alert goes. Nothing is deleted from it:
-- RELEASE files an intake or inquiry on the desk exactly as the ingest would
-- have (released_as is the number it was filed under) or marks a homepage
-- contact message "not spam" (and emails it, as a website message), and CONFIRM
-- keeps it marked spam until a release reverses it. `request_no` is
-- the number the page minted; no case exists for a quarantined row. Reasons
-- are short codes, never excerpts. No CHECK on form or status (the Unit 7 rule).
CREATE TABLE IF NOT EXISTS spam_quarantine (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  form        TEXT    NOT NULL,                  -- contact | inquiry | intake
  request_no  TEXT,
  name        TEXT,
  phone       TEXT,
  email       TEXT,
  message     TEXT,                              -- a contact message, cleaned
  payload     TEXT,                              -- an ingest body exactly as received
  score       INTEGER NOT NULL,
  reasons     TEXT    NOT NULL,
  received_at TEXT    NOT NULL,
  status      TEXT    NOT NULL DEFAULT 'quarantined',  -- quarantined | released | confirmed
  reviewed_by INTEGER REFERENCES users(id),
  reviewed_at TEXT,
  released_as TEXT
);
CREATE INDEX IF NOT EXISTS idx_spam_status  ON spam_quarantine(status, received_at DESC);
CREATE INDEX IF NOT EXISTS idx_spam_request ON spam_quarantine(request_no);

-- THE SPAM FOLDER'S AUDIT TRAIL (owner, 2026-11-16). One row per decision on a
-- held message, append-only: confirmed, released, or reversed (a Confirmed
-- Spam decision released after all), with the status it moved from and to,
-- who did it and when. `detail` is a short outcome ("filed as API-...",
-- "emailed"), never message content.
CREATE TABLE IF NOT EXISTS spam_event (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  spam_id     INTEGER NOT NULL REFERENCES spam_quarantine(id),
  action      TEXT    NOT NULL,
  from_status TEXT    NOT NULL,
  to_status   TEXT    NOT NULL,
  detail      TEXT,
  actor       INTEGER REFERENCES users(id),
  at          TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_spam_event_row ON spam_event(spam_id, id);
