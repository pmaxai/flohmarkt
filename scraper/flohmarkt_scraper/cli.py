"""Command line entry point: scrape flohmarkt.at and write events.json.

Exit codes: 0 = dataset written, 75 = site unavailable / implausible result
(the previous dataset is left untouched).
"""

from __future__ import annotations

import argparse
import logging
import os
import sys
from datetime import date, datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

from .dataset import build_markets, load_previous, write_dataset
from .geocode import Geocoder
from .http import FetchError, ResilientClient
from .parse import CATEGORIES
from .scrape import fetch_all

log = logging.getLogger("flohmarkt")
EX_TEMPFAIL = 75


def summary(lines: list[str]) -> None:
    text = "\n".join(lines)
    log.info(text)
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a") as fh:
            fh.write(text + "\n")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", type=Path, required=True, help="directory for events.json")
    ap.add_argument("--days", type=int, default=120, help="how far ahead to fetch")
    ap.add_argument("--today", type=date.fromisoformat, help="override today's date")
    ap.add_argument("--no-geocode", action="store_true")
    ap.add_argument("--max-geocode-requests", type=int, default=600)
    args = ap.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

    today = args.today or datetime.now(ZoneInfo("Europe/Vienna")).date()
    end = today + timedelta(days=args.days)
    args.out.mkdir(parents=True, exist_ok=True)
    events_path = args.out / "events.json"
    previous = load_previous(events_path)
    prev_upcoming = sum(1 for m in previous.values() if m["end_date"] >= today.isoformat())

    with ResilientClient() as client:
        try:
            rows = fetch_all(client, today, end)
        except FetchError as exc:
            summary([f"### flohmarkt.at unavailable\n\n`{exc}`", "Previous dataset kept."])
            return EX_TEMPFAIL

        by_key = {r.key: r for r in rows}
        rows = list(by_key.values())
        categories_complete = True
        for kat, name in CATEGORIES.items():
            if kat == 1:
                continue  # the default; saves the largest pass
            try:
                for r in fetch_all(client, today, end, kat=kat):
                    if r.key in by_key:
                        by_key[r.key].categories.add(name)
            except FetchError as exc:
                categories_complete = False
                log.warning("category %s incomplete: %s", name, exc)

    if prev_upcoming >= 100 and len(rows) < 0.3 * prev_upcoming:
        summary(
            [
                "### Implausible result",
                f"Only {len(rows)} events vs. {prev_upcoming} previously; keeping old data.",
            ]
        )
        return EX_TEMPFAIL

    geocoder = None
    if not args.no_geocode:
        geocoder = Geocoder(args.out / "geocode-cache.json", max_requests=args.max_geocode_requests)
    markets = build_markets(
        rows,
        default_category=CATEGORIES[1],
        geocoder=geocoder,
        previous=previous,
        categories_complete=categories_complete,
    )
    if geocoder:
        geocoder.save()
    write_dataset(events_path, markets, range_from=today, range_to=end)

    located = sum(1 for m in markets if m["lat"] is not None)
    precise = sum(1 for m in markets if m["geo_precision"] == "address")
    summary(
        [
            "### Dataset updated",
            f"- {len(markets)} events from {today} to {end}",
            f"- {located} with coordinates ({precise} address-level)",
            f"- categories complete: {categories_complete}",
            f"- geocoder requests this run: {geocoder.requests if geocoder else 0}",
        ]
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
