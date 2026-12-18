import Foundation
import SpotifyiOS

/// Spotify's App Remote: a direct link to the Spotify app on this iPhone. Unlike the Web API it
/// needs no internet, so during a walk it keeps telling iWalk what's playing when a downloaded
/// playlist plays with no signal, and can start and control that playlist.
///
/// It connects only while a walk is live and stays connected for the whole walk, also with iWalk in
/// the background, since that's when the phone is in a pocket and songs most need following. The
/// Spotify app has to be running to connect. Using it needs the `app-remote-control` scope on the
/// sign-in, and the app's bundle ID added under iOS in the Spotify Developer Dashboard.
@Observable
final class SpotifyRemote: NSObject {
    /// What the Spotify app reports, copied out of the SDK's objects.
    struct State: Sendable {
        var trackURI: String
        var title: String
        var artist: String
        var artistURI: String?
        var album: String?
        var imageIdentifier: String?
        var durationMs: Int
        var positionMs: Int
        var isPaused: Bool
        /// A podcast episode or an ad: not a song for the walk.
        var isSong: Bool
    }

    private(set) var isConnected = false
    private(set) var state: State?
    /// Called on each change of track or play/pause, and at connection.
    var onChange: ((State) -> Void)?

    @ObservationIgnored private var appRemote: SPTAppRemote?
    @ObservationIgnored private var connecting = false

    override init() {
        super.init()
        guard let clientID = SpotifyClient.clientID, let redirect = URL(string: SpotifyClient.redirectURI) else { return }
        let remote = SPTAppRemote(configuration: SPTConfiguration(clientID: clientID, redirectURL: redirect), logLevel: .none)
        remote.delegate = self
        appRemote = remote
    }

    /// Links up with the Spotify app, if it's running. Safe to call again while connecting or connected.
    func connect(token: String) {
        guard let appRemote, !appRemote.isConnected, !connecting else { return }
        connecting = true
        appRemote.connectionParameters.accessToken = token
        appRemote.connect()
    }

    func disconnect() {
        connecting = false
        if appRemote?.isConnected == true { appRemote?.disconnect() }
        isConnected = false
        state = nil
    }

    // MARK: Control

    func play(uri: String) async throws { try await call { $0.play(uri, callback: $1) } }
    func pause() async throws { try await call { $0.pause($1) } }
    func resume() async throws { try await call { $0.resume($1) } }
    func skip() async throws { try await call { $0.skip(toNext: $1) } }

    private func call(_ command: (any SPTAppRemotePlayerAPI, @escaping SPTAppRemoteCallback) -> Void) async throws {
        guard let player = appRemote?.playerAPI, isConnected else { throw SpotifyError.noActiveDevice }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            command(player) { _, error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }

    private func subscribe() {
        guard let player = appRemote?.playerAPI else { return }
        player.delegate = self
        player.subscribe(toPlayerState: nil)
        player.getPlayerState { [weak self] result, _ in
            guard let playerState = result as? any SPTAppRemotePlayerState else { return }
            let state = Self.state(of: playerState)
            Task { @MainActor in self?.update(state) }
        }
    }

    private func update(_ new: State) {
        state = new
        onChange?(new)
    }

    nonisolated private static func state(of playerState: any SPTAppRemotePlayerState) -> State {
        let track = playerState.track
        return State(trackURI: track.uri, title: track.name, artist: track.artist.name,
                     artistURI: track.artist.uri.isEmpty ? nil : track.artist.uri,
                     album: track.album.name.isEmpty ? nil : track.album.name,
                     imageIdentifier: track.imageIdentifier.isEmpty ? nil : track.imageIdentifier,
                     durationMs: Int(track.duration), positionMs: playerState.playbackPosition,
                     isPaused: playerState.isPaused,
                     isSong: !track.isEpisode && !track.isPodcast && !track.isAdvertisement)
    }
}

extension SpotifyRemote: SPTAppRemoteDelegate, SPTAppRemotePlayerStateDelegate {
    nonisolated func appRemoteDidEstablishConnection(_ appRemote: SPTAppRemote) {
        Task { @MainActor in
            connecting = false
            isConnected = true
            subscribe()
        }
    }

    nonisolated func appRemote(_ appRemote: SPTAppRemote, didFailConnectionAttemptWithError error: Error?) {
        Task { @MainActor in
            connecting = false
            isConnected = false
        }
    }

    nonisolated func appRemote(_ appRemote: SPTAppRemote, didDisconnectWithError error: Error?) {
        Task { @MainActor in
            connecting = false
            isConnected = false
        }
    }

    nonisolated func playerStateDidChange(_ playerState: any SPTAppRemotePlayerState) {
        let state = Self.state(of: playerState)
        Task { @MainActor in update(state) }
    }
}

extension MusicPlay {
    /// A song the Spotify app reported over App Remote, started `positionMs` ago.
    init?(_ state: SpotifyRemote.State, at now: Date = .now) {
        let parts = state.trackURI.split(separator: ":")
        guard state.isSong, parts.count == 3, parts[1] == "track" else { return nil }
        trackID = String(parts[2])
        title = state.title
        artists = state.artist.isEmpty ? [] : [state.artist]
        artistIDs = state.artistURI.flatMap { $0.split(separator: ":").last.map(String.init) }.map { [$0] } ?? []
        album = state.album
        // "spotify:image:<id>" is the same picture the Web API serves from i.scdn.co.
        imageURL = state.imageIdentifier.flatMap { $0.split(separator: ":").last }
            .flatMap { URL(string: "https://i.scdn.co/image/\($0)") }
        uri = state.trackURI
        startedAt = now.addingTimeInterval(-Double(state.positionMs) / 1000)
        durationS = state.durationMs > 0 ? Double(state.durationMs) / 1000 : nil
    }
}
