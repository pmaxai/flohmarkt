import Foundation
import Observation

/// Favourite markets, stored on the device. A favourite covers every date of a
/// recurring market (keyed by series id). A snapshot of the market is kept so
/// favourites remain visible after the market has disappeared from the dataset.
@MainActor
@Observable
final class FavoritesStore {
    private(set) var snapshots: [String: Market] = [:]

    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "favorites.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let markets = try? JSONDecoder().decode([Market].self, from: data) {
            snapshots = Dictionary(markets.map { ($0.seriesId, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }

    var isEmpty: Bool { snapshots.isEmpty }

    func isFavorite(_ market: Market) -> Bool {
        snapshots[market.seriesId] != nil
    }

    func toggle(_ market: Market) {
        if isFavorite(market) {
            snapshots[market.seriesId] = nil
        } else {
            snapshots[market.seriesId] = market
        }
        save()
    }

    func remove(seriesId: String) {
        snapshots[seriesId] = nil
        save()
    }

    /// Keep snapshots in sync with the newest data for each favourite.
    func update(from markets: [Market]) {
        var changed = false
        for market in markets where snapshots[market.seriesId] != nil {
            if let current = snapshots[market.seriesId], current.startDate < market.startDate,
               current.endDate >= Day.today {
                continue // keep the nearest upcoming date
            }
            if snapshots[market.seriesId] != market {
                snapshots[market.seriesId] = market
                changed = true
            }
        }
        if changed { save() }
    }

    private func save() {
        let markets = Array(snapshots.values)
        if let data = try? JSONEncoder().encode(markets) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
