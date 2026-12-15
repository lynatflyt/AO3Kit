import Foundation

/// Parsed representation of an AO3 work skin's `#workskin` stylesheet.
public struct WorkSkin: Sendable {
    /// Maps CSS class names to lowercase 6-digit hex color values (without `#`).
    private let colorMap: [String: String]

    /// Maps CSS class names to native text alignment when defined via `text-align`.
    private let alignmentMap: [String: AO3TextAlignment]

    /// CSS class names that define rich box/layout styling (backgrounds, borders, floats, padding, etc.)
    /// and therefore require WKWebView fallback rendering to preserve the author's layout.
    public let layoutClasses: Set<String>

    /// The original raw `#workskin` CSS string for injection into WKWebView fallbacks.
    public let rawCSS: String?

    /// Creates an empty work skin.
    public init() {
        self.colorMap = [:]
        self.alignmentMap = [:]
        self.layoutClasses = []
        self.rawCSS = nil
    }

    /// Creates a work skin from parsed CSS mappings.
    public init(
        colorMap: [String: String],
        alignmentMap: [String: AO3TextAlignment] = [:],
        layoutClasses: Set<String> = [],
        rawCSS: String? = nil
    ) {
        self.colorMap = colorMap
        self.alignmentMap = alignmentMap
        self.layoutClasses = layoutClasses
        self.rawCSS = rawCSS
    }

    /// Returns the hex color (without `#`) for a CSS class name, if defined.
    public func color(for className: String) -> String? {
        colorMap[className]
    }

    /// Returns the `AO3TextAlignment` for a CSS class name, if defined.
    public func alignment(for className: String) -> AO3TextAlignment? {
        alignmentMap[className]
    }

    /// Whether any class in a space-separated `class` attribute requires WKWebView layout rendering.
    public func requiresWebLayout(forClasses classes: [String]) -> Bool {
        guard !layoutClasses.isEmpty else { return false }
        return classes.contains { layoutClasses.contains($0) }
    }

    /// Checks if a color is defined for the given class.
    public func hasColor(for className: String) -> Bool {
        colorMap[className] != nil
    }

    /// All class names with color mappings.
    public var classNames: [String] {
        Array(colorMap.keys)
    }
}
