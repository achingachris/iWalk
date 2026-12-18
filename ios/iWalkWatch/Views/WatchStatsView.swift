import SwiftUI
import iWalkCore

/// Which stretch of time Stats sums: the current day, week, month or year, or a past month.
enum StatsRange: Hashable, Identifiable, RawRepresentable {
    case today, week, month, year
    /// A finished month, by its first moment.
    case pastMonth(Date)

    static let current: [StatsRange] = [.today, .week, .month, .year]

    init?(rawValue: String) {
        switch rawValue {
        case "today": self = .today
        case "week": self = .week
        case "month": self = .month
        case "year": self = .year
        default:
            guard rawValue.hasPrefix("m:"), let seconds = Double(rawValue.dropFirst(2)) else { return nil }
            self = .pastMonth(Date(timeIntervalSince1970: seconds))
        }
    }

    var rawValue: String {
        switch self {
        case .today: "today"
        case .week: "week"
        case .month: "month"
        case .year: "year"
        case .pastMonth(let start): "m:\(Int(start.timeIntervalSince1970))"
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "Today"
        case .week: "This Week"
        case .month: "This Month"
        case .year: "This Year"
        case .pastMonth(let start): start.formatted(.dateTime.month(.wide).year())
        }
    }

    private var component: Calendar.Component {
        switch self {
        case .today: .day
        case .week: .weekOfYear
        case .month, .pastMonth: .month
        case .year: .year
        }
    }

    func interval(now: Date, calendar: Calendar) -> DateInterval? {
        if case .pastMonth(let start) = self { return calendar.dateInterval(of: .month, for: start) }
        return calendar.dateInterval(of: component, for: now)
    }

    /// As on the iPhone's Stats tab: the previous period up to the same point (on the 15th, the 1st
    /// to the 15th of last month), so half a month isn't compared with a whole one. A past month
    /// is compared with the whole month before it.
    func previousInterval(now: Date, calendar: Calendar) -> DateInterval? {
        guard let current = interval(now: now, calendar: calendar),
              let earlier = calendar.date(byAdding: component, value: -1, to: current.start),
              let previous = calendar.dateInterval(of: component, for: earlier) else { return nil }
        if case .pastMonth = self { return previous }
        let sameDay = calendar.date(byAdding: component, value: -1, to: now)
            ?? previous.start.addingTimeInterval(now.timeIntervalSince(current.start))
        return DateInterval(start: previous.start, end: min(previous.end, max(previous.start, sameDay)))
    }

    /// "vs last week" and so on.
    var previousTitle: String {
        switch self {
        case .today: "yesterday"
        case .week: "last week"
        case .month: "last month"
        case .year: "last year"
        case .pastMonth(let start):
            (Calendar.current.date(byAdding: .month, value: -1, to: start) ?? start).formatted(.dateTime.month(.wide))
        }
    }

    var comparisonNote: String {
        if case .pastMonth = self { return "Compared with all of \(previousTitle)." }
        return "Compared with the same point \(previousTitle)."
    }
}

/// The Watch's stats for one period and activity: the iPhone's latest snapshot plus the walks
/// recorded here that it doesn't count yet. Sums the same way as the iPhone's Stats tab: walks by
/// start time, time as end minus start, the same comparison periods and the same week streak.
struct WatchStats {
    struct Totals {
        var distanceKm = 0.0
        var duration: TimeInterval = 0
        var count = 0

        var pace: Double? { distanceKm > 0 ? duration / distanceKm : nil }

        init(_ walks: [WalkEntry], in interval: DateInterval?) {
            guard let interval else { return }
            for w in walks where interval.contains(w.start) {
                distanceKm += w.distanceKm
                duration += w.duration
                count += 1
            }
        }
    }

    let current: Totals
    /// The previous period, nil when the Watch doesn't have walks that far back.
    let previous: Totals?
    let streak: (current: Int, longest: Int)
    let recent: [WalkSummary]
    /// Earlier months with a walk, newest first, for the period picker.
    let months: [Date]
    /// Walks from this Watch that the iPhone's stats don't include yet.
    let pendingCount: Int
    let updatedAt: Date?
    /// The period starts before the oldest walk the Watch was sent.
    let isPartial: Bool
    let isEmpty: Bool

    init(entries: [WalkEntry], weeks: [ActivityKind: Set<Date>], named: [WalkSummary], local: [WalkSummary],
         dataSince: Date?, updatedAt: Date?, range: StatsRange, activity: ActivityKind?,
         now: Date = .now, calendar: Calendar = .current) {
        let counted = Set(named.map(\.id))
        let pending = local.filter { !counted.contains($0.id) }
        let everything = entries + pending.map(WalkEntry.init)
        let walks = everything.filter { activity == nil || $0.activity == activity }

        let interval = range.interval(now: now, calendar: calendar)
        current = Totals(walks, in: interval)
        if let since = dataSince, let earlier = range.previousInterval(now: now, calendar: calendar), earlier.start >= since {
            previous = Totals(walks, in: earlier)
        } else {
            previous = nil
        }
        isPartial = dataSince.map { since in interval.map { $0.start < since } ?? false } ?? false

        // Week starts again in this calendar, in case it starts the week on another day.
        var weekSet = Set<Date>()
        for (kind, starts) in weeks where activity == nil || kind == activity {
            weekSet.formUnion(starts.compactMap { WalkStats.weekStart(of: $0, calendar: calendar) })
        }
        for w in pending where activity == nil || w.activity == activity {
            if let week = WalkStats.weekStart(of: w.start, calendar: calendar) { weekSet.insert(week) }
        }
        streak = WalkStats.weekStreaks(weeks: weekSet, now: now, calendar: calendar)

        recent = Array((named + pending).filter { activity == nil || $0.activity == activity }
            .sorted { $0.start > $1.start }.prefix(WalkStats.recentCount))

        let thisMonth = calendar.dateInterval(of: .month, for: now)?.start ?? now
        months = Set(everything.compactMap { calendar.dateInterval(of: .month, for: $0.start)?.start })
            .filter { $0 < thisMonth && $0 >= (dataSince ?? .distantPast) }
            .sorted(by: >)
        pendingCount = pending.count
        self.updatedAt = updatedAt
        isEmpty = everything.isEmpty
    }

    init(sync: WatchSync, range: StatsRange, activity: ActivityKind? = nil) {
        #if DEBUG
        if let samples = Self.samples {
            self.init(entries: Self.sampleEntries, weeks: Self.sampleWeeks, named: samples.walks, local: [],
                      dataSince: samples.historySince, updatedAt: samples.computedAt, range: range, activity: activity)
            return
        }
        #endif
        self.init(entries: sync.statsEntries, weeks: sync.statsWeeks, named: sync.stats?.walks ?? [],
                  local: sync.localWalks.map(\.walk), dataSince: sync.stats?.historySince,
                  updatedAt: sync.stats?.computedAt, range: range, activity: activity)
    }

    #if DEBUG
    /// Launch with -iwalkSampleStats for a year of made-up walks: the same ones the iPhone's Stats
    /// tab shows with that argument (same seed and steps), so the two can be compared side by side.
    /// The `iwalkSampleStats` default works too, for a simulator launched without arguments.
    static let samples: StatsSnapshot? = {
        guard ProcessInfo.processInfo.arguments.contains("-iwalkSampleStats")
                || UserDefaults.standard.bool(forKey: "iwalkSampleStats") else { return nil }
        var seed: UInt64 = 42
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(1 << 31)
        }
        var walks: [WalkSummary] = []
        let today = Calendar.current.startOfDay(for: .now)
        for day in stride(from: 365, through: 0, by: -1) where next() < 0.45 {
            let date = Calendar.current.date(byAdding: .day, value: -day, to: today)!.addingTimeInterval((6 + next() * 12) * 3600)
            guard date < .now else { continue }
            let km = 1.5 + next() * 7
            walks.append(WalkSummary(id: UUID(), title: "Sample walk", activity: .walk, start: date,
                                     end: date.addingTimeInterval(km * 720), distanceKm: km))
        }
        // Through the same packing as the real thing.
        return try? StatsSnapshot(encoded: StatsSnapshot(walks: walks).encoded())
    }()
    static let sampleEntries = samples?.entries ?? []
    static let sampleWeeks = samples?.weekStarts ?? [:]
    #endif
}

/// Totals for a period and activity picked at the top, how they compare with the period before,
/// the streak and the latest walks. Styled like the live workout page: activity colours, rounded
/// monospaced numbers.
struct WatchStatsView: View {
    @Environment(WatchSync.self) private var sync
    @AppStorage("watchStatsRange") private var rangeRaw = StatsRange.week.rawValue
    @AppStorage("watchStatsActivity") private var activityRaw = "all"

    var body: some View {
        let range = StatsRange(rawValue: rangeRaw) ?? .week
        let activity = ActivityKind(rawValue: activityRaw)
        let stats = WatchStats(sync: sync, range: range, activity: activity)
        let accent = activity?.liveColor ?? ActivityKind.walk.liveColor
        let noun = activity.map { $0.title.lowercased() } ?? "walk"
        List {
            if stats.isEmpty {
                ContentUnavailableView {
                    Label("No Stats Yet", systemImage: "chart.bar.xaxis")
                } description: {
                    Text("Record a walk, or open iWalk on your iPhone to bring your stats here.")
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    rangePicker(stats, selected: range)
                    activityPicker
                }
                Section {
                    PeriodRow(title: range.title, totals: stats.current, noun: noun,
                              systemImage: activity?.systemImage ?? "figure.walk", accent: accent)
                } footer: {
                    if stats.isPartial {
                        Text("Only walks since \(sync.stats?.historySince.formatted(date: .abbreviated, time: .omitted) ?? "") are on this Watch.")
                    }
                }
                comparison(stats, range: range, noun: noun)
                Section {
                    StreakRow(current: stats.streak.current, longest: stats.streak.longest, noun: noun)
                }
                Section {
                    if stats.recent.isEmpty {
                        Text("No \(noun)s yet.").foregroundStyle(.secondary)
                    }
                    ForEach(stats.recent) { RecentRow(walk: $0) }
                } header: {
                    Text("Latest")
                } footer: {
                    footer(stats)
                }
            }
        }
        .navigationTitle("Stats")
        .containerBackground(accent.gradient, for: .navigation)
    }

    private func rangePicker(_ stats: WatchStats, selected: StatsRange) -> some View {
        // The picked month stays listed even once it is older than what the phone sends.
        var months = stats.months
        if case .pastMonth(let start) = selected, !months.contains(start) { months.insert(start, at: 0) }
        return Picker(selection: $rangeRaw) {
            ForEach(StatsRange.current) { Text($0.title).tag($0.rawValue) }
            if !months.isEmpty {
                Section("Earlier Months") {
                    ForEach(months, id: \.self) { start in
                        Text(StatsRange.pastMonth(start).title).tag(StatsRange.pastMonth(start).rawValue)
                    }
                }
            }
        } label: {
            Label("Period", systemImage: "calendar")
        }
    }

    private var activityPicker: some View {
        Picker(selection: $activityRaw) {
            Label("All", systemImage: "figure.mixed.cardio").tag("all")
            ForEach(ActivityKind.allCases) { kind in
                Label(kind.title, systemImage: kind.systemImage).tag(kind.rawValue)
            }
        } label: {
            Label("Activity", systemImage: "line.3.horizontal.decrease.circle")
        }
    }

    @ViewBuilder
    private func comparison(_ stats: WatchStats, range: StatsRange, noun: String) -> some View {
        let now = stats.current
        if let before = stats.previous, now.count == 0, before.count == 0 {
            Section {
                Text("No \(noun)s in either period.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("vs \(range.previousTitle.capitalizedFirst)")
            }
        } else if let before = stats.previous {
            Section {
                CompareRow(title: "Distance", value: Format.distance(km: now.distanceKm),
                           was: Format.distance(km: before.distanceKm),
                           spokenValue: Spoken.distance(km: now.distanceKm), spokenWas: Spoken.distance(km: before.distanceKm),
                           change: Self.change(now.distanceKm, before.distanceKm))
                CompareRow(title: "Time", value: Format.minutes(now.duration / 60), was: Format.minutes(before.duration / 60),
                           spokenValue: Spoken.duration(now.duration), spokenWas: Spoken.duration(before.duration),
                           change: Self.change(now.duration, before.duration))
                CompareRow(title: "\(noun.capitalized)s", value: "\(now.count)", was: "\(before.count)",
                           spokenValue: Spoken.count(now.count, noun), spokenWas: Spoken.count(before.count, noun),
                           change: Self.change(Double(now.count), Double(before.count)))
                CompareRow(title: "Avg Pace", value: Self.pace(now.pace), was: Self.pace(before.pace),
                           spokenValue: Spoken.pace(now.pace), spokenWas: Spoken.pace(before.pace),
                           change: now.pace.flatMap { n in before.pace.flatMap { Self.change(n, $0) } },
                           lowerIsBetter: true)
            } header: {
                Text("vs \(range.previousTitle.capitalizedFirst)")
            } footer: {
                Text("\(range.comparisonNote) Green is better, orange is worse.")
            }
        } else {
            Section {
                Text("Not enough earlier walks on this Watch to compare with \(range.previousTitle).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("vs \(range.previousTitle.capitalizedFirst)")
            }
        }
    }

    /// Percentage change from the previous period, as on the iPhone: only when both have something.
    static func change(_ now: Double, _ before: Double) -> Double? {
        guard before > 0, now > 0 else { return nil }
        return (now - before) / before
    }

    static func pace(_ secondsPerKm: Double?) -> String {
        secondsPerKm == nil ? "--" : Format.pace(secondsPerKm: secondsPerKm)
    }

    @ViewBuilder private func footer(_ stats: WatchStats) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let updated = stats.updatedAt {
                let today = Calendar.current.isDateInToday(updated)
                Text("From iPhone, \(updated.formatted(date: today ? .omitted : .abbreviated, time: .shortened)).")
            } else {
                Text("Open iWalk on your iPhone to add walks recorded there.")
            }
            if stats.pendingCount > 0 {
                Text(stats.pendingCount == 1
                     ? "Includes 1 walk from this Watch not on iPhone yet."
                     : "Includes \(stats.pendingCount) walks from this Watch not on iPhone yet.")
            }
        }
    }
}

/// One period: distance large, time and count under it.
struct PeriodRow: View {
    let title: String
    let totals: WatchStats.Totals
    var noun = "walk"
    var systemImage = "figure.walk"
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
            Text(Format.distance(km: totals.distanceKm))
                .font(.system(.title2, design: .rounded).weight(.semibold).monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            // Side by side when they fit, stacked at large text sizes.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { time; count }
                VStack(alignment: .leading, spacing: 2) { time; count }
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(Spoken.distance(km: totals.distanceKm)), \(Spoken.duration(totals.duration)), "
                            + Spoken.count(totals.count, noun))
    }

    private var time: some View {
        Label(Format.minutes(totals.duration / 60), systemImage: "clock")
            .lineLimit(1)
    }

    private var count: some View {
        Label(totals.count == 1 ? "1 \(noun)" : "\(totals.count) \(noun)s", systemImage: systemImage)
            .lineLimit(1)
    }
}

/// One measure now, what it was, and the change: green better, orange worse, grey about the same.
private struct CompareRow: View {
    let title: String
    let value: String
    let was: String
    let spokenValue: String
    let spokenWas: String
    let change: Double?
    var lowerIsBetter = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline) {
                Text(title.uppercased())
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let change {
                    Text("\(Self.arrow(change)) \(Self.percent(change))")
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(Self.color(lowerIsBetter ? -change : change))
                }
            }
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text("was \(was)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spokenChange)
    }

    private var spokenChange: String {
        guard let change else { return "\(spokenValue), was \(spokenWas)" }
        let direction = abs(change) < 0.02 ? "about the same as" : change > 0 ? "up \(Self.percent(change)) from" : "down \(Self.percent(change)) from"
        return "\(spokenValue), \(direction) \(spokenWas)"
    }

    /// Same thresholds and colours as the iPhone's Stats tab.
    static func arrow(_ change: Double) -> String { abs(change) < 0.02 ? "●" : change > 0 ? "▲" : "▼" }
    static func color(_ good: Double) -> Color { abs(good) < 0.02 ? .gray : good > 0 ? .green : .orange }
    static func percent(_ change: Double) -> String { "\(Int(abs(change * 100).rounded()))%" }
}

private struct StreakRow: View {
    let current: Int
    let longest: Int
    let noun: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "flame.fill")
                .font(.title3)
                .foregroundStyle(current > 0 ? .orange : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(current == 1 ? "1 week" : "\(current) weeks")
                    .font(.system(.title3, design: .rounded).weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("Streak · best \(longest)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Streak")
        .accessibilityValue("\(current == 1 ? "1 week" : "\(current) weeks") in a row with a \(noun). "
                            + "Longest, \(longest == 1 ? "1 week" : "\(longest) weeks").")
    }
}

private struct RecentRow: View {
    let walk: WalkSummary

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text(walk.title).lineLimit(2)
                Text("\(day) · \(Format.distance(km: walk.distanceKm))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: walk.activity.systemImage)
                .foregroundStyle(walk.activity.liveColor)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(walk.activity.title), \(walk.title)")
        .accessibilityValue("\(day), \(Spoken.distance(km: walk.distanceKm)), \(Spoken.duration(walk.duration))")
    }

    private var day: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(walk.start) { return "Today" }
        if calendar.isDateInYesterday(walk.start) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: walk.start, to: .now).day, days < 6 {
            return walk.start.formatted(.dateTime.weekday(.wide))
        }
        return walk.start.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// Values as VoiceOver should say them.
private enum Spoken {
    static func distance(km: Double) -> String {
        Measurement(value: km, unit: UnitLength.kilometers)
            .formatted(.measurement(width: .wide, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...2))))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }

    static func count(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }

    static func pace(_ secondsPerKm: Double?) -> String {
        guard let secondsPerKm, secondsPerKm.isFinite, secondsPerKm > 0, secondsPerKm < 3600 else { return "no pace" }
        return Duration.seconds(Int(secondsPerKm)).formatted(.units(allowed: [.minutes, .seconds], width: .wide)) + " per kilometre"
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
