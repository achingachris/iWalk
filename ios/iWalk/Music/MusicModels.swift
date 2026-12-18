import Foundation
import iWalkStore

/// A song heard during a walk.
struct MusicPlay: Codable, Hashable, Identifiable {
    var trackID: String
    var title: String
    var artists: [String]
    var artistIDs: [String]
    var album: String?
    var imageURL: URL?
    var uri: String?
    /// When the song started playing (estimated from Spotify's progress or play time).
    var startedAt: Date
    var durationS: Double?

    var id: String { "\(trackID)-\(Int(startedAt.timeIntervalSince1970))" }
    var artistLine: String { artists.joined(separator: ", ") }
    var endsAt: Date { startedAt.addingTimeInterval(durationS ?? 180) }

    /// Opens the song in the Spotify app, or on the web without it.
    var webURL: URL? { URL(string: "https://open.spotify.com/track/\(trackID)") }

    init?(_ track: SpotifyTrack, startedAt: Date) {
        guard let id = track.id else { return nil }
        trackID = id
        title = track.name
        artists = track.artists?.map(\.name) ?? []
        artistIDs = track.artists?.compactMap(\.id) ?? []
        album = track.album?.name
        imageURL = track.album?.images?.best(for: 120)
        uri = track.uri
        self.startedAt = startedAt
        durationS = track.durationMs.map { Double($0) / 1000 }
    }

    /// Same song, same playing of it.
    func isSamePlay(as other: MusicPlay) -> Bool {
        trackID == other.trackID && abs(startedAt.timeIntervalSince(other.startedAt)) < max(durationS ?? 180, 90)
    }
}

/// What a walk's music added up to, stored on its session.
struct WalkMusicSummary: Codable, Hashable {
    var plays: [MusicPlay]
    /// One sentence about the music, when there is something to say.
    var note: String?
    /// The most common genres, most heard first.
    var genres: [String]

    var topArtist: String? {
        let counts = Dictionary(plays.flatMap { $0.artists.prefix(1) }.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
    }
}

/// The playlist chosen to start with a route.
struct PlaylistChoice: Hashable {
    var uri: String
    var name: String
    var imageURL: URL?

    init(uri: String, name: String, imageURL: URL?) {
        self.uri = uri
        self.name = name
        self.imageURL = imageURL
    }

    init(_ playlist: SpotifyPlaylist) {
        self.init(uri: playlist.uri, name: playlist.name, imageURL: playlist.images?.best(for: 120))
    }

    /// "spotify:playlist:<id>" → "https://open.spotify.com/playlist/<id>", for when Spotify isn't installed.
    var webURL: URL? {
        let parts = uri.split(separator: ":")
        guard parts.count == 3 else { return nil }
        return URL(string: "https://open.spotify.com/\(parts[1])/\(parts[2])")
    }
}

extension RouteRecord {
    var playlist: PlaylistChoice? {
        get {
            guard let playlistURI else { return nil }
            return PlaylistChoice(uri: playlistURI, name: playlistName ?? "Playlist",
                                  imageURL: playlistImageURL.flatMap(URL.init(string:)))
        }
        set {
            playlistURI = newValue?.uri
            playlistName = newValue?.name
            playlistImageURL = newValue?.imageURL?.absoluteString
        }
    }
}

extension PlannedWalk {
    var playlist: PlaylistChoice? {
        get {
            guard let playlistURI else { return nil }
            return PlaylistChoice(uri: playlistURI, name: playlistName ?? "Playlist",
                                  imageURL: playlistImageURL.flatMap(URL.init(string:)))
        }
        set {
            playlistURI = newValue?.uri
            playlistName = newValue?.name
            playlistImageURL = newValue?.imageURL?.absoluteString
        }
    }
}

extension SessionRecord {
    var music: WalkMusicSummary? {
        get { musicData.flatMap { try? JSONDecoder().decode(WalkMusicSummary.self, from: $0) } }
        set { musicData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }
}
