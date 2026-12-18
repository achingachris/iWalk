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
    @Environment(WalkMusic.self) private var music
    @Environment(PhoneSync.self) private var sync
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
    /// Walks started without a route, newest first, waiting for "Save as a route?".
    @Query(filter: #Predicate<SessionRecord> { $0.routeReviewRaw == "awaitingSave" },
           sort: \SessionRecord.end, order: .reverse)
    private var awaitingSave: [SessionRecord]
    @State private var savePrompt: SessionRecord?
    /// Asked once per launch; a walk whose sheet was swiped away waits in History instead.
    @State private var askedToSave: Set<UUID> = []

    var body: some View {
        @Bindable var services = services
        TabView(selection: $services.selectedTab) {
            tab(.plan) { PlannerView() }
            tab(.routes) { RoutesView() }
            tab(.planned) { PlannedView() }
            tab(.history) { HistoryView() }
                .badge(pendingReviews.count + awaitingSave.count)
            tab(.stats) { StatsView() }
        }
        .minimizingTabBarOnScroll()
        .sheet(isPresented: $services.showingSettings) {
            SettingsView()
        }
        .fullScreenCover(isPresented: workoutShown) {
            LiveWorkoutView()
        }
        .sheet(item: $savePrompt) { session in
            SaveWalkSheet(session: session)
                .presentationDetents([.large])
        }
        // After a walk without a route (on the iPhone or the Watch), ask whether to save it as one.
        .task(id: SavePromptTrigger(newest: awaitingSave.first?.id, busy: workoutShown.wrappedValue,
                                    settings: services.showingSettings)) {
            await askToSaveNewestWalk()
        }
        .task { await services.requestHealthAuthorization() }
        // Spotify: the route's playlist starts with the walk, and the live screen shows what's playing.
        .onChange(of: LiveMusicKey(live: workoutShown.wrappedValue,
                                   route: tracking.route?.id ?? mirror.latest?.routeId), initial: true) { _, key in
            music.walkChanged(isLive: key.live, routeID: key.route)
        }
        // After a walk, and when back online, give finished walks their songs and Music Mood.
        // Songs played offline reach Spotify only when its app is back online, so walks still missing
        // songs are looked at again on coming back to iWalk and every few minutes while it's open.
        .task(id: MusicTrigger(walks: sessions.count, live: workoutShown.wrappedValue, online: network.isOnline,
                               connected: music.spotify.isConnected, active: scenePhase == .active)) {
            guard !workoutShown.wrappedValue else { return }
            try? await Task.sleep(for: .seconds(2))   // let Spotify's recently played list catch up
            await music.summarizePending()
            while scenePhase == .active, network.isOnline, music.hasOpenWalks {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled else { return }
                await music.summarizePending()
            }
        }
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
            if phase == .active {
                mirror.startLiveActivityIfPossible()
                sync.resendIfNeeded()   // routes the Watch hasn't confirmed get another go
            }
        }
    }

    /// Only the workout itself ends the live screen, so the setter ignores dismissal.
    private var workoutShown: Binding<Bool> {
        Binding(get: { tracking.state != .idle || mirror.isActive }, set: { _ in })
    }

    /// Waits for the live screen to finish closing, then asks about the newest walk without a
    /// route, if it ended in the last six hours (older ones wait in History).
    private func askToSaveNewestWalk() async {
        guard !workoutShown.wrappedValue, !services.showingSettings, savePrompt == nil,
              let walk = awaitingSave.first, !askedToSave.contains(walk.id),
              walk.end > .now.addingTimeInterval(-6 * 3600) else { return }
        try? await Task.sleep(for: .milliseconds(800))
        guard !Task.isCancelled else { return }
        askedToSave.insert(walk.id)
        savePrompt = walk
    }

    private struct SavePromptTrigger: Equatable {
        let newest: UUID?
        let busy, settings: Bool
    }

    private struct LiveMusicKey: Equatable {
        let live: Bool
        let route: UUID?
    }

    private struct MusicTrigger: Equatable {
        let walks: Int
        let live, online, connected, active: Bool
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
