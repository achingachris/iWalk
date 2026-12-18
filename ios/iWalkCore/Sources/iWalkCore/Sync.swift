import Foundation

/// Phone → Watch: the whole route list. The Watch applies it only if `version` is newer
/// than what it has, then replaces its store, so deletes carry over.
public struct RouteBundle: Codable, Sendable {
    /// A millisecond timestamp, so always 64-bit: on 32-bit Watches (`arm64_32`) `Int` is too
    /// small and the bundle would fail to decode.
    public var version: Int64
    public var routes: [RouteDTO]
    /// Planned walks still to come; nil from older phone builds.
    public var plans: [PlannedWalkDTO]?

    public init(version: Int64, routes: [RouteDTO], plans: [PlannedWalkDTO]? = nil) {
        self.version = version
        self.routes = routes
        self.plans = plans
    }
}

/// A walk scheduled on the iPhone, shown on the Watch so it can be started there.
public struct PlannedWalkDTO: Codable, Sendable, Identifiable {
    public var id: UUID
    public var routeId: UUID?
    public var routeName: String
    public var activity: ActivityKind
    public var start: Date
    public var durationMin: Double
    public var distanceKm: Double
    public var latitude: Double
    public var longitude: Double

    public init(id: UUID, routeId: UUID?, routeName: String, activity: ActivityKind, start: Date, durationMin: Double,
                distanceKm: Double, latitude: Double, longitude: Double) {
        self.id = id
        self.routeId = routeId
        self.routeName = routeName
        self.activity = activity
        self.start = start
        self.durationMin = durationMin
        self.distanceKm = distanceKm
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// Phone → Watch: what the Watch's Stats screen needs. Sent as WatchConnectivity application
/// context (only the latest counts), not with the routes, so a new walk doesn't resend every route.
/// It carries walks, not totals: the Watch adds them up itself for the period and activity picked,
/// with its own clock, so a new day or week starts on time without the phone, and walks still
/// waiting in its outbox can be counted too.
public struct StatsSnapshot: Codable, Sendable, Equatable {
    public var computedAt: Date
    /// Walks with their names: every walk since `recentSince`, plus the latest few of each activity
    /// however old. Their ids let the Watch tell which of its own walks the phone already counts.
    public var walks: [WalkSummary]
    /// A week before the start of last month: enough for this week and this month when the period
    /// rolls over before the next snapshot.
    public var recentSince: Date
    /// Every walk from `historySince` up to `recentSince`, packed (`WalkEntry.pack`), for this
    /// year, past months and comparisons.
    public var history: Data
    public var historySince: Date
    /// The start of every week with at least one walk, by activity (raw value), packed dates.
    public var weeks: [String: Data]

    /// Splits `all` walks (any order) into recent walks, packed history and weeks.
    public init(walks all: [WalkSummary], computedAt: Date = .now, calendar: Calendar = .current) {
        let until = WalkStats.snapshotCutoff(now: computedAt, calendar: calendar)
        let since = min(WalkStats.historyStart(now: computedAt, calendar: calendar), until)
        self.computedAt = computedAt
        recentSince = until
        historySince = since
        let sorted = all.sorted { $0.start > $1.start }
        var recent = sorted.filter { $0.start >= until }
        var ids = Set(recent.map(\.id))
        for kind in ActivityKind.allCases {
            for walk in sorted.lazy.filter({ $0.activity == kind }).prefix(WalkStats.recentCount) where !ids.contains(walk.id) {
                recent.append(walk)
                ids.insert(walk.id)
            }
        }
        walks = recent.sorted { $0.start > $1.start }
        history = WalkEntry.pack(sorted.reversed().filter { $0.start >= since && $0.start < until }.map(WalkEntry.init))
        var byActivity: [ActivityKind: Set<Date>] = [:]
        for walk in all {
            if let week = WalkStats.weekStart(of: walk.start, calendar: calendar) { byActivity[walk.activity, default: []].insert(week) }
        }
        weeks = Dictionary(uniqueKeysWithValues: byActivity.map { ($0.key.rawValue, WalkEntry.pack(dates: $0.value.sorted())) })
    }

    /// Same walks, whenever it was worked out.
    public func hasSameContent(as other: StatsSnapshot) -> Bool {
        var other = other
        other.computedAt = computedAt
        return self == other
    }

    /// Every walk the snapshot counts, oldest history first.
    public var entries: [WalkEntry] {
        WalkEntry.unpack(history) + walks.filter { $0.start >= recentSince }.map(WalkEntry.init)
    }

    public var weekStarts: [ActivityKind: Set<Date>] {
        var result: [ActivityKind: Set<Date>] = [:]
        for (raw, data) in weeks {
            if let kind = ActivityKind(rawValue: raw) { result[kind] = Set(WalkEntry.unpackDates(data)) }
        }
        return result
    }

    /// Binary property list, so the packed data isn't inflated as base64. Application context is
    /// small: past `maxBytes` the oldest history is left out and `historySince` moves up to match.
    public func encoded(maxBytes: Int = 60_000) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var snapshot = self
        var data = try encoder.encode(snapshot)
        while data.count > maxBytes, !snapshot.history.isEmpty {
            var entries = WalkEntry.unpack(snapshot.history)
            let drop = max(1, entries.count * (data.count - maxBytes) / max(snapshot.history.count, 1) + entries.count / 10)
            entries.removeFirst(min(drop, entries.count))
            snapshot.history = WalkEntry.pack(entries)
            snapshot.historySince = entries.first.map { Calendar.current.startOfDay(for: $0.start) } ?? snapshot.recentSince
            data = try encoder.encode(snapshot)
        }
        return data
    }

    public init(encoded data: Data) throws {
        self = try PropertyListDecoder().decode(StatsSnapshot.self, from: data)
    }
}

/// One walk, as small as the Watch's Stats screen needs it.
public struct WalkSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var activity: ActivityKind
    public var start: Date
    public var end: Date
    public var distanceKm: Double

    public init(id: UUID, title: String, activity: ActivityKind, start: Date, end: Date, distanceKm: Double) {
        self.id = id
        self.title = title
        self.activity = activity
        self.start = start
        self.end = end
        self.distanceKm = distanceKm
    }

    public init(_ session: SessionDTO) {
        self.init(id: session.id, title: session.routeName ?? session.activity.title, activity: session.activity,
                  start: session.start, end: session.end, distanceKm: session.distanceKm)
    }

    public var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// Just what totals need: when, how long, how far, which activity.
public struct WalkEntry: Sendable, Equatable {
    public var start: Date
    public var duration: TimeInterval
    public var distanceKm: Double
    public var activity: ActivityKind

    public init(start: Date, duration: TimeInterval, distanceKm: Double, activity: ActivityKind) {
        self.start = start
        self.duration = duration
        self.distanceKm = distanceKm
        self.activity = activity
    }

    public init(_ walk: WalkSummary) {
        self.init(start: walk.start, duration: walk.duration, distanceKm: walk.distanceKm, activity: walk.activity)
    }

    private static let size = 25
    private static let kinds = ActivityKind.allCases

    /// 25 bytes a walk: start, duration and distance as exact doubles (so sums match the
    /// phone's to the metre), then the activity.
    public static func pack(_ entries: [WalkEntry]) -> Data {
        var data = Data(capacity: entries.count * size)
        for e in entries {
            append(e.start.timeIntervalSince1970.bitPattern, to: &data)
            append(e.duration.bitPattern, to: &data)
            append(e.distanceKm.bitPattern, to: &data)
            data.append(UInt8(kinds.firstIndex(of: e.activity) ?? 0))
        }
        return data
    }

    public static func unpack(_ data: Data) -> [WalkEntry] {
        data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count - size + 1, by: size).map { o in
                WalkEntry(start: Date(timeIntervalSince1970: double(bytes, o)), duration: double(bytes, o + 8),
                          distanceKm: double(bytes, o + 16), activity: kinds[min(Int(bytes[o + 24]), kinds.count - 1)])
            }
        }
    }

    public static func pack(dates: [Date]) -> Data {
        var data = Data(capacity: dates.count * 8)
        for d in dates { append(d.timeIntervalSince1970.bitPattern, to: &data) }
        return data
    }

    public static func unpackDates(_ data: Data) -> [Date] {
        data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count - 7, by: 8).map { Date(timeIntervalSince1970: double(bytes, $0)) }
        }
    }

    private static func append(_ value: UInt64, to data: inout Data) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }

    private static func double(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> Double {
        Double(bitPattern: UInt64(bigEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self)))
    }
}

/// Stats sums shared by the iPhone's Stats tab and the Watch, so both show the same numbers.
public enum WalkStats {
    /// How many of the latest walks the Watch lists (of each activity).
    public static let recentCount = 5

    /// The oldest walk a snapshot carries with its name: a week before the start of last month.
    public static func snapshotCutoff(now: Date = .now, calendar: Calendar = .current) -> Date {
        let month = calendar.dateInterval(of: .month, for: now)?.start ?? now
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: month) ?? month
        return calendar.date(byAdding: .day, value: -7, to: lastMonth) ?? lastMonth
    }

    /// The oldest walk a snapshot carries at all: a month before the start of last year, so this
    /// year and last year (up to the same day), and every month since, can be compared.
    public static func historyStart(now: Date = .now, calendar: Calendar = .current) -> Date {
        let year = calendar.dateInterval(of: .year, for: now)?.start ?? now
        let lastYear = calendar.date(byAdding: .year, value: -1, to: year) ?? year
        return calendar.date(byAdding: .month, value: -1, to: lastYear) ?? lastYear
    }

    public static func weekStart(of date: Date, calendar: Calendar = .current) -> Date? {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start
    }

    /// Weeks in a row with at least one walk, ending this week (or last week, while this week
    /// has no walk yet), and the longest such run ever. `weeks` are week starts.
    public static func weekStreaks(weeks: Set<Date>, now: Date = .now,
                                   calendar: Calendar = .current) -> (current: Int, longest: Int) {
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
}

/// Keys for WatchConnectivity file metadata and user-info dictionaries.
public enum SyncKey {
    public static let kind = "kind"
    public static let version = "version"
    public static let sessionId = "sessionId"
    public static let ackRouteVersion = "ackRouteVersion"
    /// Watch → phone: the route version the Watch actually has, sent when it starts up and when it
    /// is missing a route. Unlike an ack it can go down (the Watch app was reinstalled), so the
    /// phone takes it as is and resends when it's behind.
    public static let haveRouteVersion = "haveRouteVersion"
    /// Watch → phone: a Watch session arrived; the phone's live view of it can close.
    public static let endedSessionId = "endedSessionId"
    public static let startRouteId = "startRouteId"
    public static let startActivity = "startActivity"
    public static let startRequestedAt = "startRequestedAt"
    /// Phone → Watch application context: a `StatsSnapshot`, `encoded()`.
    public static let stats = "stats"

    /// Watch → phone live message: one piece of a finished walk (`SessionMessage`).
    public static let chunkIndex = "chunkIndex"
    public static let chunkCount = "chunkCount"
    public static let chunkData = "chunkData"

    public enum Kind {
        public static let routeBundle = "routeBundle"
        public static let session = "session"
        public static let sessionChunk = "sessionChunk"
    }
}

/// A finished Watch walk sent as live WatchConnectivity messages, so it reaches the iPhone (and
/// History) within seconds instead of whenever the system gets round to the outbox file (that has
/// taken hours). Messages are limited to about 64 KB and a long walk is bigger even compressed
/// (95 minutes: 276 KB of track, 72 KB compressed), so it goes in pieces that `SessionAssembler`
/// puts back together. The file is always sent too; the iPhone keeps whichever copy is complete first.
public enum SessionMessage {
    /// Well under the message limit, leaving room for the keys.
    static let chunkSize = 48_000

    public static func chunks(of session: SessionDTO) throws -> [[String: Any]] {
        let data = try (JSONCoding.encoder.encode(session) as NSData).compressed(using: .lzfse) as Data
        let count = max(1, (data.count + chunkSize - 1) / chunkSize)
        return (0..<count).map { i in
            [SyncKey.kind: SyncKey.Kind.sessionChunk,
             SyncKey.sessionId: session.id.uuidString,
             SyncKey.chunkIndex: i,
             SyncKey.chunkCount: count,
             SyncKey.chunkData: data.subdata(in: i * chunkSize ..< min(data.count, (i + 1) * chunkSize))]
        }
    }

    /// One piece, read from a received message.
    public struct Chunk: Sendable {
        public let sessionId: String
        public let index: Int
        public let count: Int
        public let data: Data

        public init?(message: [String: Any]) {
            guard message[SyncKey.kind] as? String == SyncKey.Kind.sessionChunk,
                  let id = message[SyncKey.sessionId] as? String,
                  let index = (message[SyncKey.chunkIndex] as? NSNumber)?.intValue,
                  let count = (message[SyncKey.chunkCount] as? NSNumber)?.intValue,
                  let data = message[SyncKey.chunkData] as? Data,
                  count > 0, (0..<count).contains(index) else { return nil }
            sessionId = id
            self.index = index
            self.count = count
            self.data = data
        }
    }
}

/// Puts a walk's `SessionMessage` pieces back together on the iPhone. Pieces of a walk that never
/// completes are dropped after a while; that walk still arrives as the outbox file.
public final class SessionAssembler {
    private var pending: [String: (count: Int, parts: [Int: Data], firstAt: Date)] = [:]

    public init() {}

    /// The walk, once its last missing piece arrives.
    public func add(_ chunk: SessionMessage.Chunk) -> SessionDTO? {
        pending = pending.filter { Date.now.timeIntervalSince($0.value.firstAt) < 600 }
        var entry = pending[chunk.sessionId] ?? (chunk.count, [:], .now)
        guard entry.count == chunk.count else { return nil }
        entry.parts[chunk.index] = chunk.data
        guard entry.parts.count == entry.count else {
            pending[chunk.sessionId] = entry
            return nil
        }
        pending[chunk.sessionId] = nil
        let data = (0..<entry.count).reduce(into: Data()) { $0.append(entry.parts[$1]!) }
        guard let json = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return try? JSONCoding.decoder.decode(SessionDTO.self, from: json)
    }
}

/// "Start this route on the Watch", sent by the iPhone just before it launches the Watch app
/// with `HKHealthStore.startWatchApp`. The workout configuration only carries the activity type,
/// so this tells the Watch which route to follow. Sent over WatchConnectivity (no internet).
public struct WatchStartRequest: Sendable, Equatable {
    public var routeId: UUID?
    public var activity: ActivityKind
    public var requestedAt: Date

    /// Requests older than this are ignored, so a late delivery never starts a stale route.
    public static let maxAge: TimeInterval = 120

    public init(routeId: UUID?, activity: ActivityKind, requestedAt: Date = .now) {
        self.routeId = routeId
        self.activity = activity
        self.requestedAt = requestedAt
    }

    public init?(userInfo: [String: Any]) {
        guard let raw = userInfo[SyncKey.startActivity] as? String, let activity = ActivityKind(rawValue: raw),
              let at = userInfo[SyncKey.startRequestedAt] as? Double else { return nil }
        self.activity = activity
        self.requestedAt = Date(timeIntervalSince1970: at)
        self.routeId = (userInfo[SyncKey.startRouteId] as? String).flatMap(UUID.init(uuidString:))
    }

    public var userInfo: [String: Any] {
        var info: [String: Any] = [SyncKey.startActivity: activity.rawValue,
                                   SyncKey.startRequestedAt: requestedAt.timeIntervalSince1970]
        if let routeId { info[SyncKey.startRouteId] = routeId.uuidString }
        return info
    }

    public var isFresh: Bool { Date.now.timeIntervalSince(requestedAt) < Self.maxAge }
}

/// What the iPhone asks of a Watch workout it mirrors: sent back over the same session's data channel.
public enum MirrorCommand: String, Codable, Sendable {
    case pause, resume, end
}

/// Live update the Watch sends to the iPhone over the mirrored workout session
/// (`sendToRemoteWorkoutSession`, iOS 17+). It carries all live stats, because the mirrored
/// `associatedWorkoutBuilder()` on iPhone needs iOS 26 and iWalk targets iOS 18.
public struct MirrorUpdate: Codable, Sendable {
    public var routeId: UUID?
    public var routeName: String?
    public var activity: ActivityKind
    public var sentAt: Date
    public var elapsedS: Double
    public var isPaused: Bool
    public var distanceKm: Double
    public var heartRate: Double?
    public var activeEnergyKcal: Double?
    public var latitude: Double?
    public var longitude: Double?
    public var remainingKm: Double?
    public var offRoute: Bool

    public init(routeId: UUID?, routeName: String?, activity: ActivityKind, sentAt: Date = .now, elapsedS: Double,
                isPaused: Bool, distanceKm: Double, heartRate: Double?, activeEnergyKcal: Double?,
                latitude: Double?, longitude: Double?, remainingKm: Double?, offRoute: Bool) {
        self.routeId = routeId
        self.routeName = routeName
        self.activity = activity
        self.sentAt = sentAt
        self.elapsedS = elapsedS
        self.isPaused = isPaused
        self.distanceKm = distanceKm
        self.heartRate = heartRate
        self.activeEnergyKcal = activeEnergyKcal
        self.latitude = latitude
        self.longitude = longitude
        self.remainingKm = remainingKm
        self.offRoute = offRoute
    }
}

/// GPX 1.1 export for a planned route.
public enum GPX {
    public static func document(for route: RouteDTO) -> String {
        var s = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="iWalk" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata><name>\(escape(route.name))</name></metadata>
          <trk>
            <name>\(escape(route.name))</name>
            <type>\(route.activity.rawValue)</type>
            <trkseg>

        """
        let elevation = route.elevProfile
        let geometry = RouteGeometry(route.coords)
        for (i, c) in route.coords.enumerated() {
            s += "      <trkpt lat=\"\(c.latitude)\" lon=\"\(c.longitude)\">"
            if let elevation, let interval = route.elevationIntervalM, interval > 0, !elevation.isEmpty {
                let idx = min(elevation.count - 1, Int((geometry.cumulative[i] / interval).rounded()))
                s += "<ele>\(String(format: "%.1f", elevation[idx]))</ele>"
            }
            s += "</trkpt>\n"
        }
        s += "    </trkseg>\n  </trk>\n</gpx>\n"
        return s
    }

    /// A recorded walk, with each point's time and GPS altitude.
    public static func document(name: String, activity: ActivityKind, track: [TrackPoint]) -> String {
        let iso = ISO8601DateFormatter()
        var s = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="iWalk" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata><name>\(escape(name))</name></metadata>
          <trk>
            <name>\(escape(name))</name>
            <type>\(activity.rawValue)</type>
            <trkseg>

        """
        for p in track {
            s += "      <trkpt lat=\"\(p.latitude)\" lon=\"\(p.longitude)\">"
            if let alt = p.altitude { s += "<ele>\(String(format: "%.1f", alt))</ele>" }
            s += "<time>\(iso.string(from: p.timestamp))</time></trkpt>\n"
        }
        s += "    </trkseg>\n  </trk>\n</gpx>\n"
        return s
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
