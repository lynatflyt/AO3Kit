import Foundation

/// Reading layout mode for `AO3ChapterViewController` and `AO3ChapterView`.
public enum AO3ReaderLayoutMode: String, Sendable, Hashable, CaseIterable {
    /// Continuous vertical scrolling reader.
    case singlePane
    /// Open-book two-page spread split right down the vertical center.
    case dualPane
    /// Automatically uses two-page book layout when the viewport is wide enough
    /// (such as iPad, wide landscape viewports, or an unfolded foldable device),
    /// and falls back to single-pane vertical scrolling on narrow screens.
    case automatic
}


