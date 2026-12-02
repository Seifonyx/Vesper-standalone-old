import XCTest

/// The sources a person reaches from Home: Radio, Podcasts and adding a server.
final class SourcesUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func back(_ app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    func testSourcesOpenFromHome() {
        let app = XCUIApplication()
        app.launchEnvironment["VESPER_DEMO"] = "1"
        app.launch()

        let radio = app.buttons["source-radio"]
        XCTAssertTrue(radio.waitForExistence(timeout: 15), "Radio is on Home")
        XCTAssertTrue(app.buttons["source-podcasts"].exists, "Podcasts is on Home")
        shot("home-sources")

        radio.tap()
        XCTAssertTrue(app.navigationBars["Radio"].waitForExistence(timeout: 5), "the Radio screen opens")
        // Stations come from the internet; give them a moment for the screenshot, without depending on them.
        _ = app.staticTexts["Popular"].waitForExistence(timeout: 3)
        sleep(4)
        shot("radio")
        back(app)

        app.buttons["source-podcasts"].tap()
        XCTAssertTrue(app.navigationBars["Podcasts"].waitForExistence(timeout: 5), "the Podcasts screen opens")
        XCTAssertTrue(app.staticTexts["No shows yet"].waitForExistence(timeout: 5), "with a hint before you follow anything")
        shot("podcasts")
        back(app)

        let add = app.buttons["source-add-server"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        if !add.isHittable { radio.swipeLeft() }
        add.tap()
        XCTAssertTrue(app.navigationBars["Add a server"].waitForExistence(timeout: 5), "the Add a server form opens")
        XCTAssertTrue(app.textFields["server-address"].exists, "it asks for the address")
        XCTAssertFalse(app.buttons["connect-server"].isEnabled, "Connect waits for the details")
        app.buttons["Plex"].tap()
        XCTAssertTrue(app.buttons["Sign in with Plex"].waitForExistence(timeout: 3), "Plex offers its own sign-in")
        app.buttons["Navidrome"].tap()
        shot("add-server")
    }

    func testSearchLooksEverywhere() {
        let app = XCUIApplication()
        app.launchEnvironment["VESPER_DEMO"] = "1"
        app.launch()
        app.tabBars.buttons["Search"].tap()
        XCTAssertTrue(app.staticTexts["Search everything"].waitForExistence(timeout: 10))
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Glass")
        XCTAssertTrue(app.staticTexts["Your library"].waitForExistence(timeout: 10), "library matches come first")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Glass Garden")).firstMatch.exists)
        sleep(3)
        shot("search")
    }

    func testSpotifyExplainsHowToConnect() {
        let app = XCUIApplication()
        app.launchEnvironment["VESPER_DEMO"] = "1"
        app.launch()
        let tile = app.buttons["source-spotify"]
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "Spotify is on Home")
        if !tile.isHittable { app.buttons["source-radio"].swipeLeft() }
        tile.tap()
        XCTAssertTrue(app.navigationBars["Spotify"].waitForExistence(timeout: 5), "the Spotify screen opens")
        XCTAssertTrue(app.staticTexts["vesper://spotify-callback"].exists, "it shows the address to register")
        XCTAssertTrue(app.textFields["spotify-client-id"].exists, "it asks for the Client ID")
        XCTAssertFalse(app.buttons["spotify-connect"].isEnabled, "Connect waits for the Client ID")
        shot("spotify-setup")
    }
}
