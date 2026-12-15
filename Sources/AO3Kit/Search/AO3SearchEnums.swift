import Foundation

/// Completion status filter for searches
public enum AO3CompletionStatus: String, CaseIterable, Hashable, Sendable {
    case all = ""
    case complete = "T"
    case incomplete = "F"
}

/// Crossover filter for searches
public enum AO3Crossover: String, CaseIterable, Hashable, Sendable {
    case include = ""
    case exclude = "F"
    case only = "T"
}

/// Sort column options for search results
public enum AO3SortColumn: String, CaseIterable, Hashable, Sendable, Identifiable {
    case bestMatch = "_score"
    case author = "authors_to_sort_on"
    case title = "title_to_sort_on"
    case datePosted = "created_at"
    case dateUpdated = "revised_at"
    case wordCount = "word_count"
    case hits = "hits"
    case kudos = "kudos_count"
    case comments = "comments_count"
    case bookmarks = "bookmarks_count"

    public var id: String { rawValue }

    /// Display name matching AO3's `work_search_form.rb`
    public var displayName: String {
        switch self {
        case .bestMatch: "Best Match"
        case .author: "Creator"
        case .title: "Title"
        case .datePosted: "Date Posted"
        case .dateUpdated: "Date Updated"
        case .wordCount: "Word Count"
        case .hits: "Hits"
        case .kudos: "Kudos"
        case .comments: "Comments"
        case .bookmarks: "Bookmarks"
        }
    }

    /// Default sort direction for this column on AO3
    public var defaultDirection: AO3SortDirection {
        switch self {
        case .author, .title:
            .ascending
        case .bestMatch, .datePosted, .dateUpdated, .wordCount, .hits, .kudos, .comments, .bookmarks:
            .descending
        }
    }
}

/// Sort direction for search results
public enum AO3SortDirection: String, CaseIterable, Hashable, Sendable, Identifiable {
    case ascending = "asc"
    case descending = "desc"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ascending: "Ascending"
        case .descending: "Descending"
        }
    }
}
