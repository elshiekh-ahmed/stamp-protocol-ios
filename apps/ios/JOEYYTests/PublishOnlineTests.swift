import XCTest
@testable import JOEYY

/// Publishing a business's card on the server, and finding it again as a customer.
@MainActor
final class PublishOnlineTests: XCTestCase {
    private var file: URL!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        defaults = UserDefaults(suiteName: "PublishOnlineTests")
        defaults.removePersistentDomain(forName: "PublishOnlineTests")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: file)
        PublishedPlaces.load(from: defaults, reset: true)
        super.tearDown()
    }

    /// The server, with switches for what can go wrong.
    private actor Server: BusinessAPI {
        var saved: OnlineBusiness?
        var program: PublishedPlace.Program?
        var refuses = false

        init(saved: OnlineBusiness? = nil) { self.saved = saved }
        func refuse(_ value: Bool) { refuses = value }
        func business(token: String) -> OnlineBusiness? { saved }
        func saveBusiness(name: String, location: String, token: String) -> OnlineBusiness {
            let business = OnlineBusiness(id: saved?.id ?? UUID(), name: name, location: location)
            saved = business
            return business
        }
        func publish(_ program: PublishedPlace.Program, token: String) throws {
            if refuses { throw AuthError.network }
            self.program = program
        }
        func places(matching query: String) -> [PublishedPlace] {
            guard let saved, let program else { return [] }
            return [PublishedPlace(id: saved.id, name: saved.name, location: saved.location, program: program)]
        }
    }

    private func draft() -> ProgramDraft {
        var draft = ProgramDraft.starter
        BusinessKind.all.first { $0.name == "Bookshop" }!.apply(to: &draft)
        draft.design.theme.cardMood = .light
        draft.design.theme.typeface = .serif
        return draft
    }

    func testAPublishedCardIsFoundExactlyAsItWasDesigned() async throws {
        let store = PartnerStore(fileURL: file), server = Server()
        try store.saveBusiness(name: "Elm Street Books", location: "Fremont, Seattle", logoPNG: nil)
        XCTAssertTrue(store.isBehindOnline)
        try await store.publishOnline(draft(), api: server, token: "t")
        XCTAssertFalse(store.isBehindOnline)
        XCTAssertEqual(store.currentProgram?.version, 1)
        XCTAssertFalse(PartnerStore(fileURL: file).isBehindOnline, "Remembered for the next launch")

        // As a customer: through JSON, like the real server.
        let data = try JSONEncoder().encode(await server.places(matching: "elm"))
        let found = try XCTUnwrap(JSONDecoder().decode([PublishedPlace].self, from: data).first)
        XCTAssertEqual(found.place.name, "Elm Street Books")
        XCTAssertEqual(found.place.rewardDescription, "Paperback")
        XCTAssertEqual(MerchantTheme.sample(for: found.place), draft().design.theme)

        // Added, it's on Home now and after the next launch, and follows the business's changes.
        let cards = LoyaltyStore(defaults: defaults, reset: true)
        cards.join(found)
        XCTAssertTrue(cards.activePlaces.contains(found.place))
        let again = LoyaltyStore(defaults: defaults)
        XCTAssertNil(again.storageError)
        XCTAssertTrue(again.activePlaces.contains(found.place))
        try store.saveBusiness(name: "Elm Books", location: "Fremont, Seattle", logoPNG: nil)
        XCTAssertTrue(store.isBehindOnline)
        try await store.updateOnline(api: server, token: "t")
        again.updatePublished(await server.places(matching: "elm"))
        XCTAssertTrue(again.activePlaces.contains { $0.name == "Elm Books" })
    }

    func testAFailedPublishKeepsThePhoneAndTheServerInStep() async throws {
        let store = PartnerStore(fileURL: file), server = Server()
        try store.saveBusiness(name: "Elm Street Books", location: "", logoPNG: nil)
        await server.refuse(true)
        do {
            try await store.publishOnline(draft(), api: server, token: "t")
            XCTFail("Should have failed")
        } catch { XCTAssertEqual(error as? AuthError, .network) }
        XCTAssertNil(store.currentProgram, "Nothing is called live when customers can't find it")
        XCTAssertTrue(store.isBehindOnline)
        // The name got there, but trying again isn't mistaken for another business.
        await server.refuse(false)
        try await store.publishOnline(draft(), api: server, token: "t")
        XCTAssertFalse(store.isBehindOnline)
    }

    func testABusinessTheAccountAlreadyHasIsNotReplacedWithoutAsking() async throws {
        let store = PartnerStore(fileURL: file)
        let other = OnlineBusiness(id: UUID(), name: "Yemo tavern", location: "Belltown")
        let server = Server(saved: other)
        try store.saveBusiness(name: "Elm Street Books", location: "", logoPNG: nil)
        do {
            try await store.publishOnline(draft(), api: server, token: "t")
            XCTFail("Should have asked")
        } catch { XCTAssertEqual(error as? PartnerError, .accountHasBusiness("Yemo tavern")) }
        let untouched = await server.saved
        XCTAssertEqual(untouched, other)
        try await store.publishOnline(draft(), api: server, token: "t", replacing: true)
        XCTAssertFalse(store.isBehindOnline)
    }

    func testACardPublishedOnlyOnThisPhoneCanStillBeSent() async throws {
        let store = PartnerStore(fileURL: file), server = Server()
        try store.saveBusiness(name: "Elm Street Books", location: "", logoPNG: nil)
        try store.publish(draft())
        XCTAssertTrue(store.isBehindOnline)
        let version = try await store.publishOnline(draft(), api: server, token: "t")
        XCTAssertNil(version)
        XCTAssertEqual(store.versionsNewestFirst.count, 1)
        XCTAssertFalse(store.isBehindOnline)
    }

    func testTheDevAppCanFillACreatedCardAndALoweredGoalKeepsItReadable() throws {
        func published(_ target: Int) -> PublishedPlace {
            PublishedPlace(id: id, name: "Elm Street Books", location: "",
                           program: .init(requiredPunches: target, rewardDescription: "Paperback", theme: .init(draft().design.theme)))
        }
        let id = UUID(), cards = LoyaltyStore(defaults: defaults, reset: true)
        cards.join(published(6))
        XCTAssertFalse(published(6).place.isLive, "Demo stamps, not a stand")
        for _ in 0..<5 { try cards.addStamp(to: published(6).place) }
        cards.updatePublished([published(4)])
        XCTAssertEqual(cards.membership(for: published(4).place)?.stamps, 4)
        let again = LoyaltyStore(defaults: defaults)
        XCTAssertNil(again.storageError)
        try again.claimReward(at: published(4).place)
        try again.addStamp(to: published(4).place)
        XCTAssertEqual(again.membership(for: published(4).place)?.currentStampDates.count, 1)
    }

    func testTheSampleIsNeverSentAndNewerSettingsAreStillShown() throws {
        let store = PartnerStore(fileURL: file)
        store.loadNoremaSample()
        XCTAssertFalse(store.isBehindOnline)
        let json = ##"{"id":"\##(UUID())","name":"New","location":"","program":{"requiredPunches":40,"rewardDescription":"Tea","theme":{"lightPaper":"#FF8A4C","lightInk":"#2A1006","darkPaper":"#7A2E14","darkInk":"#FFE3D1","typeface":"wobbly","artwork":"rail","allowsMotion":true,"punch":"surfboard","look":"steps","mood":"gloomy","coverKey":null}}}"##
        let place = try JSONDecoder().decode(PublishedPlace.self, from: Data(json.utf8)).place
        XCTAssertEqual(place.requiredPunches, 12)
        let theme = MerchantTheme.sample(for: place)
        XCTAssertEqual(theme.punchShape, .bean)
        XCTAssertEqual(theme.cardLook, .slopes)
    }
}
