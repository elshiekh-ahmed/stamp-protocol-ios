import XCTest

/// JOEYY Dev's own tools: the DEV bar and test businesses, with a stand-in dev server.
@MainActor
final class DevToolsFlowTests: XCTestCase {
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<10 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    private func capture(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testABusinessPublishesACardThatACustomerFindsAndCollects() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-reset-demo", "-dev-tools"]
        app.launch()
        let chooser = app.buttons["setup.business"]
        XCTAssertTrue(chooser.waitForExistence(timeout: 10))
        scrollTo(chooser, in: app)
        chooser.tap()

        // A name is all a business needs, and it opens on the card designer.
        let new = app.buttons["business.new"]
        XCTAssertTrue(new.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["business.setup"].exists)
        capture("Dev - Business welcome", app: app)
        scrollTo(new, in: app)
        new.tap()
        let name = app.textFields["newBusiness.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["newBusiness.create"].isEnabled)
        name.tap()
        name.typeText("Luna Cafe")
        capture("Dev - New business", app: app)
        app.buttons["newBusiness.create"].tap()

        let reward = app.textFields["card.reward"]
        XCTAssertTrue(app.descendants(matching: .any)["card.preview"].waitForExistence(timeout: 10))
        capture("Dev - Card designer", app: app)
        scrollTo(reward, in: app)
        reward.tap()
        reward.typeText("Free latte\n")
        let publish = app.buttons["card.publish"]
        scrollTo(publish, in: app)
        XCTAssertEqual(publish.label, "Publish card")
        publish.tap()
        let feedback = app.descendants(matching: .any).matching(identifier: "card.feedback").firstMatch
        XCTAssertTrue(feedback.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["testBusiness.menu"].label.contains("Luna Cafe"))
        capture("Dev - Published", app: app)

        // The bar switches sides, and the customer finds the card by name.
        let bar = app.segmentedControls["side.switch"]
        bar.buttons["Customer"].tap()
        XCTAssertTrue(app.tabBars.buttons["Search"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["testBusiness.menu"].exists)
        capture("Dev - Customer home", app: app)
        app.tabBars.buttons["Search"].tap()
        let search = app.textFields["search.query"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("luna")
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search.' AND label CONTAINS 'Luna Cafe'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        XCTAssertTrue((result.value as? String)?.contains("Free latte") == true)
        search.typeText("\n")
        capture("Dev - Search result", app: app)
        result.tap()
        let join = app.buttons["detail.join"]
        XCTAssertTrue(join.waitForExistence(timeout: 10))
        scrollTo(join, in: app)
        join.tap()
        let stamp = app.buttons["detail.simulateVisit"]
        XCTAssertTrue(stamp.waitForExistence(timeout: 10))
        scrollTo(stamp, in: app)
        stamp.tap()
        XCTAssertEqual(app.descendants(matching: .any)["card.progress"].label, "1 of 10 stamps")
        capture("Dev - Stamped card", app: app)

        // The card belongs to the phone now: it's still there after a relaunch, without the server.
        app.terminate()
        app.launchArguments = ["-ui-testing", "-dev-tools"]
        app.launch()
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.segmentedControls["side.switch"].buttons["Customer"].isSelected, "The side is remembered")
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'card.' AND label CONTAINS 'Luna Cafe'")).firstMatch
        scrollTo(card, in: app)
        card.tap()
        XCTAssertTrue(app.descendants(matching: .any)["card.progress"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.descendants(matching: .any)["card.progress"].label, "1 of 10 stamps")

        app.segmentedControls["side.switch"].buttons["Business"].tap()
        XCTAssertTrue(app.buttons["testBusiness.menu"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["testBusiness.menu"].label.contains("Luna Cafe"))
    }
}
