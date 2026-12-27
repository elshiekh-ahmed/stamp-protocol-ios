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

    private func card(_ stamps: Int, target: Int = 8) -> LiveCard {
        LiveCard(id: UUID(), cafeId: cafe, cafeName: "Yesake Cafe", stamps: stamps, target: target,
                 rewardsAvailable: 0, updatedAt: "2026-12-23T00:00:00Z")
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

    func testSyncingAgainChangesNothingAndNewStampsAreAdded() throws {
        let store = LoyaltyStore(defaults: defaults, reset: true)
        store.syncLive([card(2)])
        store.syncLive([card(2)])
        let place = try XCTUnwrap(Place.catalog.first { $0.name == "Yesake Cafe" })
        XCTAssertEqual(store.membership(for: place)?.stamps, 2)
        store.syncLive([card(3)])
        XCTAssertEqual(store.membership(for: place)?.stamps, 3)
    }

    func testAClaimedRewardDoesNotComeBackAndTheNextCardStartsFresh() throws {
        let store = LoyaltyStore(defaults: defaults, reset: true)
        store.syncLive([card(8)])
        let place = try XCTUnwrap(Place.catalog.first { $0.name == "Yesake Cafe" })
        XCTAssertEqual(store.membership(for: place)?.stamps, 8)
        _ = try store.claimReward(at: place)
        XCTAssertEqual(store.membership(for: place)?.stamps, 0)
        store.syncLive([card(8)]) // The server still says full until the next tap.
        XCTAssertEqual(store.membership(for: place)?.stamps, 0, "The claimed card stays claimed")
        store.syncLive([card(1)]) // The next tap starts a new card on the server.
        XCTAssertEqual(store.membership(for: place)?.stamps, 1)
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
    }
}
