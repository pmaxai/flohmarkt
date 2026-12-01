import SwiftUI

@main
struct FlohmarktApp: App {
    @State private var store = MarketStore()
    @State private var favorites = FavoritesStore()
    @State private var location = LocationManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(favorites)
                .environment(location)
                .task {
                    favorites.update(from: store.markets)
                    await store.refreshIfStale()
                }
                .onChange(of: store.generatedAt) { _, _ in
                    favorites.update(from: store.markets)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task { await store.refreshIfStale() }
                    }
                }
        }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            CalendarScreen()
                .tabItem { Label("Kalender", systemImage: "calendar") }
            MapScreen()
                .tabItem { Label("Karte", systemImage: "map") }
            FavoritesScreen()
                .tabItem { Label("Favoriten", systemImage: "heart") }
        }
    }
}
