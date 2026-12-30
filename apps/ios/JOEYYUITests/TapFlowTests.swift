import XCTest

@MainActor
final class TapFlowTests: XCTestCase {
    func testTapScreenIsSeparateFromDemoAndVisuallyUsable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-reset-demo", "-skip-welcome", "-reduce-motion"]
        app.launch()

        let collection = app.buttons["home.collection"]
        XCTAssertTrue(collection.waitForExistence(timeout: 10))
        let originalCollection = collection.label
        app.tabBars.buttons["Tap"].tap()
        XCTAssertTrue(app.staticTexts["tap.heading"].waitForExistence(timeout: 10))
        // Nobody is signed in during UI tests, so the Tap tab asks for the JOEYY account instead of scanning.
        XCTAssertTrue(app.buttons["tap.signIn"].isHittable)
        XCTAssertFalse(app.buttons["Scan JOEYY stand"].exists)
        // These are the account's real cards, so nothing on the screen calls them a test.
        XCTAssertFalse(app.descendants(matching: .any)["tap.testMode"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["tap.testWarning"].exists)

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Tap - signed out"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(collection.waitForExistence(timeout: 10))
        XCTAssertEqual(collection.label, originalCollection)
    }

    func testChoosingTapScansByItselfAndOpensTheCardWithTheNewStamp() {
        let app = launch(extra: ["-tap-prototype", "-tap-sample"])
        app.tabBars.buttons["Tap"].tap()
        // No other press: the scanner opens, the stand answers and the card shows the stamp.
        XCTAssertTrue(app.staticTexts["Sample Books"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["4 of 8 stamps"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
        capture("Tap - card after an automatic scan", app: app)
    }

    func testPolishedTapFormSupportsBothAppearances() throws {
        let app = launch()
        for mode in ["Light", "Dark"] {
            app.tabBars.buttons["You"].tap()
            app.buttons["settings.appearance"].tap()
            app.buttons[mode].tap()
            app.tabBars.buttons["Tap"].tap()
            XCTAssertTrue(app.staticTexts["tap.heading"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["tap.signIn"].isHittable)
            capture("Tap - \(mode)", app: app)
            try auditVisibleContent(in: app)
        }
    }

    func testTapAsksForSignInAtLargestTextSize() throws {
        let app = launch(extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ])
        app.tabBars.buttons["Tap"].tap()
        XCTAssertTrue(app.staticTexts["tap.heading"].waitForExistence(timeout: 5))
        reach(app.buttons["tap.signIn"], in: app)
        capture("Tap - largest text", app: app)
        try auditVisibleContent(in: app, types: [.textClipped])
    }

    func testPrototypeDoesNotAskForCustomerIdentity() throws {
        let app = launch(extra: ["-tap-prototype"])
        app.tabBars.buttons["Tap"].tap()
        let start = app.buttons["tap.startPrototype"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(start.isEnabled)
        XCTAssertTrue(start.isHittable)
        XCTAssertFalse(app.buttons["tap.signIn"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["tap.testMode"].exists)
        capture("Tap - anonymous NFC prototype", app: app)
        try auditVisibleContent(in: app)
    }

    func testPrototypeSupportsLargestTextWithoutAccountForm() throws {
        let app = launch(extra: [
            "-tap-prototype", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ])
        app.tabBars.buttons["Tap"].tap()
        let start = app.buttons["tap.startPrototype"]
        reach(start, in: app)
        XCTAssertFalse(app.buttons["tap.signIn"].exists)
        capture("Tap - anonymous prototype largest text", app: app)
        try auditVisibleContent(in: app, types: [.textClipped])
    }

    func testTapSwitchesBetweenTheAccountAndATestCardAndRemembersIt() throws {
        let app = launch()
        app.tabBars.buttons["Tap"].tap()
        XCTAssertTrue(app.buttons["tap.signIn"].waitForExistence(timeout: 5))
        reach(app.buttons["Try without signing in"], in: app)
        capture("Tap - offers a test card", app: app)
        app.buttons["Try without signing in"].tap()
        XCTAssertTrue(app.buttons["tap.startPrototype"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["tap.testMode"].exists)
        XCTAssertFalse(app.buttons["tap.signIn"].exists)

        app.terminate()
        app.launchArguments.removeAll { $0 == "-reset-demo" }
        app.launch()
        app.tabBars.buttons["Tap"].tap()
        XCTAssertTrue(app.buttons["tap.startPrototype"].waitForExistence(timeout: 10))
        reach(app.buttons["Use my account"], in: app)
        capture("Tap - offers the account", app: app)
        app.buttons["Use my account"].tap()
        XCTAssertTrue(app.buttons["tap.signIn"].waitForExistence(timeout: 5))
    }

    private func reach(_ element: XCUIElement, in app: XCUIApplication) {
        let bottom = app.tabBars.firstMatch.frame.minY
        for _ in 0..<10 where !element.isHittable || element.frame.maxY > bottom {
            if element.frame.minY < app.frame.minY + 62 { app.swipeDown() }
            else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable)
        XCTAssertLessThanOrEqual(element.frame.maxY, bottom)
    }

    private func launch(extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-reset-demo", "-skip-welcome", "-reduce-motion"] + extra
        app.launch()
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: 10))
        return app
    }

    private func capture(_ name: String, app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
