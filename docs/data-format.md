# flohmarkt.at dataset (private)

`events.json` is regenerated four times a day from the event calendar of
[flohmarkt.at](https://www.flohmarkt.at/termine/) by the *Update dataset*
workflow. It is for personal use only and is **not published**: it lives in the
private Supabase storage bucket (`private/flohmarkt-at/events.json`), which only
the admin account can read (the app shows it after the admin signs in).

## Format (schema 1)

```jsonc
{
  "schema": 1,
  "generated_at": "2026-12-01T19:23:00Z",   // last successful scrape (UTC)
  "source": "https://www.flohmarkt.at/termine/",
  "attribution": "Termine: flohmarkt.at – alle Angaben ohne Gewähr",
  "range": { "from": "2026-12-01", "to": "2027-03-31" },
  "count": 750,
  "markets": [
    {
      "id": "3f2a9c1b7d4e-2026-12-01",   // unique per occurrence
      "series_id": "3f2a9c1b7d4e",        // same for every date of a recurring market
      "title": "Flohmarkt Nachbarschaftszentrum 7",
      "category": "Flohmarkt",            // one of the 9 flohmarkt.at categories
      "start_date": "2026-12-01",         // local dates, Europe/Vienna
      "end_date": "2026-12-03",
      "hours": "DI & DO 10-12,13-17, MI 13-17 Uhr",  // as published
      "start_time": null,                 // "HH:MM" when hours is a single range
      "end_time": null,
      "street": "Schottenfeldgasse 29, Eingang 2",
      "postal_code": "1070",
      "city": "Wien",
      "state": "Wien",
      "lat": 48.2019, "lon": 16.3443,     // null if not geocoded yet
      "geo_precision": "address",         // "address" | "locality" | null
      "details": "Liebe Flohmarktbesucher*innen! …",
      "homepage": "https://nachbarschaftszentren.at/",
      "url": "https://www.flohmarkt.at/termine/suche.php?…"  // the listing on flohmarkt.at
    }
  ]
}
```

Organiser names and contact details (phone, e-mail) are intentionally not
included. Coordinates come from OpenStreetMap Nominatim (© OpenStreetMap
contributors, ODbL); `geocode-cache.json` caches those lookups.
