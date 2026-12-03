import json
import sys
from pathlib import Path

import httpx
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import manage  # noqa: E402


class FakeProject:
    """Minimal stand-in for the Management API."""

    def __init__(self, keys=None, applied=()):
        self.keys = keys if keys is not None else []
        self.applied = list(applied)
        self.queries: list[dict] = []
        self.created: list[dict] = []
        self.auth: list[dict] = []

    def handler(self, request: httpx.Request) -> httpx.Response:
        assert request.headers["Authorization"] == "Bearer sbp_token"
        path = request.url.path
        assert path.startswith("/v1/projects/abcref/")
        if path.endswith("/api-keys") and request.method == "GET":
            assert request.url.params["reveal"] == "true"
            return httpx.Response(200, json=self.keys)
        if path.endswith("/api-keys") and request.method == "POST":
            body = json.loads(request.content)
            self.created.append(body)
            self.keys.append(
                {"type": body["type"], "name": body["name"], "api_key": f"sb_{body['type']}_x"}
            )
            return httpx.Response(201, json={})
        if path.endswith("/config/auth"):
            self.auth.append(json.loads(request.content))
            return httpx.Response(200, json={})
        if path.endswith("/database/query"):
            body = json.loads(request.content)
            self.queries.append(body)
            sql = body["query"]
            if sql.startswith("select version"):
                return httpx.Response(200, json=[{"version": v} for v in self.applied])
            if "with deleted as" in sql:
                return httpx.Response(200, json=[{"deleted": 3}])
            if "syntax error" in sql:
                return httpx.Response(400, json={"message": "syntax error at or near"})
            return httpx.Response(201, json=[])
        return httpx.Response(404)

    def api(self) -> manage.ManagementAPI:
        client = httpx.Client(transport=httpx.MockTransport(self.handler))
        return manage.ManagementAPI("sbp_token", "abcref", client=client)


def test_prefers_new_keys():
    project = FakeProject(
        keys=[
            {"name": "anon", "type": "legacy", "api_key": "eyJanon"},
            {"name": "service_role", "type": "legacy", "api_key": "eyJservice"},
            {"name": "default", "type": "publishable", "api_key": "sb_publishable_abc"},
            {"name": "default", "type": "secret", "api_key": "sb_secret_abc"},
        ]
    )
    keys = manage.project_keys(project.api())
    assert keys == manage.ProjectKeys(
        "https://abcref.supabase.co", "sb_publishable_abc", "sb_secret_abc"
    )


def test_falls_back_to_legacy_keys_or_creates_new_ones():
    legacy = [
        {"name": "anon", "type": "legacy", "api_key": "eyJanon"},
        {"name": "service_role", "type": "legacy", "api_key": "eyJservice"},
    ]
    keys = manage.project_keys(FakeProject(keys=list(legacy)).api())
    assert (keys.publishable, keys.secret) == ("eyJanon", "eyJservice")

    project = FakeProject(keys=list(legacy))
    keys = manage.project_keys(project.api(), create_missing=True)
    assert [c["type"] for c in project.created] == ["publishable", "secret"]
    assert keys.publishable.startswith("sb_publishable") and keys.secret.startswith("sb_secret")


def test_missing_keys_is_an_error():
    with pytest.raises(manage.ManagementError):
        manage.project_keys(FakeProject(keys=[{"name": "anon", "api_key": None}]).api())


def test_migrate_applies_only_new_versions_in_order(tmp_path):
    (tmp_path / "0002_more.sql").write_text("create table b ();")
    (tmp_path / "0001_init.sql").write_text("create table a ();")
    project = FakeProject(applied=["0001_init"])
    done = manage.migrate(project.api(), tmp_path)
    assert done == ["0002_more"]
    last = project.queries[-1]["query"]
    assert last.startswith("create table b ();")
    assert "values ('0002_more')" in last


def test_migrate_rejects_odd_file_names(tmp_path):
    (tmp_path / "0001_x'; drop table y; --.sql").write_text("select 1")
    with pytest.raises(manage.ManagementError):
        manage.migrate(FakeProject().api(), tmp_path)


def test_migration_errors_surface(tmp_path):
    (tmp_path / "0001_bad.sql").write_text("syntax error")
    with pytest.raises(manage.ManagementError, match="HTTP 400"):
        manage.migrate(FakeProject().api(), tmp_path)


def test_real_migration_files_are_well_formed():
    files = sorted(manage.MIGRATIONS_DIR.glob("*.sql"))
    assert files and all(manage.VERSION_RE.match(f.stem) for f in files)
    sql = files[0].read_text()
    # contact data must never be readable by anonymous clients
    anon_select = sql.split("grant select (")[1].split(")")[0]
    assert "organizer_email" not in anon_select and "organizer_name" not in anon_select


def test_seed_admin_syncs_the_admin_list():
    project = FakeProject()
    assert manage.seed_admin(project.api(), "  Max@Example.ORG, anna@example.at ") == 2
    sql = project.queries[-1]["query"]
    assert "('anna@example.at'), ('max@example.org')" in sql
    assert "not in ('anna@example.at', 'max@example.org')" in sql
    for bad in ["not-an-email", "", "x@example.org'); drop table y; --"]:
        with pytest.raises(manage.ManagementError):
            manage.seed_admin(project.api(), bad)


def test_configure_auth_and_cleanup():
    project = FakeProject()
    manage.configure_auth(project.api())
    assert project.auth == [{"disable_signup": True}]
    assert manage.cleanup(project.api()) == 3


def test_export_github_env_masks_and_writes(tmp_path, monkeypatch, capsys):
    env = tmp_path / "env"
    monkeypatch.setenv("GITHUB_ENV", str(env))
    manage.export_github_env(
        manage.ProjectKeys("https://r.supabase.co", "sb_publishable_p", "sb_secret_s")
    )
    out = capsys.readouterr().out
    assert "::add-mask::sb_secret_s" in out
    assert "SUPABASE_SECRET_KEY=sb_secret_s" in env.read_text()


def test_export_public_only(tmp_path, monkeypatch, capsys):
    env = tmp_path / "env"
    monkeypatch.setenv("GITHUB_ENV", str(env))
    keys = manage.ProjectKeys("https://r.supabase.co", "sb_publishable_p", "sb_secret_s")
    manage.export_github_env(keys, public_only=True)
    assert "::add-mask::sb_secret_s" in capsys.readouterr().out
    text = env.read_text()
    assert "SUPABASE_PUBLISHABLE_KEY=sb_publishable_p" in text and "SECRET" not in text


class ScopedProject(FakeProject):
    """Token without API-key write and Auth config permissions."""

    def handler(self, request):
        if request.method in ("POST", "PATCH") and (
            request.url.path.endswith("/api-keys") or request.url.path.endswith("/config/auth")
        ):
            return httpx.Response(403, json={"missing_permissions": ["denied"]})
        return super().handler(request)


def test_scoped_token_without_auth_config_permission():
    assert manage.configure_auth(ScopedProject().api()) is False
    assert manage.configure_auth(FakeProject().api()) is True


def test_scoped_token_cannot_create_keys_gives_clear_error():
    with pytest.raises(manage.ManagementError, match="Project Settings"):
        manage.project_keys(ScopedProject(keys=[]).api(), create_missing=True)
    # existing keys need no write permission
    keys = [
        {"type": "publishable", "name": "default", "api_key": "sb_publishable_a"},
        {"type": "secret", "name": "default", "api_key": "sb_secret_a"},
    ]
    resolved = manage.project_keys(ScopedProject(keys=keys).api(), create_missing=True)
    assert resolved.secret == "sb_secret_a"


class LiveProject:
    """Simulates the project's REST API and SQL endpoint for the smoke test."""

    def __init__(self, leak_pending=False):
        self.leak_pending = leak_pending
        self.rows: dict[str, dict] = {}

    def management(self, request: httpx.Request) -> httpx.Response:
        body = json.loads(request.content)
        sql, params = body["query"], body.get("parameters", [])
        if sql.startswith("delete"):
            self.rows = {k: v for k, v in self.rows.items() if v["email"] != params[0]}
            return httpx.Response(201, json=[])
        if sql.startswith("select id::text"):
            return httpx.Response(
                201, json=[{"id": k, "status": v["status"]} for k, v in self.rows.items()]
            )
        if sql.startswith("select status"):
            return httpx.Response(201, json=[{"status": self.rows[params[0]]["status"]}])
        if sql.startswith("update"):
            self.rows[params[0]]["status"] = "approved"
            return httpx.Response(201, json=[])
        return httpx.Response(400)

    def app(self, request: httpx.Request) -> httpx.Response:
        assert request.headers["apikey"] == "sb_publishable_p"
        path = request.url.path
        if path == "/rest/v1/submissions" and request.method == "POST":
            body = json.loads(request.content)
            if "status" in body:
                return httpx.Response(401, json={"code": "42501"})
            self.rows[f"id{len(self.rows)}"] = {
                "status": "pending",
                "email": body["organizer_email"],
            }
            return httpx.Response(201)
        if path == "/rest/v1/submissions" and request.method == "PATCH":
            return httpx.Response(204)  # RLS: silently matches no rows
        if path == "/rest/v1/submissions":
            return httpx.Response(401, json={"code": "42501"})
        if path == "/rest/v1/rpc/am_i_admin":
            return httpx.Response(401, json={"code": "42501"})
        if path == "/rest/v1/public_markets":
            sid = request.url.params["id"].removeprefix("eq.")
            row = self.rows.get(sid)
            visible = row and (row["status"] == "approved" or self.leak_pending)
            return httpx.Response(200, json=[{"id": sid, "title": "x"}] if visible else [])
        return httpx.Response(400, json={"error": "not_found"})


def make_live(project):
    api = manage.ManagementAPI(
        "sbp_token",
        "abcref",
        client=httpx.Client(transport=httpx.MockTransport(project.management)),
    )
    keys = manage.ProjectKeys("https://abcref.supabase.co", "sb_publishable_p", "sb_secret_s")
    app = manage.project_client(keys, httpx.Client(transport=httpx.MockTransport(project.app)))
    return api, app


def test_smoke_test_passes_and_cleans_up():
    project = LiveProject()
    passed = manage.smoke_test(*make_live(project))
    assert len(passed) == 9
    assert project.rows == {}


def test_smoke_test_detects_leaking_pending_entries():
    project = LiveProject(leak_pending=True)
    with pytest.raises(manage.ManagementError, match="not public"):
        manage.smoke_test(*make_live(project))
    assert project.rows == {}  # cleaned up even on failure


def test_status_reports_counts_only():
    project = FakeProject()
    original = project.handler

    def handler(request):
        if request.url.path.endswith("/database/query"):
            return httpx.Response(201, json=[{"pending": 1, "auth_users": 2}])
        return original(request)

    project.handler = handler
    assert manage.status(project.api()) == {"pending": 1, "auth_users": 2}
    # only aggregate counts are selected, never personal columns
    assert "select u.email" not in manage.STATUS_SQL and "organizer_" not in manage.STATUS_SQL
