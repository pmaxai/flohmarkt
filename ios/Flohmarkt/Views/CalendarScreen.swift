import SwiftUI

struct CalendarScreen: View {
    @Environment(MarketStore.self) private var store
    @AppStorage("filter.state") private var stateFilter = ""
    @AppStorage("filter.category") private var categoryFilter = ""
    @State private var searchText = ""
    @State private var path = NavigationPath()
    @State private var showInfo = false
    @State private var showSubmit = false

    private struct DaySection: Identifiable {
        let id: String
        let title: String
        let markets: [Market]
    }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("Flohmärkte")
                .searchable(text: $searchText, prompt: "Name, Ort oder PLZ")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showInfo = true
                        } label: {
                            Label("Info", systemImage: "info.circle")
                        }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        filterMenu
                        Button {
                            showSubmit = true
                        } label: {
                            Label("Flohmarkt eintragen", systemImage: "plus")
                        }
                    }
                }
                .refreshable { await store.refresh() }
                .sheet(isPresented: $showInfo) { InfoScreen() }
                .sheet(isPresented: $showSubmit) { SubmitMarketView() }
                .navigationDestination(for: Market.self) { MarketDetailView(market: $0) }
                #if DEBUG
                .onAppear {
                    // `-presentSheet submit|info` (screenshot workflow)
                    switch UserDefaults.standard.string(forKey: "presentSheet") {
                    case "submit": showSubmit = true
                    case "info": showInfo = true
                    default: break
                    }
                }
                .task(id: store.markets.count) {
                    if DemoSupport.openFirstMarket, path.isEmpty,
                       let market = DemoSupport.showcaseMarket(in: store) {
                        path.append(market)
                    }
                }
                #endif
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if store.markets.isEmpty && !store.hasLoaded {
            LoadingOrErrorView()
        } else if store.upcoming.isEmpty {
            ContentUnavailableView {
                Label("Noch keine Flohmärkte", systemImage: "tag")
            } description: {
                if case .failed(let message) = store.status {
                    Text(message)
                } else {
                    Text("Veranstalter:innen können ihren Flohmarkt hier kostenlos eintragen.")
                }
            } actions: {
                Button("Flohmarkt eintragen") { showSubmit = true }
                    .buttonStyle(.borderedProminent)
                if case .failed = store.status {
                    Button("Erneut versuchen") { Task { await store.refresh() } }
                }
            }
        } else {
            let sections = self.sections
            if sections.isEmpty {
                if searchText.isEmpty {
                    ContentUnavailableView(
                        "Keine Termine",
                        systemImage: "calendar.badge.exclamationmark",
                        description: Text("Für diese Filter gibt es keine kommenden Flohmärkte.")
                    )
                } else {
                    ContentUnavailableView.search(text: searchText)
                }
            } else {
                List {
                    if case .failed(let message) = store.status {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.markets) { market in
                                NavigationLink(value: market) {
                                    MarketRow(market: market, showsDate: section.id == "ongoing")
                                }
                            }
                        } header: {
                            Text(section.title)
                        }
                    }
                    Section {
                        DataFooter()
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private var filterActive: Bool { !stateFilter.isEmpty || !categoryFilter.isEmpty }

    private var filterMenu: some View {
        Menu {
            Picker("Bundesland", selection: $stateFilter) {
                Text("Ganz Österreich").tag("")
                ForEach(store.states, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            Picker("Art", selection: $categoryFilter) {
                Text("Alle Arten").tag("")
                ForEach(store.categories, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            if filterActive {
                Button("Filter zurücksetzen", role: .destructive) {
                    stateFilter = ""
                    categoryFilter = ""
                }
            }
        } label: {
            Label(
                "Filter",
                systemImage: filterActive
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
    }

    // MARK: Grouping

    private var filtered: [Market] {
        store.upcoming.filter { market in
            (stateFilter.isEmpty || market.state == stateFilter)
                && (categoryFilter.isEmpty || market.category == categoryFilter)
                && market.matches(search: searchText)
        }
    }

    /// One section per day. Markets that already started are listed under today;
    /// markets running for more than a week get their own section at the end.
    private var sections: [DaySection] {
        let today = Day.today
        var byDay: [String: [Market]] = [:]
        var ongoing: [Market] = []
        for market in filtered {
            if market.isLongRunning {
                ongoing.append(market)
            } else {
                byDay[max(market.startDate, today), default: []].append(market)
            }
        }
        var result = byDay.keys.sorted().map { day in
            // Markets starting that day first (by start time), then ones that started earlier.
            let markets = (byDay[day] ?? []).sorted {
                ($0.startDate < day ? 1 : 0, $0.startTime ?? "99", $0.title)
                    < ($1.startDate < day ? 1 : 0, $1.startTime ?? "99", $1.title)
            }
            return DaySection(id: day, title: Day.sectionTitle(for: day, today: today), markets: markets)
        }
        if !ongoing.isEmpty {
            result.append(DaySection(id: "ongoing", title: "Dauerflohmärkte & längere Märkte", markets: ongoing))
        }
        return result
    }
}

struct LoadingOrErrorView: View {
    @Environment(MarketStore.self) private var store

    var body: some View {
        switch store.status {
        case .failed(let message):
            ContentUnavailableView {
                Label("Keine Verbindung", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Erneut versuchen") { Task { await store.refresh() } }
                    .buttonStyle(.borderedProminent)
            }
        default:
            ProgressView("Termine werden geladen …")
        }
    }
}

struct DataFooter: View {
    @Environment(MarketStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let lastRefresh = store.lastRefresh {
                Text("Aktualisiert: \(lastRefresh.formatted(.relative(presentation: .named).locale(Day.locale)))")
            }
            Text("Von Veranstalter:innen eingetragen – alle Angaben ohne Gewähr.")
            if store.showsPrivateData && !store.privateMarkets.isEmpty {
                Text("Inkl. flohmarkt.at-Daten – nur für dich sichtbar.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowSeparator(.hidden)
    }
}
