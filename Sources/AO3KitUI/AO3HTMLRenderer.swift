#if canImport(UIKit)
import SwiftUI
import UIKit
import AO3Kit

/// Pure-UIKit HTML-to-`NSAttributedString` renderer for notes, summaries, bios, and short AO3 HTML fragments.
public struct AO3HTMLRenderer {
    /// Parses an AO3 HTML fragment and builds a styled `NSAttributedString`.
    public static func attributedString(
        from html: String,
        workSkinCSS: String? = nil,
        fontSize: CGFloat = 16,
        fontDesign: AO3FontDesign = .default,
        fontFamilyName: String? = nil,
        lineHeightMultiple: CGFloat = 1.35,
        textColor: UIColor = .label,
        alignment: AO3TextAlignment = .leading
    ) throws -> NSAttributedString {
        let workSkin = CSSParser.parse(workSkinCSS)
        let nodes = try HTMLParser.parse(html, workSkin: workSkin)
        return AttributedStringBuilder.build(
            from: nodes,
            fontSize: fontSize,
            fontDesign: fontDesign.uiFontDescriptorDesign,
            fontFamilyName: fontFamilyName,
            lineHeightMultiple: lineHeightMultiple,
            textColor: textColor,
            alignment: alignment.nsTextAlignment
        )
    }
}

/// Pure-UIKit self-sizing `UITextView` for displaying rendered AO3 HTML fragments (notes, summaries, bios).
public final class AO3HTMLTextView: UITextView {
    private var lastWidth: CGFloat = 0

    public override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    public func setHTML(
        _ html: String,
        workSkinCSS: String? = nil,
        fontSize: CGFloat = 16,
        fontDesign: AO3FontDesign = .default,
        fontFamilyName: String? = nil,
        lineHeightMultiple: CGFloat = 1.35,
        textColor: UIColor = .label,
        alignment: AO3TextAlignment = .leading
    ) {
        if let rendered = try? AO3HTMLRenderer.attributedString(
            from: html,
            workSkinCSS: workSkinCSS,
            fontSize: fontSize,
            fontDesign: fontDesign,
            fontFamilyName: fontFamilyName,
            lineHeightMultiple: lineHeightMultiple,
            textColor: textColor,
            alignment: alignment
        ) {
            attributedText = rendered
        } else {
            text = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            self.textColor = textColor
            self.font = UIFont.systemFont(ofSize: fontSize)
        }
        invalidateIntrinsicContentSize()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }

    public override var intrinsicContentSize: CGSize {
        let width = bounds.width > 0 ? bounds.width : (window?.windowScene?.screen.bounds.width ?? 390)
        let size = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: UIView.noIntrinsicMetric, height: ceil(size.height))
    }
}

/// Thin SwiftUI wrapper around `AO3HTMLTextView` for rendering AO3 HTML fragments in SwiftUI sheets/cards.
public struct AO3AttributedHTMLView: UIViewRepresentable {
    public let html: String
    public let workSkinCSS: String?
    public let fontSize: CGFloat
    public let fontDesign: AO3FontDesign
    public let fontFamilyName: String?
    public let lineHeightMultiple: CGFloat
    public let textColor: UIColor
    public let alignment: AO3TextAlignment

    public init(
        html: String,
        workSkinCSS: String? = nil,
        fontSize: CGFloat = 16,
        fontDesign: AO3FontDesign = .default,
        fontFamilyName: String? = nil,
        lineHeightMultiple: CGFloat = 1.35,
        textColor: UIColor = .label,
        alignment: AO3TextAlignment = .leading
    ) {
        self.html = html
        self.workSkinCSS = workSkinCSS
        self.fontSize = fontSize
        self.fontDesign = fontDesign
        self.fontFamilyName = fontFamilyName
        self.lineHeightMultiple = lineHeightMultiple
        self.textColor = textColor
        self.alignment = alignment
    }

    public func makeUIView(context: Context) -> AO3HTMLTextView {
        let textView = AO3HTMLTextView()
        textView.setHTML(
            html,
            workSkinCSS: workSkinCSS,
            fontSize: fontSize,
            fontDesign: fontDesign,
            fontFamilyName: fontFamilyName,
            lineHeightMultiple: lineHeightMultiple,
            textColor: textColor,
            alignment: alignment
        )
        return textView
    }

    public func updateUIView(_ uiView: AO3HTMLTextView, context: Context) {
        uiView.setHTML(
            html,
            workSkinCSS: workSkinCSS,
            fontSize: fontSize,
            fontDesign: fontDesign,
            fontFamilyName: fontFamilyName,
            lineHeightMultiple: lineHeightMultiple,
            textColor: textColor,
            alignment: alignment
        )
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: AO3HTMLTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitting.height))
    }
}
#endif
