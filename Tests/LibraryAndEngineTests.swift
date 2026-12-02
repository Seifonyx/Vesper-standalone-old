import AVFoundation
import XCTest
@testable import Alcyone

/// The library reads real files, and the engine really plays them: time moves, seeks land, the end is noticed.
@MainActor
final class LibraryAndEngineTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func tone(_ name: String, seconds: Double) throws -> URL {
        let url = root.appendingPathComponent(name)
        try DemoLibrary.writeTone(to: url, hz: 330, seconds: seconds)
        return url
    }

    func testImportReadsNameArtistAndLength() async throws {
        let source = try tone("Ines Okafor - Glass Garden.caf", seconds: 3)
        let library = LibraryStore(root: root.appendingPathComponent("store"))
        await library.importFiles([source])
        XCTAssertEqual(library.tracks.count, 1)
        let t = try XCTUnwrap(library.tracks.first)
        XCTAssertEqual(t.title, "Glass Garden")
        XCTAssertEqual(t.artist, "Ines Okafor")
        XCTAssertEqual(t.duration, 3, accuracy: 0.05)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url(of: t).path), "the file was copied in")
    }

    func testTheLibraryIsRememberedAndFilesDroppedInAreFound() async throws {
        let store = root.appendingPathComponent("store")
        let first = LibraryStore(root: store)
        try DemoLibrary.writeTone(to: first.musicFolder.appendingPathComponent("Juno Park - Static Bloom.caf"), hz: 440, seconds: 2)
        await first.rescan()
        XCTAssertEqual(first.tracks.map(\.title), ["Static Bloom"])
        let again = LibraryStore(root: store)
        XCTAssertEqual(again.tracks.map(\.title), ["Static Bloom"], "read back from library.json")
        try FileManager.default.removeItem(at: again.musicFolder.appendingPathComponent("Juno Park - Static Bloom.caf"))
        await again.rescan()
        XCTAssertTrue(again.tracks.isEmpty, "a deleted file is forgotten")
    }

    func testEnginePlaysSeeksAndFinishes() async throws {
        try AVAudioSession.sharedInstance().setCategory(.playback)
        try AVAudioSession.sharedInstance().setActive(true)
        let engine = PlaybackEngine()
        try engine.load(try tone("long.caf", seconds: 6))
        XCTAssertEqual(engine.duration, 6, accuracy: 0.01)
        try engine.play()
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertGreaterThan(engine.currentTime, 0.5, "time moves while playing")
        engine.seek(to: 5)
        XCTAssertGreaterThanOrEqual(engine.currentTime, 4.9, "the seek landed")
        let ended = expectation(description: "the end of the song is noticed")
        engine.onFinished = { ended.fulfill() }
        await fulfillment(of: [ended], timeout: 5)
        engine.pause()
    }
}
