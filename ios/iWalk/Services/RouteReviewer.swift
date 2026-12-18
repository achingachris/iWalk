import Foundation
import SwiftData
import iWalkCore
import iWalkStore

/// Checks finished walks against the saved route they followed. When a walk took a different
/// path, it snaps the walked track to OSM paths online (Valhalla `/trace_route`, with elevation)
/// and offers it as a replacement for the saved route.
///
/// - The comparison runs on the device, so it works offline.
/// - Snapping waits until the phone is online; sessions stay unchecked until then.
/// - Nothing changes the saved route until the user picks Update or Save as new route.
/// - A walk started without a route becomes a route only when the user says so: it waits as
///   `awaitingSave`, and the app asks after the walk.
@Observable
final class RouteReviewer {
    enum Decision { case updateRoute, saveAsNewRoute, keepOriginal }

    private(set) var isChecking = false
    private(set) var lastError: String?

    private let context: ModelContext
    private let sync: PhoneSync
    private let network: NetworkMonitor

    init(context: ModelContext, sync: PhoneSync, network: NetworkMonitor) {
        self.context = context
        self.sync = sync
        self.network = network
    }

    /// Walks shorter than this don't become routes (quick tests, false starts).
    static let minimumNewRouteM = 200.0

    /// Reviews every finished walk that hasn't been checked yet: walks that followed a route are
    /// compared with it, and walks without a route wait for the user to save them as a route.
    /// Walks imported from Health are only linked to a route they followed.
    ///
    /// Runs in its own task, so a view task that restarts (History filling during a sync)
    /// doesn't cancel it halfway; walks that arrive while it runs get another pass.
    func reviewPending() async {
        guard !isChecking else {
            rerunRequested = true
            return
        }
        isChecking = true
        await Task { @MainActor in
            repeat {
                rerunRequested = false
                await reviewPass()
            } while rerunRequested
        }.value
        isChecking = false
    }

    private var rerunRequested = false

    private func reviewPass() async {
        let unchecked = (try? context.fetch(FetchDescriptor<SessionRecord>(
            predicate: #Predicate { $0.routeReviewRaw == nil },
            sortBy: [SortDescriptor(\.start)]
        ))) ?? []

        var routesChanged = relinkDuplicateRoutes()
        let shapes = RouteShapes(context: context)
        for (i, session) in unchecked.enumerated() {
            MediaStore.attachCaptures(to: session, in: context)   // photos and notes taken during it
            let track = session.trackPoints.map(\.coordinate)
            if session.routeId == nil {
                // A walk started without a route: if it mostly followed a saved route, treat it
                // as a walk of that route (and review the differences) rather than a new route.
                if let match = bestMatchingRoute(for: track, in: shapes) {
                    session.routeId = match.id
                    session.routeName = match.name
                    if session.source == .health {
                        session.routeReview = .matched   // old walks don't propose route changes
                        continue
                    }
                } else if session.source == .health {
                    session.routeReview = .dismissed     // "Save as route" is up to the user
                    continue
                } else {
                    // Asked after the walk; too short to be worth a route otherwise.
                    session.routeReview = Geo.length(of: track) >= Self.minimumNewRouteM ? .awaitingSave : .dismissed
                    continue
                }
            }
            if i % 20 == 19 { try? context.save() }
            guard let routeId = session.routeId,
                  let route = try? context.fetch(FetchDescriptor<RouteRecord>(
                      predicate: #Predicate { $0.id == routeId })).first else {
                session.routeReview = .dismissed   // the route was deleted
                continue
            }
            let comparison = RouteComparison.compare(track: track, planned: RouteGeometry(route.coords))
            guard comparison.differs else {
                session.routeReview = .matched
                continue
            }
            // Different path: snapping needs the server. Leave it unchecked until online.
            guard network.isOnline, let valhalla = AppConfig.makeValhalla() else { continue }
            do {
                let snapped = try await valhalla.snap(track: track, activity: session.activity)
                // Never offer a stub as a replacement route.
                guard snapped.coords.count >= 2, snapped.distanceKm >= 0.05 else {
                    session.routeReview = .dismissed
                    continue
                }
                session.routeProposal = proposal(from: snapped, replacing: route.dto)
                session.routeReview = .pending
                lastError = nil
            } catch where Self.isNetworkError(error) {
                lastError = "Couldn't check a walk against its route: \(error.localizedDescription)"
            } catch {
                session.routeReview = .dismissed   // outside the server's map, or a track it can't match
            }
        }
        try? context.save()
        if await nameImportedWalks() { routesChanged = true }
        if routesChanged { sync.routesChanged() }   // new routes go to the Watch too
    }

    /// Saved routes' shapes and bounding boxes, decoded once per review pass.
    private struct RouteShapes {
        struct Shape { let route: RouteRecord; let coords: [Coordinate]; let box: GeoBox }
        let shapes: [Shape]

        init(context: ModelContext) {
            shapes = ((try? context.fetch(FetchDescriptor<RouteRecord>())) ?? []).compactMap { route in
                let coords = route.coords
                guard coords.count > 1, let box = GeoBox(coords) else { return nil }
                return Shape(route: route, coords: coords, box: box)
            }
        }
    }

    /// The saved route a track mostly followed: at least half of the walk within 40 m of it.
    /// Picks the closest fit when several qualify. Routes in another area are skipped unchecked.
    private func bestMatchingRoute(for track: [Coordinate], in shapes: RouteShapes,
                                   excluding excluded: UUID? = nil) -> RouteRecord? {
        guard Geo.length(of: track) >= Self.minimumNewRouteM, let trackBox = GeoBox(track) else { return nil }
        let near = trackBox.padded(byM: 100)
        var best: (route: RouteRecord, onRoute: Double)?
        for shape in shapes.shapes where shape.route.id != excluded && shape.box.intersects(near) {
            let result = RouteComparison.compare(track: track, planned: RouteGeometry(shape.coords))
            guard result.trackM > 0 else { continue }
            let onRoute = 1 - result.offRouteM / result.trackM
            if onRoute >= 0.5, onRoute > (best?.onRoute ?? 0) { best = (shape.route, onRoute) }
        }
        return best?.route
    }

    private func bestMatchingRoute(for track: [Coordinate], excluding excluded: UUID? = nil) -> RouteRecord? {
        bestMatchingRoute(for: track, in: RouteShapes(context: context), excluding: excluded)
    }

    /// No connection, a timeout or a cancelled request: worth trying again later. Anything else
    /// (the server has no map there, or can't match the track) won't change by retrying.
    static func isNetworkError(_ error: Error) -> Bool {
        error is URLError || error is CancellationError
            || { if case PlanningError.server(let status, _) = error { status >= 500 } else { false } }()
    }

    /// Repairs walks that were saved as a new route although they mostly followed an existing
    /// one (for example a Watch workout that started before its route arrived). The duplicate is
    /// removed only if it hasn't been touched since it was created; the walk is linked to the
    /// original route and its path is offered as an update (Update / Save as new / Keep).
    private func relinkDuplicateRoutes() -> Bool {
        let created = (try? context.fetch(FetchDescriptor<SessionRecord>(
            predicate: #Predicate { $0.routeReviewRaw == "created" }))) ?? []
        var changed = false
        for session in created {
            guard let id = session.routeId,
                  let duplicate = try? context.fetch(FetchDescriptor<RouteRecord>(
                      predicate: #Predicate { $0.id == id })).first,
                  duplicate.updatedAt <= session.end.addingTimeInterval(15 * 60),
                  let original = bestMatchingRoute(for: session.trackPoints.map(\.coordinate), excluding: id)
            else { continue }
            var proposal = duplicate.dto          // already snapped to OSM paths, with elevation
            proposal.id = original.id
            proposal.name = original.name
            proposal.activity = original.activity
            session.routeProposal = proposal
            session.routeId = original.id
            session.routeName = original.name
            let walked = RouteComparison.compare(track: session.trackPoints.map(\.coordinate),
                                                 planned: RouteGeometry(original.coords))
            session.routeReview = walked.differs ? .pending : .matched
            context.delete(duplicate)
            changed = true
        }
        return changed
    }

    /// Saves a walk as a new route, named `name` or after the walk: the track matched to OSM
    /// paths when online, with distance, time and elevation. Offline, or where the server can't
    /// match it (no map data there, no paths nearby), the recorded track itself becomes the route.
    private func createRoute(from session: SessionRecord, track: [Coordinate], name: String?) async -> RouteRecord? {
        guard Geo.length(of: track) >= Self.minimumNewRouteM else {
            lastError = "This walk is too short to save as a route."
            return nil
        }
        var planned: PlannedRoute?
        if network.isOnline, let valhalla = AppConfig.makeValhalla() {
            do {
                let snapped = try await valhalla.snap(track: track, activity: session.activity)
                if snapped.coords.count >= 2, snapped.distanceKm >= 0.05 { planned = snapped }
            } catch {
                // Offline after all, or not on the server's map: use the recorded track below.
            }
        }
        let route = proposal(from: planned ?? recordedRoute(session, track: track),
                             replacing: RouteDTO(id: UUID(), name: routeName(for: session, preferred: name),
                                                 activity: session.activity, waypoints: [], isLoop: false,
                                                 coords: [], distanceKm: 0, durationMin: 0, elevGainM: nil,
                                                 elevProfile: nil, elevationIntervalM: nil))
        let record = RouteRecord(route)
        context.insert(record)
        // Link the walk to its new route, so History shows the name and future walks can follow it.
        session.routeId = route.id
        session.routeName = route.name
        session.routeReview = .created
        session.routeProposal = nil
        lastError = nil
        return record
    }

    /// Saves a walk as a new route (any walk, including ones imported from Health or already
    /// linked to another route), named `name` when given. Returns the new route.
    func saveAsRoute(_ session: SessionRecord, name: String? = nil) async throws -> RouteRecord {
        let track = session.trackPoints.map(\.coordinate)
        guard let route = await createRoute(from: session, track: track, name: name) else {
            throw SaveError(message: lastError ?? "Couldn't save this walk as a route.")
        }
        try context.save()
        sync.routesChanged()
        return route
    }

    /// The user chose not to save a walk without a route as a route. History still offers it.
    func declineSave(_ session: SessionRecord) {
        guard session.routeReview == .awaitingSave else { return }
        session.routeReview = .dismissed
        try? context.save()
    }

    /// A name to offer for a new route from this walk: the walk's own name, or one from the time
    /// of day and the area where it started ("Evening run in Old Town").
    func suggestedRouteName(for session: SessionRecord) async -> String {
        if let name = session.name { return name }
        return await WalkNamer.shared.name(activity: session.activity, start: session.start,
                                           at: session.trackPoints.first?.coordinate,
                                           taken: WalkNamer.takenNames(in: context))
    }

    struct SaveError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The name the user gave, or the walk's own name, unique among routes; a date-based name
    /// for walks without one.
    private func routeName(for session: SessionRecord, preferred: String? = nil) -> String {
        let typed = preferred?.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = typed.flatMap { $0.isEmpty ? nil : $0 } ?? session.name ?? session.routeName.map { "\($0) (walked)" } ?? {
            let f = DateFormatter()
            f.dateFormat = "d MMM HH:mm"
            return "\(session.activity.title) \(f.string(from: session.start))"
        }()
        let taken = Set(((try? context.fetch(FetchDescriptor<RouteRecord>())) ?? []).map(\.name))
        guard taken.contains(base) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// The recorded track as a route, for places the routing server doesn't cover: thinned, with
    /// elevation from the GPS altitudes every 30 m when the walk recorded them.
    private func recordedRoute(_ session: SessionRecord, track: [Coordinate]) -> PlannedRoute {
        let coords = Geo.thin(track)
        let lengthM = Geo.length(of: coords)
        let interval = 30.0
        var elevation: [Double]?
        let points = session.trackPoints.filter { $0.altitude != nil }
        if points.count >= max(2, session.trackPoints.count / 2) {
            var cumulative = [0.0]
            for i in 1..<points.count {
                cumulative.append(cumulative[i - 1] + Geo.distance(points[i - 1].coordinate, points[i].coordinate))
            }
            var samples: [Double] = []
            var j = 0
            var d = 0.0
            while d <= cumulative[cumulative.count - 1] {
                while j < cumulative.count - 2, cumulative[j + 1] < d { j += 1 }
                let span = cumulative[j + 1] - cumulative[j]
                let t = span > 0 ? (d - cumulative[j]) / span : 0
                let a = points[j].altitude!, b = points[j + 1].altitude!
                samples.append(a + (b - a) * min(max(t, 0), 1))
                d += interval
            }
            elevation = samples.count >= 2 ? samples : nil
        }
        return PlannedRoute(coords: coords, distanceKm: lengthM / 1000,
                            durationMin: session.end.timeIntervalSince(session.start) / 60,
                            elevation: elevation, elevationIntervalM: elevation == nil ? nil : interval,
                            source: .valhalla)
    }

    /// Names walks imported from Health before they were given names. A route made from one of
    /// them, and not renamed since, takes the walk's new name. Returns true if a route was renamed.
    private func nameImportedWalks() async -> Bool {
        let health = SessionSource.health.rawValue
        let unnamed = (try? context.fetch(FetchDescriptor<SessionRecord>(
            predicate: #Predicate { $0.sourceRaw == health && $0.name == nil },
            sortBy: [SortDescriptor(\.start)]
        ))) ?? []
        guard !unnamed.isEmpty else { return false }
        var taken = WalkNamer.takenNames(in: context)
        var renamed = false
        for session in unnamed {
            let name = await WalkNamer.shared.name(activity: session.activity, start: session.start,
                                                   at: session.trackPoints.first?.coordinate, taken: taken)
            session.name = name
            taken.insert(name)
            if session.routeReview == .created, let id = session.routeId,
               let route = try? context.fetch(FetchDescriptor<RouteRecord>(predicate: #Predicate { $0.id == id })).first,
               route.name == session.routeName {
                route.name = name
                route.updatedAt = .now
                // Every walk of that route shows its new name.
                for walk in (try? context.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.routeId == id }))) ?? [] {
                    walk.routeName = name
                }
                renamed = true
            }
        }
        try? context.save()
        return renamed
    }

    /// The walked path as a route, keeping the original's id, name and activity.
    private func proposal(from snapped: PlannedRoute, replacing route: RouteDTO) -> RouteDTO {
        var coords = snapped.coords
        let isLoop = coords.count > 2 && Geo.distance(coords[0], coords[coords.count - 1]) < 50
        var waypoints = Geo.waypoints(along: coords)
        if isLoop, waypoints.count > 2 {
            waypoints.removeLast()   // the planner closes loops itself
            coords[coords.count - 1] = coords[0]
        }
        return RouteDTO(
            id: route.id, name: route.name, activity: route.activity, waypoints: waypoints, isLoop: isLoop,
            coords: coords, distanceKm: snapped.distanceKm, durationMin: snapped.durationMin,
            elevGainM: snapped.elevGainM, elevProfile: snapped.elevation,
            elevationIntervalM: snapped.elevationIntervalM, updatedAt: .now
        )
    }

    func decide(_ decision: Decision, for session: SessionRecord) {
        guard let proposal = session.routeProposal else { return }
        do {
            switch decision {
            case .updateRoute:
                let id = proposal.id
                if let route = try context.fetch(FetchDescriptor<RouteRecord>(predicate: #Predicate { $0.id == id })).first {
                    route.update(from: proposal)
                } else {
                    context.insert(RouteRecord(proposal))
                }
                session.routeReview = .applied
            case .saveAsNewRoute:
                var copy = proposal
                copy.id = UUID()
                copy.name = "\(proposal.name) (walked)"
                context.insert(RouteRecord(copy))
                session.routeReview = .applied
            case .keepOriginal:
                session.routeReview = .dismissed
            }
            try context.save()
            if decision != .keepOriginal { sync.routesChanged() }   // the Watch gets the new version
        } catch {
            lastError = "Couldn't save the route: \(error.localizedDescription)"
        }
    }
}
