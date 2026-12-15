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
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("statsPeriod") private var period: StatsPeriod = .month
    @AppStorage("statsActivity") private var activityRaw = "all"
    @State private var details = StatsDetails.shared
    @State private var selectedDate: Date?
    @ScaledMetric(relativeTo: .caption2) private var dayDot: CGFloat = 30
    @ScaledMetric(relativeTo: .subheadline) private var recordIcon: CGFloat = 34
    @ScaledMetric(relativeTo: .caption2) private var habitLabelWidth: CGFloat = 40
    @ScaledMetric(relativeTo: .caption2) private var habitCellHeight: CGFloat = 24
    @ScaledMetric(relativeTo: .caption) private var routeDistanceWidth: CGFloat = 70

    private var activity: ActivityKind? { ActivityKind(rawValue: activityRaw) }
    private var noun: String { activity.map { $0 == .run ? "run" : $0 == .hike ? "hike" : "walk" } ?? "walk" }

    /// Every walk of the chosen activity, oldest first.
    private var all: [WalkFacts] {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-iwalkSampleStats") { return WalkFacts.samples }
        #endif
        return sessions.lazy.filter { activity == nil || $0.activity == activity }.map(WalkFacts.init)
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
            .settingsToolbarButton()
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
            .adaptiveSegmentedPicker()
            Picker("Activity", selection: $activityRaw) {
                Label("All", systemImage: "figure.mixed.cardio").tag("all")
                ForEach([ActivityKind.walk, .hike, .run], id: \.self) {
                    Label($0.title, systemImage: $0.systemImage).tag($0.rawValue)
                }
            }
            .adaptiveSegmentedPicker()
        }
        .padding(.top, 4)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No \(noun)s yet", systemImage: "chart.bar.xaxis")
        } description: {
            Text("Record a walk, or bring in your past walks from Settings, Sync from Health.")
        } actions: {
            Button("Open Settings") { services.showingSettings = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(.top, 40)
    }

    // MARK: Summary

    private func summary(_ now: Totals, previous: Totals?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
        // Two tiles a row; one at accessibility text sizes, so values aren't shrunk or cut.
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12),
                                 count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 12) {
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
                     change: previous.flatMap { $0.distanceKm > 0 ? change(now.duration / now.distanceKm, $0.duration / $0.distanceKm) : nil },
                     lowerIsBetter: true)
            }
        }
        if previous != nil {
            Text("Arrows compare with the same days of \(period.previousTitle). Green is better, orange is worse.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
        }
    }

    /// Percentage change from the previous period, when there's one to compare with.
    private func change(_ now: Double, _ before: Double?) -> Double? {
        guard let before, before > 0, now > 0 else { return nil }
        return (now - before) / before
    }

    private func tile(_ title: String, _ value: String, systemImage: String, change: Double?,
                      lowerIsBetter: Bool = false) -> some View {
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
                let trend = Trend(change: change)
                // Pace: a lower number is faster, so a fall is good news.
                let good = Trend(change: lowerIsBetter ? -change : change)
                Text("\(trend.arrow) \(Int(abs(change * 100).rounded()))% vs \(period.previousTitle)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(good.color)
            } else {
                Text(" ").font(.caption2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: Distance chart

    /// Which way a value moved, and its colour everywhere in Stats: green up, orange down, grey
    /// for no real change. A period still in progress has its own colour, so a half-finished
    /// week doesn't read as a drop.
    enum Trend: String, CaseIterable {
        case up, down, flat, first, current

        init(change: Double) {
            self = abs(change) < 0.02 ? .flat : change > 0 ? .up : .down
        }

        var color: Color {
            switch self {
            case .up: .green
            case .down: .orange
            case .flat, .first: .gray
            case .current: .blue
            }
        }

        var arrow: String {
            switch self {
            case .up: "▲"
            case .down: "▼"
            default: "●"
            }
        }

        func title(_ unit: String) -> String {
            switch self {
            case .up: "More than before"
            case .down: "Less than before"
            case .flat: "About the same"
            case .first: "First"
            case .current: "This \(unit) so far"
            }
        }
    }

    private struct Bar: Identifiable {
        let date: Date
        let km: Double
        /// km in the bar before (0 when nothing was walked then); nil for the first bar.
        let previousKm: Double?
        let trend: Trend
        var id: Date { date }

        var change: Double? {
            guard let previousKm, previousKm > 0 else { return nil }
            return (km - previousKm) / previousKm
        }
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
        let current = calendar.dateInterval(of: unit, for: .now)?.start
        let firstKey = sums.keys.min()
        let keys = sums.keys.sorted()
        let bars = sums.map { date, km in
            // Weeks, months and years: compared with the one just before, walked or not (a
            // week off then a walk is a rise). Days: with the previous day walked, since most
            // days have no walk and every bar would be "more than before".
            let before: Date? = unit == .day
                ? keys.last { $0 < date }
                : calendar.date(byAdding: unit, value: -1, to: date).flatMap { calendar.dateInterval(of: unit, for: $0)?.start }
            let previousKm: Double? = date == firstKey && before.map({ $0 < domainStart }) ?? true
                ? nil : before.map { sums[$0] ?? 0 }
            let trend: Trend = date == current ? .current
                : previousKm == nil ? .first
                : previousKm == 0 ? .up
                : Trend(change: (km - previousKm!) / previousKm!)
            return Bar(date: date, km: km, previousKm: previousKm, trend: trend)
        }.sorted { $0.date < $1.date }
        let unitName = unit == .day ? "day" : unit == .weekOfYear ? "week" : unit == .month ? "month" : "year"
        let trends = Trend.allCases.filter { t in bars.contains { $0.trend == t } }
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
                            .foregroundStyle(by: .value("Change", bar.trend.title(unitName)))
                            .opacity(selected == nil || selected?.date == bar.date ? 1 : 0.35)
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
                .chartForegroundStyleScale(domain: trends.map { $0.title(unitName) }, range: trends.map(\.color))
                .chartLegend(position: .bottom, alignment: .leading, spacing: 10)
                .clipped()
                .chartXSelection(value: $selectedDate)
                .frame(height: 210)
                Text(selected.map { "\(unit == .weekOfYear ? "Week of " : "")\($0.date.formatted(unit == .day || unit == .weekOfYear ? .dateTime.weekday(.wide).day().month() : unit == .month ? .dateTime.month(.wide).year() : .dateTime.year())): \(Format.distance(km: $0.km))\(changeText($0, unitName))" }
                     ?? "Total \(Format.distance(km: bars.map(\.km).reduce(0, +))). Touch a bar for its distance.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func changeText(_ bar: Bar, _ unitName: String) -> String {
        if bar.trend == .current { return ", so far" }
        guard let previous = bar.previousKm else { return "" }
        guard let change = bar.change else { return " (none the \(unitName) before)" }
        return " (\(Trend(change: change).arrow) \(Int(abs(change * 100).rounded()))% from \(Format.distance(km: previous)))"
    }

    // MARK: Streaks

    private func streaks(_ walks: [WalkFacts]) -> some View {
        let streak = StatsMath.weekStreaks(walks)
        let calendar = Calendar.current
        let week = calendar.dateInterval(of: .weekOfYear, for: .now)
        let days: [Date] = (0..<7).compactMap { offset in week.flatMap { calendar.date(byAdding: .day, value: offset, to: $0.start) } }
        var dayKm: [Date: Double] = [:]
        for w in walks where week?.contains(w.start) ?? false { dayKm[calendar.startOfDay(for: w.start), default: 0] += w.distanceKm }
        let weekPeak = max(dayKm.values.max() ?? 1, 0.1)
        return card("Streak", systemImage: "flame.fill") {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(streak.current) \(streak.current == 1 ? "week" : "weeks")")
                        .font(.title.bold())
                        .foregroundStyle(streak.current == 0 ? AnyShapeStyle(.primary) : AnyShapeStyle(StatsPalette.flame))
                    Text(streak.current == 0 ? "Go for a \(noun) this week to start a streak." : "in a row with at least one \(noun)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Best").font(.caption).foregroundStyle(.secondary)
                    Text("\(streak.longest) wk").font(.headline)
                        .foregroundStyle(streak.longest > 0 && streak.longest == streak.current ? Color.yellow : Color.primary)
                }
            }
            HStack {
                ForEach(days, id: \.self) { day in
                    let km = dayKm[day]
                    VStack(spacing: 4) {
                        Circle()
                            .fill(km.map { AnyShapeStyle(StatsPalette.heat($0 / weekPeak)) } ?? AnyShapeStyle(.fill.tertiary))
                            // Grows with the text size, but never wider than its seventh of the row.
                            .aspectRatio(1, contentMode: .fit)
                            .frame(maxWidth: dayDot)
                            .overlay {
                                if let km {
                                    Text(km < 10 ? String(format: "%.1f", km) : "\(Int(km))")
                                        .font(.caption2.weight(.bold).monospacedDigit())
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.6)
                                        .padding(2)
                                        .foregroundStyle(StatsPalette.label(on: km / weekPeak))
                                }
                            }
                            .overlay {
                                if calendar.isDateInToday(day) {
                                    Circle().stroke(Color.primary.opacity(0.6), lineWidth: 1.5).padding(-3)
                                } else if day > .now {
                                    Circle().stroke(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                }
                            }
                        Text(day.formatted(.dateTime.weekday(.narrow)))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(day.formatted(.dateTime.weekday(.wide)))
                    .accessibilityValue(km.map { Format.distance(km: $0) } ?? "None")
                }
            }
            if !dayKm.isEmpty {
                Text("This week, km per day. Brighter is further.").font(.caption).foregroundStyle(.secondary)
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
                if let longest { record("Longest", Format.distance(km: longest.distanceKm), longest,
                                        icon: "point.topleft.down.to.point.bottomright.curvepath", tint: .blue) }
                if let longestTime { record("Longest time", Format.duration(longestTime.duration), longestTime,
                                            icon: "clock.fill", tint: .purple) }
                if let fastest { record("Fastest pace", Format.pace(secondsPerKm: fastest.duration / fastest.distanceKm), fastest,
                                        icon: "hare.fill", tint: .green) }
                if let climbiest, let m = details.climb[climbiest.id], m > 0 {
                    record("Biggest climb", "\(Int(m.rounded())) m", climbiest, icon: "mountain.2.fill", tint: .brown)
                }
            }
        }
    }

    private func record(_ title: String, _ value: String, _ walk: WalkFacts, icon: String, tint: Color) -> some View {
        NavigationLink(value: walk.id) {
            AdaptiveStack(spacing: 12) {
                // The icon and chevron are decorative; at accessibility sizes the room goes to the text.
                if !typeSize.isAccessibilitySize {
                    Image(systemName: icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: recordIcon, height: recordIcon)
                        .background(tint, in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text("\(walk.title) · \(walk.start.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(value).font(.headline).monospacedDigit().foregroundStyle(tint)
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 8)
            .frame(minHeight: 44)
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
                    Text("").frame(width: habitLabelWidth)
                    ForEach(DaySlot.allCases) { slot in
                        Text(slot.title.prefix(3)).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .frame(maxWidth: .infinity)
                    }
                }
                ForEach(0..<7, id: \.self) { day in
                    HStack(spacing: 4) {
                        Text(StatsMath.weekdays[day].prefix(3))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: habitLabelWidth, alignment: .leading)
                        ForEach(DaySlot.allCases) { slot in
                            let count = grid[day][slot.rawValue]
                            let share = Double(count) / Double(peak)
                            RoundedRectangle(cornerRadius: 5)
                                .fill(count == 0 ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(StatsPalette.heat(share)))
                                .overlay {
                                    if count > 0 {
                                        Text("\(count)")
                                            .font(.caption2.weight(.bold).monospacedDigit())
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.6)
                                            .foregroundStyle(StatsPalette.label(on: share))
                                    }
                                }
                                .frame(height: habitCellHeight)
                                .frame(maxWidth: .infinity)
                                .accessibilityLabel("\(StatsMath.weekdays[day]) \(slot.title): \(count)")
                        }
                    }
                }
            }
            HStack(spacing: 6) {
                Text("Fewer").font(.caption2).foregroundStyle(.secondary)
                LinearGradient(colors: StatsPalette.stops, startPoint: .leading, endPoint: .trailing)
                    .frame(height: 8)
                    .clipShape(Capsule())
                Text("More \(noun)s").font(.caption2).foregroundStyle(.secondary)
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
                                AdaptiveStack(spacing: 10) {
                                    Circle()
                                        .fill(RouteStyle.color(RouteColors.index(of: route.id, in: routes)))
                                        .frame(width: 12, height: 12)
                                        .accessibilityHidden(true)
                                    Text(route.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text("\(stats.count)×").font(.headline).monospacedDigit()
                                    Text(Format.distance(km: stats.km))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: routeDistanceWidth, alignment: .trailing)
                                }
                                .padding(.vertical, 8)
                                .frame(minHeight: 44)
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
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage).foregroundStyle(StatsPalette.tint(for: systemImage))
            }
            .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}

/// Stats colours. A sequential scale (indigo, teal, green, yellow, like viridis) for "how much",
/// where each step is a different hue and brightness, so it reads in light and dark mode and for
/// most colour vision; one tint per card so each section is quick to find.
enum StatsPalette {
    static let stops: [Color] = [
        Color(red: 0.27, green: 0.12, blue: 0.48),   // indigo
        Color(red: 0.19, green: 0.38, blue: 0.62),   // blue
        Color(red: 0.12, green: 0.60, blue: 0.58),   // teal
        Color(red: 0.36, green: 0.78, blue: 0.38),   // green
        Color(red: 0.99, green: 0.86, blue: 0.20),   // yellow
    ]

    /// 0 = least, 1 = most.
    static func heat(_ t: Double) -> Color {
        let t = min(max(t, 0), 1) * Double(stops.count - 1)
        let i = min(Int(t), stops.count - 2)
        return stops[i].mix(with: stops[i + 1], by: t - Double(i), in: .device)
    }

    /// Text on a heat colour: white on the dark end, black on the bright end.
    static func label(on t: Double) -> Color { t > 0.6 ? .black.opacity(0.8) : .white }

    static let flame = Color.orange

    static func tint(for systemImage: String) -> Color {
        switch systemImage {
        case "chart.bar.fill": .blue
        case "flame.fill": .orange
        case "trophy.fill": .yellow
        case "calendar": .purple
        case "map", "map.fill", "globe.europe.africa.fill": .teal
        default: .green
        }
    }
}
