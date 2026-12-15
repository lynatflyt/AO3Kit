import CoreGraphics
import Foundation

/// Live layout and reading-progress metrics reported by `AO3ChapterView` / `AO3ChapterViewController`.
///
/// Host apps can use these metrics inside custom overlay slots (such as progress footers,
/// rotated side-margin indicators, or chrome bars) without coupling `AO3KitUI` to app-specific UI.
public struct AO3ReaderMetrics: Equatable, Sendable {
    /// Whether the reader is currently displaying horizontally-paged book spreads rather than vertical scroll.
    public let isPaged: Bool
    /// Normalized reading progress through the chapter in `0.0...1.0`.
    public let progress: Double
    /// Current 1-based page number when `isPaged` is `true`; `nil` in continuous scroll mode.
    public let currentPage: Int?
    /// Total page count when `isPaged` is `true`; `nil` in continuous scroll mode.
    public let totalPages: Int?
    /// Effective horizontal margin (in points) on each side of the text column.
    public let effectiveHorizontalMargin: CGFloat

    public init(
        isPaged: Bool,
        progress: Double,
        currentPage: Int? = nil,
        totalPages: Int? = nil,
        effectiveHorizontalMargin: CGFloat
    ) {
        self.isPaged = isPaged
        self.progress = min(max(progress, 0), 1)
        self.currentPage = currentPage
        self.totalPages = totalPages
        self.effectiveHorizontalMargin = max(0, effectiveHorizontalMargin)
    }

    public static let empty = AO3ReaderMetrics(
        isPaged: false,
        progress: 0,
        currentPage: nil,
        totalPages: nil,
        effectiveHorizontalMargin: 20
    )
}
