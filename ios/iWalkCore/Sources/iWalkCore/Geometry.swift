import Foundation

public enum Geo {
    public static let earthRadiusM = 6_371_000.0

    /// Great-circle distance in metres.
    public static func distance(_ a: Coordinate, _ b: Coordinate) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadiusM * asin(min(1, sqrt(h)))
    }

    public static func length(of coords: [Coordinate]) -> Double {
        guard coords.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<coords.count { total += distance(coords[i - 1], coords[i]) }
        return total
    }

    /// Drops points closer than `minSpacingM` to the last kept one (always keeps the last point),
    /// then thins evenly if still above `maxPoints`. Keeps request sizes sane for long walks.
    public static func thin(_ coords: [Coordinate], minSpacingM: Double = 10, maxPoints: Int = 4000) -> [Coordinate] {
        guard coords.count > 2 else { return coords }
        var kept = [coords[0]]
        for c in coords.dropFirst().dropLast() where distance(kept[kept.count - 1], c) >= minSpacingM {
            kept.append(c)
        }
        kept.append(coords[coords.count - 1])
        guard kept.count > maxPoints else { return kept }
        let step = Double(kept.count - 1) / Double(maxPoints - 1)
        return (0..<maxPoints).map { kept[Int((Double($0) * step).rounded())] }
    }

    /// Waypoints for re-planning a path: the start, a point about every `everyM`, and the end,
    /// at most `maxCount` in total.
    public static func waypoints(along coords: [Coordinate], everyM: Double = 400, maxCount: Int = 20) -> [Coordinate] {
        guard let first = coords.first, let last = coords.last, coords.count > 1 else { return coords }
        let total = length(of: coords)
        let spacing = max(everyM, total / Double(max(1, maxCount - 1)))
        var result = [first]
        var sinceLast = 0.0
        for i in 1..<coords.count {
            sinceLast += distance(coords[i - 1], coords[i])
            if sinceLast >= spacing, i < coords.count - 1 {
                result.append(coords[i])
                sinceLast = 0
            }
        }
        result.append(last)
        return result
    }
}

/// Compares a recorded track with the planned route it followed.
public enum RouteComparison {
    public struct Result: Sendable, Equatable {
        /// Track length further than the threshold from the planned route, in metres.
        public var offRouteM: Double
        /// Total track length, in metres.
        public var trackM: Double

        /// True when the walk took a meaningfully different path: at least 250 m, or 15% of the
        /// walk, away from the route. Short GPS wobbles and brief detours don't count.
        public var differs: Bool {
            trackM >= 200 && (offRouteM >= 250 || offRouteM >= 0.15 * trackM)
        }
    }

    /// Runs on the device, no internet needed. A track segment counts as off-route when both of
    /// its ends are more than `thresholdM` from the planned route.
    public static func compare(track: [Coordinate], planned: RouteGeometry, thresholdM: Double = 40) -> Result {
        guard track.count > 1 else { return Result(offRouteM: 0, trackM: 0) }
        var off = 0.0, total = 0.0
        var prevOff = (planned.nearest(to: track[0])?.distanceM ?? 0) > thresholdM
        for i in 1..<track.count {
            let step = Geo.distance(track[i - 1], track[i])
            total += step
            let isOff = (planned.nearest(to: track[i])?.distanceM ?? 0) > thresholdM
            if isOff && prevOff { off += step }
            prevOff = isOff
        }
        return Result(offRouteM: off, trackM: total)
    }
}

/// Precomputed route geometry for fast "how far am I from the route, and how far along it" queries.
/// Uses a local equirectangular projection around the query point, accurate to well under a metre
/// at walking scales.
public struct RouteGeometry: Sendable {
    public let coords: [Coordinate]
    /// Cumulative distance in metres to each vertex.
    public let cumulative: [Double]

    public init(_ coords: [Coordinate]) {
        self.coords = coords
        var cum = [0.0]
        cum.reserveCapacity(coords.count)
        if coords.count > 1 {
            for i in 1..<coords.count { cum.append(cum[i - 1] + Geo.distance(coords[i - 1], coords[i])) }
        }
        self.cumulative = cum
    }

    public var totalLengthM: Double { cumulative.last ?? 0 }

    public struct Match: Sendable {
        /// Shortest distance from the point to the route, in metres.
        public let distanceM: Double
        /// Distance along the route to the closest point, in metres.
        public let alongM: Double
    }

    /// Progress-aware match for live tracking. Loops and out-and-back routes pass the same street
    /// twice, so the plain nearest point can jump to the wrong pass (for example "382 m remaining"
    /// at the start of a 3 km loop). Prefer the part of the route just ahead of `previousAlongM`,
    /// and fall back to the whole route only when that part is clearly not where we are.
    public func nearest(to p: Coordinate, after previousAlongM: Double?,
                        lookBehindM: Double = 100, lookAheadM: Double = 800) -> Match? {
        guard let previousAlongM else { return nearest(to: p) }
        let window = (previousAlongM - lookBehindM)...(previousAlongM + lookAheadM)
        if let local = nearest(to: p, within: window), local.distanceM <= 60 {
            return local
        }
        return nearest(to: p)
    }

    public func nearest(to p: Coordinate) -> Match? {
        nearest(to: p, within: nil)
    }

    private func nearest(to p: Coordinate, within window: ClosedRange<Double>?) -> Match? {
        guard let first = coords.first else { return nil }
        if coords.count == 1 {
            return Match(distanceM: Geo.distance(p, first), alongM: 0)
        }
        let mPerDegLat = Geo.earthRadiusM * .pi / 180
        let mPerDegLon = mPerDegLat * cos(p.latitude * .pi / 180)

        func project(_ c: Coordinate) -> (x: Double, y: Double) {
            ((c.longitude - p.longitude) * mPerDegLon, (c.latitude - p.latitude) * mPerDegLat)
        }

        var best = Double.greatestFiniteMagnitude
        var bestAlong = 0.0
        var found = false
        var a = project(coords[0])
        for i in 1..<coords.count {
            let b = project(coords[i])
            if let window, cumulative[i] < window.lowerBound || cumulative[i - 1] > window.upperBound {
                a = b
                continue
            }
            found = true
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            // The query point is the origin, so t is the projection of -a onto the segment.
            let t = len2 > 0 ? max(0, min(1, -(a.x * dx + a.y * dy) / len2)) : 0
            let cx = a.x + t * dx, cy = a.y + t * dy
            let d = (cx * cx + cy * cy).squareRoot()
            if d < best {
                best = d
                bestAlong = cumulative[i - 1] + t * (cumulative[i] - cumulative[i - 1])
            }
            a = b
        }
        return found ? Match(distanceM: best, alongM: bestAlong) : nil
    }
}

extension Geo {
    /// Initial bearing from `a` to `b`, in degrees clockwise from north (0..<360).
    public static func bearing(_ a: Coordinate, _ b: Coordinate) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180 / .pi
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Smallest angle between two bearings, in degrees (0...180).
    public static func turn(from a: Double, to b: Double) -> Double {
        abs(((b - a + 540).truncatingRemainder(dividingBy: 360)) - 180)
    }
}

/// A point on a route with the direction of travel there.
public struct RoutePosition: Sendable, Hashable {
    public let coordinate: Coordinate
    /// Degrees clockwise from north.
    public let bearing: Double
}

/// How a route's ends relate, shown as a badge on route cards.
public enum RouteShapeKind: String, Sendable {
    case loop, outAndBack, oneWay

    public var title: String {
        switch self {
        case .loop: "Loop"
        case .outAndBack: "Out and back"
        case .oneWay: "One way"
        }
    }

    public var systemImage: String {
        switch self {
        case .loop: "arrow.clockwise"
        case .outAndBack: "arrow.left.arrow.right"
        case .oneWay: "arrow.right"
        }
    }

    /// Start and end within `endsWithinM` make a loop, unless most of the way out is walked again
    /// on the way back, which makes it an out-and-back.
    public static func classify(_ coords: [Coordinate], endsWithinM: Double = 50) -> RouteShapeKind {
        guard let first = coords.first, let last = coords.last, coords.count > 2 else { return .oneWay }
        guard Geo.distance(first, last) <= endsWithinM else { return .oneWay }
        let geometry = RouteGeometry(coords)
        let half = geometry.totalLengthM / 2
        guard half > 100 else { return .loop }
        let back = RouteGeometry(Array(coords[geometry.index(atM: half)...]))
        var retraced = 0, samples = 0
        var d = 25.0
        while d < half {
            if let p = geometry.position(atM: d), let m = back.nearest(to: p.coordinate) {
                samples += 1
                if m.distanceM <= 30 { retraced += 1 }
            }
            d += 50
        }
        return samples > 0 && Double(retraced) / Double(samples) >= 0.7 ? .outAndBack : .loop
    }
}

extension RouteGeometry {
    /// Index of the vertex that ends the segment containing `m` metres along the route.
    func index(atM m: Double) -> Int {
        guard coords.count > 1 else { return 0 }
        let target = min(max(m, 0), totalLengthM)
        var lo = 1, hi = coords.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if cumulative[mid] < target { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The point `m` metres along the route (clamped to its ends), with the segment's bearing.
    public func position(atM m: Double) -> RoutePosition? {
        guard let first = coords.first else { return nil }
        guard coords.count > 1 else { return RoutePosition(coordinate: first, bearing: 0) }
        let target = min(max(m, 0), totalLengthM)
        let i = index(atM: target)
        let a = coords[i - 1], b = coords[i]
        let segment = cumulative[i] - cumulative[i - 1]
        let t = segment > 0 ? (target - cumulative[i - 1]) / segment : 0
        let c = Coordinate(latitude: a.latitude + t * (b.latitude - a.latitude),
                           longitude: a.longitude + t * (b.longitude - a.longitude))
        return RoutePosition(coordinate: c, bearing: Geo.bearing(a, b))
    }

    /// Points for direction chevrons, about every `everyM` metres. Skips spots where the route
    /// turns more than `maxTurnDeg` within 30 m either side, so chevrons never sit on a corner.
    public func directionMarks(everyM spacing: Double, maxTurnDeg: Double = 45) -> [RoutePosition] {
        guard spacing > 0, totalLengthM > spacing else { return [] }
        var marks: [RoutePosition] = []
        var d = spacing / 2
        while d < totalLengthM - 30 {
            if let before = position(atM: d - 30)?.coordinate,
               let at = position(atM: d)?.coordinate,
               let after = position(atM: d + 30)?.coordinate,
               Geo.turn(from: Geo.bearing(before, at), to: Geo.bearing(at, after)) <= maxTurnDeg {
                marks.append(RoutePosition(coordinate: at, bearing: Geo.bearing(before, after)))
            }
            d += spacing
        }
        return marks
    }
}

/// A latitude/longitude bounding box, for cheap "could these overlap?" checks before exact ones.
public struct GeoBox: Sendable, Hashable {
    public var minLat: Double, maxLat: Double, minLon: Double, maxLon: Double

    public init?(_ coords: [Coordinate]) {
        guard let first = coords.first else { return nil }
        minLat = first.latitude; maxLat = first.latitude
        minLon = first.longitude; maxLon = first.longitude
        for c in coords.dropFirst() {
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
        }
    }

    /// Grown by `m` metres on every side.
    public func padded(byM m: Double) -> GeoBox {
        let dLat = m / 111_320
        let dLon = m / (111_320 * max(cos((minLat + maxLat) / 2 * .pi / 180), 0.01))
        var box = self
        box.minLat -= dLat; box.maxLat += dLat
        box.minLon -= dLon; box.maxLon += dLon
        return box
    }

    public func intersects(_ other: GeoBox) -> Bool {
        minLat <= other.maxLat && other.minLat <= maxLat && minLon <= other.maxLon && other.minLon <= maxLon
    }
}

extension RouteGeometry {
    /// The nearest point in a short window just ahead of the last one. On out-and-back routes and
    /// loops the same street is on the route twice; the wide window of `nearest(to:after:)` lets
    /// GPS jitter swap between the two passes (at an out-and-back's turnaround, back and forth
    /// across 50%). Falls back to that wider search when the short window has nothing close.
    public func advance(to p: Coordinate, from previousAlongM: Double, movedM: Double) -> Match? {
        let ahead = max(60, movedM * 2 + 30)
        if let tight = nearest(to: p, within: (previousAlongM - 25)...(previousAlongM + ahead)), tight.distanceM <= 40 {
            return tight
        }
        return nearest(to: p, after: previousAlongM)
    }

    /// The route cut at a distance along it: the part behind and the part ahead.
    public func split(atAlongM along: Double) -> (done: [Coordinate], ahead: [Coordinate]) {
        guard coords.count > 1, along > 0 else { return ([], coords) }
        guard along < totalLengthM else { return (coords, []) }
        let i = cumulative.firstIndex { $0 >= along } ?? coords.count - 1
        let a = coords[i - 1], b = coords[i]
        let span = cumulative[i] - cumulative[i - 1]
        let t = span > 0 ? (along - cumulative[i - 1]) / span : 0
        let cut = Coordinate(latitude: a.latitude + (b.latitude - a.latitude) * t,
                             longitude: a.longitude + (b.longitude - a.longitude) * t)
        return (Array(coords[..<i]) + [cut], [cut] + Array(coords[i...]))
    }

    /// The point a distance along the route.
    public func point(atAlongM along: Double) -> Coordinate? {
        let parts = split(atAlongM: along)
        return parts.done.last ?? coords.first
    }
}

/// Live progress along a route, for the phone and the Watch. It only moves forward: once you've
/// been 1.6 km along, jitter can't take you back to 1.5 km and over a milestone again.
public struct RouteProgress: Sendable {
    public let geometry: RouteGeometry
    /// The furthest on-route point reached, in metres along the route.
    public private(set) var alongM: Double?
    private var anchorM: Double?
    private var lastMatchAlongM: Double?
    private var lastPoint: Coordinate?

    /// `startKnown`: the walk starts at the route's start. False when joining a walk part way.
    public init(_ coords: [Coordinate], startKnown: Bool = true) {
        geometry = RouteGeometry(coords)
        alongM = startKnown ? 0 : nil
        anchorM = alongM
    }

    public var remainingKm: Double {
        max(0, geometry.totalLengthM - (alongM ?? lastMatchAlongM ?? 0)) / 1000
    }

    /// Returns the match, so the caller can check how far off the route the point is.
    public mutating func update(_ p: Coordinate, onRouteWithinM threshold: Double) -> RouteGeometry.Match? {
        let moved = lastPoint.map { Geo.distance($0, p) } ?? 0
        lastPoint = p
        let match = anchorM.map { geometry.advance(to: p, from: $0, movedM: moved) } ?? geometry.nearest(to: p)
        guard let match else { return nil }
        lastMatchAlongM = match.alongM
        if match.distanceM <= threshold {
            anchorM = match.alongM
            alongM = max(alongM ?? 0, match.alongM)
        }
        return match
    }
}
