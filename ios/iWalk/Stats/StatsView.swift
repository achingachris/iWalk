import Charts
import MapKit
import SwiftData
import SwiftUI
import iWalkCore
import iWalkStore

/// Totals, trends, streaks, records and habits from every walk in iWalk (recorded here or on the
/// Watch, or imported from Health).
struct StatsView: View {
    @Query(sort: \SessionRecord.start) private var sessions: [SessionRecord]
    @Query private var routes: [RouteRecord]
    @Environment(AppServices.self) private var services
    @AppStorage("statsPeriod") private var period: StatsPeriod = .month
    @AppStorage("statsActivity") private var activityRaw = "all"
    @State private var details = StatsDetails.shared
    @State private var selectedDate: Date?

    private var activity: ActivityKind? { ActivityKind(rawValue: activityRaw) }
    private var noun: String { activity.map { $0 == .run ? "run" : $0 == .hike ? "hike" : "walk" } ?? "walk" }

    /// Every walk of the chosen activity, oldest first.
    private var all: [WalkFacts] {
        sessions.lazy.filter { activity == nil || $0.activity == activity }.map(WalkFacts.init)
    }

    var body: some View {
        NavigationStack {
            let walks = all
            let range = period.interval()
            let inPeriod = range.map { r in walks.filter { r.contains($0.start) } } ?? walks
            let previous = period.previousInterval().map { r in walks.filter { r.contains($0.start) } }
            ScrollView {
                VStack(spacing: 16) {
                    filters
                    if walks.isEmpty {
                        emptyState
                    } else {
                        summary(Totals(inPeriod, climb: details.climb),
                                previous: previous.map { Totals($0, climb: details.climb) })
                        distanceChart(inPeriod, range: range ?? DateInterval(start: walks[0].start, end: .now))
                        streaks(walks)
                        records(walks)
                        habits(walks)
                        topRoutes(walks)
                        everywhere(inPeriod.isEmpty ? walks : inPeriod)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Stats")
            .navigationDestination(for: UUID.self) { id in
                if let session = sessions.first(where: { $0.id == id }) {
                    SessionDetailView(session: session)
                }
            }
            .task(id: sessions.count) { details.load(sessions) }
        }
    }

    // MARK: Filters

    private var filters: some View {
        VStack(spacing: 10) {
            Picker("Period", selection: $period) {
                ForEach(StatsPeriod.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("All", systemImage: "figure.mixed.cardio", tag: "all")
                    ForEach([ActivityKind.walk, .hike, .run], id: \.self) {
                        chip($0.title, systemImage: $0.systemImage, tag: $0.rawValue)
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private func chip(_ title: String, systemImage: String, tag: String) -> some View {
        Button { activityRaw = tag } label: {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(activityRaw == tag ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                .foregroundStyle(activityRaw == tag ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No \(noun)s yet", systemImage: "chart.bar.xaxis")
        } description: {
            Text("Record a walk, or bring in your past walks from Settings, Sync from Health.")
        } actions: {
            Button("Open Settings") { services.selectedTab = .settings }
                .buttonStyle(.borderedProminent)
        }
        .padding(.top, 40)
    }

    // MARK: Summary

    private func summary(_ now: Totals, previous: Totals?) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            tile("Distance", Format.distance(km: now.distanceKm), systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                 change: change(now.distanceKm, previous?.distanceKm))
            tile("Time", Format.minutes(now.duration / 60), systemImage: "clock",
                 change: change(now.duration, previous?.duration))
            tile(now.count == 1 ? noun.capitalized : "\(noun.capitalized)s", "\(now.count)", systemImage: "figure.walk",
                 change: change(Double(now.count), previous.map { Double($0.count) }))
            tile("Climb", "\(Int(now.climbM.rounded())) m", systemImage: "mountain.2",
                 change: change(now.climbM, previous?.climbM))
            if now.kcal > 0 {
                tile("Calories", "\(Int(now.kcal.rounded()))", systemImage: "flame",
                     change: change(now.kcal, previous?.kcal))
            }
            if now.distanceKm > 0 {
                tile("Avg pace", Format.pace(secondsPerKm: now.duration / now.distanceKm), systemImage: "speedometer",
                     change: nil)
            }
        }
    }

    /// Percentage change from the previous period, when there's one to compare with.
    private func change(_ now: Double, _ before: Double?) -> Double? {
        guard let before, before > 0, now > 0 else { return nil }
        return (now - before) / before
    }

    private func tile(_ title: String, _ value: String, systemImage: String, change: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .labelStyle(CompactLabel())
            Text(value)
                .font(.title2.weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let change {
                let up = change >= 0
                Text("\(up ? "▲" : "▼") \(Int(abs(change * 100).rounded()))% vs \(period.previousTitle)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(up ? .green : .orange)
            } else {
                Text(" ").font(.caption2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: Distance chart

    private struct Bar: Identifiable {
        let date: Date
        let km: Double
        var id: Date { date }
    }

    private func distanceChart(_ walks: [WalkFacts], range: DateInterval) -> some View {
        let unit = period.bucket(spanning: range.duration / 86_400)
        let calendar = Calendar.current
        // Whole bars only: from the start of the first bar to the end of the last.
        let domainStart = calendar.dateInterval(of: unit, for: range.start)?.start ?? range.start
        let domainEnd = calendar.dateInterval(of: unit, for: range.end)?.end ?? range.end
        var sums: [Date: Double] = [:]
        for w in walks {
            guard let key = calendar.dateInterval(of: unit, for: w.start)?.start else { continue }
            sums[key, default: 0] += w.distanceKm
        }
        let bars = sums.map { Bar(date: $0.key, km: $0.value) }.sorted { $0.date < $1.date }
        let average = bars.isEmpty ? 0 : bars.map(\.km).reduce(0, +) / Double(bars.count)
        let selected = selectedDate.flatMap { d in bars.first { calendar.isDate($0.date, equalTo: d, toGranularity: unit) } }

        return card("Distance", systemImage: "chart.bar.fill") {
            if bars.isEmpty {
                Text("No \(noun)s in this \(period.title.lowercased()) yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart {
                    ForEach(bars) { bar in
                        BarMark(x: .value("Date", bar.date, unit: unit), y: .value("km", bar.km))
                            .foregroundStyle(selected == nil || selected?.date == bar.date ? RouteStyle.walked : RouteStyle.walked.opacity(0.35))
                            .cornerRadius(4)
                    }
                    if bars.count > 1 {
                        RuleMark(y: .value("Average", average))
                            .foregroundStyle(.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .annotation(position: .top, alignment: .leading) {
                                Text("avg \(Format.distance(km: average))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .chartXScale(domain: domainStart...domainEnd)
                .clipped()
                .chartXSelection(value: $selectedDate)
                .frame(height: 180)
                Text(selected.map { "\(unit == .weekOfYear ? "Week of " : "")\($0.date.formatted(unit == .day || unit == .weekOfYear ? .dateTime.weekday(.wide).day().month() : unit == .month ? .dateTime.month(.wide).year() : .dateTime.year())): \(Format.distance(km: $0.km))" }
                     ?? "Total \(Format.distance(km: bars.map(\.km).reduce(0, +))). Touch a bar for its distance.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Streaks

    private func streaks(_ walks: [WalkFacts]) -> some View {
        let streak = StatsMath.weekStreaks(walks)
        let calendar = Calendar.current
        let week = calendar.dateInterval(of: .weekOfYear, for: .now)
        let days: [Date] = (0..<7).compactMap { offset in week.flatMap { calendar.date(byAdding: .day, value: offset, to: $0.start) } }
        let active = Set(walks.filter { week?.contains($0.start) ?? false }.map { calendar.startOfDay(for: $0.start) })
        return card("Streak", systemImage: "flame.fill") {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(streak.current) \(streak.current == 1 ? "week" : "weeks")")
                        .font(.title.bold())
                    Text(streak.current == 0 ? "Go for a \(noun) this week to start a streak." : "in a row with at least one \(noun)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Best").font(.caption).foregroundStyle(.secondary)
                    Text("\(streak.longest) wk").font(.headline)
                }
            }
            HStack {
                ForEach(days, id: \.self) { day in
                    VStack(spacing: 4) {
                        Circle()
                            .fill(active.contains(day) ? RouteStyle.walked : Color(.tertiarySystemFill))
                            .frame(width: 26, height: 26)
                            .overlay {
                                if calendar.isDateInToday(day) {
                                    Circle().stroke(Color.primary.opacity(0.5), lineWidth: 1.5)
                                }
                            }
                        Text(day.formatted(.dateTime.weekday(.narrow)))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    // MARK: Records

    private func records(_ walks: [WalkFacts]) -> some View {
        let longest = walks.max { $0.distanceKm < $1.distanceKm }
        let longestTime = walks.max { $0.duration < $1.duration }
        let paced = walks.filter { $0.distanceKm >= 1 }
        let fastest = paced.min { $0.duration / $0.distanceKm < $1.duration / $1.distanceKm }
        let climbiest = walks.max { (details.climb[$0.id] ?? 0) < (details.climb[$1.id] ?? 0) }
        return card("Records", systemImage: "trophy.fill") {
            VStack(spacing: 0) {
                if let longest { record("Longest", Format.distance(km: longest.distanceKm), longest) }
                if let longestTime { record("Longest time", Format.duration(longestTime.duration), longestTime) }
                if let fastest { record("Fastest pace", Format.pace(secondsPerKm: fastest.duration / fastest.distanceKm), fastest) }
                if let climbiest, let m = details.climb[climbiest.id], m > 0 {
                    record("Biggest climb", "\(Int(m.rounded())) m", climbiest)
                }
            }
        }
    }

    private func record(_ title: String, _ value: String, _ walk: WalkFacts) -> some View {
        NavigationLink(value: walk.id) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text("\(walk.title) · \(walk.start.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(value).font(.headline).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Habits

    private func habits(_ walks: [WalkFacts]) -> some View {
        let grid = StatsMath.habits(walks)
        let peak = max(1, grid.joined().max() ?? 1)
        return card("When you \(noun)", systemImage: "calendar") {
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    Text("").frame(width: 40)
                    ForEach(DaySlot.allCases) { slot in
                        Text(slot.title.prefix(3)).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                }
                ForEach(0..<7, id: \.self) { day in
                    HStack(spacing: 4) {
                        Text(StatsMath.weekdays[day].prefix(3))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .leading)
                        ForEach(DaySlot.allCases) { slot in
                            let count = grid[day][slot.rawValue]
                            RoundedRectangle(cornerRadius: 4)
                                .fill(count == 0 ? Color(.tertiarySystemFill)
                                                 : RouteStyle.walked.opacity(0.25 + 0.75 * Double(count) / Double(peak)))
                                .frame(height: 22)
                                .frame(maxWidth: .infinity)
                                .accessibilityLabel("\(StatsMath.weekdays[day]) \(slot.title): \(count)")
                        }
                    }
                }
            }
            if let insight = StatsMath.habitInsight(grid, activity: noun) {
                Text(insight).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Routes

    private func topRoutes(_ walks: [WalkFacts]) -> some View {
        var counts: [UUID: (count: Int, km: Double)] = [:]
        for w in walks { if let id = w.routeId { counts[id, default: (0, 0)].count += 1; counts[id]!.km += w.distanceKm } }
        let top = counts.sorted { $0.value.count > $1.value.count }.prefix(5)
            .compactMap { entry in routes.first { $0.id == entry.key }.map { ($0, entry.value) } }
        return Group {
            if !top.isEmpty {
                card("Most walked routes", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                    VStack(spacing: 0) {
                        ForEach(top, id: \.0.id) { route, stats in
                            Button {
                                services.routesPath = [route.id]
                                services.selectedTab = .routes
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(RouteStyle.color(RouteColors.index(of: route.id, in: routes)))
                                        .frame(width: 12, height: 12)
                                    Text(route.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Spacer()
                                    Text("\(stats.count)×").font(.headline).monospacedDigit()
                                    Text(Format.distance(km: stats.km))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 70, alignment: .trailing)
                                }
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: Map

    /// Every walk's path on one map, centred on where the latest walk was (walks far away,
    /// such as on a trip, are counted but not squeezed into the view).
    private func everywhere(_ walks: [WalkFacts]) -> some View {
        let loaded = walks.compactMap { w in details.paths[w.id].map { (w.id, $0) } }.filter { $0.1.count > 1 }
        let anchor = loaded.last?.1.first
        let nearby = loaded.filter { pair in
            guard let anchor, let first = pair.1.first else { return true }
            return Geo.distance(anchor, first) < 50_000
        }
        let rect = RouteStyle.fittedRect(nearby.flatMap(\.1), padding: 0.1)
        return card("Everywhere you've been", systemImage: "map") {
            if let rect {
                Map(initialPosition: .rect(rect), interactionModes: [.pan, .zoom]) {
                    ForEach(nearby, id: \.0) { _, path in
                        RouteLine(coords: path.map(\.clCoordinate), color: RouteStyle.walked, width: 3, opacity: 0.85)
                    }
                }
                .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .id(rect.origin.x + rect.size.width)
                let away = loaded.count - nearby.count
                Text("\(nearby.count) \(noun)s shown\(away > 0 ? ", \(away) elsewhere" : "").")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
    }

    // MARK: Card

    private func card<Content: View>(_ title: String, systemImage: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}
