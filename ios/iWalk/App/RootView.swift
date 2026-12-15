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
            Tab(value: AppServices.Tab.plan) { PlannerView().floatingTabContent() }
            Tab(value: AppServices.Tab.routes) { RoutesView().floatingTabContent() }
            Tab(value: AppServices.Tab.planned) { PlannedView().floatingTabContent() }
            Tab(value: AppServices.Tab.history) { HistoryView().floatingTabContent() }
            Tab(value: AppServices.Tab.stats) { StatsView().floatingTabContent() }
            Tab(value: AppServices.Tab.settings) { SettingsView().floatingTabContent() }
        }
        .overlay(alignment: .bottomTrailing) {
            FloatingTabBar(selection: $services.selectedTab, badge: pendingReviews.count,
                           expanded: $services.tabBarExpanded)
        }
        .fullScreenCover(isPresented: .constant(tracking.state != .idle || mirror.isActive)) {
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
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { mirror.startLiveActivityIfPossible() }
        }
    }

    private struct OfflineTrigger: Equatable {
        let enabled, online, constrained: Bool
        let routes, walks: Int
    }

    private struct ReviewTrigger: Equatable {
        let unreviewed: Int
        let online: Bool
    }
}

private extension View {
    /// Hides the system tab bar (the floating one replaces it) and keeps the bottom free for it.
    func floatingTabContent() -> some View {
        toolbarVisibility(.hidden, for: .tabBar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: FloatingTabBar.reservedHeight)
            }
    }
}
