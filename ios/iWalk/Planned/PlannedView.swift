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
    @State private var picking = false
    @State private var target: ForecastTarget?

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
                            NextPlanCard(plan: next, route: routes.first { $0.id == next.routeId }) { delete(next) }
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                        }
                    }
                    if upcoming.count > 1 {
                        Section("Coming up") {
                            ForEach(upcoming.dropFirst()) { plan in
                                PlanRow(plan: plan, status: .upcoming)
                                    .swipeActions { Button("Delete", role: .destructive) { delete(plan) } }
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
        }
    }

    private func delete(_ plan: PlannedWalk) {
        PlanNotifications.cancel(plan.id)
        context.delete(plan)
        try? context.save()
    }
}

/// The next planned walk: a big countdown with a ring that fills as it gets closer, the forecast
/// for its time, and Start when it's time.
private struct NextPlanCard: View {
    let plan: PlannedWalk
    let route: RouteRecord?
    let onDelete: () -> Void
    @Environment(TrackingSession.self) private var tracking
    @Environment(MirroredWorkout.self) private var mirror
    @Environment(AppServices.self) private var services
    @Environment(NetworkMonitor.self) private var network
    @State private var forecast: WeatherSummary?
    @State private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: plan.activity.systemImage)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(RouteStyle.planned, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Next up").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                    Text(plan.routeName).font(.title3.bold()).foregroundStyle(.white).lineLimit(1)
                }
                Spacer()
                Menu {
                    if let route {
                        Button("Open route", systemImage: "map") {
                            services.routesPath = [route.id]
                            services.selectedTab = .routes
                        }
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                } label: {
                    Image(systemName: "ellipsis.circle.fill").font(.title2).foregroundStyle(.white.opacity(0.85))
                }
            }

            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left = plan.start.timeIntervalSince(ctx.date)
                HStack(spacing: 18) {
                    CountdownRing(progress: progress(at: ctx.date), live: left <= 0)
                        .frame(width: 92, height: 92)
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

            HStack(spacing: 14) {
                Label(plan.start.formatted(.dateTime.weekday(.wide).hour().minute()), systemImage: "calendar")
                Label(Format.distance(km: plan.distanceKm), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                Label(Format.minutes(plan.durationMin), systemImage: "clock")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.9))
            .labelStyle(CompactLabel())

            if let forecast {
                let advice = forecast.advice
                HStack(spacing: 10) {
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

            if let route, plan.start.timeIntervalSinceNow < 3600 {
                Button {
                    tracking.start(route: route.dto, activity: route.dto.activity)
                } label: {
                    Label("Start \(plan.activity.title.lowercased())", systemImage: "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(RouteStyle.planned)
                .disabled(tracking.state != .idle || mirror.isActive)
            }
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 24)
                .fill(Color(red: 0.10, green: 0.36, blue: 0.90))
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

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: 10)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.yellow,
                        style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.6), value: progress)
            Image(systemName: live ? "figure.walk.motion" : "hourglass")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white)
                .symbolEffect(.pulse, isActive: live)
        }
    }
}

/// Days, hours, minutes and seconds in tiles; days only when there are any.
private struct CountdownDigits: View {
    let seconds: TimeInterval

    var body: some View {
        let s = Int(seconds)
        let parts: [(Int, String)] = (s >= 86400 ? [(s / 86400, "d")] : []) + [((s % 86400) / 3600, "h"), ((s % 3600) / 60, "m"), (s % 60, "s")]
        HStack(spacing: 5) {
            ForEach(parts, id: \.1) { value, unit in
                VStack(spacing: 0) {
                    Text(String(format: "%02d", value))
                        .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.snappy, value: value)
                    Text(unit).font(.caption2.weight(.semibold)).opacity(0.7)
                }
                .foregroundStyle(.white)
                .frame(minWidth: 42)
                .padding(.vertical, 5)
                .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide)))
    }
}

private struct PlanRow: View {
    enum Status { case upcoming, done, missed }
    let plan: PlannedWalk
    let status: Status

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(color, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(plan.routeName).font(.headline).lineLimit(1)
                Text("\(plan.start.formatted(.dateTime.weekday(.abbreviated).day().month().hour().minute())) · \(Format.distance(km: plan.distanceKm))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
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
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(route.name).font(.headline)
                            Text("\(Format.distance(km: route.distanceKm)) · \(Format.minutes(route.durationMin))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("Which route?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
