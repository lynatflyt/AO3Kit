import Foundation
import SwiftSoup
import Testing
@testable import AO3Kit

/// Deterministic gate for verifying concurrent in-flight request deduplication without flaky timing.
private actor LoaderGate {
    private(set) var callCount = 0
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        callCount += 1
        started = true
        for waiter in startWaiters {
            waiter.resume()
        }
        startWaiters.removeAll()

        if released { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func release() {
        released = true
        for waiter in releaseWaiters {
            waiter.resume()
        }
        releaseWaiters.removeAll()
    }
}

private actor CallCounter {
    private(set) var count = 0

    func increment() -> Int {
        count += 1
        return count
    }
}

@Suite("AO3 Search, Sorting, Encoding & Caching")
struct SearchTests {

    // MARK: - URL Encoding

    @Test("AO3SearchURLBuilder form-encodes reserved delimiters, spaces, and Unicode tags")
    func urlBuilderEncodesSpecialCharactersAndUnicode() {
        var filters = AO3SearchFilters()
        filters.relationshipNames = "Harry Potter & Hermione Granger, Draco Malfoy/Harry Potter"
        filters.freeformNames = "A+B=C, café, 日本語"

        let query = AO3SearchURLBuilder().build(from: filters)
        let params = Dictionary(
            uniqueKeysWithValues: query.split(separator: "&").compactMap { pair -> (String, String)? in
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { return nil }
                return (parts[0], parts[1])
            }
        )

        #expect(
            params["work_search%5Brelationship_names%5D"]
                == "Harry+Potter+%26+Hermione+Granger%2C+Draco+Malfoy%2FHarry+Potter"
        )
        #expect(
            params["work_search%5Bfreeform_names%5D"]
                == "A%2BB%3DC%2C+caf%C3%A9%2C+%E6%97%A5%E6%9C%AC%E8%AA%9E"
        )

        // Ensure raw `&` inside a relationship tag never leaks as an unencoded query delimiter.
        let keys = query.split(separator: "&").map { String($0.split(separator: "=", maxSplits: 1)[0]) }
        #expect(keys == [
            "work_search%5Brelationship_names%5D",
            "work_search%5Bfreeform_names%5D",
            "commit"
        ])
    }

    // MARK: - Sort Columns & Directions

    @Test("All 10 AO3SortColumn cases match AO3 rawValues, displayNames, and defaultDirections")
    func sortColumnMetadataMatchesAO3() {
        let expected: [(AO3SortColumn, String, String, AO3SortDirection)] = [
            (.bestMatch, "_score", "Best Match", .descending),
            (.author, "authors_to_sort_on", "Creator", .ascending),
            (.title, "title_to_sort_on", "Title", .ascending),
            (.datePosted, "created_at", "Date Posted", .descending),
            (.dateUpdated, "revised_at", "Date Updated", .descending),
            (.wordCount, "word_count", "Word Count", .descending),
            (.hits, "hits", "Hits", .descending),
            (.kudos, "kudos_count", "Kudos", .descending),
            (.comments, "comments_count", "Comments", .descending),
            (.bookmarks, "bookmarks_count", "Bookmarks", .descending)
        ]

        #expect(AO3SortColumn.allCases.count == 10)
        #expect(AO3SortColumn.allCases.count == expected.count)

        for (column, rawValue, displayName, defaultDirection) in expected {
            #expect(column.rawValue == rawValue)
            #expect(column.id == rawValue)
            #expect(column.displayName == displayName)
            #expect(column.defaultDirection == defaultDirection)
        }

        #expect(AO3SortDirection.allCases == [.ascending, .descending])
        #expect(AO3SortDirection.ascending.id == "asc")
        #expect(AO3SortDirection.ascending.displayName == "Ascending")
        #expect(AO3SortDirection.descending.id == "desc")
        #expect(AO3SortDirection.descending.displayName == "Descending")
    }

    // MARK: - URL Builder Sort, Omission & Deterministic Ordering

    @Test("AO3SearchURLBuilder emits sort params, omits .all/.include, and sorts warnings/categories deterministically")
    func urlBuilderSortOmissionAndDeterministicOrdering() {
        var filters = AO3SearchFilters()
        filters.complete = .all
        filters.crossover = .include
        filters.warnings = [.underage, .noWarnings, .majorCharacterDeath, .violence]
        filters.categories = [.multi, .ff, .gen, .mm, .other, .fm]
        filters.sortColumn = .kudos
        filters.sortDirection = .descending

        let query = AO3SearchURLBuilder().build(from: filters)

        #expect(query.contains("work_search%5Bsort_column%5D=kudos_count"))
        #expect(query.contains("work_search%5Bsort_direction%5D=desc"))
        #expect(!query.contains("work_search%5Bcomplete%5D"))
        #expect(!query.contains("work_search%5Bcrossover%5D"))

        let warningParams = query.split(separator: "&").map(String.init).filter {
            $0.hasPrefix("work_search%5Barchive_warning_ids%5D%5B%5D=")
        }
        #expect(warningParams == [
            "work_search%5Barchive_warning_ids%5D%5B%5D=14",
            "work_search%5Barchive_warning_ids%5D%5B%5D=17",
            "work_search%5Barchive_warning_ids%5D%5B%5D=18",
            "work_search%5Barchive_warning_ids%5D%5B%5D=20"
        ])

        let categoryParams = query.split(separator: "&").map(String.init).filter {
            $0.hasPrefix("work_search%5Bcategory_ids%5D%5B%5D=")
        }
        #expect(categoryParams == [
            "work_search%5Bcategory_ids%5D%5B%5D=21",
            "work_search%5Bcategory_ids%5D%5B%5D=22",
            "work_search%5Bcategory_ids%5D%5B%5D=23",
            "work_search%5Bcategory_ids%5D%5B%5D=24",
            "work_search%5Bcategory_ids%5D%5B%5D=116",
            "work_search%5Bcategory_ids%5D%5B%5D=2246"
        ])

        // Non-default complete/crossover values are emitted.
        var explicitFilters = AO3SearchFilters(
            complete: .complete,
            crossover: .exclude,
            sortColumn: .title,
            sortDirection: .ascending
        )
        let explicitQuery = AO3SearchURLBuilder().build(from: explicitFilters)
        #expect(explicitQuery.contains("work_search%5Bcomplete%5D=T"))
        #expect(explicitQuery.contains("work_search%5Bcrossover%5D=F"))
        #expect(explicitQuery.contains("work_search%5Bsort_column%5D=title_to_sort_on"))
        #expect(explicitQuery.contains("work_search%5Bsort_direction%5D=asc"))

        // Equatable & Hashable conformance on AO3SearchFilters
        let copy = explicitFilters
        #expect(explicitFilters == copy)
        #expect(Set([explicitFilters, copy]).count == 1)
        explicitFilters.sortDirection = .descending
        #expect(explicitFilters != copy)
    }

    // MARK: - Search Result DOM Order Preservation

    @Test("AO3SearchResultParser preserves exact HTML DOM order across non-monotonic work IDs")
    func parserPreservesExactDOMOrder() throws {
        let expectedIDs = [9001, 42, 5500, 7]
        let itemsHTML = expectedIDs.enumerated().map { index, id in
            """
            <li id="work_\(id)" class="work blurb group" role="article">
              <div class="header module">
                <h4 class="heading">
                  <a href="/works/\(id)">Work Title #\(index + 1)</a>
                  by <a rel="author" href="/users/author\(id)">author\(id)</a>
                </h4>
                <h5 class="fandoms heading">
                  <a class="tag" href="/tags/Test">Test Fandom</a>
                </h5>
                <ul class="required-tags">
                  <li><span title="General Audiences">General Audiences</span></li>
                  <li><span title="No Archive Warnings Apply">No Archive Warnings Apply</span></li>
                  <li><span title="Gen">Gen</span></li>
                </ul>
                <p class="datetime">01 Jan 2025</p>
              </div>
              <dl class="stats">
                <dt class="language">Language:</dt><dd class="language">English</dd>
                <dt class="words">Words:</dt><dd class="words">1,234</dd>
                <dt class="chapters">Chapters:</dt><dd class="chapters">1/1</dd>
                <dt class="kudos">Kudos:</dt><dd class="kudos">100</dd>
              </dl>
            </li>
            """
        }.joined(separator: "\n")

        let html = """
        <html>
          <body>
            <ol class="work index group">
              \(itemsHTML)
            </ol>
          </body>
        </html>
        """

        let document = try SwiftSoup.parse(html)
        let works = try AO3SearchResultParser().parseSearchResults(from: document)

        #expect(works.map(\.id) == expectedIDs)
        #expect(works.map(\.title) == ["Work Title #1", "Work Title #2", "Work Title #3", "Work Title #4"])
    }

    // MARK: - Autocomplete Cache

    @Test("AO3AutocompleteCache caches results, normalizes case/whitespace, and deduplicates concurrent requests")
    func autocompleteCacheNormalizationAndDeduplication() async throws {
        let cache = AO3AutocompleteCache(ttl: 900, maxEntries: 250)
        let counter = CallCounter()

        let first = try await cache.fetch(type: .fandom, term: "  Harry Potter  ") {
            _ = await counter.increment()
            return ["Harry Potter - J. K. Rowling"]
        }
        let second = try await cache.fetch(type: .fandom, term: "harry potter\n") {
            _ = await counter.increment()
            return ["Should Not Be Called"]
        }
        let differentType = try await cache.fetch(type: .character, term: "harry potter") {
            _ = await counter.increment()
            return ["Harry Potter"]
        }

        #expect(first == ["Harry Potter - J. K. Rowling"])
        #expect(second == ["Harry Potter - J. K. Rowling"])
        #expect(differentType == ["Harry Potter"])
        #expect(await counter.count == 2)

        // Concurrent in-flight deduplication
        await cache.clear()
        let gate = LoaderGate()

        let task1 = Task {
            try await cache.fetch(type: .relationship, term: "Sherlock/John") {
                await gate.enterAndWait()
                return ["Sherlock Holmes/John Watson"]
            }
        }
        await gate.waitUntilStarted()

        let task2 = Task {
            try await cache.fetch(type: .relationship, term: "  sherlock/john ") {
                await gate.enterAndWait()
                return ["Unexpected"]
            }
        }
        let task3 = Task {
            try await cache.fetch(type: .relationship, term: "SHERLOCK/JOHN") {
                await gate.enterAndWait()
                return ["Unexpected"]
            }
        }

        try await Task.sleep(for: .milliseconds(30))
        await gate.release()

        let results = try await [task1.value, task2.value, task3.value]
        #expect(results == [
            ["Sherlock Holmes/John Watson"],
            ["Sherlock Holmes/John Watson"],
            ["Sherlock Holmes/John Watson"]
        ])
        #expect(await gate.callCount == 1)
    }

    // MARK: - Search Cache

    @Test("AO3SearchCache caches pages, refreshes on bypassCache, and deduplicates concurrent requests")
    func searchCacheBypassAndDeduplication() async throws {
        let cache = AO3SearchCache(ttl: 120, maxEntries: 50)
        let counter = CallCounter()
        let key = "anon|https://archiveofourown.org/works/search?commit=Search"

        @Sendable func makeResult(page: Int, totalPages: Int) -> AO3WorksResult {
            AO3WorksResult(works: [], currentPage: page, totalPages: totalPages)
        }

        let first = try await cache.fetch(key: key, bypassCache: false) {
            let call = await counter.increment()
            return makeResult(page: 1, totalPages: call)
        }
        let cached = try await cache.fetch(key: key, bypassCache: false) {
            let call = await counter.increment()
            return makeResult(page: 1, totalPages: call)
        }
        #expect(first.totalPages == 1)
        #expect(cached.totalPages == 1)
        #expect(await counter.count == 1)

        // bypassCache: true forces a fresh load and updates the cache
        let refreshed = try await cache.fetch(key: key, bypassCache: true) {
            let call = await counter.increment()
            return makeResult(page: 1, totalPages: call)
        }
        let afterRefresh = try await cache.fetch(key: key, bypassCache: false) {
            let call = await counter.increment()
            return makeResult(page: 1, totalPages: call)
        }
        #expect(refreshed.totalPages == 2)
        #expect(afterRefresh.totalPages == 2)
        #expect(await counter.count == 2)

        // Concurrent in-flight deduplication
        await cache.clear()
        let gate = LoaderGate()
        let dedupKey = "auth|https://archiveofourown.org/works/search?work_search%5Bquery%5D=test"

        let task1 = Task {
            try await cache.fetch(key: dedupKey, bypassCache: false) {
                await gate.enterAndWait()
                return makeResult(page: 1, totalPages: 7)
            }
        }
        await gate.waitUntilStarted()

        let task2 = Task {
            try await cache.fetch(key: dedupKey, bypassCache: false) {
                await gate.enterAndWait()
                return makeResult(page: 1, totalPages: 99)
            }
        }
        let task3 = Task {
            try await cache.fetch(key: dedupKey, bypassCache: false) {
                await gate.enterAndWait()
                return makeResult(page: 1, totalPages: 100)
            }
        }

        try await Task.sleep(for: .milliseconds(30))
        await gate.release()

        let results = try await [task1.value, task2.value, task3.value]
        #expect(results.map(\.totalPages) == [7, 7, 7])
        #expect(await gate.callCount == 1)
    }
}
