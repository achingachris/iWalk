import Foundation
import iWalkCore
import iWalkStore

/// Gives each saved route its own colour from `RouteStyle.palette`. Routes that overlap, cross
/// or run close to each other never share a colour, so they can be told apart on the map.
///
/// Deterministic, so a route has the same colour on every screen: each route prefers a colour
/// derived from its id and takes the next free one only when a nearby route already has it.
enum RouteColors {
    /// Routes count as touching when any part of one comes this close to the other.
    static let nearM = 60.0

    private static var cache: (key: String, value: [UUID: Int])?

    /// Palette index for each route.
    static func assign(_ routes: [RouteRecord]) -> [UUID: Int] {
        let key = routes.map { "\($0.id.uuidString)@\($0.updatedAt.timeIntervalSince1970)" }.sorted().joined(separator: ",")
        if let cache, cache.key == key { return cache.value }
        let value = assign(routes.map { (id: $0.id, coords: $0.coords) })
        cache = (key, value)
        return value
    }

    static func index(of id: UUID, in routes: [RouteRecord]) -> Int {
        assign(routes)[id] ?? preferredIndex(id)
    }

    static func assign(_ routes: [(id: UUID, coords: [Coordinate])]) -> [UUID: Int] {
        let count = RouteStyle.palette.count
        var result: [UUID: Int] = [:]
        var placed: [(id: UUID, geometry: RouteGeometry, box: Box)] = []
        // A fixed order (by id) keeps the result the same whichever order the routes arrive in.
        for route in routes.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            let box = Box(route.coords)
            let taken = Set(placed
                .filter { $0.box.intersects(box) && touches(route.coords, $0.geometry) }
                .compactMap { result[$0.id] })
            let preferred = preferredIndex(route.id)
            let pick = (0..<count).map { (preferred + $0) % count }.first { !taken.contains($0) } ?? preferred
            result[route.id] = pick
            placed.append((route.id, RouteGeometry(route.coords), box))
        }
        return result
    }

    /// A stable colour per route id (UUID's own hash changes between launches).
    static func preferredIndex(_ id: UUID) -> Int {
        let sum = withUnsafeBytes(of: id.uuid) { $0.reduce(0) { $0 &+ Int($1) } }
        return sum % RouteStyle.palette.count
    }

    /// True when about 40 points spread along `coords` include one within `nearM` of `other`.
    private static func touches(_ coords: [Coordinate], _ other: RouteGeometry) -> Bool {
        guard !coords.isEmpty else { return false }
        let step = max(1, coords.count / 40)
        return stride(from: 0, to: coords.count, by: step).contains { i in
            (other.nearest(to: coords[i])?.distanceM ?? .infinity) <= nearM
        }
    }

    /// A lat/lon bounding box, widened by about `nearM`, to skip routes that are far apart.
    private struct Box {
        var minLat = Double.infinity, maxLat = -Double.infinity
        var minLon = Double.infinity, maxLon = -Double.infinity

        init(_ coords: [Coordinate]) {
            for c in coords {
                minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
                minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
            }
            let pad = RouteColors.nearM / 111_000 * 1.5
            minLat -= pad; maxLat += pad; minLon -= pad; maxLon += pad
        }

        func intersects(_ o: Box) -> Bool {
            minLat <= o.maxLat && o.minLat <= maxLat && minLon <= o.maxLon && o.minLon <= maxLon
        }
    }
}
