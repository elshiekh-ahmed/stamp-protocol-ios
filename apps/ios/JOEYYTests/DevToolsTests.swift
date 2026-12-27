import UIKit
import XCTest
@testable import JOEYY

/// JOEYY Dev's test businesses, and the cards customers add from them, against an in-memory dev server.
@MainActor
final class DevToolsTests: XCTestCase {
    private var folder: URL!
    private var suite: String!
    private var defaults: UserDefaults!
    private var server: InMemoryDevCardAPI!
    private var sessions: MemorySecureStore!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("JOEYYDevTools-\(UUID().uuidString)")
        suite = "JOEYYDevTools.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        server = InMemoryDevCardAPI()
        sessions = MemorySecureStore()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    /// The business side as it is after a launch. Calling it again is a relaunch.
    private func launchBusiness() -> (store: PartnerStore, businesses: TestBusinesses) {
        let store = PartnerStore(fileURL: folder.appendingPathComponent("on-phone.json"))
        let businesses = TestBusinesses(
            store: store, api: server, sessions: sessions, directory: folder.appendingPathComponent("businesses")
        )
        return (store, businesses)
    }

    /// The customer side as it is after a launch.
    private func launchCustomer() -> (store: LoyaltyStore, cards: BusinessCards, branding: MerchantBrandingStore) {
        let cards = BusinessCards(api: server, directory: folder.appendingPathComponent("cards"))
        let store = LoyaltyStore(defaults: defaults, addedPlaces: { cards.places })
        let branding = MerchantBrandingStore(
            defaults: defaults, directory: folder.appendingPathComponent("previews"),
            publishedTheme: { cards.theme(for: $0) }
        )
        return (store, cards, branding)
    }

    private func draft(_ reward: String, punches: Int = 5, cover: Data? = nil) -> ProgramDraft {
        var draft = ProgramDraft.starter
        draft.rewardDescription = reward
        draft.requiredPunches = punches
        draft.design.coverJPEG = cover
        CardPalette.all[4].apply(to: &draft.design.theme)
        return draft
    }

    private func picture() throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        return try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
    }

    /// Waits for work that finishes on its own, such as copying a cover.
    private func eventually(_ message: String, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), message)
    }

    private func assertThrows<Failure: Error & Equatable, T>(_ expected: Failure, _ work: () async throws -> T) async {
        do {
            _ = try await work()
            XCTFail("Expected \(expected)")
        } catch {
            XCTAssertEqual(error as? Failure, expected)
        }
    }

    // MARK: Business side

    func testEachBusinessKeepsItsOwnCardAcrossSwitchesAndRelaunch() async throws {
        let (store, businesses) = launchBusiness()
        try await businesses.create(name: "  Luna Cafe ")
        let luna = try XCTUnwrap(businesses.openID)
        XCTAssertEqual(store.business?.id, luna, "The phone uses the server's ID, so the client ID shown is the real one")
        XCTAssertEqual(store.business?.name, "Luna Cafe")
        let published = try await businesses.publish(draft("Latte"))
        XCTAssertEqual(published.version, 1)

        try await businesses.create(name: "Sol Bakery")
        XCTAssertEqual(store.business?.name, "Sol Bakery")
        XCTAssertNil(store.currentProgram)
        try await businesses.publish(draft("Croissant", punches: 7))

        businesses.open(luna)
        XCTAssertEqual(store.currentProgram, published)

        let relaunched = launchBusiness()
        XCTAssertEqual(relaunched.businesses.entries.map(\.name), ["Luna Cafe", "Sol Bakery"])
        XCTAssertEqual(relaunched.businesses.openID, luna)
        XCTAssertEqual(relaunched.store.currentProgram?.rewardDescription, "Latte")
        // Its saved session still works.
        let second = try await relaunched.businesses.publish(draft("Mocha"))
        XCTAssertEqual(second.version, 2)
    }

    func testAFailedCreateLeavesNothingBehind() async throws {
        let (store, businesses) = launchBusiness()
        await server.fail(with: .network)
        await assertThrows(AuthError.network) { try await businesses.create(name: "Luna Cafe") }
        await assertThrows(PartnerError.missingName) { try await businesses.create(name: "  ") }
        XCTAssertTrue(businesses.entries.isEmpty)
        XCTAssertNil(store.business)
        XCTAssertFalse(businesses.isBusy)
    }

    func testAFailedPublishNeverLooksPublishedAndCanBeTriedAgain() async throws {
        let (store, businesses) = launchBusiness()
        try await businesses.create(name: "Luna Cafe")
        await server.fail(with: .network)
        await assertThrows(AuthError.network) { try await businesses.publish(self.draft("Latte")) }
        await assertThrows(AuthError.network) {
            try await businesses.save(name: "Moon Cafe", location: "", logoPNG: nil)
        }
        XCTAssertNil(store.currentProgram)
        XCTAssertEqual(store.business?.name, "Luna Cafe")
        await server.fail(with: nil)
        try await businesses.publish(draft("Latte"))
        XCTAssertEqual(store.currentProgram?.rewardDescription, "Latte")
        await assertThrows(PartnerError.unchangedProgram) { try await businesses.publish(self.draft("Latte")) }
    }

    func testAPublishWhoseAnswerWasLostIsPickedUpByTheNextTry() async throws {
        let (store, businesses) = launchBusiness()
        try await businesses.create(name: "Luna Cafe")
        let draft = draft("Latte", cover: try picture())
        await server.loseNextPublishAnswer()
        await assertThrows(AuthError.network) { try await businesses.publish(draft) }
        XCTAssertNil(store.currentProgram)
        let version = try await businesses.publish(draft)
        XCTAssertEqual(version.version, 1, "The first try had already made version 1")
        let uploads = await server.uploads
        XCTAssertEqual(uploads, 1, "The cover isn't sent twice")
    }

    func testTheSampleIsNeverUploadedAndNeverReplacesATestBusiness() async throws {
        let (store, businesses) = launchBusiness()
        try await businesses.create(name: "Luna Cafe")
        let luna = try XCTUnwrap(businesses.openID)
        businesses.loadSample()
        XCTAssertFalse(businesses.isOpen)
        XCTAssertEqual(store.business?.id, SampleData.noremaBusinessID)
        XCTAssertEqual(businesses.onPhoneName, "Norema Cafe")
        await assertThrows(PartnerError.missingBusiness) { try await businesses.publish(self.draft("Latte")) }
        let found = try await server.search("Norema")
        XCTAssertTrue(found.isEmpty)
        businesses.open(luna)
        XCTAssertEqual(store.business?.name, "Luna Cafe")
        XCTAssertEqual(businesses.onPhoneName, "Norema Cafe")
    }

    func testDeletingRemovesTheOpenBusinessFromTheServerAndThePhone() async throws {
        let (store, businesses) = launchBusiness()
        try await businesses.create(name: "Luna Cafe")
        try await businesses.publish(draft("Latte"))
        try await businesses.create(name: "Sol Bakery")
        let luna = try XCTUnwrap(businesses.entries.first?.id)
        businesses.open(luna)

        await server.fail(with: .network)
        await assertThrows(AuthError.network) { try await businesses.deleteOpen() }
        XCTAssertEqual(store.business?.name, "Luna Cafe", "Still on the server, so still on the phone")

        await server.fail(with: nil)
        try await businesses.deleteOpen()
        XCTAssertEqual(businesses.entries.map(\.name), ["Sol Bakery"])
        XCTAssertEqual(store.business?.name, "Sol Bakery")
        let found = try await server.search("Luna")
        XCTAssertTrue(found.isEmpty)
        XCTAssertNil(sessions.read(luna.uuidString))
        try await businesses.deleteOpen()
        XCTAssertNil(store.business)
        XCTAssertNil(businesses.notice)
    }

    func testABusinessThisPhoneCanNoLongerChangeSaysSoAndCanBeRemoved() async throws {
        try await launchBusiness().businesses.create(name: "Luna Cafe")
        let id = try XCTUnwrap(launchBusiness().businesses.openID)
        try sessions.write(nil, for: id.uuidString)
        let (store, businesses) = launchBusiness()
        await assertThrows(TestBusinessError.sessionEnded) { try await businesses.publish(self.draft("Latte")) }
        try await businesses.deleteOpen()
        XCTAssertNil(store.business)
        XCTAssertNotNil(businesses.notice, "Its card may still be on the server")
    }

    // MARK: Customer side

    func testACardFromSearchIsAddedStampedAndStillThereAfterARelaunch() async throws {
        let (_, businesses) = launchBusiness()
        try await businesses.create(name: "Luna Cafe")
        try await businesses.publish(draft("Latte", punches: 4, cover: try picture()))

        let (store, cards, branding) = launchCustomer()
        let results = try await cards.search("luna", for: store)
        let place = try XCTUnwrap(results.first)
        XCTAssertEqual(place.requiredPunches, 4)
        XCTAssertEqual(place.clientID, businesses.openID?.uuidString)
        XCTAssertEqual(branding.theme(for: place).lightPaper, CardPalette.all[4].lightPaper, "Shown in its own colors")
        XCTAssertFalse(store.catalog.contains(place), "Finding a card doesn't add it")

        try cards.add(place)
        store.join(place)
        XCTAssertNil(store.storageError)
        try store.addStamp(to: place)
        await eventually("The cover is copied to the phone") { branding.coverURL(for: place)?.isFileURL == true }

        let relaunched = launchCustomer()
        XCTAssertNil(relaunched.store.storageError)
        XCTAssertNil(relaunched.branding.storageError)
        XCTAssertEqual(relaunched.store.membership(for: place)?.stamps, 1)
        XCTAssertTrue(relaunched.store.activePlaces.contains(place))
        XCTAssertEqual(relaunched.branding.theme(for: place).lightPaper, CardPalette.all[4].lightPaper)
        let cover = try XCTUnwrap(relaunched.branding.coverURL(for: place))
        XCTAssertNotNil(UIImage(data: try Data(contentsOf: cover)))
    }

    func testANewVersionReachesOnlyCardsWithoutStamps() async throws {
        let (_, businesses) = launchBusiness()
        try await businesses.create(name: "Luna Cafe")
        try await businesses.publish(draft("Latte", punches: 4))
        let (store, cards, _) = launchCustomer()
        let first = try await cards.search("Luna", for: store)
        let old = try XCTUnwrap(first.first)
        try cards.add(old)
        store.join(old)

        // No stamps yet: the newest version replaces it.
        try await businesses.publish(draft("Mocha", punches: 6))
        await cards.refresh(for: store)
        let current = try XCTUnwrap(store.activePlaces.first { $0.id == old.id })
        XCTAssertEqual(current.rewardDescription, "Mocha")
        XCTAssertEqual(current.requiredPunches, 6)

        // With stamps, it keeps its rules through publishing, searching and a relaunch, but follows a new name.
        for _ in 0..<5 { try store.addStamp(to: current) }
        try await businesses.publish(draft("Cookie", punches: 3))
        try await businesses.save(name: "Luna Roasters", location: "Seattle", logoPNG: nil)
        let again = try await cards.search("Luna", for: store)
        XCTAssertEqual(again.first?.rewardDescription, "Mocha")
        XCTAssertEqual(again.first?.name, "Luna Roasters")
        let relaunched = launchCustomer()
        XCTAssertNil(relaunched.store.storageError)
        let kept = try XCTUnwrap(relaunched.store.activePlaces.first { $0.id == old.id })
        XCTAssertEqual(relaunched.store.membership(for: kept)?.stamps, 5)

        // Once the reward is claimed, the next card starts on the newest version.
        try relaunched.store.addStamp(to: kept)
        try relaunched.store.claimReward(at: kept)
        await relaunched.cards.refresh(for: relaunched.store)
        XCTAssertEqual(relaunched.store.activePlaces.first { $0.id == old.id }?.requiredPunches, 3)
        XCTAssertEqual(relaunched.store.redemptions.first?.event.rewardTitle, "Mocha")
    }

    func testADeletedBusinessOrADeadServerLeavesTheCustomersCardAlone() async throws {
        let (_, businesses) = launchBusiness()
        try await businesses.create(name: "Luna Cafe")
        try await businesses.publish(draft("Latte"))
        let (store, cards, _) = launchCustomer()
        let results = try await cards.search("Luna", for: store)
        let place = try XCTUnwrap(results.first)
        try cards.add(place)
        store.join(place)
        try await businesses.deleteOpen()
        await cards.refresh(for: store)
        XCTAssertTrue(store.activePlaces.contains(place))
        await server.fail(with: .network)
        await cards.refresh(for: store)
        XCTAssertTrue(store.activePlaces.contains(place))
        await assertThrows(AuthError.network) { try await cards.search("Luna", for: store) }
    }

    // MARK: The real client

    private func client() -> HTTPDevCardAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DevServerFixture.self]
        return HTTPDevCardAPI(baseURL: URL(string: "https://dev.test")!, session: URLSession(configuration: configuration))
    }

    func testTheClientAsksForTestBusinessesAndReadsTheServersPlaces() async throws {
        let places = try await client().search("Luna & Co")
        XCTAssertEqual(places.first?.name, "Luna & Co")
        XCTAssertEqual(places.first?.program.version, 2)
        XCTAssertEqual(places.first?.program.publishedAt.date.timeIntervalSince1970 ?? 0, 1_790_000_000.25, accuracy: 0.001)
        XCTAssertEqual(places.first?.program.theme.merchantTheme?.lightPaper, 0xF7EFD9)
    }

    func testTheClientSendsTheServersCardAndBusinessShapes() async throws {
        let card = try await client().publish(draft("Latte"), coverKey: "b/cover/1.jpg", token: "fixture-token")
        XCTAssertEqual(card.version, 2)
        try await client().saveBusiness(name: "Luna", location: "", logo: .remove, token: "fixture-token")
        try await client().deleteBusiness(token: "fixture-token")
        await assertThrows(AuthError.server(code: "rateLimited", message: "Too many tries.")) {
            try await self.client().createBusiness(name: "Luna")
        }
    }
}

/// Answers like the ASP.NET dev server, and checks what it was asked.
private final class DevServerFixture: URLProtocol, @unchecked Sendable {
    private static let version = """
        {"versionId":"5f0c1c1e-0f5b-4d8e-9a30-2f6a5d1b7c11","version":2,"requiredPunches":5,"rewardDescription":"Latte",
         "theme":{"lightPaper":"#F7EFD9","lightInk":"#2F241E","darkPaper":"#2F241E","darkInk":"#F7EFD9",
                  "typeface":"serif","artwork":"cloud","allowsMotion":true,"coverKey":null,"coverURL":null},
         "publishedAt":"2026-09-21T14:13:20.250Z","minMinutesBetweenStamps":null}
        """

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var json: [String: Any] {
        guard let stream = request.httpBodyStream else { return [:] }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer[..<count]) }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    override func startLoading() {
        guard let url = request.url else { return }
        let token = request.value(forHTTPHeaderField: "Authorization")
        var status = 200
        var body = ""
        switch (request.httpMethod ?? "", url.path()) {
        case ("GET", "/v1/places"):
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items, [URLQueryItem(name: "query", value: "Luna & Co"), URLQueryItem(name: "includeTest", value: "1")])
            XCTAssertNil(token)
            body = """
                {"places":[{"id":"0b8e7f1a-6c1d-4f43-8a5c-0d3f5a1e2b77","clientId":"0b8e7f1a-6c1d-4f43-8a5c-0d3f5a1e2b77",
                "name":"Luna & Co","location":"","logoKey":null,"logoURL":null,"timeZone":"UTC",
                "currentProgramVersionId":"5f0c1c1e-0f5b-4d8e-9a30-2f6a5d1b7c11","program":\(Self.version)}]}
                """
        case ("POST", "/v1/partner/program/versions"):
            XCTAssertEqual(token, "Bearer fixture-token")
            let sent = json
            let theme = sent["theme"] as? [String: Any]
            XCTAssertEqual(sent["requiredPunches"] as? Int, 5)
            XCTAssertEqual(theme?["lightPaper"] as? String, "#F2CB58")
            XCTAssertEqual(theme?["coverKey"] as? String, "b/cover/1.jpg")
            status = 201
            body = Self.version
        case ("PUT", "/v1/partner/business"):
            let sent = json
            XCTAssertTrue(sent["logoKey"] is NSNull, "Null removes the logo; leaving it out would keep it")
            XCTAssertNotNil(sent["timeZone"] as? String)
            body = #"{"id":"0b8e7f1a-6c1d-4f43-8a5c-0d3f5a1e2b77"}"#
        case ("DELETE", "/v1/dev/businesses/current"):
            XCTAssertEqual(token, "Bearer fixture-token")
            status = 204
        case ("POST", "/v1/dev/businesses"):
            XCTAssertNil(json["location"])
            status = 429
            body = #"{"error":"rateLimited","message":"Too many tries."}"#
        default:
            XCTFail("Unexpected request: \(request.httpMethod ?? "") \(url)")
            status = 404
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
