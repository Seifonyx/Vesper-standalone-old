import XCTest

/// Playing a song the way a person does: Library, tap a song, the mini player appears, open the player, it plays,
/// time moves, pause stops it.
final class PlaybackTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func launchWithDemoSongs() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["VESPER_DEMO"] = "1"
        app.launch()
        return app
    }

    /// A row is one button whose label starts with the song's title.
    private func row(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func testLibraryListsTheSongs() {
        let app = launchWithDemoSongs()
        app.tabBars.buttons["Library"].tap()
        for title in ["Afterglow Avenue", "Glass Garden", "Static Bloom"] {
            XCTAssertTrue(row(app, title).waitForExistence(timeout: 15), "\(title) is in Library")
        }
        app.buttons["Albums"].tap()
        XCTAssertTrue(row(app, "Unknown album").waitForExistence(timeout: 5), "the albums view")
        app.buttons["Songs"].tap()
        shot("library-songs")
    }

    func testPlayingASong() {
        let app = launchWithDemoSongs()
        app.tabBars.buttons["Library"].tap()
        let song = row(app, "Afterglow Avenue")
        XCTAssertTrue(song.waitForExistence(timeout: 15))
        song.tap()

        // iOS 26 keeps two copies of the bar above the tabs (open and folded); tap the one on screen.
        let minis = app.buttons.matching(identifier: "mini-player")
        XCTAssertTrue(minis.firstMatch.waitForExistence(timeout: 10), "the mini player appears")
        let mini = (0..<minis.count).map { minis.element(boundBy: $0) }.first { $0.isHittable } ?? minis.firstMatch
        shot("mini-player")
        mini.tap()

        let title = app.staticTexts["now-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "Now Playing opens")
        XCTAssertEqual(title.label, "Afterglow Avenue")
        let playPause = app.buttons["play-pause"]
        XCTAssertEqual(playPause.label, "Pause", "it is playing")

        let elapsed = app.staticTexts["elapsed"]
        let moved = NSPredicate(format: "label != '0:00'")
        expectation(for: moved, evaluatedWith: elapsed)
        waitForExpectations(timeout: 8)
        shot("now-playing")

        playPause.tap()
        XCTAssertEqual(app.buttons["play-pause"].label, "Play", "paused")
        let at = elapsed.label
        sleep(2)
        XCTAssertEqual(elapsed.label, at, "time stands still while paused")

        app.buttons["Next"].tap()
        XCTAssertTrue(app.staticTexts["now-title"].label != "Afterglow Avenue", "Next moves to another song")
    }
}
