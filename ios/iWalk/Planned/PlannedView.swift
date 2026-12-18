import SwiftData
import SwiftUI
import iWalkCore
import iWalkStore

/// Walks scheduled from the forecast sheet: the next one with a live countdown and its forecast,
/// then the rest, then past ones marked done (a walk of that route started near the time) or missed.
struct PlannedView: View {
    @Query(sort: \PlannedWalk.start) private var plans: [PlannedWalk]
    @Query(sort: \SessionRecord.start, order: .reverse) private var sessions: [SessionRecord]
    @Query(sort: \RouteRecord.name) private var routes: [RouteRecord]
    @Environment(\.modelContext) private var context
    @Environment(PhoneSync.self) private var sync
    @State private var picking = false
    @State private var target: ForecastTarget?
    @State private var editingPlan: PlannedWalk?

    /// The walk that did a plan: one of its route, started within 3 hours of the planned time.
    private func walk(for plan: PlannedWalk) -> SessionRecord? {
        sessions.first { $0.routeId == plan.routeId && abs($0.start.timeIntervalSince(plan.start)) < 3 * 3600 }
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let now = context.date
                let upcoming = plans.filter { $0.end > now && walk(for: $0) == nil }
                let past = plans.filter { !($0.end > now && walk(for: $0) == nil) }.reversed()
                List {
                    if let next = upcoming.first {
                        Section {
                            NextPlanCard(plan: next, route: routes.first { $0.id == next.routeId },
                                         onEdit: { editingPlan = next }) { delete(next) }
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                        }
                    }
                    if upcoming.count > 1 {
                        Section("Coming up") {
                            ForEach(upcoming.dropFirst()) { plan in
                                Button {
                                    editingPlan = plan
                                } label: {
                                    PlanRow(plan: plan, status: .upcoming)
                                }
                                .foregroundStyle(.primary)
                                .accessibilityHint("Change the time or reminder")
                                .swipeActions {
                                    Button("Delete", role: .destructive) { delete(plan) }
                                    Button("Edit", systemImage: "pencil") { editingPlan = plan }.tint(.blue)
                                }
                                .contextMenu {
                                    Button("Edit", systemImage: "pencil") { editingPlan = plan }
                                    Button("Delete", systemImage: "trash", role: .destructive) { delete(plan) }
                                }
                            }
                        }
                    }
                    if !past.isEmpty {
                        Section("Past") {
                            ForEach(Array(past)) { plan in
                                PlanRow(plan: plan, status: walk(for: plan) == nil ? .missed : .done)
                                    .swipeActions { Button("Delete", role: .destructive) { delete(plan) } }
                            }
                        }
                    }
                }
                .overlay {
                    if plans.isEmpty {
                        ContentUnavailableView {
                            Label("Nothing planned", systemImage: "calendar.badge.clock")
                        } description: {
                            Text("Pick a route, find the best time in the forecast and schedule it. You'll get a countdown here and a notification before it starts.")
                        } actions: {
                            Button("Plan a walk") { picking = true }.buttonStyle(.borderedProminent)
                                .disabled(routes.isEmpty)
                        }
                    }
                }
            }
            .navigationTitle("Planned")
            .settingsToolbarButton()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Plan a walk", systemImage: "plus") { picking = true }
                        .disabled(routes.isEmpty)
                }
            }
            .sheet(isPresented: $picking) {
                RoutePicker(routes: routes) { route in
                    picking = false
                    let dto = route.dto
                    guard let start = dto.coords.first else { return }
                    target = ForecastTarget(name: route.name, activity: dto.activity, start: start,
                                            distanceKm: dto.distanceKm, durationMin: dto.durationMin, routeId: route.id)
                }
            }
            .sheet(item: $target) { ForecastSheet(target: $0) }
            .sheet(item: $editingPlan) { plan in
                ForecastSheet(target: ForecastTarget(name: plan.routeName, activity: plan.activity,
                                                     start: plan.startCoordinate, distanceKm: plan.distanceKm,
                                                     durationMin: plan.durationMin, routeId: plan.routeId),
                              editing: plan)
            }
        }
    }

    private func delete(_ plan: PlannedWalk) {
        PlanNotifications.cancel(plan.id)
        context.delete(plan)
        try? context.save()
        sync.routesChanged()
    }
}

/// The next planned walk: a big countdown with a ring that fills as it gets closer, the forecast
/// for its time, and Start when it's time.
private struct NextPlanCard: View {
    let plan: PlannedWalk
    let route: RouteRecord?
    let onEdit: () -> Void
    let onDelete: () -> Void
    @Environment(TrackingSession.self) private var tracking
    @Environment(MirroredWorkout.self) private var mirror
    @Environment(AppServices.self) private var services
    @Environment(NetworkMonitor.self) private var network
    @Environment(PhoneSync.self) private var sync
    @State private var forecast: WeatherSummary?
    @State private var confirmingDelete = false
    @State private var startingOnWatch = false
    @State private var startMessage: String?
    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 40
    @ScaledMetric(relativeTo: .title) private var ringSize: CGFloat = 92
    @Environment(\.dynamicTypeSize) private var typeSize

    private var startBusy: Bool { tracking.state != .idle || mirror.isActive || startingOnWatch }

    /// Start on the Watch when one is paired with iWalk (it records heart rate and mirrors here),
    /// with the iPhone as the other choice; otherwise just on the iPhone. The plan's activity wins
    /// over the route's, so a run planned on a walking route starts as a run.
    @ViewBuilder private func startButtons(_ dto: RouteDTO) -> some View {
        VStack(spacing: 8) {
            if sync.canStartOnWatch {
                Button {
                    startOnWatch(dto)
                } label: {
                    HStack {
                        if startingOnWatch { ProgressView() }
                        Label(startingOnWatch ? "Starting on Watch…" : "Start on Apple Watch", systemImage: "applewatch")
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(Color("NextUpCard"))
                Button {
                    startOnPhone(dto)
                } label: {
                    Label("Start on iPhone", systemImage: "iphone")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.white)
            } else {
                Button {
                    startOnPhone(dto)
                } label: {
                    Label("Start \(plan.activity.title.lowercased())", systemImage: "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(Color("NextUpCard"))
            }
            if let startMessage {
                Text(startMessage)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .controlSize(.large)
        .disabled(startBusy)
    }

    private func startOnPhone(_ dto: RouteDTO) {
        startMessage = nil
        tracking.start(route: dto, activity: plan.activity)
        startMessage = tracking.lastError
    }

    private func startOnWatch(_ dto: RouteDTO) {
        startMessage = nil
        startingOnWatch = true
        Task {
            startMessage = await services.startOnWatch(activity: plan.activity, route: dto)
            startingOnWatch = false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AdaptiveStack(spacing: 10) {
                // Decorative; at accessibility text sizes the room goes to the text.
                if !typeSize.isAccessibilitySize {
                    Image(systemName: plan.activity.systemImage)
                        .font(.body.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: iconSize, height: iconSize)
                        .background(RouteStyle.planned, in: Circle())
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Next up").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                    Text(plan.routeName).font(.title3.bold()).foregroundStyle(.white).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    Button("Change time or reminder", systemImage: "pencil", action: onEdit)
                    if let route {
                        Button("Open route", systemImage: "map") {
                            services.routesPath = [route.id]
                            services.selectedTab = .routes
                        }
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                } label: {
                    Label("More", systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(.white.opacity(0.16), in: Circle())
                        .contentShape(Circle())
                }
            }

            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left = plan.start.timeIntervalSince(ctx.date)
                AdaptiveStack(spacing: 18) {
                    CountdownRing(progress: progress(at: ctx.date), live: left <= 0)
                        .frame(width: ringSize, height: ringSize)
                    VStack(alignment: .leading, spacing: 6) {
                        if left > 0 {
                            Text("Starts in").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                            CountdownDigits(seconds: left)
                        } else {
                            Text("It's time!").font(.title.bold()).foregroundStyle(.white)
                            Text("Planned for \(plan.start.formatted(date: .omitted, time: .shortened))")
                                .font(.subheadline).foregroundStyle(.white.opacity(0.8))
                        }
                    }
                }
            }

            AdaptiveStack(spacing: 14) {
                Label(plan.start.formatted(.dateTime.weekday(.wide).hour().minute()), systemImage: "calendar")
                Label(Format.distance(km: plan.distanceKm), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                Label(Format.minutes(plan.durationMin), systemImage: "clock")
                if let playlist = plan.playlist ?? route?.playlist {
                    Label(playlist.name, systemImage: "music.note").lineLimit(1)
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.9))
            .labelStyle(CompactLabel())

            if let forecast {
                let advice = forecast.advice
                AdaptiveStack(spacing: 10) {
                    Image(systemName: forecast.symbol).symbolRenderingMode(.multicolor).font(.title2)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(forecast.condition.title) · \(forecast.temperatureText)"
                             + (forecast.rainChance.map { " · \(Int($0))% rain" } ?? ""))
                            .font(.subheadline.weight(.semibold))
                        Text(advice.text).font(.caption).opacity(0.85)
                    }
                    .foregroundStyle(.white)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            }

            // Always there, so the next walk can be started on the Watch (or iPhone) early too.
            if let route {
                startButtons(route.dto)
            }
        }
        .padding(18)
        .background {
            // Adaptive asset colour (darker in Dark Mode); white text stays above 4.5:1 on both.
            RoundedRectangle(cornerRadius: 24)
                .fill(Color("NextUpCard"))
        }
        .padding(.vertical, 4)
        .task(id: "\(plan.id)-\(network.isOnline)") {
            guard network.isOnline, plan.start.timeIntervalSinceNow < 7 * 86400 else { return }
            if let hours = try? await WeatherService.shared.forecast(at: plan.startCoordinate) {
                forecast = WeatherSummary(Weather.window(hours, start: plan.start, minutes: plan.durationMin))
            }
        }
        .confirmationDialog("Delete this planned \(plan.activity.title.lowercased())?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive, action: onDelete)
        }
    }

    /// How far from "planned" to "now": the ring fills over the last day (or since it was planned,
    /// if that was more recent).
    private func progress(at now: Date) -> Double {
        let from = max(plan.createdAt, plan.start.addingTimeInterval(-86400))
        let span = plan.start.timeIntervalSince(from)
        guard span > 0 else { return 1 }
        return min(max(now.timeIntervalSince(from) / span, 0), 1)
    }
}

private struct CountdownRing: View {
    let progress: Double
    let live: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: 10)
                .accessibilityHidden(true)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.yellow,
                        style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: progress)
            Image(systemName: live ? "figure.walk.motion" : "hourglass")
                .font(.title.weight(.semibold))
                .foregroundStyle(.white)
                .symbolEffect(.pulse, isActive: live && !reduceMotion)
        }
    }
}

/// Days, hours, minutes and seconds in tiles; days only when there are any.
private struct CountdownDigits: View {
    let seconds: TimeInterval
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var tileWidth: CGFloat = 42

    var body: some View {
        let s = Int(seconds)
        let parts: [(Int, String)] = (s >= 86400 ? [(s / 86400, "d")] : []) + [((s % 86400) / 3600, "h"), ((s % 3600) / 60, "m"), (s % 60, "s")]
        // Wraps to two rows at large text sizes instead of overflowing the card.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) { tiles(parts) }
            Grid(horizontalSpacing: 5, verticalSpacing: 5) {
                GridRow { tiles(Array(parts.prefix(2))) }
                GridRow { tiles(Array(parts.dropFirst(2))) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide)))
    }

    @ViewBuilder private func tiles(_ parts: [(Int, String)]) -> some View {
        ForEach(parts, id: \.1) { value, unit in
            VStack(spacing: 0) {
                Text(String(format: "%02d", value))
                    .font(.system(.title, design: .rounded, weight: .bold).monospacedDigit())
                    .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                    .animation(reduceMotion ? nil : .snappy, value: value)
                Text(unit).font(.caption2.weight(.semibold)).opacity(0.7)
            }
            .foregroundStyle(.white)
            .frame(minWidth: tileWidth)
            .padding(.vertical, 5)
            .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

private struct PlanRow: View {
    enum Status { case upcoming, done, missed }
    let plan: PlannedWalk
    let status: Status
    @ScaledMetric(relativeTo: .headline) private var iconSize: CGFloat = 34

    var body: some View {
        AdaptiveStack(spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: iconSize, height: iconSize)
                .background(color, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(plan.routeName).font(.headline).lineLimit(2)
                Text("\(plan.start.formatted(.dateTime.weekday(.abbreviated).day().month().hour().minute())) · \(Format.distance(km: plan.distanceKm))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let playlist = plan.playlist {
                    Label(playlist.name, systemImage: "music.note")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .labelStyle(CompactLabel())
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(trailing)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
        }
    }

    private var icon: String {
        switch status {
        case .upcoming: plan.activity.systemImage
        case .done: "checkmark"
        case .missed: "xmark"
        }
    }

    private var color: Color {
        switch status {
        case .upcoming: .blue
        case .done: .green
        case .missed: .orange
        }
    }

    private var trailing: String {
        switch status {
        case .upcoming:
            let left = plan.start.timeIntervalSinceNow
            return left >= 86400 ? "in \(Int(left / 86400))d \(Int(left.truncatingRemainder(dividingBy: 86400) / 3600))h"
                : left >= 3600 ? "in \(Int(left / 3600))h \(Int(left.truncatingRemainder(dividingBy: 3600) / 60))m"
                : "in \(max(1, Int(left / 60)))m"
        case .done: return "Done"
        case .missed: return "Missed"
        }
    }
}

private struct RoutePicker: View {
    let routes: [RouteRecord]
    let onPick: (RouteRecord) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(routes) { route in
                Button {
                    onPick(route)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: route.dto.activity.systemImage)
                            .foregroundStyle(RouteStyle.color(RouteColors.index(of: route.id, in: routes)))
                            .frame(minWidth: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(route.name).font(.headline)
                            Text("\(Format.distance(km: route.distanceKm)) · \(Format.minutes(route.durationMin))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
            .navigationTitle("Which route?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
