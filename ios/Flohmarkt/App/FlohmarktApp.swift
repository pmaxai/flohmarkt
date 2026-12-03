import SwiftUI

@main
struct FlohmarktApp: App {
    @State private var store: MarketStore
    @State private var auth: AuthStore
    @State private var favorites = FavoritesStore()
    @State private var location = LocationManager()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let backend = BackendConfig.current.map { SupabaseClient(config: $0) }
        let auth = AuthStore(backend: backend)
        let store = MarketStore(backend: backend)
        store.adminToken = { await auth.adminAccessToken() }
        _auth = State(initialValue: auth)
        _store = State(initialValue: store)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(auth)
                .environment(favorites)
                .environment(location)
                .task {
                    favorites.update(from: store.markets)
                    await store.refreshIfStale()
                    #if DEBUG
                    DemoSupport.addDemoFavorites(store: store, favorites: favorites)
                    #endif
                }
                .onChange(of: store.markets) { _, markets in
                    favorites.update(from: markets)
                }
                .onChange(of: auth.isSignedIn) { _, signedIn in
                    if signedIn {
                        Task { await store.refresh() }
                    } else {
                        store.clearPrivateData()
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task { await store.refreshIfStale() }
                    }
                }
        }
    }
}

enum AppTab: String {
    case calendar, map, favorites
}

struct RootView: View {
    /// `-initialTab map` as launch argument selects a tab (used for screenshots).
    @State private var tab = AppTab(rawValue: UserDefaults.standard.string(forKey: "initialTab") ?? "") ?? .calendar

    var body: some View {
        TabView(selection: $tab) {
            CalendarScreen()
                .tabItem { Label("Kalender", systemImage: "calendar") }
                .tag(AppTab.calendar)
            MapScreen()
                .tabItem { Label("Karte", systemImage: "map") }
                .tag(AppTab.map)
            FavoritesScreen()
                .tabItem { Label("Favoriten", systemImage: "heart") }
                .tag(AppTab.favorites)
        }
    }
}

#if DEBUG
/// Launch-argument hooks used by the screenshot workflow (debug builds only).
@MainActor
enum DemoSupport {
    static var openFirstMarket: Bool { UserDefaults.standard.bool(forKey: "openFirstMarket") }

    /// A representative market: located, described, coming up soon.
    static func showcaseMarket(in store: MarketStore) -> Market? {
        store.upcoming.first { $0.coordinate != nil && ($0.details?.count ?? 0) > 80 && !$0.isLongRunning }
    }

    static func addDemoFavorites(store: MarketStore, favorites: FavoritesStore) {
        guard UserDefaults.standard.bool(forKey: "demoFavorites"), favorites.isEmpty else { return }
        var seen = Set<String>()
        for market in store.upcoming where market.coordinate != nil && !seen.contains(market.seriesId) {
            seen.insert(market.seriesId)
            if store.occurrences(ofSeries: market.seriesId).count > 1 || seen.count <= 2 {
                favorites.toggle(market)
            }
            if seen.count >= 4 { break }
        }
    }
}
#endif
