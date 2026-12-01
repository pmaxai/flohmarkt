import CoreLocation
import SwiftUI

struct MarketRow: View {
    let market: Market
    var distance: CLLocationDistance?
    var showsDate = false

    @Environment(FavoritesStore.self) private var favorites

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CategoryBadge(category: market.category)
            VStack(alignment: .leading, spacing: 3) {
                Text(market.title)
                    .font(.headline)
                    .lineLimit(2)
                if showsDate || market.isMultiDay {
                    Text(market.dateText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.tint)
                }
                Text(market.fullAddress)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 12) {
                    if let time = market.timeText {
                        IconText(icon: "clock", text: time)
                    }
                    if let distance {
                        IconText(icon: "location.fill", text: DistanceFormat.string(distance))
                            .fixedSize()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if favorites.isFavorite(market) {
                Image(systemName: "heart.fill")
                    .foregroundStyle(.pink)
                    .accessibilityLabel("Favorit")
            }
        }
        .padding(.vertical, 2)
    }
}

/// Compact icon + text (List rows would otherwise align Label icons in a wide column).
private struct IconText: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .imageScale(.small)
            Text(text)
                .lineLimit(1)
        }
    }
}
