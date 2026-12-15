import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Font design options for AO3 chapter rendering.
public enum AO3FontDesign: String, Sendable, Hashable {
    case `default`
    case serif
    case rounded

    #if canImport(UIKit)
    public var uiFontDescriptorDesign: UIFontDescriptor.SystemDesign {
        switch self {
        case .default: return .default
        case .serif: return .serif
        case .rounded: return .rounded
        }
    }
    #endif
}
