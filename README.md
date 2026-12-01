# Flohmarkt

A reliable, map-first flea market calendar for Austria, built on the event
listings of [flohmarkt.at](https://www.flohmarkt.at/termine/).

flohmarkt.at has the most complete calendar of Austrian flea markets, but the
site is frequently unreachable and has no map. This project mirrors its event
calendar into a small JSON dataset whenever the site is up, and serves that
dataset to a native iOS app (Android to follow).

## How it fits together

```
flohmarkt.at ──(GitHub Action, 4× a day, retries through outages)──► scraper/
                                                                        │ parse, geocode, merge
                                                                        ▼
                                  `data` branch: events.json ──► iOS app (SwiftUI, offline cache)
```

| Path | What it is |
| --- | --- |
| `scraper/` | Python package that reads flohmarkt.at's calendar search (next 120 days), geocodes addresses with OpenStreetMap Nominatim and writes `events.json`. Every request retries for up to 10 minutes; if the site stays down, the published data is left untouched. |
| `ios/` | SwiftUI app (iOS 17+): calendar, map of today's markets near you, favourites. |
| `docs/data-format.md` | The dataset format. |
| `.github/workflows/` | Scraper CI, the scheduled *Update dataset* job, iOS CI, the TestFlight upload, simulator screenshots, and the fixture fetcher used to develop the parser. |

Dataset: <https://raw.githubusercontent.com/pmaxai/flohmarkt/data/events.json>

## Development

**Scraper**

```sh
cd scraper
pip install -e ".[dev]"
pytest
flohmarkt-scrape --out /tmp/data          # needs network access to flohmarkt.at
```

**iOS app** — the Xcode project is generated from `ios/project.yml`:

```sh
brew install xcodegen
cd ios && xcodegen generate && open Flohmarkt.xcodeproj
```

## Releasing to TestFlight

The *TestFlight* workflow archives the app on a macOS runner and uploads it to
App Store Connect with an API key (Xcode's cloud-managed signing — no
certificates or provisioning profiles live in this repo). One-time setup:

1. **API key** — App Store Connect → Users and Access → Integrations → App Store
   Connect API → Team Keys → *Generate API Key* with access **Admin**. Download
   the `.p8` file (possible only once) and note the *Key ID* and *Issuer ID*.
2. **Bundle ID** — developer.apple.com → Certificates, Identifiers & Profiles →
   Identifiers → *+* → App IDs → App → explicit Bundle ID `com.antalyse.flohmarkt`.
3. **App record** — App Store Connect → Apps → *+* → New App: platform iOS,
   primary language German, bundle ID `com.antalyse.flohmarkt`
   (current record: name *Flohmarkt Österreich*, SKU `flohmarkt-ios`).
4. **Repository secrets** — GitHub → Settings → Secrets and variables → Actions:

   | Secret | Value |
   | --- | --- |
   | `APPLE_TEAM_ID` | Team ID (developer.apple.com → Membership details) |
   | `ASC_KEY_ID` | Key ID from step 1 |
   | `ASC_ISSUER_ID` | Issuer ID from step 1 |
   | `ASC_PRIVATE_KEY` | Full contents of the `.p8` file |

Then run *Actions → TestFlight → Run workflow*. Each run uploads a new build
(build number = workflow run number) with a snapshot of the current dataset
bundled for offline first launch.

## Being a good citizen

The scraper identifies itself with a descriptive User-Agent, honours
`robots.txt`, waits between requests, runs a few times a day, and links every
event back to flohmarkt.at. Organiser names and contact details are not
collected. Geocoding follows the Nominatim usage policy (≤ 1 request/s,
cached results).
