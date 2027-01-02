# Altocumulus

[![CI](https://github.com/studiome/altocumulus/actions/workflows/ci.yml/badge.svg)](https://github.com/studiome/altocumulus/actions/workflows/ci.yml)
[![Ruby 4.1](https://img.shields.io/badge/Ruby-4.1.0-CC342D?logo=ruby&logoColor=white)](.ruby-version)
[![Rails 8.1](https://img.shields.io/badge/Rails-8.1-D30001?logo=rubyonrails&logoColor=white)](Gemfile)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**English** | [日本語](README.ja.md)

A clinical ledger application for a single hospital department, tracking patients,
diagnoses, surgeries, and hospitalizations. It brings outpatient and ward records
together in one place, with a focus on making **elective slot utilization**, the
**lifecycle of a hospitalization from request to discharge**, and an **audit log of
every change** visible under per-user permissions. The landing page is an
**operations calendar** spanning 50 days by default, showing daily surgery and
admission counts, congestion warnings, holidays, and announcements at a glance.

It is built entirely on the stock Rails 8.1 stack (Propshaft + importmap +
Turbo/Stimulus) — no Node build pipeline and no external database server.

---

## Table of contents

- [Features](#features)
- [Tech stack](#tech-stack)
- [Setup](#setup)
- [Configuration](#configuration)
- [Development commands and testing](#development-commands-and-testing)
- [Domain model](#domain-model)
- [Design notes](#design-notes)
- [Deployment](#deployment)
- [Development rules](#development-rules)
- [License](#license)

---

## Features

| Feature | Screen | Description |
| --- | --- | --- |
| Login | `/login` | Login id (email or username, per `ACCOUNT_IDENTIFIER`) + password authentication. Sessions expire automatically after a period of inactivity. Published announcements are shown on this page, and it is displayed in Japanese for anonymous visitors (a language switcher sits on the page) |
| Operations calendar (home) | `/operations_calendar` | Day-grouped ledger table spanning 50 days by default (start date and day count adjustable). Per day: surgeries by slot with the referral source, admission counts, congestion warnings, special slot usage, and holidays / per-day comments. The date heading and a small "+入約" link open the reservation form pre-filled with that day; a patient name opens its hospitalization in the same form, with a small "Details" link below it to the detail page; four tabs, selected with `?view=`: 手術 (surgeries, default), 検査処置 (Examinations & procedures tab: non-surgery admissions by scheduled procedure/admission date, columns from `ledger_columns.examination_calendar`; chemotherapy and chemoradiotherapy admissions are not listed here), 化学療法 (`view=chemotherapy`: those two purposes, same layout, columns from `ledger_columns.chemotherapy_calendar`, which include the protocol) and 全入院 (active admissions of every purpose by admission date, columns from `ledger_columns.admission_calendar`); the ledger scrolls sideways with the page scrollbar while the day column and every column up to and including the patient stay frozen; emergency rows carry a red stripe and rows outside the regular slot time are hatched (legend above the table, kept in print); administrators edit a day's note/closure/slot override inline (`/day_notes/:date`) and that day's special slot lanes through the day cell's "Edit special slots" link (`/day_special_slots/:date`); filters 自分が関与する症例のみ (`mine=1`) and, with `features.teams`, a team select (`team_id`) are kept across tabs and ranges |
| Patient ledger | `/patients` | Patient master data, with keyword search by name or hospital ID and pagination |
| Patient diagnoses | `/patients/:id/patient_diagnoses` | Per-patient diagnosis history referencing the diagnosis master, holding the diagnosis date and laterality |
| Surgery records | `/surgeries` | Surgery date (may be "undecided"), procedures (up to 5), anesthesia method, duration, elective/emergency type, slot category (regular / joint / backup / off-slot), operator/assistant/operation order, location / device / partner and performing department. Linked to patient diagnoses and, optionally, to the hospitalization it belongs to. Searchable by operator |
| Hospitalization records | `/hospitalizations` | Lifecycle from reservation (scheduled admission and surgery dates) through actual admission and discharge, admission purpose (surgery / examination / chemotherapy / chemoradiotherapy / other, the last requiring a reason), emergency admission, transfer status, reservation doctor, referral source, ADL / infections, chemotherapy protocol (chemotherapy / chemoradiotherapy only, chosen in a picker modal from the Chemotherapy Protocols master, where a new one can be registered in place), clinical comment (also editable from the surgery form), administrator confirmation, soft delete/restore, and rebooking (copy). The list's "New Hospitalization" button opens the reservation form |
| Reservation form (入約) | `/reservations/new`, `/reservations/:hospitalization_id/edit` | One screen that creates or edits a hospitalization and, for the purpose surgery, its surgery together (see [Reservation form](#reservation-form)). The calendar's booking flow and the hospitalization list's "New Hospitalization" button go through it; the separate hospitalization and surgery forms remain for administration and detail edits |
| Surgery slot schedule | `/surgery_schedule` | Weekly calendar showing the surgeries and used time per slot, warning about slot overruns, unassigned surgeries, and holidays. The same week can be printed as a landscape A4 PDF (`/surgery_schedule/pdf?start_date=YYYY-MM-DD`, any start date) in black and white, with operator/assistant, referral source, and a heading per day (date, closed-day name / note, slot count when overridden, slot usage in minutes, case count, special slot usage); emergency rows are shaded and rows outside the regular slot time lightly shaded (legend under the title) |
| Data download | `/exports` | CSV exports defined in the site config, with a date range (and team) per export. Open to every signed-in user (see [CSV export](#csv-export)) |
| Dashboard | `/dashboard` | Statistics filterable by year (patient counts, inpatients, monthly counts, average length of stay, procedure ranking) |
| Cross-entity search | `/search` | Search patients, hospitalizations, and surgeries with a single keyword; results are split into 入院 / 手術 / 患者 tabs (`?tab=`, each with its match count; without one, the first tab with matches opens) and listed as tables of up to 20 rows with a link to the full list |
| Audit log | `/audit_events` | Records and displays create/update/delete of patients, surgeries, hospitalizations, and case databases with the operator, IP address, and before/after values. Every row matching the current filters can be exported as CSV |
| Master data | `/diagnoses` `/surgery_procedures` `/elective_slot_rules` `/holidays` `/departments` `/surgery_locations` `/surgical_devices` `/chemotherapy_protocols` `/teams` | Diagnosis names, procedures, per-weekday slot rules (fractional slot counts supported), holidays / per-day comments and slot overrides, departments, surgery locations and surgical devices (the latter two with weekly special slot lane counts), chemotherapy protocols, and teams with their terms and members (`/teams` only with `features.teams`) |
| Case databases | `/case_databases` | Named patient registries with custom fields (text / number / select) defined by a data manager. Every user except a read-only `viewer` can add patients and enter values, and any signed-in user can export the registry as CSV; only a data manager can create, edit, or delete a database, its fields, or a patient entry |
| Live updates | calendar (all four tabs), reservation form, `/patients/:id`, `/hospitalizations/:id`, `/surgeries/:id`, and the `/patients`, `/surgeries`, `/hospitalizations` and `/hospitalizations/deleted` lists | Open screens follow other users' changes without a reload: a calendar day is replaced when its data changes and the rows another user changed or added are highlighted, the reservation form's slot summary / admission count / side calendar reload, and the detail pages and the four lists refresh (see [Live updates](#live-updates)) |
| Concurrent edit warning | the edit forms of reservations, hospitalizations, surgeries and patients | A save made on top of another user's newer change is refused with a warning naming who changed the record and when, offering "Load the latest" or "Save anyway"; while the form is open a notice appears as soon as another user updates the record (see [Concurrent edit warning](#concurrent-edit-warning)) |
| Account settings | `/account` | Change your own name, login id, and password, and switch the display language |
| User management (admin only) | `/admin/users` | Create, edit, and deactivate users and reset passwords. The last active admin can be neither deactivated nor demoted |
| Bulk user registration (admin only) | `/admin/user_import/new` | Register users from a CSV of login ids and passwords. Existing login ids are skipped, and every line is reported back as registered / skipped / failed |
| Announcement management (admin only) | `/admin/announcements` | Create announcements shown on the sign-in page and toggle their visibility |
| Admin notes (admin only) | `/admin/admin_notes` | Free-text handover notes shared between administrators |
| Application settings (admin only) | `/admin/settings` | Change the application title shown in the navigation bar, the browser tab, and the installable app, and pick the theme color (one of a few preset palettes, light and dark, applied to every user) |

**Master data is edited by administrators only.** Diagnoses, surgery procedures, holidays (closed
days / day notes / slot overrides), elective slot rules, departments, surgery locations, surgical
devices, teams and team terms can be viewed by every signed-in user, but creating, editing and deleting
them (and the "new" buttons) require the `admin` role; others are redirected with a "not authorized"
notice. The one exception is data entry: any signed-in user may register a *new* diagnosis, surgery
procedure or chemotherapy protocol from inside a picker modal (a turbo-frame request) while booking a hospitalization or surgery.

**Reservation form.** The calendar books through one form object (`Reservation`) that saves a
hospitalization and, for the purpose "surgery", its surgery in a single transaction, with live
previews of the patient, admission counts, slot usage and team members next to the form. Details are
under [Reservation form](#reservation-form) in the design notes.

**Authentication, user management, role separation (viewer / user / data manager / admin), access logging, and
idle timeout are implemented.** Every application screen requires a logged-in user; the
exceptions are `/login`, the language switcher (`PATCH /locale`), and the `/up` health check.

## Tech stack

| Area | Technology |
| --- | --- |
| Language / framework | Ruby 4.1.0 / Rails 8.1 |
| Database | SQLite (four schemas: the app itself, Solid Queue, Solid Cache, Solid Cable) |
| Background processing | Solid Queue / Solid Cache / Solid Cable |
| Assets | Propshaft + importmap-rails (**no Node, no JS bundler**) |
| CSS | Tailwind CSS + daisyUI (`tailwindcss-rails`) |
| Front end | Hotwire (Turbo Drive / Turbo Streams / Stimulus) |
| Testing | Minitest + fixtures; system tests with Capybara + Selenium |
| PDF output | Prawn + prawn-table (weekly surgery schedule; bundled IPAex Gothic font in `vendor/fonts`) |
| Static analysis | RuboCop (`rubocop-rails-omakase`), Brakeman, bundler-audit, importmap audit |
| Deployment | Kamal + Thruster (Dockerfile included) |

## Setup

Prerequisites: Ruby 4.1.0 (see `.ruby-version`) and Bundler.

```bash
git clone https://github.com/studiome/altocumulus.git
cd altocumulus
bin/setup
```

`bin/setup` installs gems, creates/migrates/seeds the database, clears logs, and then
starts the development server. To prepare everything without starting the server:

```bash
bin/setup --skip-server
```

After that, use `bin/dev` (via `Procfile.dev` it runs the Rails server and the Tailwind
watcher together).

```bash
bin/dev
```

The app is available at http://localhost:3000. The root path is the operations calendar
(`OperationsCalendarController#index`); unauthenticated visitors are redirected to the
login screen.

In development, `bin/setup` also runs the seeds, so you can log in with the following
demo account (see `db/seeds.rb`), which holds both the `admin` and `data_manager` roles. The sign-in
screen is shown in Japanese for visitors who have not signed in; switch the language on the sign-in
page itself, or after logging in from the Account page (`/account`).

| Login ID | Password |
| --- | --- |
| `admin@example.com` | `password` |

The seeds contain only this account and the masters. To fill a development database with fictional
patients, hospitalizations and surgeries for UI review, run `bin/rails dev:demo_data` (see
[Development commands and testing](#development-commands-and-testing) and
[Development demo data](#development-demo-data)).

For production, the first administrator and the other runtime settings are configured through
environment variables and a site configuration file; see [Configuration](#configuration).

## Configuration

### Environment variables

Runtime behavior is tuned with environment variables (`config/application.rb`, `db/seeds.rb`).

| Environment variable | Description | Default |
| --- | --- | --- |
| `ACCOUNT_IDENTIFIER` | Whether an account logs in with an `email` address or a `username`. **Decide this when first setting up the server and do not change it afterward** -- switching modes later makes existing login ids fail the new format validation. | `email` |
| `SESSION_IDLE_TIMEOUT_MINUTES` | Session idle timeout, in minutes | `10` |
| `ADMISSION_WARNING_THRESHOLD` | Default admissions per day above which the calendars flag congestion; used for a weekday without an admission guideline (Masters > Admission Guidelines) and a date without its own value | `5` |
| `APP_TITLE` | Application title used before an administrator sets one on `/admin/settings`. Useful for branding a fresh deploy without signing in first | `Altocumulus` |
| `SITE_CONFIG_PATH` | Path of the site configuration YAML (see [Site configuration](#site-configuration)). In production, mount the file with a Kamal volume | `config/site.yml` |
| `FORCE_SSL` | Set to `1` (or `true`) when the app is served over HTTPS behind a TLS-terminating proxy: assumes SSL, redirects http to https, sends HSTS and marks cookies secure (the `/up` health check is exempt). Leave unset for plain-HTTP intranet use | *(unset: off)* |
| `BOOTSTRAP_ADMIN_LOGIN_ID` | Login id (email or username, depending on `ACCOUNT_IDENTIFIER`) of the first administrator | *(unset)* |
| `BOOTSTRAP_ADMIN_PASSWORD` | Password of the first administrator | *(unset)* |

Setting **both** `BOOTSTRAP_ADMIN_LOGIN_ID` and `BOOTSTRAP_ADMIN_PASSWORD` on first boot creates a
bootstrap administrator account (named `Administrator`) when `db:seed` runs. If a user with the same
login id already exists, nothing happens. `BOOTSTRAP_ADMIN_EMAIL` is kept as an older name for
`BOOTSTRAP_ADMIN_LOGIN_ID`: it is still read as a fallback when that is unset. With Kamal these
variables must be listed under `env:` in `config/deploy.yml` -- see
[Before the first deploy](#before-the-first-deploy).

### Site configuration

Per-hospital customizations are not hardcoded; they live in a YAML file loaded once at boot by
`SiteConfig` (`app/models/site_config.rb`). The file is the one at `SITE_CONFIG_PATH` if that
environment variable is set (in production, mount it with a Kamal volume -- see the commented
example in `config/deploy.yml`), otherwise the committed `config/site.yml`, a neutral default that
keeps the stock behavior. `config/site.example.yml` shows every key filled in. A malformed file, an
unknown key or an unknown field name stops the boot with a `SiteConfig::Error`. (Field names are not
checked while migrations are pending, so `db:prepare` can boot and migrate first; the server's boot
afterwards checks them.)

Keys:

- `features.teams` (default `false`): turns the care-team feature on (see [Teams](#teams-担当チーム)). While
  `false`, the Teams screens, the team selects and the team displays are hidden and `team_id` may not
  be listed under `required_fields` (the boot fails if it is).
- `required_fields.hospitalization` / `required_fields.surgery`: attribute names that must be filled
  in before saving. The red asterisk on the form follows the same list (`Model.required_attribute?`).
- `required_fields.hospitalization_by_purpose`: the same, but only for hospitalizations of one purpose
  (`surgery`, `examination`, `chemotherapy`, `chemoradiotherapy`, `other`), e.g.
  `examination: [scheduled_procedure_date, procedure_name]` or `chemotherapy: [chemotherapy_protocol_id]` (the protocol is optional unless listed). The asterisk follows the purpose chosen
  in the form (`Hospitalization.required_attribute?(attr, record)` or `(attr, purpose: ...)`).
  The reservation doctor is the user reference `reservation_doctor_id` (not the old `reservation_doctor` string).
- `patient.hospital_id_format` / `patient.hospital_id_format_hint`: a regular expression the patient's
  hospital ID must match when it is set or changed, and a human-readable description for the error
  message. Omit for no restriction.
- `masters.departments` / `masters.surgery_locations` / `masters.surgical_devices`: lists of names
  (for example a hospital's departments, its rooms such as a hybrid room or cath lab, and its
  support devices) to make sure exist in the master tables. Nothing hospital-specific is hardcoded
  in the app; the vocabulary lives in those admin-editable masters (Masters menu), and this key only
  seeds them. Run `bin/rails site:seed_masters` after a deploy (it is also part of `db:seed`): it
  only creates missing names, in the listed order after the existing rows, and never renames,
  reorders or deletes anything. A deactivated master is no longer offered for new selections but
  still shows on the surgeries that use it; a master in use cannot be deleted. A `surgery_locations`
  entry may also be a mapping, `{name: ..., asks_performing_department: true}`, which flags a place whose
  cases may be performed by another department (the reservation form then asks for the performing department; set only on newly created
  rows, and editable on the Surgery Locations master screen). Special slot lane counts are not part of
  this file; they are edited on the master screens.
- `masters.chemotherapy_protocols`: protocol names (regimens) for chemotherapy / chemoradiotherapy admissions, seeded the same additive way (no protocol name is hardcoded in the app).
- `masters.teams`: team names (or `{name: ..., color: blue}`, color one of blue/red/green/orange/purple/
  teal/gray), seeded the same additive way as the other masters. Terms and members are entered in
  the app, not in this file.
- `ledger_columns.operations_calendar` / `weekly_pdf` / `examination_calendar` / `chemotherapy_calendar` / `admission_calendar`: the columns each ledger
  table shows, in order (the calendar's and PDF's day cell is always first and not listed). Columns come
  from the ledger column registry (`LedgerColumn`, `app/models/ledger_column.rb` and
  `app/models/ledger_columns/`): surgery ledgers use `time_slot`, `admission_dates`, `patient`, `age_sex`,
  `diagnosis_procedure`, `operator_assistant`, `duration_anesthesia`, `team` (needs `features.teams`),
  `category`, `reservation`, `referral_adl`, `status`, `clinical_comment` (the linked hospitalization's);
  the examination, chemotherapy and admission ledgers use `admission_dates`, `patient`, `age_sex`,
  `diagnosis_procedure_name` (its lower line also shows the chemotherapy protocol name), `purpose`, `team`, `category`, `reservation`, `referral_adl`, `status`,
  `clinical_comment` and `protocol` (the protocol name alone; in the chemotherapy ledger's default only, and `diagnosis_procedure_name` then leaves the protocol out of its cell). Omit a ledger for its built-in default. Unknown or duplicate columns, an empty
  list, or `team` without `features.teams` stop the boot. See `config/site.yml` for the column meanings.
- `weekly_pdf`: `font_size` (6-10, default 8) and `title` (replaces the translated PDF title; keep
  site-specific wording here, not in code). Columns have a preferred and a minimum width in the registry:
  spare page width is shared out by each column's `flex` weight (category 3, team 2, diagnosis/procedure 2,
  referral/ADL 1.5, patient, reservation and status 1; others 0), not by width, so the columns that wrap
  most grow most; a too wide set shrinks towards the minimums, and only then does the font step down (8 -> 7.5 -> 7 -> 6.5)
  before a final proportional squeeze (`LedgerColumnFitting`).
- `exports`: named CSV exports for the clerk's admission list / registry (NCD) lists. Each entry is
  `<name>: {subject: surgery|hospitalization, fields: [...], label: optional}`; fields come from the export
  field registry (`ExportField`, `app/models/export_field.rb` and `app/models/export_fields/`), which yields
  one plain value per column (unlike the stacked ledger cells). Omit the key for the built-in `surgery_list`
  and `admission_list` (every field of the subject, including `protocol`, the chemotherapy protocol's name); `exports: {}` switches exports off. Unknown
  subjects/fields, duplicates, an empty list, a bad name or `team`/`team_members` without `features.teams`
  stop the boot. See `config/site.yml` for every field and `config/site.example.yml` for an `ncd_list`.
- `reservation_defaults`: what a *new* reservation form starts with (never applied on edit, on a re-rendered
  create, or over a value the link already carries). `admission_days_before_surgery` (integer 0-30, default 1)
  sets the admission date that many days before the surgery date when the form is opened with one;
  `surgery.surgery_location` (a surgery location master name, left blank when missing or inactive),
  `surgery.anesthesia_method`, `hospitalization.adl` and `hospitalization.infection` prefill those fields.

In tests, `with_site_config(hash) { ... }` swaps the config temporarily.

## Development commands and testing

```bash
bin/dev                                        # dev server + Tailwind watcher
bin/rails test                                 # all tests except system tests
bin/rails test test/models/patient_test.rb     # a single file
bin/rails test test/models/patient_test.rb:12  # a single test at a line
bin/rails test:system                          # system tests (requires Selenium)
bin/rails db:prepare                           # create / migrate / seed the database
bin/rubocop                                    # lint
bin/brakeman                                   # static security analysis
bin/bundler-audit                              # audit gems for known vulnerabilities
bin/ci                                         # the same checks CI runs (config/ci.rb)
```

`bin/ci` runs setup → RuboCop → the gem/importmap/Brakeman audits → tests → a re-run of
the seeds. GitHub Actions (`.github/workflows/ci.yml`) runs an equivalent job on pushes
to `main` and on pull requests.

Rake tasks (`lib/tasks/`):

| Task | Purpose |
| --- | --- |
| `bin/rails site:seed_masters` | Creates the departments, surgery locations, surgical devices, chemotherapy protocols and teams listed under `masters` in the site config. Additive and idempotent: it never renames, reorders or deletes existing rows. Also run from `db/seeds.rb` |
| `bin/rails dev:demo_data` | Development only. Fills the database with fictional, idempotently created demo data for UI review. `REFRESH=1` also rewrites the clinical content of the demo cases in place (see [Development demo data](#development-demo-data)) |
| `bin/rails surgeries:move_special_off_slot_to_regular` | Moves elective off-slot surgeries that use a special slot resource (hybrid room, cath lab, robot...) to the regular slots, slot unassigned. A dry run that only lists the candidates by default; `APPLY=1` performs the move (`DRY_RUN=1` always wins). Idempotent |

### Testing

Development follows Red/Green TDD. Tests are Minitest + fixtures.

In development the cable adapter is `async` (one server process, so broadcasts reach browsers
only from the process that serves them); in tests it is the `test` adapter, which also delivers
in-process, so a system test that changes a record in the test body reaches the headless browser.

```bash
bin/rails test          # model, controller, and integration tests (no system tests)
bin/rails test:system   # Capybara + Selenium
```

`test/` is split into `models` / `controllers` / `integration` / `system` / `helpers` / `views`
(plus `scripts` for the backup script, see [Database backup](#database-backup)).
The fixtures (`test/fixtures/`) deliberately encode cases such as "a day where two surgeries fit in
one slot", "a day where one slot overruns", and "a surgery with no slot assigned", so check the
comments before changing them.

In system tests, do not wait on the success toast after a save (`assert_text "... successfully ..."`): it
dismisses itself after 3 seconds and can be gone before a loaded CI run looks. Wait on the page the save
lands on instead (`assert_current_path`, or the saved values on the page).

## Domain model

```mermaid
erDiagram
    Patient          ||--o{ PatientDiagnosis        : "diagnosis history"
    Patient          ||--o{ Surgery                 : "surgeries"
    Patient          ||--o{ Hospitalization         : "hospitalizations"
    Hospitalization  |o--o{ Surgery                 : "optional link"
    Diagnosis        ||--o{ PatientDiagnosis        : "reference"
    Diagnosis        ||--o{ HospitalizationDiagnosis: "reference"
    Hospitalization  ||--o{ HospitalizationDiagnosis: ""
    Surgery          ||--o{ SurgeryDiagnosisLink    : ""
    PatientDiagnosis ||--o{ SurgeryDiagnosisLink    : ""
    Surgery          ||--o{ SurgeryProcedureSelection : ""
    SurgeryProcedure ||--o{ SurgeryProcedureSelection : "reference"
    Department       |o--o{ Surgery                 : "partner / performing"
    Department       |o--o{ Hospitalization         : "source department"
    ChemotherapyProtocol |o--o{ Hospitalization     : "protocol"
    SurgeryLocation  |o--o{ Surgery                 : "where"
    SurgicalDevice   |o--o{ Surgery                 : "device"
    SurgeryLocation  ||--o{ SpecialSlotRule         : "weekly lanes"
    SurgicalDevice   ||--o{ SpecialSlotRule         : "weekly lanes"
    SurgeryLocation  ||--o{ SpecialSlotDayOverride  : "per-date lanes"
    SurgicalDevice   ||--o{ SpecialSlotDayOverride  : "per-date lanes"
    Team             |o--o{ Hospitalization         : "optional"
    Team             |o--o{ Surgery                 : "optional"
    Team             ||--o{ TeamTerm                : "date ranges"
    TeamTerm         ||--o{ TeamTermMember          : "members"
    User             |o--o{ TeamTermMember          : "optional"
    User             |o--o{ Hospitalization         : "reservation_doctor / created_by"
    User             ||--o{ AuditEvent              : "operator"
    User             ||--o{ UserRole                : "roles"
    CaseDatabase     ||--o{ CaseDatabaseField       : "custom fields"
    CaseDatabase     ||--o{ CaseDatabaseEntry       : "per-patient values"
    Patient          ||--o{ CaseDatabaseEntry       : ""

    Patient {
        string hospital_id UK
        string name
        date   date_of_birth
    }
    PatientDiagnosis {
        date   diagnosed_on
        string laterality "none/left/right/bilateral"
    }
    Surgery {
        date   surgery_date "null when undecided"
        time   start_time
        float  duration_hours
        string anesthesia_method
        string scheduling_type "elective/emergency"
        string slot_category "regular/simultaneous/backup/off_slot"
        string backup_intervention "involved/not_involved (backup only)"
        int    slot_number "slot it occupies / null when unassigned"
        int    operation_order "order within the day"
        string operator_name
        string assistant_name
        boolean team_undecided
    }
    Hospitalization {
        date   scheduled_admission_date "planned date (reservation stage)"
        date   scheduled_surgery_date "planned surgery date"
        date   scheduled_procedure_date "non-surgery admissions"
        string procedure_name "non-surgery admissions"
        date   admission_date "actual date"
        date   discharge_date
        string reservation_status "requested/waiting/date_fixed/.../discharged"
        string purpose "surgery/examination/chemotherapy/chemoradiotherapy/other"
        boolean emergency_admission
        string transfer_status "none/transferred_in/operated_without_transfer"
        string referred_from "referral source"
        string admin_status "unconfirmed/confirmed"
        string outcome
        string discharge_destination
        int    planned_days
        datetime deleted_at "soft delete"
        string patient_name_snapshot "patient snapshot at reservation time"
        string infection "free text next to ADL"
        int    chemotherapy_protocol_id "chemotherapy / chemoradiotherapy only"
        text   clinical_comment "shown in the calendar ledgers"
        boolean team_undecided
    }
    SurgeryProcedureSelection {
        string laterality
    }
    SpecialSlotRule {
        int day_of_week "0..6"
        int slot_count "lanes"
    }
    SpecialSlotDayOverride {
        date date
        int  slot_count "0 = closed that day"
    }
    TeamTermMember {
        string role "main/sub/member"
    }
    User {
        string login_id UK
        string locale "en/ja (default ja)"
        boolean active
    }
    AuditEvent {
        string auditable_type "Patient/Surgery/Hospitalization/CaseDatabase"
        string action "create/update/destroy"
        string ip_address
        json   change_data
    }
```

The diagram omits most columns and the polymorphic details (`SpecialSlotRule` and
`SpecialSlotDayOverride` point at a `SurgeryLocation` or a `SurgicalDevice` through
`resource_type` / `resource_id`); `db/schema.rb` is the authority.

In addition to the above there are `ElectiveSlotRule` (per-weekday slot count and minutes
per slot; the count may be fractional), `Holiday` (holidays and per-day comments, optionally a
day-level slot override), `Announcement`, `AdminNote`, `AppSetting`, and `AccessLog`
(login/logout/timeout/failed authentication/export).
`UserRole` holds one row per role a user has (`viewer` / `user` / `data_manager` / `admin`), so a user can hold
several at once (except `viewer`, which cannot be combined with another role). `Department`, `SurgeryLocation`, `SurgicalDevice`, `ChemotherapyProtocol` and `Team` are admin-editable
master tables sharing the `MasterRecord` concern (unique name, `position` ordering, `active` flag).
`CaseDatabase` / `CaseDatabaseField` / `CaseDatabaseEntry` back the case databases;
an entry stores its values as a JSON hash keyed by field id.

Key constraints:

- `Diagnosis` / `SurgeryProcedure` and the other masters (`Department`, `SurgeryLocation`,
  `SurgicalDevice`, `ChemotherapyProtocol`, `Team`) use `restrict_with_error`: master records in use cannot be deleted. An
  inactive master stays selectable on the records that already use it.
- A `Surgery` holds **1–5 procedures** with no duplicates. Linked patient diagnoses must belong
  to that surgery's patient. `surgery_date` may be "undecided", in which case it is stored as `null`.
- A `Hospitalization` requires **at least one diagnosis**, with no duplicates. At the reservation
  stage it can be saved with only `scheduled_admission_date` (`admission_date` is not required),
  but at least one of the two must be present. Overlapping stays for the same patient are rejected
  based on whichever date is effective (actual, otherwise scheduled).
- Deleting a `Hospitalization` is a soft delete (`deleted_at`) and can be undone. An update by a
  regular user forcibly resets `admin_status` to `unconfirmed`; only an administrator can set it
  to `confirmed`.
- A `Surgery` optionally belongs to the `Hospitalization` it is part of (`hospitalization_id`, which
  must be the same patient's); the reservation form and the hospitalization create flow set it, and
  `SurgeryHospitalizationBackfill` linked the surgeries that existed before the column. The referral
  source shown beside a surgery comes from that link (`SurgeryReferralLookup`), falling back, for an
  unlinked surgery, to the date rule: the patient's hospitalization whose stay covers the surgery date
  (`HospitalizationCoverage`). A hospitalization also carries its own `scheduled_surgery_date` (never
  earlier than `scheduled_admission_date`).
- A `Hospitalization` whose `purpose` is `other` requires a free-text `reason`. Admissions that are not
  for surgery may carry `scheduled_procedure_date` / `procedure_name`.
- `Hospitalization#transfer_status` is `none`, `transferred_in` or `operated_without_transfer`; unless
  it is `none` a `source_department` is required, otherwise it is cleared. `reservation_doctor` is a
  `User` (the old free-text value survives as `reservation_doctor_legacy_name` and is shown only while
  no user is chosen). `created_by` is set from `Current.user` on create only, never from params.
- `Surgery#slot_category` is `regular`, `simultaneous`, `backup` or `off_slot`. Only regular surgeries
  consume elective slots and can be "unassigned"; the other categories are shown outside the slot limits.
  `off_slot` means "uses no regular slot" (a ward procedure room, say). A backup surgery requires
  `backup_intervention` (`involved` / `not_involved`), cleared for other categories. The partner
  `department` is kept only for simultaneous / backup surgeries, and an optional
  `performing_department` records who performs it (cleared unless the location asks for it).
- A hybrid room / cath lab (`SurgeryLocation`) or surgical robot (`SurgicalDevice`) case is a regular
  case that additionally uses lanes of that resource (a lane is one regular slot's length of time, shared by
  cases while they fit), counted per day against weekly lane counts
  (`SpecialSlotRule`) that a date-specific `SpecialSlotDayOverride` can replace; see
  [Elective slot utilization](#elective-slot-utilization).
- `Holiday` rows with `holiday: false` may carry `slot_count` / `slot_duration_minutes`, which replace the
  weekday `ElectiveSlotRule` for that date (a closed day must not carry them; the duration is required
  when the weekday has no rule).
- `Surgery#slot_number` / `#operation_order` are integers of 1 or more (`null` when unassigned).
  Exceeding the slot count or a slot's time budget does not block saving; it surfaces as a warning
  on the schedule board and the operations calendar.
- A `User` must hold at least one known role, and cannot deactivate or demote the last active
  administrator (`cannot_deactivate_or_demote_last_admin`).
- A `CaseDatabase` name is unique; a patient appears at most once per database; `number` field values
  must be numeric and `select` values must be one of the field's options.

## Design notes

### Elective slot utilization

**One slot = one operating room's time block for that day.** A slot holds several surgeries
(2–3 are expected), and the slot is flagged as an overrun when the **sum of the durations** of
the surgeries in it exceeds the slot duration (`slot_duration_minutes`). The check is per slot,
not per surgery.

Which slot a surgery occupies is stated explicitly via `Surgery#slot_number` — there is no
automatic assignment. An elective surgery with no slot number, or one pointing past that day's
slot count, does not enter a slot and is listed under "Not assigned to a slot" at the bottom of
the board.

A holiday disables that day's elective slots. **Emergency surgeries are outside the slot rules**
and affect neither utilization nor warnings. If an emergency surgery is given a slot number, the
save is not rejected: `before_validation` silently clears it, because an emergency surgery must
always be saveable.

Main objects:

| Element | Role |
| --- | --- |
| `ElectiveSlotUsage` | Slot usage for one day (a PORO). Provides `slots` / `unscheduled_surgeries` / `warnings` / `special_slots` |
| `ElectiveSlotUsage::Slot` | A single slot. `surgeries` / `used_minutes` / `remaining_minutes` / `overrun?` / `overrun_minutes` |
| `ElectiveSlotRule` | Per-weekday slot count (`slot_count`) and minutes per slot (`slot_duration_minutes`) |

`ElectiveSlotUsage.for_dates` builds a whole week's — or the whole operations calendar's — worth
of usage with a fixed number of queries regardless of the day count, avoiding N+1.

`slot_count` **allows fractions** (e.g. `2.5`). The integer part is the number of full-length
slots, and the fraction means **only the last slot of the day is shorter**
(see `ElectiveSlotRule#slot_durations` / `#total_slots`). When counting slots, always use
`total_slots` (`slot_count.ceil`) rather than `slot_count` itself: a range such as
`(1..slot_count)` silently drops the last short slot, because Ruby truncates a fractional endpoint.

A `Holiday` that is not a closed day may carry its own `slot_count` / `slot_duration_minutes`, which
replace the weekday rule for that date (`Holiday#effective_rule_for` returns an unsaved
`ElectiveSlotRule`, so `ElectiveSlotUsage` needs no special case). `ElectiveSlotUsage#slot_override?`
drives the "Slots: N (changed)" marker on the calendar day cell and the weekly PDF day heading.

**Special slots (特殊枠).** A hybrid room / cath lab (`SurgeryLocation`) or surgical robot
(`SurgicalDevice`) case is a *regular* case (slot number and time as usual) that also uses that
resource's lanes (列); `off_slot` stays "uses no regular slot". A lane is a block of time as long as one of
the day's regular slots (the slot rule's duration, or the day override's), so several cases share one lane
while their durations fit; a case is never split across lanes (first-fit, longest first), and a day without
a slot length counts one lane per case. The masters carry weekly lane counts
(`SpecialSlotRule`, Monday to Sunday, whole numbers, blank or 0 = none; a resource with no positive count
is not special and is only recorded). Per day, `ElectiveSlotUsage#special_slots` gives per resource the
lanes its elective cases need (`used`, with `used_minutes`; emergencies never take a lane) against
`capacity` (and `capacity_minutes`): the weekday's lanes, replaced by
that date's `SpecialSlotDayOverride` when there is one, and 0 on a closed holiday whatever an override
says. A resource over capacity adds a warning. The calendar day cell, the schedule board and the weekly PDF
heading print the summary (for example "Cath Lab 1/2 lanes (300/960 min)").

A specific date can differ from the weekly pattern. An override (blank row = weekly count, a number =
that day's lanes, 0 = no lane that day) also works for a resource with no weekly count, which is then
special on that date only. Administrators edit them from the calendar's surgery tab: the day cell's hover
link "Edit special slots" opens `DaySpecialSlotsController` (`/day_special_slots/:date`, admin only) in a
turbo frame above the day with one number input per active location / device, saves all-or-nothing with
errors inline, and re-renders the day. The calendar marks an overridden resource with "(changed)"; the
board and the PDF show the effective count (the PDF without the marker). Like holidays and day notes,
overrides are not audited. The overrides are loaded for all dates at once, so there is no N+1.

Older data entered as `off_slot` is converted by `bin/rails surgeries:move_special_off_slot_to_regular`
(`SpecialOffSlotMove`; see [Development commands and testing](#development-commands-and-testing)).

### Authentication, authorization, and sessions

Login uses `has_secure_password` (bcrypt), with four roles held through the `user_roles` join table:
`viewer`, `user`, `data_manager` and `admin`. A user may hold several (e.g. `admin` and `data_manager`),
except that `viewer` (read only) cannot be combined with another role. A viewer can look at the same screens
as an ordinary user and download CSVs, but never writes: `ApplicationController#forbid_viewer_writes` refuses
every request other than GET / HEAD and every `new` / `edit` screen (signing in and out, switching the display
language and the user's own account page are exempt), and the views hide the write buttons (`can_write?`).
`ApplicationController` enforces `require_login` before every action (only pre-login screens such
as `/login` opt out via `skip_before_action`), and `require_admin` gates the admin-only screens
(user management, bulk registration, announcement management, admin notes, application settings,
and hospitalization confirm/restore/rebook). `require_data_manager` additionally gates creating,
editing, and deleting case databases and their fields, and removing a patient entry.

The live update socket (`/cable`, see [Live updates](#live-updates)) accepts only a signed-in session
that is not idle and whose password fingerprint matches (the same rule as for ordinary requests); signing
out or an idle expiry disconnects that user's sockets. Requests the browser makes by itself for live
updates carry `X-Live-Update: 1` and do not count as activity, so an unattended screen still times out
and its next automatic refresh lands on the sign-in page. The Content Security Policy allows
`connect-src` to the app's own origin and its `ws://` / `wss://` equivalent for this socket.

On the sign-in screen, Tab or Enter in the login id field moves to the password field (done by script so it
also works in Safari on Mac and iPad; Enter submits once the password is filled, and keys are ignored while
an IME is composing).

The session stores the time of last access; going longer than `config.x.session_idle_timeout`
(10 minutes by default, configurable via `SESSION_IDLE_TIMEOUT_MINUTES`) without activity expires
the session and records a `timeout` event in `AccessLog`. Successful and failed logins and logouts
are recorded the same way (with IP address, User-Agent, and requested URL). A failed login does not
distinguish between an unknown login id and a wrong password, and `authenticate_by` performs a dummy
BCrypt comparison so the two cannot be told apart by response time either.

`User` also validates that **the last active administrator cannot be deactivated or demoted**,
preventing the system from ending up with no administrator.

### Live updates

Open screens update when another user changes data. The design is signal-only: the server never
broadcasts rendered HTML or patient data, because what a screen shows depends on the viewer
(administrator-only parts, the `mine` / team filters). After a record is committed it broadcasts a tiny
signal over one global stream (`LiveUpdate`): the affected dates (ISO) and the `Model:id` keys of the
changed records, never names or any other patient data. Each browser then re-fetches what it shows with
its own session: a calendar day is fetched from `/calendar_days/:date` and swapped in (without
morphing, so the frozen columns keep their measured offsets), the reservation form reloads its live
frames for the dates named, and the detail pages and lists refresh the current URL with a Turbo morph
(filters, sort and page stay as the URL has them). Rows another user changed or added flash and keep an "Updated" badge until clicked (changed cells are tinted stronger, removed rows leave a short notice, and a change outside the viewport raises a notice with a button that scrolls to it; your own saves are not highlighted). A day with an open note / special slot editor, a
focused form field, or an open dialog is not replaced; the refresh waits and retries, and values typed
into a list's filter but not submitted are kept. Bursts of signals cause one refresh, and a list
refreshes at most about every 2 seconds. A tab that was hidden for 30 seconds or more refreshes
everything when it becomes visible again.

Deliberately not live: the search page, the dashboard, the master screens, the audit log, and a change
to a master's name (for example renaming a `Diagnosis`), which shows up on the next load. A failed
broadcast is only logged; it never breaks a save. The signal needs a WebSocket (see
[Deployment](#deployment)); without one the app works as before, just without automatic refresh.

### Concurrent edit warning

When two people edit the same record, the second save does not silently overwrite the first. The
"version" of a record is the highest audit event id of the record (and of its join rows such as
diagnoses and procedure selections), so no column or migration is involved; a save that changes
nothing writes no audit event and does not count. Each edit form (reservation, hospitalization,
surgery, patient) carries the version it was rendered with. If the record has changed since, the save
is refused, the form is shown again with what the user typed and a warning that names who changed the
record and when, with "Load the latest" (reloads the edit page, discarding the input) and "Save
anyway" (saves over the other change). Because the fresh version is put on the re-rendered form, a
further change in between warns again. While a form is open, a notice with the same "Load the latest"
link appears when another user updates the record (the reservation form watches its hospitalization
and surgery, not the patient); it never touches the input or reloads by itself.

This is a warning that can be overridden, not a lock. Known gap: the surgery form's version covers the
surgery only, not the hospitalization whose clinical comment that form can also edit.

### Hospitalization reservation lifecycle

`Hospitalization` models the "reserved → fixed → admitted → discharged" timeline by keeping actual
and planned dates apart.

- On creation it can be saved with only `scheduled_admission_date`; `admission_date` may still be
  undecided. Only when both are blank is the save rejected.
- `reservation_status` (requested/waiting/date_fixed/surgery_date_fixed/admitted/
  admitted_other_dept/on_hold/discharged) tracks the reservation's progress, and `purpose`
  (surgery/examination/chemotherapy/chemoradiotherapy/other) the reason for admission. `referred_from` records where
  the patient was referred from, and `scheduled_surgery_date` the planned surgery day.
- `emergency_admission` flags an emergency admission. `transfer_status` (none / transferred_in /
  operated_without_transfer) records a transfer, with the `source_department` required unless it is
  `none`. `reservation_doctor` is a user (the older free-text name is only displayed while no user is
  chosen), and `created_by` is stamped from `Current.user` when the record is created. Admissions that are
  not for surgery carry `scheduled_procedure_date` and `procedure_name` instead of a surgery.
- A surgery optionally belongs to its hospitalization through `Surgery#hospitalization_id` (same
  patient); the referral source shown for it follows that link (see [Domain model](#domain-model)).
- `admin_status` (unconfirmed/confirmed) is **forced back to unconfirmed on every update by a
  regular user**; only an administrator can set it to confirmed via the `confirm` action
  (`before_update :reset_admin_status_for_non_admin_update`). Saves without a `Current.user`
  (console, seeds) are exempt.
- Deletion is a **soft delete** via `deleted_at` (`discard!` / `restore!`) rather than a physical
  one, and records can be restored from the deleted list (`/hospitalizations/deleted`, admin only).
- `#rebook` performs a **rebooking (copy)** for "take this again on a different planned date": it
  creates a new `requested` record carrying over only the diagnoses, dropping the actual dates,
  discharge information, administrator confirmation, and planned surgery date
  (`/hospitalizations/:id/copy`).
- The patient's name, age, and sex at the time of reservation are kept as a **snapshot**
  (`patient_name_snapshot` and friends), so later changes to the patient do not alter the record
  as it stood then.

### Reservation form

`Reservation` (`app/models/reservation.rb`) is a form object around a
`Hospitalization` and an optional `Surgery` (present only for the purpose "surgery"), saved in one
transaction with the surgery linked to the hospitalization and the patient. Validation is the models' own
plus the site's required fields (including the purpose-conditional ones); errors of both records are merged
under `hospitalization.<attr>` / `surgery.<attr>` keys so each message shows next to its field, with a
summary on top. Diagnosis rows (diagnosis + laterality) become the hospitalization's diagnoses and, for a
surgery, links to the patient's diagnosis records (an existing one with the same diagnosis and laterality is
reused, otherwise one is created, dated by the submission date); related diagnoses added on the surgery's
own screen are left alone. Procedure rows (max 5) become the surgery's procedure selections. A surgery's
team defaults from the hospitalization's. On edit, switching the purpose away from surgery is refused while
the surgery exists (delete it from its own screen first). After saving, a dated surgery goes back to the
operations calendar positioned and highlighted on its day; other purposes go to the hospitalization page.
The screen has a patient confirmation card (chart ID, name, age/sex, last two hospitalizations), live
admission counts / slot summary / team member previews, and a side panel with a month calendar of scheduled
admissions (days above `ADMISSION_WARNING_THRESHOLD` are marked) and the published announcements.

A new form opened from the calendar's day link sets the scheduled admission date to the surgery date minus
`reservation_defaults.admission_days_before_surgery` (default 1), and keeps it following the surgery date
input until the admission date is edited by hand; an edit form never moves it. The other
`reservation_defaults` (see [Site configuration](#site-configuration)) prefill a new form only.

### Nested multi-row forms (diagnosis / procedure pickers)

`Hospitalization` and `Surgery` use `accepts_nested_attributes_for` to add and remove several join
records in a single submit. The matching Stimulus controllers clone a `<template>` to add rows, and
removal toggles a hidden `_destroy` field without disturbing the DOM structure the server rendered.

Because Rails' `params.expect` treats **only numeric keys** as nested-attribute indices, newly added
rows must use a monotonically increasing number (based on `Date.now()`) as their `child_index`.

An update that swaps the values of two existing rows can transiently violate a unique index
mid-save, so the controllers rescue `ActiveRecord::RecordNotUnique` and turn it into a validation
error.

### Picker modals

Patients, diagnosis names, procedures, chemotherapy protocols, and a surgery's related patient diagnoses are all chosen in a
modal holding a lazily loaded turbo-frame -- searchable and paginated -- rather than in a `<select>`.
The field itself is a hidden input plus a read-only display that the picked record fills in.

A new diagnosis name, procedure or chemotherapy protocol can also be created from inside that same modal, without leaving
the form being filled in: on success the picker frame is replaced by a confirmation that immediately
selects the newly created record on the row that opened the modal. The chemotherapy protocol field is
optional and has a Clear button; a protocol that was deactivated after it was chosen stays shown and saved
until cleared, but is not offered by the picker.

### Bulk user registration from CSV

`UserImport` takes a CSV an admin uploads on `/admin/user_import/new`. The header row must contain
`login_id` and `password`; `name`, `role` and `locale` are optional, and a row with no name is
registered under its login id. `role` may list several roles separated by `;` (e.g. `admin;data_manager`);
a blank value becomes `user`. The same screen offers a blank template to start from
(`GET /admin/user_import/template`): the header row alone, led by a UTF-8 BOM so Excel on a Japanese
system opens it correctly. It deliberately carries no example rows -- a template filled in around
its samples would register them as real users.

Rows are saved one at a time rather than in a single transaction, so one bad line does not throw
away the rest of the file: every line comes back as registered, skipped, or failed with the
validation message (never with the password in it). A login id that already exists is **skipped and
left untouched** -- overwriting a colleague's password from a stale spreadsheet is the mistake this
screen is built to avoid.

### Application title and theme color

The name in the navigation bar, the browser tab, and the PWA manifest comes from `AppSetting`, which
an administrator edits on `/admin/settings`. When nothing has been saved there, it falls back to the
`APP_TITLE` environment variable read at boot, and then to the built-in name -- so a fresh deploy can
be branded with an environment variable alone.

The same screen offers a theme color: a fixed set of preset palettes (`AppTheme`: navy, green, maroon, teal, gray)
stored in `AppSetting#theme` and applied to every user. The layout puts the choice on `<html data-app-theme>`
(and into `<meta name="theme-color">` and the manifest); the palettes are CSS variables in
`app/assets/tailwind/application.css`, each with a light and a dark (`prefers-color-scheme`) block. A new preset
needs both blocks and must pass the text-contrast check in `test/models/app_theme_test.rb`.

### CSV export

Every signed-in user (the read-only `viewer` role included) can open "データダウンロード / Data download"
(`/exports`) in the navigation, which lists every configured export for download (the entry is hidden
while `exports` is empty). Each card has a from / to date range (default: the current month, at most 366 days)
and, with `features.teams`, a team filter (including "Undecided"); hospitalization exports choose between
all admissions (the hospitalization list, by admission date), examinations & procedures (the Examinations & procedures tab, by
scheduled procedure date, without chemotherapy and chemoradiotherapy), chemotherapy admissions (the chemotherapy tab, same dating) and all admissions of every purpose (the All admissions tab, by effective admission date). Download is
`GET /exports/:key?view=...&from=...&to=...` (`ExportSource`; a bad range goes back to the page with an alert).
The calendar and hospitalization list have no export button. The file is named
`<export>_<start>_<end>.csv`, and is UTF-8 with BOM, CRLF, one header row and every value quoted
(`CsvExport`). Patient IDs are exact text, but Excel drops leading zeros when the file is double-clicked
open; import the column as text to keep them. Rows are preloaded, so the query count does not grow with the
row count.

Two other screens export CSV as well, also for every signed-in user: a case database
(`/case_databases/:id.csv`, all of its entries) and the audit log (`/audit_events.csv`, every row matching the
current filters, not just the current page). They are not part of the `exports` site config and their columns
are fixed (a case database: patient ID, name and that database's custom fields).

The following holds for all three kinds of CSV:

- Text starting with `= + - @`, a tab or a CR (headers included) gets a leading `'` so a spreadsheet cannot run
  it as a formula (`CsvFormulaGuard`).
- Every download is an `AccessLog` row (`event: export`, with the export, range and filters in `last_url`).

### Teams (担当チーム)

With `features.teams: true`, Masters gains a Teams screen. A `Team` (name, palette color, position,
active) has `TeamTerm`s -- date ranges, both ends inclusive and never overlapping within a team --
and each term has `TeamTermMember`s (an optional user, a required name that defaults to the user's
name, and a role of main / sub / member; at most one main and one sub). A clerk enters the next
term's members after the chief decides them; "Copy Previous Term" starts from the latest term (the
day after it ends, the same number of whole months or days, same members, main and sub swapped) and
opens it for editing. Hospitalizations and surgeries have an optional `team_id`; a surgery created
for a hospitalization starts on its team (`Surgery#effective_team` falls back to the
hospitalization's). The members shown for a case come from the term covering its date (a surgery's
`surgery_date`; a hospitalization's scheduled surgery date, else scheduled procedure date, else
admission date); an undated case shows only the team name. "Team undecided" (チーム未決定) is a
deliberate answer apart from a blank team: the team selects offer it first (submitted as
`team_id=undecided`, stored as `team_undecided` with no team), it satisfies a required `team_id`, a
chosen team clears it, a surgery inherits it from its hospitalization like the team, and it shows as a
gray "Undecided" badge, an "Undecided" calendar team filter option and the same label in CSV exports.

### Development demo data

`bin/rails dev:demo_data` (development only; it refuses to run elsewhere) creates clearly fictional
users (password `password`), teams with a current and a next term, 35 patients and 34
hospitalizations over the next six weeks with linked surgeries (emergency, joint, backup, off-slot
cath-lab, hybrid-room, robotic cases) and a few holidays/day notes, so screens can be reviewed. Every
case is built from a coherent diagnosis/procedure pair (`DevDemoData::Pair`: e.g. colorectal cancer with
a robotic colectomy and a device, a hernia as a short laterality-aware repair, vascular cases in the
hybrid room, catheter-lab cases done by another department), and the first week after the run holds
a joint, a backup and an off-slot case plus several referral sources. It finds-or-creates by natural
keys, so running it again adds nothing. `REFRESH=1 bin/rails dev:demo_data` additionally rewrites the
clinical content (diagnoses, procedures, dates, slot category, referral) of the demo cases in place; it
only touches a hospitalization carrying the `デモデータ #NN` marker on its demo patient (and that case's
surgery and the patient's first diagnosis), never anything else, and a second refresh changes nothing.
The builder is `DevDemoData` (`lib/dev_demo_data.rb`).

### Audit log

The `Auditable` concern is included in `Patient` / `Surgery` / `Hospitalization` and records
creates, updates, and deletes as `AuditEvent`s. `change_data` stores the before/after values and
`record_label` stores each model's `to_s`, so a change remains traceable even after the record is
deleted. The `Current.user` (operator) and `Current.ip_address` (request origin) at the time of the
change are stored as well, so it is clear "who" changed something and "from where".

If recording an audit event fails, the whole save is rolled back, so nothing goes unrecorded.
`CaseDatabase` is audited too; its entries and fields are not recorded individually.

### Switching between Japanese and English

The language can be switched between Japanese and English at any time, from the Account page (`/account`) once signed in and from the sign-in page before that (the shared `shared/_locale_switcher` partial, posting to `PATCH /locale`). New
users default to Japanese (`users.locale`), as does the sign-in screen for anonymous visitors;
`I18n.default_locale` stays English only as the translation fallback. While logged in, the choice is persisted to `users.locale` and carried
over to later logins; when logged out it is kept temporarily in the cookie session
(`LocalesController`). `params[:locale]` only accepts values contained in `I18n.available_locales`,
so an arbitrary string is never passed straight to `I18n.locale=`.

**Values stored in the database (`outcome` / `reservation_status` / `purpose` / `role`, and so on)
always stay as English keys. Only the display labels are translated** — each model's `*_options` /
`*_form_options` methods look the labels up through `I18n.t` on the spot. As a result, switching
languages later never changes the meaning of stored data, and the list of keys is maintained
entirely in `config/locales/*.yml`.

## Deployment

Docker-based deployment with Kamal + Thruster is supported (`Dockerfile`, `config/deploy.yml`,
`.kamal/`).

```bash
bin/kamal setup     # first time
bin/kamal deploy    # afterwards
```

The health check is exposed at `/up` (`rails/health#show`).

If `BOOTSTRAP_ADMIN_LOGIN_ID` (or the older `BOOTSTRAP_ADMIN_EMAIL`) / `BOOTSTRAP_ADMIN_PASSWORD` are set, the first administrator account is
created automatically on the first deploy, through the `db:prepare` (plus `db:seed` when the
database is created fresh) run by `bin/docker-entrypoint` at container start. See [Configuration](#environment-variables)
for details.

The site configuration file (`SITE_CONFIG_PATH`, see [Site configuration](#site-configuration)) is
mounted into the container with a Kamal volume; `config/deploy.yml` has a commented example. After a
deploy that changes the `masters` key, run `bin/rails site:seed_masters`.

This configuration assumes a single web server: `SOLID_QUEUE_IN_PUMA` runs the Solid Queue
supervisor inside the same Puma process, and `config/deploy.yml` bind-mounts SQLite's storage
directory from a specific host path (`/srv/altocumulus/storage`) rather than a shared volume.

### WebSocket for live updates

[Live updates](#live-updates) use Action Cable at `/cable` (`<prefix>/cable` under a subpath).
Any front proxy (IIS ARR, nginx, Caddy, ...) must pass WebSocket upgrades (the `Upgrade` and
`Connection` headers) to that path and keep the original `Host` header, because Action Cable checks the
request origin against the host. Without a working WebSocket the app keeps working as before, only
without automatic refresh. Production uses Solid Cable with the `cable` SQLite database (messages are
kept for one day; the database is regenerable and not backed up, see [Database backup](#database-backup)).

### Serving under a subpath

To serve the app under a URL prefix such as `http://host/newsystem/`, set the environment variable
`RAILS_RELATIVE_URL_ROOT=/newsystem` (under `env.clear` in `config/deploy.yml`; a commented example is
included). Unset, the app is served at `/` as usual. Notes:

- The front proxy (e.g. IIS URL Rewrite + ARR) must forward `/newsystem/*` **without stripping the
  prefix** and must preserve the original `Host` header.
- The health check moves to `/newsystem/up`. Set `proxy.healthcheck.path: /newsystem/up` in
  `config/deploy.yml`, otherwise kamal-proxy's default `/up` check fails and the deploy is rolled back.
- Paths outside the prefix (including `/up`) return 404.
- Live updates use the WebSocket endpoint `/newsystem/cable`; the proxy must pass WebSocket upgrades
  there too (see [WebSocket for live updates](#websocket-for-live-updates)).
- Session cookies keep the path `/`, so do not run another Rails app on the same host name that uses
  the same cookie name.

### Before the first deploy

**`config/master.key`.** `.kamal/secrets` reads `RAILS_MASTER_KEY=$(cat config/master.key)`,
but `config/*.key` is gitignored and isn't part of the repository. If you already hold the key,
place it at `config/master.key` (`chmod 600`). Otherwise, this app stores nothing of its own in
credentials (only `secret_key_base`), so it's fine to generate a fresh one:

```bash
rm config/credentials.yml.enc
EDITOR=true bin/rails credentials:edit
```

Regenerating it against an environment that's already live changes `secret_key_base` and
invalidates every existing session (users just need to log in again; no data is lost).

**Placeholders in `config/deploy.yml`.** The file still has the Rails template's placeholders:
`servers.web`'s `192.168.0.1` needs the real server's host/IP. `registry.server`'s
`localhost:5555`, however, does *not* need to change: Kamal treats any `registry.server` matching
`localhost[:port]` as "local registry mode" (`Registry#local?`), and in that mode it starts a
`registry:3` container (`kamal-docker-registry`) on the build machine bound to `127.0.0.1:<port>`,
adds `--driver-opt network=host` to the buildx builder, and forwards that same port to every
server over an SSH remote tunnel -- which is what lets the server's own `docker pull
localhost:5555/...` resolve back to the build machine. `username` / `password` are only required
once `registry.server` stops matching `localhost`. So in the common case where the machine you
build from and the servers you deploy to are different machines, `localhost:5555` works untouched;
switching to a real registry (ghcr.io, Docker Hub, a self-hosted one, ...) is only needed if you
actually want the image kept in a shared registry. If you're using a custom domain with Let's
Encrypt, uncomment the `proxy:` block -- and also set `FORCE_SSL: 1` under `env.clear` in
`config/deploy.yml` (it switches `config.assume_ssl` and `config.force_ssl` in
`config/environments/production.rb` on together; enabling only one of the two causes a redirect
loop).

**Add the bootstrap admin variables to `env:`.** `db/seeds.rb` reads these from the container's
ENV, but Kamal only forwards variables listed under `env:` in `config/deploy.yml`. They aren't
there yet, so deploying as-is creates no administrator and leaves nobody able to log in:

```yaml
env:
  secret:
    - RAILS_MASTER_KEY
    - BOOTSTRAP_ADMIN_PASSWORD
  clear:
    SOLID_QUEUE_IN_PUMA: true
    BOOTSTRAP_ADMIN_LOGIN_ID: admin@example.org
    ACCOUNT_IDENTIFIER: email          # set to "username" instead if you prefer
    SESSION_IDLE_TIMEOUT_MINUTES: 10
```

Add the secret to `.kamal/secrets` too (never the raw value):

```bash
BOOTSTRAP_ADMIN_PASSWORD=$BOOTSTRAP_ADMIN_PASSWORD
```

As the [Configuration](#environment-variables) table notes, decide `ACCOUNT_IDENTIFIER` now and don't change it later.

**Prepare the server.** Create the bind-mounted storage directory, owned by the container's
`rails` user:

```bash
mkdir -p /srv/altocumulus/storage
chown 1000:1000 /srv/altocumulus/storage
```

Install the backup script too -- see [Database backup](#database-backup) below. The machine you
deploy from also needs `ssh` access to the server, since both Kamal itself and
`.kamal/hooks/pre-deploy` use it.

### First deploy

`.kamal/hooks/pre-deploy` backs up the database on every server before each deploy by running
`/usr/local/bin/altocumulus-backup` over `ssh`, but `bin/backup-db` exits with an error when the
database doesn't exist yet. On the very first deploy there's no database yet, so the hook fails
and `kamal setup` aborts unless the backup is skipped for that one run:

```bash
export BOOTSTRAP_ADMIN_PASSWORD='...'
SKIP_PRE_DEPLOY_BACKUP=1 bin/kamal setup
```

From then on, use `bin/kamal deploy` (which runs the pre-deploy backup automatically). To check
the deploy succeeded:

```bash
curl -f https://<host>/up
bin/kamal logs -f
```

A few operational commands are predefined as aliases in `config/deploy.yml`:

| Command | Purpose |
| --- | --- |
| `bin/kamal logs` | Tail application logs |
| `bin/kamal console` | Open a Rails console on the server |
| `bin/kamal shell` | Open a shell in the running container |
| `bin/kamal dbc` | Open a `rails dbconsole` |
| `bin/kamal app stop` / `bin/kamal app boot` | Stop / start the app container |
| `bin/kamal rollback <version>` | Roll back to a previous version |

`rollback` skips the pre-deploy backup -- the hook checks `KAMAL_COMMAND` and exits early for it.

### Deploying to the machine you run Kamal from

To try this out on your own machine, or to run a permanent single-server setup where the box you
build on and the box you deploy to are the same, use a separate Kamal destination alongside a few
settings that only matter in that specific case.

**Keep production config untouched with a destination.** `config/deploy.<name>.yml` gets merged
into `config/deploy.yml`, and `bin/kamal deploy -d <name>` picks it up. When a destination is
given, Kamal's secrets loader only reads `.kamal/secrets-common` and `.kamal/secrets.<name>` --
never the production `.kamal/secrets` (`Kamal::Secrets#secrets_filenames`). Gitignore both files.

**SSH is still required, even against localhost.** Kamal always talks to servers over SSH, even
when the server is the machine it's run from. Passwordless login has to work: generate a
dedicated key, add it to `authorized_keys`, and point `ssh.user` / `ssh.keys` / `ssh.keys_only` at
it.

**Pitfall 1: local registry mode collides with itself.** Leaving `registry.server` as
`localhost:5555` makes Kamal SSH-remote-forward `127.0.0.1:5555` to the server. When the server is
the same machine you build on, that port is already held by the registry container itself, so
sshd can't bind it and the deploy fails with `Failed to establish port forward on <host>`. Work
around it by running your own registry on an address that does *not* match `^localhost[:$]`, such
as `127.0.0.1:5555` -- Docker treats `127.0.0.0/8` as an insecure registry by default, so no
daemon configuration change is needed. Kamal still requires `username` / `password` once the
address isn't `localhost`, but a registry with no auth configured accepts any credentials:

```bash
docker run -d --name altocumulus-local-registry --restart unless-stopped \
  -p 127.0.0.1:5555:5000 registry:3
```

**Pitfall 2: buildx can't reach the registry.** Kamal only adds `--driver-opt network=host` when
the registry is `localhost:...`. With `127.0.0.1:5555`, the default `docker-container` builder
looks for the registry on its own container's loopback interface, and the push fails with
`connection refused`. Work around it by setting `builder.driver: docker` to build directly against
the host's Docker daemon -- you lose build caching and multi-arch builds, but neither matters for
a single-machine setup.

**Pitfall 3: kamal-proxy routes by Host header.** Any request whose Host header isn't listed in
`proxy.host` gets a 404. List every name/address you might type into a browser -- `localhost`,
the LAN IP, the hostname, a Tailscale name, ... -- comma-separated. Omitting `host` turns the
proxy into a catch-all that accepts every Host instead.

**Port 80.** kamal-proxy publishes the host's ports 80/443. Stop any system Apache/nginx first, or
it won't be able to bind.

**Skipping `master.key` entirely.** Rails reads `SECRET_KEY_BASE` from the environment in
production and only falls back to credentials when it's absent. For a local destination, list
`SECRET_KEY_BASE` under `env.secret` and never touch `config/credentials.yml.enc` at all. Generate
a value with `bin/rails secret`.

**The pre-deploy backup hook still runs every time.** Not just on the first deploy -- it runs
`ssh root@<host> /usr/local/bin/altocumulus-backup` before every deploy. If the local destination
doesn't have that script installed, pass `SKIP_PRE_DEPLOY_BACKUP=1` every time (or install the
script and adjust `BACKUP_SSH_USER` / `BACKUP_REMOTE_SCRIPT` -- see [Database
backup](#database-backup) below).

**Putting it together**, an example `config/deploy.local.yml`:

```yaml
servers:
  web:
    - 127.0.0.1

registry:
  server: 127.0.0.1:5555
  username: kamal
  password:
    - KAMAL_REGISTRY_PASSWORD

ssh:
  user: youruser
  keys_only: true
  keys:
    - "~/.ssh/id_ed25519_kamal_local"

builder:
  driver: docker
  arch: amd64

proxy:
  ssl: false
  host: localhost,192.168.1.10,yourhost.local
  app_port: 80

volumes:
  - "/home/youruser/altocumulus-storage:/rails/storage"

env:
  secret:
    - SECRET_KEY_BASE
    - BOOTSTRAP_ADMIN_PASSWORD
    - KAMAL_REGISTRY_PASSWORD
  clear:
    SOLID_QUEUE_IN_PUMA: true
    ACCOUNT_IDENTIFIER: email
    BOOTSTRAP_ADMIN_LOGIN_ID: admin@example.org
```

```bash
SKIP_PRE_DEPLOY_BACKUP=1 bin/kamal setup -d local   # first time
SKIP_PRE_DEPLOY_BACKUP=1 bin/kamal deploy -d local  # afterwards
```

**Security note.** This setup serves plain HTTP: SSL is disabled because Let's Encrypt only works
for a real domain name, not for `localhost` or a LAN name/IP. Exposing it on a LAN sends login
credentials and patient data unencrypted. Treat it as a way to verify things work, not a place to
put real data.

### Running without Kamal

To try a plain Docker build without Kamal (matching the comment at the top of `Dockerfile`, with
the extra environment variables filled in):

```bash
docker build -t altocumulus .
mkdir -p /srv/altocumulus/storage && chown 1000:1000 /srv/altocumulus/storage
docker run -d --name altocumulus -p 80:80 \
  -v /srv/altocumulus/storage:/rails/storage \
  -e RAILS_MASTER_KEY="$(cat config/master.key)" \
  -e SOLID_QUEUE_IN_PUMA=true \
  -e ACCOUNT_IDENTIFIER=email \
  -e BOOTSTRAP_ADMIN_LOGIN_ID=admin@example.org \
  -e BOOTSTRAP_ADMIN_PASSWORD='...' \
  altocumulus
```

There's no SSL termination here, so put nginx/Caddy in front in production and enable
`assume_ssl` / `force_ssl` accordingly. That proxy must also pass WebSocket upgrades for `/cable` (see
[WebSocket for live updates](#websocket-for-live-updates)).

### Database backup

Rails opens SQLite in WAL mode, so copying `production.sqlite3` with a plain `cp` while the app is
running can produce a broken backup (recent commits may still be sitting in the `-wal` file).
`bin/backup-db` instead uses SQLite's Online Backup API (`sqlite3 <db> ".backup '<dest>'"`), which
stays consistent even while the app is writing.

Only `storage/production.sqlite3` is backed up. The cache/queue/cable databases are regenerable
(this app defines no jobs of its own — see `config/recurring.yml`) and don't need backing up.

`config/deploy.yml` bind-mounts the storage directory to a host path (`/srv/altocumulus/storage`)
rather than a named Docker volume, so the backup script can run directly on the host.

The backups live on the host (`/srv/backup/altocumulus` by default), outside any container, so
recreating containers or images never touches them. They do not protect against a failing disk,
though; see the `rsync` advice below.

Install it on the server and run it from cron. The example keeps the newest 7 artifacts (about one
week of daily backups):

```bash
sudo install -m 755 bin/backup-db /usr/local/bin/altocumulus-backup
# crontab -e
0 2 * * * BACKUP_KEEP=7 BACKUP_GPG_RECIPIENT=backup@example.org /usr/local/bin/altocumulus-backup >> /var/log/altocumulus-backup.log 2>&1
```

Environment variables:

| Variable | Default | Meaning |
| --- | --- | --- |
| `BACKUP_SRC` | `/srv/altocumulus/storage/production.sqlite3` | Path to the source database |
| `BACKUP_DEST_DIR` | `/srv/backup/altocumulus` | Directory to write backup artifacts into |
| `BACKUP_KEEP` | `30` | Number of most recent artifacts to retain (older ones are deleted) |
| `BACKUP_GPG_RECIPIENT` | *(unset)* | GPG recipient (key ID/email) to encrypt the backup for; encryption is skipped when unset |

Since this data is patient data, always set `BACKUP_GPG_RECIPIENT` so backups are encrypted at
rest, and `rsync` the encrypted artifacts to a separate machine or NAS — a second disk or NAS is still
needed against disk failure, not just the same server's disk.

`.kamal/hooks/pre-deploy` runs the backup on every server before each deploy automatically. Set
`SKIP_PRE_DEPLOY_BACKUP=1` to skip it for a given deploy. Pre-deploy backups are written to the same
directory and count toward `BACKUP_KEEP` (retention is by count, not by age), so a week with many
deploys covers fewer days. Raise `BACKUP_KEEP` (for example to 10-14) if that matters.

The backup script is covered by `test/scripts/backup_db_test.rb`, which `bin/rails test` runs.

To restore:

```bash
bin/kamal app stop
gpg -d production-20260909T020000Z-123.sqlite3.gz.gpg | gunzip > /srv/altocumulus/storage/production.sqlite3
rm -f /srv/altocumulus/storage/production.sqlite3-wal /srv/altocumulus/storage/production.sqlite3-shm
chown 1000:1000 /srv/altocumulus/storage/production.sqlite3
bin/kamal app boot
```

Forgetting to remove the `-wal`/`-shm` files can let a stale WAL overwrite the data you just
restored. Also make sure the app version running matches the one the backup was taken from —
restoring an old database under a newer version can break on unapplied migrations.

A daily snapshot can lose up to 24 hours of data. To tighten the recovery point objective, pair
this with continuous replication via [Litestream](https://litestream.io) (e.g. to a file replica
on a NAS, or to an S3-compatible target like MinIO).

The biggest risk with backups is not noticing when they stop working: monitor and alert on the
cron job's output, monitor the freshness of the most recent backup artifact, and periodically
rehearse an actual restore.

## Development rules

The conventions for the development flow, including AI agents, are documented here.

- [AGENTS.md](AGENTS.md) — shared rules for agents (replies in Japanese, TDD, Git workflow)
- [CLAUDE.md](CLAUDE.md) — for Claude Code; only imports `AGENTS.md`, so edit `AGENTS.md` instead
- [.github/instructions/instructions.md](.github/instructions/instructions.md) — GitHub Copilot reply-style instructions

In short:

- Answers and reports in Japanese; commit messages in English.
- Red/Green TDD: write a failing test first, then the minimum implementation to pass it.
- Commit directly to `main` as a rule; open a pull request only when explicitly asked.

## License

[MIT License](LICENSE) — Copyright (c) 2026 Kazuhiro Miyahara
