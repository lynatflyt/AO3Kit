import Foundation

/// Builds concise URL query parameters for AO3 work searches.
/// Omits empty parameters to keep URLs compact and preserve AO3 cache friendliness.
internal struct AO3SearchURLBuilder {
    func build(from filters: AO3SearchFilters) -> String {
        var params: [String] = []

        appendWorkInfoParameters(&params, filters: filters)
        appendWorkTagsParameters(&params, filters: filters)
        appendWorkStatsParameters(&params, filters: filters)
        appendResultsParameters(&params, filters: filters)

        params.append("commit=Search")
        return params.joined(separator: "&")
    }

    private func appendIfNonEmpty(_ key: String, value: String?, to params: inout [String]) {
        guard let value, !value.isEmpty else { return }
        params.append("work_search%5B\(key)%5D=\(AO3Utils.ao3URLEncode(value))")
    }

    private func appendWorkInfoParameters(_ params: inout [String], filters: AO3SearchFilters) {
        appendIfNonEmpty("title", value: filters.title, to: &params)
        appendIfNonEmpty("creators", value: filters.creators, to: &params)
        appendIfNonEmpty("revised_at", value: filters.revisedAt, to: &params)
        if let complete = filters.complete, complete != .all {
            params.append("work_search%5Bcomplete%5D=\(complete.rawValue)")
        }
        if let crossover = filters.crossover, crossover != .include {
            params.append("work_search%5Bcrossover%5D=\(crossover.rawValue)")
        }
        if let singleChapter = filters.singleChapter, singleChapter {
            params.append("work_search%5Bsingle_chapter%5D=1")
        }
        appendIfNonEmpty("word_count", value: filters.wordCount, to: &params)
        appendIfNonEmpty("language_id", value: filters.languageID, to: &params)
    }

    private func appendWorkTagsParameters(_ params: inout [String], filters: AO3SearchFilters) {
        appendIfNonEmpty("fandom_names", value: filters.fandomNames, to: &params)

        if let rating = filters.rating {
            params.append("work_search%5Brating_ids%5D=\(ratingID(for: rating))")
        }

        for warning in filters.warnings.sorted(by: { (warningID(for: $0), $0.rawValue) < (warningID(for: $1), $1.rawValue) }) {
            params.append("work_search%5Barchive_warning_ids%5D%5B%5D=\(warningID(for: warning))")
        }

        // AO3 expects array notation (`category_ids[]`) when filtering multiple categories
        for category in filters.categories.sorted(by: { (categoryID(for: $0), $0.rawValue) < (categoryID(for: $1), $1.rawValue) }) {
            params.append("work_search%5Bcategory_ids%5D%5B%5D=\(categoryID(for: category))")
        }

        appendIfNonEmpty("character_names", value: filters.characterNames, to: &params)
        appendIfNonEmpty("relationship_names", value: filters.relationshipNames, to: &params)
        appendIfNonEmpty("freeform_names", value: filters.freeformNames, to: &params)
    }

    private func appendWorkStatsParameters(_ params: inout [String], filters: AO3SearchFilters) {
        appendIfNonEmpty("hits", value: filters.hits, to: &params)
        appendIfNonEmpty("kudos_count", value: filters.kudosCount, to: &params)
        appendIfNonEmpty("comments_count", value: filters.commentsCount, to: &params)
        appendIfNonEmpty("bookmarks_count", value: filters.bookmarksCount, to: &params)
    }

    private func appendResultsParameters(_ params: inout [String], filters: AO3SearchFilters) {
        if let sortColumn = filters.sortColumn {
            params.append("work_search%5Bsort_column%5D=\(sortColumn.rawValue)")
        }
        if let sortDirection = filters.sortDirection {
            params.append("work_search%5Bsort_direction%5D=\(sortDirection.rawValue)")
        }
    }

    // MARK: - Canonical AO3 Tag IDs

    private func ratingID(for rating: AO3Rating) -> Int {
        switch rating {
        case .notRated: return 9
        case .general: return 10
        case .teenAndUp: return 11
        case .mature: return 12
        case .explicit: return 13
        }
    }

    private func warningID(for warning: AO3Warning) -> Int {
        switch warning {
        case .noWarnings: return 14
        case .noneApply: return 16
        case .violence: return 17
        case .majorCharacterDeath: return 18
        case .nonCon: return 19
        case .underage: return 20
        case .none: return 16
        }
    }

    private func categoryID(for category: AO3Category) -> Int {
        switch category {
        case .gen: return 21
        case .fm: return 22
        case .mm: return 23
        case .ff: return 116
        case .other: return 24
        case .multi: return 2246
        case .none: return 21
        }
    }
}
