import Foundation

/// Object exposing information about a chapter: title, plain/HTML content, and author notes.
public class AO3Chapter: AO3Data, @unchecked Sendable {
    public let workID: Int
    public let id: Int
    public internal(set) var number: Int = 1
    public internal(set) var title: String = ""
    public internal(set) var content: String = ""
    public internal(set) var contentHTML: String = ""
    public internal(set) var notes: [String] = []
    public internal(set) var summary: String = ""

    /// Work metadata parsed from the chapter page header (for cache refresh without extra requests).
    public internal(set) var parsedWork: AO3Work?

    internal init(workID: Int, chapterID: Int) async throws {
        self.workID = workID
        self.id = chapterID
        super.init()
        try await loadChapterData()
    }

    /// Public initializer for creating a chapter from pre-parsed work or full-work page data.
    public init(
        workID: Int,
        chapterID: Int,
        number: Int,
        title: String,
        content: String,
        contentHTML: String,
        notes: [String],
        summary: String
    ) {
        self.workID = workID
        self.id = chapterID
        self.number = number
        self.title = title
        self.content = content
        self.contentHTML = contentHTML
        self.notes = notes
        self.summary = summary
        super.init()
    }

    private enum CodingKeys: String, CodingKey {
        case workID, id, number, title, content, contentHTML, notes, summary
    }

    required public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workID = try container.decode(Int.self, forKey: .workID)
        id = try container.decode(Int.self, forKey: .id)
        number = try container.decodeIfPresent(Int.self, forKey: .number) ?? 1
        title = try container.decode(String.self, forKey: .title)
        content = try container.decode(String.self, forKey: .content)
        contentHTML = try container.decodeIfPresent(String.self, forKey: .contentHTML) ?? ""
        notes = try container.decode([String].self, forKey: .notes)
        summary = try container.decode(String.self, forKey: .summary)
        super.init()
    }

    public override func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(workID, forKey: .workID)
        try container.encode(id, forKey: .id)
        try container.encode(number, forKey: .number)
        try container.encode(title, forKey: .title)
        try container.encode(content, forKey: .content)
        try container.encode(contentHTML, forKey: .contentHTML)
        try container.encode(notes, forKey: .notes)
        try container.encode(summary, forKey: .summary)
    }

    private func loadChapterData() async throws {
        let document = try await getDocument()

        let parser = AO3ChapterParser()
        try parser.parse(document: document, into: self)

        // Refresh work metadata from the chapter page header without re-parsing `[role=article]`
        // (prevents double DOM scan and stops Chapter N's body from overwriting `firstChapterHTML`)
        self.parsedWork = try? await AO3Work(
            id: workID,
            document: document,
            includeFirstChapter: false
        )
    }

    internal override func buildURL() -> String {
        // Always include `view_adult=true` to bypass adult interstitial redirects
        "\(AO3Utils.baseURL)/works/\(workID)/chapters/\(id)?view_adult=true"
    }

    /// Converts the chapter's HTML content to a Foundation `AttributedString` with inline formatting preserved.
    @available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
    public func getAttributedContent() throws -> AttributedString {
        try AO3ChapterAttributedStringConverter.convert(contentHTML)
    }
}
