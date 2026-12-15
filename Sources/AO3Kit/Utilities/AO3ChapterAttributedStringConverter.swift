import Foundation
import SwiftSoup

/// Converts AO3 chapter HTML into a Foundation `AttributedString` without pulling in SwiftUI.
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
internal struct AO3ChapterAttributedStringConverter {
    /// Parses the HTML fragment in a single SwiftSoup pass and preserves inline emphasis/strong formatting.
    static func convert(_ html: String) throws -> AttributedString {
        guard !html.isEmpty else { return AttributedString() }

        let document = try SwiftSoup.parseBodyFragment(html)
        guard let body = document.body() else { return AttributedString() }

        var result = AttributedString()
        try appendChildren(of: body, to: &result, attributes: AttributeContainer())
        return result
    }

    private static let blockTags: Set<String> = [
        "p", "div", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "li", "pre"
    ]

    private static func appendChildren(
        of element: Element,
        to result: inout AttributedString,
        attributes: AttributeContainer
    ) throws {
        for child in element.getChildNodes() {
            if let textNode = child as? TextNode {
                let raw = textNode.text()
                guard !raw.isEmpty else { continue }
                var segment = AttributedString(raw)
                segment.setAttributes(attributes)
                result += segment
            } else if let childElement = child as? Element {
                let tag = childElement.tagName().lowercased()

                if tag == "br" {
                    result += AttributedString("\n")
                    continue
                }

                var childAttributes = attributes
                switch tag {
                case "em", "i":
                    childAttributes.inlinePresentationIntent =
                        childAttributes.inlinePresentationIntent.map { $0.union(.emphasized) } ?? .emphasized
                case "strong", "b":
                    childAttributes.inlinePresentationIntent =
                        childAttributes.inlinePresentationIntent.map { $0.union(.stronglyEmphasized) } ?? .stronglyEmphasized
                case "code":
                    childAttributes.inlinePresentationIntent =
                        childAttributes.inlinePresentationIntent.map { $0.union(.code) } ?? .code
                case "s", "strike", "del":
                    childAttributes.inlinePresentationIntent =
                        childAttributes.inlinePresentationIntent.map { $0.union(.strikethrough) } ?? .strikethrough
                default:
                    break
                }

                let isBlock = blockTags.contains(tag)
                if isBlock && !result.characters.isEmpty && result.characters.last != "\n" {
                    result += AttributedString("\n")
                }

                try appendChildren(of: childElement, to: &result, attributes: childAttributes)

                if isBlock && !result.characters.isEmpty && result.characters.last != "\n" {
                    result += AttributedString("\n")
                }
            }
        }
    }
}
