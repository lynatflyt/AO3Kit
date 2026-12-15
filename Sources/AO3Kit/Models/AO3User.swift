import Foundation
import SwiftSoup

/// Object representing an AO3 user. Exposes profile icon, works, fandoms, and sidebar counts.
public class AO3User: AO3Data, @unchecked Sendable {
    private static let sidebarCountRegex = try! NSRegularExpression(pattern: #"\((\d+)\)"#)
    private static let defaultIconPath = "/images/skins/iconsets/default/icon_user.png"

    public let username: String
    public let pseud: String

    // MARK: - Dashboard Data (loaded on init)

    public private(set) var imageURL: URL?
    public private(set) var fandoms: [String] = []
    public private(set) var recentWorks: [AO3Work] = []

    // MARK: - Counts (from sidebar)

    public private(set) var worksCount: Int?
    public private(set) var seriesCount: Int?
    public private(set) var bookmarksCount: Int?
    public private(set) var collectionsCount: Int?
    public private(set) var giftsCount: Int?

    // MARK: - Profile Data (loaded on demand via loadProfile())

    public private(set) var joinDate: Date?
    public private(set) var userID: Int?
    public private(set) var bio: String?
    public private(set) var pseuds: [String]?
    public private(set) var profileLoaded: Bool = false

    internal init(username: String, pseud: String) async throws {
        self.username = username
        self.pseud = pseud
        super.init()
        try await loadUserData()
    }

    /// Lightweight initializer that stores username/pseud without making a network request.
    internal init(username: String, pseud: String, lightweight: Bool) {
        self.username = username
        self.pseud = pseud
        super.init()
    }

    private enum CodingKeys: String, CodingKey {
        case username, pseud, imageURL, fandoms, recentWorks
        case worksCount, seriesCount, bookmarksCount, collectionsCount, giftsCount
        case joinDate, userID, bio, pseuds, profileLoaded
    }

    required public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        username = try container.decode(String.self, forKey: .username)
        pseud = try container.decode(String.self, forKey: .pseud)
        imageURL = try container.decodeIfPresent(URL.self, forKey: .imageURL)
        fandoms = try container.decode([String].self, forKey: .fandoms)
        recentWorks = try container.decode([AO3Work].self, forKey: .recentWorks)
        worksCount = try container.decodeIfPresent(Int.self, forKey: .worksCount)
        seriesCount = try container.decodeIfPresent(Int.self, forKey: .seriesCount)
        bookmarksCount = try container.decodeIfPresent(Int.self, forKey: .bookmarksCount)
        collectionsCount = try container.decodeIfPresent(Int.self, forKey: .collectionsCount)
        giftsCount = try container.decodeIfPresent(Int.self, forKey: .giftsCount)
        joinDate = try container.decodeIfPresent(Date.self, forKey: .joinDate)
        userID = try container.decodeIfPresent(Int.self, forKey: .userID)
        bio = try container.decodeIfPresent(String.self, forKey: .bio)
        pseuds = try container.decodeIfPresent([String].self, forKey: .pseuds)
        profileLoaded = try container.decodeIfPresent(Bool.self, forKey: .profileLoaded) ?? false
        super.init()
    }

    public override func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(username, forKey: .username)
        try container.encode(pseud, forKey: .pseud)
        try container.encodeIfPresent(imageURL, forKey: .imageURL)
        try container.encode(fandoms, forKey: .fandoms)
        try container.encode(recentWorks, forKey: .recentWorks)
        try container.encodeIfPresent(worksCount, forKey: .worksCount)
        try container.encodeIfPresent(seriesCount, forKey: .seriesCount)
        try container.encodeIfPresent(bookmarksCount, forKey: .bookmarksCount)
        try container.encodeIfPresent(collectionsCount, forKey: .collectionsCount)
        try container.encodeIfPresent(giftsCount, forKey: .giftsCount)
        try container.encodeIfPresent(joinDate, forKey: .joinDate)
        try container.encodeIfPresent(userID, forKey: .userID)
        try container.encodeIfPresent(bio, forKey: .bio)
        try container.encodeIfPresent(pseuds, forKey: .pseuds)
        try container.encode(profileLoaded, forKey: .profileLoaded)
    }

    // MARK: - Data Loading

    private func loadUserData() async throws {
        let document = try await getDocument()

        if let img = try document.select("#main img.icon").first() {
            let src = try img.attr("src")
            if !src.isEmpty && !src.contains(Self.defaultIconPath) {
                if src.hasPrefix("/") {
                    imageURL = URL(string: "\(AO3Utils.baseURL)\(src)")
                } else if src.hasPrefix("http") {
                    imageURL = URL(string: src)
                }
            }
        }

        var tempFandoms: [String] = []
        if let userFandomsDiv = try document.getElementById("user-fandoms") {
            for link in try userFandomsDiv.select("ol.index.group li a") {
                tempFandoms.append(try link.text())
            }
        }
        fandoms = tempFandoms

        var tempRecentWorks: [AO3Work] = []
        if let userWorksDiv = try document.getElementById("user-works") {
            for blurb in try userWorksDiv.select("li.work.blurb.group") {
                let elementId = blurb.id()
                guard elementId.hasPrefix("work_"),
                      let workID = Int(elementId.dropFirst(5)) else {
                    continue
                }
                if let work = try? AO3Work(id: workID, blurb: blurb) {
                    tempRecentWorks.append(work)
                }
            }
        }
        recentWorks = tempRecentWorks

        parseSidebarCounts(from: document)
    }

    /// Loads additional profile details (join date, bio, user ID, pseuds).
    public func loadProfile() async throws {
        guard !profileLoaded else { return }

        let profileURL = AO3Utils.paginatedUserURL(username: username, path: "profile", page: 1)
        let response = try await AO3Utils.get(profileURL)

        guard response.statusCode == 200 else {
            throw AO3Exception.invalidStatusCode(response.statusCode, nil)
        }

        guard let body = String(data: response.data, encoding: .utf8) else {
            throw AO3Exception.noBodyReturned
        }

        let document = try SwiftSoup.parse(body)
        await AO3.validateSession(from: document)

        if let metaDL = try document.select("dl.meta").first() {
            let dts = try metaDL.select("dt").array()
            let dds = try metaDL.select("dd").array()

            for (index, dt) in dts.enumerated() where index < dds.count {
                let dtText = try dt.text()
                let dd = dds[index]
                let ddText = try dd.text()

                if dtText.contains("joined on") {
                    joinDate = AO3DateParser.shared.parseISODate(ddText)
                } else if dtText.contains("user ID") {
                    userID = Int(ddText.trimmingCharacters(in: .whitespaces))
                } else if dtText.contains("pseuds") {
                    pseuds = try dd.select("a").map { try $0.text() }
                }
            }
        }

        if let bioBlock = try document.select("div.bio blockquote.userstuff").first() {
            bio = try bioBlock.html()
        }

        parseSidebarCounts(from: document)
        profileLoaded = true
    }

    private func parseSidebarCounts(from document: Document) {
        do {
            for link in try document.select("#dashboard ul.navigation a") {
                let text = try link.text()
                let range = NSRange(text.startIndex..., in: text)
                guard let match = Self.sidebarCountRegex.firstMatch(in: text, range: range),
                      let countRange = Range(match.range(at: 1), in: text),
                      let count = Int(text[countRange]) else {
                    continue
                }

                if text.hasPrefix("Works") {
                    worksCount = count
                } else if text.hasPrefix("Series") {
                    seriesCount = count
                } else if text.hasPrefix("Bookmarks") {
                    bookmarksCount = count
                } else if text.hasPrefix("Collections") {
                    collectionsCount = count
                } else if text.hasPrefix("Gifts") {
                    giftsCount = count
                }
            }
        } catch {
            // Sidebar counts are optional
        }
    }

    internal override func buildURL() -> String {
        let encodedUsername = AO3Utils.pathComponentEncode(username)
        let encodedPseud = AO3Utils.pathComponentEncode(pseud)
        return "\(AO3Utils.baseURL)/users/\(encodedUsername)/pseuds/\(encodedPseud)"
    }
}
