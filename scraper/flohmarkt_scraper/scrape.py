"""Fetch all calendar search result pages for a date range."""

from __future__ import annotations

import logging
from datetime import date
from urllib.parse import urlencode

from .http import ResilientClient
from .parse import PAGE_SIZE, Row, parse_search_page

log = logging.getLogger(__name__)

MAX_PAGES = 120  # hard stop (~3000 events) in case pagination misbehaves


def search_page_url(start: date, end: date, *, kat: int | None = None, offset: int = 0) -> str:
    params = {
        "kat": kat or "",
        "bundesland": "",
        "plz": "",
        "regional": "",
        "zeitraum": f"{start.isoformat()}_bis_{end.isoformat()}",
        "turnus": "",
        "q": "",
        "sammelgebiet": "",
        "start": offset,
    }
    return f"/termine/suche.php?{urlencode(params)}"


def fetch_all(
    client: ResilientClient, start: date, end: date, *, kat: int | None = None
) -> list[Row]:
    """Fetch every result page. Raises FetchError if any page fails (no partial data)."""
    rows: list[Row] = []
    for page_no in range(MAX_PAGES):
        url = search_page_url(start, end, kat=kat, offset=page_no * PAGE_SIZE)
        page = parse_search_page(client.get(url).text)
        rows.extend(page.rows)
        log.info("kat=%s page %d: %d rows", kat or "*", page_no + 1, len(page.rows))
        if not page.has_next or len(page.rows) < PAGE_SIZE:
            break
    else:
        log.warning("stopped after %d pages", MAX_PAGES)
    return rows
