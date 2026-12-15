import Foundation
import SwiftSoup

/// Thread-safe cache configuration actor.
private actor AO3Configuration {
    static let shared = AO3Configuration()
    private var cache: AO3CacheProtocol?

    func setCache(_ cache: AO3CacheProtocol?) {
        self.cache = cache
    }

    func getCache() -> AO3CacheProtocol? {
        cache
    }
}

/// Combined result returned by `AO3.getFullWork(_:disableWorkSkin:)`, fetched in a single HTTP request.
public struct AO3FullWorkResult: Sendable {
    public let work: AO3Work
    public let chapters: [AO3Chapter]
}

/// Main API entry point for interacting with Archive of Our Own (AO3).
public struct AO3 {
    /// Configures the cache for AO3 requests. Call once at startup before making requests.
    public static func configure(cache: AO3CacheProtocol?) async {
        await AO3Configuration.shared.setCache(cache)
    }

    // MARK: - Works & Chapters

    /// Retrieves a work by its ID, caching both the work and its first chapter when present.
    public static func getWork(_ workID: Int) async throws -> AO3Work {
        if let cached = await AO3Configuration.shared.getCache()?.getWork(workID) {
            return cached
        }

        do {
            let work = try await AO3Work(id: workID)

            if let content = work.firstChapterContent,
               let html = work.firstChapterHTML,
               let firstChapterInfo = work.chapters.first {
                let chapter = AO3Chapter(
                    workID: work.id,
                    chapterID: firstChapterInfo.id,
                    number: firstChapterInfo.number,
                    title: firstChapterInfo.title,
                    content: content,
                    contentHTML: html,
                    notes: work.firstChapterNotes,
                    summary: work.firstChapterSummary
                )
                await AO3Configuration.shared.getCache()?.setChapter(chapter)
            }

            await AO3Configuration.shared.getCache()?.setWork(work)
            return work
        } catch let error as AO3Exception {
            throw error
        } catch {
            throw AO3Exception.parsingError("Failed to obtain work. Most likely a parsing error!", error)
        }
    }

    /// Fetches a work's metadata AND all chapters in a **single** HTTP request via `?view_full_work=true&view_adult=true`.
    /// Also avoids the chapter-1 redirect and caches both the work and every chapter.
    /// - Parameters:
    ///   - workID: The AO3 work ID.
    ///   - disableWorkSkin: Pass `true` (`style=disable`) to skip downloading inline work skin CSS.
    public static func getFullWork(_ workID: Int, disableWorkSkin: Bool = false) async throws -> AO3FullWorkResult {
        var urlString = "\(AO3Utils.baseURL)/works/\(workID)?view_adult=true&view_full_work=true"
        if disableWorkSkin {
            urlString += "&style=disable"
        }

        let response = try await AO3Utils.get(urlString)
        guard response.statusCode == 200 else {
            if response.statusCode == 404 {
                throw AO3Exception.invalidStatusCode(404, "Cannot find work with specified ID")
            }
            throw AO3Exception.invalidStatusCode(response.statusCode, nil)
        }

        guard let body = String(data: response.data, encoding: .utf8) else {
            throw AO3Exception.noBodyReturned
        }

        do {
            let document = try SwiftSoup.parse(body)
            await AO3.validateSession(from: document)

            let work = try await AO3Work(id: workID, document: document, includeFirstChapter: false)
            let chapters = try AO3ChapterParser().parseAllChapters(from: document, workID: workID)

            if let first = chapters.first {
                work.firstChapterContent = first.content
                work.firstChapterHTML = first.contentHTML
                work.firstChapterNotes = first.notes
                work.firstChapterSummary = first.summary
            }

            // Reconcile chapter list if `?view_full_work=true` omitted `#selected_id` dropdown
            if work.chapters.count <= 1 && chapters.count > 1 {
                work.chapters = chapters.map {
                    AO3ChapterInfo(id: $0.id, number: $0.number, title: $0.title)
                }
            }

            let cache = await AO3Configuration.shared.getCache()
            await cache?.setWork(work)
            for chapter in chapters {
                await cache?.setChapter(chapter)
            }

            return AO3FullWorkResult(work: work, chapters: chapters)
        } catch let error as AO3Exception {
            throw error
        } catch {
            throw AO3Exception.parsingError("Failed to parse full work.", error)
        }
    }

    /// Lightweight chapter-index fetch via `GET /works/:id/navigate`.
    /// On AO3's backend (`works_controller.rb`), this query selects only chapter metadata (`id, title, position, published_at`)
    /// and **never reads `chapters.content`** from MySQL — ideal for chapter update checks.
    public static func getWorkChapters(_ workID: Int) async throws -> [AO3ChapterInfo] {
        let urlString = "\(AO3Utils.baseURL)/works/\(workID)/navigate?view_adult=true"
        let response = try await AO3Utils.get(urlString)

        guard response.statusCode == 200 else {
            if response.statusCode == 404 {
                throw AO3Exception.invalidStatusCode(404, "Cannot find work with specified ID")
            }
            throw AO3Exception.invalidStatusCode(response.statusCode, nil)
        }

        guard let body = String(data: response.data, encoding: .utf8) else {
            throw AO3Exception.noBodyReturned
        }

        do {
            let document = try SwiftSoup.parse(body)
            await AO3.validateSession(from: document)
            return try AO3WorkParser().parseNavigateChapters(from: document, workID: workID)
        } catch let error as AO3Exception {
            throw error
        } catch {
            throw AO3Exception.parsingError("Failed to parse chapter navigation.", error)
        }
    }

    /// Fetches AO3's nginx-cached, chrome-free HTML download (`/downloads/:id/<file_name>.html`)
    /// containing only the work preface, work skin CSS, and all chapters without site navigation or global CSS.
    /// - Note: Only use for HTML; never request `.epub`/`.pdf` which run Calibre on AO3 servers.
    public static func getWorkDownloadHTML(
        workID: Int,
        title: String,
        updatedAt: Date? = nil
    ) async throws -> String {
        let fileName = AO3Utils.downloadFileName(for: title, workID: workID)
        let encodedName = AO3Utils.pathComponentEncode(fileName)
        var urlString = "\(AO3Utils.baseURL)/downloads/\(workID)/\(encodedName).html"
        if let updatedAt {
            urlString += "?updated_at=\(Int(updatedAt.timeIntervalSince1970))"
        }

        let response = try await AO3Utils.get(urlString)
        guard response.statusCode == 200 else {
            throw AO3Exception.invalidStatusCode(response.statusCode, "Failed to fetch work HTML download")
        }

        guard let html = String(data: response.data, encoding: .utf8), !html.isEmpty else {
            throw AO3Exception.noBodyReturned
        }
        return html
    }

    // MARK: - Users

    /// Retrieves a user by their username.
    public static func getUser(_ username: String) async throws -> AO3User {
        try await getPseud(username: username, pseud: username)
    }

    /// Retrieves a user with a specific pseudonym.
    public static func getPseud(username: String, pseud: String) async throws -> AO3User {
        if let cached = await AO3Configuration.shared.getCache()?.getUser(username: username, pseud: pseud) {
            return cached
        }

        do {
            let user = try await AO3User(username: username, pseud: pseud)
            await AO3Configuration.shared.getCache()?.setUser(user)
            return user
        } catch let error as AO3Exception {
            throw error
        } catch {
            throw AO3Exception.parsingError("Failed to obtain user. Most likely a parsing error!", error)
        }
    }

    // MARK: - User Works, Bookmarks & History

    /// Retrieves a paginated list of works by a user.
    public static func getUserWorks(username: String, page: Int = 1) async throws -> AO3WorksResult {
        do {
            let document = try await fetchUserListingDocument(username: username, path: "works", page: page)
            let result = try AO3SearchResultParser().parseSearchResultsWithPagination(from: document)

            let cache = await AO3Configuration.shared.getCache()
            for work in result.works {
                await cache?.setWork(work)
            }
            return result
        } catch let error as AO3Exception {
            throw error
        } catch {
            throw AO3Exception.parsingError("Failed to get user works. Most likely a parsing error!", error)
        }
    }

    /// Retrieves a paginated list of bookmarks by a user.
    public static func getUserBookmarks(username: String, page: Int = 1) async throws -> AO3WorksResult {
        do {
            let document = try await fetchUserListingDocument(username: username, path: "bookmarks", page: page)
            let result = try AO3BookmarkParser().parseBookmarksWithPagination(from: document)

            let cache = await AO3Configuration.shared.getCache()
            for work in result.works {
                await cache?.setWork(work)
            }
            return result
        } catch let error as AO3Exception {
            throw error
        } catch {
            throw AO3Exception.parsingError("Failed to get user bookmarks. Most likely a parsing error!", error)
        }
    }

    /// Retrieves a paginated list of reading history for a user.
    public static func getUserReadings(username: String, page: Int = 1) async throws -> AO3WorksResult {
        do {
            let document = try await fetchAuthenticatedUserListingDocument(username: username, path: "readings", page: page)
            let result = try AO3SearchResultParser().parseSearchResultsWithPagination(from: document)

            let cache = await AO3Configuration.shared.getCache()
            for work in result.works {
                await cache?.setWork(work)
            }
            return result
        } catch let error as AO3Exception {
            throw error
        } catch {
            throw AO3Exception.parsingError("Failed to get user readings. Most likely a parsing error!", error)
        }
    }

    /// Retrieves a paginated list of reading history for a user (type-safe version).
    public static func getUserHistory(username: String, page: Int = 1) async throws -> AO3HistoryResult {
        do {
            let document = try await fetchAuthenticatedUserListingDocument(username: username, path: "readings", page: page)
            return try AO3SearchResultParser().parseHistoryResultWithPagination(from: document)
        } catch let error as AO3Exception {
            throw error
        } catch {
            throw AO3Exception.parsingError("Failed to get user history. Most likely a parsing error!", error)
        }
    }

    /// Retrieves a paginated list of bookmarks by a user (type-safe version).
    public static func getUserBookmarksTyped(username: String, page: Int = 1) async throws -> AO3BookmarksResult {
        do {
            let document = try await fetchUserListingDocument(username: username, path: "bookmarks", page: page)
            return try AO3BookmarkParser().parseBookmarksResultWithPagination(from: document)
        } catch let error as AO3Exception {
            throw error
        } catch {
            throw AO3Exception.parsingError("Failed to get user bookmarks. Most likely a parsing error!", error)
        }
    }

    // MARK: - Internal Chapter Fetch

    internal static func getChapter(workID: Int, chapterID: Int) async throws -> AO3Chapter {
        let cache = await AO3Configuration.shared.getCache()
        if let cached = await cache?.getChapter(workID: workID, chapterID: chapterID) {
            return cached
        }

        let chapter = try await AO3Chapter(workID: workID, chapterID: chapterID)

        if let parsedWork = chapter.parsedWork {
            if let firstChapterInfo = parsedWork.chapters.first,
               firstChapterInfo.id == chapterID {
                parsedWork.firstChapterContent = chapter.content
                parsedWork.firstChapterHTML = chapter.contentHTML
                parsedWork.firstChapterNotes = chapter.notes
                parsedWork.firstChapterSummary = chapter.summary
            }
            await cache?.setWork(parsedWork)
        }

        await cache?.setChapter(chapter)
        return chapter
    }

    // MARK: - Search

    public static func searchWork(
        query: String,
        warnings: Set<AO3Warning> = [],
        rating: AO3Rating? = nil
    ) async throws -> [AO3Work] {
        var filters = AO3SearchFilters()
        filters.warnings = warnings
        filters.rating = rating
        return try await searchWork(query: query, filters: filters)
    }

    public static func searchWork(
        query: String,
        filters: AO3SearchFilters
    ) async throws -> [AO3Work] {
        try await searchWorkPaginated(query: query, page: 1, filters: filters).works
    }

    public static func searchWorkPaginated(
        query: String,
        page: Int = 1,
        warnings: Set<AO3Warning> = [],
        rating: AO3Rating? = nil
    ) async throws -> AO3WorksResult {
        var filters = AO3SearchFilters()
        filters.warnings = warnings
        filters.rating = rating
        return try await searchWorkPaginated(query: query, page: page, filters: filters)
    }

    public static func searchWorkPaginated(
        query: String,
        page: Int = 1,
        filters: AO3SearchFilters,
        bypassCache: Bool = false
    ) async throws -> AO3WorksResult {
        do {
            var components: [String] = []
            if page > 1 {
                components.append("page=\(page)")
            }
            if !query.isEmpty {
                components.append("work_search%5Bquery%5D=\(AO3Utils.ao3URLEncode(query))")
            }
            components.append(filters.buildURLParameters())

            let urlString = "\(AO3Utils.baseURL)/works/search?\(components.joined(separator: "&"))"
            return try await executeSearchPaginated(urlString: urlString, bypassCache: bypassCache)
        } catch let error as AO3Exception {
            throw error
        } catch {
            throw AO3Exception.parsingError("Failed to search for works! Most likely a parsing error!", error)
        }
    }

    // MARK: - Autocomplete

    /// Fetches autocomplete suggestions for tags via AO3's Redis-backed `.json` endpoint (zero auth required).
    public static func autocomplete(
        type: AO3AutocompleteType,
        term: String
    ) async throws -> [String] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        return try await AO3AutocompleteCache.shared.fetch(type: type, term: trimmed) {
            let encodedTerm = AO3Utils.formURLEncode(trimmed)
            let urlString = "\(AO3Utils.baseURL)/autocomplete/\(type.rawValue).json?term=\(encodedTerm)"

            let response = try await AO3Utils.get(urlString, headers: ["Accept": "application/json"])
            guard response.statusCode == 200 else {
                throw AO3Exception.invalidStatusCode(response.statusCode, nil)
            }

            struct AutocompleteResult: Decodable {
                let id: String
                let name: String
            }

            let results = try AO3Utils.jsonDecoder.decode([AutocompleteResult].self, from: response.data)
            return results.map(\.name)
        }
    }

    /// Clears local in-memory search result and autocomplete caches.
    public static func clearSearchCaches() async {
        await AO3SearchCache.shared.clear()
        await AO3AutocompleteCache.shared.clear()
    }

    // MARK: - Private Listing Helpers

    private static func fetchUserListingDocument(username: String, path: String, page: Int) async throws -> Document {
        let urlString = AO3Utils.paginatedUserURL(username: username, path: path, page: page)
        let response = try await AO3Utils.get(urlString)

        guard response.statusCode == 200 else {
            if response.statusCode == 404 {
                throw AO3Exception.userNotFound(username)
            }
            throw AO3Exception.invalidStatusCode(response.statusCode, nil)
        }

        guard let body = String(data: response.data, encoding: .utf8) else {
            throw AO3Exception.noBodyReturned
        }

        let document = try SwiftSoup.parse(body)
        await AO3.validateSession(from: document)
        return document
    }

    /// Fetches a private user listing without following 302 redirects to `/users/login`,
    /// saving a full login-page HTML download when unauthenticated.
    private static func fetchAuthenticatedUserListingDocument(username: String, path: String, page: Int) async throws -> Document {
        let urlString = AO3Utils.paginatedUserURL(username: username, path: path, page: page)
        let response = try await AO3Utils.get(urlString, followRedirects: false)

        if (300...399).contains(response.statusCode) {
            throw AO3Exception.notAuthenticated
        }

        guard response.statusCode == 200 else {
            if response.statusCode == 404 {
                throw AO3Exception.userNotFound(username)
            }
            throw AO3Exception.invalidStatusCode(response.statusCode, nil)
        }

        guard let body = String(data: response.data, encoding: .utf8) else {
            throw AO3Exception.noBodyReturned
        }

        let document = try SwiftSoup.parse(body)
        if try document.select("form#new_user_session").first() != nil {
            throw AO3Exception.notAuthenticated
        }

        await AO3.validateSession(from: document)
        return document
    }

    private static func executeSearchPaginated(
        urlString: String,
        bypassCache: Bool = false
    ) async throws -> AO3WorksResult {
        let authScope = await AO3Auth.shared.isLoggedIn ? "auth" : "anon"
        return try await AO3SearchCache.shared.fetch(
            key: "\(authScope)|\(urlString)",
            bypassCache: bypassCache
        ) {
            let response = try await AO3Utils.get(urlString)

            guard response.statusCode == 200 else {
                throw AO3Exception.invalidStatusCode(response.statusCode, nil)
            }

            guard let body = String(data: response.data, encoding: .utf8) else {
                throw AO3Exception.noBodyReturned
            }

            let document = try SwiftSoup.parse(body)
            await AO3.validateSession(from: document)

            let result = try AO3SearchResultParser().parseSearchResultsWithPagination(from: document)

            let cache = await AO3Configuration.shared.getCache()
            for work in result.works {
                await cache?.setWork(work)
            }

            return result
        }
    }

    // MARK: - Kudos Info

    public struct KudosInfo: Sendable {
        public let authenticityToken: String?

        public var userHasLeftKudos: Bool {
            authenticityToken == nil
        }
    }

    public static func parseKudosInfo(from document: Document) -> KudosInfo {
        KudosInfo(authenticityToken: AO3WorkParser.parseKudosToken(from: document))
    }
}
