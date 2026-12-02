import XCTest
@testable import Vesper

/// Spotify, answered from canned replies: the sign-in, reading the library, renewing the sign-in, plain errors, and
/// handing a run of queued songs to the Spotify app.
@MainActor
final class SpotifyTests: XCTestCase {
    private var defaults: UserDefaults!
    private var store: SpotifyStore!
    private let refreshKey = "spotify.test.\(UUID().uuidString)"

    override func setUp() async throws {
        MockURLProtocol.reset()
        defaults = UserDefaults(suiteName: "sp-\(UUID().uuidString)")
        store = SpotifyStore(defaults: defaults, session: MockURLProtocol.session(), refreshKey: refreshKey)
        store.clientID = "client123"
    }

    override func tearDown() async throws {
        store.signOut()
        MockURLProtocol.reset()
    }

    private func body(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            out.append(buffer, count: n)
        }
        return out
    }

    private func reply(_ code: Int, _ json: String) -> (Int, Data, [String: String]) {
        (code, Data(json.utf8), ["Content-Type": "application/json"])
    }

    func testSignInSendsOnlyTheChallenge() {
        // RFC 7636, appendix B.
        XCTAssertEqual(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWW2LWuyNkfuM")
        XCTAssertEqual(PKCE.verifier().count, 64)
        let q = queryItems(store.authorizeURL(challenge: "abc", state: "s1"))
        XCTAssertEqual(q["client_id"], "client123")
        XCTAssertEqual(q["redirect_uri"], "vesper://spotify-callback")
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(q["code_challenge"], "abc")
        XCTAssertTrue(q["scope"]?.contains("user-modify-playback-state") == true)
        XCTAssertNil(q["client_secret"], "no secret is ever in the app")
    }

    func testSignInThenLibrary() async throws {
        MockURLProtocol.handler = { request in
            let url = request.url!
            if url.host == "accounts.spotify.com" {
                return (200, Data(#"{"access_token":"acc1","token_type":"Bearer","expires_in":3600,"refresh_token":"ref1"}"#.utf8), [:])
            }
            switch url.path {
            case "/v1/me": return (200, Data(#"{"id":"ada","display_name":"Ada","product":"premium"}"#.utf8), [:])
            case "/v1/me/playlists":
                return (200, Data(#"{"items":[{"id":"p1","name":"Late Drive","owner":{"display_name":"Ada"},"images":[{"url":"https://i.scdn.co/a.jpg"}],"tracks":{"total":42}}],"next":null}"#.utf8), [:])
            case "/v1/me/tracks":
                return (200, Data(#"{"items":[{"track":{"uri":"spotify:track:1","name":"Harbour","duration_ms":245000,"artists":[{"name":"Ines Okafor"},{"name":"Juno Park"}],"album":{"name":"Coast","images":[{"url":"https://i.scdn.co/c.jpg"}]},"is_local":false,"type":"track"}},{"track":{"uri":"spotify:local:x","name":"Local file","is_local":true}}],"next":null}"#.utf8), [:])
            default: return (404, Data(), [:])
            }
        }
        var askedFor: URL?
        try await store.signIn { url in
            askedFor = url
            let state = queryItems(url)["state"] ?? ""
            return URL(string: "vesper://spotify-callback?code=code1&state=\(state)")!
        }
        XCTAssertEqual(askedFor?.host, "accounts.spotify.com")
        let exchange = try XCTUnwrap(MockURLProtocol.requests.first { $0.url?.host == "accounts.spotify.com" })
        let form = String(decoding: body(exchange), as: UTF8.self)
        XCTAssertTrue(form.contains("grant_type=authorization_code"), form)
        XCTAssertTrue(form.contains("code=code1"), form)
        XCTAssertTrue(form.contains("code_verifier="), form)
        XCTAssertTrue(store.isSignedIn)
        XCTAssertEqual(Keychain.get(refreshKey), "ref1", "the renewal token is in the Keychain")
        XCTAssertEqual(store.userName, "Ada")
        XCTAssertEqual(store.playlists.map(\.name), ["Late Drive"])
        XCTAssertEqual(store.playlists.first?.count, 42)
        XCTAssertEqual(store.liked.count, 1, "local files on Spotify can't be played from here")
        let song = try XCTUnwrap(store.liked.first)
        XCTAssertEqual(song.source, .spotify)
        XCTAssertEqual(song.remoteID, "spotify:track:1")
        XCTAssertEqual(song.artist, "Ines Okafor, Juno Park")
        XCTAssertEqual(song.duration, 245)
        XCTAssertEqual(song.artworkRef, "https://i.scdn.co/c.jpg")
    }

    func testAWrongReplyIsRefused() async {
        do {
            try await store.signIn { _ in URL(string: "vesper://spotify-callback?code=code1&state=someone-else")! }
            XCTFail("a reply for another sign-in is refused")
        } catch {
            XCTAssertFalse(store.isSignedIn)
        }
    }

    func testExpiredSignInIsRenewedOnce() async throws {
        store.useTokens(access: "old", refresh: "ref1")
        var calls = 0
        MockURLProtocol.handler = { request in
            if request.url!.host == "accounts.spotify.com" {
                return (200, Data(#"{"access_token":"new","expires_in":3600}"#.utf8), [:])
            }
            calls += 1
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer old" {
                return (401, Data(#"{"error":{"status":401,"message":"The access token expired"}}"#.utf8), [:])
            }
            return (200, Data(#"{"tracks":{"items":[{"uri":"spotify:track:9","name":"Fog","duration_ms":1000,"artists":[{"name":"A"}]}]}}"#.utf8), [:])
        }
        let found = try await store.search("fog")
        XCTAssertEqual(found.map(\.title), ["Fog"])
        XCTAssertEqual(calls, 2, "one refused call, one after renewing")
        XCTAssertEqual(Keychain.get(refreshKey), "ref1", "the renewal token is kept when Spotify sends no new one")
    }

    func testNoPremiumIsSaidPlainly() async {
        store.useTokens(access: "acc", refresh: "ref1")
        MockURLProtocol.handler = { _ in
            (403, Data(#"{"error":{"status":403,"message":"Player command failed: Premium required","reason":"PREMIUM_REQUIRED"}}"#.utf8), [:])
        }
        do {
            try await store.play(uris: ["spotify:track:1"])
            XCTFail("needs Premium")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Controlling Spotify needs Spotify Premium.")
        }
    }

    func testAQueueRunGoesToSpotifyInOneGo() async throws {
        store.useTokens(access: "acc", refresh: "ref1")
        MockURLProtocol.handler = { request in
            if request.url!.path == "/v1/me/player" { return (204, Data(), [:]) }
            return (204, Data(), [:])
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = LibraryStore(root: folder)
        let player = Player(library: library)
        player.resolver = MediaResolver(library: library, servers: ServerStore(defaults: defaults), downloads: DownloadStore(root: folder))
        player.spotify = store
        func song(_ n: Int, _ source: TrackSource) -> Track {
            Track(id: source == .spotify ? "spotify:track:\(n)" : "file\(n).mp3", title: "Song \(n)", artist: "A", album: "B",
                  duration: 200, addedAt: Date(), hasArtwork: false, source: source,
                  remoteID: source == .spotify ? "spotify:track:\(n)" : nil)
        }
        let queue = [song(1, .spotify), song(2, .spotify), song(3, .file), song(4, .spotify)]
        player.play(queue, startAt: 0, shuffle: false)
        XCTAssertEqual(player.upcomingSpotifyRun(), ["spotify:track:1", "spotify:track:2"], "the run stops at the next file")
        var play: URLRequest?
        for _ in 0..<50 where play == nil {
            try await Task.sleep(nanoseconds: 100_000_000)
            play = MockURLProtocol.requests.first { $0.url?.path == "/v1/me/player/play" }
        }
        let request = try XCTUnwrap(play, "Vesper told Spotify to play")
        let sent = try JSONSerialization.jsonObject(with: body(request)) as? [String: Any]
        XCTAssertEqual(sent?["uris"] as? [String], ["spotify:track:1", "spotify:track:2"])
        XCTAssertEqual(player.output, .spotify)
        XCTAssertFalse(player.effectsReach, "the Lab knows it can't reach Spotify")
        player.pause()
    }
}
