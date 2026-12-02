import Foundation
import Observation
import Security

/// Where the admin session is kept between launches.
protocol SessionStorage {
    func load() -> AuthSession?
    func save(_ session: AuthSession?)
}

/// Keychain storage (device only, not synced).
struct KeychainSessionStorage: SessionStorage {
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "flohmarkt.admin-session",
        kSecAttrAccount as String: "session",
    ]

    func load() -> AuthSession? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return try? JSONDecoder().decode(AuthSession.self, from: data)
    }

    func save(_ session: AuthSession?) {
        SecItemDelete(query as CFDictionary)
        guard let session, let data = try? JSONEncoder().encode(session) else { return }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// Admin sign-in. Public sign-ups are disabled on the server, so any signed-in
/// account is the admin; the database checks this again on every request.
@MainActor
@Observable
final class AuthStore {
    private(set) var session: AuthSession?

    @ObservationIgnored let backend: SupabaseClient?
    @ObservationIgnored private let storage: SessionStorage

    init(backend: SupabaseClient?, storage: SessionStorage = KeychainSessionStorage()) {
        self.backend = backend
        self.storage = storage
        session = storage.load()
    }

    var isSignedIn: Bool { session != nil }
    var email: String? { session?.email }

    func signIn(email: String, password: String) async throws {
        guard let backend else { throw SupabaseError(status: 0, message: "Die App ist nicht mit dem Server verbunden.") }
        let session = try await backend.signIn(
            email: email.trimmingCharacters(in: .whitespaces).lowercased(), password: password
        )
        self.session = session
        storage.save(session)
    }

    func signOut() async {
        if let backend, let token = session?.accessToken {
            await backend.signOut(token: token)
        }
        session = nil
        storage.save(nil)
    }

    /// A non-expired access token, refreshing it when needed; nil when signed out.
    func validAccessToken(now: Date = Date()) async -> String? {
        guard let current = session else { return nil }
        if current.expiresAt > now.addingTimeInterval(60) { return current.accessToken }
        guard let backend else { return nil }
        do {
            let refreshed = try await backend.refresh(current)
            session = refreshed
            storage.save(refreshed)
            return refreshed.accessToken
        } catch let error as SupabaseError where error.isAuthError {
            session = nil // refresh token revoked or expired: sign in again
            storage.save(nil)
            return nil
        } catch {
            return nil // offline; keep the session for later
        }
    }
}
