"""Manage the Supabase project through the Supabase Management API.

Used by GitHub workflows; needs SUPABASE_ACCESS_TOKEN and SUPABASE_PROJECT_REF.

Commands
  keys [--github-env] [--public-only] [--create-missing]
                        resolve project URL + publishable/secret API keys
                        (with --github-env: mask them and export to later steps)
  migrate               apply backend/migrations/*.sql that are not applied yet
  configure-auth        disable public sign-ups (only the admin account exists)
  seed-admin EMAILS     make exactly these e-mails (comma-separated) admins
  cleanup               delete rejected and long-past submissions (data minimisation)
  status                counts only (no personal data): submissions by status, users, admins
  smoke-test            check the access rules on the live project as an anonymous app
                        user (submits a test entry, verifies visibility, deletes it)
"""

from __future__ import annotations

import argparse
import os
import re
import sys
import uuid
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

import httpx

API_BASE = "https://api.supabase.com/v1"
MIGRATIONS_DIR = Path(__file__).parent / "migrations"
VERSION_RE = re.compile(r"^[0-9]{4}_[a-z0-9_]+$")


class ManagementError(RuntimeError):
    pass


@dataclass(frozen=True)
class ProjectKeys:
    url: str
    publishable: str
    secret: str


class ManagementAPI:
    def __init__(self, token: str, ref: str, client: httpx.Client | None = None) -> None:
        if not token or not ref:
            raise ManagementError("SUPABASE_ACCESS_TOKEN and SUPABASE_PROJECT_REF are required")
        self.ref = ref
        self.client = client or httpx.Client(timeout=120)
        self.client.base_url = API_BASE
        self.client.headers.update(
            {"Authorization": f"Bearer {token}", "User-Agent": "flohmarkt-backend"}
        )

    def _request(self, method: str, path: str, **kwargs) -> httpx.Response:
        resp = self.client.request(method, f"/projects/{self.ref}{path}", **kwargs)
        if resp.status_code >= 400:
            raise ManagementError(f"{method} {path}: HTTP {resp.status_code}: {resp.text[:500]}")
        return resp

    def query(self, sql: str, parameters: list | None = None) -> list[dict]:
        body: dict = {"query": sql}
        if parameters:
            body["parameters"] = parameters
        data = self._request("POST", "/database/query", json=body).json()
        return data if isinstance(data, list) else []

    def api_keys(self) -> list[dict]:
        return self._request("GET", "/api-keys", params={"reveal": "true"}).json()

    def create_api_key(self, key_type: str, name: str) -> None:
        self._request("POST", "/api-keys", json={"type": key_type, "name": name})

    def update_auth_config(self, config: dict) -> None:
        self._request("PATCH", "/config/auth", json=config)


def _find(keys: list[dict], *, key_type: str | None = None, name: str | None = None):
    for key in keys:
        if key_type and key.get("type") != key_type:
            continue
        if name and key.get("name") != name:
            continue
        if key.get("api_key"):
            return key["api_key"]
    return None


def project_keys(api: ManagementAPI, *, create_missing: bool = False) -> ProjectKeys:
    """Publishable + secret keys; creates them if asked, else falls back to legacy keys."""
    keys = api.api_keys()
    publishable = _find(keys, key_type="publishable")
    secret = _find(keys, key_type="secret")
    if create_missing and (publishable is None or secret is None):
        try:
            if publishable is None:
                api.create_api_key("publishable", "default")
            if secret is None:
                api.create_api_key("secret", "default")
        except ManagementError as exc:
            if "HTTP 403" not in str(exc):
                raise
            raise ManagementError(
                "The project has no publishable/secret API keys and this token may not create "
                "them. Create them in Supabase → Project Settings → API Keys, then rerun."
            ) from exc
        keys = api.api_keys()
        publishable = _find(keys, key_type="publishable")
        secret = _find(keys, key_type="secret")
    publishable = publishable or _find(keys, name="anon")
    secret = secret or _find(keys, name="service_role")
    if not publishable or not secret:
        raise ManagementError("could not resolve the project's API keys")
    return ProjectKeys(f"https://{api.ref}.supabase.co", publishable, secret)


def migrate(api: ManagementAPI, directory: Path = MIGRATIONS_DIR) -> list[str]:
    api.query(
        "create schema if not exists app_private;"
        "create table if not exists app_private.schema_migrations ("
        " version text primary key, applied_at timestamptz not null default now());"
    )
    applied = {
        row["version"] for row in api.query("select version from app_private.schema_migrations")
    }
    done: list[str] = []
    for path in sorted(directory.glob("*.sql")):
        version = path.stem
        if not VERSION_RE.match(version):
            raise ManagementError(f"bad migration file name: {path.name}")
        if version in applied:
            continue
        sql = path.read_text(encoding="utf-8")
        api.query(
            f"{sql}\n;\ninsert into app_private.schema_migrations (version) values ('{version}');"
        )
        done.append(version)
    return done


def configure_auth(api: ManagementAPI) -> bool:
    """Disable public sign-ups. Returns False if the token lacks the Auth config permission."""
    try:
        api.update_auth_config({"disable_signup": True})
    except ManagementError as exc:
        if "HTTP 403" in str(exc):
            return False
        raise
    return True


ADMIN_EMAIL_RE = re.compile(r"^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$")


def parse_admin_emails(value: str) -> list[str]:
    emails = [e.strip().lower() for e in re.split(r"[,;\s]+", value) if e.strip()]
    if not emails or not all(ADMIN_EMAIL_RE.match(e) for e in emails):
        raise ManagementError("ADMIN_EMAIL must contain one or more e-mail addresses")
    return sorted(set(emails))


def seed_admin(api: ManagementAPI, value: str) -> int:
    """Make exactly these e-mails admins (comma-separated); others lose admin rights."""
    emails = parse_admin_emails(value)
    # Addresses are validated against a strict pattern above, so quoting them is safe.
    listed = ", ".join(f"'{e}'" for e in emails)
    values = ", ".join(f"('{e}')" for e in emails)
    api.query(
        f"insert into app_private.admins (email) values {values} on conflict do nothing;"
        f"delete from app_private.admins where email not in ({listed});"
    )
    return len(emails)


CLEANUP_SQL = """
with deleted as (
  delete from public.submissions
  where (status = 'rejected' and updated_at < now() - interval '30 days')
     or end_date < (now() at time zone 'Europe/Vienna')::date - 30
  returning 1
)
select count(*)::int as deleted from deleted
"""


def cleanup(api: ManagementAPI) -> int:
    rows = api.query(CLEANUP_SQL)
    return int(rows[0]["deleted"]) if rows else 0


STATUS_SQL = """
select
  (select count(*) from public.submissions where status = 'pending')::int as pending,
  (select count(*) from public.submissions where status = 'approved')::int as approved,
  (select count(*) from public.submissions where status = 'rejected')::int as rejected,
  (select count(*) from public.submissions
    where created_at > now() - interval '2 hours')::int as submitted_last_2h,
  (select count(*) from public.public_markets)::int as public_now,
  (select count(*) from auth.users)::int as auth_users,
  (select count(*) from app_private.admins)::int as admin_emails,
  (select count(*) from auth.users u
    join app_private.admins a on a.email = lower(u.email))::int as users_with_admin_rights
"""


def status(api: ManagementAPI) -> dict:
    rows = api.query(STATUS_SQL)
    return rows[0] if rows else {}


SMOKE_EMAIL = "smoke-test@flohmarkt.invalid"


def project_client(keys: ProjectKeys, client: httpx.Client | None = None) -> httpx.Client:
    """Client for the project's own APIs, authenticated like the app (publishable key)."""
    client = client or httpx.Client(timeout=60)
    client.base_url = keys.url
    client.headers["apikey"] = keys.publishable
    if not keys.publishable.startswith("sb_"):
        client.headers["Authorization"] = f"Bearer {keys.publishable}"
    return client


def smoke_test(api: ManagementAPI, app: httpx.Client) -> list[str]:
    """Verify the live access rules from the app's point of view. Raises on the first failure."""
    passed: list[str] = []

    def check(condition: bool, what: str) -> None:
        if not condition:
            raise ManagementError(f"smoke test failed: {what}")
        passed.append(what)

    delete = "delete from public.submissions where organizer_email = $1"
    api.query(delete, [SMOKE_EMAIL])
    day = (datetime.now(ZoneInfo("Europe/Vienna")).date() + timedelta(days=30)).isoformat()
    body = {
        "title": f"Smoke test {uuid.uuid4().hex[:8]}",
        "category": "Flohmarkt",
        "start_date": day,
        "end_date": day,
        "street": "Teststraße 1",
        "postal_code": "1010",
        "city": "Wien",
        "organizer_name": "Smoke Test",
        "organizer_email": SMOKE_EMAIL,
    }
    minimal = {"Prefer": "return=minimal"}
    try:
        r = app.post("/rest/v1/submissions", json=body, headers=minimal)
        check(r.status_code == 201, f"anonymous submission accepted (HTTP {r.status_code})")

        rows = api.query(
            "select id::text as id, status from public.submissions where organizer_email = $1",
            [SMOKE_EMAIL],
        )
        check(len(rows) == 1 and rows[0]["status"] == "pending", "submission stored as pending")
        sid = rows[0]["id"]

        r = app.get("/rest/v1/public_markets", params={"select": "id", "id": f"eq.{sid}"})
        check(r.status_code == 200 and r.json() == [], "pending submission is not public")

        r = app.get("/rest/v1/submissions", params={"select": "organizer_email", "limit": "1"})
        check(r.status_code in (401, 403), f"organiser contact not readable (HTTP {r.status_code})")

        r = app.post("/rest/v1/submissions", json=body | {"status": "approved"}, headers=minimal)
        check(r.status_code in (400, 401, 403), f"status cannot be set (HTTP {r.status_code})")

        r = app.patch(
            "/rest/v1/submissions",
            params={"id": f"eq.{sid}"},
            json={"status": "approved"},
            headers=minimal,
        )
        still_pending = api.query(
            "select status from public.submissions where id = $1::uuid", [sid]
        )
        check(
            still_pending and still_pending[0]["status"] == "pending",
            f"anonymous users cannot approve (HTTP {r.status_code})",
        )

        api.query("update public.submissions set status = 'approved' where id = $1::uuid", [sid])
        r = app.get("/rest/v1/public_markets", params={"select": "*", "id": f"eq.{sid}"})
        rows = r.json() if r.status_code == 200 else []
        check(
            len(rows) == 1 and "organizer_email" not in rows[0] and "organizer_name" not in rows[0],
            "approved submission is public, without contact data",
        )

        r = app.get("/storage/v1/object/authenticated/private/flohmarkt-at/events.json")
        check(r.status_code >= 400, f"private dataset not readable (HTTP {r.status_code})")

        r = app.post("/rest/v1/rpc/am_i_admin", json={})
        closed = r.status_code in (401, 403, 404)
        check(closed, f"admin check closed to anonymous (HTTP {r.status_code})")
    finally:
        api.query(delete, [SMOKE_EMAIL])
    return passed


def export_github_env(keys: ProjectKeys, *, public_only: bool = False) -> None:
    """Mask the keys in the log and hand them to later steps of the job."""
    for value in (keys.publishable, keys.secret):
        print(f"::add-mask::{value}")
    env_file = os.environ.get("GITHUB_ENV")
    if not env_file:
        raise ManagementError("GITHUB_ENV is not set (only works inside GitHub Actions)")
    with open(env_file, "a") as fh:
        fh.write(f"SUPABASE_URL={keys.url}\n")
        fh.write(f"SUPABASE_PUBLISHABLE_KEY={keys.publishable}\n")
        if not public_only:
            fh.write(f"SUPABASE_SECRET_KEY={keys.secret}\n")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    sub = ap.add_subparsers(dest="command", required=True)
    keys_cmd = sub.add_parser("keys")
    keys_cmd.add_argument("--github-env", action="store_true")
    keys_cmd.add_argument("--create-missing", action="store_true")
    keys_cmd.add_argument(
        "--public-only", action="store_true", help="export only the URL and publishable key"
    )
    sub.add_parser("migrate")
    sub.add_parser("configure-auth")
    seed = sub.add_parser("seed-admin")
    seed.add_argument("email")
    sub.add_parser("cleanup")
    sub.add_parser("smoke-test")
    sub.add_parser("status")
    args = ap.parse_args(argv)

    api = ManagementAPI(
        os.environ.get("SUPABASE_ACCESS_TOKEN", ""), os.environ.get("SUPABASE_PROJECT_REF", "")
    )
    if args.command == "keys":
        keys = project_keys(api, create_missing=args.create_missing)
        if args.github_env:
            export_github_env(keys, public_only=args.public_only)
            print(f"Exported keys for {keys.url}")
        else:
            print(keys.url)
    elif args.command == "migrate":
        done = migrate(api)
        print("Applied: " + (", ".join(done) if done else "nothing new"))
    elif args.command == "configure-auth":
        if configure_auth(api):
            print("Public sign-ups disabled")
        else:
            print(
                "::notice::Token has no Auth config permission. Make sure sign-ups are off in "
                "Supabase → Authentication → Sign In / Providers → Allow new users to sign up."
            )
    elif args.command == "seed-admin":
        count = seed_admin(api, args.email)
        print(f"Admins registered: {count}")
    elif args.command == "cleanup":
        print(f"Deleted {cleanup(api)} old submissions")
    elif args.command == "status":
        lines = [f"| {key} | {value} |" for key, value in status(api).items()]
        report = "\n".join(["| | |", "| --- | --- |", *lines])
        print(report)
        summary = os.environ.get("GITHUB_STEP_SUMMARY")
        if summary:
            with open(summary, "a") as fh:
                fh.write("### Backend status\n\n" + report + "\n")
    elif args.command == "smoke-test":
        keys = project_keys(api)
        for line in smoke_test(api, project_client(keys)):
            print(f"✓ {line}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ManagementError as exc:
        print(f"::error::{exc}")
        sys.exit(1)
