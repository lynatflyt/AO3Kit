import Foundation
import SwiftSoup

/// Superclass for AO3 HTML-backed data models.
open class AO3Data: Codable, @unchecked Sendable {
    internal var errorMappings: [Int: String] = [:]

    /// Fetches and parses the SwiftSoup Document for this resource.
    internal func getDocument() async throws -> Document {
        try await getDocument(try buildURL(), depth: 0)
    }

    /// Retrieves and parses an AO3 HTML page, handling adult-content fallback and passive session checks.
    private func getDocument(_ url: String, depth: Int) async throws -> Document {
        let response = try await AO3Utils.get(url)

        guard response.statusCode == 200 else {
            throw AO3Exception.invalidStatusCode(response.statusCode, errorMappings[response.statusCode])
        }

        guard let body = String(data: response.data, encoding: .utf8) else {
            throw AO3Exception.noBodyReturned
        }

        // Safety net if an endpoint still returned the adult warning interstitial.
        if body.range(of: "This work could have adult content", options: .caseInsensitive) != nil {
            guard depth < 2 else {
                throw AO3Exception.tooManyRedirects
            }
            return try await getDocument(Self.appendViewAdult(to: url), depth: depth + 1)
        }

        if body.range(of: "This work is only available to registered users", options: .caseInsensitive) != nil {
            throw AO3Exception.registeredUsersOnly
        }

        let document = try SwiftSoup.parse(body)

        // Passively validate session only when logged in (avoids 3 full-DOM scans when logged out).
        await AO3.validateSession(from: document)

        return document
    }

    /// Encodes this object to a JSON string.
    public func toJSON() throws -> String {
        let data = try AO3Utils.jsonEncoder.encode(self)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    /// Decodes a JSON string back into the specified type.
    public static func fromJSON<T: Decodable>(_ json: String, as type: T.Type) throws -> T {
        guard let data = json.data(using: .utf8) else {
            throw AO3Exception.generic("Invalid JSON string")
        }
        return try AO3Utils.jsonDecoder.decode(type, from: data)
    }

    /// Builds the URL to fetch for this model.
    internal func buildURL() throws -> String {
        throw AO3Exception.generic("buildURL() must be implemented by subclasses of AO3Data")
    }

    /// Appends `view_adult=true` to a URL if not already present.
    internal static func appendViewAdult(to url: String) -> String {
        if url.contains("view_adult=true") {
            return url
        }
        return url.contains("?") ? "\(url)&view_adult=true" : "\(url)?view_adult=true"
    }
}
