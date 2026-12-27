import Foundation
import SwiftUI

/// A business and its live card, as the server sends it to anyone who searches (docs/backend-spec.md sections 3.1
/// and 8.2). Settings this version doesn't know fall back, so a newer card is still shown.
struct PublishedPlace: Codable, Equatable, Sendable {
    struct Theme: Codable, Equatable, Sendable {
        let lightPaper, lightInk, darkPaper, darkInk: String
        let typeface, artwork: String
        let allowsMotion: Bool
        var punch, look, mood: String?

        init(_ theme: MerchantTheme) {
            func hex(_ color: UInt32) -> String { String(format: "#%06X", color) }
            lightPaper = hex(theme.lightPaper)
            lightInk = hex(theme.lightInk)
            darkPaper = hex(theme.darkPaper)
            darkInk = hex(theme.darkInk)
            typeface = theme.typeface.rawValue
            artwork = theme.artwork.rawValue
            allowsMotion = theme.allowsMotion
            punch = theme.punch?.rawValue
            look = theme.drawnLook?.rawValue
            mood = theme.mood?.rawValue
        }

        /// Nil when the colours can't be read, or would make the card unreadable.
        var merchantTheme: MerchantTheme? {
            let colors = [lightPaper, lightInk, darkPaper, darkInk].compactMap { UInt32($0.dropFirst(), radix: 16) }
            guard colors.count == 4 else { return nil }
            var theme = MerchantTheme(
                lightPaper: colors[0], lightInk: colors[1], darkPaper: colors[2], darkInk: colors[3],
                typeface: .init(rawValue: typeface) ?? .rounded, artwork: .init(rawValue: artwork) ?? .rail,
                allowsMotion: allowsMotion
            )
            theme.punchShape = punch.flatMap(PunchShape.init(rawValue:)) ?? .bean
            theme.look = look.flatMap(CardLook.init(rawValue:))
            theme.cardMood = mood.flatMap(CardMood.init(rawValue:)) ?? .dark
            return (try? theme.validate()) == nil ? nil : theme
        }
    }

    struct Program: Codable, Equatable, Sendable {
        let requiredPunches: Int
        let rewardDescription: String
        let theme: Theme
    }

    let id: UUID
    let name: String
    let location: String
    let program: Program

    var place: Place {
        Place(
            id: LiveCafes.idPrefix + id.uuidString, clientID: id.uuidString, name: name,
            neighborhood: location, address: "",
            requiredPunches: min(max(program.requiredPunches, Place.punchRange.lowerBound), Place.punchRange.upperBound),
            rewardDescription: program.rewardDescription, website: "", cardStyle: .rail,
            theme: program.theme.merchantTheme
        )
    }
}

/// Published places whose card this phone has added, remembered so the card is there at the next launch.
enum PublishedPlaces {
    private static let key = "joeyy.published.places.v1"
    /// Read on the main thread only, like LiveCafes.places.
    nonisolated(unsafe) private(set) static var saved: [PublishedPlace] = []

    /// A place with a stand is already in LiveCafes, which knows its stamps.
    static var places: [Place] {
        let live = Set(LiveCafes.places.map(\.id))
        return saved.map(\.place).filter { !live.contains($0.id) }
    }

    static func load(from defaults: UserDefaults, reset: Bool) {
        if reset { defaults.removeObject(forKey: key) }
        saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([PublishedPlace].self, from: $0) } ?? []
    }

    static func remember(_ place: PublishedPlace, in defaults: UserDefaults) {
        if let index = saved.firstIndex(where: { $0.id == place.id }) {
            guard saved[index] != place else { return }
            saved[index] = place
        } else {
            saved.append(place)
        }
        defaults.set(try? JSONEncoder().encode(saved), forKey: key)
    }
}

/// The business as the owner's account has it on the server.
struct OnlineBusiness: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let location: String
}

/// The server's routes for publishing a card and finding one.
protocol BusinessAPI: Sendable {
    /// The account's business, or nil before its first publish.
    func business(token: String) async throws -> OnlineBusiness?
    func saveBusiness(name: String, location: String, token: String) async throws -> OnlineBusiness
    func publish(_ program: PublishedPlace.Program, token: String) async throws
    /// Published places by name or client ID. Open to anyone.
    func places(matching query: String) async throws -> [PublishedPlace]
}

extension EnvironmentValues {
    @Entry var businessAPI: any BusinessAPI = HTTPBusinessAPI(baseURL: AppConfiguration.apiBaseURL)
}

struct HTTPBusinessAPI: BusinessAPI {
    let baseURL: URL
    var session: URLSession = .shared

    func business(token: String) async throws -> OnlineBusiness? {
        do {
            return try decode(await send("GET", "v1/partner/business", token: token))
        } catch AuthError.server(let code, _) where code == "businessNotFound" {
            return nil
        }
    }

    func saveBusiness(name: String, location: String, token: String) async throws -> OnlineBusiness {
        let body = ["name": name, "location": location, "timeZone": TimeZone.current.identifier]
        return try decode(await send("PUT", "v1/partner/business", token: token, body: JSONEncoder().encode(body)))
    }

    func publish(_ program: PublishedPlace.Program, token: String) async throws {
        do {
            _ = try await send("POST", "v1/partner/program/versions", token: token, body: JSONEncoder().encode(program))
        } catch AuthError.server(let code, _) where code == "unchangedProgram" {
            // Already published, for example when the reply to the last try was lost.
        }
    }

    func places(matching query: String) async throws -> [PublishedPlace] {
        struct Found: Decodable { let places: [PublishedPlace] }
        let found: Found = try decode(await send("GET", "v1/places", query: [URLQueryItem(name: "query", value: query)]))
        return found.places
    }

    private func decode<Response: Decodable>(_ data: Data) throws -> Response {
        do { return try JSONDecoder().decode(Response.self, from: data) }
        catch { throw AuthError.server(code: "unreadable", message: "Something went wrong. Try again.") }
    }

    private func send(_ method: String, _ path: String, token: String? = nil, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        struct ErrorBody: Decodable { let error, message: String }
        var url = baseURL.appending(path: path)
        if !query.isEmpty {
            url.append(queryItems: query)
            // A plus sign would be read as a space.
            if let text = url.query(percentEncoded: true)?.replacingOccurrences(of: "+", with: "%2B"),
               var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                parts.percentEncodedQuery = text
                url = parts.url ?? url
            }
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch {
            if Task.isCancelled { throw CancellationError() }
            throw AuthError.network
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw AuthError.network }
        guard (200..<300).contains(status) else {
            if status == 401 { throw AuthError.signedOut }
            let error = try? JSONDecoder().decode(ErrorBody.self, from: data)
            throw AuthError.server(code: error?.error ?? "http\(status)", message: error?.message ?? "Something went wrong. Try again.")
        }
        return data
    }
}

/// UI tests: a server in memory, so a card can be published and then found without a network.
actor UITestBusinessAPI: BusinessAPI {
    private var saved: OnlineBusiness?
    private var program: PublishedPlace.Program?

    func business(token: String) -> OnlineBusiness? { saved }

    func saveBusiness(name: String, location: String, token: String) -> OnlineBusiness {
        let business = OnlineBusiness(id: saved?.id ?? UUID(), name: name, location: location)
        saved = business
        return business
    }

    func publish(_ program: PublishedPlace.Program, token: String) { self.program = program }

    func places(matching query: String) -> [PublishedPlace] {
        guard let saved, let program, saved.name.localizedCaseInsensitiveContains(query) else { return [] }
        return [PublishedPlace(id: saved.id, name: saved.name, location: saved.location, program: program)]
    }
}
