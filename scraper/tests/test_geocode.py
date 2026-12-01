import json
from datetime import UTC, datetime, timedelta

import httpx
import pytest

from flohmarkt_scraper.geocode import Geocoder, state_from_postal_code, street_for_lookup


@pytest.mark.parametrize(
    ("raw", "expected"),
    [
        ("Vorgartenstraße 145 - 157 Stiege 1, EG", "Vorgartenstraße 145"),
        ("Zwölfaxing, Himbergerstraße 1", "Himbergerstraße 1"),
        ("Pramerg. 12 / Eingang Ecke Müllnergasse", "Pramergasse 12"),
        ("Ecke Buchfeldgasse 9 / Schmidgasse ( Sackmauerplatz )", "Buchfeldgasse 9"),
        ("Getreidemarkt 10 / 17, 1010 Wien", "Getreidemarkt 10"),
        ("Fritz - Pregl - Gasse 4, 8073 Feldkirchen bei Graz", "Fritz-Pregl-Gasse 4"),
        ("Wallerseestraße 57 ( Ehem. Lagerhaus )", "Wallerseestraße 57"),
        ("Hauptstraße 93a", "Hauptstraße 93a"),
        ("Stöberplatz, 2 / 3", "Stöberplatz"),
        ("Neukloster", "Neukloster"),
        (None, None),
    ],
)
def test_street_for_lookup(raw, expected):
    assert street_for_lookup(raw) == expected


@pytest.mark.parametrize(
    ("plz", "state"),
    [
        ("1070", "Wien"),
        ("2451", "Niederösterreich"),
        ("4230", "Oberösterreich"),
        ("5101", "Salzburg"),
        ("5280", "Oberösterreich"),
        ("6020", "Tirol"),
        ("6900", "Vorarlberg"),
        ("7000", "Burgenland"),
        ("8073", "Steiermark"),
        ("9020", "Kärnten"),
        ("9900", "Tirol"),
        ("abc", None),
    ],
)
def test_state_from_postal_code(plz, state):
    assert state_from_postal_code(plz) == state


def nominatim(responses):
    calls = []

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append(dict(request.url.params))
        return responses(request)

    return httpx.Client(transport=httpx.MockTransport(handler)), calls


HIT = [{"lat": "48.2001", "lon": "16.3456", "address": {"state": "Wien"}}]


def test_geocodes_and_caches(tmp_path):
    client, calls = nominatim(lambda r: httpx.Response(200, json=HIT))
    g = Geocoder(tmp_path / "c.json", client=client, sleep=lambda s: None)
    r = g.locate("Florianigasse 24", "1080", "Wien")
    assert (r.lat, r.lon, r.precision, r.state) == (48.2001, 16.3456, "address", "Wien")
    assert calls[0]["street"] == "Florianigasse 24" and calls[0]["countrycodes"] == "at"
    g.save()

    client2, calls2 = nominatim(lambda r: httpx.Response(500))
    g2 = Geocoder(tmp_path / "c.json", client=client2, sleep=lambda s: None)
    assert g2.locate("Florianigasse 24", "1080", "Wien").lat == 48.2001
    assert calls2 == []


def test_falls_back_to_locality(tmp_path):
    def responses(request):
        params = request.url.params
        if "street" in params or "q" in params:
            return httpx.Response(200, json=[])
        return httpx.Response(200, json=HIT)

    client, calls = nominatim(responses)
    g = Geocoder(tmp_path / "c.json", client=client, sleep=lambda s: None)
    r = g.locate("Pfarre Mariahilf Flohmarktkeller", "6900", "Bregenz")
    assert r.precision == "locality"
    # second market in the same town reuses the cached locality
    before = len(calls)
    assert g.locate("Irgendwo", "6900", "Bregenz").precision == "locality"
    assert len(calls) == before + 2  # only the address attempts, not the locality


def test_misses_are_cached_and_retried_later(tmp_path):
    client, calls = nominatim(lambda r: httpx.Response(200, json=[]))
    now = datetime(2026, 12, 1, tzinfo=UTC)
    g = Geocoder(tmp_path / "c.json", client=client, sleep=lambda s: None, now=lambda: now)
    assert g.locate("Nirgendwo 1", "9999", "X") is None
    n = len(calls)
    assert g.locate("Nirgendwo 1", "9999", "X") is None
    assert len(calls) == n
    g.save()
    later = now + timedelta(days=30)
    g2 = Geocoder(tmp_path / "c.json", client=client, sleep=lambda s: None, now=lambda: later)
    g2.locate("Nirgendwo 1", "9999", "X")
    assert len(calls) > n


def test_stops_when_rate_limited(tmp_path):
    client, calls = nominatim(lambda r: httpx.Response(429))
    g = Geocoder(tmp_path / "c.json", client=client, sleep=lambda s: None)
    assert g.locate("A 1", "1010", "Wien") is None
    assert g.locate("B 2", "1020", "Wien") is None
    assert len(calls) == 1 and g.failed
    g.save()
    assert json.loads((tmp_path / "c.json").read_text()) == {}


def test_respects_request_budget(tmp_path):
    client, calls = nominatim(lambda r: httpx.Response(200, json=HIT))
    g = Geocoder(tmp_path / "c.json", client=client, sleep=lambda s: None, max_requests=2)
    assert g.locate("A 1", "1010", "Wien") is not None
    assert g.locate("B 2", "1020", "Wien") is not None
    assert g.locate("C 3", "1030", "Wien") is None
    assert len(calls) == 2
