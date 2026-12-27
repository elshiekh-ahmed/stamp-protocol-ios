import Foundation
import Observation

/// What the server said about one tap, in words for the person holding the phone.
struct AccountTapResult: Equatable, Sendable {
    /// The card after the tap, when the tap was at a cafe where this account has one.
    let card: LiveCard?
    let message: String
}

/// The signed-in account's cards on the server (`/v1/customer`). They are the same cards the website shows for
/// the same account, so a stamp earned in either place appears in both.
@MainActor
protocol AccountCardsAPI {
    func cards(token: String) async throws -> [LiveCard]
    /// Sends the link a chip gave the phone. Sending the same link again never adds a second stamp.
    func tap(url: String, token: String) async throws -> AccountTapResult
    func pass(cardID: UUID, token: String) async throws -> Data
}

@MainActor
final class HTTPAccountCardsAPI: AccountCardsAPI {
    private let baseURL: URL
    private let transport: URLSession

    init(baseURL: URL = AppConfiguration.apiBaseURL, transport: URLSession = URLSession(configuration: .ephemeral)) {
        self.baseURL = baseURL
        self.transport = transport
    }

    func cards(token: String) async throws -> [LiveCard] {
        struct Cards: Decodable { let cards: [CardState] }
        let data = try await request("cards", token: token)
        return try decode(Cards.self, from: data).cards.map(\.liveCard)
    }

    func tap(url: String, token: String) async throws -> AccountTapResult {
        let body = try JSONEncoder().encode(["url": url])
        let data = try await request("taps", method: "POST", token: token, body: body)
        return try decode(TapAnswer.self, from: data).result
    }

    func pass(cardID: UUID, token: String) async throws -> Data {
        try await request("cards/\(cardID.uuidString.lowercased())/pass", method: "POST", token: token, isPass: true)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw TapError.message("JOEYY sent an answer this version of the app can't read. Check for an update.") }
    }

    private func request(_ path: String, method: String = "GET", token: String, body: Data? = nil,
                         isPass: Bool = false) async throws -> Data {
        var request = URLRequest(url: baseURL.appending(path: "v1/customer/\(path)"))
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch {
            // The error text can contain the chip's link, so it is never shown.
            if (error as? URLError)?.code == .notConnectedToInternet {
                throw TapError.message("You're offline. Reconnect, then try again.")
            }
            throw TapError.message("Couldn't reach JOEYY. Check your connection and try again.")
        }
        guard let http = response as? HTTPURLResponse else {
            throw TapError.message("Couldn't reach JOEYY. Check your connection and try again.")
        }
        switch http.statusCode {
        case 200...299:
            if isPass, http.mimeType != "application/vnd.apple.pkpass" {
                throw TapError.message("JOEYY did not return an Apple Wallet pass.")
            }
            return data
        case 401:
            throw TapError.unauthorized
        case 404 where !isPass:
            throw TapError.message("This server doesn't have account cards switched on yet.")
        default:
            struct Failure: Decodable { let message: String }
            if let failure = try? JSONDecoder().decode(Failure.self, from: data), !failure.message.isEmpty, failure.message.count <= 500 {
                throw TapError.message(failure.message)
            }
            throw TapError.message("Something went wrong (HTTP \(http.statusCode)). Try again.")
        }
    }
}

/// One card as `/v1/customer` and the website's `/v1/web` send it.
private struct CardState: Decodable {
    struct Business: Decodable { let id: UUID; let name: String }
    struct Card: Decodable { let cardId: UUID; let punches: Int; let requiredPunches: Int }
    struct Reward: Decodable { let rewardId: UUID }

    let business: Business
    let card: Card
    let rewardsAvailable: [Reward]
    let recentVisits: [String]

    var liveCard: LiveCard {
        LiveCard(id: card.cardId, cafeId: business.id, cafeName: business.name, stamps: card.punches,
                 target: card.requiredPunches, rewardsAvailable: rewardsAvailable.count,
                 updatedAt: recentVisits.first ?? "")
    }
}

/// The answer to a tap: an outcome, and the card when there is one.
private struct TapAnswer: Decodable {
    struct Business: Decodable { let name: String }

    let outcome: String
    let state: CardState?
    let business: Business?
    let alreadyStamped: Bool?
    let startedNewCard: Bool?

    var result: AccountTapResult {
        let message = switch outcome {
        case "stamped": startedNewCard == true ? "Stamp added. That's the first one on a new card." : "Stamp added."
        case "completed": "Stamp added. Your card is full and your reward is ready."
        case "redeemed": "Reward used. Enjoy."
        case "replayed" where alreadyStamped == true: "This tap was already counted. No extra stamp was added."
        case "replayed": "This tap was already used. Tap the stand again for a new stamp."
        case "cooldown": "It's too soon for another stamp here. Try again later."
        case "tagNotActive": "This stand isn't set up yet. Ask the cafe."
        case "tagDisabled": "This stand has been turned off. Ask the cafe."
        case "standLinked": "Stand linked\(business.map { " to \($0.name)" } ?? "")."
        default: "That isn't a JOEYY stand."
        }
        return AccountTapResult(card: state?.liveCard, message: message)
    }
}

/// The Tap tab for one sign-in: its cards from the server, and taps sent there. A new sign-in gets a new store, so
/// an answer that arrives after signing out can never be shown to the next account.
@MainActor @Observable
final class AccountTapStore {
    private(set) var cards: [LiveCard] = []
    private(set) var cardLoadState = TapStore.CardLoadState.notLoaded
    private(set) var isBusy = false
    /// The last chip link that got no usable answer. Trying it again is safe, and the next tap replaces it.
    private(set) var unanswered: String?
    var message: String?
    /// The message a failed load of the cards left, so the next load that works can take it away.
    @ObservationIgnored private var loadError: String?
    /// The sign-in ended while this store was in use: its last message says so, and stays up beside the sign-in button.
    private(set) var sessionEnded = false
    @ObservationIgnored private let api: any AccountCardsAPI
    @ObservationIgnored private let accessToken: (_ fresh: Bool) async throws -> String
    @ObservationIgnored private let signOut: () async -> Void

    /// - Parameters:
    ///   - accessToken: the signed-in customer's access token (`AccountStore.accessToken(for: .customer, fresh:)`).
    ///   - signOut: signs the customer out on this device (`AccountStore.signOut(.customer)`).
    init(api: any AccountCardsAPI, accessToken: @escaping (_ fresh: Bool) async throws -> String,
         signOut: @escaping () async -> Void) {
        self.api = api
        self.accessToken = accessToken
        self.signOut = signOut
    }

    /// Makes one request with the account's token. If the server refuses the token, it is tried once more with a
    /// fresh one; refused again, the server no longer accepts this sign-in, so the app signs out. A request that
    /// fails any other way (offline, a server error) never signs anyone out.
    private func signedIn<Answer>(_ request: (String) async throws -> Answer) async throws -> Answer {
        do {
            return try await request(accessToken(false))
        } catch TapError.unauthorized {
            do {
                return try await request(accessToken(true))
            } catch TapError.unauthorized {
                await signOut()
                throw TapError.unauthorized
            }
        }
    }

    func refresh() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        if cards.isEmpty { cardLoadState = .loading }
        do {
            cards = try await signedIn { try await api.cards(token: $0) }
            cardLoadState = .loaded
            if loadError != nil, message == loadError { message = nil }
            loadError = nil
        } catch {
            if cards.isEmpty { cardLoadState = .failed }
            report(error)
            loadError = message
        }
    }

    /// Sends a chip's link. Returns the card it changed, or nil when no card changed or no answer arrived.
    func submit(url: String) async -> LiveCard? {
        guard !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }
        do {
            let result = try await signedIn { try await api.tap(url: url, token: $0) }
            unanswered = nil
            message = result.message
            guard let card = result.card else { return nil }
            if let index = cards.firstIndex(where: { $0.cafeId == card.cafeId }) {
                cards[index] = card
            } else {
                cards.insert(card, at: 0)
            }
            cardLoadState = .loaded
            return card
        } catch {
            unanswered = url
            report(error)
            return nil
        }
    }

    func retry() async -> LiveCard? {
        guard let unanswered else { return nil }
        return await submit(url: unanswered)
    }

    func passData(for card: LiveCard) async -> Data? {
        guard !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }
        do { return try await signedIn { try await api.pass(cardID: card.id, token: $0) } }
        catch {
            report(error)
            return nil
        }
    }

    private func report(_ error: Error) {
        loadError = nil
        switch error {
        case TapError.unauthorized, AuthError.signedOut:
            message = "You were signed out. Sign in again."
            sessionEnded = true
        case let error as TapError: message = error.errorDescription
        case let error as AuthError: message = error.errorDescription
        default: message = "Something went wrong. Try again."
        }
    }
}
