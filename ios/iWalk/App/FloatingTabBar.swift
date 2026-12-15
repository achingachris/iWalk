import SwiftUI

extension AppServices.Tab: CaseIterable, Identifiable {
    static var allCases: [AppServices.Tab] { [.plan, .routes, .planned, .history, .stats, .settings] }

    var id: Self { self }

    var title: String {
        switch self {
        case .plan: "Plan"
        case .routes: "Routes"
        case .planned: "Planned"
        case .history: "History"
        case .stats: "Stats"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .plan: "map"
        case .routes: "list.bullet"
        case .planned: "calendar.badge.clock"
        case .history: "clock.arrow.circlepath"
        case .stats: "chart.bar.xaxis"
        case .settings: "gearshape"
        }
    }
}

/// The app's tab switcher: a single round button at the bottom right showing the current tab,
/// which opens into all the tabs when tapped. It closes again with its minimize button (in the
/// same spot as the round button), a swipe right, picking a tab, tapping elsewhere, or after
/// 6 seconds untouched. With VoiceOver on it stays open.
struct FloatingTabBar: View {
    @Binding var selection: AppServices.Tab
    var badge = 0
    @Binding var expanded: Bool

    /// Space each tab's content keeps free at the bottom, so nothing sits under the button.
    static let reservedHeight: CGFloat = 64

    private static let buttonSize: CGFloat = 56
    private static let tabWidth: CGFloat = 52   // six tabs fit a 402 pt wide phone
    private static let minimizeWidth: CGFloat = 40
    private static let spacing: CGFloat = 2
    private static let inset: CGFloat = 4
    private static let openHeight: CGFloat = 54 + inset * 2
    private static var openWidth: CGFloat {
        let tabs = CGFloat(AppServices.Tab.allCases.count)
        return tabs * tabWidth + minimizeWidth + tabs * spacing + inset * 2
    }

    @State private var autoCollapse: Task<Void, Never>?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var isOpen: Bool { expanded || voiceOver }

    // One glass capsule that stays on screen and changes width; the round button's icon and the
    // tabs cross-fade inside it. Swapping two separate views made both show at once mid-animation.
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if expanded, !voiceOver {
                // Tapping anywhere else closes it.
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { collapse() }
            }
            ZStack(alignment: .trailing) {
                tabs
                    .opacity(isOpen ? 1 : 0)
                    .allowsHitTesting(isOpen)
                    .accessibilityHidden(!isOpen)
                closedButton
                    .opacity(isOpen ? 0 : 1)
                    .allowsHitTesting(!isOpen)
                    .accessibilityHidden(isOpen)
            }
            .frame(width: isOpen ? Self.openWidth : Self.buttonSize,
                   height: isOpen ? Self.openHeight : Self.buttonSize,
                   alignment: .trailing)
            .clipShape(Capsule())
            .floatingGlass(in: Capsule())
            .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
            .overlay(alignment: .topTrailing) {
                if badge > 0 && !isOpen {
                    Circle().fill(.red)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().stroke(.background, lineWidth: 2))
                        .offset(x: -4, y: 4)
                        .transition(.opacity)
                }
            }
            .padding(.trailing, 16)
            .padding(.bottom, 4)
        }
        .animation(.spring(duration: 0.35, bounce: 0.15), value: isOpen)
        .sensoryFeedback(.selection, trigger: selection)
    }

    private var closedButton: some View {
        Button {
            expanded = true
            scheduleCollapse()
        } label: {
            Image(systemName: selection.systemImage)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: Self.buttonSize, height: Self.buttonSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tabs, \(selection.title)")
        .accessibilityHint("Shows all tabs")
    }

    private var tabs: some View {
        HStack(spacing: Self.spacing) {
            ForEach(AppServices.Tab.allCases) { tab in
                Button {
                    selection = tab
                    collapse()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 19, weight: .semibold))
                            .frame(height: 24)
                            .overlay(alignment: .topTrailing) {
                                if tab == .history, badge > 0 {
                                    Text("\(badge)")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .background(.red, in: Capsule())
                                        .offset(x: 12, y: -6)
                                }
                            }
                        Text(tab.title).font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(tab == selection ? Color.accentColor : .primary)
                    .frame(width: Self.tabWidth, height: 54)
                    .background {
                        if tab == selection {
                            Capsule().fill(Color.accentColor.opacity(0.14))
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == selection ? .isSelected : [])
            }
            if !voiceOver {
                Button(action: collapse) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                        .background(.primary.opacity(0.08), in: Circle())
                        .frame(width: Self.minimizeWidth, height: 54)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Minimize tabs")
            }
        }
        .padding(Self.inset)
        .fixedSize()
        .onTapGesture { scheduleCollapse() }
        .gesture(
            DragGesture(minimumDistance: 20).onEnded { value in
                if value.translation.width > 40, value.translation.width > abs(value.translation.height) { collapse() }
            }
        )
    }

    private func collapse() {
        autoCollapse?.cancel()
        expanded = false
    }

    private func scheduleCollapse() {
        autoCollapse?.cancel()
        autoCollapse = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            expanded = false
        }
    }
}

extension View {
    /// Liquid Glass on iOS 26 and later, a material before.
    @ViewBuilder func floatingGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}
