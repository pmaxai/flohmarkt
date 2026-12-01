"""Parse flohmarkt.at calendar search results (/termine/suche.php).

Each result page is a table with one row per event occurrence:

    Datum | Uhrzeit | Art der Veranstaltung | PLZ | Ort | Adresse

followed by hidden ``div#in{N}fohidden`` blocks holding the organiser,
description and homepage of row N. Contact details (phone, e-mail) and
organiser names are deliberately not extracted: they are often private
persons and are not needed by the app.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from datetime import date

from bs4 import BeautifulSoup, NavigableString, Tag

PAGE_SIZE = 25

CATEGORIES: dict[int, str] = {
    1: "Flohmarkt",
    2: "Benefiz-, Vereins- & Pfarrflohmarkt",
    3: "Kinderflohmarkt & Kindersachen-Börse",
    4: "Haus- & Wohnungsflohmarkt",
    5: "Sammlerbörse",
    6: "Oldtimerveranstaltung",
    7: "Kunst- & Antiquitätenmesse",
    8: "Auktion",
    9: "Ausstellung",
}

_DATE_RE = re.compile(r"(\d{1,2})\.(\d{1,2})\.?(\d{4})?")
_SIMPLE_TIME_RE = re.compile(
    r"^(?:ab\s+)?(\d{1,2})(?:[:.](\d{2}))?\s*(?:-|–|bis)\s*(\d{1,2})(?:[:.](\d{2}))?\s*(?:uhr)?$",
    re.I,
)
_WS_RE = re.compile(r"\s+")


@dataclass
class Row:
    """One occurrence as listed in the search results."""

    title: str
    start_date: date
    end_date: date
    hours: str | None
    postal_code: str | None
    city: str | None
    street: str | None
    details: str | None = None
    homepage: str | None = None
    categories: set[str] = field(default_factory=set)

    @property
    def key(self) -> tuple:
        """Identity of the occurrence across search passes."""
        return (
            norm(self.title),
            self.postal_code,
            norm(self.street or ""),
            self.start_date,
            self.end_date,
        )


@dataclass
class ResultPage:
    rows: list[Row]
    has_next: bool


def norm(s: str) -> str:
    return _WS_RE.sub(" ", s).strip().casefold()


def clean(s: str | None) -> str | None:
    if s is None:
        return None
    s = _WS_RE.sub(" ", s.replace("\xa0", " ")).strip(" ,")
    return s or None


def parse_date_range(text: str) -> tuple[date, date]:
    """Parse 'Mi 02.12.2026' or 'Di 01.12 bis Do 03.12.2026' (also across years)."""
    parts = _DATE_RE.findall(text)
    if not parts:
        raise ValueError(f"no date in {text!r}")
    end_d, end_m, end_y = parts[-1]
    if not end_y:
        raise ValueError(f"no year in {text!r}")
    end = date(int(end_y), int(end_m), int(end_d))
    start_d, start_m, start_y = parts[0]
    if start_y:
        start = date(int(start_y), int(start_m), int(start_d))
    else:
        start = date(end.year, int(start_m), int(start_d))
        if start > end:  # e.g. 30.12 bis 02.01.2027
            start = date(end.year - 1, int(start_m), int(start_d))
    return start, end


def parse_simple_hours(hours: str | None) -> tuple[str | None, str | None]:
    """'10-16:30 Uhr' -> ('10:00', '16:30'); anything more complex -> (None, None)."""
    if not hours:
        return None, None
    m = _SIMPLE_TIME_RE.match(hours.strip())
    if not m:
        return None, None
    h1, m1, h2, m2 = m.groups()
    if int(h1) > 24 or int(h2) > 24:
        return None, None
    return f"{int(h1):02d}:{m1 or '00'}", f"{int(h2):02d}:{m2 or '00'}"


def _cell_text(td: Tag) -> str | None:
    return clean(td.get_text(" ", strip=True))


def _hidden_info(soup: BeautifulSoup, n: str) -> tuple[str | None, str | None]:
    div = soup.find("div", id=f"in{n}fohidden")
    if div is None:
        return None, None
    details = homepage = None
    for b in div.find_all("b"):
        label = b.get_text(strip=True).rstrip(":").casefold()
        if label == "beschreibung":
            chunks: list[str] = []
            for sib in b.next_siblings:
                if isinstance(sib, Tag) and sib.name == "b":
                    break
                if isinstance(sib, Tag) and sib.name == "br":
                    chunks.append("\n")
                elif isinstance(sib, NavigableString):
                    chunks.append(str(sib))
                elif isinstance(sib, Tag):
                    chunks.append(sib.get_text(" "))
            text = "".join(chunks)
            lines = [clean(line) for line in text.split("\n")]
            paragraphs = "\n".join(line or "" for line in lines).strip()
            details = re.sub(r"\n{3,}", "\n\n", paragraphs) or None
        elif label == "homepage":
            a = b.find_next("a")
            if a and a.get("href", "").startswith("http"):
                homepage = a["href"].strip()
    if details and len(details) > 2000:
        details = details[:1997].rstrip() + "…"
    return details, homepage


def parse_search_page(html: str) -> ResultPage:
    soup = BeautifulSoup(html, "lxml")
    rows: list[Row] = []
    for icon in soup.find_all("span", id=re.compile(r"^info_\d+_icon$")):
        n = icon["id"].split("_")[1]
        tr = icon.find_parent("tr")
        tds = tr.find_all("td", recursive=False) if tr else []
        if len(tds) < 6:
            continue
        title = clean(icon.get_text(" ", strip=True))
        date_text = tds[0].get_text(" ", strip=True)
        try:
            start, end = parse_date_range(date_text)
        except ValueError:
            continue
        if not title:
            continue
        details, homepage = _hidden_info(soup, n)
        hours_lines = [clean(s) for s in tds[1].stripped_strings]
        hours = clean(", ".join(h for h in hours_lines if h))
        rows.append(
            Row(
                title=title,
                start_date=start,
                end_date=end,
                hours=hours,
                postal_code=_cell_text(tds[3]),
                city=_cell_text(tds[4]),
                street=_cell_text(tds[5]),
                details=details,
                homepage=homepage,
            )
        )
    has_next = any(
        "start=" in (a.get("href") or "") and "nächsten" in a.get_text().casefold()
        for a in soup.find_all("a")
    )
    return ResultPage(rows=rows, has_next=has_next)
