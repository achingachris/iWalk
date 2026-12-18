import Foundation
import SwiftData
import WatchConnectivity
import iWalkCore
import iWalkStore

/// Watch side of phone ↔ Watch sync (no internet needed).
/// - Receives the route list; applies it only if its version is newer, then acks the version.
/// - Sends each finished session from an outbox file, deleting it only after a successful transfer.
/// - Keeps the phone's latest stats (application context) plus the walks recorded here that the
///   phone hasn't counted yet, so Stats is right straight after a walk.
@Observable
final class WatchSync: NSObject {
    private(set) var activationState: WCSessionActivationState = .notActivated
    private(set) var isReachable = false
    private(set) var outstandingTransfers = 0
    private(set) var outboxCount = 0
    private(set) var lastRoutesAt: Date?
    private(set) var lastSessionSentAt: Date?
    private(set) var lastError: String?

    /// Int64, not Int: versions are millisecond timestamps and `Int` is 32-bit on most Watches.
    private(set) var appliedVersion: Int64 {
        didSet { UserDefaults.standard.set(appliedVersion, forKey: "appliedRouteVersion") }
    }

    /// The phone's latest stats; nil until it has sent some.
    private(set) var stats: StatsSnapshot? {
        didSet { statsEntries = stats?.entries ?? []; statsWeeks = stats?.weekStarts ?? [:] }
    }
    /// The snapshot's walks and weeks unpacked once, not on every redraw.
    private(set) var statsEntries: [WalkEntry] = []
    private(set) var statsWeeks: [ActivityKind: Set<Date>] = [:]
    /// Walks recorded on this Watch that the phone's stats don't include yet.
    private(set) var localWalks: [LocalWalk] = [] {
        didSet { try? JSONCoding.encoder.encode(localWalks).write(to: Self.localWalksURL, options: .atomic) }
    }

    /// A walk recorded here, and when the phone confirmed it arrived.
    struct LocalWalk: Codable, Equatable {
        var walk: WalkSummary
        var deliveredAt: Date?
    }

    private let context: ModelContext

    /// Called when the iPhone asks the Watch to start a route.
    var onStartRequest: ((WatchStartRequest) -> Void)?
    /// Called after a newer route list was applied.
    var onRoutesUpdated: (() -> Void)?

    init(context: ModelContext) {
        self.context = context
        // Not `integer(forKey:)`, which returns a 32-bit Int here and can't hold the version.
        appliedVersion = (UserDefaults.standard.object(forKey: "appliedRouteVersion") as? NSNumber)?.int64Value ?? 0
        let saved = (try? Data(contentsOf: Self.statsURL)).flatMap { try? StatsSnapshot(encoded: $0) }
        stats = saved
        statsEntries = saved?.entries ?? []
        statsWeeks = saved?.weekStarts ?? [:]
        localWalks = (try? Data(contentsOf: Self.localWalksURL))
            .flatMap { try? JSONCoding.decoder.decode([LocalWalk].self, from: $0) } ?? []
        super.init()
        refreshOutboxCount()
    }

    private static var statsURL: URL { URL.documentsDirectory.appending(path: "stats.plist") }
    private static var localWalksURL: URL { URL.documentsDirectory.appending(path: "local-walks.json") }

    static var outboxURL: URL {
        let url = URL.documentsDirectory.appending(path: "outbox", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Writes the session to the outbox first, so it survives a force-quit before the transfer finishes.
    func send(_ session: SessionDTO) {
        do {
            let url = Self.outboxURL.appending(path: "\(session.id.uuidString).json")
            try JSONCoding.encoder.encode(session).write(to: url, options: .atomic)
            localWalks.append(LocalWalk(walk: WalkSummary(session)))
            refreshOutboxCount()
            flushOutbox()
            sendNow(session)
        } catch {
            lastError = "Could not queue the session: \(error.localizedDescription)"
        }
    }

    /// Also sends the walk as live messages when the iPhone is in range. That wakes the iPhone app
    /// and shows the walk in History right away; file transfers can take minutes, or sit for hours.
    /// The outbox file stays queued either way, so a lost message loses nothing.
    private func sendNow(_ session: SessionDTO) {
        let wc = WCSession.default
        guard WCSession.isSupported(), wc.activationState == .activated, wc.isReachable,
              let chunks = try? SessionMessage.chunks(of: session) else { return }
        // No error handler: it would run on WCSession's queue, and the outbox file is the fallback.
        for chunk in chunks { wc.sendMessage(chunk, replyHandler: nil, errorHandler: nil) }
    }

    /// Sends every walk still in the outbox as live messages too, so a walk whose file transfer is
    /// stuck reaches the iPhone the next time this app is open with the iPhone in range.
    private func resendOutboxLive() {
        guard WCSession.default.isReachable else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.outboxURL, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file), let session = try? JSONCoding.decoder.decode(SessionDTO.self, from: data) {
                sendNow(session)
            }
        }
    }

    /// Tells the iPhone which route version the Watch has, so it resends when the Watch is behind
    /// (for example after the Watch app was reinstalled, or a route it was asked to follow is missing).
    func requestRoutes() {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated else { return }
        let info = [SyncKey.haveRouteVersion: appliedVersion]
        if session.isReachable {
            // WCSession runs the error handler on its own background queue, so the closure must not
            // inherit this method's MainActor isolation (that traps at runtime).
            session.sendMessage(info, replyHandler: nil) { @Sendable _ in
                WCSession.default.transferUserInfo(info)
            }
        } else {
            session.transferUserInfo(info)
        }
    }

    /// Brings things up to date when the app comes to the front or the phone comes into range:
    /// resends walks still waiting in the outbox, as files and as live messages.
    func catchUp() {
        refresh()
        flushOutbox()
        resendOutboxLive()
    }

    /// Queues every outbox file that is not already being transferred.
    func flushOutbox() {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated else { return }
        let inFlight = Set(session.outstandingFileTransfers.compactMap { $0.file.metadata?[SyncKey.sessionId] as? String })
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.outboxURL, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            let id = file.deletingPathExtension().lastPathComponent
            guard !inFlight.contains(id) else { continue }
            session.transferFile(file, metadata: [SyncKey.kind: SyncKey.Kind.session, SyncKey.sessionId: id])
        }
        refresh()
    }

    func refresh() {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        activationState = s.activationState
        guard s.activationState == .activated else { return }
        isReachable = s.isReachable
        outstandingTransfers = s.outstandingFileTransfers.count
    }

    private func refreshOutboxCount() {
        outboxCount = ((try? FileManager.default.contentsOfDirectory(at: Self.outboxURL, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.count
    }

    fileprivate func received(routeBundle data: Data) {
        do {
            let bundle = try JSONCoding.decoder.decode(RouteBundle.self, from: data)
            if bundle.version > appliedVersion {
                try context.replaceRoutes(with: bundle.routes)
                if let plans = bundle.plans { try context.replacePlans(with: plans) }
                appliedVersion = bundle.version
                lastRoutesAt = .now
                onRoutesUpdated?()
            }
            // Ack what we have, even for an older bundle, so the phone stops resending.
            WCSession.default.transferUserInfo([SyncKey.ackRouteVersion: appliedVersion])
        } catch {
            lastError = "Could not apply routes: \(error.localizedDescription)"
        }
    }

    fileprivate func received(statsData data: Data) {
        guard let snapshot = try? StatsSnapshot(encoded: data) else { return }
        // Application context only ever brings the latest, but a stored one may be newer.
        if let stats, stats.computedAt > snapshot.computedAt { return }
        stats = snapshot
        try? data.write(to: Self.statsURL, options: .atomic)
        dropDeliveredFromOutbox()
        pruneLocalWalks()
    }

    /// Walks the phone's stats list have arrived there (usually as live messages), so their outbox
    /// files are done with: stop any transfer of them still queued and delete them.
    private func dropDeliveredFromOutbox() {
        let arrived = Set(stats?.walks.map(\.id.uuidString) ?? [])
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.outboxURL, includingPropertiesForKeys: nil)) ?? []
        let delivered = files.filter { $0.pathExtension == "json" && arrived.contains($0.deletingPathExtension().lastPathComponent) }
        guard !delivered.isEmpty else { return }
        let ids = Set(delivered.map { $0.deletingPathExtension().lastPathComponent })
        if WCSession.isSupported(), WCSession.default.activationState == .activated {
            for transfer in WCSession.default.outstandingFileTransfers
            where (transfer.file.metadata?[SyncKey.sessionId] as? String).map(ids.contains) == true {
                transfer.cancel()
            }
        }
        for file in delivered { try? FileManager.default.removeItem(at: file) }
        lastSessionSentAt = .now
        lastError = nil
        refreshOutboxCount()
        refresh()
    }

    /// Drops local walks the phone's stats now count: ones it lists, and ones it received a while
    /// before working the stats out (a walk deleted on the phone right away isn't listed, but
    /// shouldn't stay counted here). Very old ones go too.
    private func pruneLocalWalks() {
        let counted = Set(stats?.walks.map(\.id) ?? [])
        let computedAt = stats?.computedAt ?? .distantPast
        let tooOld = Date.now.addingTimeInterval(-62 * 24 * 3600)
        let kept = localWalks.filter { local in
            !counted.contains(local.walk.id)
                && !(local.deliveredAt.map { computedAt > $0.addingTimeInterval(60) } ?? false)
                && local.walk.end > tooOld
        }
        if kept != localWalks { localWalks = kept }
    }

    fileprivate func transferFinished(sessionId: String?, error: String?) {
        let stillQueued = sessionId.map {
            FileManager.default.fileExists(atPath: Self.outboxURL.appending(path: "\($0).json").path)
        } ?? true
        if let error {
            // A transfer cancelled because the walk already arrived by message isn't a failure.
            if stillQueued { lastError = "Session transfer failed: \(error)" }
        } else if let sessionId {
            try? FileManager.default.removeItem(at: Self.outboxURL.appending(path: "\(sessionId).json"))
            // Still counted here until the phone's stats include it.
            if let index = localWalks.firstIndex(where: { $0.walk.id.uuidString == sessionId }) {
                localWalks[index].deliveredAt = .now
            }
            lastSessionSentAt = .now
            lastError = nil
        }
        refreshOutboxCount()
        refresh()
    }
}

extension WatchSync: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        // The latest stats the phone sent while this app wasn't running.
        let stats = session.receivedApplicationContext[SyncKey.stats] as? Data
        Task { @MainActor in
            if let stats { self.received(statsData: stats) }
            self.refresh()
            self.flushOutbox()
            self.requestRoutes()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let stats = applicationContext[SyncKey.stats] as? Data else { return }
        Task { @MainActor in self.received(statsData: stats) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.catchUp() }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The file is deleted when this method returns, so read it synchronously here.
        guard file.metadata?[SyncKey.kind] as? String == SyncKey.Kind.routeBundle,
              let data = try? Data(contentsOf: file.fileURL) else { return }
        Task { @MainActor in self.received(routeBundle: data) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let request = WatchStartRequest(userInfo: message) else { return }
        Task { @MainActor in self.onStartRequest?(request) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let request = WatchStartRequest(userInfo: userInfo) else { return }
        Task { @MainActor in self.onStartRequest?(request) }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let id = fileTransfer.file.metadata?[SyncKey.sessionId] as? String
        let message = error?.localizedDescription
        Task { @MainActor in self.transferFinished(sessionId: id, error: message) }
    }
}
