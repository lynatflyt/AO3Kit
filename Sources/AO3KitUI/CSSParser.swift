import Foundation

/// Parses AO3 inline `#workskin` CSS to extract colors, text alignments, and rich layout classes.
public struct CSSParser {
    private static let ruleRegex = try! NSRegularExpression(
        pattern: #"(?:#workskin\s+)?(?:\w+)?\.([a-zA-Z_][\w-]*)\s*\{([^}]*)\}"#,
        options: [.caseInsensitive]
    )

    private static let colorRegex = try! NSRegularExpression(
        pattern: #"(?:^|;)\s*color\s*:\s*([^;]+)"#,
        options: [.caseInsensitive]
    )

    private static let textAlignRegex = try! NSRegularExpression(
        pattern: #"(?:^|;)\s*text-align\s*:\s*([^;]+)"#,
        options: [.caseInsensitive]
    )

    private static let rgbRegex = try! NSRegularExpression(
        pattern: #"rgba?\s*\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)"#
    )

    /// CSS properties that cannot be represented by native `NSAttributedString` and require WKWebView fallback.
    private static let layoutPropertyTokens: [String] = [
        "background", "border", "padding", "margin", "width", "max-width", "min-width",
        "height", "display", "float", "position", "box-shadow", "text-shadow",
        "border-radius", "transform", "grid", "flex", "overflow", "opacity", "font-family"
    ]

    /// Pre-allocated CSS named color table.
    private static let namedColors: [String: String] = [
        "black": "000000", "white": "ffffff", "red": "ff0000", "green": "008000",
        "blue": "0000ff", "yellow": "ffff00", "orange": "ffa500", "purple": "800080",
        "pink": "ffc0cb", "gray": "808080", "grey": "808080", "brown": "a52a2a",
        "cyan": "00ffff", "magenta": "ff00ff", "lime": "00ff00", "navy": "000080",
        "teal": "008080", "maroon": "800000", "olive": "808000", "silver": "c0c0c0",
        "aqua": "00ffff", "fuchsia": "ff00ff", "gold": "ffd700", "indigo": "4b0082",
        "violet": "ee82ee", "coral": "ff7f50", "salmon": "fa8072", "crimson": "dc143c",
        "darkred": "8b0000", "darkgreen": "006400", "darkblue": "00008b",
        "darkgray": "a9a9a9", "darkgrey": "a9a9a9", "lightgray": "d3d3d3", "lightgrey": "d3d3d3"
    ]

    /// Parses a work skin `<style>` string into a `WorkSkin`.
    public static func parse(_ css: String?) -> WorkSkin {
        guard let css, !css.isEmpty else {
            return WorkSkin()
        }

        var colorMap: [String: String] = [:]
        var alignmentMap: [String: AO3TextAlignment] = [:]
        var layoutClasses: Set<String> = []

        let range = NSRange(css.startIndex..., in: css)
        for match in Self.ruleRegex.matches(in: css, range: range) {
            guard match.numberOfRanges > 2,
                  let classRange = Range(match.range(at: 1), in: css),
                  let propsRange = Range(match.range(at: 2), in: css) else {
                continue
            }

            let className = String(css[classRange])
            let properties = String(css[propsRange])

            if let hexColor = extractColor(from: properties) {
                colorMap[className] = hexColor
            }
            if let alignment = extractTextAlign(from: properties) {
                alignmentMap[className] = alignment
            }
            if containsLayoutProperty(properties) {
                layoutClasses.insert(className)
            }
        }

        return WorkSkin(
            colorMap: colorMap,
            alignmentMap: alignmentMap,
            layoutClasses: layoutClasses,
            rawCSS: css
        )
    }

    private static func containsLayoutProperty(_ properties: String) -> Bool {
        let lower = properties.lowercased()
        for token in layoutPropertyTokens {
            if lower.contains("\(token):") || lower.contains("\(token) :") {
                return true
            }
        }
        return false
    }

    private static func extractTextAlign(from properties: String) -> AO3TextAlignment? {
        let range = NSRange(properties.startIndex..., in: properties)
        guard let match = Self.textAlignRegex.firstMatch(in: properties, range: range),
              match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: properties) else {
            return nil
        }

        let value = properties[valueRange]
            .replacingOccurrences(of: "!important", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        switch value {
        case "center": return .center
        case "right", "end": return .trailing
        case "left", "start": return .leading
        case "justify": return .justified
        default: return nil
        }
    }

    private static func extractColor(from properties: String) -> String? {
        let range = NSRange(properties.startIndex..., in: properties)
        guard let match = Self.colorRegex.firstMatch(in: properties, range: range),
              match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: properties) else {
            return nil
        }

        let colorValue = properties[valueRange]
            .replacingOccurrences(of: "!important", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if colorValue.hasPrefix("#") {
            var hex = String(colorValue.dropFirst())
            if hex.count == 3 {
                hex = hex.map { "\($0)\($0)" }.joined()
            }
            if hex.count == 6, hex.allSatisfy(\.isHexDigit) {
                return hex.lowercased()
            }
        } else if colorValue.lowercased().hasPrefix("rgb") {
            return rgbToHex(colorValue)
        } else {
            return namedColors[colorValue.lowercased()]
        }

        return nil
    }

    private static func rgbToHex(_ rgb: String) -> String? {
        let range = NSRange(rgb.startIndex..., in: rgb)
        guard let match = Self.rgbRegex.firstMatch(in: rgb, range: range),
              match.numberOfRanges > 3,
              let rRange = Range(match.range(at: 1), in: rgb),
              let gRange = Range(match.range(at: 2), in: rgb),
              let bRange = Range(match.range(at: 3), in: rgb),
              let r = Int(rgb[rRange]),
              let g = Int(rgb[gRange]),
              let b = Int(rgb[bRange]) else {
            return nil
        }

        return String(format: "%02x%02x%02x", min(r, 255), min(g, 255), min(b, 255))
    }
}
