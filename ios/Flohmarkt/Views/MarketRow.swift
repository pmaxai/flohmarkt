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
                HStack(spacing: 10) {
                    if let time = market.timeText {
                        Label(time, systemImage: "clock")
                            .lineLimit(1)
                    }
                    if let distance {
                        Label(DistanceFormat.string(distance), systemImage: "location.fill")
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
