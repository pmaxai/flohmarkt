"""Download a small, bounded sample of flohmarkt.at pages as parser fixtures.

Run locally when the parser needs updating. It saves HTML (with organiser
names and contact data stripped) plus a manifest of every link found, so the
parser can be written and tested offline against the site's real markup.

Usage: python tools/fetch_fixtures.py OUTPUT_DIR [--max-pages 40]
"""

from __future__ import annotations

import argparse
import json
import logging
import re
import sys
from collections import deque
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urljoin, urlparse

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from flohmarkt_scraper.http import FetchError, ResilientClient  # noqa: E402

SEEDS = [
    "/",
    "/termine/",
    "/oesterreich/",
    "/wien/",
    "/flohmaerkte/",
    "/flohmaerkte/wien/",
]

# Links worth following, in priority order: calendar pages, pagination,
# regional calendars and individual event pages.
INTERESTING = [
    re.compile(r"/termine", re.I),
    re.compile(r"/veranstaltung/\d+", re.I),
    re.compile(r"/flohmaerkte/[^/]+/?$", re.I),
    re.compile(r"[?&](seite|page|p|start|offset|datum|date|bl|bundesland|region)=", re.I),
]
MAX_EVENT_PAGES = 12

# Fixtures end up in a public repository: strip organiser names and contact data.
_CONTACT_RE = re.compile(
    r"(<b>\s*(?:Telefon|Kontakt|Email-Adresse|Email|Veranstalter)\s*:\s*</b>)(.*?)(?=<br|</div)",
    re.S | re.I,
)
_EMAIL_RE = re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+")
_PHONE_RE = re.compile(r"(?<![\w/=.-])(?:\+43|0)\d[\d /-]{5,}\d")


def sanitize_html(html: str) -> str:
    html = _CONTACT_RE.sub(r"\1 [entfernt]", html)
    html = _EMAIL_RE.sub("kontakt@example.org", html)
    return _PHONE_RE.sub("0000 000000", html)


class LinkCollector(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.links: list[str] = []
        self.forms: list[dict] = []
        self._form: dict | None = None

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "a" and a.get("href"):
            self.links.append(a["href"])
        elif tag == "form":
            self._form = {"action": a.get("action"), "method": a.get("method"), "fields": []}
            self.forms.append(self._form)
        elif tag in ("input", "select", "textarea") and self._form is not None:
            keep = ("name", "type", "value")
            self._form["fields"].append({k: v for k, v in a.items() if k in keep})

    def handle_endtag(self, tag):
        if tag == "form":
            self._form = None


def slug(url: str) -> str:
    p = urlparse(url)
    s = (p.path.strip("/") or "index") + (("__" + p.query) if p.query else "")
    s = re.sub(r"[^A-Za-z0-9._-]+", "_", s)
    return s[:150] + ".html"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("out", type=Path)
    ap.add_argument("--max-pages", type=int, default=40)
    ap.add_argument("--urls", nargs="*", help="explicit seed URLs (replaces the default crawl)")
    ap.add_argument("--follow", help="with --urls: only follow links matching this regex")
    args = ap.parse_args()
    follow = re.compile(args.follow) if args.follow else None
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s")
    args.out.mkdir(parents=True, exist_ok=True)

    manifest: dict = {"pages": [], "errors": []}
    seen: set[str] = set()
    queue: deque[str] = deque()
    event_pages = 0

    with ResilientClient(max_wait_per_request=420) as client:
        base = client.base_url
        for s in args.urls or SEEDS:
            queue.append(urljoin(base, s))

        while queue and len(manifest["pages"]) < args.max_pages:
            url = queue.popleft().split("#")[0]
            if url in seen:
                continue
            seen.add(url)
            try:
                page = client.get(url)
            except FetchError as exc:
                logging.warning("skip %s: %s", url, exc)
                manifest["errors"].append({"url": url, "error": str(exc)})
                continue

            name = slug(page.url)
            (args.out / name).write_text(sanitize_html(page.text), encoding="utf-8")
            collector = LinkCollector()
            collector.feed(page.text)
            links = sorted({urljoin(page.url, h).split("#")[0] for h in collector.links})
            manifest["pages"].append(
                {
                    "url": url,
                    "final_url": page.url,
                    "file": name,
                    "status": page.status,
                    "content_type": page.content_type,
                    "encoding": page.encoding,
                    "links": links,
                    "forms": collector.forms,
                }
            )

            for link in links:
                if urlparse(link).netloc != urlparse(base).netloc or link in seen:
                    continue
                if args.urls:
                    if not (follow and follow.search(link)):
                        continue
                elif not any(p.search(link) for p in INTERESTING):
                    continue
                if "/veranstaltung/" in link:
                    if event_pages >= MAX_EVENT_PAGES:
                        continue
                    event_pages += 1
                queue.append(link)

    (args.out / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False))
    logging.info("saved %d pages, %d errors", len(manifest["pages"]), len(manifest["errors"]))
    return 0 if manifest["pages"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
