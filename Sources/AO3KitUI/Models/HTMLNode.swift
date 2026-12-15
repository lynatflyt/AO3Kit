import Foundation

/// Types of HTML content that require WKWebView fallback rendering.
public enum WebContentType: Sendable, Equatable {
    case table
    case image(src: String, alt: String?)
    case ruby
    case figure
    case embed
    case workSkinBlock
    case unknownBlock
}

/// Intermediate representation of parsed AO3 HTML.
public enum HTMLNode: Sendable {
    // Block-level elements
    case paragraph(children: [HTMLNode], alignment: AO3TextAlignment? = nil)
    case heading(level: Int, children: [HTMLNode])
    case blockquote(children: [HTMLNode])
    case codeBlock(code: String, language: String?)
    case preformatted(text: String)
    case horizontalRule
    case list(ordered: Bool, items: [[HTMLNode]])
    case listItem(children: [HTMLNode])
    case div(children: [HTMLNode], attributes: [String: String])
    case details(summary: [HTMLNode], content: [HTMLNode])

    // Web content (rendered in WKWebView fallback)
    case webContent(rawHTML: String, elementType: WebContentType)

    // Inline elements
    case text(String)
    case formatted(children: [HTMLNode], style: TextStyle)
    case link(url: String, children: [HTMLNode])
    case lineBreak
    case span(children: [HTMLNode], className: String?)

    /// Whether this node is a block-level element.
    public var isBlock: Bool {
        switch self {
        case .paragraph, .heading, .blockquote, .codeBlock,
             .preformatted, .horizontalRule, .list, .div, .details, .webContent:
            return true
        case .text, .formatted, .link, .lineBreak, .span, .listItem:
            return false
        }
    }
}

/// Accumulated inline text styling attributes.
public struct TextStyle: Sendable, Equatable {
    public var isBold: Bool = false
    public var isItalic: Bool = false
    public var isUnderlined: Bool = false
    public var isStrikethrough: Bool = false
    public var isSuperscript: Bool = false
    public var isSubscript: Bool = false
    public var isCode: Bool = false
    public var color: ColorInfo? = nil
    public var alignment: AO3TextAlignment? = nil
    public var isRTL: Bool = false

    public init() {}

    /// Merges child style overrides on top of this parent style.
    public func merging(_ other: TextStyle) -> TextStyle {
        var result = self
        if other.isBold { result.isBold = true }
        if other.isItalic { result.isItalic = true }
        if other.isUnderlined { result.isUnderlined = true }
        if other.isStrikethrough { result.isStrikethrough = true }
        if other.isSuperscript { result.isSuperscript = true }
        if other.isSubscript { result.isSubscript = true }
        if other.isCode { result.isCode = true }
        if other.color != nil { result.color = other.color }
        if other.alignment != nil { result.alignment = other.alignment }
        if other.isRTL { result.isRTL = true }
        return result
    }
}

/// RGB color representation parsed from work skin CSS.
public struct ColorInfo: Sendable, Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Creates a `ColorInfo` from a 6-digit (or 3-digit) hex string, with or without `#`.
    public static func fromHex(_ hex: String) -> ColorInfo {
        var sanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if sanitized.hasPrefix("#") {
            sanitized.removeFirst()
        }
        if sanitized.count == 3 {
            sanitized = sanitized.map { "\($0)\($0)" }.joined()
        }

        var rgb: UInt64 = 0
        Scanner(string: sanitized).scanHexInt64(&rgb)

        return ColorInfo(
            red: Double((rgb & 0xFF0000) >> 16) / 255.0,
            green: Double((rgb & 0x00FF00) >> 8) / 255.0,
            blue: Double(rgb & 0x0000FF) / 255.0
        )
    }
}

/// Text alignment options for chapter rendering.
public enum AO3TextAlignment: String, Sendable, Hashable {
    case leading
    case center
    case trailing
    case justified
}
