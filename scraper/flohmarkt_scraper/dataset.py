"""Turn parsed search rows into the published dataset (events.json)."""

from __future__ import annotations

import hashlib
import json
from datetime import UTC, date, datetime
from pathlib import Path
from urllib.parse import urlencode

from .geocode import Geocoder, state_from_postal_code
from .parse import Row, norm, parse_simple_hours

SCHEMA_VERSION = 1
SEARCH_URL = "https://www.flohmarkt.at/termine/suche.php"


def series_id(row: Row) -> str:
    """Stable id shared by all occurrences of the same market (same title + place)."""
    raw = "|".join([norm(row.title), row.postal_code or "", norm(row.street or "")])
    return hashlib.sha1(raw.encode()).hexdigest()[:12]


def search_url(row: Row) -> str:
    """Deep link into flohmarkt.at's own search that shows exactly this market."""
    params = {
        "kat": "",
        "bundesland": "",
        "plz": row.postal_code or "",
        "regional": "",
        "zeitraum": f"{row.start_date.isoformat()}_bis_{row.end_date.isoformat()}",
        "turnus": "",
        "q": row.title,
        "sammelgebiet": "",
    }
    return f"{SEARCH_URL}?{urlencode(params)}"


def build_markets(
    rows: list[Row],
    *,
    default_category: str,
    geocoder: Geocoder | None,
    previous: dict[str, dict] | None = None,
    categories_complete: bool = True,
) -> list[dict]:
    """Build market records, dropping duplicates and keeping ids unique."""
    previous = previous or {}
    markets: dict[str, dict] = {}
    for row in rows:
        sid = series_id(row)
        mid = f"{sid}-{row.start_date.isoformat()}"
        if mid in markets:
            if markets[mid]["end_date"] == row.end_date.isoformat():
                continue  # same occurrence seen twice (pagination shift)
            mid = f"{mid}-{row.end_date.isoformat()}"
        start_time, end_time = parse_simple_hours(row.hours)
        geo = geocoder.locate(row.street, row.postal_code, row.city) if geocoder else None
        prev = previous.get(mid, {})
        if geo is None and prev.get("lat") is not None:
            lat, lon, precision = prev["lat"], prev["lon"], prev.get("geo_precision")
        elif geo is not None:
            lat, lon, precision = geo.lat, geo.lon, geo.precision
        else:
            lat = lon = precision = None
        category = next(iter(sorted(row.categories)), None)
        if category is None and not categories_complete:
            category = prev.get("category")
        markets[mid] = {
            "id": mid,
            "series_id": sid,
            "title": row.title,
            "category": category or default_category,
            "start_date": row.start_date.isoformat(),
            "end_date": row.end_date.isoformat(),
            "hours": row.hours,
            "start_time": start_time,
            "end_time": end_time,
            "street": row.street,
            "postal_code": row.postal_code,
            "city": row.city,
            "state": (geo.state if geo else None)
            or state_from_postal_code(row.postal_code)
            or prev.get("state"),
            "lat": lat,
            "lon": lon,
            "geo_precision": precision,
            "details": row.details,
            "homepage": row.homepage,
            "url": search_url(row),
        }
    return sorted(
        markets.values(),
        key=lambda m: (m["start_date"], m["start_time"] or "99", m["title"].casefold()),
    )


def load_previous(path: Path | None) -> dict[str, dict]:
    if not path or not path.exists():
        return {}
    data = json.loads(path.read_text())
    return {m["id"]: m for m in data.get("markets", [])}


def write_dataset(
    path: Path,
    markets: list[dict],
    *,
    range_from: date,
    range_to: date,
    generated_at: datetime | None = None,
) -> dict:
    generated_at = (generated_at or datetime.now(UTC)).replace(microsecond=0)
    doc = {
        "schema": SCHEMA_VERSION,
        "generated_at": generated_at.isoformat().replace("+00:00", "Z"),
        "source": "https://www.flohmarkt.at/termine/",
        "attribution": "Termine: flohmarkt.at – alle Angaben ohne Gewähr",
        "range": {"from": range_from.isoformat(), "to": range_to.isoformat()},
        "count": len(markets),
        "markets": markets,
    }
    path.write_text(json.dumps(doc, ensure_ascii=False, separators=(",", ":")))
    return doc
