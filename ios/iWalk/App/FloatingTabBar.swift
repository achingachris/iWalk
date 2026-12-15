import SwiftUI

extension AppServices.Tab: CaseIterable, Identifiable {
    static var allCases: [AppServices.Tab] { [.plan, .routes, .planned, .history, .stats] }

    var id: Self { self }

    var title: String {
        switch self {
        case .plan: "Plan"
        case .routes: "Routes"
        case .planned: "Planned"
        case .history: "History"
        case .stats: "Stats"
        }
    }

    var systemImage: String {
        switch self {
        case .plan: "map"
        case .routes: "point.topleft.down.to.point.bottomright.curvepath"
        case .planned: "calendar.badge.clock"
        case .history: "clock.arrow.circlepath"
        case .stats: "chart.bar.xaxis"
        }
    }
}

/// Segmented at standard text sizes; a menu at accessibility sizes, where segments can't grow
/// with the text and push the screen wider than the display.
private struct AdaptivePickerStyle: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        if typeSize.isAccessibilitySize {
            content.pickerStyle(.menu)
        } else {
            content.pickerStyle(.segmented)
        }
    }
}

extension View {
    /// Use on a `Picker` instead of `.pickerStyle(.segmented)`.
    func adaptiveSegmentedPicker() -> some View { modifier(AdaptivePickerStyle()) }
}

/// A row that becomes a column at accessibility text sizes, so its text gets the full width
/// instead of wrapping a word (or a syllable) per line. Apple's Dynamic Type guidance: stack
/// horizontally arranged content vertically at the larger sizes.
/// Don't put a `Spacer` inside: in the column it would stretch vertically. Give the flexible
/// child `.frame(maxWidth: .infinity, alignment: .leading)` instead.
struct AdaptiveStack<Content: View>: View {
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat?
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout { content }
    }
}

extension View {
    /// Liquid Glass on iOS 26 and later, a material before. For controls that float over content.
    /// Pass `interactive: false` for labels and banners that can't be tapped.
    @ViewBuilder func floatingGlass<S: Shape>(in shape: S, interactive: Bool = true) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(interactive), in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.08), lineWidth: 0.5))
        }
    }

    /// Groups neighbouring glass controls on iOS 26 and later, so their glass blends and morphs
    /// together instead of stacking (Apple's "Adopting Liquid Glass"). Does nothing before.
    @ViewBuilder func glassGroup(spacing: CGFloat? = nil) -> some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }

    /// The bar background a dark full-screen viewer needs before iOS 26. From iOS 26 the system's
    /// scroll edge effect keeps the bar legible, and Liquid Glass bars shouldn't get a custom background.
    @ViewBuilder func legacyVisibleNavigationBar() -> some View {
        if #available(iOS 26, *) {
            self
        } else {
            toolbarBackground(.visible, for: .navigationBar)
        }
    }

    /// The system glass button style on iOS 26 and later; bordered before.
    @ViewBuilder func glassButtonStyle(prominent: Bool = false) -> some View {
        if #available(iOS 26, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }

    /// Adds the Settings gear to a tab's navigation bar.
    func settingsToolbarButton() -> some View {
        modifier(SettingsToolbarButton())
    }
}

/// The gear button that opens Settings as a sheet (Settings isn't a tab, so the tab bar keeps to five).
private struct SettingsToolbarButton: ViewModifier {
    @Environment(AppServices.self) private var services

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Settings", systemImage: "gearshape") { services.showingSettings = true }
            }
        }
    }
}
