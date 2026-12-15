#if canImport(UIKit)
import SwiftUI
import UIKit
import AO3Kit

/// Razor-thin SwiftUI reader view backed by `AO3ChapterViewController`.
///
/// Offers generic view slots (`header`, `footer`, and an optional `overlay` receiving live `AO3ReaderMetrics`)
/// so host apps can supply their own chrome, progress indicators, and chapter controls without coupling
/// `AO3KitUI` to any specific app design.
public struct AO3ChapterView<Header: View, Footer: View, Overlay: View>: View {
    private let chapter: AO3Chapter
    private let workSkinCSS: String?
    @Binding private var topVisibleIndex: Int?
    private let initialPosition: Int?
    private let fontSize: CGFloat
    private let fontDesign: AO3FontDesign
    private let fontFamilyName: String?
    private let lineHeightMultiple: CGFloat
    private let textColor: UIColor
    private let backgroundColor: UIColor
    private let textAlignment: AO3TextAlignment
    private let layoutMode: AO3ReaderLayoutMode
    private let horizontalMargin: CGFloat
    private let maxContentWidth: CGFloat?
    private let centerGutterWidth: CGFloat
    private let automaticDualPaneMinWidth: CGFloat
    private let onShareQuote: ((String) -> Void)?
    private let onTapContent: (() -> Void)?
    private let onUserDidScroll: (() -> Void)?
    private let onMetricsChanged: ((AO3ReaderMetrics) -> Void)?
    private let header: Header
    private let footer: Footer
    private let overlay: (AO3ReaderMetrics) -> Overlay

    @State private var readerMetrics: AO3ReaderMetrics = .empty

    public init(
        chapter: AO3Chapter,
        work: AO3Work? = nil,
        topVisibleIndex: Binding<Int?> = .constant(nil),
        initialPosition: Int? = nil,
        fontSize: CGFloat = 17,
        fontDesign: AO3FontDesign = .default,
        fontFamilyName: String? = nil,
        lineHeightMultiple: CGFloat = 1.35,
        textColor: UIColor = .label,
        backgroundColor: UIColor = .systemBackground,
        textAlignment: AO3TextAlignment = .leading,
        layoutMode: AO3ReaderLayoutMode = .singlePane,
        horizontalMargin: CGFloat = 20,
        maxContentWidth: CGFloat? = nil,
        centerGutterWidth: CGFloat = 0,
        automaticDualPaneMinWidth: CGFloat = 600,
        onShareQuote: ((String) -> Void)? = nil,
        onTapContent: (() -> Void)? = nil,
        onUserDidScroll: (() -> Void)? = nil,
        onMetricsChanged: ((AO3ReaderMetrics) -> Void)? = nil,
        @ViewBuilder header: () -> Header,
        @ViewBuilder footer: () -> Footer,
        @ViewBuilder overlay: @escaping (AO3ReaderMetrics) -> Overlay
    ) {
        self.chapter = chapter
        self.workSkinCSS = work?.workSkinCSS
        self._topVisibleIndex = topVisibleIndex
        self.initialPosition = initialPosition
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
        self.onShareQuote = onShareQuote
        self.onTapContent = onTapContent
        self.onUserDidScroll = onUserDidScroll
        self.onMetricsChanged = onMetricsChanged
        self.header = header()
        self.footer = footer()
        self.overlay = overlay
    }

    public var body: some View {
        ZStack {
            AO3ChapterViewRepresentable(
                chapter: chapter,
                workSkinCSS: workSkinCSS,
                topVisibleIndex: $topVisibleIndex,
                initialPosition: initialPosition,
                fontSize: fontSize,
                fontDesign: fontDesign,
                fontFamilyName: fontFamilyName,
                lineHeightMultiple: lineHeightMultiple,
                textColor: textColor,
                backgroundColor: backgroundColor,
                textAlignment: textAlignment,
                layoutMode: layoutMode,
                horizontalMargin: horizontalMargin,
                maxContentWidth: maxContentWidth,
                centerGutterWidth: centerGutterWidth,
                automaticDualPaneMinWidth: automaticDualPaneMinWidth,
                onShareQuote: onShareQuote,
                onTapContent: onTapContent,
                onUserDidScroll: onUserDidScroll,
                onMetricsChanged: { metrics in
                    if readerMetrics != metrics {
                        readerMetrics = metrics
                    }
                    onMetricsChanged?(metrics)
                },
                header: header,
                footer: footer
            )
            .ignoresSafeArea()

            overlay(readerMetrics)
        }
    }
}

// MARK: - Internal UIViewControllerRepresentable Bridge

private struct AO3ChapterViewRepresentable<Header: View, Footer: View>: UIViewControllerRepresentable {
    let chapter: AO3Chapter
    let workSkinCSS: String?
    @Binding var topVisibleIndex: Int?
    let initialPosition: Int?
    let fontSize: CGFloat
    let fontDesign: AO3FontDesign
    let fontFamilyName: String?
    let lineHeightMultiple: CGFloat
    let textColor: UIColor
    let backgroundColor: UIColor
    let textAlignment: AO3TextAlignment
    let layoutMode: AO3ReaderLayoutMode
    let horizontalMargin: CGFloat
    let maxContentWidth: CGFloat?
    let centerGutterWidth: CGFloat
    let automaticDualPaneMinWidth: CGFloat
    let onShareQuote: ((String) -> Void)?
    let onTapContent: (() -> Void)?
    let onUserDidScroll: (() -> Void)?
    let onMetricsChanged: ((AO3ReaderMetrics) -> Void)?
    let header: Header
    let footer: Footer

    func makeCoordinator() -> Coordinator {
        Coordinator(header: header, footer: footer)
    }

    func makeUIViewController(context: Context) -> AO3ChapterViewController {
        let controller = AO3ChapterViewController()
        controller.setAccessoryViewControllers(
            header: context.coordinator.headerHostingController,
            footer: context.coordinator.footerHostingController
        )
        wireCallbacks(on: controller)
        controller.configure(with: makeConfig(), initialScrollPosition: initialPosition)
        return controller
    }

    func updateUIViewController(_ uiViewController: AO3ChapterViewController, context: Context) {
        context.coordinator.updateAccessories(header: header, footer: footer)
        wireCallbacks(on: uiViewController)
        uiViewController.configure(with: makeConfig(), initialScrollPosition: initialPosition)
    }

    private func makeConfig() -> AO3ChapterRenderConfiguration {
        AO3ChapterRenderConfiguration(
            chapterID: chapter.id,
            html: chapter.contentHTML,
            workSkinCSS: workSkinCSS,
            fontSize: fontSize,
            fontDesign: fontDesign,
            fontFamilyName: fontFamilyName,
            lineHeightMultiple: lineHeightMultiple,
            textColor: textColor,
            backgroundColor: backgroundColor,
            textAlignment: textAlignment,
            layoutMode: layoutMode,
            horizontalMargin: horizontalMargin,
            maxContentWidth: maxContentWidth,
            centerGutterWidth: centerGutterWidth,
            automaticDualPaneMinWidth: automaticDualPaneMinWidth
        )
    }

    private func wireCallbacks(on controller: AO3ChapterViewController) {
        controller.onShareQuote = onShareQuote
        controller.onTapContent = onTapContent
        controller.onUserDidScroll = onUserDidScroll
        controller.onMetricsChanged = onMetricsChanged
        controller.onScrollOffsetChanged = { [topVisibleIndex = _topVisibleIndex] newOffset in
            if topVisibleIndex.wrappedValue != newOffset {
                topVisibleIndex.wrappedValue = newOffset
            }
        }
    }

    @MainActor
    final class Coordinator {
        let headerHostingController: UIHostingController<Header>?
        let footerHostingController: UIHostingController<Footer>?

        init(header: Header, footer: Footer) {
            if Header.self != EmptyView.self {
                let hc = UIHostingController(rootView: header)
                hc.sizingOptions = .intrinsicContentSize
                hc.view.backgroundColor = .clear
                self.headerHostingController = hc
            } else {
                self.headerHostingController = nil
            }

            if Footer.self != EmptyView.self {
                let fc = UIHostingController(rootView: footer)
                fc.sizingOptions = .intrinsicContentSize
                fc.view.backgroundColor = .clear
                self.footerHostingController = fc
            } else {
                self.footerHostingController = nil
            }
        }

        func updateAccessories(header: Header, footer: Footer) {
            headerHostingController?.rootView = header
            footerHostingController?.rootView = footer
        }
    }
}

// MARK: - Convenience Initializers

public extension AO3ChapterView where Overlay == EmptyView {
    init(
        chapter: AO3Chapter,
        work: AO3Work? = nil,
        topVisibleIndex: Binding<Int?> = .constant(nil),
        initialPosition: Int? = nil,
        fontSize: CGFloat = 17,
        fontDesign: AO3FontDesign = .default,
        fontFamilyName: String? = nil,
        lineHeightMultiple: CGFloat = 1.35,
        textColor: UIColor = .label,
        backgroundColor: UIColor = .systemBackground,
        textAlignment: AO3TextAlignment = .leading,
        layoutMode: AO3ReaderLayoutMode = .singlePane,
        horizontalMargin: CGFloat = 20,
        maxContentWidth: CGFloat? = nil,
        centerGutterWidth: CGFloat = 0,
        automaticDualPaneMinWidth: CGFloat = 600,
        onShareQuote: ((String) -> Void)? = nil,
        onTapContent: (() -> Void)? = nil,
        onUserDidScroll: (() -> Void)? = nil,
        onMetricsChanged: ((AO3ReaderMetrics) -> Void)? = nil,
        @ViewBuilder header: () -> Header,
        @ViewBuilder footer: () -> Footer
    ) {
        self.init(
            chapter: chapter,
            work: work,
            topVisibleIndex: topVisibleIndex,
            initialPosition: initialPosition,
            fontSize: fontSize,
            fontDesign: fontDesign,
            fontFamilyName: fontFamilyName,
            lineHeightMultiple: lineHeightMultiple,
            textColor: textColor,
            backgroundColor: backgroundColor,
            textAlignment: textAlignment,
            layoutMode: layoutMode,
            horizontalMargin: horizontalMargin,
            maxContentWidth: maxContentWidth,
            centerGutterWidth: centerGutterWidth,
            automaticDualPaneMinWidth: automaticDualPaneMinWidth,
            onShareQuote: onShareQuote,
            onTapContent: onTapContent,
            onUserDidScroll: onUserDidScroll,
            onMetricsChanged: onMetricsChanged,
            header: header,
            footer: footer,
            overlay: { _ in EmptyView() }
        )
    }
}

public extension AO3ChapterView where Header == EmptyView, Footer == EmptyView, Overlay == EmptyView {
    init(
        chapter: AO3Chapter,
        work: AO3Work? = nil,
        topVisibleIndex: Binding<Int?> = .constant(nil),
        initialPosition: Int? = nil,
        fontSize: CGFloat = 17,
        fontDesign: AO3FontDesign = .default,
        fontFamilyName: String? = nil,
        lineHeightMultiple: CGFloat = 1.35,
        textColor: UIColor = .label,
        backgroundColor: UIColor = .systemBackground,
        textAlignment: AO3TextAlignment = .leading,
        layoutMode: AO3ReaderLayoutMode = .singlePane,
        horizontalMargin: CGFloat = 20,
        maxContentWidth: CGFloat? = nil,
        centerGutterWidth: CGFloat = 0,
        automaticDualPaneMinWidth: CGFloat = 600,
        onShareQuote: ((String) -> Void)? = nil,
        onTapContent: (() -> Void)? = nil,
        onUserDidScroll: (() -> Void)? = nil,
        onMetricsChanged: ((AO3ReaderMetrics) -> Void)? = nil
    ) {
        self.init(
            chapter: chapter,
            work: work,
            topVisibleIndex: topVisibleIndex,
            initialPosition: initialPosition,
            fontSize: fontSize,
            fontDesign: fontDesign,
            fontFamilyName: fontFamilyName,
            lineHeightMultiple: lineHeightMultiple,
            textColor: textColor,
            backgroundColor: backgroundColor,
            textAlignment: textAlignment,
            layoutMode: layoutMode,
            horizontalMargin: horizontalMargin,
            maxContentWidth: maxContentWidth,
            centerGutterWidth: centerGutterWidth,
            automaticDualPaneMinWidth: automaticDualPaneMinWidth,
            onShareQuote: onShareQuote,
            onTapContent: onTapContent,
            onUserDidScroll: onUserDidScroll,
            onMetricsChanged: onMetricsChanged,
            header: { EmptyView() },
            footer: { EmptyView() },
            overlay: { _ in EmptyView() }
        )
    }
}
#endif

