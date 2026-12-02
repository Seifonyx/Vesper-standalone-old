import XCTest
@testable import Alcyone

/// What plays next, in every mode.
final class PlayQueueTests: XCTestCase {
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state }
    }

    let songs = (1...5).map { Track(id: "s\($0)", title: "Song \($0)", artist: "A", album: "B", duration: 60, addedAt: .now, hasArtwork: false) }

    func testPlaysInOrderAndStopsAtTheEnd() {
        var q = PlayQueue()
        q.start(songs, at: 3, shuffle: false)
        XCTAssertEqual(q.current?.id, "s4")
        XCTAssertEqual(q.advanceAfterEnd()?.id, "s5")
        XCTAssertNil(q.advanceAfterEnd(), "nothing after the last song with repeat off")
    }

    func testRepeatAllWrapsAndRepeatOneHolds() {
        var q = PlayQueue()
        q.start(songs, at: 4, shuffle: false)
        q.repeatMode = .all
        XCTAssertEqual(q.advanceAfterEnd()?.id, "s1")
        q.repeatMode = .one
        XCTAssertEqual(q.advanceAfterEnd()?.id, "s1", "repeat one plays the same song again")
        XCTAssertEqual(q.skipForward()?.id, "s2", "a skip still moves on with repeat one")
    }

    func testShuffleStartsWithTheChosenSongAndKeepsEverySong() {
        var rng = Seeded(state: 42)
        var q = PlayQueue()
        q.start(songs, at: 2, shuffle: true, using: &rng)
        XCTAssertEqual(q.current?.id, "s3")
        XCTAssertEqual(Set(([q.current!] + q.upNext).map(\.id)), Set(songs.map(\.id)))
        XCTAssertEqual(q.upNext.count, 4)
    }

    func testShuffleOffReturnsToTheAlbumOrderAtTheSameSong() {
        var rng = Seeded(state: 7)
        var q = PlayQueue()
        q.start(songs, at: 0, shuffle: false)
        q.setShuffle(true, using: &rng)
        q.skipForward()
        let playing = q.current!.id
        q.setShuffle(false, using: &rng)
        XCTAssertEqual(q.current?.id, playing)
        XCTAssertEqual(q.upNext.map(\.id), songs.drop { $0.id != playing }.dropFirst().map(\.id))
    }

    func testBackFromTheFirstSong() {
        var q = PlayQueue()
        q.start(songs, at: 0, shuffle: false)
        XCTAssertEqual(q.skipBack()?.id, "s1", "stays on the first song")
        q.repeatMode = .all
        XCTAssertEqual(q.skipBack()?.id, "s5", "wraps to the last with repeat all")
    }

    func testNamesFromFileNames() {
        XCTAssertEqual(Track.guess(fromFileName: "Marlow Vey - Afterglow Avenue.mp3").title, "Afterglow Avenue")
        XCTAssertEqual(Track.guess(fromFileName: "Marlow Vey - Afterglow Avenue.mp3").artist, "Marlow Vey")
        XCTAssertEqual(Track.guess(fromFileName: "Just a title.m4a").title, "Just a title")
        XCTAssertNil(Track.guess(fromFileName: "Just a title.m4a").artist)
        XCTAssertEqual(formatTime(125), "2:05")
        XCTAssertEqual(formatTime(3725), "1:02:05")
    }
}
