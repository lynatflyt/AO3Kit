import Foundation
import SwiftSoup

/// Converts AO3 chapter/notes HTML strings into an `HTMLNode` tree.
public struct HTMLParser: Sendable {
    private static let blockTags: Set<String> = [
        "p", "div", "blockquote", "pre", "ul", "ol", "li",
        "h1", "h2", "h3", "h4", "h5", "h6", "hr", "details",
        "table", "figure", "section", "article", "header", "footer"
    ]

    private static let ao3StructuralClasses: Set<String> = [
        "chapter", "preface", "group", "userstuff", "module",
        "end", "endnotes", "byline", "landmark", "wrapper",
        "meta", "tags", "stats", "series", "associations", "children",
        "parent", "work", "header", "footer", "nav", "navigation"
    ]

    /// Parses an HTML fragment into an array of `HTMLNode`s.
    public static func parse(_ html: String, workSkin: WorkSkin = WorkSkin()) throws -> [HTMLNode] {
        guard !html.isEmpty else { return [] }
        let document = try SwiftSoup.parseBodyFragment(html)
        guard let body = document.body() else { return [] }
        return try parseChildElements(of: body, style: TextStyle(), workSkin: workSkin)
    }

    // MARK: - Recursive Parsing

    private static func parseChildElements(
        of container: Element,
        style: TextStyle,
        workSkin: WorkSkin
    ) throws -> [HTMLNode] {
        var nodes: [HTMLNode] = []
        let children = container.getChildNodes()
        nodes.reserveCapacity(children.count)

        for child in children {
            if let element = child as? Element {
                nodes.append(contentsOf: try parseElement(element, style: style, workSkin: workSkin))
            } else if let textNode = child as? TextNode {
                let text = normalizeWhitespace(textNode.getWholeText())
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    nodes.append(.text(text))
                }
            }
        }

        return nodes
    }

    private static func parseElement(
        _ element: Element,
        style: TextStyle,
        workSkin: WorkSkin
    ) throws -> [HTMLNode] {
        let tag = element.tagName().lowercased()
        let rawClassName = (try? element.className()) ?? ""
        let classes = rawClassName.isEmpty ? [] : rawClassName.split(separator: " ").map(String.init)

        // Skip AO3 screen-reader landmark headings
        if classes.contains("landmark") {
            return []
        }

        switch tag {
        // MARK: Block elements
        case "p":
            // Route paragraphs with rich work-skin layout classes (e.g. text message bubbles, letters)
            // to WKWebView fallback so author styling renders accurately.
            if workSkin.requiresWebLayout(forClasses: classes) {
                return [.webContent(rawHTML: try element.outerHtml(), elementType: .workSkinBlock)]
            }

            var pStyle = style
            applyWorkSkinInlineStyle(classes: classes, workSkin: workSkin, to: &pStyle)

            let alignment = resolveAlignment(element: element, classes: classes, workSkin: workSkin)
            let children = try parseChildren(element, style: pStyle, workSkin: workSkin)
            return [.paragraph(children: children, alignment: alignment)]

        case "h1", "h2", "h3", "h4", "h5", "h6":
            if workSkin.requiresWebLayout(forClasses: classes) {
                return [.webContent(rawHTML: try element.outerHtml(), elementType: .workSkinBlock)]
            }
            let level = Int(tag.dropFirst()) ?? 1
            return [.heading(level: level, children: try parseChildren(element, style: style, workSkin: workSkin))]

        case "blockquote":
            if workSkin.requiresWebLayout(forClasses: classes) {
                return [.webContent(rawHTML: try element.outerHtml(), elementType: .workSkinBlock)]
            }
            return [.blockquote(children: try parseChildren(element, style: style, workSkin: workSkin))]

        case "pre":
            if let codeElement = try? element.select("code").first() {
                let codeText = try codeElement.text()
                let language = try? codeElement.attr("class").replacingOccurrences(of: "language-", with: "")
                return [.codeBlock(code: codeText, language: language?.isEmpty == false ? language : nil)]
            }
            return [.preformatted(text: try element.text())]

        case "code":
            var codeStyle = style
            codeStyle.isCode = true
            return [.formatted(children: try parseChildren(element, style: codeStyle, workSkin: workSkin), style: codeStyle)]

        case "hr":
            return [.horizontalRule]

        case "ul":
            let items = try element.select("> li").map { li in
                try parseChildren(li, style: style, workSkin: workSkin)
            }
            return [.list(ordered: false, items: items)]

        case "ol":
            let items = try element.select("> li").map { li in
                try parseChildren(li, style: style, workSkin: workSkin)
            }
            return [.list(ordered: true, items: items)]

        case "li":
            return [.listItem(children: try parseChildren(element, style: style, workSkin: workSkin))]

        case "div":
            let lowerClasses = Set(classes.map { $0.lowercased() })

            // Skip AO3 summary/notes modules if they appear inside a full document
            if lowerClasses.contains("module") && (lowerClasses.contains("notes") || lowerClasses.contains("summary")) {
                return []
            }

            let isStructuralDiv = classes.isEmpty || lowerClasses.allSatisfy { ao3StructuralClasses.contains($0) }

            // Only route to WKWebView when there is actually a work skin styling this div
            if !isStructuralDiv && workSkin.rawCSS != nil {
                if workSkin.requiresWebLayout(forClasses: classes) || !classes.isEmpty {
                    return [.webContent(rawHTML: try element.outerHtml(), elementType: .workSkinBlock)]
                }
            }

            var divStyle = style
            applyWorkSkinInlineStyle(classes: classes, workSkin: workSkin, to: &divStyle)
            let alignAttr = try? element.attr("align")
            let children = try parseChildElements(of: element, style: divStyle, workSkin: workSkin)

            if let alignAttr, !alignAttr.isEmpty {
                return [.div(children: children, attributes: ["align": alignAttr])]
            }
            if let skinAlignment = classes.compactMap({ workSkin.alignment(for: $0) }).first {
                return [.div(children: children, attributes: ["align": skinAlignment.htmlAlignString])]
            }
            return children

        case "center":
            let children = try parseChildElements(of: element, style: style, workSkin: workSkin)
            return [.div(children: children, attributes: ["align": "center"])]

        case "details":
            let summary = try element.select("> summary").first()
            let summaryNodes = try summary.map { try parseChildren($0, style: style, workSkin: workSkin) } ?? [.text("Details")]

            var contentNodes: [HTMLNode] = []
            for child in element.getChildNodes() {
                if let elem = child as? Element, elem.tagName().lowercased() != "summary" {
                    contentNodes.append(contentsOf: try parseElement(elem, style: style, workSkin: workSkin))
                }
            }
            return [.details(summary: summaryNodes, content: contentNodes)]

        case "summary":
            return try parseChildren(element, style: style, workSkin: workSkin)

        // MARK: Inline formatting
        case "strong", "b":
            var boldStyle = style
            boldStyle.isBold = true
            return [.formatted(children: try parseChildren(element, style: boldStyle, workSkin: workSkin), style: boldStyle)]

        case "em", "i":
            var italicStyle = style
            italicStyle.isItalic = true
            return [.formatted(children: try parseChildren(element, style: italicStyle, workSkin: workSkin), style: italicStyle)]

        case "u", "ins":
            var underlineStyle = style
            underlineStyle.isUnderlined = true
            return [.formatted(children: try parseChildren(element, style: underlineStyle, workSkin: workSkin), style: underlineStyle)]

        case "s", "strike", "del":
            var strikeStyle = style
            strikeStyle.isStrikethrough = true
            return [.formatted(children: try parseChildren(element, style: strikeStyle, workSkin: workSkin), style: strikeStyle)]

        case "sup":
            var supStyle = style
            supStyle.isSuperscript = true
            return [.formatted(children: try parseChildren(element, style: supStyle, workSkin: workSkin), style: supStyle)]

        case "sub":
            var subStyle = style
            subStyle.isSubscript = true
            return [.formatted(children: try parseChildren(element, style: subStyle, workSkin: workSkin), style: subStyle)]

        case "span":
            var spanStyle = style
            // Apply explicit work skin color only (never random hash-based neon colors!)
            applyWorkSkinInlineStyle(classes: classes, workSkin: workSkin, to: &spanStyle)

            if let dir = try? element.attr("dir"), dir.lowercased() == "rtl" {
                spanStyle.isRTL = true
            }

            let children = try parseChildren(element, style: spanStyle, workSkin: workSkin)
            if spanStyle != style {
                return [.formatted(children: children, style: spanStyle)]
            }
            return children

        case "a":
            let href = (try? element.attr("href")) ?? ""
            return [.link(url: href, children: try parseChildren(element, style: style, workSkin: workSkin))]

        case "br":
            return [.lineBreak]

        case "cite", "q", "abbr", "var", "dfn":
            var semanticStyle = style
            semanticStyle.isItalic = true
            return [.formatted(children: try parseChildren(element, style: semanticStyle, workSkin: workSkin), style: semanticStyle)]

        case "kbd", "samp", "tt":
            var codeStyle = style
            codeStyle.isCode = true
            return [.formatted(children: try parseChildren(element, style: codeStyle, workSkin: workSkin), style: codeStyle)]

        case "small", "big", "mark", "time":
            return try parseChildren(element, style: style, workSkin: workSkin)

        // MARK: Web content fallback elements
        case "table", "thead", "tbody", "tr", "th", "td":
            return [.webContent(rawHTML: try element.outerHtml(), elementType: .table)]

        case "img":
            let src = (try? element.attr("src")) ?? ""
            let alt = try? element.attr("alt")
            return [.webContent(rawHTML: try element.outerHtml(), elementType: .image(src: src, alt: alt))]

        case "ruby", "rt", "rp":
            return [.webContent(rawHTML: try element.outerHtml(), elementType: .ruby)]

        case "figure", "figcaption":
            return [.webContent(rawHTML: try element.outerHtml(), elementType: .figure)]

        case "embed", "object", "iframe", "video", "audio":
            return [.webContent(rawHTML: try element.outerHtml(), elementType: .embed)]

        default:
            return [.webContent(rawHTML: try element.outerHtml(), elementType: .unknownBlock)]
        }
    }

    private static func parseChildren(
        _ element: Element,
        style: TextStyle,
        workSkin: WorkSkin
    ) throws -> [HTMLNode] {
        var result: [HTMLNode] = []
        let children = element.getChildNodes()
        result.reserveCapacity(children.count)

        let parentIsBlock = blockTags.contains(element.tagName().lowercased())

        for (index, child) in children.enumerated() {
            if let textNode = child as? TextNode {
                let text = normalizeWhitespace(textNode.getWholeText())
                if text.isEmpty { continue }

                if text == " " && parentIsBlock {
                    let isFirst = index == 0
                    let isLast = index == children.count - 1
                    let prevIsBlock = index > 0 && isBlockElement(children[index - 1])
                    let nextIsBlock = index < children.count - 1 && isBlockElement(children[index + 1])
                    if isFirst || isLast || prevIsBlock || nextIsBlock {
                        continue
                    }
                }

                if text != " " || !result.isEmpty {
                    result.append(.text(text))
                }
            } else if let elem = child as? Element {
                result.append(contentsOf: try parseElement(elem, style: style, workSkin: workSkin))
            }
        }

        return result
    }

    // MARK: - Helpers

    /// Fast O(n) ASCII/Unicode whitespace collapse (replaces per-text-node regex compilation).
    private static func normalizeWhitespace(_ input: String) -> String {
        var output = String()
        output.reserveCapacity(input.count)
        var lastWasSpace = false

        for scalar in input.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpace {
                    output.append(" ")
                    lastWasSpace = true
                }
            } else {
                output.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        return output
    }

    private static func applyWorkSkinInlineStyle(classes: [String], workSkin: WorkSkin, to style: inout TextStyle) {
        for className in classes {
            if let hexColor = workSkin.color(for: className) {
                style.color = ColorInfo.fromHex(hexColor)
                break
            }
        }
    }

    private static func resolveAlignment(
        element: Element,
        classes: [String],
        workSkin: WorkSkin
    ) -> AO3TextAlignment? {
        if let alignAttr = try? element.attr("align"), !alignAttr.isEmpty {
            switch alignAttr.lowercased() {
            case "center": return .center
            case "right": return .trailing
            case "left": return .leading
            case "justify": return .justified
            default: break
            }
        }
        for className in classes {
            if let alignment = workSkin.alignment(for: className) {
                return alignment
            }
        }
        return nil
    }

    private static func isBlockElement(_ node: Node) -> Bool {
        guard let element = node as? Element else { return false }
        return blockTags.contains(element.tagName().lowercased())
    }
}

private extension AO3TextAlignment {
    var htmlAlignString: String {
        switch self {
        case .leading: return "left"
        case .center: return "center"
        case .trailing: return "right"
        case .justified: return "justify"
        }
    }
}
