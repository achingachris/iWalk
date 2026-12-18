import Foundation
import SwiftData
import WatchConnectivity
import iWalkCore
import iWalkStore

/// Phone side of phone ↔ Watch sync over WatchConnectivity (Bluetooth / local Wi-Fi, no internet).
/// - Routes, phone → Watch: the whole list as one JSON file with a version number.
/// - Sessions, Watch → phone: one JSON file per session, upserted by id.
/// - Stats, phone → Watch: a small `StatsSnapshot` as application context, sent whenever the store
///   saves and the walks in it changed.
@Observable
final class PhoneSync: NSObject {
    private(set) var activationState: WCSessionActivationState = .notActivated
    private(set) var isPaired = false
    private(set) var isWatchAppInstalled = false
    private(set) var isReachable = false
    private(set) var outstandingTransfers = 0
    private(set) var lastSentAt: Date?
    private(set) var lastReceivedAt: Date?
    private(set) var lastError: String?

    private(set) var routesVersion: Int64 {
        didSet { UserDefaults.standard.set(routesVersion, forKey: "routesVersion") }
    }
    private(set) var ackedVersion: Int64 {
        didSet { UserDefaults.standard.set(ackedVersion, forKey: "ackedRouteVersion") }
    }

    private let context: ModelContext
    /// The stats the Watch was last sent, so a save that changed no walk sends nothing.
    private var sentStats: StatsSnapshot?
    private var statsTask: Task<Void, Never>?
    /// Watch walks arriving as live messages, in pieces.
    private let assembler = SessionAssembler()
    /// A route list the Watch hasn't confirmed this long after sending is treated as stuck: one
    /// sat in "transferring" for hours while every resend was skipped as already queued.
    private static let stuckAfter: TimeInterval = 120

    init(context: ModelContext) {
        self.context = context
        routesVersion = Int64(UserDefaults.standard.integer(forKey: "routesVersion"))
        ackedVersion = Int64(UserDefaults.standard.integer(forKey: "ackedRouteVersion"))
        super.init()
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        // Any save may be a walk recorded, imported from Health, arrived from the Watch, renamed or
        // deleted: one observer covers them all.
        NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.statsMayHaveChanged() }
        }
    }

    /// Called with each Watch walk as it arrives, so a live view of it can close.
    var onWatchSession: ((SessionDTO) -> Void)?

    /// Call after every route create / edit / rename / delete, and when planned walks change.
    /// Versions are timestamps, so they keep going up after the iPhone app is reinstalled; a plain
    /// counter would restart at 1 and the Watch would ignore every list as older than its own.
    func routesChanged() {
        routesVersion = max(routesVersion + 1, Self.nowVersion)
        sendRoutes()
    }

    private static var nowVersion: Int64 { Int64(Date.now.timeIntervalSince1970 * 1000) }

    private static let sentPlansKey = "plansSentFingerprint"

    /// What the Watch shows of the plans: which, when, what and where.
    private static func fingerprint(of plans: [PlannedWalkDTO]) -> String {
        plans.map { "\($0.id)|\($0.start.timeIntervalSince1970)|\($0.activity.rawValue)|\($0.routeId?.uuidString ?? "")|\($0.durationMin)" }
            .joined(separator: ",")
    }

    func sendRoutes() {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated,
              session.isPaired, session.isWatchAppInstalled else { return }
        do {
            let plans = try context.upcomingPlanDTOs()
            let bundle = RouteBundle(version: routesVersion, routes: try context.allRouteDTOs(), plans: plans)
            UserDefaults.standard.set(Self.fingerprint(of: plans), forKey: Self.sentPlansKey)
            let data = try JSONCoding.encoder.encode(bundle)
            let url = FileManager.default.temporaryDirectory.appending(path: "routes-v\(routesVersion).json")
            try data.write(to: url, options: .atomic)

            // Only the newest list matters: drop queued older ones so a burst of edits
            // while the Watch is away delivers just the latest version.
            for transfer in session.outstandingFileTransfers
            where transfer.file.metadata?[SyncKey.kind] as? String == SyncKey.Kind.routeBundle {
                transfer.cancel()
            }
            session.transferFile(url, metadata: [SyncKey.kind: SyncKey.Kind.routeBundle,
                                                 SyncKey.version: routesVersion])
            lastSentAt = .now
            refresh()
        } catch {
            lastError = "Could not send routes: \(error.localizedDescription)"
        }
    }

    /// Sends the Watch's stats a moment after the store saves, so a burst of saves (a Health
    /// import) sends once.
    func statsMayHaveChanged() {
        statsTask?.cancel()
        statsTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            sendStats()
        }
    }

    /// Works out the Watch's stats and sends them as application context when they changed, or
    /// always with `force` (the Watch app may have been reinstalled and lost them).
    func sendStats(force: Bool = false) {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated,
              session.isPaired, session.isWatchAppInstalled else { return }
        do {
            let snapshot = try statsSnapshot()
            if !force, let sentStats, sentStats.hasSameContent(as: snapshot) { return }
            try session.updateApplicationContext([SyncKey.stats: try snapshot.encoded()])
            sentStats = snapshot
        } catch {
            lastError = "Could not send stats: \(error.localizedDescription)"
        }
    }

    /// Every walk, all activities, for the Watch to sum by period and activity like Stats does.
    private func statsSnapshot() throws -> StatsSnapshot {
        var all = FetchDescriptor<SessionRecord>()
        all.propertiesToFetch = [\.id, \.start, \.end, \.distanceKm, \.activityRaw, \.name, \.routeName]
        return StatsSnapshot(walks: try context.fetch(all).map {
            WalkSummary(id: $0.id, title: $0.title, activity: $0.activity, start: $0.start, end: $0.end,
                        distanceKm: $0.distanceKm)
        })
    }

    /// True when a Watch with iWalk installed is paired, so "Start on Apple Watch" can work.
    var canStartOnWatch: Bool {
        activationState == .activated && isPaired && isWatchAppInstalled
    }

    /// Tells the Watch which route to follow. Sent as a live message when the Watch is reachable
    /// and always queued as user info as well; the Watch ignores duplicates and stale requests.
    func requestWatchStart(_ request: WatchStartRequest) {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated else { return }
        if session.isReachable {
            session.sendMessage(request.userInfo, replyHandler: nil, errorHandler: nil)
        }
        session.transferUserInfo(request.userInfo)
    }

    func refresh() {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        activationState = s.activationState
        guard s.activationState == .activated else { return }
        isPaired = s.isPaired
        isWatchAppInstalled = s.isWatchAppInstalled
        isReachable = s.isReachable
        outstandingTransfers = s.outstandingFileTransfers.count
    }

    /// Sends the routes again if the Watch hasn't confirmed the latest. Also called when iWalk comes
    /// to the front, so a transfer that failed earlier gets another go.
    func resendIfNeeded() {
        refresh()
        sendStats()
        // Plans added, changed or past since the last list (or changed somewhere that forgot to
        // call routesChanged) go out as a new version.
        if let plans = try? context.upcomingPlanDTOs(),
           Self.fingerprint(of: plans) != UserDefaults.standard.string(forKey: Self.sentPlansKey) {
            routesChanged()
            return
        }
        if ackedVersion < routesVersion {
            let alreadyQueued = WCSession.default.outstandingFileTransfers.contains {
                ($0.file.metadata?[SyncKey.version] as? NSNumber)?.int64Value == routesVersion
            }
            // Queued by an earlier launch (no lastSentAt) or long enough ago to be stuck: send a
            // fresh copy, which cancels the old one.
            let stuck = lastSentAt.map { Date.now.timeIntervalSince($0) > Self.stuckAfter } ?? true
            if !alreadyQueued || stuck { sendRoutes() }
        }
    }

    fileprivate func received(sessionData data: Data) {
        do {
            received(session: try JSONCoding.decoder.decode(SessionDTO.self, from: data))
        } catch {
            lastError = "Could not store a Watch session: \(error.localizedDescription)"
        }
    }

    /// A Watch walk, from the live message or the outbox file, whichever comes first. The second
    /// copy finds the walk already stored and changes nothing.
    fileprivate func received(session dto: SessionDTO) {
        do {
            try context.upsertSession(dto)
            lastReceivedAt = .now
            onWatchSession?(dto)
        } catch {
            lastError = "Could not store a Watch session: \(error.localizedDescription)"
        }
    }

    fileprivate func received(ack version: Int64) {
        ackedVersion = max(ackedVersion, version)
        refresh()
    }

    /// The Watch says which version it has. Taken as is, so a reinstalled Watch app (back to 0)
    /// gets the routes again.
    fileprivate func received(watchHas version: Int64) {
        ackedVersion = version
        if routesVersion == 0 { routesVersion = Self.nowVersion }
        sendStats(force: true)
        // The Watch is open and says it's behind, so whatever is queued for it isn't arriving:
        // send a fresh copy now instead of waiting on it.
        if ackedVersion < routesVersion {
            refresh()
            sendRoutes()
        } else {
            resendIfNeeded()
        }
    }

    fileprivate func received(chunk: SessionMessage.Chunk) {
        if let session = assembler.add(chunk) { received(session: session) }
    }

    fileprivate func received(userInfo: [String: Int64]) {
        if let version = userInfo[SyncKey.haveRouteVersion] { received(watchHas: version) }
        if let version = userInfo[SyncKey.ackRouteVersion] { received(ack: version) }
    }
}

extension PhoneSync: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in self.resendIfNeeded() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in self.refresh() }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // Switching to another Watch: reactivate for the new one.
        WCSession.default.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.resendIfNeeded() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.resendIfNeeded() }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        // A piece of a finished Watch walk (`SessionMessage`), so it shows in History right away.
        if let chunk = SessionMessage.Chunk(message: message) {
            Task { @MainActor in self.received(chunk: chunk) }
            return
        }
        let info = message.compactMapValues { ($0 as? NSNumber)?.int64Value }
        Task { @MainActor in self.received(userInfo: info) }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The file is deleted when this method returns, so read it synchronously here.
        guard file.metadata?[SyncKey.kind] as? String == SyncKey.Kind.session,
              let data = try? Data(contentsOf: file.fileURL) else { return }
        Task { @MainActor in self.received(sessionData: data) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let info = userInfo.compactMapValues { ($0 as? NSNumber)?.int64Value }
        Task { @MainActor in self.received(userInfo: info) }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let url = fileTransfer.file.fileURL
        let version = (fileTransfer.file.metadata?[SyncKey.version] as? NSNumber)?.int64Value
        let message = error.map { "Transfer failed: \($0.localizedDescription)" }
        try? FileManager.default.removeItem(at: url)
        Task { @MainActor in
            self.refresh()
            // Older lists are cancelled on purpose when a newer one is queued; only the latest counts.
            guard let message, version == self.routesVersion else { return }
            self.lastError = message
            try? await Task.sleep(for: .seconds(30))
            self.resendIfNeeded()
        }
    }
}
