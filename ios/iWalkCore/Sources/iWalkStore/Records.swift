import Foundation
import SwiftData
import iWalkCore

/// SwiftData record for a planned route. Coordinate arrays are stored as JSON blobs.
@Model
public final class RouteRecord {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var activityRaw: String
    public var isLoop: Bool
    public var distanceKm: Double
    public var durationMin: Double
    public var elevGainM: Double?
    public var elevationIntervalM: Double?
    public var updatedAt: Date
    @Attribute(.externalStorage) public var waypointsData: Data
    @Attribute(.externalStorage) public var coordsData: Data
    public var elevProfileData: Data?
    /// The Spotify playlist that starts with this route (phone only, never synced).
    public var playlistURI: String? = nil
    public var playlistName: String? = nil
    public var playlistImageURL: String? = nil

    public init(_ dto: RouteDTO) {
        id = dto.id
        name = dto.name
        activityRaw = dto.activity.rawValue
        isLoop = dto.isLoop
        distanceKm = dto.distanceKm
        durationMin = dto.durationMin
        elevGainM = dto.elevGainM
        elevationIntervalM = dto.elevationIntervalM
        updatedAt = dto.updatedAt
        waypointsData = (try? JSONCoding.encoder.encode(dto.waypoints)) ?? Data()
        coordsData = (try? JSONCoding.encoder.encode(dto.coords)) ?? Data()
        elevProfileData = dto.elevProfile.flatMap { try? JSONCoding.encoder.encode($0) }
    }

    public func update(from dto: RouteDTO) {
        name = dto.name
        activityRaw = dto.activity.rawValue
        isLoop = dto.isLoop
        distanceKm = dto.distanceKm
        durationMin = dto.durationMin
        elevGainM = dto.elevGainM
        elevationIntervalM = dto.elevationIntervalM
        updatedAt = dto.updatedAt
        waypointsData = (try? JSONCoding.encoder.encode(dto.waypoints)) ?? Data()
        coordsData = (try? JSONCoding.encoder.encode(dto.coords)) ?? Data()
        elevProfileData = dto.elevProfile.flatMap { try? JSONCoding.encoder.encode($0) }
    }

    public var activity: ActivityKind { ActivityKind(rawValue: activityRaw) ?? .walk }

    public var coords: [Coordinate] {
        (try? JSONCoding.decoder.decode([Coordinate].self, from: coordsData)) ?? []
    }

    public var dto: RouteDTO {
        RouteDTO(
            id: id, name: name, activity: activity,
            waypoints: (try? JSONCoding.decoder.decode([Coordinate].self, from: waypointsData)) ?? [],
            isLoop: isLoop, coords: coords, distanceKm: distanceKm, durationMin: durationMin,
            elevGainM: elevGainM,
            elevProfile: elevProfileData.flatMap { try? JSONCoding.decoder.decode([Double].self, from: $0) },
            elevationIntervalM: elevationIntervalM, updatedAt: updatedAt
        )
    }
}

/// SwiftData record for a recorded session. Created once, never edited.
@Model
public final class SessionRecord {
    @Attribute(.unique) public var id: UUID
    public var routeId: UUID?
    public var routeName: String?
    public var activityRaw: String
    public var start: Date
    public var end: Date
    public var distanceKm: Double
    public var avgHR: Double?
    public var activeEnergyKcal: Double?
    public var healthKitUUID: UUID?
    public var sourceRaw: String
    @Attribute(.externalStorage) public var trackData: Data
    /// Route review state (`RouteReview`); nil until the walk has been compared with its route.
    public var routeReviewRaw: String? = nil
    /// The walked path snapped to OSM paths, offered as a replacement for the saved route.
    @Attribute(.externalStorage) public var routeProposalData: Data? = nil
    /// The walk's own name, for walks imported from Apple Health (which have none).
    /// iWalk's own walks are named after their route.
    public var name: String? = nil
    /// Marked with the heart in History.
    public var isFavorite: Bool = false
    /// The songs heard on the walk (JSON, from Spotify), and their mood in a few words.
    public var musicData: Data? = nil
    public var musicMood: String? = nil
    /// When the walk's music was looked up; nil until then.
    public var musicCheckedAt: Date? = nil

    public init(_ dto: SessionDTO) {
        id = dto.id
        routeId = dto.routeId
        routeName = dto.routeName
        activityRaw = dto.activity.rawValue
        start = dto.start
        end = dto.end
        distanceKm = dto.distanceKm
        avgHR = dto.avgHR
        activeEnergyKcal = dto.activeEnergyKcal
        healthKitUUID = dto.healthKitUUID
        sourceRaw = dto.source.rawValue
        trackData = (try? JSONCoding.encoder.encode(dto.trackPoints)) ?? Data()
    }

    public var activity: ActivityKind { ActivityKind(rawValue: activityRaw) ?? .walk }
    public var source: SessionSource { SessionSource(rawValue: sourceRaw) ?? .phone }

    public var trackPoints: [TrackPoint] {
        (try? JSONCoding.decoder.decode([TrackPoint].self, from: trackData)) ?? []
    }

    public var routeReview: RouteReview? {
        get { routeReviewRaw.flatMap(RouteReview.init(rawValue:)) }
        set { routeReviewRaw = newValue?.rawValue }
    }

    public var routeProposal: RouteDTO? {
        get { routeProposalData.flatMap { try? JSONCoding.decoder.decode(RouteDTO.self, from: $0) } }
        set { routeProposalData = newValue.flatMap { try? JSONCoding.encoder.encode($0) } }
    }
}

/// A photo, video, voice note or text note added to a walk, during it or afterwards. Photo, video
/// and audio files live in the app's Media folder (`fileName`).
@Model
public final class WalkMedia {
    public enum Kind: String, Sendable { case photo, video, audio, note }

    @Attribute(.unique) public var id: UUID
    /// The walk it belongs to; nil while it was captured during a walk that isn't saved yet.
    public var sessionId: UUID?
    public var kindRaw: String
    public var fileName: String?
    public var text: String?
    public var capturedAt: Date
    public var latitude: Double?
    public var longitude: Double?
    public var durationS: Double?
    /// The Photos library item it came from, so it isn't suggested again.
    public var sourceID: String?

    public init(id: UUID = UUID(), sessionId: UUID?, kind: Kind, fileName: String? = nil, text: String? = nil,
                capturedAt: Date = .now, coordinate: Coordinate? = nil, durationS: Double? = nil,
                sourceID: String? = nil) {
        self.sourceID = sourceID
        self.id = id
        self.sessionId = sessionId
        kindRaw = kind.rawValue
        self.fileName = fileName
        self.text = text
        self.capturedAt = capturedAt
        latitude = coordinate?.latitude
        longitude = coordinate?.longitude
        self.durationS = durationS
    }

    public var kind: Kind { Kind(rawValue: kindRaw) ?? .note }

    public var coordinate: Coordinate? {
        get { latitude.flatMap { lat in longitude.map { Coordinate(latitude: lat, longitude: $0) } } }
        set { latitude = newValue?.latitude; longitude = newValue?.longitude }
    }
}

/// Whether a finished walk matched its saved route.
public enum RouteReview: String, Sendable {
    /// Walked the route (or close enough).
    case matched
    /// Took a different path; a snapped replacement is waiting for the user.
    case pending
    /// The user updated the route or saved the walked path as a new route.
    case applied
    /// The user kept the original route (or the route no longer exists, or the walk was too short).
    case dismissed
    /// A walk without a planned route was saved as a new route.
    case created
    /// A walk without a planned route that followed none of the saved ones; waiting for the
    /// user to save it as a route (or not).
    case awaitingSave
}

/// A walk scheduled for later on a saved route, from the forecast sheet. Shown with a countdown
/// in the Planned tab; a notification reminds before it starts.
@Model
public final class PlannedWalk {
    @Attribute(.unique) public var id: UUID = UUID()
    public var routeId: UUID?
    public var routeName: String = ""
    public var activityRaw: String = ActivityKind.walk.rawValue
    public var start: Date = Date.now
    public var durationMin: Double = 0
    public var distanceKm: Double = 0
    /// Where the route starts, for the forecast.
    public var latitude: Double = 0
    public var longitude: Double = 0
    /// Minutes before the start that the notification comes; nil for none.
    public var remindMinutes: Int? = 30
    public var createdAt: Date = Date.now
    /// The walk that did it, once one of this route starts near the planned time.
    public var sessionId: UUID?
    /// The Spotify playlist for this walk; when nil, the route's own playlist plays.
    public var playlistURI: String? = nil
    public var playlistName: String? = nil
    public var playlistImageURL: String? = nil

    public init(routeId: UUID?, routeName: String, activity: ActivityKind, start: Date, durationMin: Double,
                distanceKm: Double, startCoordinate: Coordinate, remindMinutes: Int?) {
        self.routeId = routeId
        self.routeName = routeName
        activityRaw = activity.rawValue
        self.start = start
        self.durationMin = durationMin
        self.distanceKm = distanceKm
        latitude = startCoordinate.latitude
        longitude = startCoordinate.longitude
        self.remindMinutes = remindMinutes
    }

    public var activity: ActivityKind { ActivityKind(rawValue: activityRaw) ?? .walk }
    public var startCoordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }

    public var dto: PlannedWalkDTO {
        PlannedWalkDTO(id: id, routeId: routeId, routeName: routeName, activity: activity, start: start,
                       durationMin: durationMin, distanceKm: distanceKm, latitude: latitude, longitude: longitude)
    }

    public convenience init(_ dto: PlannedWalkDTO) {
        self.init(routeId: dto.routeId, routeName: dto.routeName, activity: dto.activity, start: dto.start,
                  durationMin: dto.durationMin, distanceKm: dto.distanceKm,
                  startCoordinate: Coordinate(latitude: dto.latitude, longitude: dto.longitude), remindMinutes: nil)
        id = dto.id
    }
    public var end: Date { start.addingTimeInterval(max(durationMin, 15) * 60) }
}

public enum iWalkSchema {
    public static let models: [any PersistentModel.Type] = [RouteRecord.self, SessionRecord.self, WalkMedia.self,
                                                            PlannedWalk.self]

    @MainActor
    public static func makeContainer() -> ModelContainer {
        do {
            return try ModelContainer(for: Schema(models))
        } catch {
            fatalError("Could not open the iWalk store: \(error)")
        }
    }
}

extension ModelContext {
    /// Insert or ignore by `id`, so a session delivered twice over WatchConnectivity is stored once.
    /// A copy of the same workout imported earlier from Apple Health is replaced by this session.
    @discardableResult
    public func upsertSession(_ dto: SessionDTO) throws -> Bool {
        let id = dto.id
        let existing = try fetchCount(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id }))
        guard existing == 0 else { return false }
        var favorite = false
        if let workout = dto.healthKitUUID, dto.source != .health {
            let health = SessionSource.health.rawValue
            for imported in try fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate {
                $0.healthKitUUID == workout && $0.sourceRaw == health
            })) {
                // Keep the photos and notes added to the Health copy, and its favourite.
                let oldId = imported.id
                for media in try fetch(FetchDescriptor<WalkMedia>(predicate: #Predicate { $0.sessionId == oldId })) {
                    media.sessionId = id
                }
                favorite = favorite || imported.isFavorite
                delete(imported)
            }
        }
        let record = SessionRecord(dto)
        record.isFavorite = favorite
        insert(record)
        try save()
        return true
    }

    /// Replace the whole route store with `routes` (used by the Watch when a newer bundle arrives).
    public func replaceRoutes(with routes: [RouteDTO]) throws {
        try delete(model: RouteRecord.self)
        for r in routes { insert(RouteRecord(r)) }
        try save()
    }

    /// Replace the planned walks with the phone's (used by the Watch).
    public func replacePlans(with plans: [PlannedWalkDTO]) throws {
        try delete(model: PlannedWalk.self)
        for plan in plans { insert(PlannedWalk(plan)) }
        try save()
    }

    /// Planned walks that haven't ended yet, for the Watch.
    public func upcomingPlanDTOs() throws -> [PlannedWalkDTO] {
        let cutoff = Date.now.addingTimeInterval(-3 * 3600)
        return try fetch(FetchDescriptor<PlannedWalk>(predicate: #Predicate { $0.start > cutoff },
                                                      sortBy: [SortDescriptor(\.start)])).map(\.dto)
    }

    public func allRouteDTOs() throws -> [RouteDTO] {
        try fetch(FetchDescriptor<RouteRecord>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])).map(\.dto)
    }
}
