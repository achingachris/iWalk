import CryptoKit
import Foundation
import Security

/// Spotify sign-in and the Web API calls iWalk uses.
///
/// Sign-in is the Authorization Code flow with PKCE, so the app holds no client secret. The client
/// ID comes from `SPOTIFY_CLIENT_ID` in Local.xcconfig, and `redirectURI` must be added, exactly
/// as written, to the app's Redirect URIs in the Spotify Developer Dashboard. Tokens live in the
/// Keychain, readable after first unlock, so a walk with the phone locked in a pocket still works.
@Observable
final class SpotifyClient {
    static let callbackScheme = "iwalk-spotify"
    static let redirectURI = "\(callbackScheme)://callback"
    private static let scopes = [
        "user-read-currently-playing", "user-read-playback-state", "user-modify-playback-state",
        "user-read-recently-played", "playlist-read-private", "playlist-read-collaborative",
        // App Remote (SpotifyRemote): follow and control the Spotify app on this iPhone, also offline.
        "app-remote-control",
    ]
    private static let nameKey = "spotifyDisplayName"

    static var clientID: String? {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "SpotifyClientID") as? String else { return nil }
        let trimmed = id.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A Spotify client ID is set for this build.
    var isConfigured: Bool { Self.clientID != nil }
    private(set) var isConnected = false
    private(set) var displayName: String?

    private var token: Token? {
        didSet { isConnected = token != nil }
    }
    private var pendingVerifier: String?
    private var pendingState: String?
    private var refreshTask: Task<Token, Error>?

    struct Token: Codable {
        var access: String
        var refresh: String
        var expires: Date
        /// The scopes granted, space separated; nil for tokens from before iWalk kept them.
        var scope: String?
    }

    /// The sign-in allows App Remote. Sign-ins from before iWalk asked for it don't.
    var allowsAppRemote: Bool { token?.scope?.split(separator: " ").contains("app-remote-control") == true }

    /// A token for App Remote: refreshed when online; offline, the last one, which the Spotify app
    /// may still take.
    func appRemoteToken(online: Bool) async -> String? {
        guard allowsAppRemote else { return nil }
        if online, let fresh = try? await validToken() { return fresh.access }
        return token?.access
    }

    init() {
        token = TokenStore.load()
        isConnected = token != nil
        displayName = UserDefaults.standard.string(forKey: Self.nameKey)
    }

    // MARK: Sign-in

    /// The page to open in a web authentication session. Its callback goes to `finishSignIn`.
    func signInURL() -> URL? {
        guard let clientID = Self.clientID else { return nil }
        let verifier = Self.randomString(length: 64)
        let state = Self.randomString(length: 16)
        pendingVerifier = verifier
        pendingState = state
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " ")),
        ]
        return components.url
    }

    func finishSignIn(callback: URL) async throws {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            throw SpotifyError.signIn(error == "access_denied" ? "You didn't allow access." : error)
        }
        guard let code = value("code"), let verifier = pendingVerifier, value("state") == pendingState,
              let clientID = Self.clientID else {
            throw SpotifyError.signIn("Spotify sent back an unexpected answer. Try again.")
        }
        pendingVerifier = nil
        pendingState = nil
        let token = try await requestToken([
            "grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirectURI,
            "client_id": clientID, "code_verifier": verifier,
        ], keepingRefresh: nil)
        store(token)
        if UserDefaults.standard.object(forKey: WalkMusic.connectedKey) == nil {
            UserDefaults.standard.set(Date.now, forKey: WalkMusic.connectedKey)
        }
        if let me: SpotifyUser = try? await get("me") {
            displayName = me.displayName ?? me.id
            UserDefaults.standard.set(displayName, forKey: Self.nameKey)
        }
    }

    func disconnect() {
        refreshTask?.cancel()
        refreshTask = nil
        token = nil
        displayName = nil
        TokenStore.delete()
        UserDefaults.standard.removeObject(forKey: Self.nameKey)
    }

    // MARK: Web API

    func currentlyPlaying() async throws -> SpotifyCurrentlyPlaying? {
        try await get("me/player/currently-playing")
    }

    func devices() async throws -> [SpotifyDevice] {
        let list: SpotifyDeviceList? = try await get("me/player/devices")
        return list?.devices ?? []
    }

    /// Plays a playlist (or album) from the start. Needs Spotify Premium.
    func play(contextURI: String, deviceID: String?) async throws {
        try await send("PUT", "me/player/play", query: deviceID.map { [URLQueryItem(name: "device_id", value: $0)] } ?? [],
                       body: ["context_uri": contextURI])
    }

    func resume() async throws { try await send("PUT", "me/player/play") }
    func pause() async throws { try await send("PUT", "me/player/pause") }
    func next() async throws { try await send("POST", "me/player/next") }

    /// The signed-in user's playlists, saved and their own, up to `max`.
    func playlists(max: Int = 200) async throws -> [SpotifyPlaylist] {
        var all: [SpotifyPlaylist] = []
        var offset = 0
        while all.count < max {
            let page: SpotifyPage<SpotifyPlaylist>? = try await get("me/playlists", query: [
                URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "offset", value: "\(offset)"),
            ])
            guard let page else { break }
            all += page.items.compactMap { $0 }
            offset += page.items.count
            if page.next == nil || page.items.isEmpty { break }
        }
        return all
    }

    /// Up to the last 50 songs played after `after`, on any of the user's devices.
    func recentlyPlayed(after: Date) async throws -> [SpotifyPlayHistory] {
        let page: SpotifyPage<SpotifyPlayHistory>? = try await get("me/player/recently-played", query: [
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "after", value: "\(Int64(after.timeIntervalSince1970 * 1000))"),
        ])
        return page?.items.compactMap { $0 } ?? []
    }

    /// Genres of the given artists, by artist ID. Spotify often has none for an artist.
    func genres(ofArtists ids: [String]) async throws -> [String: [String]] {
        var result: [String: [String]] = [:]
        for chunk in stride(from: 0, to: ids.count, by: 50).map({ Array(ids[$0..<min($0 + 50, ids.count)]) }) {
            let list: SpotifyArtistList? = try await get("artists", query: [
                URLQueryItem(name: "ids", value: chunk.joined(separator: ",")),
            ])
            for artist in list?.artists.compactMap({ $0 }) ?? [] {
                if let id = artist.id { result[id] = artist.genres ?? [] }
            }
        }
        return result
    }

    // MARK: Requests

    private static let api = URL(string: "https://api.spotify.com/v1/")!

    /// Nil when Spotify answers 204 No Content (nothing playing, for example).
    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T? {
        let data = try await perform("GET", path, query: query, body: nil)
        guard let data, !data.isEmpty else { return nil }
        return try SpotifyJSON.decoder.decode(T.self, from: data)
    }

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws {
        _ = try await perform(method, path, query: query, body: body)
    }

    private func perform(_ method: String, _ path: String, query: [URLQueryItem], body: [String: Any]?,
                         retried: Bool = false) async throws -> Data? {
        var url = Self.api.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        request.setValue("Bearer \(try await validToken().access)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if method != "GET" {
            request.httpBody = Data()
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401, !retried {
            token?.expires = .distantPast
            return try await perform(method, path, query: query, body: body, retried: true)
        }
        guard (200..<300).contains(status) else {
            let apiError = try? SpotifyJSON.decoder.decode(SpotifyErrorBody.self, from: data)
            let reason = apiError?.error.reason
            // Playback control answers 403 for free accounts, not always with a reason.
            if status == 403, reason == "PREMIUM_REQUIRED" || path.hasPrefix("me/player") {
                throw SpotifyError.premiumRequired
            }
            if status == 404, reason == "NO_ACTIVE_DEVICE" || path.hasPrefix("me/player/") { throw SpotifyError.noActiveDevice }
            if status == 429 { throw SpotifyError.http(status, "Spotify is busy. Try again in a moment.") }
            throw SpotifyError.http(status, apiError?.error.message)
        }
        return status == 204 ? nil : data
    }

    private func validToken() async throws -> Token {
        guard let token else { throw SpotifyError.notConnected }
        if token.expires > .now.addingTimeInterval(60) { return token }
        if let refreshTask { return try await refreshTask.value }
        guard let clientID = Self.clientID else { throw SpotifyError.notConnected }
        let task = Task {
            try await requestToken(["grant_type": "refresh_token", "refresh_token": token.refresh, "client_id": clientID],
                                   keepingRefresh: token.refresh)
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            var fresh = try await task.value
            fresh.scope = fresh.scope ?? token.scope
            store(fresh)
            return fresh
        } catch SpotifyError.signIn {
            // The refresh token was revoked (the user removed iWalk's access in Spotify).
            disconnect()
            throw SpotifyError.notConnected
        }
    }

    private func requestToken(_ form: [String: String], keepingRefresh oldRefresh: String?) async throws -> Token {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" alone; a form body needs it encoded.
        request.httpBody = Data((components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let body = try? JSONDecoder().decode(TokenError.self, from: data)
            if body?.error == "invalid_grant" { throw SpotifyError.signIn("Sign in to Spotify again.") }
            throw SpotifyError.http(status, body?.errorDescription ?? body?.error)
        }
        let reply = try JSONDecoder().decode(TokenReply.self, from: data)
        guard let refresh = reply.refresh_token ?? oldRefresh else {
            throw SpotifyError.signIn("Spotify didn't send a refresh token.")
        }
        return Token(access: reply.access_token, refresh: refresh,
                     expires: .now.addingTimeInterval(TimeInterval(reply.expires_in)), scope: reply.scope)
    }

    private func store(_ token: Token) {
        self.token = token
        TokenStore.save(token)
    }

    private struct TokenReply: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int
        let scope: String?
    }

    private struct TokenError: Decodable {
        let error: String
        let errorDescription: String?
        enum CodingKeys: String, CodingKey {
            case error
            case errorDescription = "error_description"
        }
    }

    private static func randomString(length: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in chars.randomElement(using: &generator)! })
    }
}

enum SpotifyError: LocalizedError {
    case notConnected
    case premiumRequired
    case noActiveDevice
    case signIn(String)
    case http(Int, String?)

    var errorDescription: String? {
        switch self {
        case .notConnected: "Connect Spotify in Settings first."
        case .premiumRequired: "Spotify Premium is needed to control music from iWalk."
        case .noActiveDevice: "Open Spotify on this iPhone, then try again."
        case .signIn(let message): message
        case .http(let status, let message): message ?? "Spotify answered with error \(status)."
        }
    }
}

/// The Spotify tokens in the Keychain.
private enum TokenStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "iWalk.Spotify",
        kSecAttrAccount as String: "token",
    ]

    static func load() -> SpotifyClient.Token? {
        var item: CFTypeRef?
        var search = query
        search[kSecReturnData as String] = true
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(SpotifyClient.Token.self, from: data)
    }

    static func save(_ token: SpotifyClient.Token) {
        guard let data = try? JSONEncoder().encode(token) else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Web API objects (only the fields iWalk reads)

enum SpotifyJSON {
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let precise = ISO8601DateFormatter()
            precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = precise.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
        }
        return decoder
    }()
}

struct SpotifyImage: Decodable, Hashable {
    let url: String
    let width: Int?
}

struct SpotifyArtist: Decodable, Hashable {
    let id: String?
    let name: String
    let genres: [String]?
}

struct SpotifyAlbum: Decodable, Hashable {
    let name: String
    let images: [SpotifyImage]?
}

struct SpotifyTrack: Decodable, Hashable {
    let id: String?
    let name: String
    let uri: String?
    let durationMs: Int?
    let artists: [SpotifyArtist]?
    let album: SpotifyAlbum?
}

struct SpotifyCurrentlyPlaying: Decodable {
    let isPlaying: Bool
    let progressMs: Int?
    /// A track; nil for podcasts and ads.
    let item: SpotifyTrack?
    let currentlyPlayingType: String?
}

struct SpotifyPlayHistory: Decodable {
    let track: SpotifyTrack
    let playedAt: Date
}

struct SpotifyDevice: Decodable {
    let id: String?
    let isActive: Bool
    let isRestricted: Bool?
    let name: String
    let type: String
}

struct SpotifyPlaylist: Decodable, Identifiable, Hashable {
    struct Count: Decodable, Hashable { let total: Int? }
    struct Owner: Decodable, Hashable { let displayName: String? }

    let id: String
    let name: String
    let uri: String
    let images: [SpotifyImage]?
    let owner: Owner?
    /// The song count (`items` since February 2026, `tracks` before).
    let items: Count?
    let tracks: Count?

    var songCount: Int? { items?.total ?? tracks?.total }
}

struct SpotifyPage<Item: Decodable>: Decodable {
    /// Spotify sometimes puts null in place of an item it can't show.
    let items: [Item?]
    let next: String?
}

private struct SpotifyDeviceList: Decodable { let devices: [SpotifyDevice] }
private struct SpotifyArtistList: Decodable { let artists: [SpotifyArtist?] }
private struct SpotifyUser: Decodable {
    let id: String
    let displayName: String?
}

private struct SpotifyErrorBody: Decodable {
    struct Detail: Decodable {
        let status: Int?
        let message: String?
        let reason: String?
    }
    let error: Detail
}

extension Array where Element == SpotifyImage {
    /// The smallest image at least `width` points wide, or the largest there is.
    func best(for width: Int) -> URL? {
        let sorted = self.sorted { ($0.width ?? 0) < ($1.width ?? 0) }
        return (sorted.first { ($0.width ?? 0) >= width } ?? sorted.last).flatMap { URL(string: $0.url) }
    }
}
