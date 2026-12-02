import XCTest
@testable import Flohmarkt

private let sampleJSON = """
{
  "schema": 1,
  "generated_at": "2026-12-01T19:23:00Z",
  "source": "https://www.flohmarkt.at/termine/",
  "range": {"from": "2026-12-01", "to": "2027-03-31"},
  "count": 3,
  "markets": [
    {"id": "aaa-2026-12-05", "series_id": "aaa", "title": "Flohmarkt Neubau", "category": "Flohmarkt",
     "start_date": "2026-12-05", "end_date": "2026-12-05", "hours": "8-14 Uhr",
     "start_time": "08:00", "end_time": "14:00", "street": "Neubaugasse 1", "postal_code": "1070",
     "city": "Wien", "state": "Wien", "lat": 48.2, "lon": 16.35, "geo_precision": "address",
     "details": "Alles Mögliche", "homepage": "https://example.org", "url": "https://www.flohmarkt.at/termine/suche.php?q=x"},
    {"id": "aaa-2026-12-12", "series_id": "aaa", "title": "Flohmarkt Neubau", "category": "Flohmarkt",
     "start_date": "2026-12-12", "end_date": "2026-12-12", "hours": "8-14 Uhr",
     "start_time": "08:00", "end_time": "14:00", "street": "Neubaugasse 1", "postal_code": "1070",
     "city": "Wien", "state": "Wien", "lat": 48.2, "lon": 16.35, "geo_precision": "address",
     "details": null, "homepage": null, "url": "https://www.flohmarkt.at/termine/suche.php?q=x"},
    {"id": "bbb-2026-11-30", "series_id": "bbb", "title": "Dauerflohmarkt", "category": null,
     "start_date": "2026-08-13", "end_date": "2026-12-31", "hours": "DI & DO 10-12, MI 13-17 Uhr",
     "start_time": null, "end_time": null, "street": null, "postal_code": "8010", "city": "Graz",
     "state": "Steiermark", "lat": null, "lon": null, "geo_precision": null,
     "details": null, "homepage": "kein link", "url": "https://www.flohmarkt.at/termine/suche.php?q=y"},
    {"id": "broken", "title": "missing required fields"}
  ]
}
"""

final class DatasetTests: XCTestCase {
    func testDecodesAndSkipsBrokenEntries() throws {
        let dataset = try Dataset.decode(Data(sampleJSON.utf8))
        XCTAssertEqual(dataset.schema, 1)
        XCTAssertEqual(dataset.markets.count, 3)
        XCTAssertEqual(dataset.generatedAt, ISO8601DateFormatter().date(from: "2026-12-01T19:23:00Z"))
    }

    func testRejectsUnknownSchema() {
        let json = #"{"schema": 2, "generated_at": "2026-12-01T19:23:00Z", "markets": []}"#
        XCTAssertThrowsError(try Dataset.decode(Data(json.utf8)))
    }

    func testMarketHelpers() throws {
        let markets = try Dataset.decode(Data(sampleJSON.utf8)).markets
        let first = markets[0]
        XCTAssertEqual(first.timeText, "08:00–14:00 Uhr")
        XCTAssertEqual(first.fullAddress, "Neubaugasse 1, 1070 Wien")
        XCTAssertNotNil(first.coordinate)
        XCTAssertFalse(first.isMultiDay)
        XCTAssertNotNil(first.homepageURL)
        XCTAssertTrue(first.matches(search: "neubau"))
        XCTAssertTrue(first.matches(search: "1070"))
        XCTAssertFalse(first.matches(search: "Graz"))

        let longRunning = markets[2]
        XCTAssertTrue(longRunning.isLongRunning)
        XCTAssertTrue(longRunning.isOn("2026-12-01"))
        XCTAssertFalse(longRunning.isOn("2027-01-01"))
        XCTAssertEqual(longRunning.timeText, "DI & DO 10-12, MI 13-17 Uhr")
        XCTAssertNil(longRunning.coordinate)
        XCTAssertNil(longRunning.homepageURL)
        XCTAssertEqual(longRunning.fullAddress, "8010 Graz")
    }
}

final class DayTests: XCTestCase {
    func testKeysUseViennaTime() {
        // 2026-12-01 23:30 UTC is already 2 December in Vienna.
        let date = ISO8601DateFormatter().date(from: "2026-12-01T23:30:00Z")!
        XCTAssertEqual(Day.key(for: date), "2026-12-02")
        XCTAssertEqual(Day.key(offset: 1, from: date), "2026-12-03")
    }

    func testSpanAndTitles() {
        XCTAssertEqual(Day.span(from: "2026-12-30", to: "2027-01-02"), 3)
        XCTAssertEqual(Day.sectionTitle(for: "2026-12-05", today: "2026-12-05"), "Heute")
        XCTAssertEqual(Day.sectionTitle(for: "2026-12-06", today: "2026-12-05"), "Morgen")
        XCTAssertTrue(Day.longTitle(for: "2026-12-05").contains("Samstag"))
    }

    func testDistanceFormat() {
        XCTAssertEqual(DistanceFormat.string(420), "400 m")
        XCTAssertEqual(DistanceFormat.string(2_345), "2,3 km")
        XCTAssertEqual(DistanceFormat.string(18_700), "19 km")
    }
}

@MainActor
final class StoreTests: XCTestCase {
    private func tempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func freshDefaults() -> UserDefaults {
        let name = "test-\(UUID().uuidString)"
        return UserDefaults(suiteName: name)!
    }

    func testLoadsFromCacheAndQueries() throws {
        let directory = tempDirectory()
        // The private flohmarkt.at dataset is cached as-is (only written while signed in).
        try Data(sampleJSON.utf8).write(to: directory.appendingPathComponent("flohmarkt-at.json"))
        let store = MarketStore(backend: nil, cacheDirectory: directory, defaults: freshDefaults())
        XCTAssertEqual(store.markets.count, 3)
        XCTAssertTrue(store.markets.allSatisfy { $0.source == Market.flohmarktAtSource })
        XCTAssertEqual(store.markets(on: "2026-12-05").map(\.id).sorted(), ["aaa-2026-12-05", "bbb-2026-11-30"])
        XCTAssertEqual(store.states, ["Steiermark", "Wien"])
        XCTAssertNotNil(store.privateGeneratedAt)

        store.setShowsPrivateData(false)
        XCTAssertTrue(store.markets.isEmpty)
        store.setShowsPrivateData(true)
        XCTAssertEqual(store.markets.count, 3)

        store.clearPrivateData()
        XCTAssertTrue(store.markets.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("flohmarkt-at.json").path))
    }

    func testFavoritesPersistPerSeries() throws {
        let defaults = freshDefaults()
        let markets = try Dataset.decode(Data(sampleJSON.utf8)).markets
        let favorites = FavoritesStore(defaults: defaults)
        XCTAssertTrue(favorites.isEmpty)
        favorites.toggle(markets[0])
        // Every date of the same market counts as favourite.
        XCTAssertTrue(favorites.isFavorite(markets[1]))
        XCTAssertFalse(favorites.isFavorite(markets[2]))

        let reloaded = FavoritesStore(defaults: defaults)
        XCTAssertTrue(reloaded.isFavorite(markets[0]))
        reloaded.toggle(markets[1])
        XCTAssertTrue(reloaded.isEmpty)
        XCTAssertTrue(FavoritesStore(defaults: defaults).isEmpty)
    }
}
