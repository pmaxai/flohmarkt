from datetime import date
from pathlib import Path

import pytest

from flohmarkt_scraper.parse import (
    parse_date_range,
    parse_search_page,
    parse_simple_hours,
)

FIX = Path(__file__).parent / "fixtures"


def load(name: str) -> str:
    return (FIX / name).read_text(encoding="utf-8")


def test_parses_full_result_page():
    page = parse_search_page(load("search_all_p1.html"))
    assert len(page.rows) == 25
    assert page.has_next

    first = page.rows[0]
    assert first.title == "Flohmarkt Nachbarschaftszentrum 7"
    assert (first.start_date, first.end_date) == (date(2026, 12, 1), date(2026, 12, 3))
    assert first.hours == "DI & DO 10-12,13-17, MI 13-17 Uhr"
    assert (first.postal_code, first.city) == ("1070", "Wien")
    assert first.street == "Schottenfeldgasse 29, Eingang 2"
    assert first.details.startswith("Liebe Flohmarktbesucher*innen!")
    assert first.homepage == "https://nachbarschaftszentren.at/"


def test_never_extracts_contact_data():
    page = parse_search_page(load("search_all_p1.html"))
    for row in page.rows:
        blob = " ".join(filter(None, [row.title, row.details, row.street, row.hours]))
        assert "Telefon" not in blob and "Email-Adresse" not in blob


def test_every_row_has_required_fields():
    for name in ("search_all_p1.html", "search_all_p27.html", "search_kat4_p1.html"):
        page = parse_search_page(load(name))
        assert len(page.rows) == 25, name
        for row in page.rows:
            assert row.title and row.postal_code and row.city
            assert row.start_date <= row.end_date
            assert row.postal_code.isdigit() and len(row.postal_code) == 4


def test_last_page_has_no_next_link():
    page = parse_search_page(load("search_kat3_wien_last.html"))
    assert len(page.rows) == 3
    assert not page.has_next
    assert page.rows[0].title == "Riesen Kinderflohmarkt"
    assert page.rows[0].start_date == date(2027, 1, 17)


def test_empty_page():
    page = parse_search_page(load("search_empty.html"))
    assert page.rows == [] and not page.has_next


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("Mi 02.12.2026", (date(2026, 12, 2), date(2026, 12, 2))),
        ("Di 01.12 bis Do 03.12.2026", (date(2026, 12, 1), date(2026, 12, 3))),
        ("Mi 30.12 bis Fr 01.01.2027", (date(2026, 12, 30), date(2027, 1, 1))),
        ("Sa 05.12.2026 bis So 06.12.2026", (date(2026, 12, 5), date(2026, 12, 6))),
    ],
)
def test_parse_date_range(text, expected):
    assert parse_date_range(text) == expected


@pytest.mark.parametrize(
    ("hours", "expected"),
    [
        ("10-16:30 Uhr", ("10:00", "16:30")),
        ("9:30-17 Uhr", ("09:30", "17:00")),
        ("09-11:30 Uhr", ("09:00", "11:30")),
        ("8 bis 13 Uhr", ("08:00", "13:00")),
        ("DI & DO 10-12,13-17, MI 13-17 Uhr", (None, None)),
        ("siehe Info", (None, None)),
        (None, (None, None)),
    ],
)
def test_parse_simple_hours(hours, expected):
    assert parse_simple_hours(hours) == expected
