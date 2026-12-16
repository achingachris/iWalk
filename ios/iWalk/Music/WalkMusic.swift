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
/// Spotify needs internet, so offline the live screen shows the last song it knew. The songs played
/// offline still reach the walk: Spotify's recently played list fills them in once back online.
@Observable
final class WalkMusic {
    struct NowPlaying: Equatable {
        var play: MusicPlay
        var isPlaying: Bool
        var checkedAt: Date
    }

    let spotify: SpotifyClient
    private let context: ModelContext
    private let network: NetworkMonitor

    private(set) var nowPlaying: NowPlaying?
    /// A note for the live screen, such as why the playlist didn't start.
    private(set) var message: String?
    private(set) var isLive = false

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
        control { nowPlaying.isPlaying ? try await $0.pause() : try await $0.resume() }
        self.nowPlaying?.isPlaying.toggle()
    }

    func skip() {
        control { try await $0.next() }
    }

    private func control(_ action: @escaping (SpotifyClient) async throws -> Void) {
        Task {
            do {
                try await action(spotify)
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
        guard spotify.isConnected, network.isOnline else {
            // Offline, Spotify can still play a downloaded playlist; it opens on it.
            open(playlist)
            message = spotify.isConnected ? "Offline. \(playlist.name) is open in Spotify; tap play there." : nil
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

    private func playlist(forRoute id: UUID) -> PlaylistChoice? {
        try? context.fetch(FetchDescriptor<RouteRecord>(predicate: #Predicate { $0.id == id })).first?.playlist
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshNowPlaying()
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    private func refreshNowPlaying() async {
        guard spotify.isConnected, network.isOnline else { return }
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
    /// Waits for internet, so songs played offline are included; walks over a day old are done
    /// with what the log has (Spotify's recently played list only goes back 50 songs).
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
            let recent = session.end > .now.addingTimeInterval(-86400)
            if session.end < connectedSince {
                session.musicCheckedAt = .now
                continue
            }
            if recent && !network.isOnline { continue }
            await summarize(session, useSpotify: recent)
        }
        try? context.save()
    }

    static let connectedKey = "spotifyConnectedAt"

    private func summarize(_ session: SessionRecord, useSpotify: Bool) async {
        let start = session.start, end = session.end
        var plays = log.filter { $0.endsAt > start.addingTimeInterval(20) && $0.startedAt < end }
        if useSpotify {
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
                // Try again later, unless the walk is about to fall out of the recently played list.
                if session.end > .now.addingTimeInterval(-6 * 3600) { return }
            }
        }
        plays.sort { $0.startedAt < $1.startedAt }
        session.musicCheckedAt = .now
        guard !plays.isEmpty else { return }

        let genres = await topGenres(of: plays)
        let mood = await MusicMood.describe(plays, genres: genres, activity: session.activity,
                                            minutes: end.timeIntervalSince(start) / 60)
        session.music = WalkMusicSummary(plays: plays, note: mood.note, genres: genres)
        session.musicMood = mood.mood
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
