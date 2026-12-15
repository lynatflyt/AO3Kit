import Foundation
import SwiftSoup

/// Parses AO3 single-chapter and full-work (`?view_full_work=true`) HTML into `AO3Chapter` models.
internal struct AO3ChapterParser {
    private static let chapterTitleRegex = try! NSRegularExpression(
        pattern: #"^Chapter\s+(\d+)(?::\s*(.*))?$"#
    )
    private static let chapterIDFromHrefRegex = try! NSRegularExpression(
        pattern: #"/chapters/(\d+)"#
    )

    /// Parses a single chapter page document into `chapter`.
    func parse(document: Document, into chapter: AO3Chapter) throws {
        let scope: Element = (try? document.getElementById("chapters")) ?? document

        let (number, title) = try parseChapterInfo(from: scope)
        chapter.number = number
        chapter.title = title

        chapter.notes = try parseNotes(from: scope)
        chapter.summary = try parseSummary(from: scope)

        let (content, html) = try parseArticle(from: scope)
        chapter.content = content
        chapter.contentHTML = html
    }

    /// Parses every chapter from a `?view_full_work=true` document in a single pass.
    func parseAllChapters(from document: Document, workID: Int) throws -> [AO3Chapter] {
        guard let chaptersContainer = try document.getElementById("chapters") else {
            return []
        }

        let chapterDivs = try chaptersContainer.select("> div.chapter")
        if !chapterDivs.isEmpty() {
            var chapters: [AO3Chapter] = []
            chapters.reserveCapacity(chapterDivs.size())

            for (index, chapterDiv) in chapterDivs.enumerated() {
                let (parsedNumber, title) = try parseChapterInfo(from: chapterDiv)
                let number = parsedNumber > 0 ? parsedNumber : (index + 1)

                // Chapter link inside `<h3 class="title"><a href="/works/.../chapters/:id">`
                let chapterID = try extractChapterID(from: chapterDiv) ?? (workID + index)
                let notes = try parseNotes(from: chapterDiv)
                let summary = try parseSummary(from: chapterDiv)
                let (content, html) = try parseArticle(from: chapterDiv)

                chapters.append(AO3Chapter(
                    workID: workID,
                    chapterID: chapterID,
                    number: number,
                    title: title,
                    content: content,
                    contentHTML: html,
                    notes: notes,
                    summary: summary
                ))
            }
            return chapters
        }

        // Single-chapter work: `#chapters` contains `[role=article]` directly
        let workskin: Element = (try? document.getElementById("workskin")) ?? document
        let title = try workskin.select("h2.title.heading").first()?.text() ?? ""
        let notes = try parseNotes(from: workskin)
        let summary = try parseSummary(from: workskin)
        let (content, html) = try parseArticle(from: chaptersContainer)

        guard !html.isEmpty else { return [] }

        return [
            AO3Chapter(
                workID: workID,
                chapterID: workID,
                number: 1,
                title: title,
                content: content,
                contentHTML: html,
                notes: notes,
                summary: summary
            )
        ]
    }

    // MARK: - Private Parsing Helpers

    private func parseChapterInfo(from scope: Element) throws -> (number: Int, title: String) {
        guard let prefaceDiv = try scope.select("div.chapter.preface.group").first(),
              let h3 = try prefaceDiv.select("h3.title, h3").first() else {
            return (1, "")
        }

        let fullText = try h3.text().trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(fullText.startIndex..., in: fullText)

        if let match = Self.chapterTitleRegex.firstMatch(in: fullText, range: range) {
            var chapterNumber = 1
            if let numberRange = Range(match.range(at: 1), in: fullText) {
                chapterNumber = Int(fullText[numberRange]) ?? 1
            }

            var chapterTitle = ""
            if match.numberOfRanges > 2,
               let titleRange = Range(match.range(at: 2), in: fullText) {
                chapterTitle = String(fullText[titleRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            return (chapterNumber, chapterTitle)
        }

        return (1, fullText)
    }

    /// Extracts both plain text and inner HTML in a single `[role=article]` lookup.
    /// Removes only AO3's screen-reader `h3.landmark` heading; never strips `<hr>` scene breaks.
    private func parseArticle(from scope: Element) throws -> (content: String, html: String) {
        guard let article = try scope.select("[role=article]").first() else {
            return ("", "")
        }

        for landmark in try article.select("h3.landmark") {
            try landmark.remove()
        }

        let html = try article.html()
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

    private func extractChapterID(from chapterDiv: Element) throws -> Int? {
        guard let link = try chapterDiv.select("h3.title a[href*='/chapters/']").first() else {
            return nil
        }
        let href = try link.attr("href")
        let range = NSRange(href.startIndex..., in: href)
        guard let match = Self.chapterIDFromHrefRegex.firstMatch(in: href, range: range),
              let captureRange = Range(match.range(at: 1), in: href) else {
            return nil
        }
        return Int(href[captureRange])
    }
}
