import Foundation
import SwiftSoup

extension AO3 {
    /// Checks anonymous readability without consulting the signed-in session,
    /// validating its login, or inserting anything into the reader cache.
    public static func isWorkPubliclyReadable(_ workID: Int) async throws -> Bool {
        guard workID > 0,
              let url = URL(string: "\(AO3Utils.baseURL)/works/\(workID)?view_adult=true") else { return false }
        try await AO3RateLimiter.shared.checkBeforeRequest()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        request.setValue("Kudos/1.0 (iOS; AO3Kit)", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let access = PublicWorkAccess(workID: workID)
        let (data, response) = try await PublicWorkAccess.session.data(for: request, delegate: access)
        guard let http = response as? HTTPURLResponse else { return false }
        if http.statusCode == 429 {
            let delay = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            await AO3RateLimiter.shared.recordRateLimit(retryAfter: delay)
            throw AO3Exception.rateLimited(retryAfter: delay)
        }
        try Task.checkCancellation()
        return try access.isReadable(data, response: http)
    }
}

final class PublicWorkAccess: NSObject, URLSessionTaskDelegate {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration)
    }()

    let workID: Int

    init(workID: Int) {
        self.workID = workID
    }

    // AO3 can redirect /works/123 to its first chapter. Never follow a login or unrelated URL.
    func accepts(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.host == "archiveofourown.org",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        let path = url.pathComponents
        guard path.count == 3 || path.count == 5,
              path[1] == "works", path[2] == String(workID) else { return false }
        return path.count == 3 || (path[3] == "chapters" && (Int(path[4]) ?? 0) > 0)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(redirectRequest(request))
    }

    func redirectRequest(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url, accepts(url),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // AO3 drops the reader's view_adult flag on first-chapter redirects.
        // This session has no cookies to remember that choice.
        var next = request
        if url.pathComponents.count == 5, parts.queryItems?.contains(where: { $0.name == "view_adult" }) != true {
            next.url = url.appending(queryItems: [URLQueryItem(name: "view_adult", value: "true")])
        }
        next.httpShouldHandleCookies = false
        return next
    }

    func isReadable(_ data: Data, response: HTTPURLResponse) throws -> Bool {
        guard response.statusCode == 200, accepts(response.url), response.mimeType == "text/html",
              let html = String(data: data, encoding: .utf8),
              !html.localizedCaseInsensitiveContains("This work is only available to registered users") else { return false }
        let doc = try SwiftSoup.parse(html)
        guard let work = try doc.getElementById("workskin"),
              let title = try work.select("h2.title.heading").first(), try !title.text().isEmpty,
              let article = try work.select("[role=article]").first() else { return false }
        for heading in try article.select("h3.landmark") { try heading.remove() }
        return try !article.text().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
