import Foundation

// MARK: - Identifiable Conformance

extension AO3Work: Identifiable {}

// MARK: - AO3Work Extensions

extension AO3Work {
    /// Convenience property for word count as an integer.
    public var wordCount: Int? {
        parseStatInt("words")
    }

    /// Convenience property for kudos count as an integer.
    public var kudosCount: Int? {
        parseStatInt("kudos")
    }

    /// Convenience property for hits count as an integer.
    public var hitsCount: Int? {
        parseStatInt("hits")
    }

    /// Convenience property for bookmarks count as an integer.
    public var bookmarksCount: Int? {
        parseStatInt("bookmarks")
    }

    /// Convenience property for comments count as an integer.
    public var commentsCount: Int? {
        parseStatInt("comments")
    }

    /// Convenience property for the number of parsed chapters.
    public var chapterCount: Int {
        chapters.count
    }

    /// Whether the work is complete, determined by comparing published vs expected chapters in `stats["chapters"]` (e.g. `"5/5"` -> `true`, `"5/?"` or `"5/10"` -> `false`).
    public var isComplete: Bool {
        guard let chapterStat = stats["chapters"] else { return false }
        let parts = chapterStat.split(separator: "/")
        guard parts.count == 2,
              let published = Int(parts[0].trimmingCharacters(in: .whitespaces)),
              let expected = Int(parts[1].trimmingCharacters(in: .whitespaces)) else {
            return false
        }
        return expected > 0 && published >= expected
    }

    /// Fetches all chapters of the work in a **single** HTTP request using `?view_full_work=true`
    /// instead of firing N parallel per-chapter requests.
    public func getAllChapters() async throws -> [AO3Chapter] {
        let fullWork = try await AO3.getFullWork(id)
        return fullWork.chapters
    }

    /// Gets the first chapter of the work.
    public func getFirstChapter() async throws -> AO3Chapter {
        guard let first = chapters.first else {
            throw AO3Exception.chapterNotFound(-1)
        }
        return try await getChapter(first.id)
    }

    private func parseStatInt(_ key: String) -> Int? {
        guard let value = stats[key] else { return nil }
        return Int(value.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
    }
}

// MARK: - Collection Extensions

extension Collection where Element == AO3Work {
    public func sortedByKudos() -> [AO3Work] {
        sorted { ($0.kudosCount ?? 0) > ($1.kudosCount ?? 0) }
    }

    public func sortedByWordCount() -> [AO3Work] {
        sorted { ($0.wordCount ?? 0) > ($1.wordCount ?? 0) }
    }

    public func sortedByHits() -> [AO3Work] {
        sorted { ($0.hitsCount ?? 0) > ($1.hitsCount ?? 0) }
    }

    public func sortedByPublished() -> [AO3Work] {
        sorted { $0.published > $1.published }
    }

    public func sortedByUpdated() -> [AO3Work] {
        sorted { $0.updated > $1.updated }
    }

    public func withMinimumWords(_ count: Int) -> [AO3Work] {
        filter { ($0.wordCount ?? 0) >= count }
    }

    public func withAO3Rating(_ rating: AO3Rating) -> [AO3Work] {
        filter { $0.rating == rating }
    }

    public func withAO3Warning(_ warning: AO3Warning) -> [AO3Work] {
        filter { $0.archiveWarning == warning }
    }

    public func withCategory(_ category: AO3Category) -> [AO3Work] {
        filter { $0.category == category }
    }
}

// MARK: - String Extensions for AO3

private enum AO3StringPatterns {
    static let workIDRegex = try! NSRegularExpression(pattern: #"archiveofourown\.org/works/(\d+)"#)
}

extension String {
    /// Extracts an AO3 work ID from an archiveofourown.org work URL.
    public var ao3WorkID: Int? {
        let range = NSRange(startIndex..., in: self)
        guard let match = AO3StringPatterns.workIDRegex.firstMatch(in: self, range: range),
              let captureRange = Range(match.range(at: 1), in: self) else {
            return nil
        }
        return Int(self[captureRange])
    }
}

// MARK: - Searchable Protocol

public protocol AO3Searchable {
    associatedtype ResultType
    func search(query: String) async throws -> [ResultType]
}

extension AO3: AO3Searchable {
    public typealias ResultType = AO3Work

    public func search(query: String) async throws -> [AO3Work] {
        try await AO3.searchWork(query: query)
    }
}
