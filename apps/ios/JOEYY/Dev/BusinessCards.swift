#if JOEYY_DEV
import Foundation
import Observation

/// Cards that businesses published to the dev server, on the customer side. The app only knows the sample cafes, so
/// this remembers each card a customer adds, with its look and cover, and the rest of the app treats it like any
/// other place. Search results are kept in memory only.
///
/// As on the server, a card with stamps keeps the rules it started with, and one with none gets the newest version.
@MainActor
@Observable
final class BusinessCards {
    private struct Card: Codable, Equatable {
        let id: UUID
        var name: String
        var location: String
        let versionID: UUID
        let requiredPunches: Int
        let reward: String
        let theme: MerchantTheme
        let hasCover: Bool
        /// The cover's copy on this phone, once it has been fetched.
        var coverFile: String?

        var place: Place {
            Place(
                id: BusinessCards.placeID(id), clientID: id.uuidString, name: name,
                neighborhood: location, address: location, requiredPunches: requiredPunches,
                rewardDescription: reward, website: "", cardStyle: theme.artwork.cardStyle
            )
        }
    }

    /// Nil when the server sent a card this app can't show.
    private static func card(from place: ServerPlace) -> Card? {
        guard let theme = place.program.theme.merchantTheme,
              Place.punchRange.contains(place.program.requiredPunches),
              !place.program.rewardDescription.isEmpty else { return nil }
        return Card(
            id: place.id, name: place.name, location: place.location, versionID: place.program.versionId,
            requiredPunches: place.program.requiredPunches, reward: place.program.rewardDescription,
            theme: theme, hasCover: place.program.theme.coverURL != nil
        )
    }

    nonisolated static func placeID(_ id: UUID) -> String { id.uuidString.lowercased() }

    private var added: [Card] = []
    private var found: [UUID: Card] = [:]
    /// Each version's cover link, from the last time the server sent it.
    private var coverLinks: [UUID: URL] = [:]
    @ObservationIgnored private let api: any DevCardAPI
    @ObservationIgnored private let directory: URL

    init(api: any DevCardAPI, directory: URL, reset: Bool = false) {
        self.api = api
        self.directory = directory
        if reset { try? FileManager.default.removeItem(at: directory) }
        // When this can't be read, LoyaltyStore reports the cards it no longer recognizes and leaves them alone.
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode([Card].self, from: data) {
            added = saved
        }
    }

    /// The places customers added, for `LoyaltyStore`.
    var places: [Place] { added.map(\.place) }

    func contains(_ place: Place) -> Bool { card(place.id) != nil }

    /// A business card's look, for `MerchantBrandingStore`. Nil for the sample cafes.
    func theme(for placeID: String) -> MerchantTheme? {
        guard let card = card(placeID) else { return nil }
        var theme = card.theme
        if let file = card.coverFile {
            theme.coverURL = directory.appendingPathComponent(file)
        } else if let link = coverLinks[card.versionID], link.scheme == "https" {
            // The app shows only https images. A server on this Mac uses http, so its covers show once added.
            theme.coverURL = link
        }
        return theme
    }

    /// Finds published cards by business name or client ID.
    func search(_ query: String, for store: LoyaltyStore) async throws -> [Place] {
        let results = try await api.search(query)
        return results.compactMap { place in
            receive(place, for: store).map { card(Self.placeID($0.id)) ?? $0 }?.place
        }
    }

    /// Remembers a card before the customer joins it. Sample cafes need nothing.
    func add(_ place: Place) throws {
        guard let card = card(place.id), !added.contains(where: { $0.id == card.id }) else { return }
        try save(added + [card])
        Task { await copyCover(card.versionID) }
    }

    /// Looks for newer versions of the customer's cards, or of just one of them. Quiet when the server can't be
    /// reached: the saved card still works.
    func refresh(_ placeID: String? = nil, for store: LoyaltyStore) async {
        for card in added where placeID == nil || Self.placeID(card.id) == placeID {
            guard store.memberships.contains(where: { $0.id == Self.placeID(card.id) }),
                  let place = try? await api.place(card.id) else { continue }
            receive(place, for: store)
            await copyCover(place.program.versionId)
        }
    }

    // MARK: Helpers

    private var fileURL: URL { directory.appendingPathComponent("cards.json") }

    private func card(_ placeID: String) -> Card? {
        added.first { Self.placeID($0.id) == placeID } ?? UUID(uuidString: placeID).flatMap { found[$0] }
    }

    /// Takes in what the server says about a business, and updates the customer's card if its rules allow.
    @discardableResult
    private func receive(_ place: ServerPlace, for store: LoyaltyStore) -> Card? {
        guard let latest = Self.card(from: place) else { return nil }
        found[latest.id] = latest
        coverLinks[latest.versionID] = place.program.theme.coverURL
        if let index = added.firstIndex(where: { $0.id == latest.id }) {
            let membership = store.memberships.first { $0.id == Self.placeID(latest.id) }
            let started = membership.map { $0.stamps > 0 || !$0.pendingStamps.isEmpty } ?? false
            var updated = added[index]
            if !started && updated.versionID != latest.versionID { updated = latest }
            updated.name = latest.name
            updated.location = latest.location
            if updated != added[index] {
                var next = added
                next[index] = updated
                // Not saved means not changed; the next refresh tries again.
                try? save(next)
            }
        }
        return latest
    }

    /// Keeps the cover on this phone, because the server's link to it soon stops working.
    private func copyCover(_ versionID: UUID) async {
        guard added.contains(where: { $0.versionID == versionID && $0.hasCover && $0.coverFile == nil }),
              let link = coverLinks[versionID], let data = try? await api.image(at: link),
              let cover = try? await Task.detached(operation: { try ArtworkLoader.prepare(data) }).value,
              // The card may have moved to another version meanwhile.
              let index = added.firstIndex(where: { $0.versionID == versionID }) else { return }
        let file = "\(versionID.uuidString).jpg"
        do {
            try cover.write(to: directory.appendingPathComponent(file), options: .atomic)
            var next = added
            next[index].coverFile = file
            try save(next)
        } catch {
            // The next refresh tries again.
        }
    }

    private func save(_ next: [Card]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: fileURL, options: .atomic)
        let files = Set(next.compactMap(\.coverFile))
        for card in added {
            if let file = card.coverFile, !files.contains(file) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
            }
        }
        added = next
    }
}
#endif
