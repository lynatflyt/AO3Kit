//
//  AO3BlurbParser.swift
//  AO3Kit
//
//  Reusable parser for work blurb data across search, history, user works, and bookmarks.
//

import Foundation
import SwiftSoup

/// Bookmark-specific metadata parsed from a bookmark blurb
internal struct BookmarkMetadata {
    let notes: String?
    let tags: [String]
    let date: Date?
    let isPrivate: Bool
    let isRec: Bool
}

/// Parses work blurb data from AO3 listing HTML elements.
internal struct AO3BlurbParser {
    private static let updatedAtRegex = try! NSRegularExpression(pattern: #"updated_at=(\d+)"#)

    /// Parses common blurb metadata into an `AO3WorkBlurb`.
    func parseBlurb(_ element: Element, workID: Int) throws -> AO3WorkBlurb {
        let header = try element.select("div.header.module").first()
        let heading = try (header ?? element).select("h4.heading").first()

        let title = try parseTitle(from: heading ?? element)
        let authors = try parseAuthors(from: heading ?? element)
        let fandom = try parseFandom(from: header ?? element)
        let (rating, warning, category) = parseRequiredTags(from: header ?? element)
        let (relationships, characters, additionalTags) = parseTags(from: element)
        let language = try parseLanguage(from: element)
        let summary = try parseSummary(from: element)
        let stats = parseStats(from: element)
        let published = parsePublishedDate(from: header ?? element)
        let updated = parseWorkUpdateDate(from: header, fallback: published)

        return AO3WorkBlurb(
            id: workID,
            title: title,
            authors: authors,
            fandom: fandom,
            rating: rating,
            archiveWarning: warning,
            category: category,
            relationships: relationships,
            characters: characters,
            additionalTags: additionalTags,
            language: language,
            stats: stats,
            published: published,
            updated: updated,
            summary: summary
        )
    }

    /// Parses history-specific "Last visited" date from a reading blurb.
    func parseHistoryDate(_ element: Element) -> Date? {
        do {
            if let viewedHeading = try element.select("h4.viewed.heading").first() {
                let text = try viewedHeading.text()
                if let range = text.range(of: "Last visited: ") {
                    let dateString = String(text[range.upperBound...].prefix(11))
                    return AO3DateParser.shared.parseBlurbDate(dateString)
                }
            }
        } catch {
            // lastVisitedDate is optional
        }
        return nil
    }

    /// Parses bookmark-specific metadata from a bookmark blurb.
    func parseBookmarkData(_ element: Element) -> BookmarkMetadata {
        var notes: String?
        var tags: [String] = []
        var date: Date?
        var isPrivate = false
        var isRec = false

        do {
            if let notesElement = try element.select("blockquote.userstuff.notes").first() {
                notes = try notesElement.text()
            }

            tags = try element.select("ul.meta.tags.commas li a.tag").map { try $0.text() }

            if let dateElement = try element.select("p.datetime").array().last {
                date = AO3DateParser.shared.parseBlurbDate(try dateElement.text())
            }

            let metaText = try element.select("p.status").text().lowercased()
            isPrivate = metaText.contains("private")
            isRec = metaText.contains("rec")
        } catch {
            // Use defaults
        }

        return BookmarkMetadata(
            notes: notes,
            tags: tags,
            date: date,
            isPrivate: isPrivate,
            isRec: isRec
        )
    }

    // MARK: - Private Parsing Helpers

    private func parseTitle(from scope: Element) throws -> String {
        for link in try scope.select("a") {
            let href = try link.attr("href")
            if href.contains("/works/") {
                return try link.text()
            }
        }
        return ""
    }

    private func parseAuthors(from scope: Element) throws -> [AO3User] {
        let authorLinks = try scope.select("a[rel=author]")
        var parsedAuthors: [AO3User] = []
        parsedAuthors.reserveCapacity(authorLinks.size())

        for link in authorLinks {
            let authorText = try link.text()
            if let parenStart = authorText.firstIndex(of: "("),
               let parenEnd = authorText.firstIndex(of: ")"),
               parenStart < parenEnd {
                let pseud = String(authorText[..<parenStart]).trimmingCharacters(in: .whitespaces)
                let username = String(authorText[authorText.index(after: parenStart)..<parenEnd])
                parsedAuthors.append(AO3User(username: username, pseud: pseud, lightweight: true))
            } else {
                parsedAuthors.append(AO3User(username: authorText, pseud: authorText, lightweight: true))
            }
        }
        return parsedAuthors
    }

    private func parseFandom(from scope: Element) throws -> String {
        try scope.select("h5.fandoms a.tag").first()?.text() ?? ""
    }

    private func parseRequiredTags(from scope: Element) -> (AO3Rating, AO3Warning, AO3Category) {
        var rating: AO3Rating = .notRated
        var warning: AO3Warning = .none
        var category: AO3Category = .none

        do {
            if let requiredUL = try scope.select("ul.required-tags").first() {
                let items = try requiredUL.select("li").array()
                if items.count > 0, let span = try items[0].select("span").first() {
                    let text = try span.text()
                    let title = try span.attr("title")
                    rating = AO3Rating.byValue(text.isEmpty ? title : text)
                }
                if items.count > 1, let span = try items[1].select("span").first() {
                    let text = try span.text()
                    let title = try span.attr("title")
                    warning = AO3Warning.byValue(text.isEmpty ? title : text)
                }
                if items.count > 2, let span = try items[2].select("span").first() {
                    let text = try span.text()
                    let title = try span.attr("title")
                    category = AO3Category.byValue(text.isEmpty ? title : text)
                }
            }
        } catch {
            // Use defaults
        }

        return (rating, warning, category)
    }

    /// Parses relationships, characters, and freeforms in a single pass over `ul.tags`.
    private func parseTags(from blurb: Element) -> ([String], [String], [String]) {
        var relationships: [String] = []
        var characters: [String] = []
        var freeforms: [String] = []

        do {
            guard let tagsUL = try blurb.select("ul.tags").first() else {
                return ([], [], [])
            }
            for li in try tagsUL.select("li") {
                let className = try li.className()
                guard let tagText = try li.select("a.tag").first()?.text() else { continue }
                if className.contains("relationships") {
                    relationships.append(tagText)
                } else if className.contains("characters") {
                    characters.append(tagText)
                } else if className.contains("freeforms") {
                    freeforms.append(tagText)
                }
            }
        } catch {
            // Return whatever was parsed
        }

        return (relationships, characters, freeforms)
    }

    private func parseLanguage(from blurb: Element) throws -> String {
        try blurb.select("dd.language").first()?.text() ?? "English"
    }

    private func parseSummary(from blurb: Element) throws -> String {
        guard let summaryBlock = try blurb.select("blockquote.userstuff.summary").first() else {
            return ""
        }
        let paragraphs = try summaryBlock.select("p")
        if !paragraphs.isEmpty() {
            return try paragraphs.map { try $0.text() }.joined(separator: "\n")
        }
        return try summaryBlock.text()
    }

    private func parseStats(from blurb: Element) -> AO3WorkStats {
        var words = 0
        var chapters = "1/1"
        var kudos: Int?
        var hits: Int?
        var bookmarks: Int?
        var comments: Int?

        do {
            if let statsDL = try blurb.select("dl.stats").first() {
                for dd in try statsDL.select("dd") {
                    let className = try dd.className()
                    switch className {
                    case "words":
                        words = parseInteger(try dd.text()) ?? 0
                    case "chapters":
                        chapters = try dd.text()
                    case "kudos":
                        kudos = parseInteger(try dd.text())
                    case "hits":
                        hits = parseInteger(try dd.text())
                    case "bookmarks":
                        bookmarks = parseInteger(try dd.text())
                    case "comments":
                        comments = parseInteger(try dd.text())
                    default:
                        break
                    }
                }
            }
        } catch {
            // Use defaults
        }

        return AO3WorkStats(
            words: words,
            chapters: chapters,
            kudos: kudos,
            hits: hits,
            bookmarks: bookmarks,
            comments: comments
        )
    }

    private func parseInteger(_ raw: String) -> Int? {
        Int(raw.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces))
    }

    private func parsePublishedDate(from scope: Element) -> Date {
        if let dateP = try? scope.select("p.datetime").first(),
           let dateText = try? dateP.text(),
           let date = AO3DateParser.shared.parseBlurbDate(dateText) {
            return date
        }
        return Date()
    }

    private func parseWorkUpdateDate(from headerModule: Element?, fallback: Date) -> Date {
        guard let headerModule, headerModule.childNodeSize() > 0 else {
            return fallback
        }
        for child in headerModule.getChildNodes() {
            if let commentNode = child as? Comment {
                let commentText = commentNode.getData()
                let range = NSRange(commentText.startIndex..., in: commentText)
                if let match = Self.updatedAtRegex.firstMatch(in: commentText, range: range),
                   let captureRange = Range(match.range(at: 1), in: commentText),
                   let timestamp = TimeInterval(commentText[captureRange]) {
                    return Date(timeIntervalSince1970: timestamp)
                }
                break
            }
        }
        return fallback
    }
}
