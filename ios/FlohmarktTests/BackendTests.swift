import XCTest
@testable import Flohmarkt

// MARK: - HTTP stub

final class StubURLProtocol: URLProtocol {
    struct Recorded {
        let request: URLRequest
        let body: Data?
    }

    static var handler: ((URLRequest) -> (Int, Data))?
    static var recorded: [Recorded] = []

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func reset(_ handler: @escaping (URLRequest) -> (Int, Data)) {
        self.handler = handler
        recorded = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? Self.read(request.httpBodyStream)
        Self.recorded.append(Recorded(request: request, body: body))
        let (status, data) = Self.handler?(request) ?? (500, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

private func json(_ text: String) -> Data { Data(text.utf8) }

private let config = BackendConfig(url: URL(string: "https://ref.supabase.co")!, key: "sb_publishable_test")

private let publicRowJSON = """
[{"id": "11111111-2222-3333-4444-555555555555", "title": "Hofflohmarkt Neubau",
  "category": "Haus- & Wohnungsflohmarkt", "start_date": "2026-12-05", "end_date": "2026-12-05",
  "start_time": "09:00:00", "end_time": "14:30:00", "hours_note": null, "street": "Neubaugasse 1",
  "postal_code": "1070", "city": "Wien", "state": "Wien", "lat": 48.2, "lon": 16.35,
  "details": "Alles muss raus", "homepage": null, "updated_at": "2026-12-02T20:00:00.123456+00:00"}]
"""

// MARK: - Submission form rules

final class SubmissionDraftTests: XCTestCase {
    /// Wednesday 2 December 2026, noon in Vienna.
    private let now = ISO8601DateFormatter().date(from: "2026-12-02T11:00:00Z")!

    private func validDraft() -> SubmissionDraft {
        var draft = SubmissionDraft(now: now)
        draft.title = "  Hofflohmarkt Neubau "
        draft.category = .haus
        draft.street = "Neubaugasse 1"
        draft.postalCode = "1070"
        draft.city = "Wien"
        draft.organizerName = "Max Muster"
        draft.organizerEmail = "max@example.org"
        draft.consent = true
        return draft
    }

    func testDefaultsToNextSaturdayEightToTwo() {
        let draft = SubmissionDraft(now: now)
        XCTAssertEqual(draft.startKey, "2026-12-05")
        XCTAssertEqual(draft.endKey, "2026-12-05")
    }

    func testValidDraftProducesPayload() {
        var draft = validDraft()
        draft.homepage = "www.example.org"
        draft.location = .init(lat: 48.2, lon: 16.35, state: "Wien")
        XCTAssertEqual(draft.problems(today: "2026-12-02"), [])
        let payload = draft.payload()
        XCTAssertEqual(payload.title, "Hofflohmarkt Neubau")
        XCTAssertEqual(payload.category, "Haus- & Wohnungsflohmarkt")
        XCTAssertEqual(payload.startDate, "2026-12-05")
        XCTAssertEqual(payload.startTime, "08:00")
        XCTAssertEqual(payload.endTime, "14:00")
        XCTAssertEqual(payload.homepage, "https://www.example.org")
        XCTAssertEqual(payload.state, "Wien")
        XCTAssertNil(payload.details)
    }

    func testPayloadEncodesColumnNamesAndOmitsEmptyValues() throws {
        var draft = validDraft()
        draft.hasTimes = false
        let data = try SupabaseClient.encoder.encode(draft.payload())
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["start_date"] as? String, "2026-12-05")
        XCTAssertEqual(object["postal_code"] as? String, "1070")
        XCTAssertEqual(object["organizer_email"] as? String, "max@example.org")
        XCTAssertNil(object["start_time"])
        XCTAssertNil(object["lat"])
        XCTAssertNil(object["status"])
    }

    func testRejectsInvalidInput() {
        var draft = validDraft()
        draft.title = "X"
        draft.postalCode = "10700"
        draft.organizerEmail = "nope"
        draft.consent = false
        draft.endTime = draft.startTime
        let problems = draft.problems(today: "2026-12-02")
        XCTAssertEqual(problems.count, 5, problems.joined(separator: "\n"))
    }

    func testRejectsPastAndOverlongDates() {
        var draft = validDraft()
        XCTAssertFalse(draft.problems(today: "2026-12-06").isEmpty) // Saturday already passed
        draft.isMultiDay = true
        draft.endDate = Day.calendar.date(byAdding: .day, value: 20, to: draft.startDate)!
        XCTAssertTrue(draft.problems(today: "2026-12-02").contains { $0.contains("15 Tage") })
    }

    func testEditingTheAddressResetsTheCheckedLocation() {
        var draft = validDraft()
        draft.location = .init(lat: 48.2, lon: 16.35, state: "Wien")
        draft.street = "Neubaugasse 2"
        XCTAssertNil(draft.location)
    }
}

// MARK: - REST client

final class SupabaseClientTests: XCTestCase {
    private func client() -> SupabaseClient {
        SupabaseClient(config: config, session: StubURLProtocol.session())
    }

    func testFetchPublicMarketsMapsRows() async throws {
        StubURLProtocol.reset { _ in (200, json(publicRowJSON)) }
        let rows = try await client().fetchPublicMarkets()
        let request = try XCTUnwrap(StubURLProtocol.recorded.first?.request)
        XCTAssertEqual(request.url?.path, "/rest/v1/public_markets")
        XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "sb_publishable_test")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))

        let market = try XCTUnwrap(rows.first).market
        XCTAssertEqual(market.id, "sub-11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(market.timeText, "09:00–14:30 Uhr")
        XCTAssertTrue(market.isFromOrganizer)
        XCTAssertNil(market.listingURL)
        XCTAssertEqual(market.geoPrecision, "address")
    }

    func testSubmitPostsMinimalReturn() async throws {
        StubURLProtocol.reset { _ in (201, Data()) }
        var draft = SubmissionDraft()
        draft.title = "Test"
        try await client().submit(draft.payload())
        let recorded = try XCTUnwrap(StubURLProtocol.recorded.first)
        XCTAssertEqual(recorded.request.httpMethod, "POST")
        XCTAssertEqual(recorded.request.url?.path, "/rest/v1/submissions")
        XCTAssertEqual(recorded.request.value(forHTTPHeaderField: "Prefer"), "return=minimal")
        let body = try XCTUnwrap(recorded.body)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["title"] as? String, "Test")
    }

    func testServerMessagesBecomeErrors() async {
        StubURLProtocol.reset { _ in
            (400, json(#"{"code": "P0001", "message": "Tageslimit für Einreichungen erreicht."}"#))
        }
        do {
            try await client().submit(SubmissionDraft().payload())
            XCTFail("expected an error")
        } catch let error as SupabaseError {
            XCTAssertEqual(error.message, "Tageslimit für Einreichungen erreicht.")
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testAdminRequestsCarryTheUserToken() async throws {
        StubURLProtocol.reset { _ in (200, Data()) }
        try await client().review(id: "abc", status: .approved, note: nil, token: "user-jwt")
        let recorded = try XCTUnwrap(StubURLProtocol.recorded.first)
        XCTAssertEqual(recorded.request.httpMethod, "PATCH")
        XCTAssertEqual(recorded.request.value(forHTTPHeaderField: "Authorization"), "Bearer user-jwt")
        XCTAssertEqual(recorded.request.url?.query, "id=eq.abc")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: recorded.body ?? Data()) as? [String: Any])
        XCTAssertEqual(object["status"] as? String, "approved")
        XCTAssertTrue(object["review_note"] is NSNull)
    }

    func testLegacyKeysAreAlsoSentAsBearer() async throws {
        StubURLProtocol.reset { _ in (200, json("[]")) }
        let legacy = SupabaseClient(config: BackendConfig(url: config.url, key: "eyJlegacy"),
                                    session: StubURLProtocol.session())
        _ = try await legacy.fetchPublicMarkets()
        let request = try XCTUnwrap(StubURLProtocol.recorded.first?.request)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer eyJlegacy")
    }
}

// MARK: - Admin session

final class MemorySessionStorage: SessionStorage {
    var stored: AuthSession?
    init(_ session: AuthSession? = nil) { stored = session }
    func load() -> AuthSession? { stored }
    func save(_ session: AuthSession?) { stored = session }
}

@MainActor
final class AuthStoreTests: XCTestCase {
    private let tokenJSON = json("""
    {"access_token": "new-jwt", "refresh_token": "new-refresh", "expires_in": 3600,
     "token_type": "bearer", "user": {"email": "admin@example.org"}}
    """)

    func testSignInStoresSession() async throws {
        StubURLProtocol.reset { [tokenJSON] _ in (200, tokenJSON) }
        let storage = MemorySessionStorage()
        let auth = AuthStore(backend: SupabaseClient(config: config, session: StubURLProtocol.session()),
                             storage: storage)
        try await auth.signIn(email: " Admin@Example.org ", password: "secret")
        XCTAssertTrue(auth.isSignedIn)
        XCTAssertEqual(auth.email, "admin@example.org")
        XCTAssertEqual(storage.stored?.accessToken, "new-jwt")
        let request = try XCTUnwrap(StubURLProtocol.recorded.first?.request)
        XCTAssertEqual(request.url?.query, "grant_type=password")
    }

    func testAdminRightsAreCheckedOnSignIn() async throws {
        StubURLProtocol.reset { [tokenJSON] request in
            if request.url?.path == "/rest/v1/rpc/am_i_admin" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer new-jwt")
                return (200, json("false"))
            }
            return (200, tokenJSON)
        }
        let auth = AuthStore(backend: SupabaseClient(config: config, session: StubURLProtocol.session()),
                             storage: MemorySessionStorage())
        try await auth.signIn(email: "helper@example.org", password: "secret")
        XCTAssertTrue(auth.isSignedIn)
        XCTAssertEqual(auth.isAdmin, false)
        let adminToken = await auth.adminAccessToken()
        XCTAssertNil(adminToken, "non-admins must not get the private data")
        await auth.signOut()
        XCTAssertNil(auth.isAdmin)
    }

    func testAdminGetsAdminToken() async throws {
        StubURLProtocol.reset { [tokenJSON] request in
            request.url?.path == "/rest/v1/rpc/am_i_admin" ? (200, json("true")) : (200, tokenJSON)
        }
        let auth = AuthStore(backend: SupabaseClient(config: config, session: StubURLProtocol.session()),
                             storage: MemorySessionStorage())
        try await auth.signIn(email: "admin@example.org", password: "secret")
        XCTAssertEqual(auth.isAdmin, true)
        let adminToken = await auth.adminAccessToken()
        XCTAssertEqual(adminToken, "new-jwt")
    }

    func testExpiredTokenIsRefreshed() async {
        StubURLProtocol.reset { [tokenJSON] _ in (200, tokenJSON) }
        let expired = AuthSession(accessToken: "old", refreshToken: "r", expiresAt: .distantPast, email: "a@b.at")
        let auth = AuthStore(backend: SupabaseClient(config: config, session: StubURLProtocol.session()),
                             storage: MemorySessionStorage(expired))
        let token = await auth.validAccessToken()
        XCTAssertEqual(token, "new-jwt")
        XCTAssertEqual(StubURLProtocol.recorded.first?.request.url?.query, "grant_type=refresh_token")
    }

    func testRevokedRefreshTokenSignsOut() async {
        StubURLProtocol.reset { _ in (400, json(#"{"error_description": "Invalid Refresh Token"}"#)) }
        let expired = AuthSession(accessToken: "old", refreshToken: "r", expiresAt: .distantPast, email: "a@b.at")
        let storage = MemorySessionStorage(expired)
        let auth = AuthStore(backend: SupabaseClient(config: config, session: StubURLProtocol.session()),
                             storage: storage)
        let token = await auth.validAccessToken()
        XCTAssertNil(token)
        XCTAssertFalse(auth.isSignedIn)
        XCTAssertNil(storage.stored)
    }
}

// MARK: - Store with backend

@MainActor
final class MarketStoreBackendTests: XCTestCase {
    func testMergesPublicAndPrivateMarketsForAdmin() async throws {
        let privateDataset = """
        {"schema": 1, "generated_at": "2026-12-02T20:00:00Z", "markets": [
          {"id": "x-2026-12-06", "series_id": "x", "title": "Flohmarkt Graz", "category": "Flohmarkt",
           "start_date": "2026-12-06", "end_date": "2026-12-06", "postal_code": "8010", "city": "Graz",
           "url": "https://www.flohmarkt.at/termine/suche.php?q=x"}]}
        """
        StubURLProtocol.reset { request in
            if request.url?.path.hasPrefix("/storage/") == true {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer admin-jwt")
                return (200, json(privateDataset))
            }
            return (200, json(publicRowJSON))
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
        let store = MarketStore(backend: SupabaseClient(config: config, session: StubURLProtocol.session()),
                                cacheDirectory: directory, defaults: defaults)
        store.adminToken = { "admin-jwt" }
        await store.refresh()

        XCTAssertEqual(store.status, .idle)
        XCTAssertEqual(store.markets.map(\.title), ["Hofflohmarkt Neubau", "Flohmarkt Graz"])
        XCTAssertEqual(store.communityMarkets.count, 1)
        XCTAssertEqual(store.privateMarkets.first?.source, Market.flohmarktAtSource)

        // A fresh store starts from the caches.
        let reopened = MarketStore(backend: nil, cacheDirectory: directory, defaults: defaults)
        XCTAssertEqual(reopened.markets.count, 2)
        XCTAssertTrue(reopened.hasLoaded)
    }

    func testWithoutAdminOnlyPublicMarketsAreLoaded() async {
        StubURLProtocol.reset { request in
            XCTAssertFalse(request.url?.path.hasPrefix("/storage/") == true, "must not request private data")
            return (200, json(publicRowJSON))
        }
        let store = MarketStore(
            backend: SupabaseClient(config: config, session: StubURLProtocol.session()),
            cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!
        )
        await store.refresh()
        XCTAssertEqual(store.markets.count, 1)
        XCTAssertTrue(store.privateMarkets.isEmpty)
    }
}
