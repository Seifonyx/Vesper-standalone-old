import XCTest

/// The app as a person meets it: it opens, the four tabs are there, and each one opens its screen.
final class LaunchTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func testTabsAreThere() {
        let app = XCUIApplication()
        app.launch()
        for name in ["Home", "Library", "Search", "Lab"] {
            XCTAssertTrue(app.tabBars.buttons[name].waitForExistence(timeout: 15), "the \(name) tab")
        }
        shot("home")
    }

    func testEachTabOpensItsScreen() {
        let app = XCUIApplication()
        app.launch()
        let screens = [("Library", "Library"), ("Search", "Search"), ("Lab", "Audio Lab"), ("Home", "Home")]
        for (tab, title) in screens {
            let button = app.tabBars.buttons[tab]
            XCTAssertTrue(button.waitForExistence(timeout: 15), "the \(tab) tab")
            button.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "\(tab) opens \(title)")
        }
        app.tabBars.buttons["Lab"].tap()
        shot("lab")
    }
}
