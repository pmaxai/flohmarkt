import SwiftUI

/// About the app, entry point for organisers and for the admin.
struct InfoScreen: View {
    @Environment(MarketStore.self) private var store
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss

    @State private var showSubmit = false

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Flohmärkte in ganz Österreich – im Kalender, auf der Karte und als Favoriten. Die Termine tragen Veranstalter:innen selbst ein; jeder Eintrag wird vor der Veröffentlichung geprüft.")
                        .font(.subheadline)
                }

                Section {
                    Button {
                        showSubmit = true
                    } label: {
                        Label("Flohmarkt eintragen", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("Für Veranstalter:innen")
                } footer: {
                    Text("Kostenlos. Name und E-Mail werden nicht veröffentlicht.")
                }

                Section("Daten") {
                    if let lastRefresh = store.lastRefresh {
                        LabeledContent("Aktualisiert",
                                       value: lastRefresh.formatted(.relative(presentation: .named).locale(Day.locale)))
                    }
                    LabeledContent("Eingetragene Märkte", value: "\(store.communityMarkets.count)")
                    Text("Alle Angaben ohne Gewähr. Bitte prüfe kurzfristige Änderungen beim Veranstalter.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    NavigationLink {
                        AdminScreen()
                    } label: {
                        Label(auth.isSignedIn ? "Einreichungen prüfen" : "Anmelden",
                              systemImage: auth.isSignedIn ? "checklist" : "person.badge.key")
                    }
                } header: {
                    Text("Verwaltung")
                }

                Section {
                    LabeledContent("Version", value: version)
                }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            .sheet(isPresented: $showSubmit) {
                SubmitMarketView()
            }
        }
    }
}
