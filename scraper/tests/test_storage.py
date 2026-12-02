import httpx
import pytest

from flohmarkt_scraper.storage import (
    StorageError,
    SupabaseStorage,
    auth_headers,
    download_all,
    upload_all,
)


def test_auth_headers_for_new_and_legacy_keys():
    assert auth_headers("sb_secret_abc") == {"apikey": "sb_secret_abc"}
    assert auth_headers("eyJlegacy") == {"apikey": "eyJlegacy", "Authorization": "Bearer eyJlegacy"}


def make(handler):
    client = httpx.Client(transport=httpx.MockTransport(handler))
    return SupabaseStorage("https://ref.supabase.co/", "sb_secret_abc", client=client)


def test_round_trip(tmp_path):
    store: dict[str, bytes] = {}

    def handler(request: httpx.Request) -> httpx.Response:
        assert request.headers["apikey"] == "sb_secret_abc"
        assert "Authorization" not in request.headers
        path = request.url.path
        if request.method == "POST":
            assert path.startswith("/storage/v1/object/private/flohmarkt-at/")
            assert request.headers["x-upsert"] == "true"
            store[path.split("/private/")[1]] = request.content
            return httpx.Response(200, json={"Key": path})
        key = path.split("/authenticated/private/")[1]
        if key in store:
            return httpx.Response(200, content=store[key])
        missing = {"statusCode": "404", "error": "not_found", "message": "Object not found"}
        return httpx.Response(400, json=missing)

    storage = make(handler)
    assert download_all(storage, tmp_path / "empty") == []

    src = tmp_path / "src"
    src.mkdir()
    (src / "events.json").write_text('{"markets": []}')
    assert upload_all(storage, src) == ["events.json"]

    dst = tmp_path / "dst"
    assert download_all(storage, dst) == ["events.json"]
    assert (dst / "events.json").read_text() == '{"markets": []}'


def test_errors_are_raised():
    storage = make(lambda r: httpx.Response(403, json={"message": "denied"}))
    with pytest.raises(StorageError):
        storage.download("flohmarkt-at/events.json")
    with pytest.raises(StorageError):
        storage.upload("flohmarkt-at/events.json", b"{}")


def test_requires_configuration():
    with pytest.raises(StorageError):
        SupabaseStorage("", "")
