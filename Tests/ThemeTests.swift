import XCTest
@testable import Alcyone

/// The colours stay readable: text 4.5:1 on the ground, controls 3:1.
final class ThemeTests: XCTestCase {
    func testTextIsReadable() {
        let c = Theme.textRGB.contrast(with: Theme.groundRGB)
        XCTAssertGreaterThanOrEqual(c, 4.5, "text on ground: \(c)")
    }

    func testSecondaryTextIsReadable() {
        let shown = Theme.textRGB.over(Theme.groundRGB, alpha: Theme.secondaryAlpha)
        let c = shown.contrast(with: Theme.groundRGB)
        XCTAssertGreaterThanOrEqual(c, 4.5, "secondary text on ground: \(c)")
    }

    func testNavyControlsStandOut() {
        let c = Theme.navyRGB.contrast(with: Theme.groundRGB)
        XCTAssertGreaterThanOrEqual(c, 3, "navy controls on ground: \(c)")
    }

    func testSkyReadsAsText() {
        let c = Theme.skyRGB.contrast(with: Theme.groundRGB)
        XCTAssertGreaterThanOrEqual(c, 4.5, "sky links on ground: \(c)")
    }
}
