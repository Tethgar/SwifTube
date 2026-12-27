import AppKit
import CryptoKit
import Foundation
import Observation
import OSLog
import Security

private let accountLogger = Logger(subsystem: "com.swiftube.app", category: "AccountManager")

/// Credentials for a playback request, snapshotted from the active account.
enum PlaybackAuth: Sendable {
    case tv(accessToken: String)
    case browser(cookies: [String: String])
}

// MARK: - Credential storage

protocol AccountCredentialStore {
    func load() -> Data?
    func save(_ data: Data)
    func clear()
}

/// Stores the account state (TV OAuth grants and browser session cookies) as a
/// single generic password item in the user's login Keychain. On first launch
/// after upgrading from the old file-based store, an existing `account.json`
/// is copied into the Keychain and then deleted.
final class KeychainCredentialStore: AccountCredentialStore {
    private static let defaultService = "com.tethgar.swiftube.credentials"
    private static let defaultAccount = "account"

    private let baseQuery: [String: Any]
    private let legacyFileURL: URL?

    init(service: String = KeychainCredentialStore.defaultService,
         account: String = KeychainCredentialStore.defaultAccount,
         legacyFileURL: URL? = nil) {
        baseQuery = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let legacyFileURL {
            self.legacyFileURL = legacyFileURL
        } else if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            self.legacyFileURL = support.appendingPathComponent("SwifTube", isDirectory: true)
                .appendingPathComponent("account.json")
        } else {
            self.legacyFileURL = nil
        }
    }

    func load() -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else {
                accountLogger.error("Keychain returned an unexpected credential item type.")
                return nil
            }
            removeLegacyFile()
            return data
        case errSecItemNotFound:
            return migrateLegacyFileIfPresent()
        default:
            accountLogger.error("Failed to read credentials from Keychain: \(status)")
            return nil
        }
    }

    func save(_ data: Data) {
        guard write(data) else {
            accountLogger.error("Failed to save credentials to Keychain.")
            return
        }
    }

    private func write(_ data: Data) -> Bool {
        let attributes: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var query = baseQuery
            query[kSecValueData as String] = data
            query[kSecAttrLabel as String] = "SwifTube Account Credentials"
            query[kSecAttrDescription as String] = "YouTube account grants and browser session cookies"
            // Legacy login-keychain item: no data-protection keychain
            // attributes; access is governed by the app's signed ACL.
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            accountLogger.error("Keychain write failed: \(status)")
            return false
        }
        removeLegacyFile()
        return true
    }

    func clear() {
        let status = SecItemDelete(baseQuery as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            accountLogger.error("Failed to clear credentials from Keychain: \(status)")
        }
        removeLegacyFile()
    }

    /// Copies credentials left by the old file-based store into the Keychain
    /// before removing the plaintext file. The file is kept if the Keychain
    /// write fails so a later launch can retry the migration.
    private func migrateLegacyFileIfPresent() -> Data? {
        guard let legacyFileURL, let data = try? Data(contentsOf: legacyFileURL) else { return nil }
        if write(data) {
            accountLogger.info("Migrated account credentials from account.json to the Keychain.")
        } else {
            accountLogger.error("Could not migrate account credentials to the Keychain; keeping legacy file for retry.")
        }
        return data
    }

    private func removeLegacyFile() {
        guard let legacyFileURL else { return }
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: legacyFileURL.path) else { return }
        do {
            try fileManager.removeItem(at: legacyFileURL)
        } catch {
            accountLogger.error("Failed to remove legacy credential file: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// In-memory store used by tests.
final class MemoryCredentialStore: AccountCredentialStore {
    private var data: Data?
    init(initial: Data? = nil) { data = initial }
    var savedData: Data? { data }
    func load() -> Data? { data }
    func save(_ newData: Data) { data = newData }
    func clear() { data = nil }
}

// MARK: - Account manager

/// Google account support ported from upstream `src/api/auth.rs`: YouTube's TV
/// device sign-in flow (youtube.com/activate) and an in-app browser sign-in
/// that keeps a youtube.com web session, both persisted locally with refresh
/// and multiple saved accounts, plus account feeds, subscriptions, likes,
/// playlists and watch history.
@MainActor
@Observable
final class AccountManager {
    static let shared = AccountManager()

    private static let subscriptionsRecordKey = "account_subscriptions"
    private static let historySyncAccountKey = "history_sync_account"
    /// One-time marker set after a complete history scan made with the local
    /// timezone in the request context. Older imports grouped History headings
    /// in UTC, which placed local evening watches under the previous day.
    private static let historyTimeZoneSyncKey = "history_timezone_sync_v1"
    private static let historyImportLanguage = "en"

    private struct HistoryImportWaiter {
        let identity: String
        let continuation: CheckedContinuation<(identity: String, result: Int), Never>
    }

    // MARK: Observed UI state

    private(set) var account: AccountInfo?
    private(set) var otherAccounts: [AccountInfo] = []
    var isSignInPresented = false
    private(set) var deviceCode: DeviceCode?
    private(set) var signInError: String?
    private(set) var isStartingSignIn = false
    private(set) var isWaitingForApproval = false
    private(set) var isSyncing = false
    private(set) var isImportingHistory = false
    private(set) var lastSyncSummary: String?
    /// Cached YouTube playlists for the signed-in account, used by sidebar
    /// shortcuts (Watch later / Favorites) before the Playlists page opens.
    private(set) var cachedAccountPlaylists: [PlaylistItem] = []

    /// Called after a sign-in completes or the active account changes.
    @ObservationIgnored var onAccountActivated: (() -> Void)?
    /// Called when Google revoked the active grant and the account was signed out.
    @ObservationIgnored var onSessionExpired: (() -> Void)?

    @ObservationIgnored private var activeStored: StoredCredential?
    @ObservationIgnored private var savedStored: [StoredCredential] = []
    @ObservationIgnored private var cachedAccountPlaylistsIdentity: String?
    @ObservationIgnored private var accountPlaylistsTask: Task<[PlaylistItem]?, Never>?
    @ObservationIgnored private var accountPlaylistsTaskIdentity: String?
    @ObservationIgnored private let credentials: AccountCredentialStore
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    @ObservationIgnored private var signInAttempt = 0
    @ObservationIgnored private let oauthSession: URLSession
    @ObservationIgnored let networkSession: URLSession
    @ObservationIgnored private var webClientVersionCache: (version: String, fetchedAt: Date)?
    @ObservationIgnored private var webSignatureTimestampCache: (value: Int, fetchedAt: Date)?
    /// Test hook for the history-import pager; production requests use
    /// `authorizedCall("browse", ...)`.
    @ObservationIgnored var historyPageFetcher: (@MainActor ([String: Any]) async throws -> JSONValue)?
    @ObservationIgnored private var historyImportWaiters: [HistoryImportWaiter] = []
    private let client = InnerTubeClient.shared

    private enum StoredCredential: Codable, Equatable {
        case tv(StoredAccount)
        case browser(BrowserAccount)

        var account: AccountInfo {
            switch self {
            case .tv(let stored): return stored.account
            case .browser(let browser): return browser.account
            }
        }
    }

    private struct PersistedState: Codable {
        var active: StoredCredential?
        var saved: [StoredCredential] = []
    }

    init(credentials: AccountCredentialStore = KeychainCredentialStore()) {
        self.credentials = credentials
        let oauth = URLSessionConfiguration.ephemeral
        oauth.timeoutIntervalForRequest = 20
        oauth.timeoutIntervalForResource = 40
        oauth.urlCache = nil
        oauth.httpCookieStorage = nil
        oauth.httpCookieAcceptPolicy = .never
        oauth.httpShouldSetCookies = false
        oauthSession = URLSession(configuration: oauth)
        let network = URLSessionConfiguration.ephemeral
        network.timeoutIntervalForRequest = 20
        network.timeoutIntervalForResource = 40
        network.urlCache = nil
        network.httpCookieStorage = nil
        network.httpCookieAcceptPolicy = .never
        network.httpShouldSetCookies = false
        networkSession = URLSession(configuration: network)
        loadPersisted()
    }

    @ObservationIgnored private var tokenRefreshTask: (refreshToken: String, task: Task<String?, Never>)?

    var isSignedIn: Bool { account != nil }
    var accountKey: String? { AccountParsing.accountKey(for: account) }

    /// Non-reversible identity of the credential behind the active account, used
    /// by background work to drop results if the account changed in the meantime.
    var activeIdentity: String? {
        switch activeStored {
        case .tv(let stored):
            let hash = SHA256.hash(data: Data(stored.refreshToken.utf8)).map { String(format: "%02x", $0) }.joined()
            return "tv:\(hash)"
        case .browser(let browser):
            let raw = AccountParsing.browserIdentity(browser)
            let hash = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
            return "browser:\(hash)"
        case nil: return nil
        }
    }

    private var activeTVAccount: StoredAccount? {
        if case .tv(let stored) = activeStored { return stored }
        return nil
    }

    // MARK: Persistence

    private func loadPersisted() {
        guard let data = credentials.load(),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        activeStored = state.active.flatMap(validCredential)
        savedStored = state.saved.compactMap(validCredential)
        publish()
    }

    private func validCredential(_ credential: StoredCredential) -> StoredCredential? {
        switch credential {
        case .tv(let stored):
            return stored.refreshToken.isEmpty ? nil : credential
        case .browser(let browser):
            return browser.cookies.isEmpty || browser.account.name.isEmpty || !AccountParsing.hasBrowserLogin(browser.cookies)
                ? nil : credential
        }
    }

    private func persist() {
        let state = PersistedState(active: activeStored, saved: savedStored)
        do {
            let data = try JSONEncoder().encode(state)
            credentials.save(data)
        } catch {
            accountLogger.error("Failed to encode account state: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func publish() {
        account = activeStored?.account
        otherAccounts = savedStored.map(\.account)
        if cachedAccountPlaylistsIdentity != activeIdentity {
            cachedAccountPlaylists = []
            cachedAccountPlaylistsIdentity = nil
        }
    }

    // MARK: Sign-in

    /// Opens the sign-in sheet, which lets the user choose between signing in
    /// with a browser window or with YouTube's TV activation code.
    func presentSignIn() {
        isSignInPresented = true
    }

    /// Closes the sign-in sheet and abandons the pending attempt.
    func dismissSignIn() {
        cancelSignInAttempt()
        isSignInPresented = false
    }

    /// Abandons a pending TV device-code attempt but leaves the sign-in sheet
    /// open so the user can pick another sign-in method.
    func cancelSignInAttempt() {
        signInAttempt += 1
        signInTask?.cancel()
        signInTask = nil
        deviceCode = nil
        signInError = nil
        isStartingSignIn = false
        isWaitingForApproval = false
    }

    func startSignIn() {
        signInTask?.cancel()
        signInAttempt += 1
        let attempt = signInAttempt
        deviceCode = nil
        signInError = nil
        isStartingSignIn = true
        isWaitingForApproval = false
        signInTask = Task { [weak self] in
            guard let self else { return }
            do {
                let code = try await self.startLogin()
                guard !Task.isCancelled, self.signInAttempt == attempt else { return }
                self.deviceCode = code
                self.isStartingSignIn = false
                self.isWaitingForApproval = true
                NSWorkspace.shared.open(code.signInURL)
                await self.pollUntilApproved(code: code, attempt: attempt)
            } catch {
                guard !Task.isCancelled, self.signInAttempt == attempt else { return }
                self.isStartingSignIn = false
                self.isWaitingForApproval = false
                self.signInError = error.localizedDescription
            }
        }
    }

    /// Re-opens youtube.com/activate with the current code filled in.
    func reopenActivationPage() {
        if let code = deviceCode { NSWorkspace.shared.open(code.signInURL) }
    }

    private func pollUntilApproved(code: DeviceCode, attempt: Int) async {
        var interval = TimeInterval(max(1, code.interval))
        let deadline = Date().addingTimeInterval(TimeInterval(max(60, code.expiresIn)))
        while !Task.isCancelled, signInAttempt == attempt, Date() < deadline {
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled, signInAttempt == attempt else { return }
            do {
                switch try await pollLogin(code) {
                case .pending:
                    continue
                case .slowDown:
                    interval += 5
                case .approved(let grant):
                    guard signInAttempt == attempt else { return }
                    activate(grant.stored)
                    isWaitingForApproval = false
                    isSignInPresented = false
                    deviceCode = nil
                    signInTask = nil
                    onAccountActivated?()
                    return
                }
            } catch let error as APIError {
                // A definite answer from Google: the attempt is over.
                guard !Task.isCancelled, signInAttempt == attempt else { return }
                isWaitingForApproval = false
                signInError = error.localizedDescription
                return
            } catch {
                // Transient network trouble (offline, timeout, dropped
                // connection): the code is still valid, keep polling until the
                // deadline instead of ending the sign-in.
                guard !Task.isCancelled, signInAttempt == attempt else { return }
                continue
            }
        }
        if signInAttempt == attempt, isWaitingForApproval {
            isWaitingForApproval = false
            signInError = "The code expired. Try again."
        }
    }

    private func oauthPost(_ path: String, body: [String: Any]) async throws -> (Int, JSONValue) {
        guard let url = URL(string: "https://www.youtube.com/o/oauth2/\(path)") else { throw APIError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(AccountParsing.tvUserAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await oauthSession.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let value = (try? JSONValue.parse(data)) ?? .null
        return (status, value)
    }

    /// Step 1: get a code for the user to approve at youtube.com/activate.
    func startLogin() async throws -> DeviceCode {
        let deviceID = (0..<32).map { _ in String(format: "%x", Int.random(in: 0..<16)) }.joined()
        let (_, value) = try await oauthPost("device/code", body: [
            "client_id": AccountParsing.clientID,
            "scope": AccountParsing.scope,
            "device_id": deviceID,
            "device_model": "ytlr::",
        ])
        guard let code = AccountParsing.parseDeviceCode(value) else {
            if let error = value["error"]?.stringValue {
                throw APIError.message("Sign-in failed: \(error)")
            }
            throw APIError.message("Sign-in failed: YouTube did not return a sign-in code.")
        }
        return code
    }

    /// Step 2: poll until the user has approved the code. The grant stays
    /// inactive until the caller accepts it.
    func pollLogin(_ code: DeviceCode) async throws -> LoginPollResult {
        let (status, value) = try await oauthPost("token", body: [
            "client_id": AccountParsing.clientID,
            "client_secret": AccountParsing.clientSecret,
            "code": code.deviceCode,
            "grant_type": "http://oauth.net/grant_type/device/1.0",
        ])
        // Server-side trouble (rate limiting, temporary 5xx): not a final
        // answer from Google, so surface it as a transient network error and
        // keep the polling loop alive.
        if status == 429 || (500...599).contains(status) {
            throw URLError(.badServerResponse)
        }
        if let outcome = AccountParsing.parsePollOutcome(value) {
            switch outcome {
            case .pending: return .pending
            case .slowDown: return .slowDown
            case .expired: throw APIError.message("The code expired. Try again.")
            case .accessDenied: throw APIError.message("Sign-in was cancelled.")
            case .failed(let reason): throw APIError.message("Sign-in failed: \(reason)")
            }
        }
        let now = Int(Date().timeIntervalSince1970)
        guard let tokens = AccountParsing.parseTokens(value, now: now) else {
            throw APIError.message("Sign-in failed: no refresh token")
        }
        let account = (try? await fetchAccount(accessToken: tokens.accessToken))
            ?? AccountInfo(name: "YouTube account", handle: nil, avatar: nil)
        return .approved(LoginGrant(accessToken: tokens.accessToken, refreshToken: tokens.refreshToken,
                                    expiresAt: tokens.expiresAt, account: account))
    }

    /// Validates the cookies from the browser sign-in window and makes that
    /// account active. The web session is persisted with the account so the
    /// sign-in survives app restarts.
    func completeBrowserSignIn(cookies: [String: String]) async throws -> AccountInfo {
        guard isSignInPresented else { throw APIError.message("Sign-in was cancelled.") }
        guard AccountParsing.hasBrowserLogin(cookies) else {
            throw APIError.message("Sign-in isn't complete yet. Sign in to YouTube in the window, then choose Connect.")
        }
        let response = try await webCall("account/account_menu", body: [:], cookies: cookies)
        guard isSignInPresented else { throw APIError.message("Sign-in was cancelled.") }
        guard let info = AccountParsing.parseWebAccountInfo(response) else {
            throw APIError.message("YouTube didn't accept the browser session.")
        }
        signInAttempt += 1
        signInTask?.cancel()
        signInTask = nil
        deviceCode = nil
        signInError = nil
        isStartingSignIn = false
        isWaitingForApproval = false
        activate(BrowserAccount(cookies: cookies, account: info))
        isSignInPresented = false
        onAccountActivated?()
        return info
    }

    // MARK: Managing accounts

    /// Makes `next` the active account; the one it replaces stays signed in on
    /// the device so it can be switched back to without signing in again.
    func activate(_ next: StoredAccount) {
        activateCredential(.tv(next))
    }

    func activate(_ next: BrowserAccount) {
        activateCredential(.browser(next))
    }

    func activate(_ grant: LoginGrant) {
        activate(grant.stored)
        onAccountActivated?()
    }

    private func activateCredential(_ next: StoredCredential) {
        savedStored.removeAll { sameCredential($0, next) }
        if let previous = activeStored, !sameCredential(previous, next) {
            savedStored.insert(previous, at: 0)
        }
        activeStored = next
        persist()
        publish()
    }

    private func sameCredential(_ a: StoredCredential, _ b: StoredCredential) -> Bool {
        switch (a, b) {
        case (.tv(let x), .tv(let y)):
            return AccountParsing.sameAccount(x, y)
        case (.browser(let x), .browser(let y)):
            if let xSapisid = x.cookies["SAPISID"], !xSapisid.isEmpty, xSapisid == y.cookies["SAPISID"] { return true }
            return AccountParsing.sameAccountInfo(x.account, y.account)
        default:
            return false
        }
    }

    func switchAccount(to index: Int) {
        guard savedStored.indices.contains(index) else { return }
        let next = savedStored.remove(at: index)
        activateCredential(next)
        onAccountActivated?()
    }

    /// Signs every account out of this device, like youtube.com's "Sign out".
    func signOut() {
        signInAttempt &+= 1
        signInTask?.cancel()
        signInTask = nil
        accountPlaylistsTask?.cancel()
        accountPlaylistsTask = nil
        accountPlaylistsTaskIdentity = nil
        tokenRefreshTask?.task.cancel()
        tokenRefreshTask = nil
        webClientVersionCache = nil
        webSignatureTimestampCache = nil
        lastSyncSummary = nil
        activeStored = nil
        savedStored = []
        credentials.clear()
        publish()
    }

    private func revokeActive() {
        guard activeStored != nil else { return }
        activeStored = nil
        persist()
        publish()
        onSessionExpired?()
    }

    // MARK: Tokens & API clients

    /// Auth for the stream resolver: TV bearer tokens are refreshed here;
    /// browser accounts contribute their youtube.com session cookies.
    func playbackAuth() async -> PlaybackAuth? {
        guard let credential = activeStored else { return nil }
        switch credential {
        case .tv:
            guard let token = await accessToken() else { return nil }
            return .tv(accessToken: token)
        case .browser(let browser):
            return .browser(cookies: browser.cookies)
        }
    }

    /// A valid TV access token, refreshed when near expiry. Returns nil for
    /// browser-session accounts, when signed out, or when Google revoked the
    /// grant (which clears the account).
    func accessToken() async -> String? {
        guard let current = activeTVAccount else { return nil }
        let now = Int(Date().timeIntervalSince1970)
        if current.expiresAt > now, !current.accessToken.isEmpty { return current.accessToken }
        if let inflight = tokenRefreshTask, inflight.refreshToken == current.refreshToken {
            return await inflight.task.value
        }
        let refreshToken = current.refreshToken
        let task = Task { @MainActor [weak self] () -> String? in
            guard let self else { return nil }
            let result = await self.refreshAccessToken(for: current)
            if self.tokenRefreshTask?.refreshToken == refreshToken {
                self.tokenRefreshTask = nil
            }
            return result
        }
        tokenRefreshTask = (refreshToken, task)
        return await task.value
    }

    private func refreshAccessToken(for session: StoredAccount) async -> String? {
        guard let (status, value) = try? await oauthPost("token", body: [
            "client_id": AccountParsing.clientID,
            "client_secret": AccountParsing.clientSecret,
            "refresh_token": session.refreshToken,
            "grant_type": "refresh_token",
        ]) else { return nil }
        if let token = value["access_token"]?.stringValue, !token.isEmpty {
            guard var active = activeTVAccount, active.refreshToken == session.refreshToken else { return nil }
            let expiresIn = max(1, value["expires_in"]?.intValue ?? 3600)
            let leeway = expiresIn > 60 ? expiresIn - 60 : max(1, expiresIn / 2)
            active.accessToken = token
            active.expiresAt = Int(Date().timeIntervalSince1970) + leeway
            activeStored = .tv(active)
            persist()
            return token
        }
        // The grant was revoked from the Google account page.
        if status == 400 || status == 401, activeTVAccount?.refreshToken == session.refreshToken {
            revokeActive()
        }
        return nil
    }

    nonisolated static func makeTVContext(language: String, region: String,
                                          timeZone: TimeZone = .autoupdatingCurrent) -> [String: Any] {
        var client: [String: Any] = [
            "clientName": "TVHTML5",
            "clientVersion": AccountParsing.tvVersion,
            "hl": language,
            "gl": region,
        ]
        client.merge(AccountParsing.timeZoneContextFields(timeZone: timeZone)) { _, new in new }
        return ["client": client]
    }

    /// Authorized call to the TV Innertube client for the active account.
    func tvCall(_ endpoint: String, body: sending [String: Any]) async throws -> JSONValue {
        guard let token = await accessToken() else { throw APIError.message("Not signed in.") }
        return try await tvCall(endpoint, body: body, token: token)
    }

    private func tvCall(_ endpoint: String, body: sending [String: Any], token: String,
                        language: String? = nil) async throws -> JSONValue {
        let context = Self.makeTVContext(language: language ?? client.language, region: client.region)
        let payload = Self.mergeContext(body, context: context)
        let headers = [
            "User-Agent": AccountParsing.tvUserAgent,
            "Authorization": "Bearer \(token)",
            "X-YouTube-Client-Name": "7",
            "X-YouTube-Client-Version": AccountParsing.tvVersion,
            "Origin": "https://www.youtube.com",
        ]
        return try await client.post(endpoint: endpoint, payload: payload, headers: headers, session: networkSession)
    }

    /// Builds the TV request payload outside the caller's isolation domain, so
    /// the `sending` body is consumed here instead of being mutated on the
    /// main actor before crossing into the network layer.
    private nonisolated static func mergeContext(_ body: sending [String: Any], context: [String: Any]) -> [String: Any] {
        var payload = body
        payload["context"] = context
        return payload
    }

    /// Authorized call to the web Innertube client using the browser session's cookies.
    /// Uses the cookie-isolated session so browser accounts never leak cookies
    /// into the anonymous client or each other.
    private func webCall(_ endpoint: String, body: sending [String: Any], cookies: [String: String],
                         language: String? = nil) async throws -> JSONValue {
        try await client.call(endpoint, body: body, headers: AccountParsing.webAuthHeaders(cookies: cookies),
                              session: networkSession, language: language)
    }

    /// Calls `endpoint` with whichever credential is active: the TV OAuth
    /// bearer or the browser session cookies.
    private func authorizedCall(_ endpoint: String, body: sending [String: Any],
                                language: String? = nil) async throws -> JSONValue {
        guard let credential = activeStored else { throw APIError.message("Not signed in.") }
        switch credential {
        case .tv:
            guard let token = await accessToken() else { throw APIError.message("Not signed in.") }
            return try await tvCall(endpoint, body: body, token: token, language: language)
        case .browser(let browser):
            return try await webCall(endpoint, body: body, cookies: browser.cookies, language: language)
        }
    }

    /// Account profile from `account/accounts_list`.
    func fetchAccount(accessToken: String) async throws -> AccountInfo {
        let response = try await tvCall("account/accounts_list", body: ["accountReadMask": ["returnOwner": true]], token: accessToken)
        return AccountParsing.parseAccountInfo(response)
    }

    /// Refreshes the active account's profile (name, handle, avatar).
    func refreshProfile() async {
        guard let identity = activeIdentity, let credential = activeStored else { return }
        let info: AccountInfo?
        switch credential {
        case .tv:
            guard let token = await accessToken() else { return }
            info = try? await fetchAccount(accessToken: token)
        case .browser(let browser):
            let response = try? await webCall("account/account_menu", body: [:], cookies: browser.cookies)
            info = response.flatMap { AccountParsing.parseWebAccountInfo($0) }
        }
        guard let info, activeIdentity == identity, let current = activeStored else { return }
        switch current {
        case .tv(var stored):
            guard stored.account != info else { return }
            stored.account = info
            activeStored = .tv(stored)
        case .browser(var browser):
            guard browser.account != info else { return }
            browser.account = info
            activeStored = .browser(browser)
        }
        persist()
        publish()
    }

    // MARK: Feeds

    /// The signed-in user's personal home feed (YouTube's own recommendations).
    func homeFeed() async throws -> FeedPage {
        let response = try await authorizedCall("browse", body: ["browseId": "FEwhat_to_watch"])
        return AccountParsing.longVideos(InnerTubeParser.collectItems(response))
    }

    /// The signed-in user's subscriptions feed.
    func subscriptionsFeed() async throws -> FeedPage {
        let response = try await authorizedCall("browse", body: ["browseId": "FEsubscriptions"])
        return AccountParsing.longVideos(InnerTubeParser.collectItems(response))
    }

    /// Next page of the account's Home or Subscriptions feed. Like the first
    /// page, keeps only regular long-form videos with channel metadata.
    func feedContinue(_ token: String) async throws -> FeedPage {
        let response = try await authorizedCall("browse", body: ["continuation": token])
        return AccountParsing.longVideos(InnerTubeParser.collectItems(response))
    }

    func browseContinue(_ token: String) async throws -> FeedPage {
        let response = try await authorizedCall("browse", body: ["continuation": token])
        return InnerTubeParser.collectItems(response)
    }

    /// Channels the account is subscribed to (tabs of the TV subscriptions
    /// page, or the web subscriptions list for browser sessions).
    func subscribedChannels() async throws -> [ChannelItem] {
        guard let credential = activeStored else { return [] }
        switch credential {
        case .tv:
            let response = try await authorizedCall("browse", body: ["browseId": "FEsubscriptions"])
            return AccountParsing.parseSubscribedChannels(response)
        case .browser:
            let response = try await authorizedCall("browse", body: ["browseId": "FEchannels"])
            if response.pointer("/responseContext/mainAppWebResponseContext/loggedOut")?.boolValue == true {
                throw APIError.message("Your browser session expired. Sign in again to sync subscriptions.")
            }
            return InnerTubeParser.collectItems(response).items.compactMap { item in
                if case .channel(let channel) = item { return channel }
                return nil
            }
        }
    }

    // MARK: Subscriptions, likes

    func subscribe(channelID: String, on: Bool, library: LibraryStore) async throws {
        let identity = activeIdentity
        let key = accountKey
        _ = try await authorizedCall(on ? "subscription/subscribe" : "subscription/unsubscribe", body: ["channelIds": [channelID]])
        // The account may have changed while the request was in flight: don't
        // record the change against another account.
        guard let identity, activeIdentity == identity, accountKey == key else { return }
        noteAccountSubscription(channelID, on: on, library: library)
    }

    func like(videoID: String, kind: LikeKind) async throws {
        _ = try await authorizedCall("like/\(kind.rawValue)", body: ["target": ["videoId": videoID]])
    }

    /// Copies the account's subscriptions into the local list.
    func syncSubscriptions(into library: LibraryStore) async -> (added: Int, removed: Int)? {
        guard let identity = activeIdentity else { return nil }
        return await syncSubscriptions(into: library, identity: identity)
    }

    private func syncSubscriptions(into library: LibraryStore, identity: String) async -> (added: Int, removed: Int)? {
        guard isSignedIn, activeIdentity == identity, let key = accountKey else { return nil }
        guard let channels = try? await subscribedChannels() else { return nil }
        // The account may have been switched or signed out while the request
        // was in flight: never write another account's channels or record.
        guard activeIdentity == identity, accountKey == key else { return nil }
        var seenChannelIDs = Set<String>()
        let uniqueChannels = channels.filter { seenChannelIDs.insert($0.id).inserted }
        let ids = uniqueChannels.map(\.id)
        let subscribed = Set(library.subscriptions.map(\.channelID))
        let previous = library.accountSubscriptions()
        let plan = AccountParsing.planAccountSwitch(previous: previous, account: key, current: ids, subscribed: { subscribed.contains($0) })
        let added = Set(ids).subtracting(subscribed).count
        library.applySubscriptionChanges(
            remove: plan.remove,
            upsert: uniqueChannels.map { (channelID: $0.id, name: $0.name, avatar: $0.avatar) }
        )
        library.saveAccountSubscriptions(plan.record)
        return (added, plan.remove.count)
    }

    /// Keeps the account's record in step with a subscribe/unsubscribe made in the app.
    func noteAccountSubscription(_ channelID: String, on: Bool, library: LibraryStore) {
        guard let key = accountKey else { return }
        var record = library.accountSubscriptions().flatMap { $0.account == key ? $0 : nil }
            ?? AccountSubscriptionsRecord(account: key, channels: [], local: [])
        record.channels.removeAll { $0 == channelID }
        record.local.removeAll { $0 == channelID }
        if on { record.channels.append(channelID) }
        library.saveAccountSubscriptions(record)
    }

    // MARK: Search history

    /// Brings the account's recent searches (made on the phone, TV or web) into
    /// the local search history. YouTube offers them as the suggestions for an
    /// empty query when the request is signed in; signed out the list is empty.
    func syncSearchHistory(into library: LibraryStore) async -> Int {
        guard let identity = activeIdentity else { return 0 }
        return await syncSearchHistory(into: library, identity: identity)
    }

    private func syncSearchHistory(into library: LibraryStore, identity: String) async -> Int {
        guard isSignedIn, activeIdentity == identity, let credential = activeStored else { return 0 }
        let hl = client.language
        var request: URLRequest
        switch credential {
        case .tv:
            guard let token = await accessToken() else { return 0 }
            var components = URLComponents(string: "https://suggestqueries-clients6.youtube.com/complete/search")
            components?.queryItems = [
                URLQueryItem(name: "client", value: "youtube-lr"),
                URLQueryItem(name: "ds", value: "yt"),
                URLQueryItem(name: "xhr", value: "t"),
                URLQueryItem(name: "q", value: ""),
                URLQueryItem(name: "hl", value: hl),
            ]
            guard let url = components?.url else { return 0 }
            request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(AccountParsing.tvUserAgent, forHTTPHeaderField: "User-Agent")
        case .browser(let browser):
            var components = URLComponents(string: "https://suggestqueries-clients6.youtube.com/complete/search")
            components?.queryItems = [
                URLQueryItem(name: "client", value: "youtube"),
                URLQueryItem(name: "ds", value: "yt"),
                URLQueryItem(name: "xhr", value: "t"),
                URLQueryItem(name: "q", value: ""),
                URLQueryItem(name: "hl", value: hl),
            ]
            guard let url = components?.url else { return 0 }
            request = URLRequest(url: url)
            request.setValue(AccountParsing.cookieHeader(browser.cookies), forHTTPHeaderField: "Cookie")
            request.setValue(InnerTubeClient.browserUA, forHTTPHeaderField: "User-Agent")
        }
        guard activeIdentity == identity else { return 0 }
        guard let (data, response) = try? await networkSession.data(for: request, delegate: WatchHistoryRedirectBlocker()),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              let text = String(data: data, encoding: .utf8) else { return 0 }
        guard activeIdentity == identity else { return 0 }
        let queries = AccountParsing.parseSuggestedSearchesResponse(text)
        guard !queries.isEmpty else { return 0 }
        return library.mergeRemoteSearchHistory(queries)
    }

    // MARK: Account playlists

    /// The signed-in account's playlists (own and saved), incl. Watch later and Liked.
    func myPlaylists() async throws -> [PlaylistItem] {
        let identity = activeIdentity
        let response = try await authorizedCall("browse", body: ["browseId": "FEplaylist_aggregation"])
        let playlists = AccountParsing.parseAccountPlaylists(response)
        if let identity, activeIdentity == identity {
            cachedAccountPlaylists = playlists
            cachedAccountPlaylistsIdentity = identity
        }
        return playlists
    }

    /// Loads the account's playlists once per signed-in identity for sidebar
    /// shortcuts. Concurrent callers share one request; network errors keep
    /// the local shortcuts as a fallback.
    func refreshAccountPlaylistsIfNeeded() async {
        guard isSignedIn, let identity = activeIdentity else {
            cachedAccountPlaylists = []
            cachedAccountPlaylistsIdentity = nil
            accountPlaylistsTask = nil
            accountPlaylistsTaskIdentity = nil
            return
        }
        if cachedAccountPlaylistsIdentity == identity { return }
        if let task = accountPlaylistsTask, accountPlaylistsTaskIdentity == identity {
            _ = await task.value
            return
        }
        let task = Task<[PlaylistItem]?, Never> { [weak self] in
            guard let self else { return nil }
            return try? await self.myPlaylists()
        }
        accountPlaylistsTask = task
        accountPlaylistsTaskIdentity = identity
        _ = await task.value
        if accountPlaylistsTaskIdentity == identity {
            accountPlaylistsTask = nil
            accountPlaylistsTaskIdentity = nil
        }
    }

    /// A playlist as the signed-in account sees it (works for private/unlisted ones).
    func playlist(id: String) async throws -> PlaylistPage {
        let response = try await authorizedCall("browse", body: ["browseId": "VL\(id)"])
        return AccountParsing.parseAccountPlaylistPage(response, playlistID: id)
    }

    func addToAccountPlaylist(playlistID: String, videoID: String) async throws {
        try await editPlaylist(playlistID, actions: [["action": "ACTION_ADD_VIDEO", "addedVideoId": videoID]])
    }

    func removeFromAccountPlaylist(playlistID: String, videoID: String) async throws {
        try await editPlaylist(playlistID, actions: [["action": "ACTION_REMOVE_VIDEO_BY_VIDEO_ID", "removedVideoId": videoID]])
    }

    private func editPlaylist(_ playlistID: String, actions: [[String: Any]]) async throws {
        let response = try await authorizedCall("browse/edit_playlist", body: ["playlistId": playlistID, "actions": actions])
        if let status = response["status"]?.stringValue, status != "STATUS_SUCCEEDED" {
            throw APIError.message("Could not update the playlist (\(status)).")
        }
    }

    /// Which of the account's playlists already hold `video_id` (the save dialog).
    func playlistsContaining(videoID: String) async throws -> [String: Bool] {
        let response = try await authorizedCall("playlist/get_add_to_playlist", body: ["videoIds": [videoID]])
        return AccountParsing.parsePlaylistsContaining(response)
    }

    // MARK: Watch history

    /// Imports the account's YouTube watch history into the local history.
    /// Entries already in the local history keep their local position.
    /// Concurrent callers share one import so launch/activation/history-view
    /// refreshes cannot race or clear `isImportingHistory` early.
    func importWatchHistory(into library: LibraryStore, includeOlder: Bool = true) async -> Int {
        while true {
            guard let identity = activeIdentity else { return 0 }
            if isImportingHistory {
                let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<(identity: String, result: Int), Never>) in
                    historyImportWaiters.append(HistoryImportWaiter(identity: identity, continuation: continuation))
                }
                // An account switch during the in-flight run restarts the
                // import for the newly active account instead of returning
                // stale results.
                if outcome.identity == identity, activeIdentity == identity {
                    return outcome.result
                }
                continue
            }
            isImportingHistory = true
            let result = await performWatchHistoryImport(into: library, identity: identity, includeOlder: includeOlder)
            isImportingHistory = false
            let waiters = historyImportWaiters
            historyImportWaiters.removeAll()
            for waiter in waiters {
                waiter.continuation.resume(returning: (identity, result))
            }
            return result
        }
    }

    /// Safety bounds for walking FEhistory. YouTube pages hold roughly 100–150
    /// entries, so 100 pages covers far more than the library's 5,000-entry
    /// cap while keeping a malformed/repeating continuation from looping.
    private static let maxHistoryImportPages = 100
    private static let maxHistoryImportEntries = LibraryStore.defaultMaxHistoryEntries

    private func performWatchHistoryImport(into library: LibraryStore, identity: String, includeOlder: Bool) async -> Int {
        guard isSignedIn, activeIdentity == identity else { return 0 }
        let existingHistoryIDs = Set(library.history.lazy.map(\.video.id))
        // Once a full scan for this account has populated the library, later
        // automatic refreshes walk from the newest page only until they reach
        // an entry already present. Missing reconciliation metadata (upgrade
        // or account switch) and legacy rows still trigger a full backfill.
        let timeZoneSynced = library.kvValue(forKey: Self.historyTimeZoneSyncKey) != nil
        let canStopAtKnownEntry = !existingHistoryIDs.isEmpty
            && library.kvValue(forKey: Self.historySyncAccountKey) == identity
            && timeZoneSynced
            && !library.hasLegacyImportedHistory
        var requestedIDs = Set<String>()
        var allFresh: [RemoteHistoryEntry] = []
        var continuation: String?
        var carriedDay: Int?
        var carriedPrecision: HistoryDatePrecision?
        var carriedDateLabel: String?
        var seenTokens = Set<String>()
        var pagesFetched = 0
        var scanComplete = false
        let pageLimit = includeOlder ? Self.maxHistoryImportPages : 1

        while !Task.isCancelled,
              pagesFetched < pageLimit,
              allFresh.count < Self.maxHistoryImportEntries {
            let body: [String: Any] = continuation.map { ["continuation": $0] } ?? ["browseId": "FEhistory"]
            let response: JSONValue
            do {
                if let historyPageFetcher {
                    response = try await historyPageFetcher(body)
                } else {
                    // Force English section labels ("Today", "Yesterday",
                    // weekdays, "Dec 16") so date placement does not depend on
                    // the interface language configured in Settings.
                    response = try await authorizedCall("browse", body: body, language: Self.historyImportLanguage)
                }
            } catch {
                // A transient failure after some pages still imports everything
                // fetched so far; the next sync picks up older pages.
                break
            }
            guard activeIdentity == identity else { return 0 }
            if response.pointer("/responseContext/mainAppWebResponseContext/loggedOut")?.boolValue == true { break }
            pagesFetched += 1
            let page = AccountParsing.parseHistoryPage(
                response,
                carriedWatchedDay: carriedDay,
                carriedPrecision: carriedPrecision,
                carriedDateLabel: carriedDateLabel
            )
            carriedDay = page.trailingWatchedDay
            carriedPrecision = page.trailingPrecision
            carriedDateLabel = page.trailingDateLabel
            let pageHasKnownEntry = canStopAtKnownEntry
                && page.entries.contains { existingHistoryIDs.contains($0.video.id) }
            allFresh.append(contentsOf: page.entries.filter { requestedIDs.insert($0.video.id).inserted })
            if pageHasKnownEntry {
                scanComplete = true
                break
            }
            guard let next = page.continuation, next != continuation,
                  !next.isEmpty, seenTokens.insert(next).inserted else {
                scanComplete = true
                break
            }
            continuation = next
            if allFresh.count >= Self.maxHistoryImportEntries
                || (includeOlder && pagesFetched >= pageLimit) {
                scanComplete = true
            }
        }
        if scanComplete, !allFresh.isEmpty, activeIdentity == identity {
            library.setKV(identity, forKey: Self.historySyncAccountKey)
            library.setKV("1", forKey: Self.historyTimeZoneSyncKey)
        }
        let capped = Array(allFresh.prefix(Self.maxHistoryImportEntries))
        guard !capped.isEmpty, activeIdentity == identity else { return 0 }
        return library.mergeRemoteHistory(capped, importedAt: Int(Date().timeIntervalSince1970))
    }

    /// The Shorts feed. Signed-in accounts get YouTube's account-specific
    /// Shorts suggestions through the authorized client; signed-out users fall
    /// back to the anonymous seedless/seeded sequence.
    func shortsFeed(token: String? = nil, seed: String? = nil) async throws -> (items: [VideoItem], continuation: String?) {
        guard isSignedIn else {
            return try await InnerTubeClient.shared.shortsFeed(token: token, seed: seed)
        }
        return try await InnerTubeClient.shared.shortsFeed(token: token, seed: seed) { [weak self] endpoint, body in
            guard let self else { throw APIError.message("Not signed in.") }
            return try await self.authorizedCall(endpoint, body: body)
        }
    }

    /// Player response for watch-history reporting. TV accounts use the
    /// TVHTML5 OAuth client; browser-session accounts ask the web player with
    /// their cookies, matching the client whose `playbackTracking` URLs will
    /// be pinged. Also returns the client version used for the matching stats
    /// pings (the watch-history stats pipeline silently drops stale versions).
    func watchHistoryPlayerResponse(videoID: String, auth: PlaybackAuth) async throws -> (response: JSONValue, clientVersion: String) {
        switch auth {
        case .tv(let token):
            let response = try await tvPlaybackPlayerResponse(videoID: videoID, token: token)
            return (response, AccountParsing.tvPlaybackVersion)
        case .browser(let cookies):
            let bootstrap = await webWatchHistoryBootstrap(videoID: videoID, cookies: cookies)
            var payload: [String: Any] = [
                "videoId": videoID, "contentCheckOk": true, "racyCheckOk": true,
                "context": ["client": [
                    "clientName": "WEB",
                    "clientVersion": bootstrap.version,
                    "hl": client.language,
                    "gl": client.region,
                ]],
            ]
            if let sts = bootstrap.signatureTimestamp {
                payload["playbackContext"] = [
                    "contentPlaybackContext": [
                        "signatureTimestamp": sts,
                        "html5Preference": "HTML5_PREF_WANTS",
                    ],
                ]
            }
            var headers = AccountParsing.webAuthHeaders(cookies: cookies)
            headers["Origin"] = "https://www.youtube.com"
            headers["X-YouTube-Client-Name"] = "1"
            headers["X-YouTube-Client-Version"] = bootstrap.version
            let response = try await client.post(
                endpoint: "player", payload: payload, headers: headers, session: networkSession
            )
            return (response, bootstrap.version)
        }
    }

    /// Live WEB client version (cached 1h, scraped from the embed ytcfg) and
    /// player signature timestamp (cached 6h, scraped from the player bundle).
    /// Falls back to the built-in version / no playbackContext when scraping
    /// fails; watch-history reporting still degrades to a best-effort ping.
    private func webWatchHistoryBootstrap(videoID: String,
                                          cookies: [String: String]) async -> (version: String, signatureTimestamp: Int?) {
        let now = Date()
        let versionFresh = webClientVersionCache.map { now.timeIntervalSince($0.fetchedAt) < 3600 } ?? false
        let signatureFresh = webSignatureTimestampCache.map { now.timeIntervalSince($0.fetchedAt) < 6 * 3600 } ?? false
        var version = versionFresh ? (webClientVersionCache?.version ?? InnerTubeClient.webVersion) : InnerTubeClient.webVersion
        var signature = signatureFresh ? webSignatureTimestampCache?.value : nil
        if versionFresh, signatureFresh { return (version, signature) }

        var embedHTML: String?
        if !versionFresh || !signatureFresh {
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "/;:")
            let encodedID = videoID.addingPercentEncoding(withAllowedCharacters: allowed) ?? videoID
            if let url = URL(string: "https://www.youtube.com/embed/\(encodedID)") {
                var request = URLRequest(url: url)
                request.timeoutInterval = 10
                request.setValue(InnerTubeClient.browserUA, forHTTPHeaderField: "User-Agent")
                request.setValue(AccountParsing.cookieHeader(cookies), forHTTPHeaderField: "Cookie")
                if let (data, response) = try? await networkSession.data(for: request, delegate: WatchHistoryRedirectBlocker()),
                   let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    embedHTML = String(data: data, encoding: .utf8)
                }
            }
        }
        if !versionFresh, let html = embedHTML, let live = AccountParsing.parseWebClientVersion(html), !live.isEmpty {
            version = live
            webClientVersionCache = (live, now)
        }
        if !signatureFresh, let html = embedHTML,
           let scriptURL = AccountParsing.parseWebPlayerScriptURL(html) {
            let headers = [
                "User-Agent": InnerTubeClient.browserUA,
            ]
            if let js = try? await client.getText(scriptURL, headers: headers, session: networkSession),
               let live = AccountParsing.parseSignatureTimestamp(js) {
                signature = live
                webSignatureTimestampCache = (live, now)
            }
        }
        return (version, signature ?? webSignatureTimestampCache?.value)
    }

    /// Sends one `/api/stats/playback` or `/api/stats/watchtime` ping for the
    /// active account. TV pings use a freshly refreshed OAuth bearer token;
    /// web pings use the browser session's cookies (stats endpoints expect the
    /// Cookie header only, not SAPISIDHASH authorization). Best-effort with one
    /// retry on 5xx/network failure and redirects disabled so cookies can never
    /// follow a redirect off YouTube.
    func sendWatchHistoryPing(url: URL, videoID: String, auth: PlaybackAuth,
                              expectedIdentity: String? = nil) async -> Bool {
        guard isSignedIn,
              expectedIdentity == nil || activeIdentity == expectedIdentity,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "youtube.com" || host.hasSuffix(".youtube.com") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        var refererComponents = URLComponents(string: "https://www.youtube.com/watch")
        refererComponents?.queryItems = [URLQueryItem(name: "v", value: videoID)]
        request.setValue(refererComponents?.url?.absoluteString ?? "https://www.youtube.com", forHTTPHeaderField: "Referer")
        switch auth {
        case .tv:
            guard let token = await accessToken() else { return false }
            guard expectedIdentity == nil || activeIdentity == expectedIdentity else { return false }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(AccountParsing.tvPlaybackUserAgent, forHTTPHeaderField: "User-Agent")
        case .browser(let cookies):
            request.setValue(AccountParsing.cookieHeader(cookies), forHTTPHeaderField: "Cookie")
            request.setValue(AccountParsing.webStatsUserAgent, forHTTPHeaderField: "User-Agent")
        }
        let redirectBlocker = WatchHistoryRedirectBlocker()
        for attempt in 0..<2 {
            do {
                let (_, response) = try await networkSession.data(for: request, delegate: redirectBlocker)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(status) { return true }
                if attempt == 0, (500..<600).contains(status) { continue }
                return false
            } catch {
                if attempt == 0 { continue }
                return false
            }
        }
        return false
    }

    /// The TV client's player response for a video, as the account. Carries the
    /// `playbackTracking` URLs that watch history is reported to.
    func tvPlaybackPlayerResponse(videoID: String, token: String) async throws -> JSONValue {
        let payload: [String: Any] = [
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "context": ["client": [
                "clientName": "TVHTML5",
                "clientVersion": AccountParsing.tvPlaybackVersion,
                "deviceMake": "Samsung",
                "deviceModel": "UKS9800",
                "osName": "Tizen",
                "osVersion": "2.4.0",
                "userAgent": AccountParsing.tvPlaybackUserAgent,
                "hl": client.language,
                "gl": client.region,
            ]],
        ]
        let headers = [
            "User-Agent": AccountParsing.tvPlaybackUserAgent,
            "Authorization": "Bearer \(token)",
            "X-YouTube-Client-Name": "7",
            "X-YouTube-Client-Version": AccountParsing.tvPlaybackVersion,
            "Origin": "https://www.youtube.com",
        ]
        return try await client.post(endpoint: "player", payload: payload, headers: headers)
    }

    // MARK: Sync orchestration

    @ObservationIgnored private var syncWaiters: [CheckedContinuation<Void, Never>] = []

    /// Pulls the account's subscriptions, searches and watch history into the
    /// local library. Called after sign-in, after switching accounts, and on a
    /// manual refresh. Concurrent requests are coalesced: callers wait for a
    /// run of the currently active account, and an account switch in the
    /// middle of a run is detected, the stale results dropped, and the run
    /// repeated for the new account.
    func syncEverything(into library: LibraryStore, settings: AppSettingsData) async {
        guard isSignedIn else { return }
        if isSyncing {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                syncWaiters.append(continuation)
            }
            return
        }
        isSyncing = true
        lastSyncSummary = nil
        var attempts = 0
        while attempts < 8 {
            attempts += 1
            guard let identity = activeIdentity else { break }
            let summary = await runSync(identity: identity, into: library, settings: settings)
            // Account switched or signed out while syncing: results for the
            // previous identity were dropped, run again for the new one.
            if activeIdentity != identity { continue }
            lastSyncSummary = summary
            break
        }
        isSyncing = false
        let waiters = syncWaiters
        syncWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func runSync(identity: String, into library: LibraryStore, settings: AppSettingsData) async -> String {
        let subs = await syncSubscriptions(into: library, identity: identity)
        guard activeIdentity == identity else { return "" }
        var searches = 0
        if settings.searchHistoryEnabled {
            searches = await syncSearchHistory(into: library, identity: identity)
        }
        guard activeIdentity == identity else { return "" }
        let history = await importWatchHistory(into: library, includeOlder: true)
        guard activeIdentity == identity else { return "" }
        var parts: [String] = []
        if let subs {
            if subs.added > 0 { parts.append("\(subs.added) subscription\(subs.added == 1 ? "" : "s") added") }
            if subs.removed > 0 { parts.append("\(subs.removed) removed") }
        }
        if searches > 0 { parts.append("\(searches) recent search\(searches == 1 ? "" : "es")") }
        if history > 0 { parts.append("\(history) history entr\(history == 1 ? "y" : "ies")") }
        return parts.isEmpty ? "Account is up to date" : parts.joined(separator: ", ")
    }
}


/// Prevents watch-history stats pings from following redirects, which could
/// otherwise replay the explicit Cookie header against another host.
private final class WatchHistoryRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
