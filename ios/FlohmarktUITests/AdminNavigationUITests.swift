import XCTest

/// Runs the app with an offline demo admin (`-demoAdmin YES`, debug builds only)
/// and walks through the review flow.
final class AdminNavigationUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// List rows merge their texts into one element ("Title, date, address"),
    /// so match by prefix on any element type.
    private func element(_ app: XCUIApplication, startingWith text: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", text))
            .firstMatch
    }

    func testOpeningASubmissionShowsAndKeepsTheReviewScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["-demoAdmin", "YES", "-initialTab", "calendar"]
        app.launch()

        app.buttons["Info"].tap()
        let review = app.buttons["Einreichungen prüfen"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.tap()

        let entry = element(app, startingWith: "Hofflohmarkt Neubau")
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "demo submission missing in the list")
        entry.tap()

        let reviewScreen = app.navigationBars["Prüfen"]
        XCTAssertTrue(reviewScreen.waitForExistence(timeout: 5), "review screen did not open")
        // The reported bug: the screen opened and immediately popped back to the list.
        sleep(3)
        XCTAssertTrue(reviewScreen.exists, "review screen popped back to the list")
        XCTAssertTrue(app.buttons["Freigeben"].exists)
        XCTAssertTrue(element(app, startingWith: "max@example.org").exists, "organiser contact should be shown")

        // Back to the list, open the second entry as well.
        reviewScreen.buttons.element(boundBy: 0).tap()
        let second = element(app, startingWith: "Pfarrflohmarkt Mödling")
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        second.tap()
        XCTAssertTrue(reviewScreen.waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertTrue(reviewScreen.exists, "second review screen popped back")
    }
}
