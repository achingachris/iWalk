import CoreLocation
import Foundation
import HealthKit
import WatchKit
import iWalkCore

/// Records a workout on the Watch with HKWorkoutSession + HKLiveWorkoutBuilder, the route with
/// HKWorkoutRouteBuilder, and mirrors it live to the iPhone. Works with the phone out of range.
@Observable
final class WorkoutManager: NSObject {
    enum Phase: Equatable { case idle, running, paused, ending, summary }

    private(set) var phase: Phase = .idle
    private(set) var route: RouteDTO?
    private(set) var activity: ActivityKind = .walk
    private(set) var heartRate: Double?
    private(set) var averageHeartRate: Double?
    private(set) var distanceKm: Double = 0
    private(set) var activeEnergyKcal: Double = 0
    private(set) var currentLocation: Coordinate?
    private(set) var remainingKm: Double?
    private(set) var isOffRoute = false
    private(set) var track = TrackAccumulator(maxAccuracyM: 30)
    private(set) var lastSession: SessionDTO?
    private(set) var lastError: String?

    /// A finished kilometre: which one, and how long it took.
    struct Split: Equatable {
        var km: Int
        var seconds: TimeInterval
        var at: Date
    }
    private(set) var splits: [Split] = []
    /// Pace over roughly the last minute or two, seconds per km; nil until there's enough to go on.
    private(set) var currentPaceSecPerKm: Double?
    /// The highest heart rate expected, for zones: 220 minus age when Health knows the birthday.
    private(set) var maxHeartRate: Double = 190
    /// (elapsed seconds, km) samples for the current pace.
    private var paceSamples: [(elapsed: TimeInterval, km: Double)] = []

    var averagePaceSecPerKm: Double? {
        guard distanceKm > 0.05, let elapsed = builder?.elapsedTime else { return nil }
        return elapsed / distanceKm
    }

    /// Share of the route done, 0 to 1; nil without a route.
    var routeFraction: Double? {
        guard let route, route.distanceKm > 0, let remainingKm else { return nil }
        return min(1, max(0, 1 - remainingKm / route.distanceKm))
    }

    /// Heart-rate zone 1 to 5, by share of the maximum (under 60%, 60–70, 70–80, 80–90, 90 and up).
    var heartZone: Int? {
        guard let heartRate, heartRate > 0 else { return nil }
        let share = heartRate / maxHeartRate
        switch share {
        case ..<0.6: return 1
        case ..<0.7: return 2
        case ..<0.8: return 3
        case ..<0.9: return 4
        default: return 5
        }
    }

    /// Called with the finished session so it can be queued for the phone.
    var onFinished: ((SessionDTO) -> Void)?
    /// Looks up a synced route by id (set by WatchServices).
    var routeLookup: ((UUID) -> RouteDTO?)?
    /// Asks the iPhone for the route list again: the workout's route hasn't reached the Watch yet.
    var onMissingRoute: (() -> Void)?
    /// A route the iPhone asked to follow that wasn't on the Watch yet; followed once it syncs.
    private var awaitedRouteId: UUID?
    /// The latest "start this route" request from the iPhone, waiting for the workout configuration.
    private var pendingStart: WatchStartRequest?
    /// Set while a workout is being started, so two starts (configuration and request) can't race.
    private var isStarting = false

    private let health = HKHealthStore()
    private let locationManager = CLLocationManager()
    private var session: HKWorkoutSession?
    private(set) var builder: HKLiveWorkoutBuilder?
    private var routeBuilder: HKWorkoutRouteBuilder?
    private var progress: RouteProgress?
    private var detector = OffRouteDetector()
    private var lastMirrorSend = Date.distantPast

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.activityType = .fitness
        locationManager.distanceFilter = kCLDistanceFilterNone
    }

    func requestAuthorization() async {
        do {
            try await HealthTypes.requestAuthorization(health)
        } catch {
            lastError = "Health access failed: \(error.localizedDescription)"
        }
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
    }

    /// - Parameter fromPhone: launched by the iPhone, maybe in the background. The workout must
    ///   start right away then, and a permission prompt can't show, so it isn't asked for.
    func start(activity: ActivityKind, route: RouteDTO?, fromPhone: Bool = false) async {
        guard phase == .idle || phase == .summary, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        if !fromPhone { await requestAuthorization() }
        self.route = route
        // The given activity wins over the route's: a run planned on a walking route is a run.
        self.activity = activity
        awaitedRouteId = nil
        progress = route.map { RouteProgress($0.coords) }
        remainingKm = route?.distanceKm
        detector.reset()
        isOffRoute = false
        track = TrackAccumulator(maxAccuracyM: 30)
        heartRate = nil
        averageHeartRate = nil
        splits = []
        paceSamples = []
        currentPaceSecPerKm = nil
        if let birthday = try? health.dateOfBirthComponents(), let year = birthday.year {
            let age = Calendar.current.component(.year, from: .now) - year
            if (10...100).contains(age) { maxHeartRate = Double(220 - age) }
        }
        distanceKm = 0
        activeEnergyKcal = 0
        lastSession = nil
        lastError = nil

        let configuration = self.activity.workoutConfiguration
        do {
            let session = try HKWorkoutSession(healthStore: health, configuration: configuration)
            let builder = session.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: configuration)
            session.delegate = self
            builder.delegate = self
            self.session = session
            self.builder = builder
            routeBuilder = HKWorkoutRouteBuilder(healthStore: health, device: nil)

            let start = Date.now
            session.startActivity(with: start)
            try await builder.beginCollection(at: start)
            phase = .running
            locationManager.startUpdatingLocation()
            // The iPhone's "follow this route" request can arrive while the workout is still
            // starting (after startFromPhone read it, before we were running). Apply it now.
            if self.route == nil, let request = pendingStart, request.isFresh, request.activity == self.activity,
               let id = request.routeId {
                follow(id)
            }
            pendingStart = nil

            // Live stats on the iPhone when it is in range. Recording does not depend on it.
            do {
                try await session.startMirroringToCompanionDevice()
            } catch {
                print("Mirroring unavailable: \(error)")
            }
        } catch {
            lastError = "Could not start the workout: \(error.localizedDescription)"
            phase = .idle
        }
    }

    // MARK: - Started from the iPhone

    /// The iPhone launched the app with a workout configuration ("Start on Apple Watch").
    func startFromPhone(_ configuration: HKWorkoutConfiguration) async {
        let kind = ActivityKind(workoutActivityType: configuration.activityType)
        var route: RouteDTO?
        var missing: UUID?
        if let request = pendingStart, request.isFresh, request.activity == kind, let id = request.routeId {
            route = routeLookup?(id)
            if route == nil { missing = id }
        }
        pendingStart = nil
        await start(activity: kind, route: route, fromPhone: true)
        if let missing, phase == .running { follow(missing) }
    }

    /// The route id can arrive just before or just after the configuration; handle both orders.
    func receive(_ request: WatchStartRequest) {
        guard request.isFresh else { return }
        switch phase {
        case .running, .paused:
            if route == nil, request.activity == activity, let id = request.routeId {
                follow(id)
            }
        case .idle, .summary, .ending:
            pendingStart = request
            // Normally the workout configuration from the iPhone starts the workout. If it hasn't
            // within a few seconds (the app was already open, or the launch was dropped), start
            // from the request itself.
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard phase == .idle || phase == .summary, let pending = pendingStart, pending == request,
                      request.isFresh else { return }
                pendingStart = nil
                let route = request.routeId.flatMap { routeLookup?($0) }
                await start(activity: request.activity, route: route, fromPhone: true)
                if route == nil, let id = request.routeId, phase == .running { follow(id) }
            }
        }
    }

    /// Follows the route with this id, or, when it hasn't synced to the Watch yet, asks the iPhone
    /// for the routes and follows it once they arrive (`routesUpdated`).
    private func follow(_ id: UUID) {
        if let found = routeLookup?(id) {
            follow(found)
        } else {
            awaitedRouteId = id
            onMissingRoute?()
        }
    }

    /// New routes arrived from the iPhone.
    func routesUpdated() {
        guard phase == .running || phase == .paused, route == nil, let id = awaitedRouteId,
              let found = routeLookup?(id) else { return }
        awaitedRouteId = nil
        follow(found)
    }

    private func follow(_ route: RouteDTO) {
        self.route = route
        progress = RouteProgress(route.coords, startKnown: false)   // joined mid-workout
        remainingKm = route.distanceKm
        detector.reset()
        isOffRoute = false
        sendMirrorUpdate(force: true)
    }

    func pause() { session?.pause() }
    func resume() { session?.resume() }

    func end() {
        guard let session, phase == .running || phase == .paused else { return }
        phase = .ending
        locationManager.stopUpdatingLocation()
        session.stopActivity(with: .now)
        session.end()
    }

    func dismissSummary() {
        phase = .idle
        route = nil
    }

    // MARK: - Updates from delegates (main actor)

    fileprivate func handle(state: HKWorkoutSessionState, date: Date) {
        switch state {
        case .running:
            if phase == .paused { phase = .running; sendMirrorUpdate(force: true) }
        case .paused:
            if phase == .running { phase = .paused; sendMirrorUpdate(force: true) }
        case .ended: Task { await finish(at: date) }
        default: break
        }
    }

    fileprivate func handle(locations: [CLLocation]) {
        guard phase == .running else { return }
        var accepted: [CLLocation] = []
        for location in locations where track.add(TrackPoint(location)) {
            accepted.append(location)
        }
        guard let last = accepted.last else { return }
        let point = Coordinate(last.coordinate)
        currentLocation = point
        if let routeBuilder {
            Task {
                do { try await routeBuilder.insertRouteData(accepted) } catch { print("Route insert failed: \(error)") }
            }
        }

        var changed = false
        if let match = progress?.update(point, onRouteWithinM: detector.thresholdM) {
            remainingKm = progress?.remainingKm
            switch detector.update(distanceM: match.distanceM) {
            case .wentOffRoute:
                isOffRoute = true
                changed = true
                WKInterfaceDevice.current().play(.notification)
            case .backOnRoute:
                isOffRoute = false
                changed = true
                WKInterfaceDevice.current().play(.success)
            case nil:
                break
            }
        }
        sendMirrorUpdate(force: changed)
    }

    fileprivate func handle(distanceKm: Double?, heartRate: Double?, averageHeartRate: Double?, energy: Double?) {
        if let distanceKm, distanceKm != self.distanceKm {
            self.distanceKm = distanceKm
            distanceChanged()
        }
        if let heartRate { self.heartRate = heartRate }
        if let averageHeartRate { self.averageHeartRate = averageHeartRate }
        if let energy { activeEnergyKcal = energy }
        // Heart rate keeps the phone's view fresh even when standing still (no new GPS fixes).
        sendMirrorUpdate(force: false)
    }

    /// Keeps the current pace and marks each finished kilometre with a tap on the wrist.
    private func distanceChanged() {
        guard phase == .running, let elapsed = builder?.elapsedTime else { return }
        paceSamples.append((elapsed, distanceKm))
        paceSamples.removeAll { elapsed - $0.elapsed > 180 }
        if let first = paceSamples.first(where: { elapsed - $0.elapsed >= 60 }) ?? paceSamples.first,
           elapsed - first.elapsed >= 30, distanceKm - first.km > 0.02 {
            currentPaceSecPerKm = (elapsed - first.elapsed) / (distanceKm - first.km)
        }
        let whole = Int(distanceKm)
        if whole > (splits.last?.km ?? 0) {
            let previous = splits.reduce(0) { $0 + $1.seconds }
            splits.append(Split(km: whole, seconds: elapsed - previous, at: .now))
            WKInterfaceDevice.current().play(.directionUp)
        }
    }

    private func sendMirrorUpdate(force: Bool) {
        guard let session, phase == .running || phase == .paused,
              force || Date.now.timeIntervalSince(lastMirrorSend) >= 5 else { return }
        lastMirrorSend = .now
        let update = MirrorUpdate(routeId: route?.id, routeName: route?.name, activity: activity,
                                  elapsedS: builder?.elapsedTime ?? 0, isPaused: phase == .paused,
                                  distanceKm: distanceKm, heartRate: heartRate, activeEnergyKcal: activeEnergyKcal,
                                  latitude: currentLocation?.latitude, longitude: currentLocation?.longitude,
                                  remainingKm: remainingKm, offRoute: isOffRoute)
        guard let data = try? JSONCoding.encoder.encode(update) else { return }
        Task {
            do { try await session.sendToRemoteWorkoutSession(data: data) } catch { /* phone out of range */ }
        }
    }

    private func finish(at end: Date) async {
        locationManager.stopUpdatingLocation()
        guard let builder, let session else { return }
        do {
            try await builder.endCollection(at: end)
            guard let workout = try await builder.finishWorkout() else {
                throw NSError(domain: "iWalk", code: 1, userInfo: [NSLocalizedDescriptionKey: "No workout was saved."])
            }
            if let routeBuilder, track.points.count >= 2 {
                _ = try await routeBuilder.finishRoute(with: workout, metadata: nil)
            }
            let distanceKm = workout.statistics(for: HKQuantityType(.distanceWalkingRunning))?
                .sumQuantity()?.doubleValue(for: .meterUnit(with: .kilo)) ?? track.distanceM / 1000
            let dto = SessionDTO(
                routeId: route?.id, routeName: route?.name, activity: activity,
                start: session.startDate ?? workout.startDate, end: workout.endDate,
                trackPoints: track.points, distanceKm: distanceKm, avgHR: averageHeartRate,
                activeEnergyKcal: activeEnergyKcal, healthKitUUID: workout.uuid, source: .watch
            )
            lastSession = dto
            onFinished?(dto)
        } catch {
            lastError = "Saving failed: \(error.localizedDescription)"
        }
        self.session = nil
        self.builder = nil
        routeBuilder = nil
        phase = .summary
    }
}

extension WorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in self.handle(state: toState, date: date) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in self.lastError = message }
    }

    /// Pause, resume or end, sent from the iPhone's live view.
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        let commands = data.compactMap { try? JSONCoding.decoder.decode(MirrorCommand.self, from: $0) }
        Task { @MainActor in
            for command in commands {
                switch command {
                case .pause: self.pause()
                case .resume: self.resume()
                case .end: self.end()
                }
            }
        }
    }
}

extension WorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let hrStats = workoutBuilder.statistics(for: HKQuantityType(.heartRate))
        let distance = workoutBuilder.statistics(for: HKQuantityType(.distanceWalkingRunning))?
            .sumQuantity()?.doubleValue(for: .meterUnit(with: .kilo))
        let hr = hrStats?.mostRecentQuantity()?.doubleValue(for: bpm)
        let avg = hrStats?.averageQuantity()?.doubleValue(for: bpm)
        let energy = workoutBuilder.statistics(for: HKQuantityType(.activeEnergyBurned))?
            .sumQuantity()?.doubleValue(for: .kilocalorie())
        Task { @MainActor in
            self.handle(distanceKm: distance, heartRate: hr, averageHeartRate: avg, energy: energy)
        }
    }
}

extension WorkoutManager: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in self.handle(locations: locations) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("Location error: \(error)")
    }
}
