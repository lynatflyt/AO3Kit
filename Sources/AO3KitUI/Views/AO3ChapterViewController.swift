#if canImport(UIKit)
import UIKit
import AO3Kit

/// Configuration describing what chapter and visual settings `AO3ChapterViewController` should render.
public struct AO3ChapterRenderConfiguration {
    public let chapterID: Int
    public let html: String
    public let workSkinCSS: String?
    public let fontSize: CGFloat
    public let fontDesign: AO3FontDesign
    /// Optional built-in system or custom font family name (e.g. `"Charter"`, `"Iowan Old Style"`, `"Georgia"`).
    /// When `nil`, falls back to `fontDesign`.
    public let fontFamilyName: String?
    /// Line-height multiplier applied to paragraphs (e.g. `1.35`).
    public let lineHeightMultiple: CGFloat
    public let textColor: UIColor
    public let backgroundColor: UIColor
    public let textAlignment: AO3TextAlignment
    public let layoutMode: AO3ReaderLayoutMode
    /// Preferred minimum horizontal margin (in points) on each side of the text column.
    public let horizontalMargin: CGFloat
    /// Optional maximum reading column width (in points) in continuous scroll mode.
    /// When the viewport is wider, content is centered with expanded outer margins.
    public let maxContentWidth: CGFloat?
    /// Optional exclusion width centered down the middle of the viewport (e.g. for a physical fold/hinge
    /// on dual-screen foldable hardware). Defaults to `0` for standard flat displays like iPad.
    public let centerGutterWidth: CGFloat
    /// Minimum viewport width (in points) required for `.automatic` layout mode to activate two-page spreads.
    public let automaticDualPaneMinWidth: CGFloat

    public init(
        chapterID: Int,
        html: String,
        workSkinCSS: String?,
        fontSize: CGFloat,
        fontDesign: AO3FontDesign,
        fontFamilyName: String? = nil,
        lineHeightMultiple: CGFloat = 1.35,
        textColor: UIColor,
        backgroundColor: UIColor,
        textAlignment: AO3TextAlignment,
        layoutMode: AO3ReaderLayoutMode = .singlePane,
        horizontalMargin: CGFloat = 20,
        maxContentWidth: CGFloat? = nil,
        centerGutterWidth: CGFloat = 0,
        automaticDualPaneMinWidth: CGFloat = 600
    ) {
        self.chapterID = chapterID
        self.html = html
        self.workSkinCSS = workSkinCSS
        self.fontSize = fontSize
        self.fontDesign = fontDesign
        self.fontFamilyName = fontFamilyName
        self.lineHeightMultiple = lineHeightMultiple
        self.textColor = textColor
        self.backgroundColor = backgroundColor
        self.textAlignment = textAlignment
        self.layoutMode = layoutMode
        self.horizontalMargin = horizontalMargin
        self.maxContentWidth = maxContentWidth
        self.centerGutterWidth = centerGutterWidth
        self.automaticDualPaneMinWidth = automaticDualPaneMinWidth
    }
}

/// Pure-UIKit `UITextView` subclass that adds a "Share as Quote" action to the native iOS edit menu.
public final class AO3ShareableTextView: UITextView, UITextViewDelegate {
    public var onShareQuote: ((String) -> Void)?

    public override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configureDefaults()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        isEditable = false
        isSelectable = true
        backgroundColor = .clear
        textContainer.lineFragmentPadding = 0
        adjustsFontForContentSizeCategory = false
        dataDetectorTypes = []
        delegate = self
    }

    public func textView(
        _ textView: UITextView,
        editMenuForTextIn range: NSRange,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard range.length > 0,
              let onShareQuote,
              let text = textView.text,
              let swiftRange = Range(range, in: text) else {
            return UIMenu(children: suggestedActions)
        }

        let selectedText = String(text[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selectedText.isEmpty else {
            return UIMenu(children: suggestedActions)
        }

        let shareAction = UIAction(
            title: "Share as Quote",
            image: UIImage(systemName: "quote.bubble")
        ) { _ in
            onShareQuote(selectedText)
        }

        return UIMenu(children: [shareAction] + suggestedActions)
    }

    public func textView(
        _ textView: UITextView,
        primaryActionFor textItem: UITextItem,
        defaultAction: UIAction
    ) -> UIAction? {
        defaultAction
    }
}

// MARK: - Prepared Render Output & Cache

private enum PreparedChapterLayout: @unchecked Sendable {
    /// Fast path: pure native text — rendered in a single scrolling TextKit 2 `AO3ShareableTextView`
    /// for viewport virtualization, 120fps scrolling, and full-chapter text selection.
    case pureNative(NSAttributedString)

    /// Mixed path: interleaved native `NSAttributedString` blocks and `AO3WebSegmentView` blocks.
    case mixed([PreparedSegment])
}

private enum PreparedSegment: @unchecked Sendable {
    case text(NSAttributedString)
    case web(html: String, type: WebContentType)
}

private struct ParsedChapterCacheKey: Hashable {
    let chapterID: Int
    let htmlHash: Int
    let cssHash: Int
}

private struct ParsedChapterCacheEntry: Sendable {
    let workSkin: WorkSkin
    let segments: [ContentSegment]
}

/// Thread-safe LRU-bounded cache of parsed HTML/CSS trees so typography or theme tweaks never re-run SwiftSoup.
private actor ChapterParseCache {
    static let shared = ChapterParseCache()
    private var entries: [ParsedChapterCacheKey: ParsedChapterCacheEntry] = [:]
    private var insertionOrder: [ParsedChapterCacheKey] = []
    private let maxEntries = 8

    func parsed(chapterID: Int, html: String, workSkinCSS: String?) -> ParsedChapterCacheEntry {
        let key = ParsedChapterCacheKey(
            chapterID: chapterID,
            htmlHash: html.hashValue,
            cssHash: workSkinCSS?.hashValue ?? 0
        )
        if let existing = entries[key] {
            return existing
        }

        let workSkin = CSSParser.parse(workSkinCSS)
        let nodes = (try? HTMLParser.parse(html, workSkin: workSkin)) ?? []
        let segments = ContentSegmenter.segment(nodes)
        let entry = ParsedChapterCacheEntry(workSkin: workSkin, segments: segments)

        entries[key] = entry
        insertionOrder.append(key)
        if insertionOrder.count > maxEntries {
            let evicted = insertionOrder.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        return entry
    }
}

// MARK: - AO3ChapterViewController

/// High-performance pure-UIKit chapter reader view controller.
///
/// Architecture:
/// - **Zero main-thread HTML/CSS parsing**: SwiftSoup + CSS parsing and `NSAttributedString`
///   construction run asynchronously off the main thread and are cached per chapter.
/// - **Fast path (~95% of chapters)**: Uses a single scrolling `AO3ShareableTextView` (`isScrollEnabled = true`)
///   so TextKit 2 virtualizes viewport layout even on 100k-word chapters and selection works seamlessly
///   across the entire chapter. Header and footer views scroll inside the text view's `textContainerInset` regions.
/// - **Mixed path (tables/images/embeds/work skins)**: Uses a `UIScrollView` + vertical `UIStackView`
///   combining `AO3ShareableTextView` and leak-free, properly self-sizing `AO3WebSegmentView`s.
/// - **Proper UIViewController containment** for optional header/footer child view controllers.
/// - **Conflict-free tap gesture** (`onTapContent`) that ignores text selection, links, controls, header/footer, and web views.
public final class AO3ChapterViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private static let horizontalMargin: CGFloat = 20
    private static let topContentPadding: CGFloat = 16
    private static let bottomContentPadding: CGFloat = 32

    // MARK: - Callbacks

    public var onScrollOffsetChanged: ((Int) -> Void)?
    public var onShareQuote: ((String) -> Void)?
    public var onTapContent: (() -> Void)?
    public var onMetricsChanged: ((AO3ReaderMetrics) -> Void)?
    public var onUserDidScroll: (() -> Void)?

    // MARK: - State

    private var currentConfig: AO3ChapterRenderConfiguration?
    private var lastPreparedLayout: PreparedChapterLayout?
    private var lastReportedMetrics: AO3ReaderMetrics?
    private var initialScrollPosition: Int?
    private var hasRestoredInitialScroll = false
    private var renderTask: Task<Void, Never>?

    private var headerChildVC: UIViewController?
    private var footerChildVC: UIViewController?

    private enum Mode {
        case none
        case pureNative
        case mixed
        case dualPane
    }
    private var activeMode: Mode = .none

    // Dual-pane book view (50/50 two-page spread with center spine/hinge)
    private lazy var dualPaneView: AO3DualPaneReaderView = {
        let view = AO3DualPaneReaderView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    // Fast-path views (single scrolling TextKit 2 text view)
    private lazy var nativeTextView: AO3ShareableTextView = {
        let tv = AO3ShareableTextView()
        tv.isScrollEnabled = true
        tv.alwaysBounceVertical = true
        tv.showsVerticalScrollIndicator = true
        tv.showsHorizontalScrollIndicator = false
        tv.contentInsetAdjustmentBehavior = .automatic
        tv.translatesAutoresizingMaskIntoConstraints = false
        return tv
    }()
    private var contentSizeObservation: NSKeyValueObservation?
    private var lastPureNativeWidth: CGFloat = 0

    // Mixed-path views (scroll view + stack view)
    private lazy var mixedScrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.alwaysBounceVertical = true
        sv.showsVerticalScrollIndicator = true
        sv.showsHorizontalScrollIndicator = false
        sv.contentInsetAdjustmentBehavior = .automatic
        sv.translatesAutoresizingMaskIntoConstraints = false
        return sv
    }()

    private lazy var mixedStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .fill
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private var activeWebSegmentViews: [AO3WebSegmentView] = []
    private var activeTextViews: [AO3ShareableTextView] = []

    private lazy var contentTapRecognizer: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleContentTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        return tap
    }()

    private var activeScrollView: UIScrollView? {
        switch activeMode {
        case .pureNative: return nativeTextView
        case .mixed: return mixedScrollView
        case .dualPane, .none: return nil
        }
    }

    // MARK: - Lifecycle

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: AO3ChapterViewController, _) in
            self.handleAppearanceTraitChange()
        }
    }

    deinit {
        renderTask?.cancel()
        contentSizeObservation?.invalidate()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        if let config = currentConfig,
           config.layoutMode == .automatic,
           let prepared = lastPreparedLayout,
           view.bounds.width > 0 {
            let wantsDualPane = shouldUseDualPane(for: config)
            let isDualPane = (activeMode == .dualPane)
            if wantsDualPane != isDualPane {
                let preservedRatio = currentReadingProgressRatio()
                applyPreparedLayout(prepared, config: config, resetDualPaneToStart: false)
                restoreReadingProgressRatio(preservedRatio)
                return
            }
        }

        if activeMode == .pureNative {
            layoutPureNativeHeaderAndFooter()
            emitContinuousScrollMetrics()
        } else if activeMode == .mixed {
            updateMixedLayoutMargins()
            emitContinuousScrollMetrics()
        }
    }

    private func effectiveHorizontalMargin(for viewportWidth: CGFloat) -> CGFloat {
        let baseMargin = max(12, currentConfig?.horizontalMargin ?? Self.horizontalMargin)
        guard viewportWidth > 0 else { return baseMargin }
        if let maxWidth = currentConfig?.maxContentWidth, maxWidth > 0 {
            let centered = floor((viewportWidth - maxWidth) / 2.0)
            return max(baseMargin, centered)
        }
        return baseMargin
    }

    private func updateMixedLayoutMargins() {
        let margin = effectiveHorizontalMargin(for: view.bounds.width)
        let desired = UIEdgeInsets(top: 0, left: margin, bottom: 0, right: margin)
        if mixedStackView.layoutMargins != desired {
            mixedStackView.layoutMargins = desired
        }
    }

    // MARK: - Public API

    /// Attaches optional child view controllers (such as `UIHostingController`) for scrolling header and footer.
    public func setAccessoryViewControllers(header: UIViewController?, footer: UIViewController?) {
        replaceChild(&headerChildVC, with: header)
        replaceChild(&footerChildVC, with: footer)
        reattachAccessoriesForCurrentMode()
    }

    /// Updates chapter content and visual styling. Only re-renders asynchronously when inputs actually changed.
    public func configure(with config: AO3ChapterRenderConfiguration, initialScrollPosition: Int?) {
        let previous = currentConfig
        let chapterChanged = previous?.chapterID != config.chapterID || previous?.html != config.html
        let cssChanged = previous?.workSkinCSS != config.workSkinCSS
        let typographyChanged = previous?.fontSize != config.fontSize
            || previous?.fontDesign != config.fontDesign
            || previous?.fontFamilyName != config.fontFamilyName
            || previous?.lineHeightMultiple != config.lineHeightMultiple
            || previous?.textAlignment != config.textAlignment
            || !colorsMatch(previous?.textColor, config.textColor)
        let backgroundChanged = !colorsMatch(previous?.backgroundColor, config.backgroundColor)
        let layoutChanged = previous?.layoutMode != config.layoutMode
            || previous?.horizontalMargin != config.horizontalMargin
            || previous?.maxContentWidth != config.maxContentWidth
            || previous?.centerGutterWidth != config.centerGutterWidth
            || previous?.automaticDualPaneMinWidth != config.automaticDualPaneMinWidth

        self.currentConfig = config

        if chapterChanged {
            self.initialScrollPosition = initialScrollPosition
            self.hasRestoredInitialScroll = false
            self.lastPreparedLayout = nil
        }

        if backgroundChanged || previous == nil {
            applyBackgroundColor(config.backgroundColor)
        }

        nativeTextView.onShareQuote = onShareQuote
        for tv in activeTextViews {
            tv.onShareQuote = onShareQuote
        }
        if activeMode == .dualPane {
            dualPaneView.onShareQuote = onShareQuote
            dualPaneView.onTapContent = onTapContent
            dualPaneView.onProgressChanged = onScrollOffsetChanged
            dualPaneView.onMetricsChanged = { [weak self] metrics in
                self?.reportMetricsIfNeeded(metrics)
            }
            dualPaneView.onUserDidScroll = onUserDidScroll
        }

        if !chapterChanged && !cssChanged && !typographyChanged {
            if layoutChanged, let prepared = lastPreparedLayout {
                let wantsDualPane = shouldUseDualPane(for: config)
                let switchingBetweenModes = (wantsDualPane != (activeMode == .dualPane))
                let preservedRatio = switchingBetweenModes ? currentReadingProgressRatio() : nil

                applyPreparedLayout(prepared, config: config, resetDualPaneToStart: false)

                if let preservedRatio {
                    restoreReadingProgressRatio(preservedRatio)
                }
            }
            return
        }

        if !chapterChanged && !cssChanged && activeMode == .mixed {
            for webView in activeWebSegmentViews {
                webView.updateAppearance(
                    fontSize: config.fontSize,
                    fontDesign: config.fontDesign,
                    fontFamilyName: config.fontFamilyName,
                    lineHeightMultiple: config.lineHeightMultiple,
                    textColor: config.textColor,
                    backgroundColor: config.backgroundColor,
                    textAlignment: config.textAlignment
                )
            }
        }

        scheduleAsyncRender(for: config)
    }

    // MARK: - Async Parsing & AttributedString Building

    private func scheduleAsyncRender(for config: AO3ChapterRenderConfiguration) {
        renderTask?.cancel()

        let resolvedTextColor = config.textColor
        let fontSize = config.fontSize
        let fontDesign = config.fontDesign
        let fontFamilyName = config.fontFamilyName
        let lineHeightMultiple = config.lineHeightMultiple
        let alignment = config.textAlignment

        renderTask = Task(priority: .userInitiated) { [weak self] in
            let parsed = await ChapterParseCache.shared.parsed(
                chapterID: config.chapterID,
                html: config.html,
                workSkinCSS: config.workSkinCSS
            )
            if Task.isCancelled { return }

            let prepared: PreparedChapterLayout = await Task.detached(priority: .userInitiated) {
                let uiDesign = fontDesign.uiFontDescriptorDesign
                let nsAlign = alignment.nsTextAlignment

                let hasWebSegments = parsed.segments.contains { $0.isWebContent }
                if !hasWebSegments {
                    let allNodes = parsed.segments.flatMap { segment -> [HTMLNode] in
                        if case .nativeText(let nodes, _) = segment { return nodes }
                        return []
                    }
                    let attr = AttributedStringBuilder.build(
                        from: allNodes,
                        fontSize: fontSize,
                        fontDesign: uiDesign,
                        fontFamilyName: fontFamilyName,
                        lineHeightMultiple: lineHeightMultiple,
                        textColor: resolvedTextColor,
                        alignment: nsAlign
                    )
                    return .pureNative(attr)
                } else {
                    var result: [PreparedSegment] = []
                    result.reserveCapacity(parsed.segments.count)
                    for segment in parsed.segments {
                        switch segment {
                        case .nativeText(let nodes, _):
                            let attr = AttributedStringBuilder.build(
                                from: nodes,
                                fontSize: fontSize,
                                fontDesign: uiDesign,
                                fontFamilyName: fontFamilyName,
                                lineHeightMultiple: lineHeightMultiple,
                                textColor: resolvedTextColor,
                                alignment: nsAlign
                            )
                            if attr.length > 0 {
                                result.append(.text(attr))
                            }
                        case .webContent(let html, let type, _):
                            result.append(.web(html: html, type: type))
                        }
                    }
                    return .mixed(result)
                }
            }.value

            if Task.isCancelled { return }
            await MainActor.run {
                self?.lastPreparedLayout = prepared
                self?.applyPreparedLayout(prepared, config: config, resetDualPaneToStart: false)
            }
        }
    }

    private func shouldUseDualPane(for config: AO3ChapterRenderConfiguration) -> Bool {
        switch config.layoutMode {
        case .singlePane:
            return false
        case .dualPane:
            return true
        case .automatic:
            let width = view.bounds.width
            if width > 0 {
                return width >= config.automaticDualPaneMinWidth
            }
            return traitCollection.horizontalSizeClass == .regular
        }
    }

    private func applyPreparedLayout(
        _ layout: PreparedChapterLayout,
        config: AO3ChapterRenderConfiguration,
        resetDualPaneToStart: Bool
    ) {
        applyBackgroundColor(config.backgroundColor)

        if shouldUseDualPane(for: config) {
            activateDualPaneMode(from: layout, config: config, resetToStart: resetDualPaneToStart)
        } else {
            switch layout {
            case .pureNative(let attributedText):
                activatePureNativeMode(attributedText: attributedText, config: config)
            case .mixed(let segments):
                activateMixedMode(segments: segments, config: config)
            }
        }

        restoreInitialScrollIfNeeded()
    }

    // MARK: - Dual-Pane Book Mode (Two-Page Spread Split Down the Center)

    private func activateDualPaneMode(
        from layout: PreparedChapterLayout,
        config: AO3ChapterRenderConfiguration,
        resetToStart: Bool
    ) {
        if activeMode == .pureNative {
            tearDownPureNativeMode()
        } else if activeMode == .mixed {
            tearDownMixedMode()
        }

        if activeMode != .dualPane {
            activeMode = .dualPane
            view.addSubview(dualPaneView)
            NSLayoutConstraint.activate([
                dualPaneView.topAnchor.constraint(equalTo: view.topAnchor),
                dualPaneView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                dualPaneView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                dualPaneView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
        }

        dualPaneView.onShareQuote = onShareQuote
        dualPaneView.onTapContent = onTapContent
        dualPaneView.onProgressChanged = onScrollOffsetChanged
        dualPaneView.onMetricsChanged = { [weak self] metrics in
            self?.reportMetricsIfNeeded(metrics)
        }
        dualPaneView.onUserDidScroll = onUserDidScroll

        let dualSegments: [AO3DualPaneSegment]
        switch layout {
        case .pureNative(let attr):
            dualSegments = [.text(attr)]
        case .mixed(let segments):
            dualSegments = segments.map { segment in
                switch segment {
                case .text(let attr): return .text(attr)
                case .web(let html, _): return .web(html: html)
                }
            }
        }

        dualPaneView.configure(
            segments: dualSegments,
            config: config,
            headerView: headerChildVC?.view,
            footerView: footerChildVC?.view,
            resetToStart: resetToStart
        )
    }

    private func tearDownDualPaneMode() {
        headerChildVC?.view.removeFromSuperview()
        footerChildVC?.view.removeFromSuperview()
        dualPaneView.removeFromSuperview()
    }

    private func currentReadingProgressRatio() -> CGFloat {
        switch activeMode {
        case .dualPane:
            return dualPaneView.currentProgressRatio
        case .pureNative, .mixed:
            guard let sv = activeScrollView else { return 0 }
            let maxOffset = max(0, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
            guard maxOffset > 1 else { return 0 }
            return max(0, min(1, sv.contentOffset.y / maxOffset))
        case .none:
            return 0
        }
    }

    private func restoreReadingProgressRatio(_ ratio: CGFloat) {
        let clamped = max(0, min(1, ratio))
        switch activeMode {
        case .dualPane:
            dualPaneView.restoreProgress(ratio: clamped)
        case .pureNative, .mixed:
            guard let sv = activeScrollView else { return }
            DispatchQueue.main.async {
                let maxOffset = max(0, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
                sv.setContentOffset(CGPoint(x: 0, y: clamped * maxOffset), animated: false)
            }
        case .none:
            break
        }
    }

    // MARK: - Pure Native Fast Path (Single Scrolling TextKit 2 UITextView)

    private func activatePureNativeMode(attributedText: NSAttributedString, config: AO3ChapterRenderConfiguration) {
        if activeMode == .mixed {
            tearDownMixedMode()
        } else if activeMode == .dualPane {
            tearDownDualPaneMode()
        }

        if activeMode != .pureNative {
            activeMode = .pureNative
            view.addSubview(nativeTextView)
            NSLayoutConstraint.activate([
                nativeTextView.topAnchor.constraint(equalTo: view.topAnchor),
                nativeTextView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                nativeTextView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                nativeTextView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
            nativeTextView.addGestureRecognizer(contentTapRecognizer)
            nativeTextView.delegate = self

            contentSizeObservation = nativeTextView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.positionPureNativeFooter()
                }
            }
        }

        nativeTextView.onShareQuote = onShareQuote
        nativeTextView.backgroundColor = config.backgroundColor
        nativeTextView.attributedText = attributedText

        reattachAccessoriesForCurrentMode()
        view.setNeedsLayout()
        view.layoutIfNeeded()
        layoutPureNativeHeaderAndFooter()
        emitContinuousScrollMetrics()
    }

    private func tearDownPureNativeMode() {
        contentSizeObservation?.invalidate()
        contentSizeObservation = nil
        headerChildVC?.view.removeFromSuperview()
        footerChildVC?.view.removeFromSuperview()
        nativeTextView.removeGestureRecognizer(contentTapRecognizer)
        nativeTextView.removeFromSuperview()
    }

    private func layoutPureNativeHeaderAndFooter() {
        let width = nativeTextView.bounds.width
        guard width > 0 else { return }

        let margin = effectiveHorizontalMargin(for: width)
        let columnWidth = max(120, width - (margin * 2))

        var headerHeight: CGFloat = 0
        if let headerView = headerChildVC?.view {
            headerView.translatesAutoresizingMaskIntoConstraints = true
            let fitting = headerView.sizeThatFits(CGSize(width: columnWidth, height: .greatestFiniteMagnitude))
            let targetSize = headerView.systemLayoutSizeFitting(
                CGSize(width: columnWidth, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            )
            headerHeight = max(fitting.height, targetSize.height)
            headerView.frame = CGRect(x: margin, y: 0, width: columnWidth, height: headerHeight)
        }

        var footerHeight: CGFloat = 0
        if let footerView = footerChildVC?.view {
            footerView.translatesAutoresizingMaskIntoConstraints = true
            let targetSize = footerView.systemLayoutSizeFitting(
                CGSize(width: columnWidth, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            )
            footerHeight = targetSize.height
        }

        let desiredInset = UIEdgeInsets(
            top: headerHeight + Self.topContentPadding,
            left: margin,
            bottom: footerHeight + Self.bottomContentPadding,
            right: margin
        )

        if nativeTextView.textContainerInset != desiredInset || abs(width - lastPureNativeWidth) > 0.5 {
            lastPureNativeWidth = width
            nativeTextView.textContainerInset = desiredInset
        }

        positionPureNativeFooter(knownFooterHeight: footerHeight)
    }

    private func positionPureNativeFooter(knownFooterHeight: CGFloat? = nil) {
        guard activeMode == .pureNative,
              let footerView = footerChildVC?.view else { return }

        let width = nativeTextView.bounds.width
        guard width > 0 else { return }

        let margin = effectiveHorizontalMargin(for: width)
        let columnWidth = max(120, width - (margin * 2))

        let footerHeight: CGFloat
        if let knownFooterHeight {
            footerHeight = knownFooterHeight
        } else {
            footerHeight = footerView.systemLayoutSizeFitting(
                CGSize(width: columnWidth, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
        }

        let footerY = max(nativeTextView.contentSize.height - footerHeight, nativeTextView.textContainerInset.top)
        let desiredFrame = CGRect(x: margin, y: footerY, width: columnWidth, height: footerHeight)
        if !footerView.frame.equalTo(desiredFrame) {
            footerView.frame = desiredFrame
        }
    }

    // MARK: - Mixed Path (UIScrollView + UIStackView + AO3WebSegmentView)

    private func activateMixedMode(segments: [PreparedSegment], config: AO3ChapterRenderConfiguration) {
        if activeMode == .pureNative {
            tearDownPureNativeMode()
        } else if activeMode == .dualPane {
            tearDownDualPaneMode()
        }

        if activeMode != .mixed {
            activeMode = .mixed
            view.addSubview(mixedScrollView)
            mixedScrollView.addSubview(mixedStackView)
            mixedScrollView.delegate = self
            mixedScrollView.addGestureRecognizer(contentTapRecognizer)
            mixedStackView.isLayoutMarginsRelativeArrangement = true

            NSLayoutConstraint.activate([
                mixedScrollView.topAnchor.constraint(equalTo: view.topAnchor),
                mixedScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                mixedScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                mixedScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

                mixedStackView.topAnchor.constraint(equalTo: mixedScrollView.contentLayoutGuide.topAnchor),
                mixedStackView.leadingAnchor.constraint(equalTo: mixedScrollView.contentLayoutGuide.leadingAnchor),
                mixedStackView.trailingAnchor.constraint(equalTo: mixedScrollView.contentLayoutGuide.trailingAnchor),
                mixedStackView.bottomAnchor.constraint(equalTo: mixedScrollView.contentLayoutGuide.bottomAnchor),
                mixedStackView.widthAnchor.constraint(equalTo: mixedScrollView.frameLayoutGuide.widthAnchor)
            ])
        }

        updateMixedLayoutMargins()

        for subview in mixedStackView.arrangedSubviews {
            mixedStackView.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        activeWebSegmentViews.removeAll(keepingCapacity: true)
        activeTextViews.removeAll(keepingCapacity: true)

        mixedScrollView.backgroundColor = config.backgroundColor

        if let headerView = headerChildVC?.view {
            headerView.translatesAutoresizingMaskIntoConstraints = false
            mixedStackView.addArrangedSubview(headerView)
        }

        for segment in segments {
            switch segment {
            case .text(let attributedText):
                let tv = AO3ShareableTextView()
                tv.isScrollEnabled = false
                tv.textContainerInset = .zero
                tv.attributedText = attributedText
                tv.onShareQuote = onShareQuote
                tv.translatesAutoresizingMaskIntoConstraints = false
                mixedStackView.addArrangedSubview(tv)
                activeTextViews.append(tv)

            case .web(let html, _):
                let webSegment = AO3WebSegmentView(
                    html: html,
                    workSkinCSS: config.workSkinCSS,
                    fontSize: config.fontSize,
                    fontDesign: config.fontDesign,
                    fontFamilyName: config.fontFamilyName,
                    lineHeightMultiple: config.lineHeightMultiple,
                    textColor: config.textColor,
                    backgroundColor: config.backgroundColor,
                    textAlignment: config.textAlignment
                )
                webSegment.translatesAutoresizingMaskIntoConstraints = false
                webSegment.onHeightChanged = { [weak self] _ in
                    self?.mixedStackView.setNeedsLayout()
                    self?.mixedStackView.layoutIfNeeded()
                }

                mixedStackView.addArrangedSubview(webSegment)
                activeWebSegmentViews.append(webSegment)
            }
        }

        if let footerView = footerChildVC?.view {
            footerView.translatesAutoresizingMaskIntoConstraints = false
            mixedStackView.addArrangedSubview(footerView)
        }

        emitContinuousScrollMetrics()
    }

    private func tearDownMixedMode() {
        for subview in mixedStackView.arrangedSubviews {
            mixedStackView.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        activeWebSegmentViews.removeAll()
        activeTextViews.removeAll()
        mixedScrollView.removeGestureRecognizer(contentTapRecognizer)
        mixedScrollView.removeFromSuperview()
    }

    // MARK: - Child View Controller Management

    private func replaceChild(_ slot: inout UIViewController?, with newChild: UIViewController?) {
        if slot === newChild { return }
        if let existing = slot {
            existing.willMove(toParent: nil)
            existing.view.removeFromSuperview()
            existing.removeFromParent()
        }
        slot = newChild
        if let newChild {
            addChild(newChild)
            newChild.view.backgroundColor = .clear
            newChild.didMove(toParent: self)
        }
    }

    private func reattachAccessoriesForCurrentMode() {
        switch activeMode {
        case .pureNative:
            if let headerView = headerChildVC?.view, headerView.superview !== nativeTextView {
                headerView.removeFromSuperview()
                nativeTextView.addSubview(headerView)
            }
            if let footerView = footerChildVC?.view, footerView.superview !== nativeTextView {
                footerView.removeFromSuperview()
                nativeTextView.addSubview(footerView)
            }
            layoutPureNativeHeaderAndFooter()

        case .mixed:
            if let headerView = headerChildVC?.view, headerView.superview !== mixedStackView {
                headerView.removeFromSuperview()
                headerView.translatesAutoresizingMaskIntoConstraints = false
                mixedStackView.insertArrangedSubview(headerView, at: 0)
            }
            if let footerView = footerChildVC?.view, footerView.superview !== mixedStackView {
                footerView.removeFromSuperview()
                footerView.translatesAutoresizingMaskIntoConstraints = false
                mixedStackView.addArrangedSubview(footerView)
            }

        case .dualPane:
            dualPaneView.updateAccessories(
                headerView: headerChildVC?.view,
                footerView: footerChildVC?.view
            )

        case .none:
            break
        }
    }

    // MARK: - Scroll Restoration & Reporting

    private func restoreInitialScrollIfNeeded() {
        guard !hasRestoredInitialScroll else { return }
        hasRestoredInitialScroll = true

        guard let target = initialScrollPosition, target > 0 else {
            return
        }

        if activeMode == .dualPane {
            dualPaneView.restoreCharacterOffset(target)
            return
        }

        guard let scrollView = activeScrollView else { return }
        DispatchQueue.main.async {
            let maxOffset = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
            let clampedY = min(CGFloat(target), maxOffset)
            scrollView.setContentOffset(CGPoint(x: 0, y: clampedY), animated: false)
        }
    }

    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        onUserDidScroll?()
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        emitContinuousScrollMetrics()
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        reportScrollOffset(scrollView)
        emitContinuousScrollMetrics()
    }

    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            reportScrollOffset(scrollView)
            emitContinuousScrollMetrics()
        }
    }

    private func reportScrollOffset(_ scrollView: UIScrollView) {
        let offsetY = max(0, Int(scrollView.contentOffset.y.rounded()))
        onScrollOffsetChanged?(offsetY)
    }

    private func emitContinuousScrollMetrics() {
        guard activeMode == .pureNative || activeMode == .mixed else { return }
        let ratio = Double(currentReadingProgressRatio())
        let margin = effectiveHorizontalMargin(for: view.bounds.width)
        let metrics = AO3ReaderMetrics(
            isPaged: false,
            progress: ratio,
            currentPage: nil,
            totalPages: nil,
            effectiveHorizontalMargin: margin
        )
        reportMetricsIfNeeded(metrics)
    }

    private func reportMetricsIfNeeded(_ metrics: AO3ReaderMetrics) {
        if let last = lastReportedMetrics,
           last.isPaged == metrics.isPaged,
           last.currentPage == metrics.currentPage,
           last.totalPages == metrics.totalPages,
           abs(last.effectiveHorizontalMargin - metrics.effectiveHorizontalMargin) < 0.5,
           Int((last.progress * 100).rounded()) == Int((metrics.progress * 100).rounded()) {
            return
        }
        lastReportedMetrics = metrics
        onMetricsChanged?(metrics)
    }

    // MARK: - Tap-to-Toggle Toolbar (Conflict-Free)

    @objc private func handleContentTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }

        if activeMode == .pureNative && nativeTextView.selectedRange.length > 0 {
            return
        }
        if activeTextViews.contains(where: { $0.selectedRange.length > 0 }) {
            return
        }

        onTapContent?()
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let touchedView = touch.view else { return true }

        if touchedView is UIControl { return false }
        if let headerView = headerChildVC?.view, touchedView.isDescendant(of: headerView) { return false }
        if let footerView = footerChildVC?.view, touchedView.isDescendant(of: footerView) { return false }
        if activeWebSegmentViews.contains(where: { touchedView.isDescendant(of: $0) }) { return false }

        if let textView = touchedView as? UITextView {
            let point = touch.location(in: textView)
            if isTapOnLink(at: point, in: textView) {
                return false
            }
        }

        return true
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        !(otherGestureRecognizer is UILongPressGestureRecognizer)
    }

    private func isTapOnLink(at point: CGPoint, in textView: UITextView) -> Bool {
        guard let position = textView.closestPosition(to: point),
              let range = textView.tokenizer.rangeEnclosingPosition(position, with: .character, inDirection: .layout(.left)) else {
            return false
        }
        let offset = textView.offset(from: textView.beginningOfDocument, to: range.start)
        guard offset >= 0, offset < textView.attributedText.length else { return false }
        return textView.attributedText.attribute(.link, at: offset, effectiveRange: nil) != nil
    }

    // MARK: - Appearance Helpers

    private func applyBackgroundColor(_ color: UIColor) {
        view.backgroundColor = color
        nativeTextView.backgroundColor = color
        mixedScrollView.backgroundColor = color
        if activeMode == .dualPane {
            dualPaneView.applyTheme(
                backgroundColor: color,
                textColor: currentConfig?.textColor ?? .label,
                config: currentConfig
            )
        }
    }

    private func handleAppearanceTraitChange() {
        guard let config = currentConfig else { return }
        applyBackgroundColor(config.backgroundColor)
        for webView in activeWebSegmentViews {
            webView.updateAppearance(
                fontSize: config.fontSize,
                fontDesign: config.fontDesign,
                fontFamilyName: config.fontFamilyName,
                lineHeightMultiple: config.lineHeightMultiple,
                textColor: config.textColor,
                backgroundColor: config.backgroundColor,
                textAlignment: config.textAlignment
            )
        }
        if activeMode == .dualPane {
            dualPaneView.applyTheme(
                backgroundColor: config.backgroundColor,
                textColor: config.textColor,
                config: config
            )
        }
    }

    private func colorsMatch(_ lhs: UIColor?, _ rhs: UIColor?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs.resolvedHexString(for: traitCollection) == rhs.resolvedHexString(for: traitCollection)
    }
}

// MARK: - UITextViewDelegate Forwarding

extension AO3ChapterViewController: UITextViewDelegate {
    public func textView(
        _ textView: UITextView,
        editMenuForTextIn range: NSRange,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard let shareable = textView as? AO3ShareableTextView else {
            return UIMenu(children: suggestedActions)
        }
        return shareable.textView(textView, editMenuForTextIn: range, suggestedActions: suggestedActions)
    }
}
#endif
