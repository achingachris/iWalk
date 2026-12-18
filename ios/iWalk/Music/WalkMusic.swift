import Foundation
import SwiftData
import UIKit
import iWalkCore
import iWalkStore

/// Spotify on walks:
/// - starts the route's playlist when a walk, hike or run on it starts (on the iPhone or the Watch),
/// - shows what's playing on the live screen and keeps a log of the songs heard,
/// - after the walk, stores its songs and their "Music Mood" on the session.
///
/// What's playing comes from App Remote (`SpotifyRemote`), a direct link to the Spotify app that
/// works with no internet, so a downloaded playlist is followed on a walk with no signal. Without
/// that link (Spotify not running, or a sign-in from before iWalk asked for it) iWalk falls back to
/// asking the Web API every few seconds, which needs internet; then the songs played offline still
/// reach the walk afterwards from Spotify's recently played list (see `summarizePending`).
@Observable
final class WalkMusic {
    struct NowPlaying: Equatable {
        var play: MusicPlay
        var isPlaying: Bool
        var checkedAt: Date
    }

    let spotify: SpotifyClient
    let remote = SpotifyRemote()
    private let context: ModelContext
    private let network: NetworkMonitor

    private(set) var nowPlaying: NowPlaying?
    /// A note for the live screen, such as why the playlist didn't start.
    private(set) var message: String?
    private(set) var isLive = false
    /// On a walk with no internet: what's playing can't be seen until it's back.
    var isOfflineDuringWalk: Bool { isLive && spotify.isConnected && !network.isOnline && !remote.isConnected }

    private var pollTask: Task<Void, Never>?
    private var startedPlaylistForWalk = false
    /// Songs heard on recent walks, newest last; kept for two days so a Watch walk that syncs late
    /// still finds its songs.
    private var log: [MusicPlay]

    private static let pollInterval: Duration = .seconds(15)
    private static let logURL = URL.applicationSupportDirectory.appending(path: "music-log.json")

    init(spotify: SpotifyClient, context: ModelContext, network: NetworkMonitor) {
        self.spotify = spotify
        self.context = context
        self.network = network
        log = (try? Data(contentsOf: Self.logURL)).flatMap { try? JSONDecoder().decode([MusicPlay].self, from: $0) } ?? []
        remote.onChange = { [weak self] in self?.remoteChanged($0) }
    }

    // MARK: During a walk

    /// Called whenever the live walk changes: when it starts, when its route becomes known (a Watch
    /// walk tells the phone a moment after it starts), and when it ends.
    func walkChanged(isLive live: Bool, routeID: UUID?) {
        if live && !isLive {
            isLive = true
            startedPlaylistForWalk = false
            message = nil
            nowPlaying = nil
            startPolling()
        } else if !live && isLive {
            isLive = false
            pollTask?.cancel()
            pollTask = nil
            remote.disconnect()
            nowPlaying = nil
            message = nil
            saveLog()
        }
        if live, let routeID, !startedPlaylistForWalk, let playlist = playlist(forRoute: routeID) {
            startedPlaylistForWalk = true
            Task { await play(playlist) }
        }
    }

    func togglePlayPause() {
        guard let nowPlaying else { return }
        control(remote: { nowPlaying.isPlaying ? try await $0.pause() : try await $0.resume() },
                web: { nowPlaying.isPlaying ? try await $0.pause() : try await $0.resume() })
        self.nowPlaying?.isPlaying.toggle()
    }

    func skip() {
        control(remote: { try await $0.skip() }, web: { try await $0.next() })
    }

    /// Sends a command over App Remote when linked to the Spotify app, otherwise over the Web API.
    private func control(remote remoteAction: @escaping (SpotifyRemote) async throws -> Void,
                         web webAction: @escaping (SpotifyClient) async throws -> Void) {
        Task {
            do {
                if remote.isConnected { try await remoteAction(remote) } else { try await webAction(spotify) }
                message = nil
            } catch {
                message = error.localizedDescription
            }
            try? await Task.sleep(for: .milliseconds(700))
            await refreshNowPlaying()
        }
    }

    /// Starts a playlist on this iPhone. Spotify only accepts commands for a device that's running
    /// it, so if none is, iWalk opens the playlist in Spotify and starts it once Spotify is up.
    func play(_ playlist: PlaylistChoice) async {
        if remote.isConnected, (try? await remote.play(uri: playlist.uri)) != nil {
            message = nil
            return
        }
        guard spotify.isConnected, network.isOnline else {
            // Offline, Spotify can still play a downloaded playlist; it opens on it, and once it's
            // up App Remote can start it.
            open(playlist)
            if await playOverRemote(playlist) {
                message = nil
            } else {
                message = spotify.isConnected ? "Offline. \(playlist.name) is open in Spotify; tap play there." : nil
            }
            return
        }
        message = nil
        do {
            if let device = try await bestDevice() {
                try await spotify.play(contextURI: playlist.uri, deviceID: device.id)
            } else {
                open(playlist)
                for _ in 0..<10 {
                    try await Task.sleep(for: .seconds(1))
                    if let device = try await bestDevice() {
                        try await spotify.play(contextURI: playlist.uri, deviceID: device.id)
                        message = nil
                        break
                    }
                    message = "Opening \(playlist.name) in Spotify…"
                }
                if message != nil { message = "\(playlist.name) is open in Spotify. Tap play there." }
            }
            try? await Task.sleep(for: .seconds(1))
            await refreshNowPlaying()
        } catch SpotifyError.premiumRequired {
            open(playlist)
            message = "Spotify Premium is needed to start music from iWalk. \(playlist.name) is open in Spotify."
        } catch {
            message = "Couldn't start \(playlist.name): \(error.localizedDescription)"
        }
    }

    /// Waits a few seconds for the Spotify app to come up, then starts the playlist over App Remote.
    private func playOverRemote(_ playlist: PlaylistChoice) async -> Bool {
        for _ in 0..<10 {
            await connectRemote()
            try? await Task.sleep(for: .seconds(1))
            if remote.isConnected { return (try? await remote.play(uri: playlist.uri)) != nil }
        }
        return false
    }

    private func bestDevice() async throws -> SpotifyDevice? {
        let devices = try await spotify.devices().filter { $0.id != nil && $0.isRestricted != true }
        return devices.first(where: \.isActive) ?? devices.first { $0.type == "Smartphone" } ?? devices.first
    }

    private func open(_ playlist: PlaylistChoice) {
        let app = URL(string: playlist.uri)
        if let app, UIApplication.shared.canOpenURL(app) {
            UIApplication.shared.open(app)
        } else if let web = playlist.webURL {
            UIApplication.shared.open(web)
        }
    }

    /// The playlist of a walk planned on this route for about now, or else the route's own.
    private func playlist(forRoute id: UUID) -> PlaylistChoice? {
        let now = Date.now
        let plans = (try? context.fetch(FetchDescriptor<PlannedWalk>(predicate: #Predicate { $0.routeId == id }))) ?? []
        if let plan = plans.filter({ abs($0.start.timeIntervalSince(now)) < 3 * 3600 })
            .min(by: { abs($0.start.timeIntervalSince(now)) < abs($1.start.timeIntervalSince(now)) }),
           let playlist = plan.playlist {
            return playlist
        }
        return try? context.fetch(FetchDescriptor<RouteRecord>(predicate: #Predicate { $0.id == id })).first?.playlist
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                // App Remote reports changes itself; until it's linked, keep trying it and poll the Web API.
                await self?.connectRemote()
                await self?.refreshNowPlaying()
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    /// Links up with the Spotify app over App Remote, when the sign-in allows it and Spotify is running.
    private func connectRemote() async {
        guard isLive, !remote.isConnected, let token = await spotify.appRemoteToken(online: network.isOnline) else { return }
        remote.connect(token: token)
    }

    private func remoteChanged(_ state: SpotifyRemote.State) {
        guard isLive else { return }
        guard let play = MusicPlay(state) else {
            nowPlaying = nil   // a podcast or an ad
            return
        }
        nowPlaying = NowPlaying(play: play, isPlaying: !state.isPaused, checkedAt: .now)
        if !state.isPaused || state.positionMs > 30_000 { remember(play) }
    }

    private func refreshNowPlaying() async {
        guard spotify.isConnected, network.isOnline, !remote.isConnected else { return }
        guard let current = try? await spotify.currentlyPlaying() else {
            // Nothing playing (or a hiccup): keep showing a paused song for a while, then hide it.
            if let nowPlaying, Date.now.timeIntervalSince(nowPlaying.checkedAt) > 120 { self.nowPlaying = nil }
            return
        }
        let progress = Double(current.progressMs ?? 0) / 1000
        guard let track = current.item, let play = MusicPlay(track, startedAt: .now.addingTimeInterval(-progress)) else {
            nowPlaying = nil   // a podcast or an ad
            return
        }
        nowPlaying = NowPlaying(play: play, isPlaying: current.isPlaying, checkedAt: .now)
        if current.isPlaying || progress > 30 { remember(play) }
    }

    private func remember(_ play: MusicPlay) {
        if let last = log.last, last.isSamePlay(as: play) { return }
        log.append(play)
        log.removeAll { $0.startedAt < .now.addingTimeInterval(-2 * 86400) }
        saveLog()
    }

    private func saveLog() {
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(log).write(to: Self.logURL, options: .atomic)
    }

    // MARK: After a walk

    /// Gives recent walks (iPhone and Watch, not Health imports) their songs and Music Mood.
    ///
    /// Songs played offline (a downloaded playlist with no signal) only reach Spotify's recently
    /// played list once the Spotify app itself is back online and uploads them, which can be well
    /// after iWalk is. So a walk whose songs don't yet cover it stays open, keeping what was found
    /// so far, and is looked at again on later checks for a day; after that it's done with what it has.
    func summarizePending() async {
        guard spotify.isConnected, !isLive else { return }
        let health = SessionSource.health.rawValue
        let pending = (try? context.fetch(FetchDescriptor<SessionRecord>(
            predicate: #Predicate { $0.musicCheckedAt == nil && $0.sourceRaw != health },
            sortBy: [SortDescriptor(\.end, order: .reverse)]))) ?? []
        // Walks from before Spotify was connected have nothing to find.
        let connectedSince = UserDefaults.standard.object(forKey: Self.connectedKey) as? Date ?? .distantPast
        for session in pending {
            guard !Task.isCancelled else { return }
            if session.end < connectedSince {
                session.musicCheckedAt = .now
                continue
            }
            let open = session.end > .now.addingTimeInterval(-Self.openFor)
            if open && !network.isOnline { continue }
            await summarize(session, final: !open)
        }
        try? context.save()
    }

    /// Whether a finished walk may still get songs that were played offline.
    var hasOpenWalks: Bool {
        guard spotify.isConnected else { return false }
        let health = SessionSource.health.rawValue
        let since = Date.now.addingTimeInterval(-Self.openFor)
        let open = FetchDescriptor<SessionRecord>(
            predicate: #Predicate { $0.musicCheckedAt == nil && $0.sourceRaw != health && $0.end > since })
        return ((try? context.fetchCount(open)) ?? 0) > 0
    }

    static let connectedKey = "spotifyConnectedAt"
    /// How long a walk keeps waiting for songs played offline to show up in Spotify.
    private static let openFor: TimeInterval = 86400

    private func summarize(_ session: SessionRecord, final: Bool) async {
        let start = session.start, end = session.end
        var plays = log.filter { $0.endsAt > start.addingTimeInterval(20) && $0.startedAt < end }
        for play in session.music?.plays ?? [] where !plays.contains(where: { $0.isSamePlay(as: play) }) {
            plays.append(play)
        }
        if network.isOnline {
            do {
                for item in try await spotify.recentlyPlayed(after: start.addingTimeInterval(-600)) {
                    let duration = Double(item.track.durationMs ?? 180_000) / 1000
                    // played_at is about when the song finished.
                    guard let play = MusicPlay(item.track, startedAt: item.playedAt.addingTimeInterval(-duration)),
                          play.endsAt > start.addingTimeInterval(20), play.startedAt < end,
                          !plays.contains(where: { $0.isSamePlay(as: play) }) else { continue }
                    plays.append(play)
                }
            } catch {
                if !final { return }   // try again on the next check
            }
        }
        plays.sort { $0.startedAt < $1.startedAt }

        // Songs that fill most of the walk mean nothing is missing; otherwise wait for more.
        let done = final || Self.coverage(of: plays, from: start, to: end) >= 0.8
        if done { session.musicCheckedAt = .now }
        guard !plays.isEmpty else { return }
        // Nothing new since the last look: keep the Music Mood already worked out.
        if let known = session.music?.plays, session.musicMood != nil,
           known.count == plays.count, zip(known, plays).allSatisfy({ $0.isSamePlay(as: $1) }) { return }

        let genres = await topGenres(of: plays)
        let mood = await MusicMood.describe(plays, genres: genres, activity: session.activity,
                                            minutes: end.timeIntervalSince(start) / 60)
        session.music = WalkMusicSummary(plays: plays, note: mood.note, genres: genres)
        session.musicMood = mood.mood
    }

    /// The share of the walk that the songs fill, 0 to 1.
    private static func coverage(of plays: [MusicPlay], from start: Date, to end: Date) -> Double {
        let length = end.timeIntervalSince(start)
        guard length > 0 else { return 1 }
        var covered: TimeInterval = 0
        var reached = start
        for play in plays {   // sorted by start; overlaps count once
            let from = max(play.startedAt, reached), to = min(play.endsAt, end)
            if to > from { covered += to.timeIntervalSince(from); reached = to }
        }
        return covered / length
    }

    /// Genres weighted by how many songs each artist played, most heard first.
    private func topGenres(of plays: [MusicPlay]) async -> [String] {
        let artistIDs = Array(Set(plays.flatMap { $0.artistIDs.prefix(1) }))
        guard network.isOnline, let byArtist = try? await spotify.genres(ofArtists: artistIDs) else { return [] }
        var counts: [String: Int] = [:]
        for play in plays {
            for genre in play.artistIDs.prefix(1).flatMap({ byArtist[$0] ?? [] }) { counts[genre, default: 0] += 1 }
        }
        return counts.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.prefix(10).map(\.key)
    }
}
