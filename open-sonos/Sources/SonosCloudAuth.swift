import AppKit
import Foundation
import Observation

/// Sonos cloud sign-in: broker URL, OAuth round-trip through the browser, and
/// the token session kept in the keychain.
@MainActor
@Observable
final class SonosCloudAuth {
    static let defaultBrokerURL = "https://open-sonos-oauth-broker.kinan-lakh.workers.dev"

    var brokerURLDraft: String {
        didSet {
            userDefaults.set(brokerURLDraft, forKey: Keys.brokerURL)
            statusMessage = idleStatusMessage
        }
    }

    var statusMessage = ""
    private(set) var isAuthenticating = false
    private(set) var session: SonosCloudSession?

    /// Receives user-facing errors (shown in the menu).
    @ObservationIgnored var onError: ((String) -> Void)?

    @ObservationIgnored private let client: SonosCloudClient
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let keychain: SonosKeychainStore
    @ObservationIgnored private var pendingOAuthState: String?
    // Concurrent callers share one refresh: Sonos may rotate the refresh token,
    // so a second parallel refresh with the old one would fail.
    @ObservationIgnored private var refreshTask: Task<SonosCloudSession, Error>?

    init(client: SonosCloudClient, userDefaults: UserDefaults, keychain: SonosKeychainStore) {
        self.client = client
        self.userDefaults = userDefaults
        self.keychain = keychain
        self.brokerURLDraft = userDefaults.string(forKey: Keys.brokerURL) ?? Self.defaultBrokerURL
        self.session = Self.loadSession(from: keychain)
        self.statusMessage = idleStatusMessage
    }

    var isConnected: Bool {
        session != nil
    }

    var configuration: SonosCloudConfiguration? {
        guard let value = brokerURLDraft.nilIfBlank, let url = URL(string: value) else { return nil }
        let configuration = SonosCloudConfiguration(brokerBaseURL: url)
        return configuration.isValid ? configuration : nil
    }

    func beginAuthentication() {
        guard let configuration else {
            onError?(SonosCloudError.invalidConfiguration.localizedDescription)
            return
        }

        let state = UUID().uuidString
        pendingOAuthState = state
        isAuthenticating = true
        statusMessage = "Waiting for Sonos sign-in..."

        Task {
            do {
                _ = try await client.brokerHealth(configuration: configuration)
                let authorizationURL = try await client.authorizationURL(configuration: configuration, state: state)
                NSWorkspace.shared.open(authorizationURL)
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    /// Completes the OAuth round-trip from the `opensonos://` callback.
    /// Returns true once a session is stored.
    func handleCallback(_ url: URL) async -> Bool {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = Dictionary((components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })

        if let error = queryItems["error"]?.nilIfBlank {
            fail(error)
            return false
        }

        guard let expectedState = pendingOAuthState, queryItems["state"] == expectedState else {
            fail(SonosCloudError.stateMismatch.localizedDescription)
            return false
        }

        guard let code = queryItems["code"]?.nilIfBlank else {
            fail(SonosCloudError.missingAuthorizationCode.localizedDescription)
            return false
        }

        guard let configuration else {
            fail(SonosCloudError.invalidConfiguration.localizedDescription)
            return false
        }

        do {
            let newSession = try await client.exchangeCode(code, configuration: configuration)
            store(newSession)
            pendingOAuthState = nil
            isAuthenticating = false
            statusMessage = "Connected to Sonos Cloud"
            return true
        } catch {
            fail(error.localizedDescription)
            return false
        }
    }

    func disconnect() {
        session = nil
        pendingOAuthState = nil
        refreshTask?.cancel()
        refreshTask = nil
        keychain.remove(Keys.session)
        statusMessage = idleStatusMessage
    }

    func validAccessToken() async throws -> String {
        guard let configuration, let currentSession = session else {
            throw SonosCloudError.missingAccessToken
        }

        guard currentSession.isExpired else { return currentSession.accessToken }

        if let refreshTask {
            return try await refreshTask.value.accessToken
        }

        let task = Task { [client] in
            try await client.refreshSession(currentSession, configuration: configuration)
        }
        refreshTask = task
        defer { refreshTask = nil }

        let refreshed = try await task.value
        // Disconnected while the refresh ran: don't bring the session back.
        guard session != nil else { throw SonosCloudError.missingAccessToken }
        store(refreshed)
        return refreshed.accessToken
    }

    func recordRefresh(succeeded: Bool) {
        guard isConnected else { return }
        statusMessage = succeeded ? "Connected to Sonos Cloud" : "Cloud refresh failed"
    }

    // MARK: - Private

    private var idleStatusMessage: String {
        if session != nil { return "Connected to Sonos Cloud" }
        if configuration != nil { return "Cloud configured" }
        return "Cloud not configured"
    }

    private func fail(_ message: String) {
        isAuthenticating = false
        statusMessage = "Cloud sign-in failed"
        onError?(message)
    }

    private func store(_ newSession: SonosCloudSession) {
        session = newSession
        guard let data = try? JSONEncoder().encode(newSession) else { return }
        keychain.set(String(decoding: data, as: UTF8.self), for: Keys.session)
    }

    private static func loadSession(from keychain: SonosKeychainStore) -> SonosCloudSession? {
        guard let encoded = keychain.string(for: Keys.session) else { return nil }
        return try? JSONDecoder().decode(SonosCloudSession.self, from: Data(encoded.utf8))
    }

    private enum Keys {
        static let brokerURL = "cloudBrokerURL"
        static let session = "cloudSession"
    }
}
