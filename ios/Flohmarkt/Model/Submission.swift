import Foundation

/// The nine categories; raw values match the database check constraint.
enum MarketCategory: String, CaseIterable, Identifiable, Sendable {
    case flohmarkt = "Flohmarkt"
    case benefiz = "Benefiz-, Vereins- & Pfarrflohmarkt"
    case kinder = "Kinderflohmarkt & Kindersachen-Börse"
    case haus = "Haus- & Wohnungsflohmarkt"
    case sammler = "Sammlerbörse"
    case oldtimer = "Oldtimerveranstaltung"
    case kunst = "Kunst- & Antiquitätenmesse"
    case auktion = "Auktion"
    case ausstellung = "Ausstellung"

    var id: String { rawValue }
}

enum SubmissionStatus: String, CaseIterable, Identifiable, Sendable {
    case pending, approved, rejected

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pending: "Offen"
        case .approved: "Freigegeben"
        case .rejected: "Abgelehnt"
        }
    }
}

/// Row of the public `public_markets` view (approved submissions).
struct PublicMarketRow: Decodable, Sendable {
    let id: String
    let title: String
    let category: String?
    let startDate: String
    let endDate: String
    let startTime: String?
    let endTime: String?
    let hoursNote: String?
    let street: String?
    let postalCode: String?
    let city: String?
    let state: String?
    let lat: Double?
    let lon: Double?
    let details: String?
    let homepage: String?

    var market: Market {
        Market(
            id: "sub-\(id)",
            seriesId: "sub-\(id)",
            title: title,
            category: category,
            startDate: startDate,
            endDate: endDate,
            hours: hoursNote?.isEmpty == false ? hoursNote : nil,
            startTime: startTime.map { String($0.prefix(5)) },
            endTime: endTime.map { String($0.prefix(5)) },
            street: street,
            postalCode: postalCode,
            city: city,
            state: state,
            lat: lat,
            lon: lon,
            geoPrecision: lat != nil ? "address" : nil,
            details: details,
            homepage: homepage,
            url: nil,
            source: Market.organizerSource
        )
    }
}

/// A submission as the admin sees it (includes organiser contact).
struct Submission: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let status: String
    let createdAt: String?
    let title: String
    let category: String?
    let startDate: String
    let endDate: String
    let startTime: String?
    let endTime: String?
    let hoursNote: String?
    let street: String?
    let postalCode: String?
    let city: String?
    let state: String?
    let lat: Double?
    let lon: Double?
    let details: String?
    let homepage: String?
    let organizerName: String
    let organizerEmail: String
    let reviewNote: String?

    /// Shown with the same views as published markets.
    var market: Market {
        PublicMarketRow(
            id: id, title: title, category: category, startDate: startDate, endDate: endDate,
            startTime: startTime, endTime: endTime, hoursNote: hoursNote, street: street,
            postalCode: postalCode, city: city, state: state, lat: lat, lon: lon,
            details: details, homepage: homepage
        ).market
    }
}

/// Body of a new submission; property names map to columns via snake_case.
struct SubmissionPayload: Encodable, Equatable, Sendable {
    let title: String
    let category: String
    let startDate: String
    let endDate: String
    let startTime: String?
    let endTime: String?
    let hoursNote: String?
    let street: String
    let postalCode: String
    let city: String
    let state: String?
    let lat: Double?
    let lon: Double?
    let details: String?
    let homepage: String?
    let organizerName: String
    let organizerEmail: String
}

/// Form state for "Flohmarkt eintragen", with the same rules the database enforces.
struct SubmissionDraft: Equatable {
    struct CheckedLocation: Equatable {
        let lat: Double
        let lon: Double
        let state: String?
    }

    var title = ""
    var category: MarketCategory = .flohmarkt
    var startDate: Date
    var isMultiDay = false
    var endDate: Date
    var hasTimes = true
    var startTime: Date
    var endTime: Date
    var hoursNote = ""
    var street = "" { didSet { if street != oldValue { location = nil } } }
    var postalCode = "" { didSet { if postalCode != oldValue { location = nil } } }
    var city = "" { didSet { if city != oldValue { location = nil } } }
    var location: CheckedLocation?
    var details = ""
    var homepage = ""
    var organizerName = ""
    var organizerEmail = ""
    var consent = false

    static let states = [
        "Wien", "Niederösterreich", "Oberösterreich", "Salzburg", "Tirol",
        "Vorarlberg", "Kärnten", "Steiermark", "Burgenland",
    ]

    init(now: Date = Date()) {
        let calendar = Day.calendar
        let saturday = calendar.nextDate(
            after: now, matching: DateComponents(weekday: 7), matchingPolicy: .nextTime
        ) ?? now
        let day = calendar.startOfDay(for: saturday)
        startDate = day
        endDate = day
        startTime = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day) ?? day
        endTime = calendar.date(bySettingHour: 14, minute: 0, second: 0, of: day) ?? day
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func timeString(_ date: Date) -> String {
        let parts = Day.calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    var startKey: String { Day.key(for: startDate) }
    var endKey: String { isMultiDay ? Day.key(for: endDate) : startKey }

    /// "www.example.at" → "https://www.example.at"; nil when empty.
    var normalizedHomepage: String? {
        let text = trimmed(homepage)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") ? text : "https://\(text)"
    }

    var addressQuery: String {
        "\(trimmed(street)), \(trimmed(postalCode)) \(trimmed(city)), Österreich"
    }

    var hasCompleteAddress: Bool {
        trimmed(street).count >= 3
            && trimmed(postalCode).range(of: #"^[0-9]{4}$"#, options: .regularExpression) != nil
            && trimmed(city).count >= 2
    }

    /// Everything that keeps the form from being submitted, in German.
    func problems(today: String = Day.today) -> [String] {
        var problems: [String] = []
        let name = trimmed(self.title)
        if name.count < 3 || name.count > 120 {
            problems.append("Bitte gib einen Namen für den Flohmarkt an (3–120 Zeichen).")
        }
        if startKey < today {
            problems.append("Das Datum liegt in der Vergangenheit.")
        } else if Day.span(from: today, to: startKey) > 365 {
            problems.append("Bitte nur Termine innerhalb des nächsten Jahres eintragen.")
        }
        if isMultiDay {
            if endKey < startKey {
                problems.append("Das Enddatum liegt vor dem Beginn.")
            } else if Day.span(from: startKey, to: endKey) > 14 {
                problems.append("Mehrtägige Märkte dürfen höchstens 15 Tage dauern.")
            }
        }
        if hasTimes && Self.timeString(endTime) <= Self.timeString(startTime) {
            problems.append("Das Ende muss nach dem Beginn liegen.")
        }
        if trimmed(hoursNote).count > 200 {
            problems.append("Der Hinweis zu den Zeiten ist zu lang (max. 200 Zeichen).")
        }
        if trimmed(street).count < 3 || trimmed(street).count > 150 {
            problems.append("Bitte gib Straße und Hausnummer an.")
        }
        if trimmed(postalCode).range(of: #"^[0-9]{4}$"#, options: .regularExpression) == nil {
            problems.append("Die Postleitzahl muss aus 4 Ziffern bestehen.")
        }
        if trimmed(city).count < 2 || trimmed(city).count > 80 {
            problems.append("Bitte gib den Ort an.")
        }
        if trimmed(details).count > 2000 {
            problems.append("Die Beschreibung ist zu lang (max. 2000 Zeichen).")
        }
        if let homepage = normalizedHomepage {
            let valid = homepage.count <= 300 && !homepage.contains(" ")
                && URL(string: homepage)?.host?.contains(".") == true
            if !valid { problems.append("Die Website-Adresse ist ungültig.") }
        }
        let organizer = trimmed(organizerName)
        if organizer.count < 2 || organizer.count > 120 {
            problems.append("Bitte gib deinen Namen an (nur für Rückfragen).")
        }
        let email = trimmed(organizerEmail)
        if email.count > 200 || email.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) == nil {
            problems.append("Bitte gib eine gültige E-Mail-Adresse an.")
        }
        if !consent {
            problems.append("Bitte bestätige, dass der Eintrag veröffentlicht werden darf.")
        }
        return problems
    }

    func payload() -> SubmissionPayload {
        let note = trimmed(hoursNote)
        let description = trimmed(self.details)
        let state = location?.state.flatMap { Self.states.contains($0) ? $0 : nil }
        return SubmissionPayload(
            title: trimmed(self.title),
            category: category.rawValue,
            startDate: startKey,
            endDate: endKey,
            startTime: hasTimes ? Self.timeString(startTime) : nil,
            endTime: hasTimes ? Self.timeString(endTime) : nil,
            hoursNote: note.isEmpty ? nil : note,
            street: trimmed(street),
            postalCode: trimmed(postalCode),
            city: trimmed(city),
            state: state,
            lat: location?.lat,
            lon: location?.lon,
            details: description.isEmpty ? nil : description,
            homepage: normalizedHomepage,
            organizerName: trimmed(organizerName),
            organizerEmail: trimmed(organizerEmail)
        )
    }
}
