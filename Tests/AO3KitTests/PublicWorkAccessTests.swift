import Foundation
import Testing
@testable import AO3Kit

struct PublicWorkAccessTests {
    private let access = PublicWorkAccess(workID: 42)
    private let chapter = "https://archiveofourown.org/works/42/chapters/71"

    @Test func firstChapterPreservesAnonymousReadingChoice() throws {
        let request = URLRequest(url: try #require(URL(string: chapter)))
        let next = try #require(access.redirectRequest(request))
        #expect(next.url?.absoluteString == chapter + "?view_adult=true")
        #expect(!next.httpShouldHandleCookies)
        #expect(access.redirectRequest(next)?.url == next.url)
    }

    @Test func unrelatedRedirectsAreBlocked() throws {
        for target in ["https://archiveofourown.org/users/login",
                       "https://archiveofourown.org/works/43/chapters/71",
                       "https://example.com/works/42/chapters/71",
                       "http://archiveofourown.org/works/42/chapters/71"] {
            let request = URLRequest(url: try #require(URL(string: target)))
            #expect(access.redirectRequest(request) == nil)
        }
    }

    @Test func requiresReadableWorkText() throws {
        let url = try #require(URL(string: chapter + "?view_adult=true"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                  headerFields: ["Content-Type": "text/html"]))
        let warning = "<div role='article'>This work could have adult content.</div>"
        let work = "<div id='workskin'><h2 class='title heading'>Title</h2><div role='article'>Text</div></div>"
        #expect(try !access.isReadable(Data(warning.utf8), response: response))
        #expect(try access.isReadable(Data(work.utf8), response: response))
        let restricted = "This work is only available to registered users." + work
        #expect(try !access.isReadable(Data(restricted.utf8), response: response))
    }
}
