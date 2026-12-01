import SwiftUI

struct FavoritesScreen: View {
    @Environment(MarketStore.self) private var store
    @Environment(FavoritesStore.self) private var favorites

    private struct Entry: Identifiable {
        let id: String // series id
        let next: Market? // nearest upcoming date, if any
        let snapshot: Market
        let upcomingCount: Int
    }

    private var entries: [Entry] {
        favorites.snapshots.map { seriesId, snapshot in
            let upcoming = store.occurrences(ofSeries: seriesId)
            return Entry(id: seriesId, next: upcoming.first, snapshot: snapshot, upcomingCount: upcoming.count)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if favorites.isEmpty {
                    ContentUnavailableView(
                        "Noch keine Favoriten",
                        systemImage: "heart",
                        description: Text("Tippe bei einem Flohmarkt auf das Herz, um ihn hier zu sammeln. Bei regelmäßigen Märkten siehst du dann immer den nächsten Termin.")
                    )
                } else {
                    list
                }
            }
            .navigationTitle("Favoriten")
            .navigationDestination(for: Market.self) { MarketDetailView(market: $0) }
        }
    }

    private var list: some View {
        let all = entries
        let upcoming = all.filter { $0.next != nil }
            .sorted { ($0.next!.startDate, $0.next!.title) < ($1.next!.startDate, $1.next!.title) }
        let past = all.filter { $0.next == nil }
            .sorted { $0.snapshot.title.localizedCompare($1.snapshot.title) == .orderedAscending }
        return List {
            if !upcoming.isEmpty {
                Section("Demnächst") {
                    ForEach(upcoming) { entry in
                        NavigationLink(value: entry.next!) {
                            VStack(alignment: .leading, spacing: 4) {
                                MarketRow(market: entry.next!, showsDate: true)
                                if entry.upcomingCount > 1 {
                                    Text(entry.upcomingCount == 2
                                        ? "+ 1 weiterer Termin"
                                        : "+ \(entry.upcomingCount - 1) weitere Termine")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .padding(.leading, 48)
                                }
                            }
                        }
                    }
                    .onDelete { offsets in
                        offsets.map { upcoming[$0].id }.forEach(favorites.remove(seriesId:))
                    }
                }
            }
            if !past.isEmpty {
                Section {
                    ForEach(past) { entry in
                        MarketRow(market: entry.snapshot, showsDate: true)
                            .opacity(0.6)
                    }
                    .onDelete { offsets in
                        offsets.map { past[$0].id }.forEach(favorites.remove(seriesId:))
                    }
                } header: {
                    Text("Derzeit keine Termine")
                } footer: {
                    Text("Sobald einer dieser Märkte wieder eingetragen wird, erscheint er oben.")
                }
            }
        }
    }
}
