import Foundation
import Observation

/// Loads the dataset: instantly from the on-device cache (or the snapshot bundled
/// with the app), then refreshes from the network when it is stale.
@MainActor
@Observable
final class MarketStore {
    enum Status: Equatable {
        case idle
        case loading
        case failed(String)
    }

    private(set) var markets: [Market] = []
    /// When the data was last scraped from flohmarkt.at.
    private(set) var generatedAt: Date?
    private(set) var status: Status = .idle

    nonisolated static let defaultSources: [URL] = [
        URL(string: "https://raw.githubusercontent.com/pmaxai/flohmarkt/data/events.json")!,
    ]
    static let staleAfter: TimeInterval = 30 * 60

    @ObservationIgnored private let sources: [URL]
    @ObservationIgnored private let cacheURL: URL
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var lastCheck: Date?

    private enum Keys {
        static let etag = "dataset.etag"
        static let lastCheck = "dataset.lastCheck"
    }

    init(
        sources: [URL] = MarketStore.defaultSources,
        cacheDirectory: URL? = nil,
        session: URLSession = .shared,
        defaults: UserDefaults = .standard,
        bundle: Bundle = .main
    ) {
        self.sources = sources
        self.session = session
        self.defaults = defaults
        let directory = cacheDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        cacheURL = directory.appendingPathComponent("events.json")
        lastCheck = defaults.object(forKey: Keys.lastCheck) as? Date
        loadCached(bundle: bundle)
    }

    // MARK: Loading

    private func loadCached(bundle: Bundle) {
        if let data = try? Data(contentsOf: cacheURL), let dataset = try? Dataset.decode(data) {
            apply(dataset)
        } else if let url = bundle.url(forResource: "seed-events", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let dataset = try? Dataset.decode(data) {
            apply(dataset)
        }
    }

    private func apply(_ dataset: Dataset) {
        markets = dataset.markets.sorted {
            ($0.startDate, $0.startTime ?? "99", $0.title) < ($1.startDate, $1.startTime ?? "99", $1.title)
        }
        generatedAt = dataset.generatedAt
    }

    func refreshIfStale() async {
        if let lastCheck, Date().timeIntervalSince(lastCheck) < Self.staleAfter, !markets.isEmpty {
            return
        }
        await refresh()
    }

    func refresh() async {
        guard status != .loading else { return }
        status = .loading
        var lastError: Error?
        for source in sources {
            do {
                try await fetch(from: source)
                lastCheck = Date()
                defaults.set(lastCheck, forKey: Keys.lastCheck)
                status = .idle
                return
            } catch {
                lastError = error
            }
        }
        status = .failed(
            markets.isEmpty
                ? "Die Termine konnten nicht geladen werden. Bitte prüfe deine Internetverbindung."
                : "Aktualisierung fehlgeschlagen – du siehst die zuletzt geladenen Termine."
        )
        _ = lastError
    }

    private func fetch(from source: URL) async throws {
        var request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        if !markets.isEmpty, let etag = defaults.string(forKey: Keys.etag) {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch http.statusCode {
        case 304:
            return
        case 200..<300:
            let dataset = try Dataset.decode(data)
            apply(dataset)
            try? data.write(to: cacheURL, options: .atomic)
            defaults.set(http.value(forHTTPHeaderField: "ETag"), forKey: Keys.etag)
        default:
            throw URLError(.badServerResponse)
        }
    }

    // MARK: Queries

    /// Markets that have not ended yet.
    var upcoming: [Market] {
        let today = Day.today
        return markets.filter { $0.endDate >= today }
    }

    func markets(on day: String) -> [Market] {
        markets.filter { $0.isOn(day) }
    }

    /// Upcoming dates of the same market (recurring markets share a series id).
    func occurrences(ofSeries seriesId: String) -> [Market] {
        let today = Day.today
        return markets.filter { $0.seriesId == seriesId && $0.endDate >= today }
    }

    var states: [String] {
        Array(Set(markets.compactMap(\.state))).sorted()
    }

    var categories: [String] {
        Array(Set(markets.compactMap(\.category))).sorted()
    }
}
