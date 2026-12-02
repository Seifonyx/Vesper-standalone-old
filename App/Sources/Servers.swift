import CryptoKit
import Foundation

enum ServerKind: String, Codable, CaseIterable, Identifiable {
    case subsonic, jellyfin, plex

    var id: String { rawValue }

    var label: String {
        switch self {
        case .subsonic: "Navidrome"
        case .jellyfin: "Jellyfin"
        case .plex: "Plex"
        }
    }

    var detail: String {
        switch self {
        case .subsonic: "Navidrome, or any Subsonic server (Airsonic, Gonic, Ampache)"
        case .jellyfin: "Jellyfin or Emby"
        case .plex: "Plex Media Server"
        }
    }
}

/// A server you added. Its password or token is in the Keychain under `secretKey`.
struct ServerAccount: Codable, Identifiable, Hashable {
    var id: String
    var kind: ServerKind
    var name: String
    var url: URL
    var user: String
    /// Jellyfin's user id.
    var userID: String?

    var secretKey: String { "server.\(id)" }
}

struct ServerAlbum: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let artworkRef: String?
    let year: Int?
}

/// What every server can do for Vesper.
protocol MusicServer {
    var account: ServerAccount { get }
    func check() async throws
    func albums(offset: Int, size: Int) async throws -> [ServerAlbum]
    func tracks(in album: ServerAlbum) async throws -> [Track]
    func search(_ text: String) async throws -> [Track]
    func streamURL(for track: Track) -> URL?
    func artworkURL(for ref: String, size: Int) -> URL?
}

/// File types Vesper's engine reads. Anything else is asked for as MP3 where the server can convert.
let playableFormats: Set<String> = ["mp3", "m4a", "aac", "mp4", "wav", "aif", "aiff", "caf", "flac", "alac"]

// MARK: - Navidrome and other Subsonic servers

struct SubsonicServer: MusicServer {
    let account: ServerAccount
    let password: String
    var http = HTTP()
    var makeSalt: () -> String = { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased() }

    /// The Subsonic sign-in token: md5(password + salt), in lowercase hex.
    static func token(password: String, salt: String) -> String {
        Insecure.MD5.hash(data: Data((password + salt).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func url(_ method: String, _ params: [String: String] = [:]) -> URL {
        let salt = makeSalt()
        var all = params
        all["u"] = account.user
        all["t"] = Self.token(password: password, salt: salt)
        all["s"] = salt
        all["v"] = "1.16.1"
        all["c"] = "Vesper"
        all["f"] = "json"
        return account.url.adding(path: "rest/\(method).view").with(all)
    }

    private struct Envelope: Decodable {
        let response: Body
        enum CodingKeys: String, CodingKey { case response = "subsonic-response" }
    }
    private struct Body: Decodable {
        let status: String
        let error: Failure?
        let albumList2: AlbumList?
        let album: AlbumWithSongs?
        let searchResult3: SearchResult?
    }
    private struct Failure: Decodable { let code: Int?; let message: String? }
    private struct AlbumList: Decodable { let album: [AlbumItem]? }
    private struct AlbumItem: Decodable {
        let id: String
        let name: String?
        let title: String?
        let artist: String?
        let coverArt: String?
        let year: Int?
    }
    private struct AlbumWithSongs: Decodable { let song: [Song]? }
    private struct SearchResult: Decodable { let song: [Song]? }
    private struct Song: Decodable {
        let id: String
        let title: String?
        let artist: String?
        let album: String?
        let duration: Int?
        let coverArt: String?
        let suffix: String?
    }

    private func call(_ method: String, _ params: [String: String] = [:]) async throws -> Body {
        let body = try await http.json(Envelope.self, url(method, params)).response
        guard body.status == "ok" else {
            let text = body.error?.message ?? "The server refused."
            throw SourceError.message(body.error?.code == 40 ? "Wrong username or password." : text)
        }
        return body
    }

    func check() async throws { _ = try await call("ping") }

    func albums(offset: Int, size: Int) async throws -> [ServerAlbum] {
        let body = try await call("getAlbumList2", ["type": "alphabeticalByName", "size": "\(size)", "offset": "\(offset)"])
        return (body.albumList2?.album ?? []).map {
            ServerAlbum(id: $0.id, title: $0.name ?? $0.title ?? "Untitled", artist: $0.artist ?? Track.unknownArtist,
                        artworkRef: $0.coverArt, year: $0.year)
        }
    }

    func tracks(in album: ServerAlbum) async throws -> [Track] {
        try await call("getAlbum", ["id": album.id]).album?.song?.map(track) ?? []
    }

    func search(_ text: String) async throws -> [Track] {
        try await call("search3", ["query": text, "songCount": "40", "albumCount": "0", "artistCount": "0"]).searchResult3?.song?.map(track) ?? []
    }

    private func track(_ s: Song) -> Track {
        Track(id: "server:\(account.id):\(s.id)", title: s.title ?? "Untitled", artist: s.artist ?? Track.unknownArtist,
              album: s.album ?? Track.unknownAlbum, duration: TimeInterval(s.duration ?? 0), addedAt: Date(), hasArtwork: false,
              source: .server, accountID: account.id, remoteID: s.id, artworkRef: s.coverArt, format: s.suffix?.lowercased())
    }

    func streamURL(for track: Track) -> URL? {
        guard let id = track.remoteID else { return nil }
        var params = ["id": id]
        if let f = track.format, !playableFormats.contains(f) { params["format"] = "mp3" }
        return url("stream", params)
    }

    func artworkURL(for ref: String, size: Int) -> URL? { url("getCoverArt", ["id": ref, "size": "\(size)"]) }
}

// MARK: - Jellyfin

struct JellyfinServer: MusicServer {
    let account: ServerAccount
    let token: String
    var http = HTTP()

    static func authorization(token: String?) -> String {
        var parts = ["Client=\"Vesper\"", "Device=\"iPhone\"", "DeviceId=\"\(deviceID)\"", "Version=\"1\""]
        if let token { parts.append("Token=\"\(token)\"") }
        return "MediaBrowser " + parts.joined(separator: ", ")
    }

    static var deviceID: String {
        let key = "vesper.deviceID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    struct SignIn: Decodable {
        struct UserInfo: Decodable { let Id: String }
        let AccessToken: String
        let User: UserInfo
    }

    /// Signs in with a name and password; the result's token is what Vesper keeps.
    static func signIn(url: URL, user: String, password: String, http: HTTP = HTTP()) async throws -> SignIn {
        var request = URLRequest(url: url.adding(path: "Users/AuthenticateByName"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authorization(token: nil), forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["Username": user, "Pw": password])
        do {
            return try await http.json(SignIn.self, request)
        } catch SourceError.status(let code) where code == 401 || code == 400 {
            throw SourceError.message("Wrong username or password.")
        }
    }

    private struct Items: Decodable { let Items: [Item] }
    private struct Item: Decodable {
        let Id: String
        let Name: String?
        let Album: String?
        let AlbumId: String?
        let AlbumArtist: String?
        let Artists: [String]?
        let RunTimeTicks: Int64?
        let ProductionYear: Int?
        let Container: String?
        let ImageTags: [String: String]?
    }

    private var userID: String { account.userID ?? "" }

    private func items(_ params: [String: String]) async throws -> [Item] {
        let url = account.url.adding(path: "Users/\(userID)/Items").with(params)
        return try await http.json(Items.self, url, headers: ["Authorization": Self.authorization(token: token)]).Items
    }

    func check() async throws { _ = try await items(["IncludeItemTypes": "MusicAlbum", "Recursive": "true", "Limit": "1"]) }

    func albums(offset: Int, size: Int) async throws -> [ServerAlbum] {
        try await items(["IncludeItemTypes": "MusicAlbum", "Recursive": "true", "SortBy": "SortName", "SortOrder": "Ascending",
                         "StartIndex": "\(offset)", "Limit": "\(size)"]).map {
            ServerAlbum(id: $0.Id, title: $0.Name ?? "Untitled", artist: $0.AlbumArtist ?? Track.unknownArtist,
                        artworkRef: $0.ImageTags?["Primary"] != nil ? $0.Id : nil, year: $0.ProductionYear)
        }
    }

    func tracks(in album: ServerAlbum) async throws -> [Track] {
        try await items(["ParentId": album.id, "IncludeItemTypes": "Audio", "Recursive": "true",
                         "SortBy": "ParentIndexNumber,IndexNumber,SortName"]).map(track)
    }

    func search(_ text: String) async throws -> [Track] {
        try await items(["SearchTerm": text, "IncludeItemTypes": "Audio", "Recursive": "true", "Limit": "40"]).map(track)
    }

    private func track(_ i: Item) -> Track {
        Track(id: "server:\(account.id):\(i.Id)", title: i.Name ?? "Untitled",
              artist: i.Artists?.first ?? i.AlbumArtist ?? Track.unknownArtist, album: i.Album ?? Track.unknownAlbum,
              duration: Double(i.RunTimeTicks ?? 0) / 10_000_000, addedAt: Date(), hasArtwork: false, source: .server,
              accountID: account.id, remoteID: i.Id, artworkRef: i.AlbumId ?? i.Id, format: i.Container?.lowercased())
    }

    func streamURL(for track: Track) -> URL? {
        guard let id = track.remoteID else { return nil }
        if let f = track.format, !playableFormats.contains(f) {
            return account.url.adding(path: "Audio/\(id)/stream.mp3").with(["audioCodec": "mp3", "api_key": token])
        }
        return account.url.adding(path: "Audio/\(id)/stream").with(["static": "true", "api_key": token])
    }

    func artworkURL(for ref: String, size: Int) -> URL? {
        account.url.adding(path: "Items/\(ref)/Images/Primary").with(["maxWidth": "\(size)", "api_key": token])
    }
}

// MARK: - Plex

struct PlexServer: MusicServer {
    let account: ServerAccount
    let token: String
    var http = HTTP()

    static var clientID: String {
        let key = "vesper.plexClientID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    static func headers(token: String?) -> [String: String] {
        var h = ["Accept": "application/json", "X-Plex-Product": "Vesper", "X-Plex-Client-Identifier": clientID,
                 "X-Plex-Device-Name": "Vesper on iPhone", "X-Plex-Platform": "iOS"]
        if let token { h["X-Plex-Token"] = token }
        return h
    }

    private struct Container: Decodable { let MediaContainer: Body }
    private struct Body: Decodable {
        let Metadata: [Item]?
        let Hub: [Hub]?
        let Directory: [Directory]?
    }
    private struct Hub: Decodable { let type: String?; let Metadata: [Item]? }
    private struct Directory: Decodable { let key: String; let type: String? }
    private struct Item: Decodable {
        let ratingKey: String
        let title: String?
        let parentTitle: String?
        let grandparentTitle: String?
        let originalTitle: String?
        let duration: Int?
        let thumb: String?
        let parentThumb: String?
        let year: Int?
        let Media: [Media]?
    }
    private struct Media: Decodable { let Part: [Part]?; let container: String? }
    private struct Part: Decodable { let key: String; let container: String? }

    private func get(_ path: String, _ params: [String: String] = [:]) async throws -> Body {
        try await http.json(Container.self, account.url.adding(path: path).with(params), headers: Self.headers(token: token)).MediaContainer
    }

    func check() async throws { _ = try await get("library/sections") }

    private func musicSection() async throws -> String {
        guard let key = try await get("library/sections").Directory?.first(where: { $0.type == "artist" })?.key else {
            throw SourceError.message("This Plex server has no music library.")
        }
        return key
    }

    func albums(offset: Int, size: Int) async throws -> [ServerAlbum] {
        let section = try await musicSection()
        return try await get("library/sections/\(section)/all", ["type": "9", "X-Plex-Container-Start": "\(offset)",
                                                                  "X-Plex-Container-Size": "\(size)"]).Metadata?.map {
            ServerAlbum(id: $0.ratingKey, title: $0.title ?? "Untitled", artist: $0.parentTitle ?? Track.unknownArtist,
                        artworkRef: $0.thumb, year: $0.year)
        } ?? []
    }

    func tracks(in album: ServerAlbum) async throws -> [Track] {
        try await get("library/metadata/\(album.id)/children").Metadata?.compactMap(track) ?? []
    }

    func search(_ text: String) async throws -> [Track] {
        let hubs = try await get("hubs/search", ["query": text, "limit": "40"]).Hub ?? []
        return hubs.filter { $0.type == "track" }.flatMap { $0.Metadata ?? [] }.compactMap(track)
    }

    private func track(_ i: Item) -> Track? {
        guard let part = i.Media?.first?.Part?.first else { return nil }
        let format = (part.container ?? i.Media?.first?.container ?? (part.key as NSString).pathExtension).lowercased()
        return Track(id: "server:\(account.id):\(i.ratingKey)", title: i.title ?? "Untitled",
                     artist: i.originalTitle ?? i.grandparentTitle ?? Track.unknownArtist, album: i.parentTitle ?? Track.unknownAlbum,
                     duration: Double(i.duration ?? 0) / 1000, addedAt: Date(), hasArtwork: false, source: .server,
                     accountID: account.id, remoteID: part.key, artworkRef: i.parentThumb ?? i.thumb,
                     format: format.isEmpty ? nil : format)
    }

    func streamURL(for track: Track) -> URL? {
        guard let key = track.remoteID else { return nil }
        return account.url.adding(path: key).with(["X-Plex-Token": token])
    }

    func artworkURL(for ref: String, size: Int) -> URL? {
        account.url.adding(path: "photo/:/transcode").with(["width": "\(size)", "height": "\(size)", "minSize": "1",
                                                            "url": ref, "X-Plex-Token": token])
    }

    // MARK: Signing in through plex.tv

    struct Pin: Decodable { let id: Int; let code: String; let authToken: String? }

    static func createPin(http: HTTP = HTTP()) async throws -> Pin {
        var request = URLRequest(url: URL(string: "https://plex.tv/api/v2/pins?strong=true")!)
        request.httpMethod = "POST"
        for (k, v) in headers(token: nil) { request.setValue(v, forHTTPHeaderField: k) }
        return try await http.json(Pin.self, request)
    }

    /// The page where you approve Vesper; it comes back to vesper://plex when done.
    static func authURL(for pin: Pin) -> URL {
        var c = URLComponents(string: "https://app.plex.tv/auth")!
        var f = URLComponents()
        f.queryItems = [URLQueryItem(name: "clientID", value: clientID), URLQueryItem(name: "code", value: pin.code),
                        URLQueryItem(name: "context[device][product]", value: "Vesper"),
                        URLQueryItem(name: "forwardUrl", value: "vesper://plex")]
        c.fragment = "?" + (f.percentEncodedQuery ?? "")
        return c.url!
    }

    static func checkPin(_ pin: Pin, http: HTTP = HTTP()) async throws -> String? {
        try await http.json(Pin.self, URL(string: "https://plex.tv/api/v2/pins/\(pin.id)")!, headers: headers(token: nil)).authToken
    }

    struct Resource: Decodable {
        struct Connection: Decodable { let uri: String; let local: Bool?; let relay: Bool? }
        let name: String
        let provides: String?
        let accessToken: String?
        let connections: [Connection]?
    }

    /// Your Plex servers, and for the first one an address this phone can reach: on your network first, then remote,
    /// then Plex's relay.
    static func findServer(userToken: String, http: HTTP = HTTP()) async throws -> (name: String, url: URL, token: String) {
        let resources = try await http.json([Resource].self, URL(string: "https://plex.tv/api/v2/resources?includeHttps=1&includeRelay=1")!,
                                            headers: headers(token: userToken))
        guard let server = resources.first(where: { ($0.provides ?? "").contains("server") }) else {
            throw SourceError.message("No Plex server is linked to this account.")
        }
        let token = server.accessToken ?? userToken
        let ordered = (server.connections ?? []).sorted { rank($0) < rank($1) }
        for c in ordered {
            guard let url = URL(string: c.uri) else { continue }
            var request = URLRequest(url: url.adding(path: "identity"), timeoutInterval: 4)
            for (k, v) in headers(token: token) { request.setValue(v, forHTTPHeaderField: k) }
            if (try? await http.data(request)) != nil { return (server.name, url, token) }
        }
        throw SourceError.message("Found \(server.name), but couldn't reach it from this phone.")
    }

    private static func rank(_ c: Resource.Connection) -> Int {
        if c.relay == true { return 2 }
        return c.local == true ? 0 : 1
    }
}
