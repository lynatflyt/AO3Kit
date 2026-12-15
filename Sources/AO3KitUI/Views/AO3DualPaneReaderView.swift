#if canImport(UIKit)
import UIKit

/// Normalized content segment passed into `AO3DualPaneReaderView` for book-style pagination.
internal enum AO3DualPaneSegment {
    case text(NSAttributedString)
    case web(html: String)
}

/// Pure-UIKit two-page ("open book") reader view split evenly down the vertical center.
///
/// Designed for iPad, wide landscape viewports, and foldable dual-pane devices (e.g. iPhone Duo):
/// - Splits `bounds` 50/50 across `bounds.width / 2`, optionally reserving a `centerGutterWidth`
///   for a physical hinge/crease.
/// - Paginates `NSAttributedString` chapters with TextKit 1 (`NSLayoutManager`) into exact
///   non-clipping left/right pages paired into horizontally-paging spreads.
/// - Embeds the optional header on Page 1 (flowing text beneath it when compact, or giving it
///   Page 1 when tall) and places the optional footer on the next page slot after the last text page.
/// - Preserves full native text selection + "Share as Quote" (`AO3ShareableTextView`),
///   handles `.web` fallback segments cleanly, and keeps reading position stable across rotation,
///   Split View resizing, and font size changes.
@MainActor
internal final class AO3DualPaneReaderView: UIView,
    UICollectionViewDataSource,
    UICollectionViewDelegateFlowLayout,
    UIGestureRecognizerDelegate
{
    // MARK: - Internal Models

    fileprivate struct PageMetrics: Equatable {
        let viewportSize: CGSize
        let safeAreaInsets: UIEdgeInsets
        let hingeWidth: CGFloat
        let halfWidth: CGFloat
        let outerMargin: CGFloat
        let innerMargin: CGFloat
        let topMargin: CGFloat
        let bottomMargin: CGFloat
        let pageTextWidth: CGFloat
        let pageTextHeight: CGFloat

        var leftPageFrame: CGRect {
            CGRect(x: outerMargin, y: topMargin, width: pageTextWidth, height: pageTextHeight)
        }

        var rightPageFrame: CGRect {
            CGRect(
                x: halfWidth + hingeWidth + innerMargin,
                y: topMargin,
                width: pageTextWidth,
                height: pageTextHeight
            )
        }

        var leftFooterFrame: CGRect {
            CGRect(
                x: outerMargin,
                y: topMargin + pageTextHeight + 6,
                width: pageTextWidth,
                height: 20
            )
        }

        var rightFooterFrame: CGRect {
            CGRect(
                x: halfWidth + hingeWidth + innerMargin,
                y: topMargin + pageTextHeight + 6,
                width: pageTextWidth,
                height: 20
            )
        }

        static func compute(
            bounds: CGSize,
            safeAreaInsets: UIEdgeInsets,
            hingeWidth: CGFloat,
            preferredHorizontalMargin: CGFloat = 20
        ) -> PageMetrics {
            let clampedHinge = max(0, min(hingeWidth, bounds.width * 0.25))
            let halfWidth = max(100, (bounds.width - clampedHinge) / 2.0)

            let dynamicOuter = max(16, min(44, (halfWidth * 0.08).rounded()))
            let requestedOuter = min(max(preferredHorizontalMargin, 14), max(24, halfWidth * 0.22))
            let outerMargin = max(max(safeAreaInsets.left, safeAreaInsets.right), max(dynamicOuter, requestedOuter))
            let innerMargin = max(14, min(32, (halfWidth * 0.06).rounded()))

            let topMargin = max(safeAreaInsets.top, 20) + 12
            let bottomMargin = max(safeAreaInsets.bottom, 14) + 34

            let pageTextWidth = max(80, halfWidth - outerMargin - innerMargin)
            let pageTextHeight = max(100, bounds.height - topMargin - bottomMargin)

            return PageMetrics(
                viewportSize: bounds,
                safeAreaInsets: safeAreaInsets,
                hingeWidth: clampedHinge,
                halfWidth: halfWidth,
                outerMargin: outerMargin,
                innerMargin: innerMargin,
                topMargin: topMargin,
                bottomMargin: bottomMargin,
                pageTextWidth: pageTextWidth,
                pageTextHeight: pageTextHeight
            )
        }
    }

    fileprivate enum BookPage {
        case headerOnly
        case headerWithText(NSAttributedString, headerHeight: CGFloat, charRange: NSRange)
        case text(NSAttributedString, charRange: NSRange)
        case web(html: String, charOffset: Int)
        case footer(charOffset: Int)

        var startCharOffset: Int {
            switch self {
            case .headerOnly:
                return 0
            case .headerWithText(_, _, let range), .text(_, let range):
                return range.location
            case .web(_, let offset), .footer(let offset):
                return offset
            }
        }

        var endCharOffset: Int {
            switch self {
            case .headerOnly:
                return 0
            case .headerWithText(_, _, let range), .text(_, let range):
                return NSMaxRange(range)
            case .web(_, let offset), .footer(let offset):
                return offset
            }
        }
    }

    fileprivate struct BookSpread {
        let left: BookPage
        let right: BookPage?
        let leftPageNumber: Int
        let rightPageNumber: Int?

        var startCharOffset: Int { left.startCharOffset }
        var endCharOffset: Int { right?.endCharOffset ?? left.endCharOffset }
    }

    // MARK: - Callbacks

    var onShareQuote: ((String) -> Void)?
    var onTapContent: (() -> Void)?
    var onProgressChanged: ((Int) -> Void)?
    var onMetricsChanged: ((AO3ReaderMetrics) -> Void)?
    var onUserDidScroll: (() -> Void)?

    // MARK: - State

    private var segments: [AO3DualPaneSegment] = []
    private var config: AO3ChapterRenderConfiguration?
    private weak var headerView: UIView?
    private weak var footerView: UIView?

    private var spreads: [BookSpread] = []
    private var totalPages: Int = 0
    private var totalCharacterCount: Int = 0
    private var currentSpreadIndex: Int = 0
    private var anchorCharacterOffset: Int = 0
    private var pendingRestoreRatio: CGFloat?
    private var pendingRestoreCharOffset: Int?

    private var currentMetrics: PageMetrics?
    private var needsRepagination = false

    // MARK: - Subviews

    private let flowLayout: UICollectionViewFlowLayout = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero
        return layout
    }()

    private lazy var collectionView: UICollectionView = {
        let cv = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
        cv.isPagingEnabled = true
        cv.showsHorizontalScrollIndicator = false
        cv.showsVerticalScrollIndicator = false
        cv.alwaysBounceHorizontal = true
        cv.alwaysBounceVertical = false
        cv.contentInsetAdjustmentBehavior = .never
        cv.backgroundColor = .clear
        cv.dataSource = self
        cv.delegate = self
        cv.register(DualPaneSpreadCell.self, forCellWithReuseIdentifier: DualPaneSpreadCell.reuseIdentifier)
        cv.translatesAutoresizingMaskIntoConstraints = false
        return cv
    }()

    private let spineOverlayView = DualPaneSpineView()

    private lazy var tapRecognizer: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        return tap
    }()

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        backgroundColor = .systemBackground

        addSubview(collectionView)
        spineOverlayView.isUserInteractionEnabled = false
        addSubview(spineOverlayView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        collectionView.addGestureRecognizer(tapRecognizer)
    }

    // MARK: - Configuration API

    func configure(
        segments: [AO3DualPaneSegment],
        config: AO3ChapterRenderConfiguration,
        headerView: UIView?,
        footerView: UIView?,
        resetToStart: Bool
    ) {
        self.segments = segments
        self.config = config
        self.headerView = headerView
        self.footerView = footerView

        backgroundColor = config.backgroundColor
        collectionView.backgroundColor = config.backgroundColor
        spineOverlayView.updateAppearance(
            backgroundColor: config.backgroundColor,
            textColor: config.textColor,
            hingeWidth: config.centerGutterWidth
        )

        if resetToStart {
            currentSpreadIndex = 0
            anchorCharacterOffset = 0
        }

        needsRepagination = true
        setNeedsLayout()
        if bounds.width > 0 && bounds.height > 0 {
            repaginateIfNeeded()
        }
    }

    func updateAccessories(headerView: UIView?, footerView: UIView?) {
        let changed = (self.headerView !== headerView) || (self.footerView !== footerView)
        self.headerView = headerView
        self.footerView = footerView
        if changed && config != nil {
            needsRepagination = true
            setNeedsLayout()
        }
    }

    func applyTheme(backgroundColor: UIColor, textColor: UIColor, config: AO3ChapterRenderConfiguration?) {
        self.backgroundColor = backgroundColor
        collectionView.backgroundColor = backgroundColor
        spineOverlayView.updateAppearance(
            backgroundColor: backgroundColor,
            textColor: textColor,
            hingeWidth: config?.centerGutterWidth ?? 0
        )

        for case let cell as DualPaneSpreadCell in collectionView.visibleCells {
            cell.updateAppearance(
                textColor: textColor,
                backgroundColor: backgroundColor,
                config: config
            )
        }
    }

    // MARK: - Progress Reading & Restoration

    var currentProgressRatio: CGFloat {
        guard spreads.count > 1 else { return 0 }
        return CGFloat(currentSpreadIndex) / CGFloat(spreads.count - 1)
    }

    var currentCharacterOffset: Int {
        guard spreads.indices.contains(currentSpreadIndex) else { return anchorCharacterOffset }
        return spreads[currentSpreadIndex].startCharOffset
    }

    func restoreProgress(ratio: CGFloat) {
        let clamped = max(0, min(1, ratio))
        if spreads.isEmpty {
            pendingRestoreRatio = clamped
            pendingRestoreCharOffset = nil
            return
        }
        let targetSpread = Int((clamped * CGFloat(max(0, spreads.count - 1))).rounded())
        scrollToSpread(targetSpread, animated: false, reportProgress: false)
    }

    func restoreCharacterOffset(_ offset: Int) {
        let clamped = max(0, offset)
        if spreads.isEmpty {
            pendingRestoreCharOffset = clamped
            pendingRestoreRatio = nil
            return
        }
        let targetSpread = spreadIndex(containingCharOffset: clamped)
        scrollToSpread(targetSpread, animated: false, reportProgress: false)
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }

        spineOverlayView.frame = bounds

        let hinge = config?.centerGutterWidth ?? 0
        let preferredMargin = config?.horizontalMargin ?? 20
        let newMetrics = PageMetrics.compute(
            bounds: bounds.size,
            safeAreaInsets: safeAreaInsets,
            hingeWidth: hinge,
            preferredHorizontalMargin: preferredMargin
        )

        let metricsChanged = currentMetrics != newMetrics
        if flowLayout.itemSize != bounds.size {
            flowLayout.itemSize = bounds.size
            flowLayout.invalidateLayout()
        }

        if metricsChanged || needsRepagination {
            currentMetrics = newMetrics
            needsRepagination = false
            rebuildPagination(metrics: newMetrics)
        } else if !spreads.isEmpty {
            // Keep collectionView aligned to the active spread after subtle layout passes
            let expectedX = CGFloat(currentSpreadIndex) * bounds.width
            if !collectionView.isDragging && !collectionView.isDecelerating && abs(collectionView.contentOffset.x - expectedX) > 1 {
                collectionView.setContentOffset(CGPoint(x: expectedX, y: 0), animated: false)
            }
        }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        if config != nil {
            needsRepagination = true
            setNeedsLayout()
        }
    }

    private func repaginateIfNeeded() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let hinge = config?.centerGutterWidth ?? 0
        let preferredMargin = config?.horizontalMargin ?? 20
        let metrics = PageMetrics.compute(
            bounds: bounds.size,
            safeAreaInsets: safeAreaInsets,
            hingeWidth: hinge,
            preferredHorizontalMargin: preferredMargin
        )
        currentMetrics = metrics
        needsRepagination = false
        if flowLayout.itemSize != bounds.size {
            flowLayout.itemSize = bounds.size
            flowLayout.invalidateLayout()
        }
        rebuildPagination(metrics: metrics)
    }

    // MARK: - TextKit 1 Pagination Engine

    private func rebuildPagination(metrics: PageMetrics) {
        var pages: [BookPage] = []
        var runningCharOffset = 0

        // 1. Measure optional header to decide whether Page 1 pairs header + opening text or gets its own page.
        var pendingInlineHeaderHeight: CGFloat? = nil
        if let headerView {
            let measuredHeight = measureAccessoryHeight(headerView, width: metrics.pageTextWidth)
            let firstSegmentIsText: Bool = {
                if case .text(let attr) = segments.first, attr.length > 0 { return true }
                return false
            }()
            if firstSegmentIsText && measuredHeight > 0 && measuredHeight <= metrics.pageTextHeight * 0.55 {
                pendingInlineHeaderHeight = measuredHeight
            } else {
                pages.append(.headerOnly)
            }
        }

        // 2. Paginate all narrative segments in order.
        for segment in segments {
            switch segment {
            case .text(let attributedText):
                guard attributedText.length > 0 else { continue }

                if let headerHeight = pendingInlineHeaderHeight {
                    pendingInlineHeaderHeight = nil
                    let firstPageAvailable = max(0, metrics.pageTextHeight - headerHeight - 12)
                    let slices = paginateAttributedString(
                        attributedText,
                        width: metrics.pageTextWidth,
                        firstPageHeight: firstPageAvailable,
                        regularPageHeight: metrics.pageTextHeight,
                        baseCharOffset: runningCharOffset
                    )
                    if let first = slices.first {
                        pages.append(.headerWithText(first.attributedString, headerHeight: headerHeight, charRange: first.charRange))
                        for slice in slices.dropFirst() {
                            pages.append(.text(slice.attributedString, charRange: slice.charRange))
                        }
                    } else {
                        // Header left too little space for even 1 line — fall back to dedicated header page.
                        pages.append(.headerOnly)
                        let regularSlices = paginateAttributedString(
                            attributedText,
                            width: metrics.pageTextWidth,
                            firstPageHeight: metrics.pageTextHeight,
                            regularPageHeight: metrics.pageTextHeight,
                            baseCharOffset: runningCharOffset
                        )
                        for slice in regularSlices {
                            pages.append(.text(slice.attributedString, charRange: slice.charRange))
                        }
                    }
                } else {
                    let slices = paginateAttributedString(
                        attributedText,
                        width: metrics.pageTextWidth,
                        firstPageHeight: metrics.pageTextHeight,
                        regularPageHeight: metrics.pageTextHeight,
                        baseCharOffset: runningCharOffset
                    )
                    for slice in slices {
                        pages.append(.text(slice.attributedString, charRange: slice.charRange))
                    }
                }

                runningCharOffset += attributedText.length

            case .web(let html):
                if pendingInlineHeaderHeight != nil {
                    pendingInlineHeaderHeight = nil
                    pages.append(.headerOnly)
                }
                pages.append(.web(html: html, charOffset: runningCharOffset))
            }
        }

        // Handle edge case where header existed but chapter had zero text/web segments.
        if pendingInlineHeaderHeight != nil {
            pages.append(.headerOnly)
        }

        // 3. Append optional footer on the next page slot after the chapter text.
        if footerView != nil {
            pages.append(.footer(charOffset: runningCharOffset))
        }

        // Ensure at least one page exists so collectionView stays well-behaved.
        if pages.isEmpty {
            pages.append(.text(NSAttributedString(), charRange: NSRange(location: 0, length: 0)))
        }

        // 4. Pair pages into 2-up spreads (Left | Right).
        var builtSpreads: [BookSpread] = []
        builtSpreads.reserveCapacity((pages.count + 1) / 2)
        var idx = 0
        while idx < pages.count {
            let leftPage = pages[idx]
            let rightPage = (idx + 1 < pages.count) ? pages[idx + 1] : nil
            builtSpreads.append(
                BookSpread(
                    left: leftPage,
                    right: rightPage,
                    leftPageNumber: idx + 1,
                    rightPageNumber: rightPage != nil ? (idx + 2) : nil
                )
            )
            idx += 2
        }

        self.totalPages = pages.count
        self.totalCharacterCount = runningCharOffset
        self.spreads = builtSpreads

        collectionView.reloadData()
        collectionView.layoutIfNeeded()

        // 5. Restore exact reading position (pending ratio/offset takes priority, else preserve anchor).
        let targetSpread: Int
        if let ratio = pendingRestoreRatio {
            pendingRestoreRatio = nil
            targetSpread = Int((ratio * CGFloat(max(0, spreads.count - 1))).rounded())
        } else if let offset = pendingRestoreCharOffset {
            pendingRestoreCharOffset = nil
            targetSpread = spreadIndex(containingCharOffset: offset)
        } else {
            targetSpread = spreadIndex(containingCharOffset: anchorCharacterOffset)
        }

        scrollToSpread(targetSpread, animated: false, reportProgress: false)
    }

    private struct TextPageSlice {
        let attributedString: NSAttributedString
        let charRange: NSRange
    }

    private func paginateAttributedString(
        _ attributedString: NSAttributedString,
        width: CGFloat,
        firstPageHeight: CGFloat,
        regularPageHeight: CGFloat,
        baseCharOffset: Int
    ) -> [TextPageSlice] {
        guard attributedString.length > 0, width > 20, regularPageHeight > 30 else { return [] }

        let textStorage = NSTextStorage(attributedString: attributedString)
        let layoutManager = NSLayoutManager()
        layoutManager.usesFontLeading = true
        textStorage.addLayoutManager(layoutManager)

        let nsString = attributedString.string as NSString
        let totalGlyphs = layoutManager.numberOfGlyphs
        var glyphIndex = 0
        var pageIndex = 0
        var slices: [TextPageSlice] = []

        while glyphIndex < totalGlyphs {
            let rawHeight = (pageIndex == 0) ? firstPageHeight : regularPageHeight
            let safeHeight = rawHeight - 2 // 2pt cushion so descenders on last line never clip
            guard safeHeight >= 24 else {
                // First page didn't have enough height for even one line — let caller fall back.
                if pageIndex == 0 { return [] }
                break
            }

            let container = NSTextContainer(size: CGSize(width: width, height: safeHeight))
            container.lineFragmentPadding = 0
            container.lineBreakMode = .byWordWrapping
            layoutManager.addTextContainer(container)

            let glyphRange = layoutManager.glyphRange(for: container)
            if glyphRange.length == 0 {
                if pageIndex == 0 && firstPageHeight < regularPageHeight {
                    return []
                }
                break
            }

            var charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)

            // Trim leading newlines on subsequent pages so page tops align cleanly like a printed book.
            if pageIndex > 0 {
                while charRange.length > 0 {
                    let ch = nsString.character(at: charRange.location)
                    if ch == 0x0A || ch == 0x0D { // \n or \r
                        charRange.location += 1
                        charRange.length -= 1
                    } else {
                        break
                    }
                }
            }

            if charRange.length > 0 {
                let rawSubstring = nsString.substring(with: charRange)
                if !rawSubstring.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let sliceAttr = attributedString.attributedSubstring(from: charRange)
                    let globalRange = NSRange(location: baseCharOffset + charRange.location, length: charRange.length)
                    slices.append(TextPageSlice(attributedString: sliceAttr, charRange: globalRange))
                }
            }

            glyphIndex = NSMaxRange(glyphRange)
            pageIndex += 1
        }

        return slices
    }

    private func measureAccessoryHeight(_ accessoryView: UIView, width: CGFloat) -> CGFloat {
        let fitting = accessoryView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let layoutTarget = accessoryView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let candidate = max(fitting.height, layoutTarget.height)
        return candidate.isFinite ? max(0, candidate) : 0
    }

    private func spreadIndex(containingCharOffset offset: Int) -> Int {
        guard !spreads.isEmpty else { return 0 }
        if offset <= 0 { return 0 }

        for (index, spread) in spreads.enumerated() {
            if offset >= spread.startCharOffset && offset < max(spread.endCharOffset, spread.startCharOffset + 1) {
                return index
            }
            if index + 1 < spreads.count && offset < spreads[index + 1].startCharOffset {
                return index
            }
        }
        return spreads.count - 1
    }

    private func scrollToSpread(_ index: Int, animated: Bool, reportProgress: Bool) {
        guard !spreads.isEmpty else { return }
        let clamped = max(0, min(spreads.count - 1, index))
        currentSpreadIndex = clamped
        anchorCharacterOffset = spreads[clamped].startCharOffset

        let targetX = CGFloat(clamped) * bounds.width
        collectionView.setContentOffset(CGPoint(x: targetX, y: 0), animated: animated)

        if reportProgress {
            onProgressChanged?(anchorCharacterOffset)
        }
        emitMetrics()
    }

    private func emitMetrics() {
        let spread = spreads.indices.contains(currentSpreadIndex) ? spreads[currentSpreadIndex] : nil
        let displayPage = spread?.rightPageNumber ?? spread?.leftPageNumber
        let progressValue: Double
        if spreads.count <= 1 {
            progressValue = spreads.isEmpty ? 0 : 1
        } else {
            progressValue = Double(currentSpreadIndex) / Double(spreads.count - 1)
        }
        let metrics = AO3ReaderMetrics(
            isPaged: true,
            progress: progressValue,
            currentPage: displayPage,
            totalPages: totalPages > 0 ? totalPages : nil,
            effectiveHorizontalMargin: currentMetrics?.outerMargin ?? 20
        )
        onMetricsChanged?(metrics)
    }

    // MARK: - UICollectionViewDataSource

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        spreads.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: DualPaneSpreadCell.reuseIdentifier,
            for: indexPath
        ) as? DualPaneSpreadCell,
              let metrics = currentMetrics,
              spreads.indices.contains(indexPath.item) else {
            return UICollectionViewCell()
        }

        cell.configure(
            spread: spreads[indexPath.item],
            totalPages: totalPages,
            metrics: metrics,
            config: config,
            headerView: headerView,
            footerView: footerView,
            onShareQuote: onShareQuote
        )
        return cell
    }

    // MARK: - UICollectionViewDelegateFlowLayout / UIScrollViewDelegate

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        bounds.size
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        onUserDidScroll?()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        updateCurrentSpreadFromScrollOffset()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            updateCurrentSpreadFromScrollOffset()
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        updateCurrentSpreadFromScrollOffset()
    }

    private func updateCurrentSpreadFromScrollOffset() {
        guard bounds.width > 0, !spreads.isEmpty else { return }
        let page = Int((collectionView.contentOffset.x / bounds.width).rounded())
        let clamped = max(0, min(spreads.count - 1, page))
        currentSpreadIndex = clamped
        anchorCharacterOffset = spreads[clamped].startCharOffset
        onProgressChanged?(anchorCharacterOffset)
        emitMetrics()
    }

    // MARK: - Tap Navigation & Overlay Toggle (Conflict-Free)

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }

        // Do not turn pages or toggle chrome while text is actively selected.
        for case let cell as DualPaneSpreadCell in collectionView.visibleCells {
            if cell.hasActiveTextSelection {
                return
            }
        }

        let tapX = recognizer.location(in: self).x
        let edgeWidth = min(72, bounds.width * 0.12)

        if tapX < edgeWidth {
            if currentSpreadIndex > 0 {
                onUserDidScroll?()
                scrollToSpread(currentSpreadIndex - 1, animated: true, reportProgress: true)
            } else {
                onTapContent?()
            }
        } else if tapX > bounds.width - edgeWidth {
            if currentSpreadIndex + 1 < spreads.count {
                onUserDidScroll?()
                scrollToSpread(currentSpreadIndex + 1, animated: true, reportProgress: true)
            } else {
                onTapContent?()
            }
        } else {
            onTapContent?()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let touchedView = touch.view else { return true }

        if touchedView is UIControl { return false }
        if let headerView, touchedView.isDescendant(of: headerView) { return false }
        if let footerView, touchedView.isDescendant(of: footerView) { return false }

        // Ignore touches inside any embedded WKWebView / AO3WebSegmentView.
        var ancestor: UIView? = touchedView
        while let current = ancestor {
            if current is AO3WebSegmentView { return false }
            ancestor = current.superview
        }

        if let textView = touchedView as? UITextView {
            let point = touch.location(in: textView)
            if isTapOnLink(at: point, in: textView) {
                return false
            }
        }

        return true
    }

    func gestureRecognizer(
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
}

// MARK: - Center Spine / Hinge Overlay

@MainActor
private final class DualPaneSpineView: UIView {
    private let shadowGradient = CAGradientLayer()
    private let centerHairline = CALayer()
    private let hingeMaskLayer = CALayer()
    private let leftHingeHairline = CALayer()
    private let rightHingeHairline = CALayer()

    private var currentBackgroundColor: UIColor = .systemBackground
    private var currentTextColor: UIColor = .label
    private var hingeWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        shadowGradient.startPoint = CGPoint(x: 0, y: 0.5)
        shadowGradient.endPoint = CGPoint(x: 1, y: 0.5)
        shadowGradient.locations = [0.0, 0.38, 0.5, 0.62, 1.0]

        layer.addSublayer(shadowGradient)
        layer.addSublayer(centerHairline)
        layer.addSublayer(hingeMaskLayer)
        layer.addSublayer(leftHingeHairline)
        layer.addSublayer(rightHingeHairline)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: DualPaneSpineView, _) in
            self.updateColors()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateAppearance(backgroundColor: UIColor, textColor: UIColor, hingeWidth: CGFloat) {
        self.currentBackgroundColor = backgroundColor
        self.currentTextColor = textColor
        self.hingeWidth = max(0, hingeWidth)
        updateColors()
        setNeedsLayout()
    }

    private func updateColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
            || currentBackgroundColor.isPerceptuallyDark(for: traitCollection)
        let shadowAlpha: CGFloat = isDark ? 0.30 : 0.065
        let edgeAlpha: CGFloat = isDark ? 0.14 : 0.025
        let hairlineAlpha: CGFloat = isDark ? 0.16 : 0.10

        let shadowColor = UIColor.black.withAlphaComponent(shadowAlpha).cgColor
        let edgeColor = UIColor.black.withAlphaComponent(edgeAlpha).cgColor
        let clearColor = UIColor.clear.cgColor

        shadowGradient.colors = [clearColor, edgeColor, shadowColor, edgeColor, clearColor]
        let resolvedLineColor = currentTextColor.resolvedColor(with: traitCollection)
            .withAlphaComponent(hairlineAlpha).cgColor
        centerHairline.backgroundColor = resolvedLineColor
        leftHingeHairline.backgroundColor = resolvedLineColor
        rightHingeHairline.backgroundColor = resolvedLineColor
        hingeMaskLayer.backgroundColor = currentBackgroundColor.resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let centerX = bounds.width / 2.0
        let pixelWidth = 1.0 / max(1.0, window?.screen.scale ?? traitCollection.displayScale)

        if hingeWidth > 0 {
            shadowGradient.isHidden = true
            centerHairline.isHidden = true
            hingeMaskLayer.isHidden = false
            leftHingeHairline.isHidden = false
            rightHingeHairline.isHidden = false

            let hingeMinX = centerX - (hingeWidth / 2.0)
            hingeMaskLayer.frame = CGRect(x: hingeMinX, y: 0, width: hingeWidth, height: bounds.height)
            leftHingeHairline.frame = CGRect(x: hingeMinX, y: 0, width: pixelWidth, height: bounds.height)
            rightHingeHairline.frame = CGRect(x: hingeMinX + hingeWidth - pixelWidth, y: 0, width: pixelWidth, height: bounds.height)
        } else {
            shadowGradient.isHidden = false
            centerHairline.isHidden = false
            hingeMaskLayer.isHidden = true
            leftHingeHairline.isHidden = true
            rightHingeHairline.isHidden = true

            let shadowWidth: CGFloat = 28
            shadowGradient.frame = CGRect(x: centerX - shadowWidth / 2.0, y: 0, width: shadowWidth, height: bounds.height)
            centerHairline.frame = CGRect(x: centerX - pixelWidth / 2.0, y: 0, width: pixelWidth, height: bounds.height)
        }

        CATransaction.commit()
    }
}

// MARK: - Spread Collection View Cell

@MainActor
private final class DualPaneSpreadCell: UICollectionViewCell {
    static let reuseIdentifier = "AO3DualPaneSpreadCell"

    private let leftSlot = DualPanePageSlotView()
    private let rightSlot = DualPanePageSlotView()

    private let leftPageLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textAlignment = .center
        return label
    }()

    private let rightPageLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textAlignment = .center
        return label
    }()

    private var currentMetrics: AO3DualPaneReaderView.PageMetrics?

    var hasActiveTextSelection: Bool {
        leftSlot.hasActiveTextSelection || rightSlot.hasActiveTextSelection
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        contentView.addSubview(leftSlot)
        contentView.addSubview(rightSlot)
        contentView.addSubview(leftPageLabel)
        contentView.addSubview(rightPageLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        leftSlot.reset()
        rightSlot.reset()
        leftPageLabel.text = nil
        rightPageLabel.text = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let metrics = currentMetrics else { return }
        leftSlot.frame = metrics.leftPageFrame
        rightSlot.frame = metrics.rightPageFrame
        leftPageLabel.frame = metrics.leftFooterFrame
        rightPageLabel.frame = metrics.rightFooterFrame
    }

    func configure(
        spread: AO3DualPaneReaderView.BookSpread,
        totalPages: Int,
        metrics: AO3DualPaneReaderView.PageMetrics,
        config: AO3ChapterRenderConfiguration?,
        headerView: UIView?,
        footerView: UIView?,
        onShareQuote: ((String) -> Void)?
    ) {
        self.currentMetrics = metrics

        leftSlot.frame = metrics.leftPageFrame
        rightSlot.frame = metrics.rightPageFrame
        leftPageLabel.frame = metrics.leftFooterFrame
        rightPageLabel.frame = metrics.rightFooterFrame

        leftSlot.configure(
            page: spread.left,
            config: config,
            headerView: headerView,
            footerView: footerView,
            onShareQuote: onShareQuote
        )

        if let rightPage = spread.right {
            rightSlot.isHidden = false
            rightSlot.configure(
                page: rightPage,
                config: config,
                headerView: headerView,
                footerView: footerView,
                onShareQuote: onShareQuote
            )
        } else {
            rightSlot.reset()
            rightSlot.isHidden = true
        }

        let mutedColor = (config?.textColor ?? .label).withAlphaComponent(0.45)
        leftPageLabel.textColor = mutedColor
        rightPageLabel.textColor = mutedColor

        if let rightNum = spread.rightPageNumber {
            leftPageLabel.text = "\(spread.leftPageNumber)"
            rightPageLabel.text = "\(rightNum) of \(totalPages)"
            rightPageLabel.isHidden = false
        } else {
            leftPageLabel.text = "\(spread.leftPageNumber) of \(totalPages)"
            rightPageLabel.text = nil
            rightPageLabel.isHidden = true
        }
    }

    func updateAppearance(
        textColor: UIColor,
        backgroundColor: UIColor,
        config: AO3ChapterRenderConfiguration?
    ) {
        let mutedColor = textColor.withAlphaComponent(0.45)
        leftPageLabel.textColor = mutedColor
        rightPageLabel.textColor = mutedColor
        leftSlot.updateAppearance(config: config)
        rightSlot.updateAppearance(config: config)
    }
}

// MARK: - Individual Page Slot (Text, Header+Text, Web, or Footer)

@MainActor
private final class DualPanePageSlotView: UIView {
    private let textView: AO3ShareableTextView = {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.usesFontLeading = true
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: .zero)
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.addTextContainer(container)

        let tv = AO3ShareableTextView(frame: .zero, textContainer: container)
        tv.isScrollEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.clipsToBounds = true
        return tv
    }()

    private let accessoryScrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.backgroundColor = .clear
        sv.alwaysBounceVertical = false
        sv.showsVerticalScrollIndicator = true
        sv.showsHorizontalScrollIndicator = false
        sv.contentInsetAdjustmentBehavior = .never
        return sv
    }()

    private weak var hostedAccessoryView: UIView?
    private var activeWebSegmentView: AO3WebSegmentView?
    private var inlineHeaderHeight: CGFloat = 0
    private var isInlineHeaderMode = false

    var hasActiveTextSelection: Bool {
        !textView.isHidden && textView.selectedRange.length > 0
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true

        addSubview(accessoryScrollView)
        addSubview(textView)

        accessoryScrollView.isHidden = true
        textView.isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func reset() {
        detachHostedAccessoryIfOwned()
        activeWebSegmentView?.removeFromSuperview()
        activeWebSegmentView = nil

        textView.attributedText = nil
        textView.isHidden = true
        accessoryScrollView.isHidden = true
        accessoryScrollView.setContentOffset(.zero, animated: false)
        isInlineHeaderMode = false
        inlineHeaderHeight = 0
    }

    func configure(
        page: AO3DualPaneReaderView.BookPage,
        config: AO3ChapterRenderConfiguration?,
        headerView: UIView?,
        footerView: UIView?,
        onShareQuote: ((String) -> Void)?
    ) {
        reset()
        textView.onShareQuote = onShareQuote

        switch page {
        case .text(let attributedText, _):
            textView.attributedText = attributedText
            textView.isHidden = false

        case .headerOnly:
            if let headerView {
                mountAccessory(headerView, inlineHeight: nil)
            }

        case .headerWithText(let attributedText, let headerHeight, _):
            if let headerView {
                mountAccessory(headerView, inlineHeight: headerHeight)
            }
            textView.attributedText = attributedText
            textView.isHidden = false

        case .footer:
            if let footerView {
                mountAccessory(footerView, inlineHeight: nil)
            }

        case .web(let html, _):
            guard let config else { return }
            let webView = AO3WebSegmentView(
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
            webView.translatesAutoresizingMaskIntoConstraints = false
            webView.onHeightChanged = { [weak self] _ in
                self?.setNeedsLayout()
                self?.layoutIfNeeded()
            }
            accessoryScrollView.isHidden = false
            accessoryScrollView.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.topAnchor.constraint(equalTo: accessoryScrollView.contentLayoutGuide.topAnchor),
                webView.leadingAnchor.constraint(equalTo: accessoryScrollView.contentLayoutGuide.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: accessoryScrollView.contentLayoutGuide.trailingAnchor),
                webView.bottomAnchor.constraint(equalTo: accessoryScrollView.contentLayoutGuide.bottomAnchor),
                webView.widthAnchor.constraint(equalTo: accessoryScrollView.frameLayoutGuide.widthAnchor)
            ])
            activeWebSegmentView = webView
        }

        setNeedsLayout()
        layoutIfNeeded()
    }

    func updateAppearance(config: AO3ChapterRenderConfiguration?) {
        guard let config, let webView = activeWebSegmentView else { return }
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

    private func mountAccessory(_ accessory: UIView, inlineHeight: CGFloat?) {
        accessory.removeFromSuperview()
        accessory.translatesAutoresizingMaskIntoConstraints = true
        accessoryScrollView.isHidden = false
        accessoryScrollView.addSubview(accessory)
        hostedAccessoryView = accessory

        if let inlineHeight {
            isInlineHeaderMode = true
            inlineHeaderHeight = inlineHeight
        } else {
            isInlineHeaderMode = false
            inlineHeaderHeight = 0
        }
    }

    private func detachHostedAccessoryIfOwned() {
        if let accessory = hostedAccessoryView, accessory.superview === accessoryScrollView {
            accessory.removeFromSuperview()
        }
        hostedAccessoryView = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }

        if isInlineHeaderMode {
            let clampedHeaderBox = min(inlineHeaderHeight, height * 0.6)
            accessoryScrollView.frame = CGRect(x: 0, y: 0, width: width, height: clampedHeaderBox)
            layoutHostedAccessoryInsideScrollView(width: width)

            let textY = clampedHeaderBox + 12
            let textHeight = max(0, height - textY)
            textView.frame = CGRect(x: 0, y: textY, width: width, height: textHeight)
            textView.textContainer.size = CGSize(width: width, height: max(20, textHeight))
        } else if !accessoryScrollView.isHidden {
            accessoryScrollView.frame = bounds
            if hostedAccessoryView != nil {
                layoutHostedAccessoryInsideScrollView(width: width)
            }
        } else if !textView.isHidden {
            textView.frame = bounds
            textView.textContainer.size = bounds.size
        }
    }

    private func layoutHostedAccessoryInsideScrollView(width: CGFloat) {
        guard let accessory = hostedAccessoryView, accessory.superview === accessoryScrollView else { return }
        let fitting = accessory.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let target = accessory.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let contentHeight = max(fitting.height, target.height)
        accessory.frame = CGRect(x: 0, y: 0, width: width, height: contentHeight)
        accessoryScrollView.contentSize = CGSize(width: width, height: contentHeight)
    }
}

// MARK: - Color Luminance Helper

private extension UIColor {
    func isPerceptuallyDark(for traits: UITraitCollection) -> Bool {
        let resolved = resolvedColor(with: traits)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return traits.userInterfaceStyle == .dark
        }
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return luminance < 0.35
    }
}
#endif
