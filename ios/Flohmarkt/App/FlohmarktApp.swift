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
        let auth = Self.makeAuth(backend: backend)
        let store = MarketStore(backend: backend)
        store.adminToken = { await auth.adminAccessToken() }
        _auth = State(initialValue: auth)
        _store = State(initialValue: store)
    }

    private static func makeAuth(backend: SupabaseClient?) -> AuthStore {
        #if DEBUG
        if DemoSupport.isDemoAdmin { return DemoSupport.makeDemoAuth() }
        #endif
        return AuthStore(backend: backend)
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

    // MARK: Offline admin for UI tests (`-demoAdmin YES`)

    static var isDemoAdmin: Bool { UserDefaults.standard.bool(forKey: "demoAdmin") }

    private struct DemoSessionStorage: SessionStorage {
        func load() -> AuthSession? {
            AuthSession(accessToken: "demo", refreshToken: "demo", expiresAt: .distantFuture,
                        email: "admin@example.org")
        }
        func save(_ session: AuthSession?) {}
    }

    static func makeDemoAuth() -> AuthStore {
        let auth = AuthStore(backend: nil, storage: DemoSessionStorage())
        auth.markAsAdminForDemo()
        return auth
    }

    static let demoSubmissions: [Submission] = {
        let json = """
        [{"id": "00000000-0000-0000-0000-000000000001", "status": "pending",
          "created_at": "2026-12-03T10:00:00+00:00", "title": "Hofflohmarkt Neubau",
          "category": "Haus- & Wohnungsflohmarkt", "start_date": "2026-12-12", "end_date": "2026-12-12",
          "start_time": "09:00:00", "end_time": "14:00:00", "street": "Neubaugasse 1",
          "postal_code": "1070", "city": "Wien", "state": "Wien", "lat": 48.2, "lon": 16.35,
          "details": "Bücher, Geschirr und Kinderkleidung.", "homepage": null,
          "organizer_name": "Max Muster", "organizer_email": "max@example.org", "review_note": null},
         {"id": "00000000-0000-0000-0000-000000000002", "status": "pending",
          "created_at": "2026-12-03T10:05:00+00:00", "title": "Pfarrflohmarkt Mödling",
          "category": "Benefiz-, Vereins- & Pfarrflohmarkt", "start_date": "2026-12-13",
          "end_date": "2026-12-13", "street": "Kirchengasse 2", "postal_code": "2340",
          "city": "Mödling", "organizer_name": "Pfarre", "organizer_email": "pfarre@example.org"}]
        """
        return (try? SupabaseClient.decoder.decode([Submission].self, from: Data(json.utf8))) ?? []
    }()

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
