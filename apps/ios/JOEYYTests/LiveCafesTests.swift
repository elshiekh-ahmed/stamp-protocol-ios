import XCTest
@testable import JOEYY

/// Real cards from the server (chip taps) show up as the app's own cards, applying only what changed.
@MainActor
final class LiveCafesTests: XCTestCase {
    private var defaults: UserDefaults!
    private let cafe = UUID(uuidString: "EE2026B6-A1F5-4A04-B3D4-22464CF02D8D")!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "LiveCafesTests")
        defaults.removePersistentDomain(forName: "LiveCafesTests")
    }

    private func card(_ stamps: Int, target: Int = 8, rewards: Int = 0) -> LiveCard {
        LiveCard(id: UUID(), cafeId: cafe, cafeName: "Yesake Cafe", stamps: stamps, target: target,
                 rewardsAvailable: rewards, updatedAt: "2026-12-23T00:00:00Z")
    }

    func testARealCardAppearsWithItsStamps() throws {
        let store = LoyaltyStore(defaults: defaults, reset: true)
        store.syncLive([card(2)])
        let place = try XCTUnwrap(Place.catalog.first { $0.name == "Yesake Cafe" })
        XCTAssertTrue(place.isLive)
        XCTAssertEqual(place.requiredPunches, 8)
        XCTAssertEqual(store.membership(for: place)?.stamps, 2)
        XCTAssertTrue(store.activePlaces.contains(place), "Shows on Home")
        XCTAssertEqual(store.membership(for: place)?.currentStampDates.count, 2, "Each stamp has a date")
    }

    func testARealPlaceIsDrawnInTheShapeTheServerSends() throws {
        let store = LoyaltyStore(defaults: defaults, reset: true)
        let old = Data(#"{"id":"\#(UUID())","cafeId":"\#(cafe)","cafeName":"Elm Street Books","stamps":2,"target":8,"rewardsAvailable":0,"updatedAt":"2026-12-23T00:00:00Z"}"#.utf8)
        var card = try JSONDecoder().decode(LiveCard.self, from: old)
        XCTAssertEqual(MerchantTheme.sample(for: card.place).punchShape, .bean, "An older server sends no shape")
        card.punch = .book
        store.syncLive([card])
        // Remembered for the next launch, before the server has answered.
        LiveCafes.load(from: defaults, reset: false)
        let place = try XCTUnwrap(Place.catalog.first { $0.name == "Elm Street Books" })
        XCTAssertEqual(MerchantTheme.sample(for: place).punchShape, .book)
        XCTAssertEqual(place.rewardDescription, "Free reward")
    }

    func testSyncingAgainChangesNothingAndNewStampsAreAdded() throws {
        let store = LoyaltyStore(defaults: defaults, reset: true)
        store.syncLive([card(2)])
        store.syncLive([card(2)])
        let place = try XCTUnwrap(Place.catalog.first { $0.name == "Yesake Cafe" })
        XCTAssertEqual(store.membership(for: place)?.stamps, 2)
        store.syncLive([card(3)])
        XCTAssertEqual(store.membership(for: place)?.stamps, 3)
    }

    func testAFullCardHasItsTicketAndTheServerDecidesWhenItIsUsed() throws {
        let store = LoyaltyStore(defaults: defaults, reset: true)
        store.syncLive([card(8, rewards: 1)])
        store.syncLive([card(8, rewards: 1)])
        let place = try XCTUnwrap(Place.catalog.first { $0.name == "Yesake Cafe" })
        XCTAssertEqual(store.membership(for: place)?.stamps, 8)
        XCTAssertEqual(store.membership(for: place)?.currentStampDates.count, 8, "A full card still shows its dates")
        let ticket = try XCTUnwrap(store.membership(for: place)?.coupons.first)
        XCTAssertEqual(store.membership(for: place)?.coupons.count, 1, "Ready without claiming, and only once")

        store.recordUse(of: ticket.id, at: .now)
        store.syncLive([card(0, rewards: 0)])
        XCTAssertEqual(store.membership(for: place)?.stamps, 0)
        XCTAssertEqual(store.membership(for: place)?.coupons.count, 1)
        XCTAssertNotNil(store.membership(for: place)?.coupons.first?.staffScreenTimeLeft(), "Staff can still see it")
        XCTAssertNil(store.membership(for: place)?.coupons.first?.staffScreenTimeLeft(at: .now.addingTimeInterval(121)))
        store.syncLive([card(1, rewards: 0)])
        XCTAssertEqual(store.membership(for: place)?.stamps, 1)
    }

    func testARewardUsedOnAnotherPhoneGoesAwayWithoutAStaffScreen() throws {
        let store = LoyaltyStore(defaults: defaults, reset: true)
        store.syncLive([card(3, rewards: 2)])
        store.syncLive([card(3, rewards: 1)])
        let place = try XCTUnwrap(Place.catalog.first { $0.name == "Yesake Cafe" })
        let coupons = try XCTUnwrap(store.membership(for: place)?.coupons)
        XCTAssertEqual(coupons.filter { $0.usedAt == nil }.count, 1)
        XCTAssertNil(coupons.first { $0.usedAt != nil }?.staffScreenTimeLeft())
    }

    func testATicketWhoseReplyWasLostWaitsForItsAnswer() throws {
        let store = LoyaltyStore(defaults: defaults, reset: true)
        store.syncLive([card(8, rewards: 1)])
        let place = try XCTUnwrap(Place.catalog.first { $0.name == "Yesake Cafe" })
        let used = card(0, rewards: 0)
        store.syncLive([used], unanswered: used.id)
        XCTAssertNil(store.membership(for: place)?.coupons.first?.usedAt, "The customer still gets the green screen")
        XCTAssertNotNil(store.recordUse(at: used, on: .now))
        store.syncLive([used])
        XCTAssertNotNil(store.membership(for: place)?.coupons.first?.staffScreenTimeLeft())
    }

    func testACardInMemoriesStaysThereUntilANewStamp() throws {
        let store = LoyaltyStore(defaults: defaults, reset: true)
        store.syncLive([card(2)])
        let place = try XCTUnwrap(Place.catalog.first { $0.name == "Yesake Cafe" })
        store.setArchived(true, for: place)
        store.syncLive([card(2)])
        XCTAssertEqual(store.membership(for: place)?.archived, true, "A refresh alone doesn't bring it back")
        store.syncLive([card(3)])
        XCTAssertEqual(store.membership(for: place)?.archived, false, "A new stamp does")
        XCTAssertEqual(store.membership(for: place)?.stamps, 3)
    }

    func testRealCafesAreRememberedAfterARestart() throws {
        let store = LoyaltyStore(defaults: defaults, reset: true)
        store.syncLive([card(4)])
        let reopened = LoyaltyStore(defaults: defaults)
        let place = try XCTUnwrap(Place.catalog.first { $0.name == "Yesake Cafe" })
        XCTAssertEqual(reopened.membership(for: place)?.stamps, 4)
    }

    func testHomeIsMostRecentlyUsedFirstUntilYouDragYourOwnOrder() throws {
        let store = LoyaltyStore(defaults: defaults, reset: true)
        let samples = Place.samples
        // The demo cards were all last used at the same moment, so they keep their order.
        XCTAssertEqual(store.ordered(store.activePlaces, in: .home).map(\.id), samples.map(\.id))
        // A new stamp at the last cafe moves it to the front.
        try store.addStamp(to: samples[2])
        XCTAssertEqual(store.ordered(store.activePlaces, in: .home).first?.id, samples[2].id)
        // A real tap counts as using it too.
        store.syncLive([card(1)])
        XCTAssertEqual(store.ordered(store.activePlaces, in: .home).first?.name, "Yesake Cafe")
        // Once you drag a card, your own order wins.
        try store.moveCard(samples[1].id, to: store.ordered(store.activePlaces, in: .home)[0].id, in: .home)
        XCTAssertEqual(store.ordered(store.activePlaces, in: .home).first?.id, samples[1].id)
    }

    func testRewardNamesReadAsOffers() {
        XCTAssertEqual("Espresso".asFreeReward, "Free espresso")
        XCTAssertEqual("Brewed coffee".asFreeReward, "Free brewed coffee")
        XCTAssertEqual("10% off one book".asFreeReward, "10% off one book")
        XCTAssertEqual("Free pastry".asFreeReward, "Free pastry")
        XCTAssertEqual("Espresso".rewardProgress(left: 3), "3 more to a free espresso")
        XCTAssertEqual("Free medium coffee".rewardProgress(left: 10), "10 more to a free medium coffee")
        XCTAssertEqual("Free medium coffee".rewardProgress(left: 0), "Your free medium coffee is ready")
        XCTAssertEqual("10% off one book".rewardProgress(left: 2), "2 more to 10% off one book")
        XCTAssertEqual("10% off one book".rewardProgress(left: 0), "Your reward is ready")
    }
}
