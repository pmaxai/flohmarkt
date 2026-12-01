import json
from datetime import date
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import httpx

from flohmarkt_scraper.dataset import build_markets, series_id, write_dataset
from flohmarkt_scraper.http import ResilientClient
from flohmarkt_scraper.parse import Row, parse_search_page
from flohmarkt_scraper.scrape import fetch_all

FIX = Path(__file__).parent / "fixtures"


def row(title="Flohmarkt", start=date(2026, 12, 5), end=None, **kw) -> Row:
    return Row(
        title=title,
        start_date=start,
        end_date=end or start,
        hours=kw.pop("hours", "8-14 Uhr"),
        postal_code=kw.pop("postal_code", "1070"),
        city=kw.pop("city", "Wien"),
        street=kw.pop("street", "Neubaugasse 1"),
        **kw,
    )


def test_series_id_is_shared_across_dates_and_case_insensitive():
    a = row(start=date(2026, 12, 5))
    b = row(title="FLOHMARKT ", start=date(2026, 12, 12))
    assert series_id(a) == series_id(b)
    assert series_id(a) != series_id(row(street="Andere Gasse 2"))


def test_build_markets_dedupes_and_sorts():
    rows = [
        row(title="B", start=date(2026, 12, 6)),
        row(title="A", start=date(2026, 12, 5), hours="10-12 Uhr"),
        row(title="A", start=date(2026, 12, 5), hours="10-12 Uhr"),
    ]
    markets = build_markets(rows, default_category="Flohmarkt", geocoder=None)
    assert [m["title"] for m in markets] == ["A", "B"]
    a = markets[0]
    assert a["start_time"] == "10:00" and a["end_time"] == "12:00"
    assert a["state"] == "Wien"  # from the postcode
    assert a["category"] == "Flohmarkt"
    assert a["lat"] is None
    q = parse_qs(urlparse(a["url"]).query)
    assert q["q"] == ["A"] and q["plz"] == ["1070"]
    assert q["zeitraum"] == ["2026-12-05_bis_2026-12-05"]


def test_categories_and_previous_data():
    r = row(categories={"Sammlerbörse"})
    m = build_markets([r], default_category="Flohmarkt", geocoder=None)[0]
    assert m["category"] == "Sammlerbörse"

    prev = {m["id"]: m | {"category": "Auktion", "lat": 48.1, "lon": 16.1, "geo_precision": "x"}}
    plain = row()
    # category passes incomplete -> keep previous category; coordinates carried over
    m2 = build_markets(
        [plain],
        default_category="Flohmarkt",
        geocoder=None,
        previous=prev,
        categories_complete=False,
    )[0]
    assert m2["category"] == "Auktion" and m2["lat"] == 48.1
    # category passes complete -> trust them (no category = default)
    m3 = build_markets([plain], default_category="Flohmarkt", geocoder=None, previous=prev)[0]
    assert m3["category"] == "Flohmarkt"


def test_write_dataset(tmp_path):
    markets = build_markets([row()], default_category="Flohmarkt", geocoder=None)
    write_dataset(
        tmp_path / "events.json", markets, range_from=date(2026, 12, 1), range_to=date(2027, 3, 31)
    )
    doc = json.loads((tmp_path / "events.json").read_text())
    assert doc["schema"] == 1 and doc["count"] == 1
    assert doc["generated_at"].endswith("Z") and "." not in doc["generated_at"]
    assert set(doc["markets"][0]) >= {"id", "series_id", "start_date", "end_date", "url"}


def test_fetch_all_paginates_until_last_page():
    pages = {
        0: (FIX / "search_all_p1.html").read_text(encoding="utf-8"),
        25: (FIX / "search_all_p27.html").read_text(encoding="utf-8"),
        50: (FIX / "search_kat3_wien_last.html").read_text(encoding="utf-8"),
    }
    seen = []

    def handler(request):
        if request.url.path == "/robots.txt":
            return httpx.Response(200, text="User-agent: *\nDisallow: /php/\n")
        offset = int(request.url.params["start"])
        seen.append((offset, request.url.params["zeitraum"], request.url.params["kat"]))
        return httpx.Response(200, text=pages[offset])

    client = ResilientClient(transport=httpx.MockTransport(handler), min_delay=0)
    rows = fetch_all(client, date(2026, 12, 1), date(2027, 3, 31), kat=4)
    assert len(rows) == 53
    assert [s[0] for s in seen] == [0, 25, 50]
    assert seen[0][1:] == ("2026-12-01_bis_2027-03-31", "4")


def test_real_fixture_builds_valid_markets():
    page = parse_search_page((FIX / "search_all_p1.html").read_text(encoding="utf-8"))
    markets = build_markets(page.rows, default_category="Flohmarkt", geocoder=None)
    assert len(markets) == 25
    assert len({m["id"] for m in markets}) == 25
    assert all(m["state"] for m in markets)
