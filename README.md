# Flohmarkt

A reliable, map-first flea market calendar for Austria, built on the event
listings of [flohmarkt.at](https://www.flohmarkt.at/termine/).

flohmarkt.at has the most complete calendar of Austrian flea markets, but the
site is frequently unreachable and has no map. This project mirrors its event
calendar into a small JSON dataset whenever the site is up, and serves that
dataset to a native mobile app.

## How it fits together

```
flohmarkt.at ──(scheduled GitHub Action, retries through outages)──► scraper/
                                                                        │ parse, geocode, merge
                                                                        ▼
                                             `data` branch ──► GitHub Pages: events.json
                                                                        │
                                                                        ▼
                                                     iOS app (SwiftUI, offline cache)
```

| Path | What it is |
| --- | --- |
| `scraper/` | Python package that fetches and parses the calendar. Outage-tolerant: every request retries with backoff for up to several minutes, and a failed run never overwrites the last good dataset. |
| `.github/workflows/` | CI for the scraper and the app, the scheduled scrape, and the TestFlight upload. |
| `ios/` | SwiftUI app: calendar, map of today's markets near you, favourites. |

## Being a good citizen

The scraper identifies itself with a descriptive User-Agent, honours
`robots.txt`, waits between requests, runs only a few times a day, and links
every event back to its page on flohmarkt.at.

## Status

Work in progress — see open pull requests.
