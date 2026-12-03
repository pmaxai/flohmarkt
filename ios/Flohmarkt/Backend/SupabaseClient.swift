import Foundation

/// Project URL and publishable key, injected at build time
/// (build settings SUPABASE_URL / SUPABASE_PUBLISHABLE_KEY → Info.plist).
struct BackendConfig: Sendable, Equatable {
    let url: URL
    let key: String

    static let current: BackendConfig? = {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let urlString = info["SupabaseURL"] as? String,
              let url = URL(string: urlString), url.scheme == "https",
              let key = info["SupabaseKey"] as? String,
              !key.isEmpty, !key.hasPrefix("$(")
        else { return nil }
        return BackendConfig(url: url, key: key)
    }()
}

struct SupabaseError: LocalizedError, Equatable {
    let status: Int
    let message: String

    var errorDescription: String? { message }
    var isNotFound: Bool { status == 404 || (status == 400 && message.localizedCaseInsensitiveContains("not found")) }
    var isAuthError: Bool { status == 400 || status == 401 || status == 403 }
}

struct AuthSession: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
    let email: String
}

/// Minimal REST client for Supabase (PostgREST, Auth, Storage) — no SDK needed.
struct SupabaseClient: Sendable {
    let config: BackendConfig
    var session: URLSession = .shared

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }

    // MARK: Core

    func send(
        _ path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        token: String? = nil,
        headers: [String: String] = [:]
    ) async throws -> Data {
        var components = URLComponents(
            url: config.url.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        )!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: 25)
        request.httpMethod = method
        request.setValue(config.key, forHTTPHeaderField: "apikey")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        } else if !config.key.hasPrefix("sb_") {
            // Legacy anon keys are JWTs and are also sent as bearer token.
            request.setValue("Bearer \(config.key)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            throw SupabaseError(status: http.statusCode, message: Self.errorMessage(from: data, status: http.statusCode))
        }
        return data
    }

    static func errorMessage(from data: Data, status: Int) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["message", "msg", "error_description", "error"] {
                if let text = object[key] as? String, !text.isEmpty { return text }
            }
        }
        return "Serverfehler (HTTP \(status))"
    }

    // MARK: Public data

    func fetchPublicMarkets() async throws -> [PublicMarketRow] {
        let data = try await send("rest/v1/public_markets", query: [
            URLQueryItem(name: "select", value: "*"),
            URLQueryItem(name: "order", value: "start_date.asc"),
            URLQueryItem(name: "limit", value: "2000"),
        ])
        return try Self.decoder.decode([PublicMarketRow].self, from: data)
    }

    func submit(_ payload: SubmissionPayload) async throws {
        let body = try Self.encoder.encode(payload)
        _ = try await send("rest/v1/submissions", method: "POST", body: body,
                           headers: ["Prefer": "return=minimal"])
    }

    // MARK: Admin

    func fetchSubmissions(status: SubmissionStatus, token: String) async throws -> [Submission] {
        let data = try await send("rest/v1/submissions", query: [
            URLQueryItem(name: "select", value: "*"),
            URLQueryItem(name: "status", value: "eq.\(status.rawValue)"),
            URLQueryItem(name: "order", value: status == .pending ? "created_at.asc" : "start_date.desc"),
            URLQueryItem(name: "limit", value: "500"),
        ], token: token)
        return try Self.decoder.decode([Submission].self, from: data)
    }

    func review(id: String, status: SubmissionStatus, note: String?, token: String) async throws {
        var fields: [String: Any] = ["status": status.rawValue]
        if let note, !note.isEmpty {
            fields["review_note"] = note
        } else {
            fields["review_note"] = NSNull()
        }
        let body = try JSONSerialization.data(withJSONObject: fields)
        _ = try await send("rest/v1/submissions", method: "PATCH",
                           query: [URLQueryItem(name: "id", value: "eq.\(id)")],
                           body: body, token: token, headers: ["Prefer": "return=minimal"])
    }

    func deleteSubmission(id: String, token: String) async throws {
        _ = try await send("rest/v1/submissions", method: "DELETE",
                           query: [URLQueryItem(name: "id", value: "eq.\(id)")],
                           token: token, headers: ["Prefer": "return=minimal"])
    }

    /// Whether the signed-in account may review submissions.
    func amIAdmin(token: String) async throws -> Bool {
        let data = try await send("rest/v1/rpc/am_i_admin", method: "POST", body: Data("{}".utf8), token: token)
        return try JSONDecoder().decode(Bool.self, from: data)
    }

    /// The private flohmarkt.at dataset (admin only).
    func downloadPrivateDataset(token: String) async throws -> Data {
        try await send("storage/v1/object/authenticated/private/flohmarkt-at/events.json", token: token)
    }

    // MARK: Auth

    private struct TokenResponse: Decodable {
        struct User: Decodable { let email: String? }
        let accessToken: String
        let refreshToken: String
        let expiresIn: Double
        let user: User?
    }

    private func session(from data: Data, fallbackEmail: String) throws -> AuthSession {
        let token = try Self.decoder.decode(TokenResponse.self, from: data)
        return AuthSession(
            accessToken: token.accessToken,
            refreshToken: token.refreshToken,
            expiresAt: Date().addingTimeInterval(token.expiresIn),
            email: token.user?.email ?? fallbackEmail
        )
    }

    func signIn(email: String, password: String) async throws -> AuthSession {
        let body = try JSONSerialization.data(withJSONObject: ["email": email, "password": password])
        let data = try await send("auth/v1/token", method: "POST",
                                  query: [URLQueryItem(name: "grant_type", value: "password")], body: body)
        return try session(from: data, fallbackEmail: email)
    }

    func refresh(_ current: AuthSession) async throws -> AuthSession {
        let body = try JSONSerialization.data(withJSONObject: ["refresh_token": current.refreshToken])
        let data = try await send("auth/v1/token", method: "POST",
                                  query: [URLQueryItem(name: "grant_type", value: "refresh_token")], body: body)
        return try session(from: data, fallbackEmail: current.email)
    }

    func signOut(token: String) async {
        _ = try? await send("auth/v1/logout", method: "POST", token: token)
    }
}
