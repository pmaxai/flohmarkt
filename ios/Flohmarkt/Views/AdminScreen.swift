import SwiftUI

/// Sign-in for the admin, review of submissions, and the private flohmarkt.at data switch.
struct AdminScreen: View {
    @Environment(AuthStore.self) private var auth
    @Environment(MarketStore.self) private var store

    @State private var email = ""
    @State private var password = ""
    @State private var signingIn = false
    @State private var signInError: String?

    @State private var filter: SubmissionStatus = .pending
    @State private var submissions: [Submission] = []
    @State private var loading = false
    @State private var loadError: String?

    var body: some View {
        Group {
            if !auth.isSignedIn {
                signInForm
            } else if auth.isAdmin == true {
                reviewList
            } else if auth.isAdmin == false {
                noRightsView
            } else {
                ProgressView("Berechtigung wird geprüft …")
                    .task { _ = await auth.checkAdmin() }
            }
        }
        .navigationTitle("Verwaltung")
    }

    // MARK: Sign in

    private var signInForm: some View {
        Form {
            Section {
                TextField("E-Mail", text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Passwort", text: $password)
                    .textContentType(.password)
            } footer: {
                Text("Nur für die Verwaltung der App: Einreichungen prüfen und freigeben.")
            }
            if let signInError {
                Section {
                    Label(signInError, systemImage: "xmark.octagon")
                        .foregroundStyle(.red)
                        .font(.footnote)
                }
            }
            Section {
                Button {
                    Task { await signIn() }
                } label: {
                    HStack {
                        Spacer()
                        if signingIn { ProgressView().padding(.trailing, 6) }
                        Text("Anmelden").bold()
                        Spacer()
                    }
                }
                .disabled(email.isEmpty || password.isEmpty || signingIn)
            }
        }
    }

    private func signIn() async {
        signingIn = true
        signInError = nil
        defer { signingIn = false }
        do {
            try await auth.signIn(email: email, password: password)
            password = ""
            await store.refresh()
            await load()
        } catch let error as SupabaseError where error.status == 400 {
            signInError = "E-Mail oder Passwort ist falsch."
        } catch {
            signInError = (error as? LocalizedError)?.errorDescription ?? "Anmeldung fehlgeschlagen."
        }
    }

    private var noRightsView: some View {
        ContentUnavailableView {
            Label("Keine Verwaltungsrechte", systemImage: "person.crop.circle.badge.xmark")
        } description: {
            Text("Das Konto \(auth.email ?? "") darf keine Einreichungen prüfen. Melde dich mit dem Verwaltungskonto an.")
        } actions: {
            Button("Abmelden") {
                Task {
                    await auth.signOut()
                    store.clearPrivateData()
                }
            }
            .buttonStyle(.borderedProminent)
        }
    }

    // MARK: Review

    private var reviewList: some View {
        List {
            Section {
                Picker("Status", selection: $filter) {
                    ForEach(SubmissionStatus.allCases) { status in
                        Text(status.title).tag(status)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            Section {
                if loading && submissions.isEmpty {
                    ProgressView()
                } else if let loadError {
                    Label(loadError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                } else if submissions.isEmpty {
                    Text(filter == .pending ? "Keine offenen Einreichungen." : "Keine Einträge.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(submissions) { submission in
                        // A view-based link like the one that opened this screen:
                        // mixing it with value-based links made the review screen
                        // pop straight back.
                        NavigationLink {
                            SubmissionReviewView(submission: submission) {
                                await load()
                                await store.refresh()
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(submission.title).font(.headline)
                                Text(submission.market.dateText)
                                    .font(.subheadline)
                                    .foregroundStyle(.tint)
                                Text(submission.market.fullAddress)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            } header: {
                Text("Einreichungen")
            }

            Section {
                Toggle("flohmarkt.at-Daten anzeigen", isOn: Binding(
                    get: { store.showsPrivateData },
                    set: { store.setShowsPrivateData($0) }
                ))
                if let generated = store.privateGeneratedAt {
                    LabeledContent("Stand", value: generated.formatted(.relative(presentation: .named).locale(Day.locale)))
                    LabeledContent("Termine", value: "\(store.privateMarkets.count)")
                } else {
                    Text("Noch keine flohmarkt.at-Daten geladen.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Private Daten")
            } footer: {
                Text("Nur für dich sichtbar, solange du angemeldet bist. Nicht zur Veröffentlichung bestimmt.")
            }

            Section {
                if let email = auth.email {
                    LabeledContent("Angemeldet als", value: email)
                }
                Button("Abmelden", role: .destructive) {
                    Task {
                        await auth.signOut()
                        store.clearPrivateData()
                        submissions = []
                    }
                }
            }
        }
        .refreshable { await load() }
        .task(id: filter) { await load() }
    }

    private func load() async {
        #if DEBUG
        if DemoSupport.isDemoAdmin {
            submissions = DemoSupport.demoSubmissions.filter { $0.status == filter.rawValue }
            return
        }
        #endif
        guard let backend = auth.backend else { return }
        guard let token = await auth.validAccessToken() else {
            loadError = "Bitte erneut anmelden."
            return
        }
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            submissions = try await backend.fetchSubmissions(status: filter, token: token)
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? "Laden fehlgeschlagen."
        }
    }
}

/// Full details of a submission incl. organiser contact; approve, reject or delete.
struct SubmissionReviewView: View {
    let submission: Submission
    let onChange: () async -> Void

    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss

    @State private var working = false
    @State private var errorMessage: String?
    @State private var showReject = false
    @State private var showDelete = false
    @State private var rejectNote = ""

    var body: some View {
        let market = submission.market
        List {
            Section {
                LabeledContent("Status", value: SubmissionStatus(rawValue: submission.status)?.title ?? submission.status)
                LabeledContent("Art", value: market.category ?? "–")
                LabeledContent("Termin", value: market.dateText)
                if let time = market.timeText { LabeledContent("Zeit", value: time) }
                LabeledContent("Adresse", value: market.fullAddress)
                LabeledContent("Bundesland", value: market.state ?? "–")
                LabeledContent("Karte", value: market.coordinate == nil ? "keine Position" : "Position vorhanden")
            } header: {
                Text(submission.title)
            }

            if let details = market.details {
                Section("Beschreibung") { Text(details) }
            }
            if let homepage = market.homepageURL {
                Section("Website") { Link(homepage.absoluteString, destination: homepage) }
            }

            Section("Kontakt (nicht öffentlich)") {
                LabeledContent("Name", value: submission.organizerName)
                if let mail = URL(string: "mailto:\(submission.organizerEmail)") {
                    Link(submission.organizerEmail, destination: mail)
                } else {
                    Text(submission.organizerEmail)
                }
            }

            if let note = submission.reviewNote, !note.isEmpty {
                Section("Notiz") { Text(note) }
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "xmark.octagon").foregroundStyle(.red)
                }
            }

            Section {
                if submission.status != SubmissionStatus.approved.rawValue {
                    Button {
                        Task { await review(.approved, note: nil) }
                    } label: {
                        Label("Freigeben", systemImage: "checkmark.circle.fill")
                    }
                    .tint(.green)
                }
                if submission.status != SubmissionStatus.rejected.rawValue {
                    Button {
                        showReject = true
                    } label: {
                        Label(submission.status == SubmissionStatus.approved.rawValue ? "Zurückziehen" : "Ablehnen",
                              systemImage: "xmark.circle")
                    }
                    .tint(.orange)
                }
                Button(role: .destructive) {
                    showDelete = true
                } label: {
                    Label("Löschen", systemImage: "trash")
                }
            }
            .disabled(working)
        }
        .navigationTitle("Prüfen")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Ablehnen", isPresented: $showReject) {
            TextField("Grund (optional, intern)", text: $rejectNote)
            Button("Ablehnen", role: .destructive) {
                Task { await review(.rejected, note: rejectNote) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Der Eintrag wird nicht (mehr) angezeigt und nach 30 Tagen gelöscht.")
        }
        .confirmationDialog("Eintrag endgültig löschen?", isPresented: $showDelete, titleVisibility: .visible) {
            Button("Löschen", role: .destructive) {
                Task { await delete() }
            }
        }
    }

    private func review(_ status: SubmissionStatus, note: String?) async {
        await perform { backend, token in
            try await backend.review(id: submission.id, status: status, note: note, token: token)
        }
    }

    private func delete() async {
        await perform { backend, token in
            try await backend.deleteSubmission(id: submission.id, token: token)
        }
    }

    private func perform(_ action: (SupabaseClient, String) async throws -> Void) async {
        guard let backend = auth.backend, let token = await auth.validAccessToken() else {
            errorMessage = "Bitte erneut anmelden."
            return
        }
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            try await action(backend, token)
            await onChange()
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Aktion fehlgeschlagen."
        }
    }
}
