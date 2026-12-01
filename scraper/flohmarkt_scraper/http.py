"""Polite, outage-tolerant HTTP fetching for flohmarkt.at.

flohmarkt.at regularly stops responding for a few minutes at a time. Every
request therefore retries with exponential backoff until a per-request wait
budget is used up, and the client keeps a minimum delay between requests so
we never add load while the site is struggling.
"""

from __future__ import annotations

import logging
import random
import time
import urllib.robotparser
from dataclasses import dataclass
from urllib.parse import urljoin, urlparse

import httpx

log = logging.getLogger(__name__)

DEFAULT_USER_AGENT = (
    "flohmarkt-app-scraper/0.1 (+https://github.com/pmaxai/flohmarkt; low-frequency calendar sync)"
)

RETRYABLE_STATUS = {408, 425, 429, 500, 502, 503, 504, 520, 521, 522, 523, 524}


class FetchError(RuntimeError):
    """Raised when a URL could not be fetched within the retry budget."""


class DisallowedByRobots(FetchError):
    """Raised when robots.txt forbids fetching a URL."""


@dataclass
class Page:
    url: str
    status: int
    content: bytes
    content_type: str
    encoding: str | None

    @property
    def text(self) -> str:
        return decode_html(self.content, self.encoding)


def decode_html(content: bytes, declared: str | None) -> str:
    """Decode HTML bytes, trusting UTF-8 first, then the declared charset."""
    for enc in ("utf-8", declared, "windows-1252"):
        if not enc:
            continue
        try:
            return content.decode(enc)
        except (LookupError, UnicodeDecodeError):
            continue
    return content.decode("utf-8", errors="replace")


class ResilientClient:
    def __init__(
        self,
        base_url: str = "https://www.flohmarkt.at/",
        *,
        user_agent: str = DEFAULT_USER_AGENT,
        min_delay: float = 2.0,
        timeout: float = 30.0,
        max_wait_per_request: float = 600.0,
        respect_robots: bool = True,
        transport: httpx.BaseTransport | None = None,
        sleep=time.sleep,
    ) -> None:
        self.base_url = base_url
        self.min_delay = min_delay
        self.max_wait_per_request = max_wait_per_request
        self._sleep = sleep
        self._last_request = 0.0
        self._client = httpx.Client(
            headers={
                "User-Agent": user_agent,
                "Accept": "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8",
                "Accept-Language": "de-AT,de;q=0.9,en;q=0.5",
            },
            timeout=timeout,
            follow_redirects=True,
            transport=transport,
        )
        self._robots: urllib.robotparser.RobotFileParser | None = None
        self._user_agent = user_agent
        if respect_robots:
            self._load_robots()

    # -- robots -----------------------------------------------------------
    def _load_robots(self) -> None:
        robots_url = urljoin(self.base_url, "/robots.txt")
        try:
            page = self._fetch_with_retries(robots_url, check_robots=False)
        except FetchError:
            log.warning("robots.txt unavailable; proceeding conservatively")
            return
        parser = urllib.robotparser.RobotFileParser()
        parser.parse(page.text.splitlines())
        self._robots = parser

    def allowed(self, url: str) -> bool:
        if self._robots is None:
            return True
        return self._robots.can_fetch(self._user_agent, url)

    # -- fetching ---------------------------------------------------------
    def get(self, url: str) -> Page:
        url = urljoin(self.base_url, url)
        return self._fetch_with_retries(url, check_robots=True)

    def _throttle(self) -> None:
        elapsed = time.monotonic() - self._last_request
        if elapsed < self.min_delay:
            self._sleep(self.min_delay - elapsed)
        self._last_request = time.monotonic()

    def _fetch_with_retries(self, url: str, *, check_robots: bool) -> Page:
        if urlparse(url).netloc != urlparse(self.base_url).netloc:
            raise FetchError(f"refusing to fetch off-site URL {url}")
        if check_robots and not self.allowed(url):
            raise DisallowedByRobots(url)

        waited = 0.0
        attempt = 0
        last_error = "unknown error"
        while True:
            attempt += 1
            self._throttle()
            try:
                resp = self._client.get(url)
            except httpx.HTTPError as exc:
                last_error = f"{type(exc).__name__}: {exc}"
            else:
                if resp.status_code < 400:
                    ctype = resp.headers.get("content-type", "")
                    return Page(
                        url=str(resp.url),
                        status=resp.status_code,
                        content=resp.content,
                        content_type=ctype,
                        encoding=resp.charset_encoding,
                    )
                if resp.status_code not in RETRYABLE_STATUS:
                    raise FetchError(f"{url}: HTTP {resp.status_code}")
                last_error = f"HTTP {resp.status_code}"

            # Exponential backoff with jitter: 5s, 10s, 20s, 40s, 60s, 60s, ...
            delay = min(60.0, 5.0 * 2 ** (attempt - 1)) * random.uniform(0.8, 1.2)
            if waited + delay > self.max_wait_per_request:
                raise FetchError(
                    f"{url}: gave up after {attempt} attempts / {waited:.0f}s ({last_error})"
                )
            log.info("%s failed (%s); retry %d in %.0fs", url, last_error, attempt, delay)
            self._sleep(delay)
            waited += delay

    def close(self) -> None:
        self._client.close()

    def __enter__(self) -> ResilientClient:
        return self

    def __exit__(self, *exc) -> None:
        self.close()
