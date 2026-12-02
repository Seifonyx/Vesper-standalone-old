import AVFoundation
import XCTest
@testable import Vesper

/// Servers, radio and podcasts, answered from canned replies: signing in, reading what they send, and the addresses
/// Vesper makes to play from them.
@MainActor
final class SourcesTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        MockURLProtocol.reset()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "src-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        try? FileManager.default.removeItem(at: folder)
    }

    private var http: HTTP { HTTP(session: MockURLProtocol.session()) }
    private func data(_ text: String) -> Data { Data(text.utf8) }

    private func account(_ kind: ServerKind, _ url: String = "https://music.example.com") -> ServerAccount {
        ServerAccount(id: "acc1", kind: kind, name: "Home", url: URL(string: url)!, user: "joe", userID: "u1")
    }

    // MARK: Tracks

    func testLibrariesSavedBeforeSourcesStillLoad() throws {
        let old = #"[{"id":"a.mp3","title":"A","artist":"B","album":"C","duration":12,"addedAt":0,"hasArtwork":false}]"#
        let tracks = try JSONDecoder().decode([Track].self, from: data(old))
        XCTAssertEqual(tracks.first?.source, .file)
        XCTAssertNil(tracks.first?.remoteURL)
        let station = Station(id: "s1", name: "Night FM", url: URL(string: "https://radio.example.com/live.mp3")!, favicon: nil,
                              tags: "jazz", country: "Japan", codec: "MP3", bitrate: 128, hls: false).track
        let again = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(station))
        XCTAssertEqual(again, station)
        XCTAssertTrue(again.isLive)
    }

    // MARK: Navidrome / Subsonic

    func testSubsonicSignsEveryRequest() {
        // The worked example in the Subsonic API documentation.
        XCTAssertEqual(SubsonicServer.token(password: "sesame", salt: "c19b2d"), "26719a1196d2a940705a59634eb18eab")
        var server = SubsonicServer(account: account(.subsonic, "https://music.example.com/navidrome/"), password: "sesame", http: http)
        server.makeSalt = { "c19b2d" }
        let url = server.url("ping")
        let q = queryItems(url)
        XCTAssertEqual(url.path, "/navidrome/rest/ping.view")
        XCTAssertEqual(q["u"], "joe")
        XCTAssertEqual(q["t"], "26719a1196d2a940705a59634eb18eab")
        XCTAssertEqual(q["s"], "c19b2d")
        XCTAssertEqual(q["f"], "json")
        XCTAssertNil(q["p"], "the password itself is never sent")
    }

    func testSubsonicAlbumsSongsAndStreams() async throws {
        MockURLProtocol.handler = { request in
            let path = request.url!.path
            if path.hasSuffix("getAlbumList2.view") {
                return (200, Data(#"{"subsonic-response":{"status":"ok","albumList2":{"album":[{"id":"al1","name":"Blue Hours","artist":"Ada Mori","coverArt":"al-al1","year":2021},{"id":"al2","name":"Tidal","artist":"Juno"}]}}}"#.utf8), [:])
            }
            if path.hasSuffix("getAlbum.view") {
                return (200, Data(#"{"subsonic-response":{"status":"ok","album":{"id":"al1","song":[{"id":"s1","title":"Lantern","artist":"Ada Mori","album":"Blue Hours","duration":245,"coverArt":"al-al1","suffix":"flac"},{"id":"s2","title":"Fog","artist":"Ada Mori","album":"Blue Hours","duration":200,"suffix":"ogg"}]}}}"#.utf8), [:])
            }
            return (404, Data(), [:])
        }
        let server = SubsonicServer(account: account(.subsonic), password: "pw", http: http)
        let albums = try await server.albums(offset: 0, size: 200)
        XCTAssertEqual(albums.map(\.title), ["Blue Hours", "Tidal"])
        let tracks = try await server.tracks(in: albums[0])
        XCTAssertEqual(tracks.map(\.title), ["Lantern", "Fog"])
        XCTAssertEqual(tracks[0].id, "server:acc1:s1")
        XCTAssertEqual(tracks[0].duration, 245)
        XCTAssertEqual(tracks[0].source, .server)
        XCTAssertEqual(tracks[0].format, "flac")
        let flac = queryItems(server.streamURL(for: tracks[0]))
        XCTAssertEqual(flac["id"], "s1")
        XCTAssertNil(flac["format"], "FLAC plays as it is")
        XCTAssertEqual(queryItems(server.streamURL(for: tracks[1]))["format"], "mp3", "Ogg is asked for as MP3")
        XCTAssertEqual(queryItems(server.artworkURL(for: "al-al1", size: 600))["id"], "al-al1")
    }

    func testSubsonicWrongPasswordIsSaidPlainlyAndNothingIsKept() async {
        MockURLProtocol.handler = { _ in
            (200, Data(#"{"subsonic-response":{"status":"failed","error":{"code":40,"message":"Wrong username or password"}}}"#.utf8), [:])
        }
        let store = ServerStore(defaults: defaults, http: http)
        do {
            try await store.addSubsonic(address: "music.example.com", user: "joe", password: "nope")
            XCTFail("a wrong password is refused")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Wrong username or password.")
        }
        XCTAssertTrue(store.accounts.isEmpty)
    }

    func testAddressesAreTidied() {
        XCTAssertEqual(normalizedServerURL("demo.navidrome.org/")?.absoluteString, "https://demo.navidrome.org")
        XCTAssertEqual(normalizedServerURL(" http://192.168.1.20:8096 ")?.absoluteString, "http://192.168.1.20:8096")
        XCTAssertNil(normalizedServerURL(""))
    }

    // MARK: Jellyfin

    func testJellyfinSignInKeepsOnlyTheToken() async throws {
        MockURLProtocol.handler = { request in
            let path = request.url!.path
            if path.hasSuffix("/Users/AuthenticateByName") {
                return (200, Data(#"{"AccessToken":"tok123","User":{"Id":"u1"}}"#.utf8), [:])
            }
            if path.hasSuffix("/Users/u1/Items") {
                return (200, Data(#"{"Items":[{"Id":"t1","Name":"Harbour","Album":"Coast","AlbumId":"a1","Artists":["Ines Okafor"],"RunTimeTicks":2450000000,"Container":"mp3"}]}"#.utf8), [:])
            }
            return (404, Data(), [:])
        }
        let store = ServerStore(defaults: defaults, http: http)
        let account = try await store.addJellyfin(address: "http://192.168.1.20:8096", user: "joe", password: "pw")
        defer { store.remove(account) }
        XCTAssertEqual(account.userID, "u1")
        XCTAssertEqual(Keychain.get(account.secretKey), "tok123", "the token, not the password, is kept")
        let client = try XCTUnwrap(store.client(for: account))
        let tracks = try await client.search("harbour")
        XCTAssertEqual(tracks.first?.title, "Harbour")
        XCTAssertEqual(tracks.first?.artist, "Ines Okafor")
        XCTAssertEqual(tracks.first?.duration ?? 0, 245, accuracy: 0.01)
        let stream = try XCTUnwrap(client.streamURL(for: tracks[0]))
        XCTAssertEqual(stream.path, "/Audio/t1/stream")
        XCTAssertEqual(queryItems(stream)["api_key"], "tok123")
        let auth = MockURLProtocol.requests.last?.value(forHTTPHeaderField: "Authorization") ?? ""
        XCTAssertTrue(auth.contains("Token=\"tok123\""), auth)
        // The server's own address and sign-in come back after a restart.
        XCTAssertEqual(ServerStore(defaults: defaults, http: http).accounts.map(\.id), [account.id])
    }

    // MARK: Plex

    func testPlexSearchFindsTracksAndTheirFiles() async throws {
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "plextok")
            return (200, Data(#"{"MediaContainer":{"Hub":[{"type":"album","Metadata":[]},{"type":"track","Metadata":[{"ratingKey":"77","title":"Glass","grandparentTitle":"Juno Park","parentTitle":"Bloom","duration":245000,"parentThumb":"/library/metadata/70/thumb/1","Media":[{"container":"flac","Part":[{"key":"/library/parts/90/1/file.flac","container":"flac"}]}]}]}]}}"#.utf8), [:])
        }
        let server = PlexServer(account: account(.plex, "http://192.168.1.20:32400"), token: "plextok", http: http)
        let tracks = try await server.search("glass")
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].artist, "Juno Park")
        XCTAssertEqual(tracks[0].duration, 245)
        XCTAssertEqual(tracks[0].format, "flac")
        let stream = try XCTUnwrap(server.streamURL(for: tracks[0]))
        XCTAssertEqual(stream.path, "/library/parts/90/1/file.flac")
        XCTAssertEqual(queryItems(stream)["X-Plex-Token"], "plextok")
    }

    // MARK: Radio

    func testRadioStationsAreReadAndSortedByHowTheyPlay() async throws {
        MockURLProtocol.handler = { _ in
            (200, Data(#"""
            [{"stationuuid":"a","name":"Night FM","url_resolved":"http://radio.example.com/night.mp3","favicon":"https://radio.example.com/n.png","tags":"jazz,lofi","country":"Japan","codec":"MP3","bitrate":128,"hls":0},
             {"stationuuid":"b","name":"Coast HLS","url_resolved":"https://radio.example.com/coast/playlist.m3u8","favicon":"","tags":"","country":"Norway","codec":"AAC","bitrate":96,"hls":1},
             {"stationuuid":"c","name":"Ogg Only","url_resolved":"http://radio.example.com/x.ogg","codec":"OGG","hls":0}]
            """#.utf8), [:])
        }
        let stations = try await RadioDirectory(http: http).search("night")
        XCTAssertEqual(stations.map(\.name), ["Night FM", "Coast HLS"], "stations Vesper can't play are left out")
        XCTAssertEqual(stations[0].subtitle, "Japan · Jazz · Lofi")
        let resolver = MediaResolver(library: LibraryStore(root: folder), servers: ServerStore(defaults: defaults, http: http),
                                     downloads: DownloadStore(root: folder, session: MockURLProtocol.session()))
        guard case .live = try await resolver.resolve(stations[0].track) else { return XCTFail("MP3 radio goes through the engine") }
        guard case .stream = try await resolver.resolve(stations[1].track) else { return XCTFail("HLS radio goes to the system player") }
        let store = RadioStore(defaults: defaults, directory: RadioDirectory(http: http))
        store.toggleFavourite(stations[0])
        XCTAssertEqual(RadioStore(defaults: defaults).favourites.map(\.name), ["Night FM"])
    }

    func testStationTitlesAreTakenOutOfTheAudio() {
        // 8 bytes of audio, then a title block, 8 more, an empty block, then 2.
        var meta = Data("StreamTitle='Ada Mori - Lantern';".utf8)
        meta.append(Data(repeating: 0, count: 48 - meta.count))
        var stream = Data("AAAAAAAA".utf8)
        stream.append(3)
        stream.append(meta)
        stream.append(Data("BBBBBBBB".utf8))
        stream.append(0)
        stream.append(Data("CC".utf8))
        var stripper = IcyStripper(interval: 8)
        var audio = Data()
        var titles: [String] = []
        var i = 0
        while i < stream.count {
            let piece = stream[i..<min(i + 5, stream.count)]
            let out = stripper.feed(Data(piece))
            audio.append(out.audio)
            titles += out.titles
            i += 5
        }
        XCTAssertEqual(String(decoding: audio, as: UTF8.self), "AAAAAAAABBBBBBBBCC")
        XCTAssertEqual(titles, ["Ada Mori - Lantern"])
    }

    func testRadioStreamIsDecodedAsItArrives() throws {
        let url = folder.appendingPathComponent("station.aac")
        try writeAACTone(to: url, hz: 440, seconds: 2)
        let bytes = try Data(contentsOf: url)
        let decoder = StreamDecoder(hint: kAudioFileAAC_ADTSType)
        var buffers: [AVAudioPCMBuffer] = []
        decoder.onBuffer = { buffers.append($0) }
        var i = 0
        while i < bytes.count {
            decoder.feed(bytes.subdata(in: i..<min(i + 1500, bytes.count)))
            i += 1500
        }
        let samples = leftChannel(buffers)
        let seconds = Double(samples.count) / 44_100
        print("[harness] decoded \(String(format: "%.2f", seconds)) s of a 2 s AAC stream in \(buffers.count) pieces")
        XCTAssertEqual(seconds, 2, accuracy: 0.25)
        let middle = Array(samples[4096..<(samples.count - 4096)])
        XCTAssertEqual(frequency(of: middle, rate: 44_100), 440, accuracy: 15)
        XCTAssertGreaterThan(rms(middle[...]), 0.2)
    }

    func testLiveRadioGetsEffectsButNotSpeed() throws {
        let url = folder.appendingPathComponent("live.aac")
        try writeAACTone(to: url, hz: 500, seconds: 3)
        let bytes = try Data(contentsOf: url)
        func render(_ effects: Effects) throws -> [Float] {
            let decoder = StreamDecoder(hint: kAudioFileAAC_ADTSType)
            var buffers: [AVAudioPCMBuffer] = []
            decoder.onBuffer = { buffers.append($0) }
            decoder.feed(bytes)
            let engine = PlaybackEngine(offline: true)
            try engine.enableOfflineRendering()
            engine.apply(effects)
            try engine.startLive(format: try XCTUnwrap(buffers.first).format)
            for b in buffers { engine.scheduleLive(b) }
            _ = try engine.render(seconds: 0.3)
            let out = try engine.render(seconds: 1.5)
            return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
        }
        var boosted = Effects.flat
        boosted.eq[4] = 12 // 500 Hz
        boosted.speed = 0.5
        let flat = try render(.flat)
        let lab = try render(boosted)
        let gain = 20 * log10(rms(lab[...]) / max(rms(flat[...]), 1e-9))
        let f = frequency(of: lab, rate: 44_100)
        print("[harness] live radio with +12 dB at 500 Hz and speed 0.5: \(String(format: "%+.1f", gain)) dB, \(Int(f)) Hz")
        XCTAssertGreaterThan(gain, 8, "the equalizer reaches live radio")
        XCTAssertEqual(f, 500, accuracy: 25, "speed and pitch stay put on live radio")
    }

    // MARK: Podcasts

    func testPodcastSearchAndFeed() async throws {
        let feed = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>
        <title>Night Signals</title><itunes:author>Ada Mori</itunes:author><itunes:image href="https://example.com/show.jpg"/>
        <item><title>First</title><guid>ep1</guid><pubDate>Mon, 30 Nov 2026 08:00:00 +0000</pubDate>
        <itunes:duration>305</itunes:duration><enclosure url="https://example.com/ep1.m4a" type="audio/x-m4a" length="1"/></item>
        <item><title>Second</title><guid>ep2</guid><pubDate>Tue, 01 Dec 2026 08:00:00 +0000</pubDate>
        <itunes:duration>1:02:03</itunes:duration><enclosure url="https://example.com/ep2.mp3" type="audio/mpeg" length="1"/>
        <description><![CDATA[<p>Hello &amp; welcome</p>]]></description></item>
        </channel></rss>
        """
        MockURLProtocol.handler = { request in
            if request.url!.host == "itunes.apple.com" {
                return (200, Data(#"{"resultCount":1,"results":[{"collectionName":"Night Signals","artistName":"Ada Mori","feedUrl":"https://example.com/feed.xml","artworkUrl600":"https://example.com/show600.jpg"}]}"#.utf8), [:])
            }
            return (200, Data(feed.utf8), [:])
        }
        let store = PodcastStore(defaults: defaults, http: http)
        let found = try await store.search("night signals")
        XCTAssertEqual(found.map(\.title), ["Night Signals"])
        let episodes = try await store.refresh(found[0])
        XCTAssertEqual(episodes.map(\.title), ["Second", "First"], "newest first")
        XCTAssertEqual(episodes[0].duration, 3723)
        XCTAssertEqual(episodes[1].duration, 305)
        XCTAssertEqual(episodes[0].summary, "Hello & welcome")
        let track = episodes[0].track
        XCTAssertEqual(track.source, .podcast)
        XCTAssertEqual(track.album, "Night Signals")
        XCTAssertEqual(track.artist, "Ada Mori")
        XCTAssertEqual(track.artworkRef, "https://example.com/show.jpg")
        store.toggleSubscription(found[0])
        XCTAssertEqual(PodcastStore(defaults: defaults).subscriptions.map(\.title), ["Night Signals"])
    }

    // MARK: Downloads

    func testEpisodesDownloadThenPlayFromTheFile() async throws {
        let audio = folder.appendingPathComponent("source.m4a")
        try writeAACTone(to: audio, hz: 330, seconds: 1)
        let bytes = try Data(contentsOf: audio)
        MockURLProtocol.handler = { _ in (200, bytes, ["Content-Type": "audio/mp4"]) }
        let downloads = DownloadStore(root: folder, session: MockURLProtocol.session())
        let resolver = MediaResolver(library: LibraryStore(root: folder), servers: ServerStore(defaults: defaults, http: http),
                                     downloads: downloads)
        resolver.patience = 20
        let episode = Track(id: "podcast:ep1", title: "First", artist: "Ada", album: "Night Signals", duration: 1, addedAt: Date(),
                            hasArtwork: false, source: .podcast, remoteURL: URL(string: "https://example.com/ep1.m4a")!, format: "m4a")
        guard case .file(let file) = try await resolver.resolve(episode) else { return XCTFail("a quick download plays from the file") }
        let engine = PlaybackEngine(offline: true)
        try engine.load(file)
        XCTAssertEqual(engine.duration, 1, accuracy: 0.1, "the downloaded file opens in the engine")

        try await downloads.keep(episode, from: URL(string: "https://example.com/ep1.m4a")!)
        XCTAssertTrue(downloads.isKept(episode))
        let before = MockURLProtocol.requests.count
        guard case .file(let kept) = try await resolver.resolve(episode) else { return XCTFail("kept episodes play offline") }
        XCTAssertEqual(kept.deletingLastPathComponent(), downloads.keptFolder)
        XCTAssertEqual(MockURLProtocol.requests.count, before, "no network for a downloaded episode")
        XCTAssertEqual(DownloadStore(root: folder).kept.map(\.id), ["podcast:ep1"], "downloads are remembered")
    }
}
