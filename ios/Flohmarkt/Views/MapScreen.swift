import MapKit
import SwiftUI

/// Map of the markets on a chosen day (today by default) around the user.
struct MapScreen: View {
    @Environment(MarketStore.self) private var store
    @Environment(LocationManager.self) private var location
    @Environment(\.openURL) private var openURL

    /// `-mapDayOffset 4` as launch argument preselects a day (used for screenshots).
    @State private var dayOffset = min(max(UserDefaults.standard.integer(forKey: "mapDayOffset"), 0), 6)
    @State private var position: MapCameraPosition = .region(MapScreen.austria)
    @State private var selectedID: String?
    @State private var showList = false
    @State private var centeredOnUser = false
    @State private var path = NavigationPath()

    static let austria = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 47.6, longitude: 13.6),
        span: MKCoordinateSpan(latitudeDelta: 4.2, longitudeDelta: 9.5)
    )

    private var day: String { Day.key(offset: dayOffset) }

    /// Markets on the selected day, nearest first when the location is known.
    private var dayMarkets: [Market] {
        let markets = store.markets(on: day)
        guard location.location != nil else { return markets }
        return markets.sorted {
            (location.distance(to: $0) ?? .greatestFiniteMagnitude)
                < (location.distance(to: $1) ?? .greatestFiniteMagnitude)
        }
    }

    private var selected: Market? {
        guard let selectedID else { return nil }
        return store.markets.first { $0.id == selectedID }
    }

    var body: some View {
        NavigationStack(path: $path) {
            let markets = dayMarkets
            let pins = markets.compactMap(MapPin.init)
            Map(position: $position, selection: $selectedID) {
                UserAnnotation()
                ForEach(pins) { pin in
                    Marker(pin.title, systemImage: pin.style.icon, coordinate: pin.coordinate)
                        .tint(pin.style.color)
                        .tag(pin.id)
                }
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .safeAreaInset(edge: .top) {
                DayPicker(offset: $dayOffset)
            }
            .safeAreaInset(edge: .bottom) {
                bottomPanel(markets: markets)
            }
            .navigationTitle("Karte")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Market.self) { MarketDetailView(market: $0) }
            .sheet(isPresented: $showList) {
                NearbyList(day: day, markets: markets) { market in
                    showList = false
                    path.append(market)
                }
                .presentationDetents([.medium, .large])
            }
            .onAppear { location.start() }
            .onDisappear { location.stop() }
            .onChange(of: location.location) { _, newLocation in
                guard let newLocation, !centeredOnUser else { return }
                centeredOnUser = true
                withAnimation {
                    position = .region(MKCoordinateRegion(
                        center: newLocation.coordinate,
                        latitudinalMeters: 40_000,
                        longitudinalMeters: 40_000
                    ))
                }
            }
            .onChange(of: dayOffset) { _, _ in selectedID = nil }
        }
    }

    @ViewBuilder
    private func bottomPanel(markets: [Market]) -> some View {
        VStack(spacing: 8) {
            if location.isDenied {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Label("Standort freigeben, um Entfernungen zu sehen", systemImage: "location.slash")
                        .font(.footnote)
                }
            }
            if let selected {
                NavigationLink(value: selected) {
                    MarketRow(market: selected, distance: location.distance(to: selected))
                        .foregroundStyle(.primary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
            Button {
                showList = true
            } label: {
                Label(summary(count: markets.count), systemImage: "list.bullet")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(markets.isEmpty)
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private func summary(count: Int) -> String {
        let when = dayOffset == 0 ? "heute" : dayOffset == 1 ? "morgen" : "am \(Day.shortTitle(for: day))"
        switch count {
        case 0: return "Keine Flohmärkte \(when)"
        case 1: return "1 Flohmarkt \(when)"
        default: return "\(count) Flohmärkte \(when)"
        }
    }
}

struct MapPin: Identifiable {
    let id: String
    let title: String
    let coordinate: CLLocationCoordinate2D
    let style: CategoryStyle

    init?(_ market: Market) {
        guard let coordinate = market.coordinate else { return nil }
        id = market.id
        title = market.title
        self.coordinate = coordinate
        style = CategoryStyle(market.category)
    }
}

/// Horizontal chips for the next 7 days.
struct DayPicker: View {
    @Binding var offset: Int

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(0..<7, id: \.self) { index in
                    let key = Day.key(offset: index)
                    let label = Day.chipLabel(for: key)
                    let isSelected = index == offset
                    Button {
                        offset = index
                    } label: {
                        VStack(spacing: 1) {
                            Text(index == 0 ? "Heute" : index == 1 ? "Morgen" : label.weekday)
                                .font(.caption.weight(.semibold))
                            Text(label.date)
                                .font(.caption2)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .background(
                            isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Material.regularMaterial),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }
}

/// Sheet listing the day's markets, nearest first.
struct NearbyList: View {
    let day: String
    let markets: [Market]
    let onSelect: (Market) -> Void

    @Environment(LocationManager.self) private var location

    var body: some View {
        NavigationStack {
            List(markets) { market in
                Button {
                    onSelect(market)
                } label: {
                    MarketRow(market: market, distance: location.distance(to: market))
                        .foregroundStyle(.primary)
                }
            }
            .listStyle(.plain)
            .navigationTitle(Day.sectionTitle(for: day))
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
