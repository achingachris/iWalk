import CoreLocation
import Foundation
import HealthKit
import SwiftData
import iWalkCore
import iWalkStore

/// Imports walking, hiking and running workouts from Apple Health (recorded by Fitness, the
/// iPhone, other apps or devices) into iWalk's History, with their GPS tracks when they have one.
/// Workouts with no route (an iPhone in a pocket without location, a treadmill) come in as walks
/// without a map: distance, time and stats only. A walk that followed a saved route is linked to it.
@Observable
final class HealthImporter {
    enum Range: String, CaseIterable, Identifiable {
        case days30, months6, year1, everything

        var id: Self { self }

        var title: String {
            switch self {
            case .days30: "Last 30 days"
            case .months6: "Last 6 months"
            case .year1: "Last year"
            case .everything: "Everything"
            }
        }

        func startDate(from now: Date = .now) -> Date? {
            let calendar = Calendar.current
            switch self {
            case .days30: return calendar.date(byAdding: .day, value: -30, to: now)
            case .months6: return calendar.date(byAdding: .month, value: -6, to: now)
            case .year1: return calendar.date(byAdding: .year, value: -1, to: now)
            case .everything: return nil
            }
        }
    }

    struct Summary: Equatable {
        var imported = 0
        /// Already in iWalk (recorded by iWalk, or imported before).
        var alreadyHere = 0
        /// Imported without a map: no GPS route in Health (for example a treadmill walk).
        var noRoute = 0
    }

    enum State: Equatable {
        case idle
        case syncing(done: Int, total: Int)
        case finished(Summary)
        case failed(String)
    }

    private(set) var state: State = .idle

    static let lastSyncKey = "healthLastSync"

    var lastSync: Date? {
        get { UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastSyncKey) }
    }

    private let health: HKHealthStore
    private let context: ModelContext

    init(health: HKHealthStore, context: ModelContext) {
        self.health = health
        self.context = context
    }

    var isSyncing: Bool {
        if case .syncing = state { return true }
        return false
    }

    func sync(range: Range) async {
        guard !isSyncing else { return }
        guard HKHealthStore.isHealthDataAvailable() else {
            state = .failed("Health isn't available on this device.")
            return
        }
        state = .syncing(done: 0, total: 0)
        do {
            try await HealthTypes.requestAuthorization(health)
            let workouts = try await fetchWorkouts(since: range.startDate())
            let known = Set(((try? context.fetch(FetchDescriptor<SessionRecord>())) ?? []).compactMap(\.healthKitUUID))
            var summary = Summary()
            let fresh = workouts.filter { !known.contains($0.uuid) }
            summary.alreadyHere = workouts.count - fresh.count
            state = .syncing(done: summary.alreadyHere, total: workouts.count)

            // Reading routes is the slow part: do a few at a time, off the main thread, and store
            // each walk as soon as its route is in. Names come afterwards (RouteReviewer).
            let health = health
            try await withThrowingTaskGroup(of: (HKWorkout, [TrackPoint]).self) { group in
                var next = 0
                func addNext() {
                    guard next < fresh.count else { return }
                    let workout = fresh[next]
                    next += 1
                    group.addTask { (workout, try await Self.trackPoints(for: workout, in: health)) }
                }
                for _ in 0..<4 { addNext() }
                var done = summary.alreadyHere
                var unsaved = 0
                while let (workout, track) = try await group.next() {
                    addNext()
                    done += 1
                    state = .syncing(done: done, total: workouts.count)
                    if Geo.length(of: track.map(\.coordinate)) < RouteReviewer.minimumNewRouteM {
                        summary.noRoute += 1
                    }
                    context.insert(SessionRecord(session(from: workout, track: track)))
                    summary.imported += 1
                    unsaved += 1
                    if unsaved >= 10 {   // History fills in while the sync runs
                        try context.save()
                        unsaved = 0
                    }
                }
            }
            try context.save()
            await refillMissingTracks()
            lastSync = .now
            state = .finished(summary)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// A Watch workout's GPS route reaches the iPhone's Health some time after the workout itself,
    /// so a walk imported in between comes in with no track. Look again for those from the last week,
    /// and fill the track in once Health has it. Runs after a sync and whenever History opens.
    func refillMissingTracks() async {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let health = SessionSource.health.rawValue
        let since = Date.now.addingTimeInterval(-7 * 86400)
        let recent = (try? context.fetch(FetchDescriptor<SessionRecord>(
            predicate: #Predicate { $0.sourceRaw == health && $0.end > since }))) ?? []
        var changed = false
        for session in recent where session.trackPoints.count < 2 {
            guard let uuid = session.healthKitUUID,
                  let workout = try? await HKSampleQueryDescriptor(
                      predicates: [.workout(HKQuery.predicateForObject(with: uuid))], sortDescriptors: []
                  ).result(for: self.health).first,
                  let track = try? await Self.trackPoints(for: workout, in: self.health), track.count >= 2,
                  let data = try? JSONCoding.encoder.encode(track) else { continue }
            session.trackData = data
            changed = true
        }
        if changed { try? context.save() }
    }

    private func fetchWorkouts(since start: Date?) async throws -> [HKWorkout] {
        let types: [HKWorkoutActivityType] = [.walking, .hiking, .running]
        var predicates: [NSPredicate] = [
            NSCompoundPredicate(orPredicateWithSubpredicates: types.map { HKQuery.predicateForWorkouts(with: $0) }),
        ]
        if let start {
            predicates.append(HKQuery.predicateForSamples(withStart: start, end: nil))
        }
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(NSCompoundPredicate(andPredicateWithSubpredicates: predicates))],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)]
        )
        return try await descriptor.result(for: health)
    }

    /// The workout's GPS route as track points, thinned to keep storage small. Empty when the
    /// workout has no route.
    nonisolated private static func trackPoints(for workout: HKWorkout, in health: HKHealthStore) async throws -> [TrackPoint] {
        let routes = try await HKSampleQueryDescriptor(
            predicates: [.workoutRoute(HKQuery.predicateForObjects(from: workout))],
            sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: health)
        var points: [TrackPoint] = []
        for route in routes {
            for try await location in HKWorkoutRouteQueryDescriptor(route).results(for: health)
            where location.horizontalAccuracy >= 0 && location.horizontalAccuracy <= 50 {
                if let last = points.last,
                   Geo.distance(last.coordinate, Coordinate(location.coordinate)) < 5 { continue }
                points.append(TrackPoint(location))
            }
        }
        return points
    }

    private func session(from workout: HKWorkout, track: [TrackPoint]) -> SessionDTO {
        let activity = ActivityKind(workoutActivityType: workout.workoutActivityType)
        let distanceKm = workout.statistics(for: HKQuantityType(.distanceWalkingRunning))?
            .sumQuantity()?.doubleValue(for: .meterUnit(with: .kilo))
            ?? Geo.length(of: track.map(\.coordinate)) / 1000
        let vitals = HealthVitals(workout: workout)
        return SessionDTO(
            routeId: nil, routeName: nil, activity: activity, start: workout.startDate, end: workout.endDate,
            trackPoints: track, distanceKm: distanceKm, avgHR: vitals.avgHR,
            activeEnergyKcal: vitals.activeEnergyKcal, healthKitUUID: workout.uuid, source: .health)
    }
}
