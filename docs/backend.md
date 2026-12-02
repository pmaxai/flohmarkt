# Backend (Supabase)

Organisers submit their flea markets from the app; you approve them before
they become visible. Everything runs on one Supabase project (EU region).

## Data and access rules

| Who | Can |
| --- | --- |
| Anyone with the app | create a submission (always *pending*); read approved, not-yet-ended markets via the `public_markets` view |
| Admin (signed in, e-mail listed in `app_private.admins`) | read all submissions incl. organiser contact, approve / reject / delete, read the private bucket |
| Workflows (secret key) | upload the flohmarkt.at dataset, run migrations and clean-up |

- Organiser name and e-mail are stored only for questions about the entry and
  are **never** readable without admin rights (column privileges + RLS).
- Abuse limits: at most 10 submissions per e-mail per day and 300 pending in
  total; dates must be in the next 365 days, events at most 15 days long.
- Data minimisation: rejected entries are deleted after 30 days, all entries
  30 days after the market ended (*Update dataset* workflow, 4× a day).
- Public sign-ups are disabled; the only account is the admin you create.

The rules are tested against Postgres on every change
(`backend/tests/sql/test_policies.sql`, run by *Backend CI*).

## Setup

1. Create a project on supabase.com (region *Central EU (Frankfurt)*).
2. Authentication → Users → *Add user* → create your admin login (auto-confirm).
3. Account → Access Tokens → generate a token (limit it to the project if offered).
4. Repository secrets: `SUPABASE_ACCESS_TOKEN`, `SUPABASE_PROJECT_REF`, `ADMIN_EMAIL`.
5. Run *Actions → Supabase setup* (also runs automatically when migrations change).

`backend/manage.py` (Management API) creates the API keys if needed, applies
`backend/migrations/*.sql`, disables sign-ups and registers the admin. App
builds get the project URL and publishable key injected at build time.
