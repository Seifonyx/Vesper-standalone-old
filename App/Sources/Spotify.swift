import CryptoKit
import Foundation
import UIKit

/// Sign-in without a client secret (RFC 7636): Vesper makes a random verifier, sends its hash first, and proves it
/// owns the verifier when it trades the sign-in code for tokens.
enum PKCE {
    static func verifier() -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var rng = SystemRandomNumberGenerator()
        return String((0..<64).map { _ in chars[Int(rng.next() % UInt64(chars.count))] })
    }

    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

struct SpotifyPlaylist: Identifiable, Hashable {
    let id: String
    let name: String
    let owner: String
    let image: URL?
    let count: Int
}

/// What Spotify is playing, from its player API.
struct SpotifyState: Equatable {
    let isPlaying: Bool
    let progress: TimeInterval
    let uri: String?
    let duration: TimeInterval?
}

/// Lists Vesper opens from Library: Liked Songs, or one playlist.
enum SpotifyList: Hashable {
    case liked
    case playlist(SpotifyPlaylist)

    var title: String {
        switch self {
        case .liked: "Liked Songs"
        case .playlist(let p): p.name
        }
    }
}

enum SpotifyError: LocalizedError, Equatable {
    case notSignedIn
    case noDevice
    case premiumRequired
    case api(Int, String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "Connect Spotify first."
        case .noDevice: "Spotify isn't open on any device. Open the Spotify app once, then try again."
        case .premiumRequired: "Controlling Spotify needs Spotify Premium."
        case .api(429, _): "Spotify asked Vesper to slow down. Try again in a minute."
        case .api(_, let message): message.isEmpty ? "Spotify answered with an error." : "Spotify: \(message)"
        }
    }
}

/// Your Spotify account through Spotify's Web API: your playlists and Liked Songs, search, and control of the Spotify
/// app (play, pause, skip, seek). Spotify plays its own audio, so the Audio Lab can't reach it.
///
/// Spotify asks each app to register its own Client ID; you make one in Spotify's developer dashboard and paste it in.
@MainActor
final class SpotifyStore: ObservableObject {
    @Published var clientID: String {
        didSet { defaults.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.clientKey) }
    }
    @Published private(set) var isSignedIn = false
    @Published private(set) var userName: String?
    @Published private(set) var isPremium = true
    @Published private(set) var playlists: [SpotifyPlaylist] = []
    @Published private(set) var liked: [Track] = []

    static let redirectURI = "vesper://spotify-callback"
    static let scopes = ["user-library-read", "playlist-read-private", "playlist-read-collaborative", "user-read-private",
                         "user-read-playback-state", "user-modify-playback-state", "user-read-currently-playing"]
    private static let clientKey = "spotify.clientID"
    private static let api = URL(string: "https://api.spotify.com/v1")!
    private static let tokenURL = URL(string: "https://accounts.spotify.com/api/token")!

    private let defaults: UserDefaults
    private let session: URLSession
    private let refreshKey: String
    private var accessToken: String?
    private var expiry = Date.distantPast

    init(defaults: UserDefaults = .standard, session: URLSession = .shared, refreshKey: String = "spotify.refresh") {
        self.defaults = defaults
        self.session = session
        self.refreshKey = refreshKey
        clientID = defaults.string(forKey: Self.clientKey) ?? ""
        isSignedIn = Keychain.get(refreshKey) != nil
    }

    // MARK: Signing in

    func authorizeURL(challenge: String, state: String) -> URL {
        URL(string: "https://accounts.spotify.com/authorize")!.with([
            "client_id": clientID.trimmingCharacters(in: .whitespacesAndNewlines), "response_type": "code",
            "redirect_uri": Self.redirectURI, "code_challenge_method": "S256", "code_challenge": challenge,
            "scope": Self.scopes.joined(separator: " "), "state": state,
        ])
    }

    /// `open` shows Spotify's page and returns the address Spotify sends you back to.
    func signIn(open: (URL) async throws -> URL) async throws {
        guard !clientID.trimmingCharacters(in: .whitespaces).isEmpty else { throw SpotifyError.api(0, "Paste your Client ID first.") }
        let verifier = PKCE.verifier()
        let state = UUID().uuidString
        let back = try await open(authorizeURL(challenge: PKCE.challenge(for: verifier), state: state))
        let q = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let error = q.first(where: { $0.name == "error" })?.value {
            throw SpotifyError.api(0, error == "access_denied" ? "Sign-in was cancelled." : error)
        }
        guard q.first(where: { $0.name == "state" })?.value == state, let code = q.first(where: { $0.name == "code" })?.value else {
            throw SpotifyError.api(0, "Spotify's reply didn't match. Try again.")
        }
        try await token(["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirectURI, "code_verifier": verifier])
        try await loadLibrary()
    }

    func signOut() {
        Keychain.set(nil, for: refreshKey)
        accessToken = nil
        expiry = .distantPast
        isSignedIn = false
        userName = nil
        playlists = []
        liked = []
    }

    /// For tests: tokens as if signed in.
    func useTokens(access: String, refresh: String, expiresIn: TimeInterval = 3600) {
        accessToken = access
        expiry = Date().addingTimeInterval(expiresIn)
        Keychain.set(refresh, for: refreshKey)
        isSignedIn = true
    }

    private struct TokenReply: Decodable {
        let access_token: String
        let expires_in: Double?
        let refresh_token: String?
    }

    private func token(_ form: [String: String]) async throws {
        var all = form
        all["client_id"] = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: Self.tokenURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(URL(string: "x:")!.with(all).query!.utf8)
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let reply = try? JSONDecoder().decode(TokenReply.self, from: data) else {
            if code == 400 && form["grant_type"] == "refresh_token" { signOut() }
            let text = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error_description"] as? String
            throw SpotifyError.api(code, text ?? "Sign-in failed.")
        }
        accessToken = reply.access_token
        expiry = Date().addingTimeInterval((reply.expires_in ?? 3600) - 60)
        if let refresh = reply.refresh_token { Keychain.set(refresh, for: refreshKey) }
        isSignedIn = true
    }

    private func validToken() async throws -> String {
        if let accessToken, expiry > Date() { return accessToken }
        guard let refresh = Keychain.get(refreshKey) else { throw SpotifyError.notSignedIn }
        try await token(["grant_type": "refresh_token", "refresh_token": refresh])
        guard let accessToken else { throw SpotifyError.notSignedIn }
        return accessToken
    }

    // MARK: Requests

    /// One call to the Web API, refreshing the sign-in once if Spotify says it has run out.
    @discardableResult
    func send(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil) async throws -> Data {
        for attempt in 0..<2 {
            var request = URLRequest(url: Self.api.adding(path: path).with(query), timeoutInterval: 20)
            request.httpMethod = method
            request.setValue("Bearer \(try await validToken())", forHTTPHeaderField: "Authorization")
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            } else if method != "GET" {
                request.httpBody = Data()
            }
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(code) { return data }
            if code == 401 && attempt == 0 {
                accessToken = nil
                expiry = .distantPast
                continue
            }
            let error = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any]
            let reason = error?["reason"] as? String ?? ""
            let message = error?["message"] as? String ?? ""
            if reason == "PREMIUM_REQUIRED" || (code == 403 && message.lowercased().contains("premium")) { throw SpotifyError.premiumRequired }
            if reason == "NO_ACTIVE_DEVICE" || (code == 404 && message.lowercased().contains("device")) { throw SpotifyError.noDevice }
            throw SpotifyError.api(code, message)
        }
        throw SpotifyError.notSignedIn
    }

    private func get<T: Decodable>(_ type: T.Type, _ path: String, _ query: [String: String] = [:]) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await send("GET", path, query: query))
    }

    // MARK: Library

    struct Named: Decodable { let name: String? }
    struct Image: Decodable { let url: String }
    struct AlbumJSON: Decodable { let name: String?; let images: [Image]? }
    struct TrackJSON: Decodable {
        let uri: String
        let name: String?
        let duration_ms: Int?
        let artists: [Named]?
        let album: AlbumJSON?
        let is_local: Bool?
        let type: String?
    }
    private struct Saved: Decodable { let track: TrackJSON?; let item: TrackJSON? }
    private struct Page<T: Decodable>: Decodable { let items: [T]; let next: String?; let total: Int? }
    private struct Me: Decodable { let display_name: String?; let id: String; let product: String? }
    private struct PlaylistJSON: Decodable {
        struct Owner: Decodable { let display_name: String? }
        struct Count: Decodable { let total: Int? }
        let id: String
        let name: String?
        let owner: Owner?
        let images: [Image]?
        let tracks: Count?
        let items: Count?
    }
    private struct SearchReply: Decodable { let tracks: Page<TrackJSON>? }

    static func track(_ j: TrackJSON) -> Track? {
        guard j.is_local != true, (j.type ?? "track") == "track", j.uri.hasPrefix("spotify:track:") else { return nil }
        let album = j.album?.name ?? Track.unknownAlbum
        return Track(id: j.uri, title: j.name ?? "Untitled",
                     artist: j.artists?.compactMap(\.name).joined(separator: ", ").nonEmpty ?? Track.unknownArtist,
                     album: album, duration: Double(j.duration_ms ?? 0) / 1000, addedAt: Date(), hasArtwork: false,
                     source: .spotify, remoteID: j.uri, artworkRef: j.album?.images?.first?.url)
    }

    /// Your name, playlists and the newest of your Liked Songs.
    func loadLibrary() async throws {
        let me = try await get(Me.self, "me")
        userName = me.display_name ?? me.id
        isPremium = me.product.map { $0 == "premium" } ?? true
        var lists: [SpotifyPlaylist] = []
        var offset = 0
        while offset < 500 {
            let page = try await get(Page<PlaylistJSON>.self, "me/playlists", ["limit": "50", "offset": "\(offset)"])
            lists += page.items.map {
                SpotifyPlaylist(id: $0.id, name: $0.name ?? "Playlist", owner: $0.owner?.display_name ?? "",
                                image: $0.images?.first.flatMap { URL(string: $0.url) }, count: $0.tracks?.total ?? $0.items?.total ?? 0)
            }
            offset += 50
            if page.next == nil { break }
        }
        playlists = lists
        liked = try await likedSongs(limit: 200)
    }

    func likedSongs(limit: Int = 500) async throws -> [Track] {
        var out: [Track] = []
        var offset = 0
        while offset < limit {
            let page = try await get(Page<Saved>.self, "me/tracks", ["limit": "50", "offset": "\(offset)"])
            out += page.items.compactMap { ($0.track ?? $0.item).flatMap(Self.track) }
            offset += 50
            if page.next == nil { break }
        }
        return out
    }

    func tracks(in playlist: SpotifyPlaylist) async throws -> [Track] {
        var out: [Track] = []
        var offset = 0
        // Spotify has been moving playlist contents from /tracks to /items; either answers.
        var path = "playlists/\(playlist.id)/tracks"
        while offset < 1000 {
            let page: Page<Saved>
            do {
                page = try await get(Page<Saved>.self, path, ["limit": "100", "offset": "\(offset)"])
            } catch SpotifyError.api(let code, _) where (code == 404 || code == 410) && offset == 0 && path.hasSuffix("/tracks") {
                path = "playlists/\(playlist.id)/items"
                continue
            } catch SpotifyError.api(403, _) {
                throw SpotifyError.api(403, "Spotify doesn't let apps read this playlist (Spotify's own playlists are closed to apps).")
            }
            out += page.items.compactMap { ($0.track ?? $0.item).flatMap(Self.track) }
            offset += 100
            if page.next == nil { break }
        }
        return out
    }

    func tracks(of list: SpotifyList) async throws -> [Track] {
        switch list {
        case .liked: try await likedSongs()
        case .playlist(let p): try await tracks(in: p)
        }
    }

    func search(_ text: String) async throws -> [Track] {
        try await get(SearchReply.self, "search", ["q": text, "type": "track", "limit": "20"]).tracks?.items.compactMap(Self.track) ?? []
    }

    // MARK: Controlling the Spotify app

    private struct Device: Decodable { let id: String?; let type: String?; let is_active: Bool? }
    private struct Devices: Decodable { let devices: [Device] }

    /// Plays these songs, in order, in the Spotify app. If Spotify isn't open anywhere, the app is woken first.
    func play(uris: [String]) async throws {
        do {
            try await send("PUT", "me/player/play", body: ["uris": uris])
        } catch SpotifyError.noDevice {
            let device = try await wakeDevice()
            try await send("PUT", "me/player/play", query: ["device_id": device], body: ["uris": uris])
        }
    }

    func resume() async throws { try await send("PUT", "me/player/play") }
    func pause() async throws { try await send("PUT", "me/player/pause") }
    func seek(to seconds: TimeInterval) async throws {
        try await send("PUT", "me/player/seek", query: ["position_ms": "\(Int(seconds * 1000))"])
    }

    private struct PlayerJSON: Decodable {
        struct Item: Decodable { let uri: String?; let duration_ms: Int? }
        let is_playing: Bool?
        let progress_ms: Int?
        let item: Item?
    }

    func state() async throws -> SpotifyState? {
        let data = try await send("GET", "me/player")
        guard !data.isEmpty, let p = try? JSONDecoder().decode(PlayerJSON.self, from: data) else { return nil }
        return SpotifyState(isPlaying: p.is_playing ?? false, progress: Double(p.progress_ms ?? 0) / 1000, uri: p.item?.uri,
                            duration: p.item?.duration_ms.map { Double($0) / 1000 })
    }

    private func device() async throws -> String? {
        let list = try await get(Devices.self, "me/player/devices").devices
        let pick = list.first { $0.is_active == true } ?? list.first { $0.type == "Smartphone" } ?? list.first
        return pick?.id
    }

    private func wakeDevice() async throws -> String {
        if let id = try await device() { return id }
        if let url = URL(string: "spotify:") { _ = await UIApplication.shared.open(url) }
        for _ in 0..<10 {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            if let id = try await device() { return id }
        }
        throw SpotifyError.noDevice
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
