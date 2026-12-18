import SwiftData
import SwiftUI
import WatchConnectivity
import WatchKit
import iWalkCore
import iWalkStore

struct HomeView: View {
    @Environment(WorkoutManager.self) private var workout
    @Query(sort: \RouteRecord.updatedAt, order: .reverse) private var routes: [RouteRecord]
    @Query(sort: \PlannedWalk.start) private var plans: [PlannedWalk]
    @Environment(WatchSync.self) private var sync

    var body: some View {
        NavigationStack {
            List {
                // Walks planned on the iPhone that haven't ended yet; tap to start one.
                let now = Date.now
                // Always first, even when empty, so it's clear where planned walks show up.
                let upcoming = plans.filter { $0.end > now }
                Section("Planned") {
                    if upcoming.isEmpty {
                        Label("Plan a walk on your iPhone and it shows up here.", systemImage: "calendar")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(upcoming) { plan in
                        PlannedRow(plan: plan, now: now) {
                            let route = routes.first { $0.id == plan.routeId }?.dto
                            Task { await workout.start(activity: plan.activity, route: route) }
                        }
                    }
                }
                Section {
                    NavigationLink {
                        WatchStatsView()
                    } label: {
                        StatsRow(week: WatchStats(sync: sync, range: .week).current)
                    }
                }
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

/// Opens Stats, with this week's distance under the title.
private struct StatsRow: View {
    let week: WatchStats.Totals

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text("Stats")
                Text("This week \(Format.distance(km: week.distanceKm))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "chart.bar.fill")
                .foregroundStyle(ActivityKind.walk.liveColor)
        }
    }
}

/// A planned walk: its route, when it starts, and a tap to start it now.
private struct PlannedRow: View {
    let plan: PlannedWalk
    let now: Date
    let onStart: () -> Void

    var body: some View {
        Button(action: onStart) {
            Label {
                VStack(alignment: .leading) {
                    Text(plan.routeName).lineLimit(2)
                    Text(when)
                        .font(.footnote)
                        .foregroundStyle(plan.start <= now ? .green : .secondary)
                }
            } icon: {
                Image(systemName: plan.activity.systemImage)
                    .foregroundStyle(plan.activity.liveColor)
            }
        }
        .accessibilityHint("Starts this \(plan.activity.title.lowercased()) now")
    }

    private var when: String {
        if plan.start <= now { return "Now · \(Format.distance(km: plan.distanceKm))" }
        let day = Calendar.current.isDateInToday(plan.start) ? "Today"
            : Calendar.current.isDateInTomorrow(plan.start) ? "Tomorrow"
            : plan.start.formatted(.dateTime.weekday(.abbreviated))
        return "\(day) \(plan.start.formatted(date: .omitted, time: .shortened)) · \(Format.distance(km: plan.distanceKm))"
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

/// The main live page: time, distance with route progress, heart rate with its zone, pace and
/// energy. Each finished kilometre taps the wrist and shows its split for a few seconds.
private struct MetricsPage: View {
    @Environment(WorkoutManager.self) private var workout
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private var color: Color { workout.activity.liveColor }

    var body: some View {
        // Always On: update once a minute and drop the seconds and animations.
        TimelineView(.periodic(from: .now, by: isLuminanceReduced ? 60 : 1)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    header
                    elapsed(at: context.date)
                    HStack(alignment: .center) {
                        distance
                        Spacer(minLength: 4)
                        pace
                    }
                    heartRate
                    footer
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(alignment: .top) { splitBanner(at: context.date) }
            // A wash of the activity's colour from the top; plain black in Always On.
            .background {
                if !isLuminanceReduced {
                    LinearGradient(colors: [color.opacity(0.4), .clear], startPoint: .top, endPoint: .center)
                        .ignoresSafeArea()
                }
            }
            .animation(.spring(duration: 0.4), value: workout.splits.count)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: workout.activity.systemImage)
                .font(.caption2.bold())
                .foregroundStyle(.black)
                .frame(width: 20, height: 20)
                .background(color, in: Circle())
                .accessibilityHidden(true)
            Text(workout.route?.name ?? workout.activity.title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            if workout.isOffRoute {
                chip("Off Route", systemImage: "exclamationmark.triangle.fill", tint: .red)
            } else if workout.phase == .paused {
                chip("Paused", systemImage: "pause.fill", tint: .yellow)
            }
        }
    }

    private func chip(_ title: String, systemImage: String, tint: Color) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .font(.caption2.bold())
            .foregroundStyle(.black)
            .padding(4)
            .background(tint, in: Circle())
            .accessibilityLabel(title)
    }

    private func elapsed(at date: Date) -> some View {
        let seconds = workout.builder?.elapsedTime(at: date) ?? 0
        let duration = Duration.seconds(seconds)
        let spokenUnits: Set<Duration.UnitsFormatStyle.Unit> = isLuminanceReduced
            ? [.hours, .minutes] : [.hours, .minutes, .seconds]
        return Text(isLuminanceReduced
                    ? duration.formatted(.units(allowed: [.hours, .minutes], width: .narrow))
                    : Format.duration(seconds))
            .font(.system(.largeTitle, design: .rounded).weight(.semibold).monospacedDigit())
            .foregroundStyle(workout.phase == .paused ? AnyShapeStyle(.secondary) : AnyShapeStyle(color))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .contentTransition(.numericText(countsDown: false))
            .accessibilityLabel("Elapsed time")
            .accessibilityValue(duration.formatted(.units(allowed: spokenUnits, width: .wide)))
    }

    /// With a route: a ring that fills as the route gets done, next to the distance and what's left.
    @ViewBuilder private var distance: some View {
        let done = Text(Format.distance(km: workout.distanceKm))
            .font(.system(.title2, design: .rounded).weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        if let fraction = workout.routeFraction {
            HStack(spacing: 10) {
                ZStack {
                    Circle().stroke(color.opacity(0.25), lineWidth: 6)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(isLuminanceReduced ? nil : .easeOut(duration: 0.6), value: fraction)
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.caption2.bold().monospacedDigit())
                }
                .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 0) {
                    done
                    if let remaining = workout.remainingKm {
                        Text("\(Format.distance(km: remaining)) left")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Distance")
            .accessibilityValue(spokenProgress(fraction))
        } else {
            done
                .accessibilityLabel("Distance")
                .accessibilityValue(Self.spoken(km: workout.distanceKm))
        }
    }

    private func spokenProgress(_ fraction: Double) -> String {
        var parts = ["\(Self.spoken(km: workout.distanceKm)) done", "\(Int((fraction * 100).rounded())) percent of the route"]
        if let remaining = workout.remainingKm { parts.append("\(Self.spoken(km: remaining)) left") }
        return parts.joined(separator: ", ")
    }

    private var heartRate: some View {
        let zone = workout.heartZone
        return HStack(spacing: 6) {
            Image(systemName: "heart.fill")
                .foregroundStyle(zone.map(Self.zoneColor) ?? .red)
                .symbolEffect(.pulse, isActive: !isLuminanceReduced && workout.heartRate != nil && workout.phase == .running)
            Text(workout.heartRate.map { "\(Int($0))" } ?? "--")
                .font(.system(.title3, design: .rounded).weight(.semibold).monospacedDigit())
            Text("BPM").font(.caption2.bold()).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            ZoneBar(zone: zone, dimmed: isLuminanceReduced)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Heart rate")
        .accessibilityValue(workout.heartRate.map { "\(Int($0)) beats per minute" + (zone.map { ", zone \($0)" } ?? "") }
                            ?? "Not available")
    }

    /// Pace over the last minute or so, falling back to the average early on.
    private var pace: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(Format.pace(secondsPerKm: workout.currentPaceSecPerKm ?? workout.averagePaceSecPerKm)
                .replacingOccurrences(of: " /km", with: ""))
                .font(.system(.title3, design: .rounded).weight(.semibold).monospacedDigit())
            Text("PACE /KM").font(.caption2.bold()).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }

    /// Energy, and the average pace once the current one is showing.
    private var footer: some View {
        HStack(spacing: 4) {
            Image(systemName: "flame.fill").foregroundStyle(.orange)
            Text("\(Int(workout.activeEnergyKcal.rounded())) kcal")
            if workout.currentPaceSecPerKm != nil, let average = workout.averagePaceSecPerKm {
                Text("· avg \(Format.pace(secondsPerKm: average))")
            }
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }

    /// The last kilometre's split, for a few seconds after it's done.
    @ViewBuilder private func splitBanner(at date: Date) -> some View {
        if let split = workout.splits.last, date.timeIntervalSince(split.at) < 6, !isLuminanceReduced {
            Label("Km \(split.km) · \(Format.duration(split.seconds))", systemImage: "flag.checkered")
                .font(.footnote.bold().monospacedDigit())
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(color, in: Capsule())
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityLabel("Kilometre \(split.km) done in \(Duration.seconds(split.seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))")
        }
    }

    static func zoneColor(_ zone: Int) -> Color {
        [.blue, .green, .yellow, .orange, .red][min(max(zone, 1), 5) - 1]
    }

    static func spoken(km: Double) -> String {
        Measurement(value: km, unit: UnitLength.kilometers)
            .formatted(.measurement(width: .wide, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...2))))
    }
}

/// Five heart-rate zones as bars, the current one lit and taller.
private struct ZoneBar: View {
    let zone: Int?
    let dimmed: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...5, id: \.self) { index in
                Capsule()
                    .fill(MetricsPage.zoneColor(index).opacity(index == zone ? 1 : 0.3))
                    .frame(width: 6, height: index == zone ? 14 : 8)
            }
        }
        .animation(dimmed ? nil : .spring(duration: 0.3), value: zone)
        .accessibilityHidden(true)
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
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.red, in: Capsule())
                }
            }
            .overlay(alignment: .bottom) { progress }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(workout.route.map { "Route map, \($0.name)" } ?? "Track map")
            .accessibilityValue(summary)
    }

    /// How far along: done and left, with a bar for the route.
    private var progress: some View {
        VStack(spacing: 3) {
            HStack {
                Text(Format.distance(km: workout.distanceKm)).foregroundStyle(workout.activity.liveColor)
                Spacer()
                if let remaining = workout.remainingKm {
                    Text("\(Format.distance(km: remaining)) left").foregroundStyle(.secondary)
                }
            }
            .font(.caption2.bold().monospacedDigit())
            if let fraction = workout.routeFraction {
                ProgressView(value: fraction)
                    .tint(workout.activity.liveColor)
            }
        }
        .padding(.horizontal, 6)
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
