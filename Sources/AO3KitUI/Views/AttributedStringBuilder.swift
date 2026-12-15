#if canImport(UIKit)
import UIKit

/// Pure-UIKit builder that converts an `HTMLNode` tree into an `NSAttributedString` with cached `UIFont` lookups.
internal struct AttributedStringBuilder {
    private struct FontKey: Hashable {
        let sizeTenths: Int
        let designRaw: String
        let familyName: String?
        let isBold: Bool
        let isItalic: Bool
    }

    private final class FontCache {
        private var storage: [FontKey: UIFont] = [:]
        private var availableFamilies: [String: Bool] = [:]

        func font(
            size: CGFloat,
            design: UIFontDescriptor.SystemDesign,
            familyName: String? = nil,
            isBold: Bool,
            isItalic: Bool
        ) -> UIFont {
            let normalizedFamily = familyName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let activeFamily = (normalizedFamily?.isEmpty == false) ? normalizedFamily : nil

            let key = FontKey(
                sizeTenths: Int((size * 10).rounded()),
                designRaw: design.rawValue,
                familyName: activeFamily,
                isBold: isBold,
                isItalic: isItalic
            )
            if let cached = storage[key] {
                return cached
            }

            var traits: UIFontDescriptor.SymbolicTraits = []
            if isBold { traits.insert(.traitBold) }
            if isItalic { traits.insert(.traitItalic) }

            var font: UIFont?

            if let activeFamily, isFamilyAvailable(activeFamily) {
                var descriptor = UIFontDescriptor(fontAttributes: [.family: activeFamily])
                if !traits.isEmpty, let styled = descriptor.withSymbolicTraits(traits) {
                    descriptor = styled
                }
                font = UIFont(descriptor: descriptor, size: size)
            }

            if font == nil {
                var fallback = UIFont.systemFont(ofSize: size)
                if let designed = fallback.fontDescriptor.withDesign(design) {
                    fallback = UIFont(descriptor: designed, size: size)
                }
                if !traits.isEmpty, let styled = fallback.fontDescriptor.withSymbolicTraits(traits) {
                    fallback = UIFont(descriptor: styled, size: size)
                }
                font = fallback
            }

            let resolved = font ?? UIFont.systemFont(ofSize: size)
            storage[key] = resolved
            return resolved
        }

        private func isFamilyAvailable(_ familyName: String) -> Bool {
            if let cached = availableFamilies[familyName] {
                return cached
            }
            let exists = !UIFont.fontNames(forFamilyName: familyName).isEmpty
            availableFamilies[familyName] = exists
            return exists
        }
    }

    private struct BuilderContext {
        var baseStyle: TextStyle
        var fontSize: CGFloat
        var fontDesign: UIFontDescriptor.SystemDesign
        var fontFamilyName: String?
        var lineHeightMultiple: CGFloat
        var textColor: UIColor
        var alignment: NSTextAlignment
        var indentLevel: Int = 0
        var listDepth: Int = 0
        let fontCache: FontCache
    }

    /// Builds an `NSAttributedString` from parsed `HTMLNode`s.
    static func build(
        from nodes: [HTMLNode],
        baseStyle: TextStyle = TextStyle(),
        fontSize: CGFloat,
        fontDesign: UIFontDescriptor.SystemDesign,
        fontFamilyName: String? = nil,
        lineHeightMultiple: CGFloat = 1.35,
        textColor: UIColor,
        alignment: NSTextAlignment
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let context = BuilderContext(
            baseStyle: baseStyle,
            fontSize: fontSize,
            fontDesign: fontDesign,
            fontFamilyName: fontFamilyName,
            lineHeightMultiple: max(1.0, min(lineHeightMultiple, 2.5)),
            textColor: textColor,
            alignment: alignment,
            fontCache: FontCache()
        )

        for node in nodes {
            result.append(buildNode(node, context: context))
        }

        while result.length > 0 && result.string.hasSuffix("\n") {
            result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1))
        }

        return result
    }

    // MARK: - Node Rendering

    private static func buildNode(_ node: HTMLNode, context: BuilderContext) -> NSAttributedString {
        switch node {
        case .paragraph(let children, let alignmentOverride):
            var pContext = context
            if let alignmentOverride {
                pContext.alignment = alignmentOverride.nsTextAlignment
            }
            let text = buildChildren(children, context: pContext)
            return applyBlockStyle(text, context: pContext, marginBottom: 14)

        case .heading(let level, let children):
            var headingContext = context
            headingContext.fontSize *= fontSizeMultiplier(forHeading: level)
            headingContext.baseStyle.isBold = true
            let text = buildChildren(children, context: headingContext)
            return applyBlockStyle(text, context: headingContext, marginBottom: 12, marginTop: 10)

        case .blockquote(let children):
            var quoteContext = context
            quoteContext.indentLevel += 1
            let text = buildChildren(children, context: quoteContext)
            return applyBlockStyle(text, context: quoteContext, marginBottom: 14)

        case .codeBlock(let code, _):
            var codeContext = context
            codeContext.baseStyle.isCode = true
            codeContext.fontDesign = .monospaced
            let text = NSAttributedString(string: code, attributes: attributes(for: codeContext.baseStyle, context: codeContext))
            return applyBlockStyle(text, context: codeContext, marginBottom: 12)

        case .preformatted(let textString):
            var preContext = context
            preContext.fontDesign = .monospaced
            let text = NSAttributedString(string: textString, attributes: attributes(for: preContext.baseStyle, context: preContext))
            return applyBlockStyle(text, context: preContext, marginBottom: 12)

        case .horizontalRule:
            let paraStyle = NSMutableParagraphStyle()
            paraStyle.alignment = .center
            paraStyle.paragraphSpacingBefore = 8
            paraStyle.paragraphSpacing = 14
            let attrs: [NSAttributedString.Key: Any] = [
                .paragraphStyle: paraStyle,
                .foregroundColor: context.textColor.withAlphaComponent(0.45),
                .font: context.fontCache.font(size: context.fontSize, design: context.fontDesign, isBold: false, isItalic: false)
            ]
            return NSAttributedString(string: "─────\n", attributes: attrs)

        case .list(let ordered, let items):
            let result = NSMutableAttributedString()
            var listContext = context
            listContext.listDepth += 1
            listContext.indentLevel += 1

            for (index, item) in items.enumerated() {
                let prefix = ordered ? "\(index + 1). " : "• "
                let prefixAttr = NSAttributedString(string: prefix, attributes: attributes(for: listContext.baseStyle, context: listContext))
                let itemContent = buildChildren(item, context: listContext)

                let line = NSMutableAttributedString()
                line.append(prefixAttr)
                line.append(itemContent)
                result.append(applyBlockStyle(line, context: listContext, marginBottom: 6))
            }
            return result

        case .listItem(let children):
            let text = buildChildren(children, context: context)
            return applyBlockStyle(text, context: context, marginBottom: 6)

        case .div(let children, let attributes):
            var divContext = context
            if let align = attributes["align"] {
                divContext.alignment = nsAlignment(from: align)
            }
            return buildChildren(children, context: divContext)

        case .details(let summary, let content):
            let result = NSMutableAttributedString()

            var summaryContext = context
            summaryContext.baseStyle.isBold = true
            result.append(applyBlockStyle(buildChildren(summary, context: summaryContext), context: summaryContext, marginBottom: 4))

            var contentContext = context
            contentContext.indentLevel += 1
            result.append(buildChildren(content, context: contentContext))
            return result

        // Inline elements
        case .text(let string):
            return NSAttributedString(string: string, attributes: attributes(for: context.baseStyle, context: context))

        case .formatted(let children, let nodeStyle):
            var childContext = context
            childContext.baseStyle = context.baseStyle.merging(nodeStyle)
            return buildChildren(children, context: childContext)

        case .link(let urlString, let children):
            var linkContext = context
            linkContext.baseStyle.isUnderlined = true
            let rendered = NSMutableAttributedString(attributedString: buildChildren(children, context: linkContext))
            let fullRange = NSRange(location: 0, length: rendered.length)
            if fullRange.length > 0 {
                rendered.addAttribute(.foregroundColor, value: UIColor.tintColor, range: fullRange)
                if let url = URL(string: urlString), url.scheme != nil {
                    rendered.addAttribute(.link, value: url, range: fullRange)
                }
            }
            return rendered

        case .span(let children, _):
            return buildChildren(children, context: context)

        case .lineBreak:
            return NSAttributedString(string: "\n", attributes: attributes(for: context.baseStyle, context: context))

        case .webContent:
            return NSAttributedString()
        }
    }

    private static func buildChildren(_ nodes: [HTMLNode], context: BuilderContext) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for node in nodes {
            result.append(buildNode(node, context: context))
        }
        return result
    }

    // MARK: - Styling Helpers

    private static func applyBlockStyle(
        _ text: NSAttributedString,
        context: BuilderContext,
        marginBottom: CGFloat = 0,
        marginTop: CGFloat = 0
    ) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)

        if !result.string.hasSuffix("\n") {
            result.append(NSAttributedString(string: "\n", attributes: attributes(for: context.baseStyle, context: context)))
        }

        let pStyle = NSMutableParagraphStyle()
        pStyle.alignment = context.alignment
        pStyle.lineBreakMode = .byWordWrapping
        pStyle.lineHeightMultiple = context.lineHeightMultiple
        pStyle.hyphenationFactor = context.alignment == .justified ? 0.85 : 0.0
        let spacingScale = max(0.85, context.lineHeightMultiple / 1.35)
        pStyle.paragraphSpacing = marginBottom * spacingScale
        pStyle.paragraphSpacingBefore = marginTop

        if context.indentLevel > 0 {
            let indent = CGFloat(context.indentLevel) * 20.0
            pStyle.firstLineHeadIndent = indent
            pStyle.headIndent = indent
        }

        result.addAttribute(.paragraphStyle, value: pStyle, range: NSRange(location: 0, length: result.length))
        return result
    }

    private static func attributes(for style: TextStyle, context: BuilderContext) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [:]

        let design = style.isCode ? .monospaced : context.fontDesign
        let familyName = style.isCode ? nil : context.fontFamilyName
        let effectiveSize = (style.isSuperscript || style.isSubscript) ? context.fontSize * 0.72 : context.fontSize
        attrs[.font] = context.fontCache.font(
            size: effectiveSize,
            design: design,
            familyName: familyName,
            isBold: style.isBold,
            isItalic: style.isItalic
        )

        if let colorInfo = style.color {
            attrs[.foregroundColor] = UIColor(
                red: colorInfo.red,
                green: colorInfo.green,
                blue: colorInfo.blue,
                alpha: 1.0
            )
        } else {
            attrs[.foregroundColor] = context.textColor
        }

        if style.isUnderlined {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if style.isStrikethrough {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if style.isSuperscript {
            attrs[.baselineOffset] = context.fontSize * 0.3
        } else if style.isSubscript {
            attrs[.baselineOffset] = -(context.fontSize * 0.2)
        }

        return attrs
    }

    private static func fontSizeMultiplier(forHeading level: Int) -> CGFloat {
        switch level {
        case 1: return 1.85
        case 2: return 1.55
        case 3: return 1.32
        case 4: return 1.16
        case 5: return 1.06
        case 6: return 0.96
        default: return 1.0
        }
    }

    private static func nsAlignment(from string: String) -> NSTextAlignment {
        switch string.lowercased() {
        case "center": return .center
        case "right": return .right
        case "left": return .left
        case "justify": return .justified
        default: return .left
        }
    }
}

internal extension AO3TextAlignment {
    var nsTextAlignment: NSTextAlignment {
        switch self {
        case .leading: return .left
        case .center: return .center
        case .trailing: return .right
        case .justified: return .justified
        }
    }
}
#endif
