import Foundation
import Observation

/// All markets the app shows:
/// - approved organiser submissions (public, for everyone)
/// - the private flohmarkt.at dataset, only while the admin is signed in
///
/// Both are cached on the device so the app starts instantly and works offline.
@MainActor
@Observable
final class MarketStore {
    enum Status: Equatable {
        case idle
        case loading
        case failed(String)
    }

    private(set) var markets: [Market] = []
    private(set) var communityMarkets: [Market] = []
    private(set) var privateMarkets: [Market] = []
    /// When the flohmarkt.at dataset was last scraped (admin only).
    private(set) var privateGeneratedAt: Date?
    private(set) var lastRefresh: Date?
    private(set) var status: Status = .idle
    /// True once data came from the cache or the server (even if empty).
    private(set) var hasLoaded = false

    /// Admin preference: include the flohmarkt.at data when signed in.
    private(set) var showsPrivateData = true

    func setShowsPrivateData(_ value: Bool) {
        showsPrivateData = value
        defaults.set(value, forKey: Keys.showsPrivate)
        rebuild()
    }

    @ObservationIgnored let backend: SupabaseClient?
    /// Supplies the admin's access token; nil when nobody is signed in.
    @ObservationIgnored var adminToken: () async -> String? = { nil }
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let defaults: UserDefaults

    static let staleAfter: TimeInterval = 10 * 60

    private enum Keys {
        static let lastRefresh = "markets.lastRefresh"
        static let showsPrivate = "markets.showsPrivate"
    }

    private var communityCacheURL: URL { directory.appendingPathComponent("community.json") }
    private var privateCacheURL: URL { directory.appendingPathComponent("flohmarkt-at.json") }

    var isConfigured: Bool { backend != nil }

    init(
        backend: SupabaseClient?,
        cacheDirectory: URL? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.backend = backend
        self.defaults = defaults
        showsPrivateData = defaults.object(forKey: Keys.showsPrivate) as? Bool ?? true
        directory = cacheDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        lastRefresh = defaults.object(forKey: Keys.lastRefresh) as? Date
        loadCaches()
    }

    // MARK: Loading

    private func loadCaches() {
        if let data = try? Data(contentsOf: communityCacheURL),
           let cached = try? JSONDecoder().decode([Market].self, from: data) {
            communityMarkets = cached
            hasLoaded = true
        }
        if let data = try? Data(contentsOf: privateCacheURL), let dataset = try? Dataset.decode(data) {
            applyPrivate(dataset)
        }
        rebuild()
    }

    private func applyPrivate(_ dataset: Dataset) {
        privateMarkets = dataset.markets.map { market in
            var market = market
            market.source = Market.flohmarktAtSource
            return market
        }
        privateGeneratedAt = dataset.generatedAt
    }

    private func rebuild() {
        let all = communityMarkets + (showsPrivateData ? privateMarkets : [])
        markets = all.sorted {
            ($0.startDate, $0.startTime ?? "99", $0.title) < ($1.startDate, $1.startTime ?? "99", $1.title)
        }
    }

    func refreshIfStale() async {
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < Self.staleAfter, hasLoaded {
            return
        }
        await refresh()
    }

    func refresh() async {
        guard status != .loading else { return }
        guard let backend else {
            hasLoaded = true
            status = .failed("Die App ist nicht mit dem Server verbunden.")
            return
        }
        status = .loading
        var problems: [String] = []

        do {
            let rows = try await backend.fetchPublicMarkets()
            communityMarkets = rows.map(\.market)
            if let data = try? JSONEncoder().encode(communityMarkets) {
                try? data.write(to: communityCacheURL, options: .atomic)
            }
            lastRefresh = Date()
            defaults.set(lastRefresh, forKey: Keys.lastRefresh)
        } catch {
            problems.append(markets.isEmpty
                ? "Die Termine konnten nicht geladen werden. Bitte prüfe deine Internetverbindung."
                : "Aktualisierung fehlgeschlagen – du siehst die zuletzt geladenen Termine.")
        }

        if let token = await adminToken() {
            do {
                let data = try await backend.downloadPrivateDataset(token: token)
                let dataset = try Dataset.decode(data)
                applyPrivate(dataset)
                try? data.write(to: privateCacheURL, options: .atomic)
            } catch let error as SupabaseError where error.isNotFound {
                // No flohmarkt.at data stored yet.
            } catch {
                problems.append("flohmarkt.at-Daten konnten nicht geladen werden.")
            }
        }

        hasLoaded = true
        rebuild()
        status = problems.isEmpty ? .idle : .failed(problems.joined(separator: " "))
    }

    /// Called when the admin signs out: the private data must not stay on screen or disk.
    func clearPrivateData() {
        privateMarkets = []
        privateGeneratedAt = nil
        try? FileManager.default.removeItem(at: privateCacheURL)
        rebuild()
    }

    // MARK: Submissions

    func submit(_ payload: SubmissionPayload) async throws {
        guard let backend else {
            throw SupabaseError(status: 0, message: "Die App ist nicht mit dem Server verbunden.")
        }
        try await backend.submit(payload)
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
