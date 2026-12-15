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
