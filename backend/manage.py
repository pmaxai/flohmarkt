"""Manage the Supabase project through the Supabase Management API.

Used by GitHub workflows; needs SUPABASE_ACCESS_TOKEN and SUPABASE_PROJECT_REF.

Commands
  keys [--github-env] [--public-only] [--create-missing]
                        resolve project URL + publishable/secret API keys
                        (with --github-env: mask them and export to later steps)
  migrate               apply backend/migrations/*.sql that are not applied yet
  configure-auth        disable public sign-ups (only the admin account exists)
  seed-admin EMAIL      allow EMAIL to review submissions and read private data
  cleanup               delete rejected and long-past submissions (data minimisation)
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from dataclasses import dataclass
from pathlib import Path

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


def seed_admin(api: ManagementAPI, email: str) -> None:
    email = email.strip().lower()
    if "@" not in email:
        raise ManagementError("ADMIN_EMAIL does not look like an e-mail address")
    api.query("insert into app_private.admins (email) values ($1) on conflict do nothing", [email])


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
        seed_admin(api, args.email)
        print("Admin registered")
    elif args.command == "cleanup":
        print(f"Deleted {cleanup(api)} old submissions")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ManagementError as exc:
        print(f"::error::{exc}")
        sys.exit(1)
