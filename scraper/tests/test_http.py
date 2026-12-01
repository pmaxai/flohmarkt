import httpx
import pytest

from flohmarkt_scraper.http import (
    DisallowedByRobots,
    FetchError,
    ResilientClient,
    decode_html,
)

ROBOTS = "User-agent: *\nDisallow: /flohmaerkte/wien/veranstaltung/19242\n"


def make_client(handler, **kw):
    sleeps: list[float] = []
    client = ResilientClient(
        transport=httpx.MockTransport(handler),
        min_delay=0,
        sleep=sleeps.append,
        **kw,
    )
    return client, sleeps


def test_retries_through_an_outage_then_succeeds():
    calls = {"n": 0}

    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/robots.txt":
            return httpx.Response(200, text=ROBOTS)
        calls["n"] += 1
        if calls["n"] < 4:
            raise httpx.ConnectTimeout("down", request=request)
        return httpx.Response(200, text="<html>ok</html>")

    client, sleeps = make_client(handler)
    page = client.get("/termine/")
    assert page.text == "<html>ok</html>"
    assert calls["n"] == 4
    assert len(sleeps) == 3 and sleeps[0] < sleeps[1] < sleeps[2]


def test_gives_up_after_wait_budget():
    def handler(request):
        if request.url.path == "/robots.txt":
            return httpx.Response(200, text=ROBOTS)
        return httpx.Response(503)

    client, sleeps = make_client(handler, max_wait_per_request=60)
    with pytest.raises(FetchError):
        client.get("/termine/")
    assert sum(sleeps) <= 60


def test_non_retryable_status_fails_fast():
    def handler(request):
        if request.url.path == "/robots.txt":
            return httpx.Response(200, text=ROBOTS)
        return httpx.Response(404)

    client, sleeps = make_client(handler)
    with pytest.raises(FetchError):
        client.get("/missing")
    assert sleeps == []


def test_respects_robots_txt():
    def handler(request):
        if request.url.path == "/robots.txt":
            return httpx.Response(200, text=ROBOTS)
        return httpx.Response(200, text="x")

    client, _ = make_client(handler)
    with pytest.raises(DisallowedByRobots):
        client.get("/flohmaerkte/wien/veranstaltung/19242")
    assert client.get("/flohmaerkte/wien/veranstaltung/1").text == "x"


def test_refuses_off_site_urls():
    client, _ = make_client(lambda r: httpx.Response(200, text=""), respect_robots=False)
    with pytest.raises(FetchError):
        client.get("https://example.com/")


def test_decode_html_falls_back_to_windows_1252():
    assert decode_html("Flohmarkt Straße".encode("cp1252"), None) == "Flohmarkt Straße"
    assert decode_html("Größe".encode(), "iso-8859-1") == "Größe"
