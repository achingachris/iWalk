import SwiftData
import SwiftUI
import iWalkCore
import iWalkStore

struct RootView: View {
    @Environment(AppServices.self) private var services
    @Environment(TrackingSession.self) private var tracking
    @Environment(MirroredWorkout.self) private var mirror
    @Environment(NetworkMonitor.self) private var network
    @Environment(RouteReviewer.self) private var reviewer
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var context
    @AppStorage(OfflineMaps.enabledKey) private var offlineMapsEnabled = false
    @AppStorage(MapLook.storageKey) private var mapLook: MapLook = .standard
    @Query private var routes: [RouteRecord]
    @Query private var sessions: [SessionRecord]

    /// Finished walks not yet compared with their route (or saved as a new route).
    @Query(filter: #Predicate<SessionRecord> { $0.routeReviewRaw == nil })
    private var unreviewed: [SessionRecord]
    @Query(filter: #Predicate<SessionRecord> { $0.routeReviewRaw == "pending" })
    private var pendingReviews: [SessionRecord]

    var body: some View {
        @Bindable var services = services
        TabView(selection: $services.selectedTab) {
            tab(.plan) { PlannerView() }
            tab(.routes) { RoutesView() }
            tab(.planned) { PlannedView() }
            tab(.history) { HistoryView() }
                .badge(pendingReviews.count)
            tab(.stats) { StatsView() }
        }
        .minimizingTabBarOnScroll()
        .sheet(isPresented: $services.showingSettings) {
            SettingsView()
        }
        .fullScreenCover(isPresented: workoutShown) {
            LiveWorkoutView()
        }
        .task { await services.requestHealthAuthorization() }
        // Check walks against their routes on launch, when a new walk arrives, and when back online.
        .task(id: ReviewTrigger(unreviewed: unreviewed.count, online: network.isOnline)) {
            await reviewer.reviewPending()
        }
        // Keep offline maps up to date: on launch, when back online, and when routes or walks change.
        .task(id: OfflineTrigger(enabled: offlineMapsEnabled, online: network.isOnline,
                                 constrained: network.isConstrained, routes: routes.count, walks: sessions.count)) {
            guard offlineMapsEnabled, network.isOnline, !network.isConstrained else { return }
            try? await Task.sleep(for: .seconds(3))   // let a sync or import settle first
            await OfflineMaps.shared.downloadMissing(in: context, look: mapLook)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            mirror.isForeground = phase == .active
            if phase == .active { mirror.startLiveActivityIfPossible() }
        }
    }

    /// Only the workout itself ends the live screen, so the setter ignores dismissal.
    private var workoutShown: Binding<Bool> {
        Binding(get: { tracking.state != .idle || mirror.isActive }, set: { _ in })
    }

    private struct OfflineTrigger: Equatable {
        let enabled, online, constrained: Bool
        let routes, walks: Int
    }

    private struct ReviewTrigger: Equatable {
        let unreviewed: Int
        let online: Bool
    }

    private func tab<Content: View>(_ tab: AppServices.Tab,
                                    @ViewBuilder content: () -> Content) -> Tab<AppServices.Tab, Content, DefaultTabLabel> {
        Tab(tab.title, systemImage: tab.systemImage, value: tab, content: content)
    }
}

private extension View {
    /// On iOS 26 and later the tab bar shrinks while scrolling down, as in Music and News.
    @ViewBuilder func minimizingTabBarOnScroll() -> some View {
        if #available(iOS 26, *) {
            tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
    }
}
