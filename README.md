# Flohmarkt Österreich

A map-first flea market calendar for Austria. Organisers enter their markets
directly in the app; after approval they appear in the calendar, on the map
and can be saved as favourites. iOS first, Android to follow.

## How it fits together

```
Organiser ──(app: "Flohmarkt eintragen")──► Supabase: submissions (pending)
                                                │  admin approves in the app
                                                ▼
                                   public_markets view ──► iOS app (everyone)

flohmarkt.at ──(GitHub Action, 4× a day)──► private Supabase bucket ──► iOS app (admin only)
```

| Path | What it is |
| --- | --- |
| `ios/` | SwiftUI app (iOS 17+): calendar, map of today's markets near you, favourites, submission form, admin review. |
| `backend/` | Supabase schema (`migrations/`), access-rule tests, and `manage.py` for setup via the Management API. See [docs/backend.md](docs/backend.md). |
| `scraper/` | Personal-use scraper for flohmarkt.at's calendar. Its output is stored only in the private bucket and shown only to the signed-in admin; it is not published. See [docs/data-format.md](docs/data-format.md). |
| `.github/workflows/` | CI for app, backend and scraper; *Supabase setup*; scheduled *Update dataset*; *TestFlight* upload; simulator *Screenshots*. |

## Development

**iOS app** — the Xcode project is generated from `ios/project.yml`:

```sh
brew install xcodegen
cd ios && xcodegen generate && open Flohmarkt.xcodeproj
```

To talk to Supabase from a local build, set the build settings
`SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` (Supabase → Settings → API Keys).
Without them the app runs but shows no data.

**Backend**

```sh
cd backend
pip install httpx pytest ruff && pytest
```

**Scraper**

```sh
cd scraper
pip install -e ".[dev]" && pytest
```

## Releasing to TestFlight

The *TestFlight* workflow archives the app on a macOS runner, injects the
Supabase URL and publishable key, and uploads it to App Store Connect with an
API key (Xcode's cloud-managed signing — no certificates in this repo).

Repository secrets:

| Secret | Value |
| --- | --- |
| `APPLE_TEAM_ID` | Team ID (developer.apple.com → Membership details) |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | App Store Connect API key (role *Admin*) |
| `ASC_PRIVATE_KEY` | contents of the `.p8` file |
| `SUPABASE_ACCESS_TOKEN`, `SUPABASE_PROJECT_REF`, `ADMIN_EMAIL` | see [docs/backend.md](docs/backend.md) |

App Store Connect record: *Flohmarkt Österreich*, bundle ID
`com.antalyse.flohmarkt`, SKU `flohmarkt-ios`. Run *Actions → TestFlight →
Run workflow*; if arm64 macOS runners are congested, pick `macos-26-intel`.
