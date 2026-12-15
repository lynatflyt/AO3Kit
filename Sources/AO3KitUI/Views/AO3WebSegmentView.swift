#if canImport(UIKit)
import UIKit
import WebKit

/// Weak proxy to prevent `WKUserContentController` from strongly retaining `AO3WebSegmentView`.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// Pure-UIKit self-sizing `WKWebView` container for non-native AO3 HTML blocks
/// (tables, images, ruby, figures, embeds, and rich `#workskin` layouts).
///
/// Key guarantees:
/// - Zero retain cycles (`WeakScriptMessageHandler` + cleanup in `deinit`).
/// - Defers HTML load until `bounds.width > 0` and re-measures automatically on width changes
///   (rotation, iPad Split View, Mac Catalyst resize).
/// - Measures `#ao3-content`'s `getBoundingClientRect().height` with `height: auto`
///   so the view both grows and shrinks accurately (no `scrollHeight` viewport lock).
/// - Injects ONLY the work's inline `#workskin` CSS (zero external global AO3 stylesheets).
/// - Adapts dynamically to Light/Dark mode trait changes via CSS custom properties.
public final class AO3WebSegmentView: UIView, WKNavigationDelegate, WKScriptMessageHandler {
    private static let heightHandlerName = "ao3Height"
    private static let ao3BaseURL = URL(string: "https://archiveofourown.org/")

    private let webView: WKWebView
    private var heightConstraint: NSLayoutConstraint!

    private let rawHTML: String
    private let workSkinCSS: String?
    private var fontSize: CGFloat
    private var fontDesign: AO3FontDesign
    private var fontFamilyName: String?
    private var lineHeightMultiple: CGFloat
    private var textColor: UIColor
    private var backgroundColorValue: UIColor
    private var textAlignment: AO3TextAlignment

    private var hasLoadedHTML = false
    private var lastMeasuredWidth: CGFloat = 0
    private var currentHeight: CGFloat = 44

    /// Invoked whenever the measured content height changes so enclosing scroll containers can re-layout.
    public var onHeightChanged: ((CGFloat) -> Void)?

    public init(
        html: String,
        workSkinCSS: String?,
        fontSize: CGFloat,
        fontDesign: AO3FontDesign,
        fontFamilyName: String? = nil,
        lineHeightMultiple: CGFloat = 1.35,
        textColor: UIColor,
        backgroundColor: UIColor,
        textAlignment: AO3TextAlignment
    ) {
        self.rawHTML = html
        self.workSkinCSS = workSkinCSS
        self.fontSize = fontSize
        self.fontDesign = fontDesign
        self.fontFamilyName = fontFamilyName
        self.lineHeightMultiple = lineHeightMultiple
        self.textColor = textColor
        self.backgroundColorValue = backgroundColor
        self.textAlignment = textAlignment

        let contentController = WKUserContentController()
        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.allowsInlineMediaPlayback = true
        config.dataDetectorTypes = []

        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: .zero)

        let weakProxy = WeakScriptMessageHandler(target: self)
        contentController.add(weakProxy, name: Self.heightHandlerName)

        setupViews()
        registerTraitObservation()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.heightHandlerName)
    }

    // MARK: - Setup

    private func setupViews() {
        backgroundColor = .clear
        clipsToBounds = false

        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(webView)
        heightConstraint = heightAnchor.constraint(equalToConstant: currentHeight)
        heightConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightConstraint
        ])
    }

    private func registerTraitObservation() {
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: AO3WebSegmentView, _) in
            self.applyDynamicThemeToWebView()
        }
    }

    // MARK: - Layout

    public override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width > 0 else { return }

        if !hasLoadedHTML {
            hasLoadedHTML = true
            lastMeasuredWidth = width
            loadContent()
        } else if abs(width - lastMeasuredWidth) > 1.0 {
            lastMeasuredWidth = width
            requestJSHeightMeasurement()
        }
    }

    // MARK: - Live Style Updates

    /// Updates typography and colors without reloading the entire HTML document when already loaded.
    public func updateAppearance(
        fontSize: CGFloat,
        fontDesign: AO3FontDesign,
        fontFamilyName: String? = nil,
        lineHeightMultiple: CGFloat = 1.35,
        textColor: UIColor,
        backgroundColor: UIColor,
        textAlignment: AO3TextAlignment
    ) {
        self.fontSize = fontSize
        self.fontDesign = fontDesign
        self.fontFamilyName = fontFamilyName
        self.lineHeightMultiple = lineHeightMultiple
        self.textColor = textColor
        self.backgroundColorValue = backgroundColor
        self.textAlignment = textAlignment

        guard hasLoadedHTML else { return }
        applyDynamicThemeToWebView()
    }

    private func applyDynamicThemeToWebView() {
        let fgHex = textColor.resolvedHexString(for: traitCollection)
        let bgHex = backgroundColorValue.resolvedHexString(for: traitCollection)
        let fontFamily = cssFontFamily(for: fontDesign, familyName: fontFamilyName)
        let align = cssTextAlign(for: textAlignment)
        let lineHeight = max(1.0, min(lineHeightMultiple, 2.5))

        let js = """
        (function() {
            var root = document.documentElement;
            root.style.setProperty('--ao3-fg', '\(fgHex)');
            root.style.setProperty('--ao3-bg', '\(bgHex)');
            root.style.setProperty('--ao3-font-size', '\(fontSize)px');
            root.style.setProperty('--ao3-font-family', '\(fontFamily)');
            root.style.setProperty('--ao3-line-height', '\(lineHeight)');
            root.style.setProperty('--ao3-align', '\(align)');
            if (window.__ao3MeasureHeight) { window.__ao3MeasureHeight(); }
        })();
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - HTML Construction & Loading

    private func loadContent() {
        let fgHex = textColor.resolvedHexString(for: traitCollection)
        let bgHex = backgroundColorValue.resolvedHexString(for: traitCollection)
        let fontFamily = cssFontFamily(for: fontDesign, familyName: fontFamilyName)
        let align = cssTextAlign(for: textAlignment)
        let lineHeight = max(1.0, min(lineHeightMultiple, 2.5))
        let workSkinBlock = workSkinCSS ?? ""

        let documentHTML = """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
        <style>
        :root {
            --ao3-fg: \(fgHex);
            --ao3-bg: \(bgHex);
            --ao3-font-size: \(fontSize)px;
            --ao3-font-family: \(fontFamily);
            --ao3-line-height: \(lineHeight);
            --ao3-align: \(align);
        }
        html, body {
            margin: 0;
            padding: 0;
            width: 100%;
            height: auto !important;
            min-height: 0 !important;
            background: transparent;
            color: var(--ao3-fg);
            font-family: var(--ao3-font-family);
            font-size: var(--ao3-font-size);
            line-height: var(--ao3-line-height);
            text-align: var(--ao3-align);
            -webkit-text-size-adjust: 100%;
            overflow-x: hidden;
            overflow-y: hidden;
        }
        #workskin {
            margin: 0;
            padding: 0;
            width: 100%;
            box-sizing: border-box;
        }
        #ao3-content {
            display: flow-root;
            width: 100%;
            box-sizing: border-box;
            overflow-x: auto;
            -webkit-overflow-scrolling: touch;
            word-wrap: break-word;
            overflow-wrap: break-word;
        }
        #ao3-content > :first-child { margin-top: 0; }
        #ao3-content > :last-child { margin-bottom: 0; }
        img {
            max-width: 100%;
            height: auto;
            display: block;
            margin: 8px auto;
        }
        table {
            border-collapse: collapse;
            max-width: 100%;
            margin: 8px 0;
        }
        th, td {
            border: 1px solid rgba(128, 128, 128, 0.35);
            padding: 6px 8px;
            text-align: left;
        }
        a {
            color: #007aff;
        }
        \(workSkinBlock)
        </style>
        </head>
        <body>
        <div id="workskin"><div id="ao3-content">\(rawHTML)</div></div>
        <script>
        (function() {
            var lastReported = 0;
            function measure() {
                var container = document.getElementById('ao3-content');
                if (!container) { return; }
                var rect = container.getBoundingClientRect();
                var h = Math.ceil(Math.max(rect.height, container.scrollHeight));
                if (h > 0 && Math.abs(h - lastReported) >= 1) {
                    lastReported = h;
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(Self.heightHandlerName)) {
                        window.webkit.messageHandlers.\(Self.heightHandlerName).postMessage(h);
                    }
                }
            }
            window.__ao3MeasureHeight = measure;

            if (typeof ResizeObserver !== 'undefined') {
                var ro = new ResizeObserver(function() { measure(); });
                var el = document.getElementById('ao3-content');
                if (el) { ro.observe(el); }
            }
            if (typeof MutationObserver !== 'undefined') {
                var mo = new MutationObserver(function() { measure(); });
                mo.observe(document.body, { childList: true, subtree: true, attributes: true });
            }
            document.querySelectorAll('img').forEach(function(img) {
                if (!img.complete) {
                    img.addEventListener('load', measure);
                    img.addEventListener('error', measure);
                }
            });
            window.addEventListener('load', function() {
                measure();
                setTimeout(measure, 120);
            });
            requestAnimationFrame(measure);
        })();
        </script>
        </body>
        </html>
        """

        webView.loadHTMLString(documentHTML, baseURL: Self.ao3BaseURL)
    }

    private func requestJSHeightMeasurement() {
        webView.evaluateJavaScript("if (window.__ao3MeasureHeight) { window.__ao3MeasureHeight(); }", completionHandler: nil)
    }

    // MARK: - WKScriptMessageHandler

    public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == Self.heightHandlerName else { return }
        let measured: CGFloat?
        if let number = message.body as? NSNumber {
            measured = CGFloat(number.doubleValue)
        } else if let doubleVal = message.body as? Double {
            measured = CGFloat(doubleVal)
        } else {
            measured = nil
        }

        guard let height = measured, height.isFinite, height > 0 else { return }
        applyMeasuredHeight(height)
    }

    private func applyMeasuredHeight(_ height: CGFloat) {
        let clamped = max(ceil(height) + 4, 24)
        guard abs(clamped - currentHeight) >= 1 else { return }
        currentHeight = clamped
        heightConstraint.constant = clamped
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        onHeightChanged?(clamped)
    }

    public override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: currentHeight)
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        requestJSHeightMeasurement()
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // MARK: - CSS Helpers

    private func cssFontFamily(for design: AO3FontDesign, familyName: String?) -> String {
        let fallback: String
        switch design {
        case .serif: fallback = "ui-serif, Georgia, \"New York\", serif"
        case .rounded: fallback = "ui-rounded, -apple-system, sans-serif"
        case .default: fallback = "-apple-system, BlinkMacSystemFont, sans-serif"
        }
        if let familyName, !familyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let escaped = familyName.replacingOccurrences(of: "\"", with: "")
            return "\"\(escaped)\", \(fallback)"
        }
        return fallback
    }

    private func cssTextAlign(for alignment: AO3TextAlignment) -> String {
        switch alignment {
        case .leading: return "left"
        case .center: return "center"
        case .trailing: return "right"
        case .justified: return "justify"
        }
    }
}

// MARK: - Trait-Aware UIColor Hex Helper

internal extension UIColor {
    /// Resolves dynamic colors (such as `UIColor.label` or `UIColor.systemBackground`) against `traitCollection`
    /// before converting to `#rrggbb` for WKWebView CSS injection.
    func resolvedHexString(for traitCollection: UITraitCollection) -> String {
        let resolved = self.resolvedColor(with: traitCollection)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return String(format: "#%02x%02x%02x", Int(r * 255), Int(g * 255), Int(b * 255))
        }
        var white: CGFloat = 0
        if resolved.getWhite(&white, alpha: &a) {
            let v = Int(white * 255)
            return String(format: "#%02x%02x%02x", v, v, v)
        }
        return "#000000"
    }
}
#endif
