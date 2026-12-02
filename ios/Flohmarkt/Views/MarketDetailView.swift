import MapKit
import SwiftUI

struct MarketDetailView: View {
    let market: Market

    @Environment(MarketStore.self) private var store
    @Environment(FavoritesStore.self) private var favorites
    @Environment(LocationManager.self) private var location
    @Environment(\.openURL) private var openURL

    private var otherDates: [Market] {
        store.occurrences(ofSeries: market.seriesId).filter { $0.id != market.id }
    }

    var body: some View {
        List {
            Section {
                header
                Label(market.dateText, systemImage: "calendar")
                if let time = market.timeText {
                    Label(time, systemImage: "clock")
                }
            }

            Section("Ort") {
                VStack(alignment: .leading, spacing: 2) {
                    if let street = market.street { Text(street) }
                    Text(market.placeLine).foregroundStyle(.secondary)
                    if let distance = location.distance(to: market) {
                        Text("\(DistanceFormat.string(distance)) entfernt")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if let coordinate = market.coordinate {
                    Map(initialPosition: .region(MKCoordinateRegion(
                        center: coordinate,
                        latitudinalMeters: market.geoPrecision == "address" ? 800 : 5_000,
                        longitudinalMeters: market.geoPrecision == "address" ? 800 : 5_000
                    )), interactionModes: []) {
                        Marker(market.title, coordinate: coordinate)
                            .tint(CategoryStyle(market.category).color)
                    }
                    .frame(height: 180)
                    .listRowInsets(EdgeInsets())
                    if market.geoPrecision == "locality" {
                        Text("Ungefähre Lage – die genaue Adresse konnte nicht verortet werden.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Button {
                    openDirections()
                } label: {
                    Label("Route in Karten", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                }
            }

            if let details = market.details, !details.isEmpty {
                Section("Beschreibung") {
                    Text(details)
                        .textSelection(.enabled)
                }
            }

            if !otherDates.isEmpty {
                Section("Weitere Termine") {
                    ForEach(otherDates.prefix(12)) { occurrence in
                        NavigationLink(value: occurrence) {
                            VStack(alignment: .leading) {
                                Text(occurrence.dateText)
                                if let time = occurrence.timeText {
                                    Text(time).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            Section {
                if let homepage = market.homepageURL {
                    Link(destination: homepage) {
                        Label("Website des Veranstalters", systemImage: "globe")
                    }
                }
                if let listing = market.listingURL {
                    Link(destination: listing) {
                        Label("Eintrag auf flohmarkt.at", systemImage: "safari")
                    }
                }
            } footer: {
                if market.isFromOrganizer {
                    Text("Eingetragen vom Veranstalter. Alle Angaben ohne Gewähr.")
                } else {
                    Text("Quelle: flohmarkt.at – nur für dich sichtbar, nicht zur Veröffentlichung. Alle Angaben ohne Gewähr.")
                }
            }
        }
        .navigationTitle(market.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if market.isFromOrganizer {
                    ShareLink(item: shareText, subject: Text(market.title))
                } else if let listing = market.listingURL {
                    ShareLink(item: listing, subject: Text(market.title), message: Text(shareText))
                }
                Button {
                    favorites.toggle(market)
                } label: {
                    Image(systemName: favorites.isFavorite(market) ? "heart.fill" : "heart")
                }
                .tint(.pink)
                .accessibilityLabel(favorites.isFavorite(market) ? "Aus Favoriten entfernen" : "Zu Favoriten")
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            CategoryBadge(category: market.category, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(market.category ?? "Flohmarkt")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(CategoryStyle(market.category).color)
                    .textCase(.uppercase)
                Text(market.title)
                    .font(.title3.bold())
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private var shareText: String {
        "\(market.title) – \(market.dateText), \(market.fullAddress)"
    }

    private func openDirections() {
        var components = URLComponents(string: "https://maps.apple.com/")!
        if let coordinate = market.coordinate, market.geoPrecision == "address" {
            components.queryItems = [
                URLQueryItem(name: "daddr", value: "\(coordinate.latitude),\(coordinate.longitude)"),
                URLQueryItem(name: "q", value: market.title),
            ]
        } else {
            components.queryItems = [URLQueryItem(name: "daddr", value: market.fullAddress + ", Österreich")]
        }
        if let url = components.url { openURL(url) }
    }
}
