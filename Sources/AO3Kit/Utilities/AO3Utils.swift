import Foundation

/// Global rate-limit governor that honors AO3's HTTP 429 `Retry-After` responses.
internal actor AO3RateLimiter {
    static let shared = AO3RateLimiter()

    private var retryUntil: Date?

    /// Ensures we don't fire requests while AO3 has explicitly told us to back off.
    func checkBeforeRequest() throws {
        if let retryUntil {
            let remaining = retryUntil.timeIntervalSinceNow
            if remaining > 0 {
                throw AO3Exception.rateLimited(retryAfter: remaining)
            }
            self.retryUntil = nil
        }
    }

    /// Records a backoff window from a 429 response's `Retry-After` header.
    func recordRateLimit(retryAfter: TimeInterval?) {
        let duration = max(retryAfter ?? 60, 1)
        let target = Date().addingTimeInterval(duration)
        if let existing = retryUntil, existing > target {
            return
        }
        retryUntil = target
    }

    func reset() {
        retryUntil = nil
    }
}

/// Thread-safe date parser/formatter for AO3 date strings (`yyyy-MM-dd` and `dd MMM yyyy`).
internal final class AO3DateParser: @unchecked Sendable {
    static let shared = AO3DateParser()

    private let lock = NSLock()
    private let isoDateFormatter: DateFormatter
    private let blurbDateFormatter: DateFormatter

    private init() {
        let posix = Locale(identifier: "en_US_POSIX")
        let utc = TimeZone(secondsFromGMT: 0)

        let iso = DateFormatter()
        iso.locale = posix
        iso.timeZone = utc
        iso.dateFormat = "yyyy-MM-dd"
        self.isoDateFormatter = iso

        let blurb = DateFormatter()
        blurb.locale = posix
        blurb.timeZone = utc
        blurb.dateFormat = "dd MMM yyyy"
        self.blurbDateFormatter = blurb
    }

    func parseISODate(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return isoDateFormatter.date(from: trimmed)
    }

    func formatISODate(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return isoDateFormatter.string(from: date)
    }

    func parseBlurbDate(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return blurbDateFormatter.date(from: trimmed)
    }
}

/// HTTP response wrapper with redirect details.
internal struct AO3HTTPResponse: Sendable {
    let data: Data
    let statusCode: Int
    let headers: [String: String]
    let wasRedirected: Bool
    let redirectLocation: String?
}

/// Networking, URL encoding, and serialization utilities for AO3Kit.
internal enum AO3Utils {

    static let baseURL = "https://archiveofourown.org"

    private static let userAgent = "Kudos/1.0 (iOS; AO3Kit)"

    /// Shared URLSession with persistent cookie storage and gzip/brotli support.
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.httpAdditionalHeaders = [
            "User-Agent": userAgent,
            "Accept-Encoding": "gzip, deflate, br",
            "Accept-Language": "en-US,en;q=0.9"
        ]
        return URLSession(configuration: config)
    }()

    /// Pre-computed character sets to avoid per-call allocations.
    private static let pathComponentAllowed: CharacterSet = {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#[]@!$&'()*+,;=")
        return allowed
    }()

    private static let formURLAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        return allowed
    }()

    // MARK: - HTTP Requests

    /// Performs an HTTP GET request.
    static func get(
        _ urlString: String,
        headers: [String: String] = [:],
        followRedirects: Bool = true
    ) async throws -> AO3HTTPResponse {
        try await sendRequest(
            urlString: urlString,
            method: "GET",
            formData: nil,
            headers: headers,
            followRedirects: followRedirects
        )
    }

    /// Backwards-compatible GET helper returning `(Data, statusCode)`.
    static func syncRequest(_ urlString: String) async throws -> (Data, Int) {
        let response = try await get(urlString)
        return (response.data, response.statusCode)
    }

    /// Performs a GET request while detecting redirects without leaking a URLSession.
    static func syncRequestWithRedirectInfo(_ urlString: String) async throws -> (Data, Int, Bool) {
        let response = try await get(urlString, followRedirects: true)
        return (response.data, response.statusCode, response.wasRedirected)
    }

    /// Performs an HTTP POST request with URL-encoded form data.
    static func post(
        _ urlString: String,
        formData: [String: String],
        headers: [String: String] = [:],
        followRedirects: Bool = true
    ) async throws -> AO3HTTPResponse {
        try await sendRequest(
            urlString: urlString,
            method: "POST",
            formData: formData,
            headers: headers,
            followRedirects: followRedirects
        )
    }

    /// Backwards-compatible POST helper returning `(Data, statusCode)`.
    static func postRequest(_ urlString: String, formData: [String: String]) async throws -> (Data, Int) {
        let response = try await post(urlString, formData: formData)
        return (response.data, response.statusCode)
    }

    /// Core request pipeline with rate-limit enforcement, status normalization, and leak-free per-task redirect delegation.
    private static func sendRequest(
        urlString: String,
        method: String,
        formData: [String: String]?,
        headers: [String: String],
        followRedirects: Bool
    ) async throws -> AO3HTTPResponse {
        try await AO3RateLimiter.shared.checkBeforeRequest()

        guard let url = URL(string: urlString) else {
            throw AO3Exception.generic("Invalid URL: \(urlString)")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method

        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }

        if let formData {
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
            let body = formData
                .map { "\(formURLEncode($0.key))=\(formURLEncode($0.value))" }
                .joined(separator: "&")
            request.httpBody = body.data(using: .utf8)
        }

        // Per-task delegate avoids creating & leaking a new URLSession per request.
        let delegate = TaskRedirectDelegate(followRedirects: followRedirects)
        let (data, response) = try await session.data(for: request, delegate: delegate)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw AO3Exception.generic("Invalid response type")
        }

        // Handle AO3-specific throttling and upstream outage statuses globally.
        switch httpResponse.statusCode {
        case 429:
            let retryAfter = parseRetryAfter(from: httpResponse)
            await AO3RateLimiter.shared.recordRateLimit(retryAfter: retryAfter)
            throw AO3Exception.rateLimited(retryAfter: retryAfter)
        case 445:
            // AO3 returns HTTP 445 when Elasticsearch is unavailable.
            throw AO3Exception.searchUnavailable
        case 504:
            throw AO3Exception.timeout
        default:
            break
        }

        var stringHeaders: [String: String] = [:]
        for (key, value) in httpResponse.allHeaderFields {
            if let k = key as? String, let v = value as? String {
                stringHeaders[k] = v
            }
        }

        let location = delegate.redirectLocation ?? httpResponse.value(forHTTPHeaderField: "Location")
        return AO3HTTPResponse(
            data: data,
            statusCode: httpResponse.statusCode,
            headers: stringHeaders,
            wasRedirected: delegate.wasRedirected,
            redirectLocation: location
        )
    }

    private static func parseRetryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces) else {
            return nil
        }
        return TimeInterval(value)
    }

    // MARK: - URL Encoding

    /// Encodes a string for use in AO3 query values.
    /// AO3 represents literal slashes in tag/search values as `*s*`.
    static func ao3URLEncode(_ string: String) -> String {
        var encoded = string.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? string
        encoded = encoded.replacingOccurrences(of: "+", with: "%20")
        encoded = encoded.replacingOccurrences(of: "%2F", with: "*s*")
        encoded = encoded.replacingOccurrences(of: "%2f", with: "*s*")
        return encoded
    }

    /// Encodes one path component while preventing embedded slashes from changing path structure.
    static func pathComponentEncode(_ string: String) -> String {
        string.addingPercentEncoding(withAllowedCharacters: pathComponentAllowed) ?? string
    }

    /// Encodes a value for `application/x-www-form-urlencoded` request bodies.
    static func formURLEncode(_ string: String) -> String {
        string
            .addingPercentEncoding(withAllowedCharacters: formURLAllowed)?
            .replacingOccurrences(of: "%20", with: "+") ?? string
    }

    static func paginatedUserURL(username: String, path: String, page: Int) -> String {
        var urlString = "\(baseURL)/users/\(pathComponentEncode(username))/\(path)"
        if page > 1 {
            urlString += "?page=\(page)"
        }
        return urlString
    }

    /// Generates AO3's canonical download filename matching `Download#file_name` in otwarchive
    /// so requests to `/downloads/:id/<name>.html?updated_at=<ts>` hit nginx's cache.
    static func downloadFileName(for title: String, workID: Int) -> String {
        let ascii = title.applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripCombiningMarks, reverse: false) ?? title
        let cleaned = ascii
            .replacingOccurrences(of: "[^A-Za-z0-9\\s]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Truncate to 24 chars on word boundary, then replace spaces with underscores
        var truncated = cleaned
        if truncated.count > 24 {
            let prefix = String(truncated.prefix(24))
            if let lastSpace = prefix.lastIndex(of: " ") {
                truncated = String(prefix[..<lastSpace])
            } else {
                truncated = prefix
            }
        }

        let slug = truncated
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: "_")

        return slug.count < 3 ? "Work_\(workID)" : slug
    }

    // MARK: - JSON Serialization

    static let jsonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let jsonDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

// MARK: - Per-Task Redirect Delegate

/// Lightweight per-task delegate that tracks and optionally blocks HTTP redirects without leaking a URLSession.
private final class TaskRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let followRedirects: Bool
    private let lock = NSLock()
    private var _wasRedirected = false
    private var _redirectLocation: String?

    init(followRedirects: Bool) {
        self.followRedirects = followRedirects
    }

    var wasRedirected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _wasRedirected
    }

    var redirectLocation: String? {
        lock.lock()
        defer { lock.unlock() }
        return _redirectLocation
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        _wasRedirected = true
        _redirectLocation = response.value(forHTTPHeaderField: "Location") ?? request.url?.absoluteString
        lock.unlock()

        completionHandler(followRedirects ? request : nil)
    }
}
