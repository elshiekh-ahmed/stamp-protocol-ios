import SwiftUI
import XCTest
@testable import JOEYY

@MainActor
final class BusinessStoreTests: XCTestCase {
    private var fileURL: URL!
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUp() async throws {
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("JOEYYBusinessTests-\(UUID().uuidString).json")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: fileURL)
        fileURL = nil
    }

    private func makeStore() -> PartnerStore {
        let fixed = now
        return PartnerStore(fileURL: fileURL, now: { fixed })
    }

    private func validDraft(punches: Int = 10, reward: String = "One handcrafted drink") -> ProgramDraft {
        var draft = ProgramDraft.starter
        draft.requiredPunches = punches
        draft.rewardDescription = reward
        return draft
    }

    func testStartsEmptyWithoutSavedData() {
        let store = makeStore()
        XCTAssertNil(store.business)
        XCTAssertNil(store.currentProgram)
        XCTAssertEqual(store.summary(for: .all), .zero)
    }

    func testSaveBusinessCreatesThenUpdatesTheSameRecord() throws {
        let store = makeStore()
        let created = try store.saveBusiness(name: "  Norema Cafe ", location: "Capitol Hill, Seattle, WA", logoPNG: nil)
        XCTAssertEqual(created.name, "Norema Cafe")
        XCTAssertEqual(created.ownerSubject, PartnerStore.localOwnerSubject)
        XCTAssertNil(created.currentProgramVersionID)

        let logo = Data([1, 2, 3])
        let updated = try store.saveBusiness(name: "Norema Coffee", location: "", logoPNG: logo)
        XCTAssertEqual(updated.id, created.id)
        XCTAssertEqual(updated.name, "Norema Coffee")
        XCTAssertEqual(updated.logoPNG, logo)
    }

    func testSaveBusinessValidatesInput() {
        let store = makeStore()
        XCTAssertThrowsError(try store.saveBusiness(name: "   ", location: "", logoPNG: nil)) {
            XCTAssertEqual($0 as? PartnerError, .missingName)
        }
        let longName = String(repeating: "a", count: Business.nameLimit + 1)
        XCTAssertThrowsError(try store.saveBusiness(name: longName, location: "", logoPNG: nil)) {
            XCTAssertEqual($0 as? PartnerError, .nameTooLong)
        }
        XCTAssertNil(store.business)
    }

    func testPublishRequiresBusinessAndValidRules() throws {
        let store = makeStore()
        XCTAssertThrowsError(try store.publish(validDraft())) {
            XCTAssertEqual($0 as? PartnerError, .missingBusiness)
        }
        try store.saveBusiness(name: "Norema Cafe", location: "", logoPNG: nil)
        XCTAssertThrowsError(try store.publish(validDraft(punches: 2))) {
            XCTAssertEqual($0 as? PartnerError, .invalidPunches)
        }
        XCTAssertThrowsError(try store.publish(validDraft(punches: 13))) {
            XCTAssertEqual($0 as? PartnerError, .invalidPunches)
        }
        XCTAssertThrowsError(try store.publish(validDraft(reward: "  "))) {
            XCTAssertEqual($0 as? PartnerError, .missingReward)
        }
        var unreadable = validDraft()
        unreadable.design.theme.lightInk = unreadable.design.theme.lightPaper
        XCTAssertThrowsError(try store.publish(unreadable)) {
            XCTAssertEqual($0 as? PartnerError, .invalidTheme)
        }
        XCTAssertTrue(store.versionsNewestFirst.isEmpty)
    }

    func testPublishingCreatesImmutableVersionsAndExistingCardsKeepTheirRules() throws {
        let store = makeStore()
        store.loadNoremaSample()
        let original = try XCTUnwrap(store.currentProgram)
        XCTAssertEqual(original.version, 1)
        XCTAssertEqual(original.requiredPunches, 10)
        let usageBefore = store.usage(of: original)
        XCTAssertEqual(usageBefore.status, .live)
        XCTAssertGreaterThan(usageBefore.inProgress, 0)
        XCTAssertGreaterThan(usageBefore.completed, 0)
        XCTAssertEqual(store.cardsFinishingOlderVersions, 0)
        let impact = store.publishImpact()
        XCTAssertEqual(impact.keepRules + impact.switchToNew, usageBefore.inProgress)
        XCTAssertGreaterThan(impact.keepRules, 0)
        XCTAssertGreaterThan(impact.switchToNew, 0, "Sample data includes customers who added the card before their first stamp")
        let startedCards = store.state.cards.filter { $0.status == .active && $0.punches > 0 }

        var draft = ProgramDraft(version: original)
        XCTAssertThrowsError(try store.publish(draft)) {
            XCTAssertEqual($0 as? PartnerError, .unchangedProgram)
        }

        draft.requiredPunches = 8
        draft.rewardDescription = "  Any pastry  "
        let second = try store.publish(draft)
        XCTAssertEqual(second.version, 2)
        XCTAssertEqual(second.requiredPunches, 8)
        XCTAssertEqual(second.rewardDescription, "Any pastry")
        XCTAssertEqual(second.publishedAt, now)
        XCTAssertEqual(store.currentProgram, second)
        XCTAssertEqual(store.versionsNewestFirst.map(\.version), [2, 1])
        XCTAssertEqual(store.versionsNewestFirst.last, original, "Published versions are never edited")

        // Cards with punches keep version 1; cards with no punches move to version 2.
        let usageAfter = store.usage(of: original)
        XCTAssertEqual(usageAfter.status, .finishing)
        XCTAssertEqual(usageAfter.inProgress, impact.keepRules)
        XCTAssertEqual(usageAfter.completed, usageBefore.completed)
        XCTAssertEqual(store.cardsFinishingOlderVersions, impact.keepRules)
        XCTAssertEqual(
            store.usage(of: second),
            VersionUsage(status: .live, inProgress: impact.switchToNew, completed: 0)
        )
        for card in startedCards {
            XCTAssertEqual(store.state.cards.first { $0.id == card.id }?.programVersionID, original.id)
        }
        XCTAssertTrue(store.state.cards.filter { $0.status == .active && $0.punches == 0 }
            .allSatisfy { $0.programVersionID == second.id })

        // Publishing again moves the unstarted cards on; an older version with none left is retired.
        draft.requiredPunches = 6
        let third = try store.publish(draft)
        XCTAssertEqual(store.usage(of: second).status, .retired)
        XCTAssertEqual(store.usage(of: original).status, .finishing)
        XCTAssertEqual(store.usage(of: third), VersionUsage(status: .live, inProgress: impact.switchToNew, completed: 0))
    }

    func testLocationIsValidatedAndFormatted() throws {
        let store = makeStore()
        let tooLong = String(repeating: "a", count: Business.locationLimit + 1)
        XCTAssertThrowsError(try store.saveBusiness(name: "Norema Cafe", location: tooLong, logoPNG: nil)) {
            XCTAssertEqual($0 as? PartnerError, .locationTooLong)
        }
        let city = LocationSuggestion(title: "Seattle", subtitle: "WA, United States")
        XCTAssertEqual(city.formatted, "Seattle, WA, United States")
        XCTAssertEqual(LocationSuggestion(title: "Seattle", subtitle: "").formatted, "Seattle")
        let saved = try store.saveBusiness(name: "Norema Cafe", location: city.formatted, logoPNG: nil)
        XCTAssertEqual(saved.location, "Seattle, WA, United States")
    }

    func testDashboardCountsUseHalfOpenRangesAndUniqueCustomers() throws {
        let store = makeStore()
        store.loadNoremaSample()
        let state = store.state
        let start = now.addingTimeInterval(-30 * 86_400)

        let summary = store.summary(from: start, to: now)
        XCTAssertEqual(summary.enrolledCardholders, Set(state.cards.map(\.customerID)).count)
        XCTAssertEqual(summary.enrolledCardholders, SampleData.customerCount)
        XCTAssertEqual(summary.punches, state.punches.filter { $0.occurredAt >= start && $0.occurredAt < now }.count)
        XCTAssertEqual(summary.rewardsEarned, state.rewards.filter { $0.earnedAt >= start && $0.earnedAt < now }.count)
        XCTAssertEqual(
            summary.rewardsRedeemed,
            state.rewards.filter { reward in
                guard let redeemedAt = reward.redeemedAt else { return false }
                return redeemedAt >= start && redeemedAt < now
            }.count
        )

        let firstPunch = try XCTUnwrap(state.punches.first)
        XCTAssertEqual(store.summary(from: firstPunch.occurredAt, to: firstPunch.occurredAt).punches, 0)
        XCTAssertGreaterThanOrEqual(store.summary(from: firstPunch.occurredAt, to: now).punches, 1)

        let all = store.summary(for: .all)
        XCTAssertEqual(all.punches, state.punches.count)
        XCTAssertEqual(all.rewardsEarned, state.rewards.count)
        XCTAssertLessThanOrEqual(all.rewardsRedeemed, all.rewardsEarned)
        XCTAssertGreaterThan(all.rewardsRedeemed, 0)
    }

    func testSampleDataIsInternallyConsistent() throws {
        let data = SampleData.norema(now: now, logoPNG: nil)
        XCTAssertEqual(data, SampleData.norema(now: now, logoPNG: nil), "Sample data is deterministic")
        let version = try XCTUnwrap(data.versions.first)
        for card in data.cards {
            let cardPunches = data.punches.filter { $0.cardID == card.id }.count
            XCTAssertEqual(card.punches, cardPunches)
            XCTAssertLessThanOrEqual(card.punches, version.requiredPunches)
            XCTAssertEqual(card.status == .completed, card.punches == version.requiredPunches)
            XCTAssertLessThan(card.createdAt, now)
        }
        XCTAssertEqual(data.rewards.count, data.cards.filter { $0.status == .completed }.count)
        XCTAssertEqual(Set(data.punches.map(\.eventID)).count, data.punches.count, "Event IDs are unique")
        for reward in data.rewards {
            XCTAssertLessThan(reward.earnedAt, now)
            if let redeemedAt = reward.redeemedAt {
                XCTAssertGreaterThan(redeemedAt, reward.earnedAt)
                XCTAssertLessThan(redeemedAt, now)
            }
        }
        XCTAssertTrue(data.punches.allSatisfy { $0.occurredAt < now })
    }

    func testSampleCardsRollOverOnlyWhenTheNextStampArrives() throws {
        let data = SampleData.norema(now: now, logoPNG: nil)
        let byCustomer = Dictionary(grouping: data.cards, by: \.customerID)
        for (_, cards) in byCustomer {
            let ordered = cards.sorted { $0.createdAt < $1.createdAt }
            // Every card except the newest is full; a full card is never followed by an empty one.
            XCTAssertTrue(ordered.dropLast().allSatisfy { $0.status == .completed })
            if ordered.count > 1 { XCTAssertGreaterThan(try XCTUnwrap(ordered.last).punches, 0) }
            for (full, next) in zip(ordered, ordered.dropFirst()) {
                let lastPunch = data.punches.filter { $0.cardID == full.id }.map(\.occurredAt).max()
                let firstPunch = data.punches.filter { $0.cardID == next.id }.map(\.occurredAt).min()
                XCTAssertEqual(next.createdAt, firstPunch, "The next card is created by its first stamp")
                XCTAssertLessThan(try XCTUnwrap(lastPunch), try XCTUnwrap(firstPunch))
            }
        }
    }

    func testRewardsWaitingCountsUnredeemedRewardsAndStacking() throws {
        let store = makeStore()
        XCTAssertEqual(store.rewardsWaiting, 0)
        store.loadNoremaSample()
        let waiting = store.state.rewards.filter { $0.redeemedAt == nil }
        XCTAssertEqual(store.rewardsWaiting, waiting.count)
        XCTAssertGreaterThan(store.rewardsWaiting, 0)
        let owners = Dictionary(uniqueKeysWithValues: store.state.cards.map { ($0.id, $0.customerID) })
        let stacked = Dictionary(grouping: waiting, by: { owners[$0.cardID] }).values.filter { $0.count > 1 }.count
        XCTAssertEqual(store.customersWithStackedRewards, stacked)
        store.startOver()
        XCTAssertEqual(store.rewardsWaiting, 0)
        XCTAssertEqual(store.customersWithStackedRewards, 0)
    }

    func testDataPersistsAcrossLaunches() throws {
        let store = makeStore()
        try store.saveBusiness(name: "Norema Cafe", location: "Seattle, WA, United States", logoPNG: nil)
        let version = try store.publish(validDraft())

        let reopened = makeStore()
        XCTAssertEqual(reopened.business?.name, "Norema Cafe")
        XCTAssertEqual(reopened.currentProgram, version)
        XCTAssertNil(reopened.storageError)

        reopened.startOver()
        XCTAssertNil(makeStore().business)
    }

    func testUnreadableSavedDataReportsError() throws {
        try Data("not json".utf8).write(to: fileURL)
        let store = makeStore()
        XCTAssertNil(store.business)
        XCTAssertNotNil(store.storageError)
        store.loadNoremaSample()
        XCTAssertNil(store.storageError)
        XCTAssertEqual(store.business?.name, "Norema Cafe")
    }

    func testEveryPalettePassesTheCustomerAppsContrastCheck() throws {
        for palette in CardPalette.all {
            var theme = CardDesign.starter.theme
            palette.apply(to: &theme)
            XCTAssertNoThrow(try theme.validate(), palette.name)
            XCTAssertTrue(palette.matches(theme))
        }
        XCTAssertTrue(CardPalette.all.contains { $0.matches(CardDesign.starter.theme) })
        XCTAssertEqual(Set(CardPalette.all.map(\.name)).count, CardPalette.all.count)
    }

    func testPreviewPlaceUsesTheDraftsRules() throws {
        let store = makeStore()
        let business = try store.saveBusiness(name: "Norema Cafe", location: "Seattle, WA", logoPNG: nil)
        let place = Place.businessPreview(name: business.name, location: business.location, requiredPunches: 8, reward: "Latte")
        XCTAssertEqual(place.name, "Norema Cafe")
        XCTAssertEqual(place.requiredPunches, 8)
        XCTAssertEqual(place.rewardDescription, "Latte")
        XCTAssertEqual(Place.businessPreview(name: "", location: "", requiredPunches: 40, reward: "").requiredPunches, 12)
        XCTAssertEqual(ProgramDraft.punchRange, Place.punchRange)
    }

    func testDesignChangesAloneCreateANewVersion() throws {
        let store = makeStore()
        store.loadNoremaSample()
        let original = try XCTUnwrap(store.currentProgram)
        var draft = ProgramDraft(version: original)
        draft.design.theme.typeface = .rounded
        draft.design.theme.artwork = .rail
        CardPalette.all[1].apply(to: &draft.design.theme)
        let second = try store.publish(draft)
        XCTAssertEqual(second.design.theme.typeface, .rounded)
        XCTAssertEqual(second.design.theme.artwork, .rail)
        XCTAssertEqual(second.requiredPunches, original.requiredPunches)
        XCTAssertEqual(store.versionsNewestFirst.last?.design, original.design)
    }

    func testBugReportURLIncludesDiagnosticsAndEncodesText() throws {
        let diagnostics = BugReport.Diagnostics(
            appVersion: "0.1.0", build: "7", device: "iPhone16,1", system: "iOS 18.5",
            screen: "Card designer", appearance: "System / Orange", reportedAt: now
        )
        let body = BugReport.body(
            whatHappened: "Publish & preview disagree", expected: "", steps: "1. Open Card\n2. Tap +",
            diagnostics: diagnostics
        )
        XCTAssertTrue(body.contains("| Screen | Card designer |"))
        XCTAssertTrue(body.contains("| App | JOEYY 0.1.0 (7), business side |"))
        XCTAssertTrue(body.contains("_Not provided_"))

        let url = try XCTUnwrap(BugReport.issueURL(title: " Stepper + wallet? ", body: body))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "github.com")
        XCTAssertEqual(components.path, "/\(BugReport.repository)/issues/new")
        XCTAssertFalse(url.absoluteString.contains("+"), "Plus signs are percent-encoded")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["title"], "Stepper + wallet?")
        XCTAssertEqual(items["body"], body)
        XCTAssertEqual(items["labels"], "bug")
    }

    func testLooksAndMoodsAreSavedAndOlderCardsStayTheSame() throws {
        var theme = CardDesign.starter.theme
        XCTAssertEqual(theme.cardLook, .slopes)
        XCTAssertEqual(theme.cardMood, .dark)
        theme.cardLook = .slopes
        theme.cardMood = .dark
        XCTAssertEqual(theme, CardDesign.starter.theme, "Picking what a card already has isn't a change")
        var stones = theme
        stones.artwork = .stone
        XCTAssertNil(stones.cardLook)
        for look in CardLook.allCases {
            for mood in CardMood.allCases {
                theme.cardLook = look
                theme.cardMood = mood
                let saved = try JSONDecoder().decode(MerchantTheme.self, from: JSONEncoder().encode(theme))
                XCTAssertEqual(saved.cardLook, look)
                XCTAssertEqual(saved.cardMood, mood)
            }
        }
        theme.cardLook = .print
        let newer = String(decoding: try JSONEncoder().encode(theme), as: UTF8.self)
            .replacingOccurrences(of: "\"print\"", with: "\"hologram\"").replacingOccurrences(of: "\"bright\"", with: "\"neon\"")
        let read = try JSONDecoder().decode(MerchantTheme.self, from: Data(newer.utf8))
        XCTAssertNil(read.drawnLook, "Falls back to the original cut paper")
        XCTAssertEqual(read.cardMood, .dark)
    }

    func testTextIsReadableOnEveryColorAndMood() {
        func luminance(_ color: Color) -> Double {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil)
            let linear = [red, green, blue].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        }
        func contrast(_ first: Color, _ second: Color) -> Double {
            let values = [luminance(first), luminance(second)].sorted()
            return (values[1] + 0.05) / (values[0] + 0.05)
        }
        for palette in CardPalette.all {
            var theme = CardDesign.starter.theme
            palette.apply(to: &theme)
            XCTAssertGreaterThanOrEqual(contrast(PaperCard.ink, theme.solid), 4.5, "Name on \(palette.name)")
            for mood in CardMood.allCases {
                theme.cardMood = mood
                XCTAssertGreaterThanOrEqual(contrast(theme.trayInk, theme.trayPaper), 4.5, "Product card in \(palette.name) \(mood)")
                XCTAssertGreaterThanOrEqual(contrast(theme.panelInk, theme.panel), 4.5, "Text on \(palette.name) \(mood)")
                XCTAssertGreaterThanOrEqual(contrast(theme.rewardInk, theme.panel), 4.5, "Reward on \(palette.name) \(mood)")
                XCTAssertGreaterThanOrEqual(contrast(theme.stampInk, theme.panel), 2, "Stamps on \(palette.name) \(mood)")
            }
        }
    }

    func testEveryKindOfBusinessStartsWithAFinishedCard() throws {
        for kind in ReadyCard.all {
            let draft = kind.draft(from: .starter)
            XCTAssertTrue(CardPalette.all.contains { $0.name == kind.palette && $0.matches(draft.design.theme) }, kind.name)
            XCTAssertEqual(draft.design.theme.punchShape, kind.punch)
            XCTAssertEqual(draft.design.theme.cardLook, kind.look)
            XCTAssertEqual(draft.design.theme.products ?? [], kind.products)
            XCTAssertLessThanOrEqual(kind.products.count, CardProduct.limit)
            if kind.name != "Big name" { XCTAssertNoThrow(try draft.validated(), kind.name) }
        }
    }

    func testAnyBusinessIsAmongTheFirstCardsShown() {
        let card = ReadyCard.all.prefix(6).first { $0.name == "Any business" }
        XCTAssertEqual(card?.products.allSatisfy(\.isForAnyone), true, "It says nothing about what's sold")
    }

    @MainActor func testAnUnpublishedCardSurvivesClosingTheApp() {
        let store = makeStore()
        var setup = BusinessSetup(name: "Kite Repair", card: "Any business")
        setup.drafts["Any business"] = ReadyCard.all.first { $0.name == "Any business" }?.draft(from: .starter)
        store.saveSetup(setup)
        XCTAssertEqual(makeStore().state.setup, setup)
        XCTAssertNil(makeStore().business, "Nothing exists until it's published")
    }

    @MainActor func testUnpublishedChangesToALiveCardSurviveClosingTheApp() throws {
        let store = makeStore()
        try store.saveBusiness(name: "Kite Repair", location: "", logoPNG: nil)
        let live = try store.publish(ReadyCard.all[0].draft(from: .starter))
        var draft = ProgramDraft(version: live)
        draft.rewardDescription = "Two lattes"
        let edit = CardEdit(basedOn: live.id, draft: draft)
        store.saveEdit(edit)
        XCTAssertEqual(makeStore().state.edit, edit)
        XCTAssertEqual(makeStore().currentProgram, live, "Customers still have the published one")
        store.startOver()
        XCTAssertNil(makeStore().state.edit)
    }

    func testALogoStampAsksForALogoUnlessTheShopHasItsOwnShape() {
        func draft(_ name: String) -> ProgramDraft { ReadyCard.all.first { $0.name == name }!.draft(from: .starter) }
        var logo = draft("Your logo")
        XCTAssertTrue(logo.needsLogo(nil))
        XCTAssertFalse(logo.needsLogo(Data([1])))
        logo.useStarForLogo()
        XCTAssertEqual(logo.design.theme.products, [.tokenStar])
        XCTAssertFalse(logo.needsLogo(nil))
        for name in ["Barber", "Florist", "Pet shop", "Spa", "Bookshop", "Lattes"] { XCTAssertFalse(draft(name).needsLogo(nil), name) }
        var mixed = draft("Any business")
        mixed.design.theme.products = [.tokenStar, .tokenLogo]
        mixed.useStarForLogo()
        XCTAssertEqual(mixed.design.theme.products, [.tokenStar], "Never the same stamp twice")
    }

    @MainActor func testGettingStartedFollowsWhatIsReallyDone() throws {
        let store = makeStore()
        try store.saveBusiness(name: "Kite Repair", location: "", logoPNG: nil)
        XCTAssertTrue(StartStep.allCases.allSatisfy { !store.isDone($0) })
        try store.publish(ReadyCard.all[0].draft(from: .starter))
        store.finish(.tryIt)
        XCTAssertEqual(makeStore().business?.doneSteps, ["tryIt"])
        XCTAssertEqual(StartStep.allCases.first { !store.isDone($0) }, .stand)
    }

    func testProductRowsAreEven() {
        // Wide enough for three across, like the opened card.
        let rows = (3...12).map { count in
            Dictionary(grouping: ProductLayout(products: [.latteHeart], count: count, in: CGSize(width: 330, height: 340)).spots, by: \.center.y)
                .sorted { $0.key < $1.key }.map(\.value.count)
        }
        XCTAssertEqual(rows[4], [2, 3, 2])
        XCTAssertEqual(rows[5], [3, 2, 3])
        XCTAssertEqual(rows[7], [2, 3, 3, 2])
        for row in rows { XCTAssertEqual(row, row.reversed()) }
    }

    func testProductCardsFitEveryNumberOfStamps() {
        let room = CGSize(width: 326, height: 330), mixes: [[CardProduct]] = [[.latteHeart], [.bobaMilk, .icedLatte], [.togoRed, .doughnutPink, .latteTulip]]
        for products in mixes {
            for count in ProgramDraft.punchRange {
                let layout = ProductLayout(products: products, count: count, in: room)
                XCTAssertEqual(layout.spots.count, count)
                let cells = layout.spots.map { CGRect(x: $0.center.x - layout.cell.width / 2, y: $0.center.y - layout.cell.height / 2,
                                                      width: layout.cell.width, height: layout.cell.height).insetBy(dx: 0.5, dy: 0.5) }
                for (index, cell) in cells.enumerated() {
                    XCTAssertTrue(CGRect(origin: .zero, size: room).contains(cell), "\(count) stay on the card")
                    XCTAssertFalse(cells.dropFirst(index + 1).contains { $0.intersects(cell) }, "\(count) don't overlap")
                }
                XCTAssertEqual(Set(layout.spots.map(\.product)), Set(products.prefix(count)), "Everything chosen is on the card")
                XCTAssertGreaterThan(layout.cell.width, 44, "\(count) are big enough to recognise")
            }
        }
    }

    @MainActor func testEveryKindOfStampMakesACardThatCanBePublished() throws {
        for kind in StampKind.all {
            var draft = ProgramDraft.starter
            StampKind.set([kind], on: &draft.design)
            draft.rewardDescription = kind.reward
            XCTAssertNoThrow(try draft.validated(), kind.name)
            XCTAssertEqual(StampKind.on(draft.design.theme), [kind], "The picker shows what's on the card")
            XCTAssertNotNil(CardPalette.all.first { $0.name == kind.palette }, kind.name)
            for product in kind.products { XCTAssertNotNil(product.image, product.rawValue) }
        }
        XCTAssertEqual(Set(StampKind.all.map(\.name)).count, StampKind.all.count)
        XCTAssertEqual(StampShelf.allCases.flatMap(\.kinds).map(\.name).sorted(), StampKind.all.map(\.name).sorted(), "Every stamp is on one shelf")
    }

    func testMixingStampsKeepsToFourAndOnePrintedSeal() {
        func kind(_ name: String) -> StampKind { StampKind.all.first { $0.name == name }! }
        var design = ProgramDraft.starter.design
        for names in [["Latte", "Boba"], ["Latte", "Boba", "Cookie"], ["Latte", "Croissant", "Star", "Paw"]] {
            StampKind.set(names.map(kind), on: &design)
            XCTAssertLessThanOrEqual(design.theme.products?.count ?? 0, CardProduct.limit)
            XCTAssertEqual(StampKind.on(design.theme).map(\.name), names)
        }
        XCTAssertTrue(StampKind.clash(kind("Paw"), with: [kind("Scissors")]))
        StampKind.set([kind("Scissors"), kind("Star"), kind("Paw")], on: &design)
        XCTAssertEqual(StampKind.on(design.theme).map(\.name), ["Star", "Paw"], "The newest shape takes the seal")
    }

    @MainActor func testEveryProductOnAReadyCardHasItsPicture() {
        for product in Set(ReadyCard.all.flatMap(\.products)) { XCTAssertNotNil(product.image, product.rawValue) }
    }

    func testPunchShapeIsSavedAndOlderCardsStayBeans() throws {
        var theme = CardDesign.starter.theme
        XCTAssertEqual(theme.punchShape, .bean)
        // Cards saved before the choice existed have no shape, and picking the bean again isn't a change.
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(theme), as: UTF8.self).contains("punch"))
        theme.punchShape = .bean
        XCTAssertEqual(theme, CardDesign.starter.theme)
        theme.punchShape = .book
        XCTAssertNotEqual(theme, CardDesign.starter.theme)
        let saved = String(decoding: try JSONEncoder().encode(theme), as: UTF8.self)
        XCTAssertEqual(try JSONDecoder().decode(MerchantTheme.self, from: Data(saved.utf8)).punchShape, .book)
        let newer = saved.replacingOccurrences(of: "\"book\"", with: "\"surfboard\"")
        XCTAssertEqual(try JSONDecoder().decode(MerchantTheme.self, from: Data(newer.utf8)).punchShape, .bean)
        for shape in PunchShape.allCases {
            let square = CGRect(x: 0, y: 0, width: 40, height: 40)
            XCTAssertTrue(square.contains(shape.body(in: square).boundingRect), "\(shape) fits its square")
        }
    }
}
