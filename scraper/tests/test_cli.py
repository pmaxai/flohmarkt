import json
from pathlib import Path

import httpx

from flohmarkt_scraper import cli
from flohmarkt_scraper.http import ResilientClient

FIX = Path(__file__).parent / "fixtures"
ROBOTS = "User-agent: *\nDisallow: /php/\n"


def patch_client(monkeypatch, handler):
    def factory(*args, **kwargs):
        return ResilientClient(
            transport=httpx.MockTransport(handler),
            min_delay=0,
            sleep=lambda s: None,
            max_wait_per_request=30,
        )

    monkeypatch.setattr(cli, "ResilientClient", factory)


def site(request: httpx.Request) -> httpx.Response:
    if request.url.path == "/robots.txt":
        return httpx.Response(200, text=ROBOTS)
    kat = request.url.params["kat"]
    start = int(request.url.params["start"])
    if kat == "" and start == 0:
        return httpx.Response(200, text=(FIX / "search_all_p1.html").read_text("utf-8"))
    if kat == "" and start == 25:
        return httpx.Response(200, text=(FIX / "search_kat3_wien_last.html").read_text("utf-8"))
    if kat == "4" and start == 0:
        return httpx.Response(200, text=(FIX / "search_kat4_p1.html").read_text("utf-8"))
    return httpx.Response(200, text=(FIX / "search_empty.html").read_text("utf-8"))


def test_writes_dataset(tmp_path, monkeypatch):
    patch_client(monkeypatch, site)
    rc = cli.main(["--out", str(tmp_path), "--no-geocode", "--today", "2026-12-01"])
    assert rc == 0
    doc = json.loads((tmp_path / "events.json").read_text())
    assert doc["count"] == 28
    assert doc["range"] == {"from": "2026-12-01", "to": "2027-03-31"}
    cats = {m["category"] for m in doc["markets"]}
    assert "Haus- & Wohnungsflohmarkt" in cats and "Flohmarkt" in cats


def test_outage_keeps_previous_dataset(tmp_path, monkeypatch):
    (tmp_path / "events.json").write_text('{"markets": []}')

    def down(request):
        if request.url.path == "/robots.txt":
            return httpx.Response(200, text=ROBOTS)
        raise httpx.ConnectTimeout("down", request=request)

    patch_client(monkeypatch, down)
    rc = cli.main(["--out", str(tmp_path), "--no-geocode", "--today", "2026-12-01"])
    assert rc == cli.EX_TEMPFAIL
    assert (tmp_path / "events.json").read_text() == '{"markets": []}'


def test_implausibly_small_result_is_rejected(tmp_path, monkeypatch):
    previous = {
        "markets": [
            {"id": str(i), "end_date": "2026-12-24", "category": "Flohmarkt"} for i in range(200)
        ]
    }
    (tmp_path / "events.json").write_text(json.dumps(previous))
    patch_client(monkeypatch, site)
    rc = cli.main(["--out", str(tmp_path), "--no-geocode", "--today", "2026-12-01"])
    assert rc == cli.EX_TEMPFAIL
    assert json.loads((tmp_path / "events.json").read_text()) == previous
