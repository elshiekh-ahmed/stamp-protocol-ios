import XCTest
@testable import JOEYY

/// The Tap tab for a signed-in account: `/v1/customer` on the server, the same cards the website shows.
@MainActor
final class AccountCardsTests: XCTestCase {
    private let cafe = "A0000000-0000-4000-8000-000000000002"
    private let chipLink = "https://try.thejoeyy.site/tagtt?picc_data=04B1AAAE4E989DE9B6EAB9183EA242CC&cmac=A8D3EDBC1FD9800A"

    private func api(host: String = "api.test") -> HTTPAccountCardsAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AccountCardsFixture.self]
        return HTTPAccountCardsAPI(baseURL: URL(string: "https://\(host)")!, transport: URLSession(configuration: configuration))
    }

    // MARK: The server's answers

    func testCardsAreReadFromTheWebsitesCardShape() async throws {
        let cards = try await api().cards(token: "fixture-token")
        XCTAssertEqual(cards, [LiveCard(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000001")!, cafeId: UUID(uuidString: cafe)!,
            cafeName: "Real Cafe", stamps: 3, target: 8, rewardsAvailable: 1, updatedAt: "2026-12-24T10:00:00.000Z"
        )])
    }

    func testATapSendsTheChipsLinkAndReadsTheOutcome() async throws {
        let stamped = try await api().tap(url: chipLink, token: "fixture-token")
        XCTAssertEqual(stamped.card?.stamps, 4)
        XCTAssertEqual(stamped.message, "Stamp added.")

        let again = try await api(host: "replayed.api.test").tap(url: chipLink, token: "fixture-token")
        XCTAssertEqual(again.card?.stamps, 4)
        XCTAssertEqual(again.message, "This tap was already counted. No extra stamp was added.")

        let unknown = try await api(host: "invalid.api.test").tap(url: chipLink, token: "fixture-token")
        XCTAssertNil(unknown.card)
        XCTAssertEqual(unknown.message, "That isn't a JOEYY stand.")
    }

    func testThePassComesFromTheAccountsCardRoute() async throws {
        let id = try XCTUnwrap(UUID(uuidString: "abcdef00-1234-4567-89ab-abcdef123456"))
        let data = try await api().pass(cardID: id, token: "fixture-token")
        XCTAssertEqual(data, Data("fixture-pass".utf8))
    }

    func testErrorsAreSaidInPlainWordsAndNeverShowTheLink() async {
        for (host, expected) in [
            ("expired.api.test", "Your session expired. Sign in again to continue."),
            ("old.api.test", "This server doesn't have account cards switched on yet."),
            ("broken.api.test", "Something went wrong. Try again."),
            ("offline.api.test", "You're offline. Reconnect, then try again."),
        ] {
            do {
                _ = try await api(host: host).tap(url: chipLink, token: "fixture-token")
                XCTFail("\(host) must fail.")
            } catch {
                XCTAssertEqual(error.localizedDescription, expected)
                XCTAssertFalse(error.localizedDescription.contains("picc_data"))
            }
        }
    }

    // MARK: The store

    func testCardsLoadAndATapUpdatesTheCardForThatCafe() async {
        let fake = FakeAccountCardsAPI()
        let store = AccountTapStore(api: fake) { _ in "token-1" } signOut: {}
        XCTAssertEqual(store.cardLoadState, .notLoaded)
        await store.refresh()
        XCTAssertEqual(store.cardLoadState, .loaded)
        XCTAssertEqual(store.cards, [fake.card])

        // A full card rolls over into a new card with a new ID; it replaces the old one for that cafe.
        let next = LiveCard(id: UUID(), cafeId: fake.card.cafeId, cafeName: "Actual Cafe", stamps: 1, target: 8,
                            rewardsAvailable: 1, updatedAt: "2026-12-24T11:00:00.000Z")
        fake.answer = AccountTapResult(card: next, message: "Stamp added.")
        let changed = await store.submit(url: chipLink)
        XCTAssertEqual(changed, next)
        XCTAssertEqual(store.cards, [next])
        XCTAssertEqual(store.message, "Stamp added.")
        XCTAssertEqual(fake.tokens, ["token-1", "token-1"])
        XCTAssertNil(store.unanswered)
    }

    func testATapWithNoAnswerIsKeptAndTryingAgainSendsTheSameLink() async {
        let fake = FakeAccountCardsAPI()
        let store = AccountTapStore(api: fake) { _ in "token-1" } signOut: {}
        fake.failure = TapError.message("Couldn't reach JOEYY. Check your connection and try again.")
        let first = await store.submit(url: chipLink)
        XCTAssertNil(first)
        XCTAssertEqual(store.unanswered, chipLink)
        XCTAssertEqual(store.message, "Couldn't reach JOEYY. Check your connection and try again.")
        XCTAssertTrue(store.cards.isEmpty)

        fake.failure = nil
        let second = await store.retry()
        XCTAssertEqual(second, fake.card)
        XCTAssertEqual(fake.taps, [chipLink, chipLink])
        XCTAssertNil(store.unanswered)
    }

    func testATapThatKeepsFailingNeverBlocksTheNextTap() async {
        let fake = FakeAccountCardsAPI()
        let store = AccountTapStore(api: fake) { _ in "token-1" } signOut: {}
        fake.failure = TapError.message("This server doesn't have account cards switched on yet.")
        _ = await store.submit(url: chipLink)
        _ = await store.retry()
        XCTAssertEqual(store.unanswered, chipLink)

        let nextLink = chipLink + "&next=1"
        _ = await store.submit(url: nextLink)
        XCTAssertEqual(store.unanswered, nextLink)

        fake.failure = nil
        let card = await store.submit(url: chipLink)
        XCTAssertEqual(card, fake.card)
        XCTAssertNil(store.unanswered)
    }

    func testAnAnswerThatChangesNoCardStillClearsTheTap() async {
        let fake = FakeAccountCardsAPI()
        fake.answer = AccountTapResult(card: nil, message: "That isn't a JOEYY stand.")
        let store = AccountTapStore(api: fake) { _ in "token-1" } signOut: {}
        let result = await store.submit(url: chipLink)
        XCTAssertNil(result)
        XCTAssertNil(store.unanswered)
        XCTAssertEqual(store.message, "That isn't a JOEYY stand.")
    }

    func testAFailedLoadIsNotAnEmptyListAndAFailedRefreshKeepsTheCards() async {
        let fake = FakeAccountCardsAPI()
        fake.failure = TapError.message("Couldn't reach JOEYY. Check your connection and try again.")
        let store = AccountTapStore(api: fake) { _ in "token-1" } signOut: {}
        await store.refresh()
        XCTAssertEqual(store.cardLoadState, .failed)

        fake.failure = nil
        await store.refresh()
        fake.failure = TapError.message("Couldn't reach JOEYY. Check your connection and try again.")
        await store.refresh()
        XCTAssertEqual(store.cardLoadState, .loaded)
        XCTAssertEqual(store.cards, [fake.card])
    }

    func testALoadThatWorksTakesAwayTheLastLoadsErrorButNotATapsAnswer() async {
        let unreachable = "Couldn't reach JOEYY. Check your connection and try again."
        let fake = FakeAccountCardsAPI()
        fake.failure = TapError.message(unreachable)
        let store = AccountTapStore(api: fake) { _ in "token-1" } signOut: {}
        await store.refresh()
        XCTAssertEqual(store.message, unreachable)

        fake.failure = nil
        await store.refresh()
        XCTAssertNil(store.message)

        // A tap's answer stays, also when it is a failure with the same words as the failed load before it.
        _ = await store.submit(url: chipLink)
        await store.refresh()
        XCTAssertEqual(store.message, "Stamp added.")
        fake.failure = TapError.message(unreachable)
        await store.refresh()
        _ = await store.submit(url: chipLink)
        fake.failure = nil
        await store.refresh()
        XCTAssertEqual(store.message, unreachable)
    }

    func testASignedOutAccountIsToldToSignIn() async {
        let fake = FakeAccountCardsAPI()
        let store = AccountTapStore(api: fake) { _ in throw AuthError.signedOut } signOut: {}
        await store.refresh()
        XCTAssertEqual(store.message, "You were signed out. Sign in again.")
        XCTAssertTrue(store.sessionEnded)
        XCTAssertTrue(fake.tokens.isEmpty)
    }

    // MARK: A token the server refuses

    /// A store whose first token is "old" and whose fresh one is "new", counting the sign-outs it asks for.
    private func store(_ fake: FakeAccountCardsAPI, fresh: Result<String, AuthError> = .success("new"),
                       signOuts: @escaping () -> Void = {}) -> AccountTapStore {
        AccountTapStore(api: fake) { wantsFresh in wantsFresh ? try fresh.get() : "old" } signOut: { signOuts() }
    }

    func testARefusedTokenIsTriedOnceMoreWithAFreshOneAndNobodyIsSignedOut() async {
        let fake = FakeAccountCardsAPI()
        fake.refused = ["old"]
        var signOuts = 0
        let store = store(fake) { signOuts += 1 }

        let card = await store.submit(url: chipLink)

        XCTAssertEqual(card, fake.card)
        XCTAssertEqual(fake.tokens, ["old", "new"])
        XCTAssertEqual(store.message, "Stamp added.")
        XCTAssertNil(store.unanswered)
        XCTAssertFalse(store.sessionEnded)
        XCTAssertEqual(signOuts, 0)
    }

    func testATokenRefusedTwiceSignsTheAppOutAndKeepsTheTap() async {
        let fake = FakeAccountCardsAPI()
        fake.refused = ["old", "new"]
        var signOuts = 0
        let store = store(fake) { signOuts += 1 }

        let card = await store.submit(url: chipLink)

        XCTAssertNil(card)
        XCTAssertEqual(fake.tokens, ["old", "new"])
        XCTAssertEqual(signOuts, 1)
        XCTAssertTrue(store.sessionEnded)
        XCTAssertEqual(store.message, "You were signed out. Sign in again.")
        XCTAssertEqual(store.unanswered, chipLink)
    }

    func testLoadingCardsAndAPassAlsoSignOutWhenRefusedTwice() async {
        let fake = FakeAccountCardsAPI()
        fake.refused = ["old", "new"]
        var signOuts = 0
        let store = store(fake) { signOuts += 1 }

        await store.refresh()
        let pass = await store.passData(for: fake.card)

        XCTAssertNil(pass)
        XCTAssertEqual(signOuts, 2)
        XCTAssertTrue(store.sessionEnded)
    }

    func testBeingOfflineOrAServerErrorNeverSignsAnyoneOut() async {
        let fake = FakeAccountCardsAPI()
        var signOuts = 0
        let store = store(fake) { signOuts += 1 }
        for failure in ["You're offline. Reconnect, then try again.", "Something went wrong (HTTP 503). Try again."] {
            fake.failure = TapError.message(failure)
            await store.refresh()
            _ = await store.submit(url: chipLink)
            XCTAssertEqual(store.message, failure)
        }
        XCTAssertEqual(fake.tokens, ["old", "old", "old", "old"], "no second try with a fresh token")
        XCTAssertEqual(signOuts, 0)
        XCTAssertFalse(store.sessionEnded)
    }

    func testARefusedTokenWithNoConnectionForAFreshOneKeepsTheSignIn() async {
        let fake = FakeAccountCardsAPI()
        fake.refused = ["old"]
        var signOuts = 0
        let store = store(fake, fresh: .failure(.network)) { signOuts += 1 }

        _ = await store.submit(url: chipLink)

        XCTAssertEqual(store.message, AuthError.network.errorDescription)
        XCTAssertEqual(store.unanswered, chipLink)
        XCTAssertEqual(signOuts, 0)
        XCTAssertFalse(store.sessionEnded)
    }

    func testATapSentAsTheSignInEndsWaitsWithTheTappedLinks() async throws {
        let store = AccountTapStore(api: FakeAccountCardsAPI()) { _ in throw AuthError.signedOut } signOut: {}
        _ = await store.submit(url: chipLink)
        XCTAssertEqual(store.unanswered, chipLink)

        // The view drops that store and puts the link back; a scanned link need not be on the app's own domain.
        let inbox = TapLinkInbox(host: "other.test")
        let link = try XCTUnwrap(URL(string: chipLink))
        inbox.putBack(link)
        XCTAssertEqual(inbox.url, link)
        XCTAssertEqual(inbox.revision, 1)

        // A newer tap that is already waiting is not replaced by the older one.
        inbox.putBack(try XCTUnwrap(URL(string: chipLink + "&older=1")))
        XCTAssertEqual(inbox.take(), link)
        XCTAssertNil(inbox.take())
    }
}

@MainActor
private final class FakeAccountCardsAPI: AccountCardsAPI {
    let card = LiveCard(id: UUID(), cafeId: UUID(), cafeName: "Actual Cafe", stamps: 2, target: 8,
                        rewardsAvailable: 0, updatedAt: "2026-12-24T10:00:00.000Z")
    var answer: AccountTapResult?
    var failure: (any Error)?
    /// Tokens the server answers with a 401.
    var refused: Set<String> = []
    var tokens: [String] = []
    var taps: [String] = []

    func cards(token: String) async throws -> [LiveCard] {
        tokens.append(token)
        if refused.contains(token) { throw TapError.unauthorized }
        if let failure { throw failure }
        return [card]
    }

    func tap(url: String, token: String) async throws -> AccountTapResult {
        tokens.append(token)
        taps.append(url)
        if refused.contains(token) { throw TapError.unauthorized }
        if let failure { throw failure }
        return answer ?? AccountTapResult(card: card, message: "Stamp added.")
    }

    func pass(cardID: UUID, token: String) async throws -> Data {
        if refused.contains(token) { throw TapError.unauthorized }
        if let failure { throw failure }
        return Data()
    }
}

private final class AccountCardsFixture: URLProtocol, @unchecked Sendable {
    private static let state = """
        {"business":{"id":"A0000000-0000-4000-8000-000000000002","name":"Real Cafe","location":"Seattle"},
         "program":{"versionId":"A0000000-0000-4000-8000-000000000003","version":1,"requiredPunches":8,"rewardDescription":"One drink","theme":{}},
         "card":{"cardId":"A0000000-0000-4000-8000-000000000001","punches":PUNCHES,"requiredPunches":8,"status":"active"},
         "rewardsAvailable":[{"rewardId":"A0000000-0000-4000-8000-000000000004","rewardDescription":"One drink","earnedAt":"2026-12-01T10:00:00.000Z"}],
         "recentVisits":["2026-12-24T10:00:00.000Z","2026-12-20T10:00:00.000Z"]}
        """

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if host == "offline.api.test" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")
        var status = 200
        var contentType = "application/json"
        let body: String
        switch (host, url.path) {
        case ("expired.api.test", _):
            status = 401
            body = #"{"error":"unauthorized","message":"Sign in again."}"#
        case ("old.api.test", _):
            status = 404
            body = #"{"error":"notFound","message":"No such route."}"#
        case ("broken.api.test", _):
            status = 500
            body = #"{"error":"internal","message":"Something went wrong. Try again."}"#
        case (_, "/v1/customer/cards"):
            XCTAssertEqual(request.httpMethod, "GET")
            body = #"{"cards":[\#(Self.state.replacingOccurrences(of: "PUNCHES", with: "3"))]}"#
        case (_, "/v1/customer/taps"):
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let state = Self.state.replacingOccurrences(of: "PUNCHES", with: "4")
            switch host {
            case "replayed.api.test": body = #"{"outcome":"replayed","alreadyStamped":true,"state":\#(state)}"#
            case "invalid.api.test": body = #"{"outcome":"invalidTag"}"#
            default: body = #"{"outcome":"stamped","startedNewCard":false,"identity":{"kind":"account","method":"apple"},"state":\#(state)}"#
            }
        case (_, "/v1/customer/cards/abcdef00-1234-4567-89ab-abcdef123456/pass"):
            XCTAssertEqual(request.httpMethod, "POST")
            contentType = "application/vnd.apple.pkpass"
            body = "fixture-pass"
        default:
            XCTFail("Unexpected request to \(url.path)")
            status = 404
            body = "{}"
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": contentType]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
