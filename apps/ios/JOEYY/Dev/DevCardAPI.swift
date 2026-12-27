#if JOEYY_DEV
import Foundation

/// A business the dev server made from just a name, with the session that manages it.
struct NewTestBusiness: Decodable, Sendable {
    struct Info: Decodable, Sendable {
        let id: UUID
        let name: String
    }

    let business: Info
    let session: TokenResponse
}

/// A published card version, as the server sends it (docs/backend-spec.md section 3.1).
struct ServerCard: Decodable, Sendable, Equatable {
    struct Theme: Codable, Sendable, Equatable {
        let lightPaper: String
        let lightInk: String
        let darkPaper: String
        let darkInk: String
        let typeface: MerchantTheme.Typeface
        let artwork: MerchantTheme.Artwork
        let allowsMotion: Bool
        var coverKey: String?
        /// A link to the cover that stops working after a short while.
        var coverURL: URL?
    }

    let versionId: UUID
    let version: Int
    let requiredPunches: Int
    let rewardDescription: String
    let theme: Theme
    let publishedAt: ServerDate
}

/// An ISO 8601 date, with or without fractions of a second.
struct ServerDate: Decodable, Sendable, Equatable {
    let date: Date

    init(_ date: Date) { self.date = date }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            self.date = date
        } else {
            date = try Date(text, strategy: .iso8601)
        }
    }
}

/// A business with a published card, as customers find it.
struct ServerPlace: Decodable, Sendable, Equatable {
    let id: UUID
    let name: String
    let location: String
    let program: ServerCard
}

enum ImageKind: String, Sendable {
    case logo, cover
}

/// What saving a business does to its logo.
enum LogoChange: Sendable, Equatable {
    case keep, remove
    case set(String)
}

/// The dev server's routes for test businesses, plus the partner and place routes they use. Every call but
/// `createBusiness`, `refresh`, `search` and `place` needs that business's access token.
protocol DevCardAPI: Sendable {
    func createBusiness(name: String) async throws -> NewTestBusiness
    func refresh(_ refreshToken: String) async throws -> TokenResponse
    func saveBusiness(name: String, location: String, logo: LogoChange, token: String) async throws
    func uploadImage(_ data: Data, kind: ImageKind, token: String) async throws -> String
    func publish(_ draft: ProgramDraft, coverKey: String?, token: String) async throws -> ServerCard
    func currentCard(token: String) async throws -> ServerCard
    func deleteBusiness(token: String) async throws
    func search(_ query: String) async throws -> [ServerPlace]
    func place(_ id: UUID) async throws -> ServerPlace
    func image(at url: URL) async throws -> Data
}

/// Talks to the ASP.NET dev server, which is the app's sign-in address (`AppConfiguration.signInBaseURL`).
/// The Node server has no test businesses.
struct HTTPDevCardAPI: DevCardAPI {
    let baseURL: URL
    var session: URLSession = .shared

    func createBusiness(name: String) async throws -> NewTestBusiness {
        try await send("POST", "v1/dev/businesses", json: BusinessBody(name: name, location: nil, logo: .keep))
    }

    func refresh(_ refreshToken: String) async throws -> TokenResponse {
        try await HTTPAuthAPI(baseURL: baseURL, session: session).refresh(refreshToken)
    }

    func saveBusiness(name: String, location: String, logo: LogoChange, token: String) async throws {
        let _: Ignored = try await send(
            "PUT", "v1/partner/business", token: token,
            json: BusinessBody(name: name, location: location, logo: logo)
        )
    }

    func uploadImage(_ data: Data, kind: ImageKind, token: String) async throws -> String {
        struct Uploaded: Decodable { let key: String }
        let uploaded: Uploaded = try await send(
            "POST", "v1/partner/images", query: [URLQueryItem(name: "kind", value: kind.rawValue)], token: token,
            body: data, contentType: kind == .logo ? "image/png" : "image/jpeg"
        )
        return uploaded.key
    }

    func publish(_ draft: ProgramDraft, coverKey: String?, token: String) async throws -> ServerCard {
        struct Body: Encodable {
            let requiredPunches: Int
            let rewardDescription: String
            let theme: ServerCard.Theme
        }
        return try await send("POST", "v1/partner/program/versions", token: token, json: Body(
            requiredPunches: draft.requiredPunches, rewardDescription: draft.rewardDescription,
            theme: ServerCard.Theme(draft.design.theme, coverKey: coverKey)
        ))
    }

    func currentCard(token: String) async throws -> ServerCard {
        try await send("GET", "v1/partner/program", token: token)
    }

    func deleteBusiness(token: String) async throws {
        let _: Ignored = try await send("DELETE", "v1/dev/businesses/current", token: token)
    }

    func search(_ query: String) async throws -> [ServerPlace] {
        struct Results: Decodable { let places: [ServerPlace] }
        let results: Results = try await send("GET", "v1/places", query: [
            URLQueryItem(name: "query", value: query), Self.includeTest,
        ])
        return results.places
    }

    func place(_ id: UUID) async throws -> ServerPlace {
        try await send("GET", "v1/places/\(id.uuidString.lowercased())", query: [Self.includeTest])
    }

    func image(at url: URL) async throws -> Data {
        // The link is already signed, so no token goes with it.
        try await data(for: URLRequest(url: url, timeoutInterval: 20))
    }

    /// Without this the server leaves test businesses out.
    private static let includeTest = URLQueryItem(name: "includeTest", value: "1")

    private struct Ignored: Decodable {
        init(from decoder: Decoder) throws {}
        init() {}
    }

    private struct ErrorBody: Decodable {
        let error: String
        let message: String
    }

    private struct BusinessBody: Encodable {
        let name: String
        let location: String?
        let logo: LogoChange

        enum CodingKeys: String, CodingKey { case name, location, timeZone, logoKey }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(name, forKey: .name)
            try values.encodeIfPresent(location, forKey: .location)
            try values.encode(TimeZone.current.identifier, forKey: .timeZone)
            // Leaving logoKey out keeps the logo; null removes it.
            switch logo {
            case .keep: break
            case .remove: try values.encodeNil(forKey: .logoKey)
            case .set(let key): try values.encode(key, forKey: .logoKey)
            }
        }
    }

    private func send<Response: Decodable>(
        _ method: String, _ path: String, token: String? = nil, json: some Encodable
    ) async throws -> Response {
        try await send(method, path, token: token, body: JSONEncoder().encode(json), contentType: "application/json")
    }

    private func send<Response: Decodable>(
        _ method: String, _ path: String, query: [URLQueryItem] = [], token: String? = nil,
        body: Data? = nil, contentType: String? = nil
    ) async throws -> Response {
        var url = baseURL.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.httpBody = body
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let data = try await data(for: request)
        if let ignored = Ignored() as? Response { return ignored }
        do { return try JSONDecoder().decode(Response.self, from: data) }
        catch { throw AuthError.server(code: "badResponse", message: "The dev server sent an answer this app can't read.") }
    }

    private func data(for request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw AuthError.network
        }
        guard let http = response as? HTTPURLResponse else { throw AuthError.network }
        guard (200..<300).contains(http.statusCode) else {
            if let error = try? JSONDecoder().decode(ErrorBody.self, from: data) {
                throw AuthError.server(code: error.error, message: error.message)
            }
            throw AuthError.server(code: "http\(http.statusCode)", message: "The dev server answered with an error (\(http.statusCode)). Try again.")
        }
        return data
    }
}

extension ServerCard.Theme {
    init(_ theme: MerchantTheme, coverKey: String?) {
        func hex(_ value: UInt32) -> String { String(format: "#%06X", value) }
        self.init(
            lightPaper: hex(theme.lightPaper), lightInk: hex(theme.lightInk),
            darkPaper: hex(theme.darkPaper), darkInk: hex(theme.darkInk),
            typeface: theme.typeface, artwork: theme.artwork, allowsMotion: theme.allowsMotion,
            coverKey: coverKey
        )
    }

    /// The colors and style the app draws with. The cover isn't included, since its link soon stops working.
    /// Nil when a color can't be read or its text would be too hard to see.
    var merchantTheme: MerchantTheme? {
        func color(_ hex: String) -> UInt32? {
            hex.hasPrefix("#") && hex.count == 7 ? UInt32(hex.dropFirst(), radix: 16) : nil
        }
        guard let lightPaper = color(lightPaper), let lightInk = color(lightInk),
              let darkPaper = color(darkPaper), let darkInk = color(darkInk) else { return nil }
        let theme = MerchantTheme(
            lightPaper: lightPaper, lightInk: lightInk, darkPaper: darkPaper, darkInk: darkInk,
            typeface: typeface, artwork: artwork, allowsMotion: allowsMotion
        )
        return (try? theme.validate()) == nil ? nil : theme
    }
}

/// UI tests and unit tests: the dev server's rules, in memory. Access tokens are the business's ID.
actor InMemoryDevCardAPI: DevCardAPI {
    private struct Record {
        var name: String
        var location = ""
        var card: ServerCard?
    }

    private var records: [UUID: Record] = [:]
    private var images: [String: Data] = [:]
    private var failure: AuthError?
    private var losesNextAnswer = false
    private(set) var uploads = 0

    /// Every call fails with this until it's set back to nil.
    func fail(with error: AuthError?) { failure = error }
    /// The next publish reaches the server, but its answer never reaches the phone.
    func loseNextPublishAnswer() { losesNextAnswer = true }

    func createBusiness(name: String) throws -> NewTestBusiness {
        try check()
        let id = UUID()
        records[id] = Record(name: name)
        return NewTestBusiness(
            business: .init(id: id, name: name),
            session: TokenResponse(accessToken: id.uuidString, expiresIn: 900, refreshToken: id.uuidString)
        )
    }

    func refresh(_ refreshToken: String) throws -> TokenResponse {
        try check()
        guard let id = UUID(uuidString: refreshToken), records[id] != nil else { throw AuthError.signedOut }
        return TokenResponse(accessToken: refreshToken, expiresIn: 900, refreshToken: refreshToken)
    }

    func saveBusiness(name: String, location: String, logo: LogoChange, token: String) throws {
        let id = try business(token)
        records[id]?.name = name
        records[id]?.location = location
    }

    func uploadImage(_ data: Data, kind: ImageKind, token: String) throws -> String {
        _ = try business(token)
        let key = "\(kind.rawValue)/\(UUID().uuidString)"
        images[key] = data
        uploads += 1
        return key
    }

    func publish(_ draft: ProgramDraft, coverKey: String?, token: String) throws -> ServerCard {
        let id = try business(token)
        var theme = ServerCard.Theme(draft.design.theme, coverKey: coverKey)
        theme.coverURL = coverKey.flatMap { URL(string: "https://images.test/\($0)") }
        if let card = records[id]?.card, card.requiredPunches == draft.requiredPunches,
           card.rewardDescription == draft.rewardDescription, card.theme == theme {
            throw AuthError.server(code: "unchangedProgram", message: "This matches the published card.")
        }
        let card = ServerCard(
            versionId: UUID(), version: (records[id]?.card?.version ?? 0) + 1,
            requiredPunches: draft.requiredPunches, rewardDescription: draft.rewardDescription,
            theme: theme, publishedAt: ServerDate(.now)
        )
        records[id]?.card = card
        if losesNextAnswer {
            losesNextAnswer = false
            throw AuthError.network
        }
        return card
    }

    func currentCard(token: String) throws -> ServerCard {
        guard let card = records[try business(token)]?.card else { throw Self.notFound }
        return card
    }

    func deleteBusiness(token: String) throws {
        records[try business(token)] = nil
    }

    func search(_ query: String) throws -> [ServerPlace] {
        try check()
        return records.keys.compactMap(listing).filter {
            $0.id == UUID(uuidString: query) || $0.name.localizedCaseInsensitiveContains(query)
        }
        .sorted { $0.name < $1.name }
    }

    func place(_ id: UUID) throws -> ServerPlace {
        try check()
        guard let place = listing(id) else { throw Self.notFound }
        return place
    }

    func image(at url: URL) throws -> Data {
        try check()
        guard let data = images[String(url.path().dropFirst())] else { throw Self.notFound }
        return data
    }

    private static let notFound = AuthError.server(code: "placeNotFound", message: "This place isn't on JOEYY.")

    private func check() throws {
        if let failure { throw failure }
    }

    private func business(_ token: String) throws -> UUID {
        try check()
        guard let id = UUID(uuidString: token), records[id] != nil else {
            throw AuthError.server(code: "unauthorized", message: "Sign in again.")
        }
        return id
    }

    private func listing(_ id: UUID) -> ServerPlace? {
        guard let record = records[id], let card = record.card else { return nil }
        return ServerPlace(id: id, name: record.name, location: record.location, program: card)
    }
}
#endif
