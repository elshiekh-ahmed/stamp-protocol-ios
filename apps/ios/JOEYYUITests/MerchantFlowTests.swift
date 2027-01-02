import XCTest

@MainActor
/// Business-side flows. Named to run after CustomerFlowTests, whose timing-sensitive checks
/// are steadiest on a freshly booted simulator.
final class MerchantFlowTests: XCTestCase {
    /// Opens the setup landing and chooses Business, as a new business owner would.
    private func launchBusiness(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-reset-demo"] + extra
        app.launch()
        let business = app.buttons["setup.business"]
        XCTAssertTrue(business.waitForExistence(timeout: 10))
        for _ in 0..<6 where !business.isHittable { app.swipeUp() }
        business.tap()
        return app
    }

    private func launchSample() -> XCUIApplication {
        let app = launchBusiness()
        let sample = app.buttons["business.sample"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        for _ in 0..<6 where !sample.isHittable { app.swipeUp() }
        sample.tap()
        XCTAssertTrue(app.descendants(matching: .any)["overview.metric.enrolled"].waitForExistence(timeout: 10))
        return app
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<10 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    private func capture(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func audit(_ app: XCUIApplication) throws {
        do {
            try performAudit(app)
        } catch let error as NSError where error.code == -56 {
            // "Audit failed to complete in time" is a runner timeout on long forms; retry once.
            try performAudit(app)
        }
    }

    private func performAudit(_ app: XCUIApplication) throws {
        try app.performAccessibilityAudit(for: [.contrast, .textClipped]) { issue in
            guard issue.auditType == .contrast, let element = issue.element else { return false }
            let underTabBar = app.tabBars.firstMatch.exists &&
                element.frame.intersects(app.tabBars.firstMatch.frame)
            let underScrollEdge = app.images.matching(identifier: "AdditionalDimmingOverlay")
                .allElementsBoundByIndex.contains { element.frame.intersects($0.frame) }
            // iOS also fades scrolling content just above the floating tab bar.
            let tabBarTop = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame.minY : .infinity
            let inTabBarFade = element.frame.maxY > tabBarTop - 100
            // Native floating bars and scroll-edge overlays fade underlying content.
            if underTabBar || underScrollEdge || inTabBarFade { return true }
            let attachment = XCTAttachment(string: "\(issue.detailedDescription)\n\(element.debugDescription)")
            attachment.name = "App-owned contrast issue"
            attachment.lifetime = .keepAlways
            self.add(attachment)
            return false
        }
    }

    func testSampleWalkthroughPublishesNewVersion() throws {
        let app = launchSample()
        XCTAssertTrue(app.staticTexts["Norema Cafe"].exists)
        XCTAssertTrue(app.buttons["overview.program"].exists)
        let waiting = app.descendants(matching: .any).matching(identifier: "overview.rewardsWaiting").firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 10))
        XCTAssertTrue(waiting.label.contains("rewards to redeem"))
        capture("Business - Overview", app: app)

        app.tabBars.buttons["Card"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["card.preview"].waitForExistence(timeout: 10))
        capture("Business - Card designer", app: app)

        app.buttons["card.tab.stamp"].tap()
        let book = app.buttons["card.punch.book"]
        XCTAssertTrue(app.buttons["card.punch.bean"].isSelected)
        book.tap()
        XCTAssertTrue(book.isSelected)
        capture("Business - Book punch", app: app)

        app.buttons["card.tab.reward"].tap()
        let stepper = app.steppers["card.punches"]
        let decrement = stepper.buttons.element(boundBy: 0)
        decrement.tap()
        decrement.tap()

        let publish = app.buttons["card.publish"]
        XCTAssertEqual(publish.label, "Publish version 2")
        publish.tap()
        let confirm = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", "Publish version 2", "card.publish")
        ).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.tap()

        let feedback = app.descendants(matching: .any).matching(identifier: "card.feedback").firstMatch
        XCTAssertTrue(feedback.waitForExistence(timeout: 10))
        XCTAssertTrue(feedback.label.contains("Version 2 published."))

        app.tabBars.buttons["Overview"].tap()
        let finishing = app.descendants(matching: .any).matching(identifier: "overview.finishing").firstMatch
        XCTAssertTrue(finishing.waitForExistence(timeout: 10))
        XCTAssertTrue(finishing.label.contains("still finishing older versions"))
    }

    func testSignInShowsOnlyEnabledMethodsAndEmailCodeFlowWithoutPassword() {
        let app = launchBusiness()
        let signIn = app.buttons["business.signIn"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 10))
        scrollTo(signIn, in: app)
        signIn.tap()
        XCTAssertTrue(app.staticTexts["signIn.heading"].waitForExistence(timeout: 10))
        // UI tests use a stand-in backend with Google and email on, and Apple and phone off.
        XCTAssertTrue(app.buttons["signIn.google"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["signIn.email"].exists)
        XCTAssertFalse(app.buttons["signIn.apple"].exists)
        XCTAssertFalse(app.textFields["signIn.phone"].exists)
        XCTAssertEqual(app.secureTextFields.count, 0, "There is no password sign-in")

        XCTAssertFalse(app.buttons["signIn.sendEmailCode"].isEnabled)
        app.textFields["signIn.email"].tap()
        app.textFields["signIn.email"].typeText("owner@example.com")
        app.buttons["signIn.sendEmailCode"].tap()
        let prompt = app.staticTexts["signIn.codePrompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertTrue(prompt.label.contains("owner@example.com"))
        XCTAssertFalse(app.buttons["signIn.verify"].isEnabled)
        app.textFields["signIn.code"].tap()
        app.textFields["signIn.code"].typeText("123456")
        app.buttons["signIn.verify"].tap()
        XCTAssertTrue(app.staticTexts["signIn.error"].waitForExistence(timeout: 10), "A wrong code shows an error")
        app.buttons["signIn.change"].tap()
        XCTAssertTrue(app.textFields["signIn.email"].waitForExistence(timeout: 10))
        // Google opens a real web sign-in sheet, so it's not tapped here.
        XCTAssertTrue(app.buttons["signIn.google"].isEnabled)
        app.buttons["signIn.cancel"].tap()
        XCTAssertTrue(app.buttons["business.setup"].waitForExistence(timeout: 10))
        let sample = app.buttons["business.sample"]
        scrollTo(sample, in: app)
        sample.tap()
        app.tabBars.buttons["You"].tap()
        let account = app.buttons["account.button"]
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        XCTAssertEqual(account.label, "Sign in")
        account.tap()
        XCTAssertTrue(app.staticTexts["signIn.heading"].waitForExistence(timeout: 10))
        app.buttons["signIn.cancel"].tap()
    }

    /// The guided setup: nobody signs in until there's a card to publish, and the card is there after the app closes.
    func testPublishingAsksToSignInAndKeepsTheCard() {
        let app = launchBusiness()
        app.buttons["business.setup"].tap()
        XCTAssertTrue(app.buttons["setup.unnamed"].waitForExistence(timeout: 10))
        capture("Setup - name", app: app)
        app.buttons["setup.unnamed"].tap()
        XCTAssertTrue(app.staticTexts["setup.question"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["setup.next"].isEnabled, "Nothing is picked for them")
        app.buttons["stamp.shelf.Shops"].tap()
        app.buttons["stamp.kind.Flower"].tap()
        for question in ["Pick your stamp", "Pick your color", "What do they get for free?"] {
            XCTAssertEqual(app.staticTexts["setup.question"].label, question)
            XCTAssertTrue(app.buttons["setup.next"].isHittable, "Every question fits without scrolling")
            if question == "Pick your color" { app.buttons["card.palette.Green"].tap() }
            capture("Setup - \(question)", app: app)
            app.buttons["setup.next"].tap()
        }
        XCTAssertEqual(app.staticTexts["setup.promise"].label, "Collect 8 stamps for a free bouquet")
        app.buttons["setup.publish"].tap()
        XCTAssertTrue(app.staticTexts["setup.nameMissing"].waitForExistence(timeout: 10), "Only the name has to be filled in")
        app.textFields["business.name"].typeText("Elm Street Flowers\n")
        app.buttons["setup.publish"].tap()
        XCTAssertTrue(app.staticTexts["signIn.heading"].waitForExistence(timeout: 10))
        capture("Setup - sign in", app: app)
        app.buttons["signIn.cancel"].tap()
        XCTAssertTrue(app.buttons["setup.publish"].waitForExistence(timeout: 10))

        app.terminate()
        app.launchArguments = ["-ui-testing"]
        app.launch()
        let resume = app.buttons["business.setup"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        XCTAssertEqual(resume.label, "Continue your card")
        resume.tap()
        for _ in 0..<3 { app.buttons["setup.next"].tap() }
        XCTAssertEqual(app.textFields["business.name"].value as? String, "Elm Street Flowers")
    }

    /// A business that sells none of the things we draw still gets a card of its own.
    func testAnyBusinessPublishesTriesItsCardAndSeesWhatIsLeft() {
        let app = launchBusiness(extra: ["-signed-in-business"])
        capture("Setup - welcome", app: app)
        app.buttons["business.setup"].tap()
        let name = app.textFields["business.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Kite Repair\n")
        app.buttons["stamp.shelf.Anything"].tap()
        app.buttons["stamp.kind.Star"].tap()
        app.buttons["stamp.add"].tap()
        app.buttons["stamp.kind.Your logo"].tap()
        // The photo library opens by itself, because a logo stamp needs a logo.
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.tap()
        XCTAssertTrue(app.buttons["stamp.kind.Your logo"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["stamp.kind.Your logo"].isSelected)
        XCTAssertTrue(app.buttons["stamp.kind.Star"].isSelected)
        capture("Setup - logo stamp", app: app)
        for _ in 0..<2 { app.buttons["setup.next"].tap() }
        app.buttons["card.idea.Free visit"].tap()
        app.buttons["setup.next"].tap()
        XCTAssertEqual(app.staticTexts["setup.promise"].label, "Collect 8 stamps for a free visit")
        XCTAssertFalse(app.textFields["business.location.search"].exists, "The address is only asked for once, on the to-do list")
        app.buttons["setup.publish"].tap()
        let star = app.buttons["Use a star instead"].firstMatch
        XCTAssertTrue(star.waitForExistence(timeout: 10), "Publishing never hides that the logo is missing")
        star.tap()
        let tryIt = app.buttons["setup.try"]
        XCTAssertTrue(tryIt.waitForExistence(timeout: 10))
        tryIt.tap()
        app.buttons["practice.scan"].tap()
        XCTAssertTrue(app.buttons["practice.done"].waitForExistence(timeout: 10))
        capture("Setup - practice", app: app)
        app.buttons["practice.done"].tap()
        XCTAssertTrue(app.buttons["overview.do"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["overview.progress"].label, "2 of 5 done")
        XCTAssertFalse(app.descendants(matching: .any)["overview.metric.enrolled"].exists, "No page of zeros")
        capture("Setup - what's left", app: app)
        app.buttons["overview.do"].tap()
        XCTAssertEqual(app.staticTexts["overview.progress"].label, "3 of 5 done")

        // An address typed in full is kept, without picking a suggestion.
        app.buttons["overview.do"].tap()
        let address = app.textFields["business.location.search"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        scrollTo(address, in: app)
        address.tap()
        address.typeText("9 Kite Lane")
        let typed = app.buttons["business.location.typed"]
        XCTAssertTrue(typed.waitForExistence(timeout: 10))
        scrollTo(typed, in: app)
        typed.tap()
        XCTAssertEqual(app.staticTexts["business.location.value"].label, "9 Kite Lane")
        capture("Business - typed address", app: app)
        let save = app.buttons["business.save"]
        scrollTo(save, in: app)
        save.tap()
        XCTAssertTrue(app.staticTexts["business.feedback"].waitForExistence(timeout: 10) || app.otherElements["business.feedback"].exists)
    }

    private func pickFirstCard(_ name: String, group: String, in app: XCUIApplication) {
        let chip = app.buttons["card.group.\(group)"], first = app.buttons["card.group.All"]
        XCTAssertTrue(app.buttons["setup.examples"].waitForExistence(timeout: 10))
        app.buttons["setup.examples"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        if !chip.isHittable { first.coordinate(withNormalizedOffset: .init(dx: 5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: first.coordinate(withNormalizedOffset: .init(dx: -2, dy: 0.5))) }
        chip.tap()
        let card = app.buttons["card.ready.\(name)"]
        scrollTo(card, in: app)
        card.tap()
        XCTAssertTrue(app.buttons["setup.next"].waitForExistence(timeout: 10))
    }

    /// Publishes a first card through the guided setup, then opens the card maker to change it.
    private func publishFirstCard(business: String, in app: XCUIApplication) {
        app.buttons["business.setup"].tap()
        let name = app.textFields["business.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText(business + "\n")
        pickFirstCard("Lattes", group: "Coffee", in: app)
        for _ in 0..<3 { app.buttons["setup.next"].tap() }
        app.buttons["setup.publish"].tap()
        XCTAssertTrue(app.buttons["setup.later"].waitForExistence(timeout: 10))
        app.buttons["setup.later"].tap()
        XCTAssertTrue(app.tabBars.buttons["Card"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Card"].tap()
        XCTAssertTrue(app.buttons["card.change"].waitForExistence(timeout: 10))
        app.buttons["card.change"].tap()
    }

    /// Publishing over a live card asks first.
    private func confirmPublish(in app: XCUIApplication) {
        app.buttons["card.publish"].tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Publish version 2", "card.publish")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.tap()
    }

    private func pickReadyCard(_ name: String, group: String, in app: XCUIApplication) {
        let chip = app.buttons["card.group.\(group)"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        chip.tap()
        let card = app.buttons["card.ready.\(name)"]
        scrollTo(card, in: app)
        card.tap()
        XCTAssertTrue(app.buttons["card.publish"].waitForExistence(timeout: 10))
    }

    /// Pick a card, make it yours, publish it, and find it as a customer.
    func testAProductCardIsMadePublishedAndCollected() {
        let app = launchBusiness(extra: ["-signed-in-business"])
        publishFirstCard(business: "Corner Cup", in: app)
        XCTAssertTrue(app.buttons["card.ready.Lattes"].waitForExistence(timeout: 10))
        capture("Product - pick", app: app)
        for (group, card) in [("Boba", "Boba tea"), ("Bakery", "Doughnuts"), ("Coffee", "Lattes")] {
            pickReadyCard(card, group: group, in: app)
            capture("Product - \(card)", app: app)
            app.buttons["card.change"].tap()
        }

        // Drinks and pastries mix, and a fifth choice never silently replaces one.
        pickReadyCard("Iced coffee", group: "Coffee", in: app)
        app.buttons["card.tab.items"].tap()
        capture("Product - items", app: app)
        let doughnut = app.buttons["card.item.doughnutPink"], row = app.buttons["card.item.coldBrew"]
        app.buttons["card.item.latteHeart"].tap()
        XCTAssertEqual(app.staticTexts["card.items.note"].label, "You have four. Take one off first.")
        for item in ["icedCaramel", "icedMocha"] { app.buttons["card.item.\(item)"].tap() }
        app.buttons["card.item.latteHeart"].tap()
        for _ in 0..<5 where !doughnut.isHittable { row.coordinate(withNormalizedOffset: .init(dx: 2.6, dy: 0.5)).press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: .init(dx: 0, dy: 0.5))) }
        doughnut.tap()
        XCTAssertTrue(doughnut.isSelected)
        app.buttons["card.tab.reward"].tap()
        app.buttons["card.idea.Drink of your choice"].tap()
        let more = app.steppers["card.punches"].buttons.element(boundBy: 1)
        for count in 9...11 {
            more.tap()
            XCTAssertTrue(app.staticTexts["\(count) stamps for a reward"].exists || app.steppers["card.punches"].label.contains("\(count)"))
        }
        capture("Product - mixed, 11 stamps", app: app)
        for tab in ["color", "lettering", "pictures"] {
            app.buttons["card.tab.\(tab)"].tap()
            capture("Product - \(tab)", app: app)
        }

        // Looking at another card keeps this one.
        app.buttons["card.change"].tap()
        let draft = app.buttons["card.ready.Iced coffee"]
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        XCTAssertEqual(draft.label, "Iced coffee, your draft")
        draft.tap()
        confirmPublish(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["card.feedback"].firstMatch.waitForExistence(timeout: 10))
        capture("Product - published", app: app)
        app.tabBars.buttons["Overview"].tap()
        XCTAssertTrue(app.buttons["overview.program"].waitForExistence(timeout: 10))
        capture("Product - overview", app: app)

        app.tabBars.buttons["You"].tap()
        let setup = app.buttons["settings.setup"]
        scrollTo(setup, in: app)
        setup.tap()
        app.buttons["setup.customer"].tap()
        app.tabBars.buttons["Search"].tap()
        let search = app.textFields["search.query"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("corner\n")
        let tile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "search.live-")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        capture("Product - found by a customer", app: app)
        tile.tap()
        let add = app.buttons["detail.join"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        scrollTo(add, in: app)
        add.tap()
        let stamp = app.buttons["detail.simulateVisit"]
        XCTAssertTrue(stamp.waitForExistence(timeout: 10))
        for number in 1...11 where stamp.exists {
            scrollTo(stamp, in: app)
            stamp.tap()
            if number == 6 { capture("Product - six stamps", app: app) }
        }
        XCTAssertTrue(app.buttons["detail.claim"].waitForExistence(timeout: 10))
        capture("Product - full", app: app)
        app.tabBars.buttons["Home"].tap()
        capture("Product - home", app: app)
    }

    func testFirstTimeSetupCreatesBusiness() {
        let app = launchBusiness(extra: ["-signed-in-business"])
        publishFirstCard(business: "Norema Cafe", in: app)
        let publish = app.buttons["card.publish"]
        // Picking what the business is gives a finished card, and every choice fits under it without scrolling.
        pickReadyCard("Cafe", group: "Coffee", in: app)
        XCTAssertTrue(publish.isEnabled)
        app.buttons["card.tab.look"].tap()
        XCTAssertTrue(app.buttons["card.look.slopes"].isSelected)
        let card = app.descendants(matching: .any)["card.preview"].firstMatch
        for look in ["slopes", "waves", "cutOut", "bigStamp", "print", "stripes", "checks", "bigName"] {
            app.buttons["card.look.\(look)"].tap()
            XCTAssertTrue(app.buttons["card.look.\(look)"].isSelected)
            capture("Maker - look \(look)", app: app)
        }
        app.buttons["card.look.cutOut"].tap()
        for (tab, lowest) in [("look", "card.look.bigName"), ("pictures", "card.picture.logo"), ("color", "card.palette.Ink"), ("stamp", "card.punch.leaf"),
                              ("lettering", "card.typeface.monospaced")] {
            app.buttons["card.tab.\(tab)"].tap()
            let last = app.buttons[lowest]
            XCTAssertTrue(last.isHittable, "\(tab) fits without scrolling")
            XCTAssertLessThan(last.frame.maxY, app.tabBars.firstMatch.frame.minY + 1)
            XCTAssertLessThan(card.frame.maxY, app.buttons["card.tab.look"].frame.minY + 1, "The card stays above the choices")
            capture("Maker - tab \(tab)", app: app)
        }
        app.buttons["card.tab.color"].tap()
        app.buttons["card.palette.Red"].tap()
        for mood in ["Light", "Bright"] {
            app.buttons[mood].tap()
            capture("Maker - \(mood)", app: app)
        }
        app.buttons["card.addStamp"].tap()
        app.buttons["card.tab.reward"].tap()
        app.textFields["card.reward"].tap()
        capture("Maker - typing", app: app)
        app.textFields["card.reward"].typeText("\n")
        confirmPublish(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["card.feedback"].firstMatch.waitForExistence(timeout: 10))
        app.tabBars.buttons["Overview"].tap()
        XCTAssertTrue(app.buttons["overview.program"].waitForExistence(timeout: 10))
        capture("Maker - overview", app: app)

        // The same card, found by a customer.
        app.tabBars.buttons["You"].tap()
        let setup = app.buttons["settings.setup"]
        scrollTo(setup, in: app)
        setup.tap()
        app.buttons["setup.customer"].tap()
        app.tabBars.buttons["Search"].tap()
        let search = app.textFields["search.query"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("norema\n")
        let tile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "search.live-")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        XCTAssertTrue(tile.label.contains("Norema Cafe"))
        capture("Customer - found", app: app)
        tile.tap()
        let add = app.buttons["detail.join"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        capture("Customer - its page", app: app)
        scrollTo(add, in: app)
        add.tap()
        XCTAssertTrue(add.waitForNonExistence(timeout: 10))
        // The dev app has demo stamps, all the way to using the reward.
        let stamp = app.buttons["detail.simulateVisit"]
        XCTAssertTrue(stamp.waitForExistence(timeout: 10))
        for _ in 0..<10 where stamp.exists {
            scrollTo(stamp, in: app)
            stamp.tap()
        }
        let claim = app.buttons["detail.claim"]
        XCTAssertTrue(claim.waitForExistence(timeout: 10))
        capture("Customer - full card", app: app)
        app.tabBars.buttons["Home"].tap()
        let added = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "card.live-")).firstMatch
        scrollTo(added, in: app)
        XCTAssertTrue(added.exists)
        capture("Customer - on Home", app: app)
    }

    func testBugButtonOpensPrefilledReport() {
        let app = launchSample()
        let bug = app.buttons["bug.report"].firstMatch
        XCTAssertTrue(bug.waitForExistence(timeout: 10))
        bug.tap()
        XCTAssertTrue(app.textFields["bug.title"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bug.continue"].isEnabled)
        app.textFields["bug.title"].tap()
        app.textFields["bug.title"].typeText("Sample issue")
        XCTAssertTrue(app.buttons["bug.continue"].isEnabled)
        app.buttons["Cancel"].tap()
    }

    func testSwitchingExperiencesPreservesBothDataSetsAcrossRelaunch() {
        let app = launchSample()
        let enrolled = app.descendants(matching: .any)["overview.metric.enrolled"].label
        app.tabBars.buttons["You"].tap()
        let setup = app.buttons["settings.setup"]
        scrollTo(setup, in: app)
        setup.tap()
        app.buttons["setup.customer"].tap()
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: 10))
        let card = app.buttons["card.cloud-city"]
        scrollTo(card, in: app)
        card.tap()
        let progress = app.descendants(matching: .any)["card.progress"]
        XCTAssertEqual(progress.label, "6 of 6 stamps")
        app.buttons["Card options"].tap()
        app.buttons["Favorite"].tap()
        app.buttons["Card options"].tap()
        app.buttons["detail.queueStamp"].tap()
        XCTAssertEqual(app.staticTexts["detail.pendingStamps"].label, "1 stamp queued")
        app.buttons["detail.claim"].tap()
        app.alerts.buttons["Claim reward"].tap()
        let celebration = app.buttons["celebration.continue"]
        XCTAssertTrue(celebration.waitForExistence(timeout: 10))
        celebration.tap()
        XCTAssertTrue(app.staticTexts["coupon.title"].waitForExistence(timeout: 10))
        app.buttons["coupon.use"].tap()
        app.alerts.buttons["Pretend to scan"].tap()
        XCTAssertTrue(app.staticTexts["coupon.status"].label.hasPrefix("Used "))
        app.buttons["Done"].tap()
        XCTAssertEqual(progress.label, "1 of 6 stamps")
        app.tabBars.buttons["You"].tap()
        let customerSetup = app.buttons["settings.setup"]
        scrollTo(customerSetup, in: app)
        customerSetup.tap()
        app.buttons["setup.business"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["overview.metric.enrolled"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Norema Cafe"].exists)
        XCTAssertEqual(app.descendants(matching: .any)["overview.metric.enrolled"].label, enrolled)
        app.terminate()
        app.launchArguments = ["-ui-testing"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["overview.metric.enrolled"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.descendants(matching: .any)["overview.metric.enrolled"].label, enrolled)
        app.tabBars.buttons["You"].tap()
        scrollTo(setup, in: app)
        setup.tap()
        app.buttons["setup.customer"].tap()
        XCTAssertTrue(app.buttons["home.collection"].waitForExistence(timeout: 10))
        scrollTo(card, in: app)
        XCTAssertTrue((card.value as? String)?.contains("Favorite") == true)
        card.tap()
        XCTAssertEqual(progress.label, "1 of 6 stamps")
        XCTAssertFalse(app.staticTexts["detail.pendingStamps"].exists)
        app.tabBars.buttons["Rewards"].tap()
        app.buttons["redeemed.used"].tap()
        app.buttons["coupon.cloud-city.stack"].tap()
        XCTAssertTrue(app.staticTexts["coupon.status"].label.hasPrefix("Used "))
        XCTAssertFalse(app.buttons["coupon.use"].exists)
    }

    func testBusinessScreensContrastInLightAndDark() throws {
        let app = launchSample()
        for mode in ["Light", "Dark"] {
            app.tabBars.buttons["You"].tap()
            app.buttons["settings.appearance"].tap()
            app.buttons[mode].tap()
            for tab in ["Overview", "Card", "Business", "You"] {
                app.tabBars.buttons[tab].tap()
                settle()
                capture("Business \(tab) - \(mode)", app: app)
                try audit(app)
            }
        }
    }

    /// Lets appearance cross-fades and tab transitions finish so the audit measures final colors.
    private func settle() {
        let idle = expectation(description: "Transitions finish")
        idle.isInverted = true
        wait(for: [idle], timeout: 1)
    }
}
