import CoreLocation
import MapKit
import SwiftUI

/// "Flohmarkt eintragen": organisers submit a market; it goes live after review.
struct SubmitMarketView: View {
    @Environment(MarketStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @AppStorage("organizer.name") private var savedName = ""
    @AppStorage("organizer.email") private var savedEmail = ""

    @State private var draft = SubmissionDraft()
    @State private var checkingAddress = false
    @State private var addressMessage: String?
    @State private var showProblems = false
    @State private var sending = false
    @State private var sendError: String?
    @State private var sent = false

    var body: some View {
        NavigationStack {
            Group {
                if sent {
                    sentView
                } else {
                    form
                }
            }
            .navigationTitle("Flohmarkt eintragen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(sent ? "Fertig" : "Abbrechen") { dismiss() }
                }
            }
        }
        .onAppear {
            if draft.organizerName.isEmpty { draft.organizerName = savedName }
            if draft.organizerEmail.isEmpty { draft.organizerEmail = savedEmail }
        }
        .interactiveDismissDisabled(sending)
    }

    // MARK: Form

    private var form: some View {
        Form {
            Section {
                TextField("Name des Flohmarkts", text: $draft.title)
                    .textInputAutocapitalization(.sentences)
                Picker("Art", selection: $draft.category) {
                    ForEach(MarketCategory.allCases) { category in
                        Text(category.rawValue).tag(category)
                    }
                }
            } header: {
                Text("Veranstaltung")
            }

            Section("Termin") {
                DatePicker("Datum", selection: $draft.startDate, in: Date()..., displayedComponents: .date)
                Toggle("Mehrere Tage", isOn: $draft.isMultiDay.animation())
                if draft.isMultiDay {
                    DatePicker("Bis", selection: $draft.endDate, in: draft.startDate..., displayedComponents: .date)
                }
                Toggle("Uhrzeit angeben", isOn: $draft.hasTimes.animation())
                if draft.hasTimes {
                    DatePicker("Beginn", selection: $draft.startTime, displayedComponents: .hourAndMinute)
                    DatePicker("Ende", selection: $draft.endTime, displayedComponents: .hourAndMinute)
                }
                TextField("Hinweis zu Zeiten (optional)", text: $draft.hoursNote, axis: .vertical)
            }

            Section {
                TextField("Straße und Hausnummer", text: $draft.street)
                    .textContentType(.fullStreetAddress)
                HStack {
                    TextField("PLZ", text: $draft.postalCode)
                        .keyboardType(.numberPad)
                        .textContentType(.postalCode)
                        .frame(width: 70)
                    TextField("Ort", text: $draft.city)
                        .textContentType(.addressCity)
                }
                addressCheck
            } header: {
                Text("Ort")
            } footer: {
                Text("Mit geprüfter Adresse erscheint dein Flohmarkt auch auf der Karte.")
            }

            Section("Beschreibung (optional)") {
                TextField("Was gibt es? Indoor/Outdoor? Standplätze?", text: $draft.details, axis: .vertical)
                    .lineLimit(3...8)
                TextField("Website", text: $draft.homepage)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section {
                TextField("Dein Name", text: $draft.organizerName)
                    .textContentType(.name)
                TextField("E-Mail", text: $draft.organizerEmail)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Kontakt für Rückfragen")
            } footer: {
                Text("Name und E-Mail werden nicht veröffentlicht. Wir nutzen sie nur für Rückfragen zu diesem Eintrag und löschen sie spätestens 30 Tage nach dem Termin.")
            }

            Section {
                Toggle(isOn: $draft.consent) {
                    Text("Ich veranstalte diesen Flohmarkt oder bin dazu berechtigt, ihn einzutragen. Die Angaben (außer Name und E-Mail) dürfen in der App veröffentlicht werden.")
                        .font(.footnote)
                }
            }

            if showProblems {
                let problems = draft.problems()
                if !problems.isEmpty {
                    Section {
                        ForEach(problems, id: \.self) { problem in
                            Label(problem, systemImage: "exclamationmark.circle")
                                .foregroundStyle(.red)
                                .font(.footnote)
                        }
                    }
                }
            }

            if let sendError {
                Section {
                    Label(sendError, systemImage: "xmark.octagon")
                        .foregroundStyle(.red)
                        .font(.footnote)
                }
            }

            Section {
                Button {
                    Task { await send() }
                } label: {
                    HStack {
                        Spacer()
                        if sending { ProgressView().padding(.trailing, 6) }
                        Text("Zur Prüfung einreichen").bold()
                        Spacer()
                    }
                }
                .disabled(sending)
            } footer: {
                Text("Dein Eintrag wird geprüft und erscheint danach für alle in der App.")
            }
        }
        .onChange(of: draft.startDate) { _, newValue in
            if draft.endDate < newValue { draft.endDate = newValue }
        }
        // Dates and times are Austrian local time, whatever the device's time zone.
        .environment(\.timeZone, Day.timeZone)
        .environment(\.locale, Day.locale)
    }

    @ViewBuilder
    private var addressCheck: some View {
        if let location = draft.location {
            Map(initialPosition: .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: location.lat, longitude: location.lon),
                latitudinalMeters: 700, longitudinalMeters: 700
            )), interactionModes: []) {
                Marker(draft.title.isEmpty ? "Flohmarkt" : draft.title,
                       coordinate: CLLocationCoordinate2D(latitude: location.lat, longitude: location.lon))
            }
            .frame(height: 150)
            .listRowInsets(EdgeInsets())
            let region = location.state ?? "Österreich"
            Label("Adresse gefunden (\(region))", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.footnote)
        } else {
            Button {
                Task { await checkAddress() }
            } label: {
                HStack {
                    Label("Adresse auf der Karte prüfen", systemImage: "mappin.and.ellipse")
                    if checkingAddress { Spacer(); ProgressView() }
                }
            }
            .disabled(!draft.hasCompleteAddress || checkingAddress)
            if let addressMessage {
                Text(addressMessage)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var sentView: some View {
        ContentUnavailableView {
            Label("Danke!", systemImage: "checkmark.seal.fill")
        } description: {
            Text("„\(draft.title)“ wurde eingereicht. Nach der Prüfung erscheint der Flohmarkt in der App – meist innerhalb eines Tages.")
        } actions: {
            Button("Weiteren Flohmarkt eintragen") {
                let name = draft.organizerName
                let email = draft.organizerEmail
                draft = SubmissionDraft()
                draft.organizerName = name
                draft.organizerEmail = email
                showProblems = false
                sent = false
            }
        }
    }

    // MARK: Actions

    private func checkAddress() async {
        checkingAddress = true
        addressMessage = nil
        defer { checkingAddress = false }
        do {
            let placemarks = try await CLGeocoder().geocodeAddressString(
                draft.addressQuery, in: nil, preferredLocale: Locale(identifier: "de_AT")
            )
            guard let placemark = placemarks.first, let coordinate = placemark.location?.coordinate,
                  placemark.isoCountryCode == "AT"
            else {
                addressMessage = "Adresse in Österreich nicht gefunden – bitte Schreibweise prüfen. Du kannst auch ohne Kartenposition einreichen."
                return
            }
            draft.location = .init(lat: coordinate.latitude, lon: coordinate.longitude, state: placemark.administrativeArea)
        } catch {
            addressMessage = "Adresse nicht gefunden – bitte Schreibweise prüfen. Du kannst auch ohne Kartenposition einreichen."
        }
    }

    private func send() async {
        showProblems = true
        sendError = nil
        guard draft.problems().isEmpty else { return }
        if draft.location == nil && draft.hasCompleteAddress {
            await checkAddress()
        }
        sending = true
        defer { sending = false }
        do {
            try await store.submit(draft.payload())
            savedName = draft.organizerName
            savedEmail = draft.organizerEmail
            withAnimation { sent = true }
        } catch {
            sendError = (error as? LocalizedError)?.errorDescription
                ?? "Senden fehlgeschlagen. Bitte prüfe deine Internetverbindung und versuche es erneut."
        }
    }
}
