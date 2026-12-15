import Foundation
import SwiftData
import iWalkCore
import iWalkStore

enum StatsPeriod: String, CaseIterable, Identifiable {
    case week, month, year, all

    var id: Self { self }

    var title: String {
        switch self {
        case .week: "Week"
        case .month: "Month"
        case .year: "Year"
        case .all: "All"
        }
    }

    /// "vs last week" etc.
    var previousTitle: String {
        switch self {
        case .week: "last week"
        case .month: "last month"
        case .year: "last year"
        case .all: ""
        }
    }

    private var component: Calendar.Component? {
        switch self {
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        case .all: nil
        }
    }

    /// The current period, nil for All.
    func interval(at now: Date = .now) -> DateInterval? {
        component.flatMap { Calendar.current.dateInterval(of: $0, for: now) }
    }

    /// The previous period up to the same point: on the 15th, the 1st to the 15th of last month.
    /// Comparing half a month with a whole one would always look like a drop.
    func previousInterval(at now: Date = .now) -> DateInterval? {
        guard let component, let current = interval(at: now),
              let earlier = Calendar.current.date(byAdding: component, value: -1, to: current.start),
              let previous = Calendar.current.dateInterval(of: component, for: earlier) else { return nil }
        let elapsed = now.timeIntervalSince(current.start)
        let sameDay = Calendar.current.date(byAdding: component, value: -1, to: now) ?? previous.start.addingTimeInterval(elapsed)
        return DateInterval(start: previous.start, end: min(previous.end, max(previous.start, sameDay)))
    }

    /// Bar size in the distance chart.
    func bucket(spanning days: Double) -> Calendar.Component {
        switch self {
        case .week, .month: .day
        case .year: .month
        case .all: days <= 45 ? .day : days <= 200 ? .weekOfYear : days <= 3 * 365 ? .month : .year
        }
    }
}

/// One walk's numbers, copied out of SwiftData for the calculations.
struct WalkFacts: Identifiable {
    let id: UUID
    let start: Date
    let end: Date
    let distanceKm: Double
    let activity: ActivityKind
    let kcal: Double?
    let routeId: UUID?
    let title: String

    var duration: TimeInterval { end.timeIntervalSince(start) }

    #if DEBUG
    /// Launch with -iwalkSampleStats to fill Stats with a year of made-up walks (screenshots,
    /// checking the charts). Nothing is saved.
    init(id: UUID = UUID(), start: Date, km: Double) {
        self.id = id
        self.start = start
        end = start.addingTimeInterval(km * 720)
        distanceKm = km
        activity = .walk
        kcal = km * 55
        routeId = nil
        title = "Sample walk"
    }

    static let samples: [WalkFacts] = {
        var seed: UInt64 = 42
        func next() -> Double {   // repeatable, so screenshots match
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(1 << 31)
        }
        var walks: [WalkFacts] = []
        let today = Calendar.current.startOfDay(for: .now)
        for day in stride(from: 365, through: 0, by: -1) where next() < 0.45 {
            let date = Calendar.current.date(byAdding: .day, value: -day, to: today)!.addingTimeInterval((6 + next() * 12) * 3600)
            guard date < .now else { continue }
            walks.append(WalkFacts(start: date, km: 1.5 + next() * 7))
        }
        return walks
    }()
    #endif

    init(_ s: SessionRecord) {
        id = s.id
        start = s.start
        end = s.end
        distanceKm = s.distanceKm
        activity = s.activity
        kcal = s.activeEnergyKcal
        routeId = s.routeId
        title = s.title
    }
}

struct Totals {
    var distanceKm = 0.0
    var duration: TimeInterval = 0
    var count = 0
    var climbM = 0.0
    var kcal = 0.0

    init(_ walks: [WalkFacts], climb: [UUID: Double]) {
        for w in walks {
            distanceKm += w.distanceKm
            duration += w.duration
            count += 1
            climbM += climb[w.id] ?? 0
            kcal += w.kcal ?? 0
        }
    }
}

enum DaySlot: Int, CaseIterable, Identifiable {
    case morning, afternoon, evening, night

    var id: Self { self }
    var title: String { ["Morning", "Afternoon", "Evening", "Night"][rawValue] }

    init(_ date: Date) {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: self = .morning
        case 12..<17: self = .afternoon
        case 17..<21: self = .evening
        default: self = .night
        }
    }
}

enum StatsMath {
    /// Weeks in a row with at least one walk, ending this week (or last week, while this week
    /// has no walk yet), and the longest such run ever.
    static func weekStreaks(_ walks: [WalkFacts], now: Date = .now) -> (current: Int, longest: Int) {
        let calendar = Calendar.current
        let weeks = Set(walks.compactMap { calendar.dateInterval(of: .weekOfYear, for: $0.start)?.start })
        guard !weeks.isEmpty else { return (0, 0) }
        let sorted = weeks.sorted()
        var longest = 1, run = 1
        for i in 1..<max(sorted.count, 1) where sorted.count > 1 {
            let expected = calendar.date(byAdding: .weekOfYear, value: 1, to: sorted[i - 1])!
            run = calendar.isDate(expected, equalTo: sorted[i], toGranularity: .weekOfYear) ? run + 1 : 1
            longest = max(longest, run)
        }
        guard var week = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return (0, longest) }
        if !weeks.contains(week) { week = calendar.date(byAdding: .weekOfYear, value: -1, to: week)! }
        var current = 0
        while weeks.contains(week) {
            current += 1
            week = calendar.date(byAdding: .weekOfYear, value: -1, to: week)!
        }
        return (current, longest)
    }

    /// Walk counts by weekday (0 = the calendar's first weekday) and time of day.
    static func habits(_ walks: [WalkFacts]) -> [[Int]] {
        let calendar = Calendar.current
        var grid = Array(repeating: Array(repeating: 0, count: DaySlot.allCases.count), count: 7)
        for w in walks {
            let weekday = (calendar.component(.weekday, from: w.start) - calendar.firstWeekday + 7) % 7
            grid[weekday][DaySlot(w.start).rawValue] += 1
        }
        return grid
    }

    /// Weekday names in the calendar's order.
    static var weekdays: [String] {
        let calendar = Calendar.current
        let names = calendar.weekdaySymbols
        return (0..<7).map { names[(calendar.firstWeekday - 1 + $0) % 7] }
    }

    /// A sentence about when someone usually walks, once there's enough to say.
    static func habitInsight(_ grid: [[Int]], activity: String) -> String? {
        let total = grid.joined().reduce(0, +)
        guard total >= 5 else { return nil }
        var best = (day: 0, slot: 0, count: 0)
        for d in 0..<7 { for s in 0..<DaySlot.allCases.count where grid[d][s] > best.count { best = (d, s, grid[d][s]) } }
        let slotTotals = DaySlot.allCases.map { s in (0..<7).reduce(0) { $0 + grid[$1][s.rawValue] } }
        let topSlot = slotTotals.indices.max { slotTotals[$0] < slotTotals[$1] }!
        let share = Int((Double(slotTotals[topSlot]) / Double(total) * 100).rounded())
        return "You \(activity) most on \(weekdays[best.day]) \(DaySlot(rawValue: best.slot)!.title.lowercased())s. \(share)% of your outings are in the \(DaySlot(rawValue: topSlot)!.title.lowercased())."
    }
}

/// Climb and simplified paths for each walk, worked out once from the stored tracks (which
/// never change) off the main thread.
@Observable
final class StatsDetails {
    static let shared = StatsDetails()

    private(set) var climb: [UUID: Double] = [:]
    private(set) var paths: [UUID: [Coordinate]] = [:]
    private var loading: Set<UUID> = []

    func load(_ sessions: [SessionRecord]) {
        let missing = sessions.filter { paths[$0.id] == nil && !loading.contains($0.id) }
        guard !missing.isEmpty else { return }
        let input = missing.map { ($0.id, $0.trackData) }
        loading.formUnion(input.map(\.0))
        Task.detached(priority: .utility) {
            var results: [(UUID, Double?, [Coordinate])] = []
            for (id, data) in input {
                let points = (try? JSONCoding.decoder.decode([TrackPoint].self, from: data)) ?? []
                let altitudes = points.compactMap(\.altitude)
                let climb = altitudes.count >= 5 ? ElevationMath.gain(altitudes, window: 7, threshold: 4) : nil
                let path = Geo.thin(points.map(\.coordinate), minSpacingM: 20, maxPoints: 300)
                results.append((id, climb, path))
            }
            await MainActor.run {
                for (id, climb, path) in results {
                    self.climb[id] = climb ?? 0
                    self.paths[id] = path
                    self.loading.remove(id)
                }
            }
        }
    }
}
