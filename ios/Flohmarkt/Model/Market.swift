import CoreLocation
import Foundation

/// One occurrence of a flea market, as published in `events.json` (schema 1).
struct Market: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let seriesId: String
    let title: String
    let category: String?
    /// Local dates (Europe/Vienna) in `yyyy-MM-dd` format.
    let startDate: String
    let endDate: String
    let hours: String?
    let startTime: String?
    let endTime: String?
    let street: String?
    let postalCode: String?
    let city: String?
    let state: String?
    let lat: Double?
    let lon: Double?
    let geoPrecision: String?
    let details: String?
    let homepage: String?
    /// Listing on flohmarkt.at (only for markets from that source).
    let url: String?
    /// "organizer" for approved submissions; nil / "flohmarkt.at" for the private dataset.
    var source: String? = nil
}

extension Market {
    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lon else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var location: CLLocation? {
        guard let lat, let lon else { return nil }
        return CLLocation(latitude: lat, longitude: lon)
    }

    var listingURL: URL? { url.flatMap { URL(string: $0) } }

    var isFromOrganizer: Bool { source == Market.organizerSource }
    static let organizerSource = "organizer"
    static let flohmarktAtSource = "flohmarkt.at"

    var homepageURL: URL? {
        guard let homepage, homepage.hasPrefix("http") else { return nil }
        return URL(string: homepage)
    }

    /// "1070 Wien"
    var placeLine: String {
        [postalCode, city].compactMap { $0 }.joined(separator: " ")
    }

    /// "Schottenfeldgasse 29, 1070 Wien"
    var fullAddress: String {
        [street, placeLine].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// "08:00–14:00 Uhr" when the hours are a single range, otherwise the published text.
    var timeText: String? {
        if let startTime, let endTime { return "\(startTime)–\(endTime) Uhr" }
        return hours
    }

    var isMultiDay: Bool { startDate != endDate }

    /// Markets listed for more than a week (permanent markets, shops with opening hours).
    var isLongRunning: Bool { Day.span(from: startDate, to: endDate) > 7 }

    func isOn(_ day: String) -> Bool { startDate <= day && day <= endDate }

    /// "Samstag, 5. Dezember" or "Fr., 4.12. – So., 6.12."
    var dateText: String {
        if !isMultiDay { return Day.longTitle(for: startDate) }
        return "\(Day.shortTitle(for: startDate)) – \(Day.shortTitle(for: endDate))"
    }

    func matches(search text: String) -> Bool {
        guard !text.isEmpty else { return true }
        return [title, city, street, postalCode, category]
            .compactMap { $0 }
            .contains { $0.localizedStandardContains(text) }
    }
}

/// The published dataset. Markets that fail to decode are skipped instead of
/// invalidating the whole file.
struct Dataset: Decodable {
    let schema: Int
    let generatedAt: Date
    let markets: [Market]

    private enum CodingKeys: String, CodingKey {
        case schema, generatedAt, markets
    }

    init(schema: Int, generatedAt: Date, markets: [Market]) {
        self.schema = schema
        self.generatedAt = generatedAt
        self.markets = markets
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decode(Int.self, forKey: .schema)
        generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        var list = try container.nestedUnkeyedContainer(forKey: .markets)
        var markets: [Market] = []
        while !list.isAtEnd {
            if let market = try? list.decode(Market.self) {
                markets.append(market)
            } else {
                _ = try? list.decode(Skip.self)
            }
        }
        self.markets = markets
    }

    static func decode(_ data: Data) throws -> Dataset {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        let dataset = try decoder.decode(Dataset.self, from: data)
        guard dataset.schema == 1 else { throw DatasetError.unsupportedSchema(dataset.schema) }
        return dataset
    }

    private struct Skip: Decodable {}
}

enum DatasetError: Error {
    case unsupportedSchema(Int)
}
