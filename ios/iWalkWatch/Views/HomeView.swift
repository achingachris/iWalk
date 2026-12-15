import SwiftData
import SwiftUI
import WatchConnectivity
import WatchKit
import iWalkCore
import iWalkStore

struct HomeView: View {
    @Environment(WorkoutManager.self) private var workout
    @Query(sort: \RouteRecord.updatedAt, order: .reverse) private var routes: [RouteRecord]

    var body: some View {
        NavigationStack {
            List {
                Section("Routes") {
                    if routes.isEmpty {
                        ContentUnavailableView {
                            Label("No Routes", systemImage: "map")
                        } description: {
                            Text("Plan and save a route on your iPhone. It syncs here, no internet needed.")
                        }
                        .listRowBackground(Color.clear)
                    }
                    ForEach(routes) { route in
                        Button {
                            let dto = route.dto
                            Task { await workout.start(activity: dto.activity, route: dto) }
                        } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(route.name)
                                    Text(Format.distance(km: route.distanceKm))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: route.activity.systemImage)
                                    .foregroundStyle(route.activity.liveColor)
                            }
                        }
                    }
                }
                Section {
                    ForEach(ActivityKind.allCases) { kind in
                        Button {
                            Task { await workout.start(activity: kind, route: nil) }
                        } label: {
                            Label {
                                Text(kind.title)
                            } icon: {
                                Image(systemName: kind.systemImage)
                                    .foregroundStyle(kind.liveColor)
                            }
                        }
                    }
                } header: {
                    Text("Free Workout")
                } footer: {
                    if let error = workout.lastError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    NavigationLink {
                        WatchSyncView()
                    } label: {
                        Label("Sync Status", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
            .navigationTitle("iWalk")
        }
        .fullScreenCover(isPresented: coverIsPresented) {
            if workout.phase == .summary {
                SummaryView()
            } else {
                WorkoutView()
                    // No close button during a workout: End finishes it.
                    .toolbar(.hidden, for: .navigationBar)
                    .interactiveDismissDisabled()
            }
        }
        .sensoryFeedback(trigger: workout.phase) { old, new in
            switch (old, new) {
            case (.idle, .running), (.summary, .running), (.paused, .running): .start
            case (.running, .paused), (_, .ending): .stop
            default: nil
            }
        }
        .task {
            await workout.requestAuthorization()
            #if DEBUG
            // Screenshot helper: `-demoRoute "Old Town Heritage Walk"` starts that route's workout
            // (the Watch simulator can't be tapped from the command line). Debug builds only.
            if let name = UserDefaults.standard.string(forKey: "demoRoute"),
               let route = routes.first(where: { $0.name == name })?.dto {
                await workout.start(activity: route.activity, route: route)
            }
            #endif
        }
    }

    /// Shown for the whole workout and its summary. Only the model ends a workout, so dismiss
    /// requests are ignored until the summary, where the system close button acts like Done.
    private var coverIsPresented: Binding<Bool> {
        Binding(get: { workout.phase != .idle },
                set: { presented in
                    if !presented, workout.phase == .summary { workout.dismissSummary() }
                })
    }
}

// MARK: - Workout

/// Pages like Apple's Workout app: Controls ← Metrics → Route → Now Playing.
struct WorkoutView: View {
    enum Page: Int { case controls, metrics, route, nowPlaying }

    @Environment(WorkoutManager.self) private var workout
    // Debug screenshot helper: `-demoPage 2` opens a page (0 controls, 1 metrics, 2 route, 3 now playing).
    @State private var page = Page(rawValue: UserDefaults.standard.object(forKey: "demoPage") == nil
        ? 1 : UserDefaults.standard.integer(forKey: "demoPage")) ?? .metrics

    var body: some View {
        TabView(selection: $page) {
            ControlsPage()
                .containerBackground(workout.activity.liveColor.gradient, for: .tabView)
                .tag(Page.controls)
            MetricsPage()
                .containerBackground(.black, for: .tabView)
                .tag(Page.metrics)
            RoutePage()
                .containerBackground(.black, for: .tabView)
                .tag(Page.route)
            NowPlayingView()
                .containerBackground(.black, for: .tabView)
                .tag(Page.nowPlaying)
        }
        .tabViewStyle(.page)
        // An opaque base under the page backgrounds, so the list doesn't show through the
        // cover's material: dark pages read best on the wrist and in Always On.
        .background(.black)
        .tint(workout.activity.liveColor)
    }
}

private struct ControlsPage: View {
    @Environment(WorkoutManager.self) private var workout

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            control("End", systemImage: "xmark", tint: .red) {
                workout.end()
            }
            .disabled(workout.phase != .running && workout.phase != .paused)

            if workout.phase == .paused {
                control("Resume", systemImage: "play", tint: .green) {
                    workout.resume()
                }
            } else {
                control("Pause", systemImage: "pause", tint: .yellow) {
                    workout.pause()
                }
                .disabled(workout.phase != .running)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A round workout control with its caption underneath, like the Workout app.
    private func control(_ title: LocalizedStringKey, systemImage: String, tint: Color,
                         action: @escaping () -> Void) -> some View {
        VStack(spacing: 6) {
            Button(action: action) {
                Label(title, systemImage: systemImage)
                    .labelStyle(.iconOnly)
                    .font(.title2.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .tint(tint)
            Text(title)
                .font(.footnote)
                .accessibilityHidden(true)   // the button already says it
        }
    }
}

private struct MetricsPage: View {
    @Environment(WorkoutManager.self) private var workout
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        // Always On: update once a minute and drop the seconds.
        TimelineView(.periodic(from: .now, by: isLuminanceReduced ? 60 : 1)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    elapsed(at: context.date)
                    distance
                    heartRate
                    if let remaining = workout.remainingKm {
                        Text("\(Format.distance(km: remaining)) left")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("\(Self.spoken(km: remaining)) left")
                    }
                    if workout.isOffRoute {
                        Label("Off Route", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.bold())
                            .foregroundStyle(.red)
                    }
                    if workout.phase == .paused {
                        Text("Paused")
                            .font(.footnote.bold())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func elapsed(at date: Date) -> some View {
        let seconds = workout.builder?.elapsedTime(at: date) ?? 0
        let duration = Duration.seconds(seconds)
        let spokenUnits: Set<Duration.UnitsFormatStyle.Unit> = isLuminanceReduced
            ? [.hours, .minutes] : [.hours, .minutes, .seconds]
        return Text(isLuminanceReduced
                    ? duration.formatted(.units(allowed: [.hours, .minutes], width: .narrow))
                    : Format.duration(seconds))
            .font(.system(.title, design: .rounded).monospacedDigit())
            .foregroundStyle(.tint)
            .accessibilityLabel("Elapsed time")
            .accessibilityValue(duration.formatted(.units(allowed: spokenUnits, width: .wide)))
    }

    private var distance: some View {
        Text(Format.distance(km: workout.distanceKm))
            .font(.system(.title3, design: .rounded).monospacedDigit())
            .accessibilityLabel("Distance")
            .accessibilityValue(Self.spoken(km: workout.distanceKm))
    }

    private var heartRate: some View {
        HStack(spacing: 4) {
            Text(workout.heartRate.map { "\(Int($0))" } ?? "--")
                .font(.system(.title3, design: .rounded).monospacedDigit())
            Image(systemName: "heart.fill")
                .foregroundStyle(.red)
                .imageScale(.small)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Heart rate")
        .accessibilityValue(workout.heartRate.map { "\(Int($0)) beats per minute" } ?? "Not available")
    }

    static func spoken(km: Double) -> String {
        Measurement(value: km, unit: UnitLength.kilometers)
            .formatted(.measurement(width: .wide, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...2))))
    }
}

private struct RoutePage: View {
    @Environment(WorkoutManager.self) private var workout

    var body: some View {
        RouteShapeView(planned: workout.route?.coords ?? [],
                       track: workout.track.points.map(\.coordinate),
                       current: workout.currentLocation,
                       lineWidth: 3)
            .overlay(alignment: .top) {
                if workout.isOffRoute {
                    Label("Off Route", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.red)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(workout.route.map { "Route map, \($0.name)" } ?? "Track map")
            .accessibilityValue(summary)
    }

    private var summary: String {
        var parts = ["\(MetricsPage.spoken(km: workout.distanceKm)) done"]
        if let remaining = workout.remainingKm {
            parts.append("\(MetricsPage.spoken(km: remaining)) left")
        }
        if workout.isOffRoute { parts.append("Off route") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Summary

private struct SummaryView: View {
    @Environment(WorkoutManager.self) private var workout

    var body: some View {
        NavigationStack {
            List {
                if let session = workout.lastSession {
                    Section {
                        if let name = session.routeName {
                            LabeledContent("Route", value: name)
                        }
                        LabeledContent("Time", value: Format.duration(session.duration))
                        LabeledContent("Distance", value: Format.distance(km: session.distanceKm))
                        if let hr = session.avgHR {
                            LabeledContent("Avg Heart Rate") {
                                Text("\(Int(hr)) bpm")
                                    .accessibilityLabel("\(Int(hr)) beats per minute")
                            }
                        }
                        if let kcal = session.activeEnergyKcal, kcal >= 1 {
                            LabeledContent("Active Energy", value: "\(Int(kcal.rounded())) kcal")
                        }
                    } footer: {
                        Text("Saved to Health. Sends to iPhone when it's nearby.")
                    }
                } else if let error = workout.lastError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Summary")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { workout.dismissSummary() }
                }
            }
        }
    }
}

// MARK: - Sync

struct WatchSyncView: View {
    @Environment(WatchSync.self) private var sync

    var body: some View {
        List {
            LabeledContent("Activation", value: sync.activationState == .activated ? "Activated" : "Not active")
            LabeledContent("Phone reachable", value: sync.isReachable ? "Yes" : "No")
            LabeledContent("Route version", value: "\(sync.appliedVersion)")
            LabeledContent("Outbox", value: "\(sync.outboxCount)")
            LabeledContent("Transfers", value: "\(sync.outstandingTransfers)")
            LabeledContent("Routes in", value: sync.lastRoutesAt?.formatted(date: .omitted, time: .shortened) ?? "—")
            LabeledContent("Session out", value: sync.lastSessionSentAt?.formatted(date: .omitted, time: .shortened) ?? "—")
            if let error = sync.lastError { Text(error).font(.footnote).foregroundStyle(.red) }
            Button("Retry sending") { sync.flushOutbox() }
        }
        .navigationTitle("Sync")
        .onAppear { sync.refresh() }
    }
}
