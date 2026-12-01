import SwiftUI

/// Icon, colour and short label for the nine flohmarkt.at categories.
struct CategoryStyle {
    let icon: String
    let color: Color
    let shortName: String

    init(_ category: String?) {
        let name = (category ?? "").lowercased()
        switch true {
        case name.contains("kinder"):
            self.init(icon: "teddybear.fill", color: .purple, shortName: "Kinder")
        case name.contains("benefiz") || name.contains("pfarr"):
            self.init(icon: "heart.fill", color: .pink, shortName: "Benefiz")
        case name.contains("haus"):
            self.init(icon: "house.fill", color: .green, shortName: "Hausflohmarkt")
        case name.contains("sammler"):
            self.init(icon: "star.fill", color: .yellow, shortName: "Sammler")
        case name.contains("oldtimer"):
            self.init(icon: "car.fill", color: .blue, shortName: "Oldtimer")
        case name.contains("kunst") || name.contains("antik"):
            self.init(icon: "paintpalette.fill", color: .indigo, shortName: "Kunst & Antik")
        case name.contains("auktion"):
            self.init(icon: "hammer.fill", color: .brown, shortName: "Auktion")
        case name.contains("ausstellung"):
            self.init(icon: "building.columns.fill", color: .gray, shortName: "Ausstellung")
        default:
            self.init(icon: "tag.fill", color: .orange, shortName: "Flohmarkt")
        }
    }

    private init(icon: String, color: Color, shortName: String) {
        self.icon = icon
        self.color = color
        self.shortName = shortName
    }
}

struct CategoryBadge: View {
    let category: String?
    var size: CGFloat = 36

    var body: some View {
        let style = CategoryStyle(category)
        Image(systemName: style.icon)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(style.color.gradient, in: Circle())
            .accessibilityLabel(category ?? "Flohmarkt")
    }
}
