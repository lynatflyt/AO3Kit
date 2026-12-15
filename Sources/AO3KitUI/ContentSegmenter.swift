import Foundation

/// Segments parsed HTML nodes into contiguous native text runs and WKWebView fallback blocks.
public struct ContentSegmenter {
    /// Groups consecutive native nodes together and isolates web content into dedicated segments.
    public static func segment(_ nodes: [HTMLNode]) -> [ContentSegment] {
        var segments: [ContentSegment] = []
        var currentNativeNodes: [HTMLNode] = []

        for node in nodes {
            if case .webContent(let rawHTML, let elementType) = node {
                if !currentNativeNodes.isEmpty {
                    segments.append(.nativeText(nodes: currentNativeNodes, id: UUID()))
                    currentNativeNodes = []
                }
                segments.append(.webContent(html: rawHTML, type: elementType, id: UUID()))
            } else if containsWebContent(node) {
                for childSegment in segmentNodeWithWebContent(node) {
                    switch childSegment {
                    case .nativeText(let nativeNodes, _):
                        currentNativeNodes.append(contentsOf: nativeNodes)
                    case .webContent:
                        if !currentNativeNodes.isEmpty {
                            segments.append(.nativeText(nodes: currentNativeNodes, id: UUID()))
                            currentNativeNodes = []
                        }
                        segments.append(childSegment)
                    }
                }
            } else {
                currentNativeNodes.append(node)
            }
        }

        if !currentNativeNodes.isEmpty {
            segments.append(.nativeText(nodes: currentNativeNodes, id: UUID()))
        }

        return segments
    }

    private static func containsWebContent(_ node: HTMLNode) -> Bool {
        switch node {
        case .webContent:
            return true
        case .paragraph(let children, _),
             .heading(_, let children),
             .blockquote(let children),
             .listItem(let children),
             .div(let children, _),
             .formatted(let children, _),
             .link(_, let children),
             .span(let children, _):
            return children.contains(where: containsWebContent)
        case .list(_, let items):
            return items.contains { $0.contains(where: containsWebContent) }
        case .details(let summary, let content):
            return summary.contains(where: containsWebContent) || content.contains(where: containsWebContent)
        case .text, .lineBreak, .horizontalRule, .codeBlock, .preformatted:
            return false
        }
    }

    private static func segmentNodeWithWebContent(_ node: HTMLNode) -> [ContentSegment] {
        switch node {
        case .webContent(let rawHTML, let elementType):
            return [.webContent(html: rawHTML, type: elementType, id: UUID())]

        case .paragraph(let children, let alignment):
            return segmentChildren(children, wrapNative: { .paragraph(children: $0, alignment: alignment) })

        case .heading(let level, let children):
            return segmentChildren(children, wrapNative: { .heading(level: level, children: $0) })

        case .blockquote(let children):
            return segmentChildren(children, wrapNative: { .blockquote(children: $0) })

        case .div(let children, let attributes):
            return segmentChildren(children, wrapNative: { .div(children: $0, attributes: attributes) })

        case .formatted(let children, let style):
            return segmentChildren(children, wrapNative: { .formatted(children: $0, style: style) })

        case .link(let url, let children):
            return segmentChildren(children, wrapNative: { .link(url: url, children: $0) })

        case .span(let children, let className):
            return segmentChildren(children, wrapNative: { .span(children: $0, className: className) })

        case .listItem(let children):
            return segmentChildren(children, wrapNative: { .listItem(children: $0) })

        case .details, .list, .text, .lineBreak, .horizontalRule, .codeBlock, .preformatted:
            return [.nativeText(nodes: [node], id: UUID())]
        }
    }

    private static func segmentChildren(
        _ children: [HTMLNode],
        wrapNative: ([HTMLNode]) -> HTMLNode
    ) -> [ContentSegment] {
        var segments: [ContentSegment] = []
        var currentNativeChildren: [HTMLNode] = []

        for child in children {
            if case .webContent(let rawHTML, let elementType) = child {
                if !currentNativeChildren.isEmpty {
                    segments.append(.nativeText(nodes: [wrapNative(currentNativeChildren)], id: UUID()))
                    currentNativeChildren = []
                }
                segments.append(.webContent(html: rawHTML, type: elementType, id: UUID()))
            } else if containsWebContent(child) {
                if !currentNativeChildren.isEmpty {
                    segments.append(.nativeText(nodes: [wrapNative(currentNativeChildren)], id: UUID()))
                    currentNativeChildren = []
                }
                segments.append(contentsOf: segmentNodeWithWebContent(child))
            } else {
                currentNativeChildren.append(child)
            }
        }

        if !currentNativeChildren.isEmpty {
            segments.append(.nativeText(nodes: [wrapNative(currentNativeChildren)], id: UUID()))
        }

        return segments
    }
}
