//
//  AO3SearchResultParser.swift
//  AO3Kit
//
//  Parses work metadata directly from search result and listing blurbs,
//  delegating shared blurb extraction to `AO3BlurbParser`.
//

import Foundation
import SwiftSoup

/// Pagination information parsed from listing pages.
internal struct AO3PaginationInfo {
    let currentPage: Int
    let totalPages: Int

    static let empty = AO3PaginationInfo(currentPage: 1, totalPages: 1)
}

/// Parses AO3 search results, history entries, and pagination metadata from listing pages.
internal struct AO3SearchResultParser {
    private let blurbParser = AO3BlurbParser()

    func parseSearchResultsWithPagination(from document: Document) throws -> AO3WorksResult {
        let works = try parseSearchResults(from: document)
        let pagination = parsePagination(from: document)
        return AO3WorksResult(works: works, currentPage: pagination.currentPage, totalPages: pagination.totalPages)
    }

    func parseBlurbsResultWithPagination(from document: Document) throws -> AO3BlurbsResult {
        let blurbs = try parseBlurbs(from: document)
        let pagination = parsePagination(from: document)
        return AO3BlurbsResult(blurbs: blurbs, currentPage: pagination.currentPage, totalPages: pagination.totalPages)
    }

    func parseHistoryResultWithPagination(from document: Document) throws -> AO3HistoryResult {
        let entries = try parseHistoryEntries(from: document)
        let pagination = parsePagination(from: document)
        return AO3HistoryResult(entries: entries, currentPage: pagination.currentPage, totalPages: pagination.totalPages)
    }

    func parseBlurbs(from document: Document) throws -> [AO3WorkBlurb] {
        guard let resultList = try document.select("ol.work.index.group").first() else {
            return []
        }

        let blurbs = try resultList.select("li.work.blurb.group")
        var results: [AO3WorkBlurb] = []
        results.reserveCapacity(blurbs.size())

        for blurb in blurbs {
            guard let workID = extractWorkID(from: blurb) else { continue }
            if let parsed = try? blurbParser.parseBlurb(blurb, workID: workID) {
                results.append(parsed)
            }
        }

        return results
    }

    func parseHistoryEntries(from document: Document) throws -> [AO3HistoryEntry] {
        guard let resultList = try document.select("ol.work.index.group").first() else {
            return []
        }

        let blurbs = try resultList.select("li.work.blurb.group")
        var results: [AO3HistoryEntry] = []
        results.reserveCapacity(blurbs.size())

        for blurb in blurbs {
            guard let workID = extractWorkID(from: blurb) else { continue }
            guard let workBlurb = try? blurbParser.parseBlurb(blurb, workID: workID) else { continue }
            let lastVisited = blurbParser.parseHistoryDate(blurb) ?? workBlurb.updated
            results.append(AO3HistoryEntry(blurb: workBlurb, lastVisitedDate: lastVisited))
        }

        return results
    }

    func parsePagination(from document: Document) -> AO3PaginationInfo {
        do {
            guard let paginationOL = try document.select("ol.pagination").first() else {
                return .empty
            }

            var currentPage = 1
            var totalPages = 1

            for item in try paginationOL.select("li") {
                let text = try item.text().trimmingCharacters(in: .whitespaces)
                guard let pageNum = Int(text) else { continue }

                totalPages = max(totalPages, pageNum)
                if try item.select("a").isEmpty() {
                    currentPage = pageNum
                }
            }

            return AO3PaginationInfo(currentPage: currentPage, totalPages: totalPages)
        } catch {
            return .empty
        }
    }

    func parseSearchResults(from document: Document) throws -> [AO3Work] {
        guard let resultList = try document.select("ol.work.index.group").first() else {
            return []
        }

        let blurbs = try resultList.select("li.work.blurb.group")
        var works: [AO3Work] = []
        works.reserveCapacity(blurbs.size())

        for blurb in blurbs {
            guard let workID = extractWorkID(from: blurb) else { continue }
            if let work = try? AO3Work(id: workID, blurb: blurb) {
                works.append(work)
            }
        }

        return works
    }

    /// Populates an `AO3Work` from a listing blurb element by delegating to `AO3BlurbParser`.
    func parseBlurb(_ blurb: Element, into work: AO3Work) throws {
        let parsed = try blurbParser.parseBlurb(blurb, workID: work.id)

        work.title = parsed.title
        work.authors = parsed.authors
        work.fandom = parsed.fandom
        work.rating = parsed.rating
        work.archiveWarning = parsed.archiveWarning
        work.category = parsed.category
        work.relationships = parsed.relationships
        work.characters = parsed.characters
        work.additionalTags = parsed.additionalTags
        work.language = parsed.language
        work.firstChapterSummary = parsed.summary
        work.published = parsed.published
        work.updated = parsed.updated

        var stats: [String: String] = [
            "words": String(parsed.stats.words),
            "chapters": parsed.stats.chapters
        ]
        if let kudos = parsed.stats.kudos { stats["kudos"] = String(kudos) }
        if let hits = parsed.stats.hits { stats["hits"] = String(hits) }
        if let bookmarks = parsed.stats.bookmarks { stats["bookmarks"] = String(bookmarks) }
        if let comments = parsed.stats.comments { stats["comments"] = String(comments) }
        work.stats = stats

        work.chapters = [
            AO3ChapterInfo(id: work.id, number: 1, title: parsed.title)
        ]
    }

    private func extractWorkID(from blurb: Element) -> Int? {
        let elementId = blurb.id()
        guard elementId.hasPrefix("work_") else { return nil }
        return Int(elementId.dropFirst(5))
    }
}
