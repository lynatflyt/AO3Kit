import Foundation
import SwiftSoup

/// Parses AO3 work HTML and chapter navigation HTML into structured models.
internal struct AO3WorkParser {
    private static let pseudRegex = try! NSRegularExpression(pattern: #"\((.*?)\)"#)
    private static let chapterPrefixRegex = try! NSRegularExpression(pattern: #"^\d+\.\s+"#)
    private static let chapterIDFromHrefRegex = try! NSRegularExpression(pattern: #"/chapters/(\d+)"#)

    /// Parses a work page document into `work`.
    /// - Parameters:
    ///   - document: Parsed AO3 HTML document.
    ///   - work: Destination `AO3Work` instance.
    ///   - includeFirstChapter: Set to `false` when parsing work metadata from a non-first chapter page
    ///     so we avoid scanning `[role=article]` twice or overwriting `firstChapterHTML` with Chapter N.
    func parse(document: Document, into work: AO3Work, includeFirstChapter: Bool = true) async throws {
        // Scope container queries once instead of rescanning the full document 20+ times
        let metaDL = try document.select("dl.work.meta.group").first()
        let statsDL = try (metaDL ?? document).select("dl.stats").first()
        let workskin = try document.getElementById("workskin") ?? document

        work.title = try parseTitle(from: workskin)
        work.authors = try parseAuthors(from: workskin)

        if let metaDL {
            work.archiveWarning = AO3Warning.byValue(try firstTag("warning", in: metaDL))
            work.rating = AO3Rating.byValue(try firstTag("rating", in: metaDL))
            work.category = (try? AO3Category.byValue(firstTag("category", in: metaDL))) ?? .none
            work.fandom = try firstTag("fandom", in: metaDL)
            work.relationships = (try? tagList("relationship", in: metaDL)) ?? []
            work.characters = (try? tagList("character", in: metaDL)) ?? []
            work.additionalTags = (try? tagList("freeform", in: metaDL)) ?? []
            work.language = try metaDL.select("dd.language").first()?.text() ?? ""
        } else {
            work.language = try document.select("dd.language").first()?.text() ?? ""
        }

        if let statsDL {
            work.stats = try parseStats(from: statsDL)
            let (published, updated) = try parseDates(from: statsDL)
            work.published = published
            work.updated = updated
        } else {
            work.stats = ["bookmarks": "0"]
        }

        work.chapters = try parseChapters(from: document, workID: work.id, fallbackTitle: work.title)
        work.workSkinCSS = try parseWorkSkinCSS(from: document)

        if includeFirstChapter {
            work.firstChapterNotes = try parseNotes(from: workskin)
            work.firstChapterSummary = try parseSummary(from: workskin)
            let (content, html) = try parseFirstChapterContent(from: workskin)
            work.firstChapterContent = content
            work.firstChapterHTML = html
        }
    }

    /// Parses the lightweight `GET /works/:id/navigate` chapter index page (`ol.chapter.index.group`).
    /// This endpoint never loads chapter body text from AO3's database.
    func parseNavigateChapters(from document: Document, workID: Int) throws -> [AO3ChapterInfo] {
        guard let list = try document.select("ol.chapter.index.group").first() else {
            return []
        }

        let items = try list.select("li")
        var chapters: [AO3ChapterInfo] = []
        chapters.reserveCapacity(items.size())

        for (index, item) in items.enumerated() {
            guard let link = try item.select("a").first() else { continue }
            let href = try link.attr("href")
            let rawTitle = try link.text().trimmingCharacters(in: .whitespacesAndNewlines)
            let title = stripChapterNumberPrefix(from: rawTitle)
            let chapterID = extractChapterID(fromHref: href) ?? workID

            chapters.append(AO3ChapterInfo(
                id: chapterID,
                number: index + 1,
                title: title
            ))
        }

        return chapters
    }

    // MARK: - Kudos Token

    /// Returns the authenticity token if the kudos form exists, or nil if kudos were already left.
    static func parseKudosToken(from document: Document) -> String? {
        guard let kudosForm = try? document.select("form#new_kudo").first(),
              let token = try? kudosForm.select("input[name=authenticity_token]").attr("value"),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    // MARK: - Private Parsing Helpers

    private func parseTitle(from scope: Element) throws -> String {
        try scope.select("h2.title.heading").first()?.text() ?? ""
    }

    private func parseAuthors(from scope: Element) throws -> [AO3User] {
        guard let byline = try scope.select("h3.byline.heading").first() else {
            return []
        }

        let authorLinks = try byline.select("a")
        var authors: [AO3User] = []
        authors.reserveCapacity(authorLinks.size())

        for link in authorLinks {
            let authorText = try link.text()
            let range = NSRange(authorText.startIndex..., in: authorText)
            if let match = Self.pseudRegex.firstMatch(in: authorText, range: range),
               let usernameRange = Range(match.range(at: 1), in: authorText),
               let parenStart = authorText.firstIndex(of: "(") {
                let username = String(authorText[usernameRange])
                let pseud = String(authorText[..<parenStart]).trimmingCharacters(in: .whitespaces)
                authors.append(AO3User(username: username, pseud: pseud, lightweight: true))
            } else {
                authors.append(AO3User(username: authorText, pseud: authorText, lightweight: true))
            }
        }

        return authors
    }

    private func parseStats(from statsDL: Element) throws -> [String: String] {
        var tempStats: [String: String] = [:]
        var hasBookmarks = false

        for dd in try statsDL.select("dd") {
            let className = try dd.className()
            switch className {
            case "status", "published":
                continue
            case "bookmarks":
                if let link = try dd.select("a").first() {
                    tempStats["bookmarks"] = try link.text()
                    hasBookmarks = true
                }
            default:
                if !className.isEmpty {
                    tempStats[className] = try dd.text()
                }
            }
        }

        if !hasBookmarks {
            tempStats["bookmarks"] = "0"
        }

        return tempStats
    }

    private func parseDates(from statsDL: Element) throws -> (published: Date, updated: Date) {
        var published = Date()
        var updated: Date?

        if let publishedDD = try statsDL.select("dd.published").first() {
            let publishedText = try publishedDD.text()
            published = AO3DateParser.shared.parseISODate(publishedText) ?? Date()
        }

        if let statusDD = try statsDL.select("dd.status").first() {
            let statusText = try statusDD.text()
            updated = AO3DateParser.shared.parseISODate(statusText)
        }

        return (published, updated ?? published)
    }

    private func parseChapters(from document: Document, workID: Int, fallbackTitle: String) throws -> [AO3ChapterInfo] {
        if let chapterSelect = try document.getElementById("selected_id") {
            let options = try chapterSelect.select("option")
            var tempChapters: [AO3ChapterInfo] = []
            tempChapters.reserveCapacity(options.size())

            for (index, option) in options.enumerated() {
                if let chapterID = Int(try option.attr("value")) {
                    let rawTitle = try option.text()
                    tempChapters.append(AO3ChapterInfo(
                        id: chapterID,
                        number: index + 1,
                        title: stripChapterNumberPrefix(from: rawTitle)
                    ))
                }
            }
            if !tempChapters.isEmpty {
                return tempChapters
            }
        }

        // Single-chapter work (no chapter dropdown)
        return [AO3ChapterInfo(id: workID, number: 1, title: fallbackTitle)]
    }

    private func parseWorkSkinCSS(from document: Document) throws -> String? {
        for styleTag in try document.select("style") {
            let css = try styleTag.html()
            if css.contains("#workskin") {
                return css
            }
        }
        return nil
    }

    private func parseFirstChapterContent(from scope: Element) throws -> (content: String?, html: String?) {
        guard let article = try scope.select("[role=article]").first() else {
            return (nil, nil)
        }

        // AO3's chapters/_chapter.html.erb only places `<h3 class="landmark heading" id="work">Chapter Text</h3>`
        // plus sanitized `chapter.content` inside `[role=article]` — never summary/notes.
        // Removing only `h3.landmark` preserves author `<hr>` scene breaks intact.
        for landmark in try article.select("h3.landmark") {
            try landmark.remove()
        }

        let html = try article.html()
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (nil, nil)
        }

        let paragraphs = try article.select("p")
        let content: String
        if !paragraphs.isEmpty() {
            content = try paragraphs.map { try $0.text() }.joined(separator: "\n")
        } else {
            content = try article.text()
        }

        return (content, html)
    }

    private func parseNotes(from scope: Element) throws -> [String] {
        var tempNotes: [String] = []
        for noteModule in try scope.select("div.notes.module") {
            if let userstuff = try noteModule.select(".userstuff").first() {
                let paragraphs = try userstuff.select("p")
                let noteText: String
                if !paragraphs.isEmpty() {
                    noteText = try paragraphs.map { try $0.text() }.joined(separator: "\n")
                } else {
                    noteText = try userstuff.text()
                }
                if !noteText.isEmpty {
                    tempNotes.append(noteText)
                }
            }
        }
        return tempNotes
    }

    private func parseSummary(from scope: Element) throws -> String {
        if let summaryDiv = try scope.select("div.summary.module").first(),
           let blockquote = try summaryDiv.select("blockquote.userstuff").first() {
            let paragraphs = try blockquote.select("p")
            if !paragraphs.isEmpty() {
                return try paragraphs.map { try $0.html() }.joined(separator: "\n")
            }
            return try blockquote.html()
        }
        return ""
    }

    // MARK: - Tag & String Helpers

    private func firstTag(_ cssClass: String, in metaDL: Element) throws -> String {
        try metaDL.select("dd.\(cssClass).tags a.tag").first()?.text() ?? ""
    }

    private func tagList(_ cssClass: String, in metaDL: Element) throws -> [String] {
        try metaDL.select("dd.\(cssClass).tags a.tag").map { try $0.text() }
    }

    private func stripChapterNumberPrefix(from title: String) -> String {
        let range = NSRange(title.startIndex..., in: title)
        guard let match = Self.chapterPrefixRegex.firstMatch(in: title, range: range),
              let swiftRange = Range(match.range, in: title) else {
            return title
        }
        var copy = title
        copy.removeSubrange(swiftRange)
        return copy
    }

    private func extractChapterID(fromHref href: String) -> Int? {
        let range = NSRange(href.startIndex..., in: href)
        guard let match = Self.chapterIDFromHrefRegex.firstMatch(in: href, range: range),
              let captureRange = Range(match.range(at: 1), in: href) else {
            return nil
        }
        return Int(href[captureRange])
    }
}
