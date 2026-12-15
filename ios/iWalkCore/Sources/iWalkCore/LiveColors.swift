#if canImport(SwiftUI)
import SwiftUI

extension ActivityKind {
    /// One solid colour per activity, on the live screen and the Lock Screen: blue for walks,
    /// green for hikes, purple for runs. Flat on purpose: no gradients or glows.
    public var liveColor: Color {
        switch self {
        case .walk: Color(red: 0.04, green: 0.48, blue: 1.0)
        case .hike: Color(red: 0.16, green: 0.66, blue: 0.33)
        case .run: Color(red: 0.58, green: 0.32, blue: 0.95)
        }
    }
}
#endif
