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
        var products: [String]?
        /// The uploaded photo. Its link runs out, so only the key is kept.
        var coverKey: String?

        init(_ theme: MerchantTheme, coverKey: String? = nil) {
            self.coverKey = coverKey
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
            products = theme.products?.map(\.rawValue)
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
            let known = products?.compactMap(CardProduct.init(rawValue:)) ?? []
            theme.products = known.isEmpty ? nil : Array(known.prefix(CardProduct.limit))
            if AppConfiguration.sharesPhotos { theme.coverURL = coverKey.flatMap(PublishedPhoto.url(for:)) }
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
    var logoKey: String? = nil
    var storePhotoKey: String? = nil

    private func picture(_ key: String?) -> URL? {
        AppConfiguration.sharesPhotos ? key.flatMap(PublishedPhoto.url(for:)) : nil
    }

    var place: Place {
        Place(
            id: LiveCafes.idPrefix + id.uuidString, clientID: id.uuidString, name: name,
            neighborhood: location, address: "",
            requiredPunches: min(max(program.requiredPunches, Place.punchRange.lowerBound), Place.punchRange.upperBound),
            rewardDescription: program.rewardDescription, website: "", cardStyle: .rail,
            theme: program.theme.merchantTheme, logoURL: picture(logoKey), storePhotoURL: picture(storePhotoKey)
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

/// Where each of a business's pictures shows.
enum PictureKind: String, CaseIterable, Identifiable, Sendable {
    /// Fills the card. Part of the published version.
    case cover
    /// Across the top of the opened card.
    case store
    /// Beside the name on the opened card.
    case logo

    var id: String { rawValue }
    /// Width over height.
    var aspect: CGFloat {
        switch self {
        case .cover: 0.8
        case .store: 2
        case .logo: 1
        }
    }
}

/// A business's uploaded picture, known by its key. The key never changes meaning, so a downloaded photo is kept.
enum PublishedPhoto {
    private static let host = "photos.joeyy.invalid"
    /// Where photos are fetched from. Set once at launch.
    nonisolated(unsafe) static var api: (any BusinessAPI)?

    /// Stands for the photo wherever the app keeps a cover's address. It isn't a real address: see `load`.
    static func url(for key: String) -> URL? { URL(string: "https://\(host)/\(key)") }

    static func key(from url: URL) -> String? { url.host() == host ? String(url.path().dropFirst()) : nil }

    private static func file(for key: String) -> URL {
        URL.cachesDirectory.appending(path: "PublishedPhotos/\(key.replacingOccurrences(of: "/", with: "_"))")
    }

    /// Nonisolated and async, so reading the file never holds up the screen.
    static func load(_ key: String) async throws -> Data {
        let file = file(for: key)
        if let saved = try? Data(contentsOf: file) { return saved }
        guard let api else { throw BrandingError.unavailable }
        let data = try await api.photo(key)
        // A logo keeps its see-through parts.
        guard let photo = key.contains("/logo/") ? LogoProcessor.normalizedPNG(from: data) : try ArtworkLoader.prepare(data) else {
            throw BrandingError.invalidImage
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? photo.write(to: file, options: .atomic)
        return photo
    }
}

/// The business as the owner's account has it on the server.
struct OnlineBusiness: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let location: String
    var logoKey: String? = nil
    var storePhotoKey: String? = nil

    var pictures: BusinessPictures { BusinessPictures(logoKey: logoKey, storePhotoKey: storePhotoKey) }
}

/// The pictures that belong to the business, not to one version of its card. Nil removes one.
struct BusinessPictures: Equatable, Sendable {
    var logoKey: String?
    var storePhotoKey: String?
}

/// The server's routes for publishing a card and finding one.
protocol BusinessAPI: Sendable {
    /// The account's business, or nil before its first publish.
    func business(token: String) async throws -> OnlineBusiness?
    /// Without `pictures`, the ones the server has stay.
    func saveBusiness(name: String, location: String, pictures: BusinessPictures?, token: String) async throws -> OnlineBusiness
    func publish(_ program: PublishedPlace.Program, token: String) async throws
    /// Uploads a picture (a logo as PNG, the others as JPEG) and returns its key.
    func uploadPhoto(_ data: Data, kind: PictureKind, token: String) async throws -> String
    /// A published picture, by its key.
    func photo(_ key: String) async throws -> Data
    /// Published places by name or client ID. Open to anyone.
    func places(matching query: String) async throws -> [PublishedPlace]
    /// Test server only: a published place's Apple Wallet card, drawn and signed with these counts.
    func walletCard(for place: UUID, stamps: Int, rewards: Int) async throws -> Data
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

    func saveBusiness(name: String, location: String, pictures: BusinessPictures?, token: String) async throws -> OnlineBusiness {
        var body: [String: String?] = ["name": name, "location": location, "timeZone": TimeZone.current.identifier]
        if let pictures {
            // Sent even when nil, which removes the picture.
            body.updateValue(pictures.logoKey, forKey: "logoKey")
            body.updateValue(pictures.storePhotoKey, forKey: "storePhotoKey")
        }
        return try decode(await send("PUT", "v1/partner/business", token: token, body: JSONEncoder().encode(body)))
    }

    func publish(_ program: PublishedPlace.Program, token: String) async throws {
        do {
            _ = try await send("POST", "v1/partner/program/versions", token: token, body: JSONEncoder().encode(program))
        } catch AuthError.server(let code, _) where code == "unchangedProgram" {
            // Already published, for example when the reply to the last try was lost.
        }
    }

    func uploadPhoto(_ data: Data, kind: PictureKind, token: String) async throws -> String {
        struct Uploaded: Decodable { let key: String }
        let uploaded: Uploaded = try decode(await send(
            "POST", "v1/partner/images", token: token, query: [URLQueryItem(name: "kind", value: kind.rawValue)], body: data,
            type: kind == .logo ? "image/png" : "image/jpeg"
        ))
        return uploaded.key
    }

    /// A key is "businesses/<id>/<kind>/<file>". The business's page has a fresh link to it.
    func photo(_ key: String) async throws -> Data {
        struct Page: Decodable {
            struct Program: Decodable { let theme: Theme }
            struct Theme: Decodable { let coverKey: String?, coverURL: URL? }
            let program: Program
            let logoKey, storePhotoKey: String?
            let logoURL, storePhotoURL: URL?
        }
        let parts = key.split(separator: "/")
        guard parts.count == 4, let id = UUID(uuidString: String(parts[1])) else { throw BrandingError.unavailable }
        let page: Page = try decode(await send("GET", "v1/places/\(id.uuidString.lowercased())"))
        let theme = page.program.theme
        let links = [(theme.coverKey, theme.coverURL), (page.logoKey, page.logoURL), (page.storePhotoKey, page.storePhotoURL)]
        guard let link = links.first(where: { $0.0 == key })?.1 else { throw BrandingError.unavailable }
        let (data, response) = try await session.data(from: link)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw BrandingError.unavailable }
        return data
    }

    func places(matching query: String) async throws -> [PublishedPlace] {
        struct Found: Decodable { let places: [PublishedPlace] }
        let found: Found = try decode(await send("GET", "v1/places", query: [URLQueryItem(name: "query", value: query)]))
        return found.places
    }

    func walletCard(for place: UUID, stamps: Int, rewards: Int) async throws -> Data {
        try await send("POST", "v1/dev/places/\(place.uuidString.lowercased())/pass", body: JSONEncoder().encode(["stamps": stamps, "rewards": rewards]))
    }

    private func decode<Response: Decodable>(_ data: Data) throws -> Response {
        do { return try JSONDecoder().decode(Response.self, from: data) }
        catch { throw AuthError.server(code: "unreadable", message: "Something went wrong. Try again.") }
    }

    private func send(_ method: String, _ path: String, token: String? = nil, query: [URLQueryItem] = [], body: Data? = nil,
                      type: String = "application/json") async throws -> Data {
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
            request.setValue(type, forHTTPHeaderField: "Content-Type")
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
    private var photos: [String: Data] = [:]

    func business(token: String) -> OnlineBusiness? { saved }

    func saveBusiness(name: String, location: String, pictures: BusinessPictures?, token: String) -> OnlineBusiness {
        let pictures = pictures ?? saved?.pictures
        let business = OnlineBusiness(id: saved?.id ?? UUID(), name: name, location: location,
                                      logoKey: pictures?.logoKey, storePhotoKey: pictures?.storePhotoKey)
        saved = business
        return business
    }

    func publish(_ program: PublishedPlace.Program, token: String) { self.program = program }

    func uploadPhoto(_ data: Data, kind: PictureKind, token: String) -> String {
        let key = "businesses/\(saved?.id ?? UUID())/\(kind.rawValue)/\(UUID())"
        photos[key] = data
        return key
    }

    func photo(_ key: String) throws -> Data {
        guard let photo = photos[key] else { throw BrandingError.unavailable }
        return photo
    }

    /// A card can't be signed without the server.
    func walletCard(for place: UUID, stamps: Int, rewards: Int) throws -> Data { throw AuthError.network }

    func places(matching query: String) -> [PublishedPlace] {
        guard let saved, let program, saved.name.localizedCaseInsensitiveContains(query) else { return [] }
        return [PublishedPlace(id: saved.id, name: saved.name, location: saved.location, program: program,
                               logoKey: saved.logoKey, storePhotoKey: saved.storePhotoKey)]
    }
}
