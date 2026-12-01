"""Geocoding of market addresses via OpenStreetMap Nominatim, with a persistent cache.

Follows the Nominatim usage policy: an identifying User-Agent, at most one
request per second, and every result (including misses) is cached so each
address is looked up only once.
"""

from __future__ import annotations

import json
import logging
import re
import time
from dataclasses import asdict, dataclass
from datetime import UTC, datetime, timedelta
from pathlib import Path

import httpx

from .http import DEFAULT_USER_AGENT

log = logging.getLogger(__name__)

NOMINATIM_URL = "https://nominatim.openstreetmap.org/search"
MISS_RETRY_AFTER = timedelta(days=21)

STATES = {
    "Wien",
    "Niederösterreich",
    "Oberösterreich",
    "Salzburg",
    "Tirol",
    "Vorarlberg",
    "Kärnten",
    "Steiermark",
    "Burgenland",
}


@dataclass
class GeoResult:
    lat: float
    lon: float
    precision: str  # "address" or "locality"
    state: str | None


def state_from_postal_code(plz: str | None) -> str | None:
    """Rough Bundesland from an Austrian postcode (fallback when geocoding fails)."""
    if not plz or not plz.isdigit() or len(plz) != 4:
        return None
    p = int(plz)
    if 1010 <= p <= 1239:
        return "Wien"
    if 2000 <= p <= 3999:
        return "Niederösterreich"
    if 4000 <= p <= 4999:
        return "Oberösterreich"
    if 5000 <= p <= 5209 or 5300 <= p <= 5309 or 5321 <= p <= 5359 or 5400 <= p <= 5799:
        return "Salzburg"
    if 5210 <= p <= 5299 or 5310 <= p <= 5320 or 5360 <= p <= 5399:
        return "Oberösterreich"
    if 6000 <= p <= 6699 or 9900 <= p <= 9999:
        return "Tirol"
    if 6700 <= p <= 6999:
        return "Vorarlberg"
    if 7000 <= p <= 7999:
        return "Burgenland"
    if 8000 <= p <= 8999:
        return "Steiermark"
    if 9000 <= p <= 9899:
        return "Kärnten"
    return None


_ABBREVIATIONS = [
    (re.compile(r"(?<=\w)str\.(?=\s|$)", re.I), "straße"),
    (re.compile(r"(?<=\w)g\.(?=\s|$)"), "gasse"),
    (re.compile(r"(?<=\w)pl\.(?=\s|$)"), "platz"),
]


def street_for_lookup(street: str | None) -> str | None:
    """Reduce free-text addresses to something a geocoder understands.

    'Vorgartenstraße 145 - 157 Stiege 1, EG' -> 'Vorgartenstraße 145'
    'Zwölfaxing, Himbergerstraße 1'          -> 'Himbergerstraße 1'
    'Pramerg. 12 / Eingang Ecke Müllnergasse' -> 'Pramergasse 12'
    """
    if not street:
        return None
    s = re.sub(r"\(.*?\)", " ", street)
    s = re.sub(r"\s*-\s*", "-", s)  # 'Fritz - Pregl - Gasse' -> 'Fritz-Pregl-Gasse'
    s = re.sub(r"^\s*Ecke\s+", "", s, flags=re.I)
    segments = [seg.strip() for seg in s.split(",") if seg.strip()]
    if not segments:
        return None
    chosen = next(
        (seg for seg in segments if re.search(r"[A-Za-zÄÖÜäöüß]{3}.*\d", seg)),
        segments[0],
    )
    m = re.match(r"^(.*?[A-Za-zÄÖÜäöüß.]\s*\d+[a-zA-Z]?)\b", chosen)
    if m:
        chosen = m.group(1)
    for pattern, repl in _ABBREVIATIONS:
        chosen = pattern.sub(repl, chosen)
    return re.sub(r"\s+", " ", chosen).strip() or None


def _normalize_city(city: str | None) -> str | None:
    if not city:
        return None
    return re.sub(r"^(Gemeinde|Marktgemeinde|Stadtgemeinde)\s+", "", city.strip(), flags=re.I)


class Geocoder:
    def __init__(
        self,
        cache_path: Path,
        *,
        client: httpx.Client | None = None,
        min_interval: float = 1.1,
        max_requests: int = 600,
        sleep=time.sleep,
        now=lambda: datetime.now(UTC),
    ) -> None:
        self.cache_path = cache_path
        self.cache: dict[str, dict] = {}
        if cache_path.exists():
            self.cache = json.loads(cache_path.read_text())
        self.client = client or httpx.Client(
            headers={"User-Agent": DEFAULT_USER_AGENT, "Accept-Language": "de"},
            timeout=20,
        )
        self.min_interval = min_interval
        self.max_requests = max_requests
        self.requests = 0
        self.failed = False
        self._sleep = sleep
        self._now = now
        self._last = 0.0

    # -- cache ------------------------------------------------------------
    def save(self) -> None:
        self.cache_path.write_text(
            json.dumps(self.cache, ensure_ascii=False, indent=0, sort_keys=True)
        )

    def _cached(self, key: str) -> tuple[bool, GeoResult | None]:
        entry = self.cache.get(key)
        if entry is None:
            return False, None
        if entry.get("miss"):
            ts = datetime.fromisoformat(entry["ts"])
            if self._now() - ts > MISS_RETRY_AFTER:
                return False, None
            return True, None
        return True, GeoResult(entry["lat"], entry["lon"], entry["precision"], entry.get("state"))

    def _store(self, key: str, result: GeoResult | None) -> None:
        ts = self._now().replace(microsecond=0).isoformat()
        self.cache[key] = (asdict(result) | {"ts": ts}) if result else {"miss": True, "ts": ts}

    # -- lookups ----------------------------------------------------------
    @property
    def budget_left(self) -> bool:
        return not self.failed and self.requests < self.max_requests

    def _query(self, params: dict) -> dict | None:
        if not self.budget_left:
            raise _BudgetExhausted
        wait = self.min_interval - (time.monotonic() - self._last)
        if wait > 0:
            self._sleep(wait)
        self._last = time.monotonic()
        self.requests += 1
        params = params | {
            "format": "jsonv2",
            "addressdetails": 1,
            "limit": 1,
            "countrycodes": "at",
        }
        try:
            resp = self.client.get(NOMINATIM_URL, params=params)
        except httpx.HTTPError as exc:
            log.warning("geocoder unreachable: %s", exc)
            self.failed = True
            raise _BudgetExhausted from exc
        if resp.status_code in (403, 429) or resp.status_code >= 500:
            log.warning("geocoder refused request (HTTP %s); stopping", resp.status_code)
            self.failed = True
            raise _BudgetExhausted
        resp.raise_for_status()
        hits = resp.json()
        return hits[0] if hits else None

    @staticmethod
    def _result(hit: dict, precision: str) -> GeoResult:
        state = (hit.get("address") or {}).get("state")
        if state not in STATES:
            state = None
        return GeoResult(round(float(hit["lat"]), 6), round(float(hit["lon"]), 6), precision, state)

    def locate(self, street: str | None, postal_code: str | None, city: str | None):
        """Return a GeoResult, or None if unknown / not looked up yet (budget)."""
        city = _normalize_city(city)
        lookup_street = street_for_lookup(street)
        try:
            if lookup_street:
                key = f"addr|{lookup_street}|{postal_code}|{city}".casefold()
                known, result = self._cached(key)
                if not known:
                    hit = self._query(
                        {"street": lookup_street, "postalcode": postal_code or "", "city": city}
                    )
                    if hit is None:
                        hit = self._query({"q": f"{lookup_street}, {postal_code or ''} {city}"})
                    result = self._result(hit, "address") if hit else None
                    self._store(key, result)
                if result:
                    return result
            return self._locate_locality(postal_code, city)
        except _BudgetExhausted:
            return None

    def _locate_locality(self, postal_code: str | None, city: str | None):
        key = f"loc|{postal_code}|{city}".casefold()
        known, result = self._cached(key)
        if known:
            return result
        hit = None
        if postal_code:
            hit = self._query({"postalcode": postal_code, "city": city or ""})
            if hit is None:
                hit = self._query({"postalcode": postal_code})
        if hit is None and city:
            hit = self._query({"city": city})
        result = self._result(hit, "locality") if hit else None
        self._store(key, result)
        return result


class _BudgetExhausted(Exception):
    pass
