import AuthenticationServices
import SwiftUI
import iWalkStore

/// The song playing in Spotify, with play/pause and skip, on the live walk screen.
struct NowPlayingBar: View {
    @Environment(WalkMusic.self) private var music
    @ScaledMetric(relativeTo: .body) private var artSize: CGFloat = 40

    var body: some View {
        if let now = music.nowPlaying {
            HStack(spacing: 10) {
                AlbumArt(url: now.play.imageURL, size: artSize)
                VStack(alignment: .leading, spacing: 1) {
                    Text(now.play.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(now.play.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Now playing: \(now.play.title) by \(now.play.artistLine)")
                Button(now.isPlaying ? "Pause" : "Play", systemImage: now.isPlaying ? "pause.fill" : "play.fill") {
                    music.togglePlayPause()
                }
                .contentTransition(.symbolEffect(.replace))
                Button("Next song", systemImage: "forward.fill") { music.skip() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.title3)
            .padding(8)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
            .sensoryFeedback(.selection, trigger: now.play.trackID)
        }
        if let message = music.message {
            Label(message, systemImage: "music.note")
                .font(.caption)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if music.isOfflineDuringWalk {
            Label("Offline: songs from Spotify will be added to this walk once you're back online.",
                  systemImage: "wifi.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct AlbumArt: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Image(systemName: "music.note")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size / 6))
        .accessibilityHidden(true)
    }
}

/// Signs in to Spotify in a web sheet.
struct ConnectSpotifyButton: View {
    var title = "Connect Spotify"
    @Environment(WalkMusic.self) private var music
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var connecting = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                connect()
            } label: {
                HStack {
                    Label(connecting ? "Connecting…" : title, systemImage: "music.note.list")
                    if connecting { Spacer(); ProgressView() }
                }
            }
            .disabled(connecting || !music.spotify.isConfigured)
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    private func connect() {
        guard let url = music.spotify.signInURL() else { return }
        connecting = true
        error = nil
        Task {
            do {
                let callback = try await webAuth.authenticate(using: url, callbackURLScheme: SpotifyClient.callbackScheme)
                try await music.spotify.finishSignIn(callback: callback)
            } catch let failure as ASWebAuthenticationSessionError where failure.code == .canceledLogin {
                // Closed the sheet.
            } catch {
                self.error = error.localizedDescription
            }
            connecting = false
        }
    }
}

/// Spotify in Settings: connect, see the account, disconnect.
struct SpotifySettingsSection: View {
    @Environment(WalkMusic.self) private var music

    var body: some View {
        Section {
            if !music.spotify.isConfigured {
                Label("Spotify isn't set up in this build.", systemImage: "music.note")
                    .foregroundStyle(.secondary)
            } else if music.spotify.isConnected {
                LabeledContent("Connected as", value: music.spotify.displayName ?? "Spotify")
                if !music.spotify.allowsAppRemote {
                    // Sign-ins from before iWalk asked for App Remote can't follow songs offline.
                    ConnectSpotifyButton(title: "Reconnect to follow songs offline")
                }
                Button("Disconnect Spotify", systemImage: "xmark.circle", role: .destructive) {
                    music.spotify.disconnect()
                }
            } else {
                ConnectSpotifyButton()
            }
        } header: {
            Text("Spotify")
        } footer: {
            Text(music.spotify.isConfigured
                 ? "Pick a playlist for a route and it starts with the walk. During a walk iWalk shows what's playing, also from a downloaded playlist with no signal, and afterwards sums up the songs as a Music Mood. Starting music from iWalk needs Spotify Premium."
                 : "Add SPOTIFY_CLIENT_ID to Config/Local.xcconfig, and \(SpotifyClient.redirectURI) as a Redirect URI of your app in the Spotify Developer Dashboard, then build again.")
        }
    }
}

/// Shows the route's playlist and opens the picker. Hidden in builds without Spotify.
struct PlaylistButton: View {
    @Binding var playlist: PlaylistChoice?
    @Environment(WalkMusic.self) private var music
    @State private var picking = false

    var body: some View {
        if music.spotify.isConfigured {
            Button {
                picking = true
            } label: {
                Label(playlist?.name ?? "Music", systemImage: playlist == nil ? "music.note" : "music.note.list")
                    .lineLimit(1)
            }
            .accessibilityLabel(playlist.map { "Playlist: \($0.name)" } ?? "Choose a playlist")
            .sheet(isPresented: $picking) {
                PlaylistPicker(selection: $playlist)
            }
        }
    }
}

/// A row for a List: the route's playlist, tap to change.
struct PlaylistRow: View {
    @Binding var playlist: PlaylistChoice?
    @State private var picking = false
    @ScaledMetric(relativeTo: .body) private var artSize: CGFloat = 44

    var body: some View {
        Button {
            picking = true
        } label: {
            HStack(spacing: 12) {
                if let playlist {
                    AlbumArt(url: playlist.imageURL, size: artSize)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.name).foregroundStyle(.primary)
                        Text("Starts with the walk").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Label("Choose a playlist", systemImage: "music.note.list")
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .sheet(isPresented: $picking) {
            PlaylistPicker(selection: $playlist)
        }
    }
}

/// The user's Spotify playlists, to pick one for a route.
struct PlaylistPicker: View {
    @Binding var selection: PlaylistChoice?
    @Environment(WalkMusic.self) private var music
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [SpotifyPlaylist] = []
    @State private var loading = false
    @State private var error: String?
    @State private var search = ""
    @ScaledMetric(relativeTo: .body) private var artSize: CGFloat = 48

    private var shown: [SpotifyPlaylist] {
        search.isEmpty ? playlists : playlists.filter { $0.name.localizedStandardContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !music.spotify.isConnected {
                    Section {
                        ConnectSpotifyButton()
                    } footer: {
                        Text("Connect Spotify to choose a playlist that starts with this route.")
                    }
                } else {
                    if selection != nil {
                        Section {
                            Button("No music", systemImage: "speaker.slash", role: .destructive) {
                                selection = nil
                                dismiss()
                            }
                        }
                    }
                    Section {
                        ForEach(shown) { playlist in
                            Button {
                                selection = PlaylistChoice(playlist)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    AlbumArt(url: playlist.images?.best(for: 120), size: artSize)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name).foregroundStyle(.primary).lineLimit(2)
                                        if let count = playlist.songCount {
                                            Text("\(count) \(count == 1 ? "song" : "songs")")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if selection?.uri == playlist.uri {
                                        Image(systemName: "checkmark").foregroundStyle(.tint)
                                    }
                                }
                            }
                            .accessibilityAddTraits(selection?.uri == playlist.uri ? .isSelected : [])
                        }
                    } footer: {
                        if let error {
                            Text(error).foregroundStyle(.red)
                        } else if !network.isOnline {
                            Text("You're offline. Your playlists load when you're back online.")
                        } else if !loading && playlists.isEmpty {
                            Text("No playlists in your Spotify library yet.")
                        }
                    }
                }
            }
            .overlay {
                if loading && playlists.isEmpty { ProgressView() }
            }
            .searchable(text: $search, prompt: "Search playlists")
            .navigationTitle("Walk with music")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task(id: "\(music.spotify.isConnected)-\(network.isOnline)") { await load() }
        }
    }

    private func load() async {
        guard music.spotify.isConnected, network.isOnline, playlists.isEmpty else { return }
        loading = true
        do {
            playlists = try await music.spotify.playlists()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

/// On a finished walk: its Music Mood and the songs heard.
struct SessionMusicSection: View {
    let session: SessionRecord
    @State private var showingSongs = false
    @ScaledMetric(relativeTo: .body) private var artSize: CGFloat = 40

    var body: some View {
        if let mood = session.musicMood, let music = session.music {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label {
                        Text("Music Mood: \(Text(mood).bold().foregroundStyle(.primary))").foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "music.note").foregroundStyle(.green)
                    }
                    .font(.headline)
                    if let note = music.note, !note.isEmpty {
                        Text(note).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(summaryLine(music)).font(.caption).foregroundStyle(.secondary)
                    if session.musicCheckedAt == nil {
                        Label("Songs played offline appear here once Spotify syncs them.", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
                DisclosureGroup("\(music.plays.count) \(music.plays.count == 1 ? "song" : "songs")", isExpanded: $showingSongs) {
                    ForEach(music.plays) { play in
                        songRow(play)
                    }
                }
            } header: {
                Text("Music")
            }
        }
    }

    private func summaryLine(_ music: WalkMusicSummary) -> String {
        var parts: [String] = []
        if let artist = music.topArtist { parts.append("Most played: \(artist)") }
        if !music.genres.isEmpty { parts.append(music.genres.prefix(3).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func songRow(_ play: MusicPlay) -> some View {
        let row = HStack(spacing: 10) {
            AlbumArt(url: play.imageURL, size: artSize)
            VStack(alignment: .leading, spacing: 1) {
                Text(play.title).foregroundStyle(.primary).lineLimit(1)
                Text(play.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(play.startedAt.formatted(date: .omitted, time: .shortened))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        if let url = play.webURL {
            Link(destination: url) { row }
                .accessibilityHint("Opens the song in Spotify")
        } else {
            row
        }
    }
}
