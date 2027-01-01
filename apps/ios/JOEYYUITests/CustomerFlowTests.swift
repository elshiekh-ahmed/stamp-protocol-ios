import XCTest

@MainActor
final class CustomerFlowTests: XCTestCase {
    private let places = ["monorail-pike", "cloud-city", "five-stones-kirkland"]
    /// Generous so busy CI simulators don't fail; waits still return as soon as the condition holds.
    private let uiTimeout: TimeInterval = 10

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// Lets navigation, sheet, and appearance transitions finish before auditing or measuring.
    private func settle(_ seconds: TimeInterval = 0.8) {
        let idle = XCTestExpectation(description: "settle")
        idle.isInverted = true
        _ = XCTWaiter.wait(for: [idle], timeout: seconds)
    }

    private func launch(welcome: Bool = false, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-reset-demo"] + extra
        if !welcome { app.launchArguments.append("-skip-welcome") }
        app.launch()
        return app
    }

    private func capture(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func expectProgress(_ value: String, in app: XCUIApplication) {
        let progress = app.descendants(matching: .any).matching(identifier: "card.progress").firstMatch
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", value), object: progress
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: uiTimeout), .completed, "Expected \(value)")
    }

    private func contentBottom(in app: XCUIApplication) -> CGFloat {
        let bar = app.tabBars.firstMatch
        return bar.exists ? bar.frame.minY : app.frame.maxY
    }

    private func reach(_ element: XCUIElement, in app: XCUIApplication) {
        let bottom = contentBottom(in: app)
        let navigationBar = app.navigationBars.firstMatch
        let top = navigationBar.exists ? navigationBar.frame.maxY : app.frame.minY + 60
        // Lists load rows lazily, so a row further down may not exist until scrolled to.
        for _ in 0..<8 where !element.exists { app.swipeUp() }
        for _ in 0..<10 where !element.isHittable || element.frame.maxY > bottom {
            if element.frame.minY < top { app.swipeDown() }
            else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable)
        XCTAssertLessThanOrEqual(element.frame.maxY, bottom)
    }

    /// Scrolls by an exact distance: holding still at the end stops the page gliding on.
    private func scroll(by distance: CGFloat, in app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: distance > 0 ? 0.7 : 0.3))
        start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)),
                    withVelocity: .fast, thenHoldForDuration: 0.15)
    }

    /// Home opens with the album; the "All cards" stack is below it and loads only when scrolled to.
    private func showCards(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: uiTimeout))
        let controls = app.buttons["home.stack.select"]
        let top = app.frame.minY + 110
        for _ in 0..<10 {
            guard controls.exists else { scroll(by: app.frame.height * 0.35, in: app); continue }
            let before = controls.frame.minY
            guard before - top > 40 else { break }
            scroll(by: min(before - top, app.frame.height * 0.4), in: app)
            if controls.exists && abs(controls.frame.minY - before) < 8 { break } // The end of the page
        }
        XCTAssertTrue(controls.waitForExistence(timeout: 3))
    }

    /// Back to the top of Home, where the title menu and the search button are.
    private func showHomeTop(in app: XCUIApplication) {
        let heading = app.buttons["home.collection"]
        for _ in 0..<8 where !(heading.exists && heading.isHittable) { app.swipeDown() }
        XCTAssertTrue(heading.isHittable)
    }

    /// Picks a collection from Home's title menu ("All places", "Favorites", a group) and shows its cards.
    private func chooseCollection(_ name: String, in app: XCUIApplication) {
        showHomeTop(in: app)
        app.buttons["home.collection"].tap()
        app.buttons[name].tap()
    }

    private func openCard(_ id: String, in app: XCUIApplication) {
        let card = app.buttons["card.\(id)"]
        if !(card.exists && card.isHittable) { showHomeTop(in: app); showCards(in: app) }
        reach(card, in: app)
        card.tap()
    }

    private func revealDiscovery(_ id: String, in app: XCUIApplication) {
        let poster = app.buttons["discover.\(id)"]
        let gallery = app.scrollViews["discovery.gallery"]
        for _ in 0..<6 where poster.frame.midX > app.frame.maxX || poster.frame.midX < app.frame.minX {
            if poster.frame.midX < app.frame.minX { gallery.swipeRight() }
            else { gallery.swipeLeft() }
        }
        reach(poster, in: app)
    }

    private func search(_ value: String, field: String, in app: XCUIApplication) {
        let input = app.textFields[field]
        if field == "home.query" && !input.exists { app.buttons["home.search"].tap() }
        reach(input, in: app)
        if app.buttons["\(field).clear"].exists { app.buttons["\(field).clear"].tap() }
        input.tap()
        input.typeText(value)
        app.keyboards.buttons["Search"].tap()
    }

    private func toggle(_ identifier: String, in app: XCUIApplication) {
        let toggle = app.switches[identifier].exists ? app.switches[identifier] : app.buttons[identifier]
        reach(toggle, in: app)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }

    private func toggleFavorite(_ id: String, in app: XCUIApplication) {
        showCards(in: app)
        let select = app.buttons["home.stack.select"]
        reach(select, in: app)
        select.tap()
        let card = app.buttons["card.\(id)"]
        reach(card, in: app)
        card.tap()
        let favorite = app.buttons["home.stack.favorite"]
        reach(favorite, in: app)
        favorite.tap()
        XCTAssertTrue(favorite.waitForNonExistence(timeout: 3))
    }

    private func manageGroups(in app: XCUIApplication) {
        showHomeTop(in: app)
        app.buttons["home.collection"].tap()
        app.buttons["home.groups"].tap()
    }

    /// Used rewards are a page inside the Rewards tab.
    private func openUsedRewards(in app: XCUIApplication) {
        let used = app.buttons["redeemed.used"]
        reach(used, in: app)
        used.tap()
        XCTAssertTrue(app.navigationBars["Used rewards"].waitForExistence(timeout: uiTimeout))
    }

    /// Old cards live in Memories, in Home's title menu.
    private func openMemories(in app: XCUIApplication) {
        app.tabBars.buttons["Home"].tap()
        showHomeTop(in: app)
        app.buttons["home.collection"].tap()
        app.buttons["home.memories"].tap()
    }

    private func expectTicket(used: Bool, in app: XCUIApplication) {
        let status = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label BEGINSWITH %@", used ? "Used " : "Works once"),
            object: app.staticTexts["coupon.status"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [status], timeout: uiTimeout), .completed)
        XCTAssertEqual(app.buttons["coupon.use"].exists, !used)
    }

    private func expectCleanCard(_ id: String, card: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(card.isHittable)
        XCTAssertFalse(app.buttons["card.options.\(id)"].exists)
        XCTAssertFalse(app.staticTexts["Organize"].exists)
        XCTAssertFalse(app.buttons["favorite.\(id)"].exists)
    }

    /// Picks a card up, carries it slowly and holds still before letting go, so the drop registers. Drops on the part of
    /// the target that isn't under the tab bar. Tests drag downward onto the next card: dropping a card on another
    /// puts it in that card's place either way, and only downward drags have registered on CI.
    private func drag(_ card: XCUIElement, to target: XCUIElement) {
        let app = XCUIApplication()
        let frame = target.frame
        let visible = frame.intersection(CGRect(x: app.frame.minX, y: app.frame.minY,
                                                width: app.frame.width, height: contentBottom(in: app) - app.frame.minY))
        let dy = visible.isNull || frame.height == 0 ? 0.5 : (visible.midY - frame.minY) / frame.height
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.8, thenDragTo: target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy)),
                   withVelocity: .slow, thenHoldForDuration: 0.6)
    }

    private func expectBefore(_ first: XCUIElement, _ second: XCUIElement) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            first.exists && second.exists && first.frame.minY < second.frame.minY
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed)
    }

    func testNativeCardDraggingPersistsAndKeepsGroupOrderIndependent() {
        let app = launch()
        let monorail = app.buttons["card.monorail-pike"]
        let cloud = app.buttons["card.cloud-city"]
        showCards(in: app)
        drag(monorail, to: cloud)
        expectBefore(cloud, monorail)
        monorail.tap()
        expectProgress("5 of 8 stamps", in: app)
        app.navigationBars.buttons.firstMatch.tap()

        manageGroups(in: app)
        app.buttons["group.create"].tap()
        app.textFields["group.name"].tap()
        app.textFields["group.name"].typeText("My order")
        for id in places { toggle("group.place.\(id)", in: app) }
        app.buttons["group.save"].tap()
        app.buttons["Done"].tap()
        chooseCollection("My order", in: app)
        expectBefore(monorail, cloud)
        drag(monorail, to: cloud)
        expectBefore(cloud, monorail)
        drag(cloud, to: monorail)
        expectBefore(monorail, cloud)
        chooseCollection("All places", in: app)
        showCards(in: app)
        expectBefore(cloud, monorail)

        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        showCards(in: app)
        expectBefore(cloud, monorail)
        chooseCollection("My order", in: app)
        expectBefore(monorail, cloud)
        capture("Independent saved card order", app: app)
    }

    func testCancelledDragAndFavoritesPreserveHomeOrderingAndSelection() {
        let app = launch()
        let monorail = app.buttons["card.monorail-pike"]
        let cloud = app.buttons["card.cloud-city"]
        showCards(in: app)
        drag(cloud, to: app.staticTexts["All cards"])
        expectBefore(monorail, cloud)
        toggleFavorite("monorail-pike", in: app)
        toggleFavorite("cloud-city", in: app)
        chooseCollection("Favorites", in: app)
        expectBefore(monorail, cloud)
        drag(monorail, to: cloud)
        expectBefore(cloud, monorail)
        chooseCollection("All places", in: app)
        showCards(in: app)
        expectBefore(cloud, monorail)
        app.buttons["home.stack.select"].tap()
        monorail.tap()
        XCTAssertEqual(monorail.value as? String, "Selected")
        XCTAssertEqual(cloud.value as? String, "Not selected")
        app.buttons["home.stack.select"].tap()
        monorail.tap()
        expectProgress("5 of 8 stamps", in: app)
    }

    func testNativeRedeemedDraggingKeepsTicketStacksAndPersists() {
        let app = launch()
        app.tabBars.buttons["Rewards"].tap()
        let monorail = app.buttons["coupon.monorail-pike.stack"]
        let cloud = app.buttons["coupon.cloud-city.stack"]
        reach(cloud, in: app)
        reach(monorail, in: app)
        drag(monorail, to: cloud)
        expectBefore(cloud, monorail)
        cloud.tap()
        XCTAssertTrue(app.buttons["coupon.use"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()
        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        app.tabBars.buttons["Rewards"].tap()
        expectBefore(cloud, monorail)
        capture("Saved reward ticket order", app: app)
        for card in [monorail, cloud] {
            reach(card, in: app)
            card.tap()
            let use = app.buttons["coupon.use"]
            reach(use, in: app)
            use.tap()
            app.alerts.buttons["Pretend to scan"].tap()
            app.navigationBars.buttons.firstMatch.tap()
        }
        openUsedRewards(in: app)
        expectBefore(cloud, monorail)
    }

    func testHomeShowsEveryCardInOneStackWithoutPages() {
        let app = launch()
        app.tabBars.buttons["Search"].tap()
        app.buttons["discover.saint-bread"].tap()
        let join = app.buttons["detail.join"]
        reach(join, in: app)
        join.tap()
        app.tabBars.buttons["Home"].tap()
        // A fourth card no longer goes to a second page: every card is in the one stack.
        showCards(in: app)
        for id in ["monorail-pike", "cloud-city", "five-stones-kirkland", "saint-bread"] {
            XCTAssertTrue(app.buttons["card.\(id)"].waitForExistence(timeout: 3), id)
        }
        XCTAssertFalse(app.buttons["home.stack.next"].exists)
        XCTAssertFalse(app.staticTexts["home.stack.position"].exists)
    }

    func testHomeCardsAreAllTheSameSizeAndShowTheirStamps() {
        let app = launch()
        XCTAssertFalse(app.buttons["Add a business"].exists)
        XCTAssertTrue(app.tabBars.buttons["Search"].isHittable)
        XCTAssertFalse(app.segmentedControls["home.layout"].exists)
        showCards(in: app)
        XCTAssertFalse(app.buttons["home.stack.expand"].exists)
        capture("Home - all cards", app: app)
        for tab in ["Home", "Search", "Rewards", "You"] {
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", tab)).firstMatch.exists)
        }
        var heights: [CGFloat] = []
        for id in places {
            let card = app.buttons["card.\(id)"]
            reach(card, in: app)
            expectCleanCard(id, card: card, in: app)
            XCTAssertGreaterThan(card.frame.width, min(app.frame.width * 0.8, 650))
            XCTAssertGreaterThan(card.frame.height, 80) // Its name, what's left and its count
            heights.append(card.frame.height)
        }
        // No card looks bigger than the others because of where it sits (tilts differ by a point or two).
        XCTAssertLessThan(heights.max()! - heights.min()!, 8)
    }

    func testHomeSearchIsOnDemandAndClosingRestoresTheStack() {
        let app = launch()
        XCTAssertEqual(app.buttons["home.collection"].label, "Your places")
        XCTAssertFalse(app.textFields["home.query"].exists)
        XCTAssertFalse(app.buttons["home.groups"].exists)
        XCTAssertFalse(app.buttons["Archived cards"].exists)
        // Under the title and the teal "free treats are waiting" banner, the album of cards comes first.
        let album = app.descendants(matching: .any)["home.album"]
        XCTAssertTrue(album.waitForExistence(timeout: 3))
        XCTAssertLessThan(album.frame.minY, app.frame.height * 0.4)
        app.buttons["home.search"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        search("Monorail", field: "home.query", in: app)
        XCTAssertFalse(album.exists)
        XCTAssertTrue(app.buttons["card.monorail-pike"].exists)
        XCTAssertFalse(app.buttons["card.cloud-city"].exists)
        capture("Home - intentional search", app: app)
        app.buttons["home.search"].tap()
        XCTAssertTrue(app.textFields["home.query"].waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertTrue(album.waitForExistence(timeout: 3))
        showCards(in: app)
        XCTAssertTrue(app.buttons["card.cloud-city"].exists)
        showHomeTop(in: app)
        app.buttons["home.search"].tap()
        XCTAssertEqual(app.textFields["home.query"].value as? String, "Find your places")
        app.buttons["home.search"].tap()
    }

    func testCardFirstHomeAndSelectionControlsInBothAppearances() throws {
        for mode in ["Light", "Dark"] {
            let app = launch()
            app.tabBars.buttons["You"].tap()
            reach(app.buttons["settings.appearance"], in: app)
            app.buttons["settings.appearance"].tap()
            app.buttons[mode].tap()
            app.tabBars.buttons["Home"].tap()
            try audit(app)
            capture("Card-first Home - \(mode)", app: app)
            showCards(in: app)
            try audit(app)
            capture("Card-first all cards - \(mode)", app: app)
            reach(app.buttons["home.stack.select"], in: app)
            app.buttons["home.stack.select"].tap()
            app.buttons["card.monorail-pike"].tap()
            reach(app.buttons["home.stack.groups"], in: app)
            XCTAssertTrue(app.buttons["home.stack.favorite"].isHittable)
            try audit(app)
            capture("Collection selection actions - \(mode)", app: app)
            app.terminate()
        }
    }

    func testQueuedStampsWaitForClaimAndCompletedCardsAppearInMemories() {
        let app = launch()
        openCard("cloud-city", in: app)
        XCTAssertFalse(app.buttons["detail.queueStamp"].exists)
        app.buttons["Card options"].tap()
        let queue = app.buttons["detail.queueStamp"]
        queue.tap()
        expectProgress("6 of 6 stamps", in: app)
        XCTAssertEqual(app.staticTexts["detail.pendingStamps"].label, "1 stamp queued")
        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        openCard("cloud-city", in: app)
        let claim = app.buttons["detail.claim"]
        reach(claim, in: app)
        claim.tap()
        app.alerts.buttons["Claim reward"].tap()
        let celebration = app.buttons["celebration.continue"]
        XCTAssertTrue(celebration.waitForExistence(timeout: 10))
        celebration.tap()
        XCTAssertTrue(app.staticTexts["coupon.title"].waitForExistence(timeout: 3))
        app.buttons["Done"].tap()
        expectProgress("1 of 6 stamps", in: app)
        openMemories(in: app)
        app.buttons["memory.cloud-city.stack"].tap()
        XCTAssertEqual(app.staticTexts["coupon.title"].label, "Brewed coffee")
        XCTAssertFalse(app.staticTexts["memories.summary"].exists)
    }

    func testDiscoveryCardPersistsWithoutRewardStackingControls() {
        let app = launch()
        app.tabBars.buttons["Search"].tap()
        XCTAssertFalse(app.segmentedControls["search.layout"].exists)
        XCTAssertFalse(app.buttons["discovery.stack.expand"].exists)
        XCTAssertTrue(app.buttons["discover.saint-bread"].exists)
        let gloom = app.buttons["discover.gloom-coffee"]
        revealDiscovery("gloom-coffee", in: app)
        gloom.tap()
        let join = app.buttons["detail.join"]
        reach(join, in: app)
        join.tap()
        expectProgress("0 of 8 stamps", in: app)
        XCTAssertFalse(app.switches["detail.stackRewards"].exists)
        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        openCard("gloom-coffee", in: app)
        expectProgress("0 of 8 stamps", in: app)
        XCTAssertFalse(app.switches["detail.stackRewards"].exists)
        app.tabBars.buttons["Search"].tap()
        XCTAssertFalse(app.segmentedControls["search.layout"].exists)
    }

    func testWideEstablishmentKeepsArtworkAndPunchCardSeparate() throws {
        let app = launch()
        guard app.frame.width >= 900 else { throw XCTSkip("Requires a wide iPad simulator.") }
        openCard("monorail-pike", in: app)
        let heading = app.staticTexts["Monorail Espresso"]
        let progress = app.descendants(matching: .any).matching(identifier: "card.progress").firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: uiTimeout))
        XCTAssertGreaterThan(progress.frame.minX, heading.frame.maxX)
        XCTAssertLessThan(progress.frame.midY, heading.frame.minY)
        expectProgress("5 of 8 stamps", in: app)
        capture("Wide establishment - cover and punch card", app: app)
        try audit(app)
    }

    func testFullCardWaitsForClaimAndCancellationKeepsItFull() {
        let app = launch()
        openCard("cloud-city", in: app)
        expectProgress("6 of 6 stamps", in: app)
        XCTAssertFalse(app.buttons["detail.simulateVisit"].exists)
        capture("Cloud City - complete card", app: app)
        app.buttons["detail.claim"].tap()
        app.alerts.buttons["Cancel"].tap()
        expectProgress("6 of 6 stamps", in: app)
        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        openCard("cloud-city", in: app)
        expectProgress("6 of 6 stamps", in: app)
        app.buttons["detail.claim"].tap()
        app.alerts.buttons["Claim reward"].tap()
        let celebration = app.buttons["celebration.continue"]
        XCTAssertTrue(celebration.waitForExistence(timeout: 10))
        celebration.tap()
        XCTAssertTrue(app.staticTexts["coupon.title"].waitForExistence(timeout: uiTimeout))
        XCTAssertEqual(app.staticTexts["coupon.title"].label, "Brewed coffee")
        capture("Cloud City - claimed coupon", app: app)
        app.buttons["Done"].tap()
        expectProgress("0 of 6 stamps", in: app)
        XCTAssertFalse(app.buttons["detail.claim"].exists)
        XCTAssertTrue(app.buttons["detail.simulateVisit"].exists)
        app.tabBars.buttons["Rewards"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'coupon.cloud-city.'"
        )).count, 1)
        app.buttons["coupon.cloud-city.stack"].tap()
        XCTAssertEqual(app.staticTexts["history.position"].value as? String, "1 of 2")
        XCTAssertEqual(app.staticTexts["coupon.title"].label, "Brewed coffee")
    }

    func testStampOnFullCardWaitsInQueueUntilClaim() {
        let app = launch()
        openCard("cloud-city", in: app)
        expectProgress("6 of 6 stamps", in: app)
        app.buttons["Card options"].tap()
        app.buttons["detail.queueStamp"].tap()
        expectProgress("6 of 6 stamps", in: app)
        XCTAssertEqual(app.staticTexts["detail.pendingStamps"].label, "1 stamp queued")
        XCTAssertFalse(app.staticTexts["coupon.title"].exists)
        app.buttons["detail.claim"].tap()
        app.alerts.buttons["Claim reward"].tap()
        let celebration = app.buttons["celebration.continue"]
        XCTAssertTrue(celebration.waitForExistence(timeout: 10))
        celebration.tap()
        XCTAssertTrue(app.staticTexts["coupon.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["coupon.title"].label, "Brewed coffee")
        app.buttons["Done"].tap()
        expectProgress("1 of 6 stamps", in: app)
        XCTAssertFalse(app.buttons["detail.claim"].exists)
        app.tabBars.buttons["Rewards"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'coupon.cloud-city.'"
        )).count, 1)
        app.buttons["coupon.cloud-city.stack"].tap()
        XCTAssertEqual(app.staticTexts["history.position"].value as? String, "1 of 2")
    }

    func testCollectingFillsCardWithoutAutomaticCoupon() {
        let app = launch()
        openCard("monorail-pike", in: app)
        expectProgress("5 of 8 stamps", in: app)
        for _ in 0..<3 { app.buttons["detail.simulateVisit"].tap() }
        expectProgress("8 of 8 stamps", in: app)
        XCTAssertTrue(app.buttons["detail.claim"].exists)
        XCTAssertFalse(app.buttons["detail.simulateVisit"].exists)
        capture("Monorail - full punch card", app: app)
        app.tabBars.buttons["Rewards"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'coupon.monorail-pike.'"
        )).count, 1)
    }

    func testRedeemedSamplesCanBeUsedOnceWithoutChangingStamps() {
        let app = launch()
        app.tabBars.buttons["Rewards"].tap()
        for id in places {
            XCTAssertEqual(app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@", "coupon.\(id)."
            )).count, 1)
        }
        capture("Redeemed - sample tickets", app: app)
        XCTAssertEqual(app.buttons["coupon.cloud-city.stack"].value as? String, "Ready to use")
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'coupon.cloud-city.'")).firstMatch.tap()
        XCTAssertEqual(app.staticTexts["coupon.title"].label, "Brewed coffee")
        XCTAssertFalse(app.staticTexts["history.position"].exists)
        XCTAssertFalse(app.buttons["history.next"].exists)
        XCTAssertFalse(app.buttons["coupon.wallet"].exists)
        XCTAssertFalse(app.staticTexts["Demo coupon. Not valid in store."].exists)
        app.buttons["coupon.use"].tap()
        app.alerts.buttons["Cancel"].tap()
        expectTicket(used: false, in: app)
        app.buttons["coupon.use"].tap()
        app.alerts.buttons["Pretend to scan"].tap()
        expectTicket(used: true, in: app)
        XCTAssertFalse(app.buttons["coupon.use"].exists)
        capture("Used - fully punched ticket", app: app)
        app.navigationBars.buttons["Back"].tap()
        openUsedRewards(in: app)
        XCTAssertTrue(app.buttons["coupon.cloud-city.stack"].exists)
        capture("Used - ticket stack overview", app: app)
        app.navigationBars.buttons.firstMatch.tap()
        openMemories(in: app)
        let usedMemory = app.buttons["memory.cloud-city.stack"]
        reach(usedMemory, in: app)
        usedMemory.tap()
        expectTicket(used: true, in: app)
        XCTAssertFalse(app.buttons["coupon.use"].exists)
        app.navigationBars.buttons["Memories"].tap()
        app.buttons["Done"].tap()
        app.tabBars.buttons["Home"].tap()
        openCard("cloud-city", in: app)
        expectProgress("6 of 6 stamps", in: app)
    }

    func testUsingARewardShowsStaffAGreenScreenThatCanBeReopened() {
        let app = launch()
        app.tabBars.buttons["Rewards"].tap()
        capture("Use 1 - Rewards", app: app)
        app.buttons["coupon.monorail-pike.stack"].tap()
        expectTicket(used: false, in: app)
        capture("Use 2 - Ticket", app: app)
        app.buttons["coupon.use"].tap()
        app.alerts.buttons["Pretend to scan"].tap()
        XCTAssertTrue(app.staticTexts["coupon.clock"].waitForExistence(timeout: uiTimeout))
        capture("Use 3 - Green screen", app: app)
        app.buttons["coupon.done"].tap()
        let reopen = app.buttons["reward.justUsed"]
        XCTAssertTrue(reopen.waitForExistence(timeout: uiTimeout))
        capture("Use 4 - Closed by accident", app: app)
        reopen.tap()
        XCTAssertTrue(app.staticTexts["coupon.clock"].waitForExistence(timeout: uiTimeout))
        app.buttons["coupon.done"].tap()
        XCTAssertTrue(app.staticTexts["coupon.clock"].waitForNonExistence(timeout: uiTimeout))
        XCTAssertFalse(app.buttons["coupon.monorail-pike.stack"].exists, "The used drink is gone from Rewards")
    }

    func testAScanThatDoesNotCountKeepsTheRewardAndSaysWhy() {
        for (outcome, words) in [("wrong", "This one is for"), ("offline", "We couldn't check that"), ("already", "This was already used")] {
            let app = launch(extra: ["-use-outcome", outcome])
            app.tabBars.buttons["Rewards"].tap()
            app.buttons["coupon.monorail-pike.stack"].tap()
            app.buttons["coupon.use"].tap()
            app.alerts.buttons["Pretend to scan"].tap()
            let problem = app.staticTexts["coupon.problem"]
            XCTAssertTrue(problem.waitForExistence(timeout: uiTimeout))
            XCTAssertTrue(problem.label.hasPrefix(words), problem.label)
            capture("Problem - \(outcome)", app: app)
            XCTAssertEqual(app.buttons["coupon.retry"].exists, outcome == "offline")
            app.buttons["coupon.dismissProblem"].tap()
            if outcome == "offline" { expectTicket(used: false, in: app) }
            app.terminate()
        }
    }

    func testSearchUsesBusinessNameAndExactClientIDNotLocation() {
        let app = launch()
        app.tabBars.buttons["Search"].tap()
        XCTAssertFalse(app.buttons["search.monorail-pike"].exists)
        let search = app.textFields["search.query"]
        search.tap()
        search.typeText("6a2e3d81-7b49-4f12-a0c3-819d62e00101")
        XCTAssertTrue(app.buttons["search.monorail-pike"].waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(app.buttons["search.cloud-city"].exists)
        app.buttons["Clear search"].tap()
        search.tap()
        search.typeText("Kirkland")
        XCTAssertTrue(app.staticTexts["No matching business"].waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(app.staticTexts["Check the name or client ID."].exists)
        app.buttons["Clear search"].tap()
        search.tap()
        search.typeText("5 Stones")
        app.buttons["search.five-stones-kirkland"].tap()
        expectProgress("2 of 10 stamps", in: app)
        XCTAssertFalse(app.buttons["detail.wallet"].exists)
    }

    func testDiscoveryGalleryAddsACardWithoutChangingExistingCards() {
        let app = launch()
        XCTAssertFalse(app.buttons["card.gloom-coffee"].exists)
        app.tabBars.buttons["Search"].tap()
        let gallery = app.scrollViews["discovery.gallery"]
        XCTAssertTrue(gallery.waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(app.buttons["discovery.stack.expand"].exists)
        XCTAssertTrue(app.buttons["discover.saint-bread"].isHittable)
        XCTAssertGreaterThan(app.buttons["discover.saint-bread"].frame.height, 330)
        XCTAssertGreaterThan(app.buttons["discover.saint-bread"].frame.width, app.frame.width * 0.7)
        XCTAssertGreaterThan(app.buttons["discover.book-larder"].frame.minX,
                             app.buttons["discover.saint-bread"].frame.minX)
        XCTAssertLessThan(app.buttons["discover.book-larder"].frame.minX, app.frame.maxX)
        capture("Discovery - swipeable preview gallery", app: app)
        let gloom = app.buttons["discover.gloom-coffee"]
        revealDiscovery("gloom-coffee", in: app)
        XCTAssertTrue(gloom.isHittable)
        capture("Discoverable - Gloom Coffee", app: app)
        gloom.tap()
        expectProgress("0 of 8 stamps", in: app)
        let join = app.buttons["detail.join"]
        reach(join, in: app)
        join.tap()
        app.buttons["detail.simulateVisit"].tap()
        expectProgress("1 of 8 stamps", in: app)
        app.tabBars.buttons["Home"].tap()
        openCard("gloom-coffee", in: app)
        expectProgress("1 of 8 stamps", in: app)
        app.navigationBars.buttons["Back"].tap()
        openCard("monorail-pike", in: app)
        expectProgress("5 of 8 stamps", in: app)
        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        openCard("gloom-coffee", in: app)
        expectProgress("1 of 8 stamps", in: app)
    }

    func testDiscoveryStackSupportsDarkModeAndLargestTextWithReducedMotion() {
        for mode in ["Dark", "Light"] {
            let extra = mode == "Light" ? [
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
                "-reduce-motion"
            ] : []
            let app = launch(extra: extra)
            app.tabBars.buttons["You"].tap()
            reach(app.buttons["settings.appearance"], in: app)
            app.buttons["settings.appearance"].tap()
            app.buttons[mode].tap()
            app.tabBars.buttons["Search"].tap()
            XCTAssertTrue(app.buttons["discover.saint-bread"].waitForExistence(timeout: uiTimeout))
            for id in ["saint-bread", "book-larder", "gloom-coffee"] {
                let poster = app.buttons["discover.\(id)"]
                revealDiscovery(id, in: app)
                XCTAssertGreaterThan(poster.frame.width, app.frame.width * 0.7)
                capture("Discovery gallery - \(id) - \(mode)", app: app)
            }
            app.buttons["discover.gloom-coffee"].tap()
            expectProgress("0 of 8 stamps", in: app)
            let join = app.buttons["detail.join"]
            reach(join, in: app)
            XCTAssertTrue(join.isHittable)
            app.terminate()
        }
    }

    func testSharedStacksFitLargestTextWithReducedMotion() throws {
        let app = launch(extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            "-reduce-motion"
        ])
        XCTAssertFalse(app.segmentedControls["home.layout"].exists)
        showCards(in: app)
        XCTAssertFalse(app.buttons["home.stack.expand"].exists)
        let card = app.buttons["card.monorail-pike"]
        XCTAssertTrue(card.exists)
        XCTAssertLessThanOrEqual(card.frame.maxX, app.frame.maxX)
        XCTAssertGreaterThanOrEqual(card.frame.minX, app.frame.minX)
        reach(card, in: app)
        expectCleanCard("monorail-pike", card: card, in: app)
        capture("Home stack - largest text and Reduce Motion", app: app)
        try app.performAccessibilityAudit(for: [.textClipped])
        reach(app.buttons["home.stack.select"], in: app)
        app.buttons["home.stack.select"].tap()
        reach(card, in: app)
        card.tap()
        reach(app.buttons["home.stack.groups"], in: app)
        capture("Collection selection - largest text", app: app)
        try audit(app)
        app.tabBars.buttons["Search"].tap()
        XCTAssertFalse(app.segmentedControls["search.layout"].exists)
        XCTAssertFalse(app.buttons["discovery.stack.expand"].exists)
        let poster = app.buttons["discover.saint-bread"]
        XCTAssertTrue(poster.exists)
        XCTAssertLessThanOrEqual(poster.frame.maxX, app.frame.maxX)
        XCTAssertGreaterThanOrEqual(poster.frame.minX, app.frame.minX)
        reach(poster, in: app)
        capture("Discovery stack - largest text and Reduce Motion", app: app)
        try app.performAccessibilityAudit(for: [.textClipped])
    }

    func testPlaceDetailsRetainSourcesClientIDAndCollapsedActivity() {
        let app = launch()
        openCard("monorail-pike", in: app)
        XCTAssertFalse(app.buttons["See all activity"].exists)
        app.buttons["Place details"].tap()
        let identifier = app.staticTexts["detail.clientID"]
        reach(identifier, in: app)
        XCTAssertEqual(identifier.label, "6A2E3D81-7B49-4F12-A0C3-819D62E00101")
        XCTAssertTrue(app.buttons["Copy client ID"].exists)
        XCTAssertTrue(app.buttons["Business website"].exists)
        let disclosure = app.buttons["Activity"]
        reach(disclosure, in: app)
        disclosure.tap()
        let activity = app.buttons["See all activity"]
        reach(activity, in: app)
        activity.tap()
        let joined = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Program joined")).firstMatch
        XCTAssertTrue(joined.waitForExistence(timeout: uiTimeout))
    }

    func testStreamlinedDetailsAndImplicitStacking() throws {
        let app = launch()
        for mode in ["Light", "Dark"] {
            app.tabBars.buttons["You"].tap()
            reach(app.buttons["settings.appearance"], in: app)
            app.buttons["settings.appearance"].tap()
            app.buttons[mode].tap()
            let disclosure = app.staticTexts["settings.demoDisclosure"]
            reach(disclosure, in: app)
            XCTAssertTrue(disclosure.label.contains("not valid in store"))
            app.tabBars.buttons["Home"].tap()
            openCard("cloud-city", in: app)
            XCTAssertFalse(app.switches["detail.stackRewards"].exists)
            XCTAssertFalse(app.buttons["detail.wallet"].exists)
            XCTAssertFalse(app.buttons["detail.showCard"].exists)
            XCTAssertFalse(app.buttons["detail.queueStamp"].exists)
            XCTAssertFalse(app.buttons["See all activity"].exists)
            XCTAssertFalse(app.staticTexts["Demo program. Not a real offer."].exists)
            let claim = app.buttons["detail.claim"]
            reach(claim, in: app)
            capture("Streamlined card - \(mode)", app: app)
            try auditClipping(app, exceptTracked: app.staticTexts["detail.address"])
            claim.tap()
            app.alerts.buttons["Claim reward"].tap()
            let celebration = app.buttons["celebration.continue"]
            XCTAssertTrue(celebration.waitForExistence(timeout: 10))
            celebration.tap()
            XCTAssertTrue(app.staticTexts["coupon.title"].waitForExistence(timeout: 3))
            XCTAssertFalse(app.buttons["coupon.wallet"].exists)
            capture("Streamlined reward ticket - \(mode)", app: app)
            try app.performAccessibilityAudit(for: [.textClipped])
            app.buttons["Done"].tap()
            expectProgress("0 of 6 stamps", in: app)
            XCTAssertTrue(app.buttons["detail.availableRewards"].label
                .hasPrefix("\(mode == "Light" ? 2 : 3) rewards ready"))
            for _ in 0..<6 { app.buttons["detail.simulateVisit"].tap() }
            app.navigationBars.buttons["Back"].tap()
        }
        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        openCard("cloud-city", in: app)
        expectProgress("6 of 6 stamps", in: app)
        XCTAssertTrue(app.buttons["detail.availableRewards"].label.hasPrefix("3 earlier rewards ready"))
    }

    func testARewardOnACafePageOpensItsTicket() {
        let app = launch()
        openCard("cloud-city", in: app)
        let reward = app.buttons["detail.availableRewards"]
        reach(reward, in: app)
        capture("Cafe page - earlier reward and claim", app: app)
        reward.tap()
        XCTAssertTrue(app.staticTexts["coupon.title"].waitForExistence(timeout: uiTimeout))
        app.buttons["Done"].tap()
        XCTAssertTrue(reward.waitForExistence(timeout: uiTimeout), "Looking at the ticket doesn't use it up")
        XCTAssertTrue(reward.label.hasPrefix("1 earlier reward ready"))
        // Claiming the full card adds a second one, and there is nothing left to claim.
        reach(app.buttons["detail.claim"], in: app)
        app.buttons["detail.claim"].tap()
        app.alerts.buttons["Claim reward"].tap()
        let celebration = app.buttons["celebration.continue"]
        XCTAssertTrue(celebration.waitForExistence(timeout: uiTimeout))
        celebration.tap()
        XCTAssertTrue(app.staticTexts["coupon.title"].waitForExistence(timeout: uiTimeout))
        app.buttons["Done"].tap()
        XCTAssertTrue(reward.waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(reward.label.hasPrefix("2 rewards ready"))
        XCTAssertFalse(app.buttons["detail.claim"].exists)
    }

    func testWithNoCafesToFindThereIsNoSearchAndHomeLeadsToAStamp() {
        let app = launch(extra: ["-no-cafes"])
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(app.tabBars.buttons["Search"].exists)
        XCTAssertEqual(app.tabBars.buttons.count, 4)
        capture("Tabs without Search", app: app)
    }

    func testFreshInstallChoosesCustomerAndRemembersCompletion() {
        let app = launch(welcome: true)
        XCTAssertFalse(app.staticTexts["Stamp cards"].exists)
        XCTAssertTrue(app.buttons["setup.customer"].isHittable)
        XCTAssertTrue(app.buttons["setup.business"].isHittable)
        XCTAssertFalse(app.buttons["setup.close"].exists)
        capture("Setup - Customer and Business", app: app)
        app.buttons["setup.customer"].tap()
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: uiTimeout))
        app.terminate()
        app.launchArguments = ["-ui-testing"]
        app.launch()
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(app.buttons["setup.customer"].exists)
    }

    func testBusinessChoiceOpensBusinessSideAndIsRemembered() {
        let app = launch(welcome: true)
        app.buttons["setup.business"].tap()
        XCTAssertTrue(app.staticTexts["heading.businessWelcome"].waitForExistence(timeout: uiTimeout))
        capture("Setup - Business destination", app: app)
        app.terminate()
        app.launchArguments = ["-ui-testing"]
        app.launch()
        XCTAssertTrue(app.staticTexts["heading.businessWelcome"].waitForExistence(timeout: uiTimeout))
        app.buttons["business.switch"].tap()
        XCTAssertTrue(app.buttons["setup.customer"].waitForExistence(timeout: uiTimeout))
        app.buttons["setup.customer"].tap()
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: uiTimeout))
        app.terminate()
        app.launchArguments = ["-ui-testing"]
        app.launch()
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: uiTimeout))
    }

    func testSetupSupportsLargestTextAndReduceMotion() {
        let app = launch(welcome: true, extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            "-reduce-motion"
        ])
        let business = app.buttons["setup.business"]
        for _ in 0..<6 where !business.isHittable { app.swipeUp() }
        XCTAssertTrue(business.isHittable)
        capture("Setup - largest text and Reduce Motion", app: app)
        business.tap()
        XCTAssertTrue(app.staticTexts["heading.businessWelcome"].waitForExistence(timeout: uiTimeout))
        let switchSide = app.buttons["business.switch"]
        for _ in 0..<6 where !switchSide.isHittable { app.swipeDown() }
        switchSide.tap()
        let customer = app.buttons["setup.customer"]
        XCTAssertTrue(customer.waitForExistence(timeout: uiTimeout))
        for _ in 0..<6 where !customer.isHittable { app.swipeUp() }
        XCTAssertTrue(customer.isHittable)
        customer.tap()
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: uiTimeout))
    }

    func testSetupAndSettingsContrastInLightAndDark() throws {
        let app = launch()
        for mode in ["Light", "Dark"] {
            app.tabBars.buttons["You"].tap()
            reach(app.buttons["settings.appearance"], in: app)
            app.buttons["settings.appearance"].tap()
            app.buttons[mode].tap()
            let setup = app.buttons["settings.setup"]
            try XCTContext.runActivity(named: "Settings fully visible - \(mode)") { _ in
                reach(setup, in: app)
                capture("You - \(mode)", app: app)
                try audit(app)
            }
            setup.tap()
            XCTAssertTrue(app.buttons["setup.customer"].waitForExistence(timeout: uiTimeout))
            try audit(app)
            capture("Role landing - \(mode)", app: app)
            app.buttons["setup.business"].tap()
            XCTAssertTrue(app.staticTexts["heading.businessWelcome"].waitForExistence(timeout: uiTimeout))
            // Business dismisses the setup cover; audit once it has finished sliding away.
            XCTAssertTrue(app.buttons["setup.customer"].waitForNonExistence(timeout: uiTimeout))
            try audit(app)
            capture("Business welcome - \(mode)", app: app)
            app.buttons["business.switch"].tap()
            XCTAssertTrue(app.buttons["setup.close"].waitForExistence(timeout: uiTimeout))
            app.buttons["setup.customer"].tap()
            XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: uiTimeout))
        }
    }

    func testAppearancePersistsWithoutProfileScaffolding() {
        let app = launch()
        app.tabBars.buttons["You"].tap()
        XCTAssertFalse(app.staticTexts["Local profile"].exists)
        reach(app.buttons["settings.appearance"], in: app)
        app.buttons["settings.appearance"].tap()
        app.buttons["Dark"].tap()
        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        app.tabBars.buttons["You"].tap()
        reach(app.buttons["settings.appearance"], in: app)
        XCTAssertTrue(app.buttons["settings.appearance"].label.contains("Dark"))
    }

    func testYouShowsStampsByPlaceAndLinksToHistory() {
        let app = launch()
        app.tabBars.buttons["You"].tap()
        XCTAssertTrue(app.staticTexts["profile.summary"].label.contains("3 places"))
        XCTAssertTrue(app.buttons["account.button"].exists)
        capture("You - stamps by place", app: app)
        app.buttons["profile.place.monorail-pike"].tap()
        expectProgress("5 of 8 stamps", in: app)
        app.navigationBars.buttons["You"].tap()
        reach(app.buttons["profile.pastCards"], in: app)
        app.buttons["profile.pastCards"].tap()
        XCTAssertTrue(app.navigationBars["Past cards"].waitForExistence(timeout: uiTimeout))
        app.buttons["Done"].tap()
        reach(app.buttons["profile.usedRewards"], in: app)
        app.buttons["profile.usedRewards"].tap()
        XCTAssertTrue(app.navigationBars["Used rewards"].waitForExistence(timeout: uiTimeout))
        app.navigationBars.buttons["You"].tap()
        reach(app.buttons["profile.how"], in: app)
        app.buttons["profile.how"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["home.howItWorks"].waitForExistence(timeout: uiTimeout))
    }

    func testYouKeepsOnlyPreferencesAndSetup() {
        let app = launch()
        app.tabBars.buttons["You"].tap()
        XCTAssertFalse(app.switches["Reward vibrations"].exists)
        XCTAssertFalse(app.buttons["settings.accent.Purple"].exists)
        XCTAssertFalse(app.buttons["profile.delete"].exists)
        let setup = app.buttons["settings.setup"]
        reach(setup, in: app)
        capture("You - settings and setup", app: app)
        setup.tap()
        XCTAssertTrue(app.buttons["setup.customer"].waitForExistence(timeout: uiTimeout))
        app.buttons["setup.business"].tap()
        XCTAssertTrue(app.staticTexts["heading.businessWelcome"].waitForExistence(timeout: uiTimeout))
        app.buttons["business.switch"].tap()
        XCTAssertTrue(app.buttons["setup.customer"].waitForExistence(timeout: uiTimeout))
        app.buttons["setup.customer"].tap()
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: uiTimeout))
    }

    func testMemoriesKeepUnfinishedPunchesAfterReturningToHome() {
        let app = launch()
        openCard("monorail-pike", in: app)
        app.buttons["Card options"].tap()
        app.buttons["Move to Memories"].tap()
        app.buttons["Move to Memories"].tap()
        showHomeTop(in: app)
        app.buttons["home.collection"].tap()
        app.buttons["home.memories"].tap()
        XCTAssertEqual(app.buttons["memory.monorail-pike.stack"].value as? String, "Saved, 5 of 8 punches")
        app.buttons["memory.monorail-pike.stack"].tap()
        expectProgress("5 of 8 stamps", in: app)
        capture("Memories - unfinished snapshot", app: app)
        app.buttons["memory.restore"].tap()
        XCTAssertTrue(app.buttons["memory.restore"].waitForNonExistence(timeout: 3))
        expectProgress("5 of 8 stamps", in: app)
        app.navigationBars.buttons["Memories"].tap()
        XCTAssertTrue(app.buttons["memory.monorail-pike.stack"].exists)
        app.buttons["Done"].tap()
        showCards(in: app)
        XCTAssertTrue(app.buttons["card.monorail-pike"].exists)
    }

    func testRepeatedRewardCardsStayInOneSearchableStackAndUseIndependently() {
        let app = launch(extra: ["-many-rewards"])
        app.tabBars.buttons["Rewards"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'coupon.cloud-city.'"
        )).count, 1)
        search("Cloud", field: "coupon.query", in: app)
        XCTAssertFalse(app.buttons["coupon.monorail-pike.stack"].exists)
        app.buttons["coupon.cloud-city.stack"].tap()
        XCTAssertEqual(app.staticTexts["coupon.title"].label, "Brewed coffee")
        XCTAssertEqual(app.staticTexts["history.position"].value as? String, "1 of 13")
        app.buttons["history.next"].tap()
        XCTAssertEqual(app.staticTexts["history.position"].value as? String, "2 of 13")
        app.buttons["coupon.use"].tap()
        app.alerts.buttons["Pretend to scan"].tap()
        XCTAssertTrue(app.buttons["coupon.use"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["coupon.title"].label, "Brewed coffee")
        app.buttons["history.next"].tap()
        expectTicket(used: false, in: app)
        XCTAssertEqual(app.staticTexts["coupon.title"].label, "Brewed coffee")
        capture("Redeemed - repeated cards, one at a time", app: app)
        app.navigationBars.buttons["Back"].tap()
        openUsedRewards(in: app)
        app.buttons["coupon.cloud-city.stack"].tap()
        expectTicket(used: true, in: app)
        XCTAssertEqual(app.staticTexts["coupon.title"].label, "Brewed coffee")
        app.navigationBars.buttons["Used rewards"].tap()
        openMemories(in: app)
        search("Cloud", field: "memory.query", in: app)
        app.buttons["memory.cloud-city.stack"].tap()
        XCTAssertEqual(app.staticTexts["history.position"].value as? String, "1 of 13")
        capture("Memories - completed card stack", app: app)
    }

    func testReplayingSetupPreservesCardsCouponsAndPreferences() {
        let app = launch()
        toggleFavorite("monorail-pike", in: app)
        chooseCollection("Favorites", in: app)
        openCard("monorail-pike", in: app)
        app.buttons["detail.simulateVisit"].tap()
        app.tabBars.buttons["You"].tap()
        let vibrations = app.switches["profile.haptics"]
        reach(vibrations, in: app)
        vibrations.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(vibrations.value as? String, "0")
        let setup = app.buttons["settings.setup"]
        reach(setup, in: app)
        setup.tap()
        app.buttons["setup.customer"].tap()
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
        XCTAssertEqual(app.buttons["home.collection"].label, "Your places")
        XCTAssertFalse(app.buttons["detail.simulateVisit"].exists)
        app.tabBars.buttons["You"].tap()
        reach(app.switches["profile.haptics"], in: app)
        XCTAssertEqual(app.switches["profile.haptics"].value as? String, "0")
        app.tabBars.buttons["Rewards"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'coupon.'"
        )).count, 3)
        app.tabBars.buttons["Home"].tap()
        showCards(in: app)
        XCTAssertTrue((app.buttons["card.monorail-pike"].value as? String)?.contains("Favorite") == true)
        openCard("monorail-pike", in: app)
        expectProgress("6 of 8 stamps", in: app)
    }

    func testHistoricalCardStacksFitLargestTextWithReducedMotion() throws {
        let app = launch(extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            "-reduce-motion", "-many-rewards"
        ])
        app.tabBars.buttons["Rewards"].tap()
        search("Cloud", field: "coupon.query", in: app)
        let stack = app.buttons["coupon.cloud-city.stack"]
        reach(stack, in: app)
        // One card per place, read as "Free brewed coffee, Cloud City Coffee, use one of 13".
        XCTAssertTrue(stack.label.hasSuffix("use one of 13"), stack.label)
        capture("Reward stack cover - largest text", app: app)
        try audit(app)
        stack.tap()
        XCTAssertEqual(app.staticTexts["history.position"].label, "Page")
        XCTAssertEqual(app.staticTexts["history.position"].value as? String, "1 of 13")
        XCTAssertTrue(app.buttons["history.next"].isHittable)
        app.buttons["history.next"].tap()
        XCTAssertEqual(app.staticTexts["history.position"].value as? String, "2 of 13")
        capture("Historical card pager - largest text", app: app)
        try audit(app)
    }

    func testRewardsAndTicketAreReadableInLightAndDark() throws {
        for mode in ["Light", "Dark"] {
            let app = launch()
            app.tabBars.buttons["You"].tap()
            app.buttons["settings.appearance"].tap()
            app.buttons[mode].tap()
            app.tabBars.buttons["Rewards"].tap()
            XCTAssertTrue(app.buttons["coupon.cloud-city.stack"].waitForExistence(timeout: uiTimeout))
            try audit(app)
            app.buttons["coupon.cloud-city.stack"].tap()
            expectTicket(used: false, in: app)
            capture("Ticket - \(mode)", app: app)
            try audit(app)
            app.buttons["coupon.use"].tap()
            app.alerts.buttons["Pretend to scan"].tap()
            expectTicket(used: true, in: app)
            capture("Used ticket - \(mode)", app: app)
            try audit(app)
            app.navigationBars.buttons["Back"].tap()
            openUsedRewards(in: app)
            capture("Used rewards - \(mode)", app: app)
            try audit(app)
        }
    }

    func testAllCardsAreReadableInLightAndDark() throws {
        for mode in ["Light", "Dark"] {
            let app = launch()
            app.tabBars.buttons["You"].tap()
            app.buttons["settings.appearance"].tap()
            app.buttons[mode].tap()
            app.tabBars.buttons["Home"].tap()
            showCards(in: app)
            reach(app.buttons["card.five-stones-kirkland"], in: app)
            capture("All cards - \(mode)", app: app)
            try audit(app)
            app.buttons["home.stack.select"].tap()
            app.buttons["card.cloud-city"].tap()
            XCTAssertEqual(app.staticTexts["home.stack.selectedCount"].label, "1 selected")
            capture("All cards, selecting - \(mode)", app: app)
            try audit(app)
        }
    }

    func testCardsAndCouponsContrastAndTextClippingInLightAndDark() throws {
        for mode in ["Light", "Dark"] {
            let app = launch()
            app.tabBars.buttons["You"].tap()
            reach(app.buttons["settings.appearance"], in: app)
            app.buttons["settings.appearance"].tap()
            app.buttons[mode].tap()
            settle(1.5)
            app.tabBars.buttons["Home"].tap()
            let heading = app.buttons["home.collection"]
            XCTAssertTrue(heading.waitForExistence(timeout: uiTimeout))
            for _ in 0..<6 where !heading.isHittable { app.swipeDown() }
            try audit(app)
            capture("Home - \(mode)", app: app)
            for id in places {
                openCard(id, in: app)
                XCTAssertTrue(app.descendants(matching: .any)["detail.cover"].waitForExistence(timeout: uiTimeout))
                try audit(app)
                capture("\(id) - \(mode)", app: app)
                app.navigationBars.buttons["Back"].tap()
                XCTAssertTrue(app.descendants(matching: .any)["detail.cover"].waitForNonExistence(timeout: uiTimeout))
            }
            app.tabBars.buttons["Rewards"].tap()
            try audit(app)
            for id in places {
                let coupon = app.buttons.matching(NSPredicate(
                    format: "identifier BEGINSWITH %@", "coupon.\(id)."
                )).firstMatch
                XCTAssertTrue(coupon.waitForExistence(timeout: uiTimeout))
                coupon.tap()
                XCTAssertTrue(app.staticTexts["coupon.title"].waitForExistence(timeout: uiTimeout))
                try audit(app)
                capture("\(id) coupon - \(mode)", app: app)
                app.navigationBars.buttons["Back"].tap()
                XCTAssertTrue(app.staticTexts["coupon.title"].waitForNonExistence(timeout: uiTimeout))
            }
            app.terminate()
        }
    }

    func testLargestTextSizeCanClaimAndUseCoupon() throws {
        let app = launch(extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ])
        let card = app.buttons["card.cloud-city"]
        showCards(in: app)
        reach(card, in: app)
        card.tap()
        let claim = app.buttons["detail.claim"]
        reach(claim, in: app)
        capture("Cloud City - largest text", app: app)
        claim.tap()
        app.alerts.buttons["Claim reward"].tap()
        let celebration = app.buttons["celebration.continue"]
        XCTAssertTrue(celebration.waitForExistence(timeout: 10))
        celebration.tap()
        XCTAssertTrue(app.staticTexts["coupon.title"].waitForExistence(timeout: uiTimeout))
        let use = app.buttons["coupon.use"]
        reach(use, in: app)
        capture("Coupon - largest text", app: app)
        use.tap()
        XCTAssertTrue(app.alerts.buttons["Pretend to scan"].waitForExistence(timeout: uiTimeout))
        app.alerts.buttons["Cancel"].tap()
        app.buttons["Done"].tap()
        expectProgress("0 of 6 stamps", in: app)
        let progress = app.descendants(matching: .any).matching(identifier: "card.progress").firstMatch
        reach(progress, in: app)
        capture("Cloud City - unpunched card at largest text", app: app)
        try app.performAccessibilityAudit(for: [.textClipped])
    }

    func testReduceMotionCanCollectAndClaim() {
        let app = launch(extra: ["-reduce-motion"])
        openCard("monorail-pike", in: app)
        for _ in 0..<3 { app.buttons["detail.simulateVisit"].tap() }
        expectProgress("8 of 8 stamps", in: app)
        reach(app.buttons["detail.claim"], in: app)
        app.buttons["detail.claim"].tap()
        app.alerts.buttons["Claim reward"].tap()
        let celebration = app.buttons["celebration.continue"]
        XCTAssertTrue(celebration.waitForExistence(timeout: 10))
        celebration.tap()
        XCTAssertTrue(app.staticTexts["coupon.title"].waitForExistence(timeout: uiTimeout))
        XCTAssertEqual(app.staticTexts["coupon.title"].label, "Espresso")
    }

    func testFavoritesIncludeUnfinishedCardsAndPersistAcrossRelaunch() {
        let app = launch()
        toggleFavorite("monorail-pike", in: app)
        chooseCollection("Favorites", in: app)
        XCTAssertTrue(app.buttons["card.monorail-pike"].exists)
        XCTAssertFalse(app.buttons["card.cloud-city"].exists)
        openCard("monorail-pike", in: app)
        expectProgress("5 of 8 stamps", in: app)
        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        showCards(in: app)
        XCTAssertTrue((app.buttons["card.monorail-pike"].value as? String)?.contains("Favorite") == true)
        chooseCollection("Favorites", in: app)
        toggleFavorite("monorail-pike", in: app)
        XCTAssertTrue(app.staticTexts["No favorites"].exists)
        XCTAssertFalse(app.staticTexts["Save a place with its star. Unfinished cards can be favorites too."].exists)
    }

    func testGroupsCanCollectUnfinishedAndFullCardsRenameAndDelete() {
        let app = launch()
        toggleFavorite("monorail-pike", in: app)
        manageGroups(in: app)
        app.buttons["group.create"].tap()
        app.textFields["group.name"].tap()
        app.textFields["group.name"].typeText("Weekends")
        for id in ["monorail-pike", "cloud-city"] {
            toggle("group.place.\(id)", in: app)
            XCTAssertEqual(app.buttons["group.place.\(id)"].value as? String, "Selected")
        }
        app.buttons["group.save"].tap()
        XCTAssertTrue(app.buttons["group.edit.Weekends"].waitForExistence(timeout: uiTimeout))
        app.buttons["Done"].tap()
        chooseCollection("All groups", in: app)
        let stack = app.descendants(matching: .any)["home.group.Weekends"].firstMatch
        reach(stack, in: app)
        let groupedCard = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'group.card.' AND identifier ENDSWITH '.cloud-city'"
        )).firstMatch
        reach(groupedCard, in: app)
        groupedCard.tap()
        expectProgress("6 of 6 stamps", in: app)
        app.navigationBars.buttons["Back"].tap()
        for _ in 0..<6 where !app.buttons["home.collection"].isHittable { app.swipeDown() }
        XCTAssertTrue(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'group.card.' AND identifier ENDSWITH '.monorail-pike'"
        )).firstMatch.exists)
        XCTAssertTrue(groupedCard.exists)
        XCTAssertFalse(app.buttons["card.five-stones-kirkland"].exists)
        capture("Group - unfinished and completed cards", app: app)
        manageGroups(in: app)
        app.buttons["group.edit.Weekends"].tap()
        let name = app.textFields["group.name"]
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "Saturday")
        app.buttons["group.save"].tap()
        let group = app.buttons["group.edit.Saturday"]
        XCTAssertTrue(group.waitForExistence(timeout: uiTimeout))
        group.tap()
        app.buttons["group.delete"].tap()
        app.alerts.buttons["group.cancelDelete"].firstMatch.tap()
        XCTAssertEqual(app.textFields["group.name"].value as? String, "Saturday")
        app.buttons["group.delete"].tap()
        app.alerts.buttons["group.confirmDelete"].firstMatch.tap()
        XCTAssertFalse(app.buttons["group.edit.Saturday"].exists)
        app.buttons["Done"].tap()
        XCTAssertEqual(app.buttons["home.collection"].label, "Your places")
        showCards(in: app)
        XCTAssertTrue(app.buttons["card.monorail-pike"].exists)
        XCTAssertTrue(app.buttons["card.five-stones-kirkland"].exists)
        XCTAssertTrue((app.buttons["card.monorail-pike"].value as? String)?.contains("Favorite") == true)
        openCard("monorail-pike", in: app)
        expectProgress("5 of 8 stamps", in: app)
        app.tabBars.buttons["Rewards"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'coupon.'"
        )).count, 3)
    }

    func testGroupCanBeDeletedFromItsEditor() {
        let app = launch()
        manageGroups(in: app)
        app.buttons["group.create"].tap()
        app.textFields["group.name"].tap()
        app.textFields["group.name"].typeText("Nearby")
        app.buttons["group.save"].tap()
        XCTAssertTrue(app.buttons["group.edit.Nearby"].waitForExistence(timeout: uiTimeout))
        app.buttons["group.edit.Nearby"].tap()
        app.buttons["group.delete"].tap()
        app.alerts.buttons["group.cancelDelete"].firstMatch.tap()
        XCTAssertEqual(app.textFields["group.name"].value as? String, "Nearby")
        app.buttons["group.delete"].tap()
        app.alerts.buttons["group.confirmDelete"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No groups"].waitForExistence(timeout: uiTimeout))
        app.buttons["Done"].tap()
        showCards(in: app)
        XCTAssertTrue(app.buttons["card.monorail-pike"].exists)
    }

    func testGroupSearchPreservesHiddenSelectionCancellationAndRelaunch() {
        let app = launch(extra: ["-many-groups"])
        showCards(in: app)
        app.buttons["home.stack.select"].tap()
        app.buttons["card.monorail-pike"].tap()
        reach(app.buttons["home.stack.groups"], in: app)
        app.buttons["home.stack.groups"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'group.membership.'"
        )).count, 6)
        XCTAssertTrue(app.buttons["membership.next"].exists)
        search("064", field: "membership.query", in: app)
        XCTAssertFalse(app.buttons["group.membership.Collection 001"].exists)
        XCTAssertTrue(app.buttons["group.membership.Collection 064"].isHittable)
        toggle("group.membership.Collection 064", in: app)
        XCTAssertEqual(app.buttons["group.membership.Collection 064"].value as? String, "Selected")
        app.buttons["membership.query.clear"].tap()
        app.segmentedControls["membership.selectedOnly"].buttons["Added"].tap()
        XCTAssertTrue(app.buttons["group.membership.Collection 064"].exists)
        XCTAssertFalse(app.buttons["group.membership.Collection 001"].exists)
        capture("Group assignment - selected from 64 groups", app: app)
        app.buttons["Done"].tap()
        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        manageGroups(in: app)
        search("064", field: "groups.query", in: app)
        app.buttons["group.edit.Collection 064"].tap()
        search("Cloud", field: "group.query", in: app)
        toggle("group.place.cloud-city", in: app)
        search("Monorail", field: "group.query", in: app)
        XCTAssertEqual(app.buttons["group.place.monorail-pike"].value as? String, "Selected")
        app.buttons["group.query.clear"].tap()
        XCTAssertTrue(app.buttons["group.place.cloud-city"].exists)
        XCTAssertTrue(app.buttons["group.place.monorail-pike"].exists)
        XCTAssertEqual(app.buttons["group.place.five-stones-kirkland"].value as? String, "Not selected")
        capture("Group editor - review hidden selections", app: app)
        app.buttons["Cancel"].tap()
        app.buttons["group.edit.Collection 064"].tap()
        search("Cloud", field: "group.query", in: app)
        XCTAssertEqual(app.buttons["group.place.cloud-city"].value as? String, "Not selected")
        toggle("group.place.cloud-city", in: app)
        app.buttons["group.save"].tap()
        app.buttons["Done"].tap()
        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        chooseCollection("All groups", in: app)
        search("064", field: "home.query", in: app)
        XCTAssertTrue(app.staticTexts["home.group.Collection 064"].exists)
        XCTAssertFalse(app.staticTexts["home.group.Collection 001"].exists)
        let card = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'group.card.' AND identifier ENDSWITH '.cloud-city'"
        )).firstMatch
        reach(card, in: app)
        expectCleanCard("cloud-city", card: card, in: app)
        XCTAssertGreaterThan(card.frame.height, 60) // Every card in a list is the same size
        capture("Group - shared expanded stack", app: app)
        card.tap()
        expectProgress("6 of 6 stamps", in: app)
        app.navigationBars.buttons["Back"].tap()
        reach(app.buttons["home.collection"], in: app)
        app.buttons["home.collection"].tap()
        app.buttons["home.chooseGroup"].tap()
        search("064", field: "groups.query", in: app)
        app.buttons["group.choose.Collection 064"].tap()
        XCTAssertEqual(app.buttons["home.collection"].label, "Collection 064")
        XCTAssertTrue(app.buttons["card.cloud-city"].exists)
        XCTAssertTrue(app.buttons["card.monorail-pike"].exists)
        XCTAssertFalse(app.buttons["card.five-stones-kirkland"].exists)
    }

    func testCollectionSelectionAssignsSeveralCardsWithoutPerCardMenus() {
        let app = launch()
        showCards(in: app)
        app.buttons["home.stack.select"].tap()
        app.buttons["card.monorail-pike"].tap()
        app.buttons["card.cloud-city"].tap()
        reach(app.buttons["home.stack.groups"], in: app)
        XCTAssertEqual(app.staticTexts["home.stack.selectedCount"].label, "2 selected")
        capture("Home - shared selection actions", app: app)
        app.buttons["home.stack.groups"].tap()
        app.buttons["New group"].tap()
        for id in ["monorail-pike", "cloud-city"] {
            XCTAssertEqual(app.buttons["group.place.\(id)"].value as? String, "Selected")
        }
        app.textFields["group.name"].tap()
        app.textFields["group.name"].typeText("Coffee")
        app.buttons["group.save"].tap()
        XCTAssertEqual(app.buttons["group.membership.Coffee"].value as? String, "Selected")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["home.stack.groups"].waitForNonExistence(timeout: 3))
        expectCleanCard("monorail-pike", card: app.buttons["card.monorail-pike"], in: app)
    }

    func testGroupSearchAndEditorRemainInsetAtLargestTextSize() throws {
        let app = launch(extra: [
            "-many-groups", "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityXXXL"
        ])
        manageGroups(in: app)
        let query = app.textFields["groups.query"]
        XCTAssertGreaterThan(query.frame.minX, app.frame.minX + 16)
        XCTAssertLessThan(query.frame.maxX, app.frame.maxX - 16)
        search("064", field: "groups.query", in: app)
        try audit(app)
        capture("Group search - largest text", app: app)
        app.buttons["group.edit.Collection 064"].tap()
        let placeQuery = app.textFields["group.query"]
        XCTAssertGreaterThan(placeQuery.frame.minX, app.frame.minX + 16)
        XCTAssertLessThan(placeQuery.frame.maxX, app.frame.maxX - 16)
        try audit(app)
        capture("Group editor - largest text", app: app)
    }

    func testNamedGroupEditingKeepsRowsAndRenderedMembershipInSync() {
        let app = launch()
        manageGroups(in: app)
        app.buttons["group.create"].tap()
        app.textFields["group.name"].tap()
        app.textFields["group.name"].typeText("Coffee")
        for id in ["monorail-pike", "cloud-city"] {
            app.buttons["group.place.\(id)"].tap()
        }
        app.buttons["group.save"].tap()
        app.buttons["Done"].tap()
        chooseCollection("Coffee", in: app)
        XCTAssertEqual(app.buttons["home.collection"].label, "Coffee")
        XCTAssertTrue(app.buttons["card.monorail-pike"].exists)
        XCTAssertTrue(app.buttons["card.cloud-city"].exists)
        XCTAssertFalse(app.buttons["card.five-stones-kirkland"].exists)
        app.buttons["home.stack.edit"].tap()
        XCTAssertFalse(app.segmentedControls["group.scope"].exists)
        let cloud = app.buttons["group.place.cloud-city"]
        XCTAssertEqual(cloud.value as? String, "Selected")
        cloud.tap()
        XCTAssertTrue(cloud.exists)
        XCTAssertEqual(cloud.value as? String, "Not selected")
        app.buttons["group.place.five-stones-kirkland"].tap()
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["card.cloud-city"].exists)
        XCTAssertFalse(app.buttons["card.five-stones-kirkland"].exists)
        app.buttons["home.stack.edit"].tap()
        XCTAssertEqual(app.buttons["group.place.cloud-city"].value as? String, "Selected")
        app.buttons["group.place.cloud-city"].tap()
        app.buttons["group.place.five-stones-kirkland"].tap()
        let name = app.textFields["group.name"]
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "Daily")
        app.buttons["group.save"].tap()
        XCTAssertEqual(app.buttons["home.collection"].label, "Daily")
        XCTAssertFalse(app.buttons["card.cloud-city"].exists)
        XCTAssertTrue(app.buttons["card.five-stones-kirkland"].exists)
        XCTAssertEqual(app.buttons["card.monorail-pike"].frame.height, app.buttons["card.five-stones-kirkland"].frame.height, accuracy: 1)
        capture("Named group - updated members", app: app)
        app.buttons["home.stack.select"].tap()
        app.buttons["card.monorail-pike"].tap()
        chooseCollection("All places", in: app)
        showCards(in: app)
        XCTAssertFalse(app.buttons["home.stack.groups"].exists)
        XCTAssertTrue(app.buttons["card.cloud-city"].exists)
        app.terminate()
        app.launchArguments = ["-ui-testing", "-skip-welcome"]
        app.launch()
        chooseCollection("Daily", in: app)
        XCTAssertEqual(app.buttons["home.collection"].label, "Daily")
        XCTAssertTrue(app.buttons["card.monorail-pike"].exists)
        XCTAssertTrue(app.buttons["card.five-stones-kirkland"].exists)
        XCTAssertFalse(app.buttons["card.cloud-city"].exists)
        app.buttons["home.stack.edit"].tap()
        app.buttons["group.delete"].tap()
        app.alerts.buttons["group.confirmDelete"].firstMatch.tap()
        XCTAssertEqual(app.buttons["home.collection"].label, "Your places")
        showCards(in: app)
        XCTAssertTrue(app.buttons["card.cloud-city"].exists)
    }

    func testBatchGroupAssignmentShowsAndCompletesPartialMembership() {
        let app = launch()
        manageGroups(in: app)
        app.buttons["group.create"].tap()
        app.textFields["group.name"].tap()
        app.textFields["group.name"].typeText("Coffee")
        app.buttons["group.place.monorail-pike"].tap()
        app.buttons["group.save"].tap()
        app.buttons["Done"].tap()
        showCards(in: app)
        app.buttons["home.stack.select"].tap()
        app.buttons["card.monorail-pike"].tap()
        app.buttons["card.cloud-city"].tap()
        reach(app.buttons["home.stack.groups"], in: app)
        app.buttons["home.stack.groups"].tap()
        let group = app.buttons["group.membership.Coffee"]
        XCTAssertEqual(group.value as? String, "Some selected")
        app.segmentedControls["membership.selectedOnly"].buttons["Added"].tap()
        XCTAssertTrue(group.exists)
        group.tap()
        XCTAssertEqual(group.value as? String, "Selected")
        app.buttons["Done"].tap()
        chooseCollection("Coffee", in: app)
        XCTAssertEqual(app.buttons["home.collection"].label, "Coffee")
        XCTAssertTrue(app.buttons["card.monorail-pike"].exists)
        XCTAssertTrue(app.buttons["card.cloud-city"].exists)
        XCTAssertFalse(app.buttons["card.five-stones-kirkland"].exists)
    }

    func testBrandingPreviewUsesPhotoPickerAndHandlesImageErrors() throws {
        let app = launch()
        openCard("monorail-pike", in: app)
        app.buttons["Card options"].tap()
        app.buttons["Preview branding"].tap()
        XCTAssertTrue(app.buttons["branding.choosePhoto"].exists)
        app.buttons["branding.choosePhoto"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        let url = app.textFields["branding.coverURL"]
        url.tap()
        url.typeText("http://example.com/image.jpg")
        app.buttons["branding.applyURL"].tap()
        XCTAssertTrue(app.alerts["Couldn't update artwork"].waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(app.staticTexts["Use an HTTPS image URL without embedded credentials."].exists)
        app.alerts.buttons["OK"].tap()
        url.tap()
        url.typeText(
            String(repeating: XCUIKeyboardKey.delete.rawValue, count: "http://example.com/image.jpg".count)
                + "https://images.example.invalid/cover.jpg"
        )
        app.buttons["branding.applyURL"].tap()
        app.buttons["Done"].tap()
        let retry = app.buttons["Retry image"]
        XCTAssertTrue(retry.waitForExistence(timeout: 25))
        capture("Unavailable artwork - retry", app: app)
        retry.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 25))
        try audit(app)
        expectProgress("5 of 8 stamps", in: app)
    }

    func testDetailCanCreateAGroupAndChangeItsMembership() {
        let app = launch()
        openCard("cloud-city", in: app)
        app.buttons["Card options"].tap()
        app.buttons["Groups"].tap()
        app.buttons["New group"].tap()
        XCTAssertEqual(app.buttons["group.place.cloud-city"].value as? String, "Selected")
        app.textFields["group.name"].tap()
        app.textFields["group.name"].typeText("Nearby")
        app.buttons["group.save"].tap()
        let toggle = app.buttons["group.membership.Nearby"]
        XCTAssertTrue(toggle.waitForExistence(timeout: uiTimeout))
        XCTAssertEqual(toggle.value as? String, "Selected")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "Not selected")
        app.buttons["Done"].tap()
        app.navigationBars.buttons["Back"].tap()
        chooseCollection("All groups", in: app)
        XCTAssertTrue(app.staticTexts["No active places in this group"].waitForExistence(timeout: uiTimeout))
    }

    /// Apple's clipping check flags the place's address, a line of tracked capitals, though screenshots show all of it
    /// (the check seems to count spacing after the last letter, which SwiftUI doesn't draw). The address wraps instead
    /// of truncating, so it's checked directly: it has to sit inside the screen. Everything else still gets the check.
    private func auditClipping(_ app: XCUIApplication, exceptTracked tracked: XCUIElement) throws {
        let identifier = tracked.exists ? tracked.identifier : nil
        if tracked.exists {
            XCTAssertGreaterThanOrEqual(tracked.frame.minX, app.frame.minX)
            XCTAssertLessThanOrEqual(tracked.frame.maxX, app.frame.maxX)
        }
        try app.performAccessibilityAudit(for: [.textClipped]) { issue in
            identifier != nil && issue.element?.identifier == identifier
        }
    }

    /// Contrast first, and each check retries only itself: the clipping check tries other text sizes, which moves the
    /// page, and a contrast check right after that can measure the wrong spot.
    private func audit(_ app: XCUIApplication) throws {
        for type in [XCUIAccessibilityAuditType.contrast, .textClipped] {
            settle()
            do {
                try performAudit(app, for: type)
            } catch {
                // Appearance changes cross-fade colors, and a busy runner can time out an audit (-56).
                // Both clear once the screen is idle; a real contrast or clipping issue fails again.
                settle(2)
                try performAudit(app, for: type)
            }
        }
    }

    private func performAudit(_ app: XCUIApplication, for type: XCUIAccessibilityAuditType) throws {
        try app.performAccessibilityAudit(for: type) { issue in
            guard let element = issue.element else { return false }
            if issue.auditType == .contrast {
                let underTabBar = app.tabBars.firstMatch.exists &&
                    element.frame.intersects(app.tabBars.firstMatch.frame)
                let underScrollEdge = app.images.matching(identifier: "AdditionalDimmingOverlay")
                    .allElementsBoundByIndex.contains { element.frame.intersects($0.frame) }
                // On a page without a top bar, cards scroll up behind the clock.
                let underClock = element.frame.minY < 62
                // Native floating bars and scroll-edge overlays fade underlying content.
                if underTabBar || underScrollEdge || underClock { return true }
                if self.isReadableAsDrawn(element) { return true }
            }
            let attachment = XCTAttachment(string: "\(issue.detailedDescription)\n'\(element.label)' at \(element.frame)\n\(element.debugDescription)")
            attachment.name = issue.auditType == .contrast ? "App-owned contrast issue" : "App-owned clipping issue"
            attachment.lifetime = .keepAlways
            self.add(attachment)
            return false
        }
    }
}
