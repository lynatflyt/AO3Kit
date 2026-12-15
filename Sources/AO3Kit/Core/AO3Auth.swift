import Foundation
import SwiftSoup

/// Authentication state for AO3
public enum AO3AuthState: Sendable, Equatable {
    case loggedOut
    case loggedIn(username: String)

    public var isLoggedIn: Bool {
        if case .loggedIn = self { return true }
        return false
    }

    public var username: String? {
        if case .loggedIn(let username) = self { return username }
        return nil
    }
}

// MARK: - Notifications

public extension Notification.Name {
    /// Posted when the AO3 session expires (detected passively during page loads)
    static let ao3SessionExpired = Notification.Name("AO3SessionExpired")

    /// Posted when AO3 auth state changes for any reason
    static let ao3AuthStateChanged = Notification.Name("AO3AuthStateChanged")
}

/// Actor for managing AO3 authentication, CSRF tokens, bookmarks, kudos, and hit recording.
public actor AO3Auth {
    public static let shared = AO3Auth()

    private static let loginURL = "\(AO3Utils.baseURL)/users/login"
    private static let tokenDispenserURL = "\(AO3Utils.baseURL)/token_dispenser.json"
    private static let kudosURL = "\(AO3Utils.baseURL)/kudos.js"
    private static let ao3Domain = "archiveofourown.org"

    private static let usersPathRegex = try! NSRegularExpression(pattern: #"/users/([^/?#]+)"#)
    private static let pseudInputRegex = try! NSRegularExpression(
        pattern: #"name=["']bookmark\[pseud_id\]["'][^>]*value=["'](\d+)["']|value=["'](\d+)["'][^>]*name=["']bookmark\[pseud_id\]["']"#
    )
    private static let pseudSelectOptionRegex = try! NSRegularExpression(
        pattern: #"<option[^>]*selected[^>]*value=["'](\d+)["']|<option[^>]*value=["'](\d+)["'][^>]*selected"#
    )
    private static let authTokenInputRegex = try! NSRegularExpression(
        pattern: #"name=["']authenticity_token["'][^>]*value=["']([^"']+)["']|value=["']([^"']+)["'][^>]*name=["']authenticity_token["']"#
    )

    private(set) public var state: AO3AuthState = .loggedOut

    /// Whether the user is currently believed to be logged in.
    public var isLoggedIn: Bool {
        state.isLoggedIn
    }

    /// The current CSRF token fetched from `/token_dispenser.json` or an AO3 page.
    private(set) public var csrfToken: String?

    /// Cached default `pseud_id` for the logged-in user (avoids extra GETs on subsequent bookmarks).
    private var cachedPseudID: String?

    /// Work IDs whose hits have already been reported during the current AO3 hit window (rolls at 03:00 UTC).
    private var recordedHitDayKey: Int = 0
    private var recordedHitWorkIDs: Set<Int> = []

    private init() {}

    // MARK: - Login

    /// Attempts to log in to AO3 with the given credentials.
    /// Uses `/token_dispenser.json` for CSRF and suppresses the post-login 302 dashboard redirect.
    public func login(username: String, password: String, rememberMe: Bool = true) async throws {
        // Step 1: Fetch lightweight JSON CSRF token (~100 bytes instead of full HTML login page)
        let token = try await refreshCSRFToken()

        // Step 2: POST credentials without following the post-login redirect to the full dashboard
        var formData: [String: String] = [
            "authenticity_token": token,
            "user[login]": username,
            "user[password]": password,
            "commit": "Log In"
        ]
        if rememberMe {
            formData["user[remember_me]"] = "1"
        }

        let response = try await AO3Utils.post(
            Self.loginURL,
            formData: formData,
            followRedirects: false
        )

        // Step 3: Fast path — AO3 returns 302 redirecting to /users/<username> on success
        if (300...399).contains(response.statusCode) {
            if let location = response.redirectLocation,
               let redirectUsername = Self.extractUsername(fromPath: location) {
                setLoggedIn(username: redirectUsername)
                return
            }

            if let detectedUsername = await checkSessionFromCookies() {
                setLoggedIn(username: detectedUsername)
                return
            }

            // Cookies are present and server redirected without error
            if hasSessionCookies() {
                setLoggedIn(username: username)
                return
            }
        }

        // Step 4: Parse HTML response (e.g., 200 with validation/flash errors)
        guard let body = String(data: response.data, encoding: .utf8) else {
            throw AO3Exception.noBodyReturned
        }

        let document = try SwiftSoup.parse(body)

        if let tokenFromPage = Self.extractCSRFToken(from: document) {
            csrfToken = tokenFromPage
        }

        for flash in try document.select("div.flash") {
            let flashText = try flash.text()
            if flashText.contains("already logged in"),
               let extractedUsername = Self.extractUsername(from: document) {
                setLoggedIn(username: extractedUsername)
                return
            }
        }

        if let errorDiv = try document.select("div.flash.error").first() {
            throw AO3Exception.authenticationFailed(try errorDiv.text())
        }

        if let extractedUsername = Self.extractUsername(from: document) {
            setLoggedIn(username: extractedUsername)
            return
        }

        if response.statusCode == 200,
           let detectedUsername = await checkSessionFromCookies() {
            setLoggedIn(username: detectedUsername)
            return
        }

        throw AO3Exception.authenticationFailed("Login failed for unknown reason. Status: \(response.statusCode)")
    }

    // MARK: - Logout

    /// Logs out by clearing all AO3 cookies and cached session state.
    /// Sending zero session cookies when logged out also enables nginx cache hits for public pages.
    public func logout() async {
        clearAO3Cookies()
        csrfToken = nil
        cachedPseudID = nil
        state = .loggedOut
        postAuthStateChanged()
    }

    // MARK: - Bookmarks

    /// Creates a bookmark for a work on AO3.
    /// Uses cached `pseud_id` or the lightweight `/works/:id/bookmarks/new.js` endpoint instead of fetching the full work HTML,
    /// and suppresses the post-create 302 redirect.
    public func createBookmark(_ bookmark: AO3Bookmark) async throws -> AO3BookmarkResult {
        guard case .loggedIn = state else {
            throw AO3Exception.notAuthenticated
        }

        let pseudID = try await resolvePseudID(forWorkID: bookmark.workID)
        let token = try await validCSRFToken()

        return try await submitBookmark(bookmark, pseudID: pseudID, csrfToken: token, allowRetry: true)
    }

    private func submitBookmark(
        _ bookmark: AO3Bookmark,
        pseudID: String,
        csrfToken: String,
        allowRetry: Bool
    ) async throws -> AO3BookmarkResult {
        let formData = bookmark.toFormData(pseudID: pseudID, csrfToken: csrfToken)
        let bookmarkURL = "\(AO3Utils.baseURL)/works/\(bookmark.workID)/bookmarks"

        let response = try await AO3Utils.post(
            bookmarkURL,
            formData: formData,
            headers: ["X-CSRF-Token": csrfToken],
            followRedirects: false
        )

        // 302 redirect to /bookmarks/:id indicates successful creation
        if (300...399).contains(response.statusCode) {
            return .created
        }

        // 422 often indicates an expired CSRF token; refresh once via token_dispenser.json and retry
        if response.statusCode == 422, allowRetry {
            let freshToken = try await refreshCSRFToken()
            return try await submitBookmark(bookmark, pseudID: pseudID, csrfToken: freshToken, allowRetry: false)
        }

        if response.statusCode == 200 {
            if let body = String(data: response.data, encoding: .utf8) {
                if body.localizedCaseInsensitiveContains("already bookmarked") {
                    return .alreadyExists
                }
                let document = try SwiftSoup.parse(body)
                if let errorDiv = try document.select("div.flash.error, #error").first() {
                    let message = try errorDiv.text()
                    if message.localizedCaseInsensitiveContains("already bookmarked") {
                        return .alreadyExists
                    }
                    throw AO3Exception.generic("Bookmark failed: \(message)")
                }
            }
            return .created
        }

        throw AO3Exception.invalidStatusCode(response.statusCode, "Failed to create bookmark")
    }

    /// Resolves the logged-in user's default `pseud_id` using the lightweight `bookmarks/new.js` dynamic form endpoint.
    private func resolvePseudID(forWorkID workID: Int) async throws -> String {
        if let cachedPseudID, !cachedPseudID.isEmpty {
            return cachedPseudID
        }

        let newJSURL = "\(AO3Utils.baseURL)/works/\(workID)/bookmarks/new.js"
        let response = try await AO3Utils.get(
            newJSURL,
            headers: [
                "Accept": "text/javascript, application/javascript, */*; q=0.1",
                "X-Requested-With": "XMLHttpRequest"
            ],
            followRedirects: false
        )

        guard response.statusCode == 200,
              let rawJS = String(data: response.data, encoding: .utf8) else {
            if (300...399).contains(response.statusCode) {
                throw AO3Exception.notAuthenticated
            }
            throw AO3Exception.invalidStatusCode(response.statusCode, "Failed to fetch bookmark form")
        }

        // Unescape JS string escapes (`\"` -> `"`, `\/` -> `/`) emitted by Rails `escape_javascript`
        let unescaped = rawJS
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\'", with: "'")
            .replacingOccurrences(of: "\\/", with: "/")

        if let extractedToken = Self.firstCaptureGroup(matching: Self.authTokenInputRegex, in: unescaped) {
            csrfToken = extractedToken
        }

        if let extractedPseudID = Self.firstCaptureGroup(matching: Self.pseudInputRegex, in: unescaped)
            ?? Self.firstCaptureGroup(matching: Self.pseudSelectOptionRegex, in: unescaped) {
            cachedPseudID = extractedPseudID
            return extractedPseudID
        }

        // Fallback: check any <select name="bookmark[pseud_id]"> first option value
        if let selectStart = unescaped.range(of: "bookmark[pseud_id]") {
            let tail = String(unescaped[selectStart.upperBound...])
            let doc = try SwiftSoup.parseBodyFragment("<select \(tail)")
            if let optionValue = try doc.select("option").first()?.attr("value"), !optionValue.isEmpty {
                cachedPseudID = optionValue
                return optionValue
            }
        }

        throw AO3Exception.generic("Could not find pseud_id - you may need to log in")
    }

    /// Deletes a bookmark for a work.
    public func deleteBookmark(workID: Int) async throws {
        guard case .loggedIn = state else {
            throw AO3Exception.notAuthenticated
        }
        throw AO3Exception.generic("deleteBookmark not yet implemented")
    }

    // MARK: - Kudos

    /// Leaves kudos on a work via `POST /kudos.js`.
    /// Reuses the cached CSRF token (or fetches `/token_dispenser.json`), uses the shared URLSession,
    /// and automatically retries once if AO3 reports `422 auth_error`.
    public func leaveKudos(workID: Int) async throws -> Bool {
        let token = try await validCSRFToken()
        return try await submitKudos(workID: workID, token: token, allowRetry: true)
    }

    private func submitKudos(workID: Int, token: String, allowRetry: Bool) async throws -> Bool {
        let formData: [String: String] = [
            "authenticity_token": token,
            "kudo[commentable_id]": String(workID),
            "kudo[commentable_type]": "Work"
        ]

        let response = try await AO3Utils.post(
            Self.kudosURL,
            formData: formData,
            headers: [
                "X-CSRF-Token": token,
                "X-Requested-With": "XMLHttpRequest",
                "Accept": "text/javascript, application/json, */*; q=0.1"
            ],
            followRedirects: false
        )

        if response.statusCode == 201 {
            return true
        }

        if response.statusCode == 422 {
            if let responseBody = String(data: response.data, encoding: .utf8),
               responseBody.contains("auth_error") {
                if allowRetry {
                    let freshToken = try await refreshCSRFToken()
                    return try await submitKudos(workID: workID, token: freshToken, allowRetry: false)
                }
                throw AO3Exception.csrfTokenExpired
            }
            // Any other 422 means kudos were already left on this work
            return true
        }

        throw AO3Exception.invalidStatusCode(response.statusCode, "Failed to leave kudos")
    }

    // MARK: - Hit Recording

    /// Records a work hit via AO3's native JSON endpoint (`POST /works/:id/hit_count.json`).
    /// Deduplicates locally using AO3's daily window (rolling at 03:00 UTC) so repeat chapter opens don't spam the endpoint.
    public func recordHit(workID: Int) async {
        let currentDayKey = Self.ao3HitDayKey(for: Date())
        if currentDayKey != recordedHitDayKey {
            recordedHitDayKey = currentDayKey
            recordedHitWorkIDs.removeAll(keepingCapacity: true)
        }

        guard !recordedHitWorkIDs.contains(workID) else { return }
        recordedHitWorkIDs.insert(workID)

        let hitURL = "\(AO3Utils.baseURL)/works/\(workID)/hit_count.json"
        _ = try? await AO3Utils.post(
            hitURL,
            formData: [:],
            headers: [
                "Accept": "application/json",
                "X-Requested-With": "XMLHttpRequest"
            ],
            followRedirects: false
        )
    }

    /// Computes a day index that rolls over at 03:00 UTC to match OTW Archive's `RedisHitCounter`.
    private static func ao3HitDayKey(for date: Date) -> Int {
        let shifted = date.timeIntervalSince1970 - (3 * 3600)
        return Int(floor(shifted / 86_400))
    }

    // MARK: - Session & CSRF

    /// Checks if there's an existing valid session and updates state accordingly.
    @discardableResult
    public func checkExistingSession() async -> AO3AuthState {
        guard hasSessionCookies() else {
            state = .loggedOut
            return state
        }

        do {
            let response = try await AO3Utils.get(AO3Utils.baseURL)
            guard response.statusCode == 200,
                  let body = String(data: response.data, encoding: .utf8) else {
                state = .loggedOut
                return state
            }

            let document = try SwiftSoup.parse(body)
            if let token = Self.extractCSRFToken(from: document) {
                csrfToken = token
            }

            if let username = Self.extractUsername(from: document) {
                setLoggedIn(username: username)
            } else {
                cachedPseudID = nil
                state = .loggedOut
            }
        } catch {
            state = .loggedOut
        }

        return state
    }

    /// Refreshes the CSRF token via AO3's lightweight `GET /token_dispenser.json` endpoint (~100 bytes),
    /// avoiding a full homepage HTML download and parse.
    public func refreshCSRFToken() async throws -> String {
        let response = try await AO3Utils.get(
            Self.tokenDispenserURL,
            headers: ["Accept": "application/json"]
        )

        if response.statusCode == 200 {
            struct TokenPayload: Decodable {
                let token: String
            }
            if let payload = try? AO3Utils.jsonDecoder.decode(TokenPayload.self, from: response.data),
               !payload.token.isEmpty {
                csrfToken = payload.token
                return payload.token
            }
        }

        // Fallback to scraping homepage meta tag only if token_dispenser fails unexpectedly
        let fallback = try await AO3Utils.get(AO3Utils.baseURL)
        guard fallback.statusCode == 200,
              let body = String(data: fallback.data, encoding: .utf8) else {
            throw AO3Exception.invalidStatusCode(fallback.statusCode, "Failed to fetch CSRF token")
        }

        let document = try SwiftSoup.parse(body)
        guard let token = Self.extractCSRFToken(from: document) else {
            throw AO3Exception.csrfTokenNotFound
        }

        csrfToken = token
        return token
    }

    private func validCSRFToken() async throws -> String {
        if let csrfToken, !csrfToken.isEmpty {
            return csrfToken
        }
        return try await refreshCSRFToken()
    }

    // MARK: - Passive Session Validation

    /// Validates the current session against a username passively extracted from an AO3 page.
    public func validateSessionWithUsername(_ foundUsername: String?) {
        guard case .loggedIn(let expectedUsername) = state else { return }

        if let foundUsername {
            if foundUsername != expectedUsername {
                setLoggedIn(username: foundUsername)
                postAuthStateChanged()
            }
        } else {
            cachedPseudID = nil
            state = .loggedOut
            postSessionExpired()
        }
    }

    /// Extracts the logged-in username from a parsed AO3 HTML document.
    public static func extractUsername(from document: Document) -> String? {
        do {
            // Fast path: scope to nav#greeting first (present on every logged-in AO3 page)
            guard let greeting = try document.getElementById("greeting") else {
                return nil
            }

            if let greetingLink = try greeting.select("a.dropdown-toggle").first() {
                let greetingText = try greetingLink.text()
                if greetingText.hasPrefix("Hi, ") {
                    let afterHi = greetingText.dropFirst(4)
                    if let exclamationIndex = afterHi.firstIndex(of: "!") {
                        return String(afterHi[..<exclamationIndex])
                    }
                }
            }

            if let userLink = try greeting.select("a[href*='/users/']").first() {
                let href = try userLink.attr("href")
                if let username = extractUsername(fromPath: href) {
                    return username
                }
            }
        } catch {
            // Best-effort extraction
        }

        return nil
    }

    /// Extracts a CSRF token from a parsed AO3 HTML document's `<meta name="csrf-token">` tag.
    private static func extractCSRFToken(from document: Document) -> String? {
        guard let metaTag = try? document.select("meta[name=csrf-token]").first(),
              let token = try? metaTag.attr("content"),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    /// Extracts `<username>` from a `/users/<username>` URL or path string.
    private static func extractUsername(fromPath path: String) -> String? {
        let range = NSRange(path.startIndex..., in: path)
        guard let match = usersPathRegex.firstMatch(in: path, range: range),
              let captureRange = Range(match.range(at: 1), in: path) else {
            return nil
        }
        let raw = String(path[captureRange])
        // Ignore non-user routes such as /users/login or /users/logout
        if raw == "login" || raw == "logout" || raw == "new" {
            return nil
        }
        return raw.removingPercentEncoding ?? raw
    }

    private static func firstCaptureGroup(matching regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        for group in 1..<match.numberOfRanges {
            if let captureRange = Range(match.range(at: group), in: text) {
                let value = String(text[captureRange])
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    private func setLoggedIn(username: String) {
        if case .loggedIn(let existing) = state, existing != username {
            cachedPseudID = nil
        }
        state = .loggedIn(username: username)
    }

    private func postAuthStateChanged() {
        Task { @MainActor in
            NotificationCenter.default.post(name: .ao3AuthStateChanged, object: nil)
        }
    }

    private func postSessionExpired() {
        Task { @MainActor in
            NotificationCenter.default.post(name: .ao3SessionExpired, object: nil)
            NotificationCenter.default.post(name: .ao3AuthStateChanged, object: nil)
        }
    }

    private func checkSessionFromCookies() async -> String? {
        do {
            let response = try await AO3Utils.get(AO3Utils.baseURL)
            guard response.statusCode == 200,
                  let body = String(data: response.data, encoding: .utf8) else {
                return nil
            }
            let document = try SwiftSoup.parse(body)
            if let token = Self.extractCSRFToken(from: document) {
                csrfToken = token
            }
            return Self.extractUsername(from: document)
        } catch {
            return nil
        }
    }

    /// Checks whether AO3 authentication cookies exist.
    /// Note: AO3 requires `user_credentials=1` alongside `_otwarchive_session` for logged-in sessions.
    private func hasSessionCookies() -> Bool {
        let cookies = getAO3Cookies()
        return cookies.contains { $0.name == "user_credentials" || $0.name == "_otwarchive_session" }
    }

    private func clearAO3Cookies() {
        for cookie in getAO3Cookies() {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    // MARK: - Cookie Inspection (for debugging)

    /// Returns all AO3-related cookies for debugging purposes.
    public func getAO3Cookies() -> [HTTPCookie] {
        guard let url = URL(string: "https://\(Self.ao3Domain)"),
              let cookies = HTTPCookieStorage.shared.cookies(for: url) else {
            return []
        }
        return cookies
    }
}

// MARK: - Convenience Extensions on AO3

public extension AO3 {
    /// The current authentication state.
    static var authState: AO3AuthState {
        get async {
            await AO3Auth.shared.state
        }
    }

    /// Logs in to AO3 with the given credentials.
    static func login(username: String, password: String, rememberMe: Bool = true) async throws {
        try await AO3Auth.shared.login(username: username, password: password, rememberMe: rememberMe)
    }

    /// Logs out from AO3.
    static func logout() async {
        await AO3Auth.shared.logout()
    }

    /// Checks if there's an existing valid session.
    @discardableResult
    static func checkSession() async -> AO3AuthState {
        await AO3Auth.shared.checkExistingSession()
    }

    /// Passively validates the session from a parsed HTML page.
    /// Skips all DOM scanning immediately when logged out.
    static func validateSession(from document: Document) async {
        guard await AO3Auth.shared.isLoggedIn else { return }
        let username = AO3Auth.extractUsername(from: document)
        await AO3Auth.shared.validateSessionWithUsername(username)
    }

    // MARK: - Bookmarks

    /// Creates a bookmark for a work on AO3.
    @discardableResult
    static func createBookmark(_ bookmark: AO3Bookmark) async throws -> AO3BookmarkResult {
        try await AO3Auth.shared.createBookmark(bookmark)
    }

    /// Creates a simple bookmark for a work (no notes/tags, public, not a rec).
    @discardableResult
    static func bookmarkWork(_ workID: Int) async throws -> AO3BookmarkResult {
        try await createBookmark(AO3Bookmark(workID: workID))
    }

    /// Deletes a bookmark for a work.
    static func deleteBookmark(workID: Int) async throws {
        try await AO3Auth.shared.deleteBookmark(workID: workID)
    }

    /// Leaves kudos on a work via `POST /kudos.js`.
    @discardableResult
    static func leaveKudos(workID: Int) async throws -> Bool {
        try await AO3Auth.shared.leaveKudos(workID: workID)
    }

    /// Refreshes the stored CSRF token via `/token_dispenser.json`.
    @discardableResult
    static func refreshCSRFToken() async throws -> String {
        try await AO3Auth.shared.refreshCSRFToken()
    }

    /// Records a work hit via `POST /works/:id/hit_count.json` (deduplicated once per work per AO3 day).
    static func recordHit(workID: Int) async {
        await AO3Auth.shared.recordHit(workID: workID)
    }
}
