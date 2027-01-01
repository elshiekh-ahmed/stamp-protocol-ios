import Foundation
import Observation

struct Place: Identifiable, Hashable {
    var initials: String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }
    let id: String
    let clientID: String
    let name: String
    let neighborhood: String
    let address: String
    let requiredPunches: Int
    let rewardDescription: String
    let website: String
    let cardStyle: CardStyle
    /// The shape the business punches, when the server says. Nil for the built-in sample list.
    var punch: PunchShape? = nil
    /// The card a business published, when this place was found on the server.
    var theme: MerchantTheme? = nil
    /// Shown only on the opened card. Nil when the business hasn't added one.
    var logoURL: URL? = nil
    var storePhotoURL: URL? = nil

    static let punchRange = 3...12

    static let samples: [Place] = [
        Place(
            id: "monorail-pike", clientID: "6A2E3D81-7B49-4F12-A0C3-819D62E00101",
            name: "Monorail Espresso", neighborhood: "Seattle / Pike St",
            address: "510 Pike St, Seattle",
            requiredPunches: 8, rewardDescription: "Espresso",
            website: "https://monorailespresso.com/pages/pike-st", cardStyle: .rail
        ),
        Place(
            id: "cloud-city", clientID: "7B3F4E92-8C50-4023-B1D4-92AE73F00202",
            name: "Cloud City Coffee", neighborhood: "Seattle / Maple Leaf",
            address: "8801 Roosevelt Way NE, Seattle",
            requiredPunches: 6, rewardDescription: "Brewed coffee",
            website: "https://www.cloudcitycoffee.com/pages/where-to-find-cloud-city", cardStyle: .cloud
        ),
        Place(
            id: "five-stones-kirkland", clientID: "8C405FA3-9D61-4134-82E5-A3BF84000303",
            name: "5 Stones Coffee Co", neighborhood: "Kirkland / Central Way",
            address: "312 Central Way, Kirkland",
            requiredPunches: 10, rewardDescription: "Latte",
            website: "https://5stonescoffeeco.com/pages/kirkland", cardStyle: .stone
        )
    ]

    static let discoverable: [Place] = [
        Place(
            id: "saint-bread", clientID: "9D516AB4-AE72-4245-93F6-B4C095000404",
            name: "Saint Bread", neighborhood: "Seattle / Portage Bay",
            address: "1421 NE Boat St, Seattle",
            requiredPunches: 8, rewardDescription: "Pastry",
            website: "https://www.saintbread.com", cardStyle: .rail
        ),
        Place(
            id: "book-larder", clientID: "AE627BC5-BF83-4356-A407-C5D1A6000505",
            name: "Book Larder", neighborhood: "Seattle / Fremont",
            address: "4252 Fremont Ave N, Seattle",
            requiredPunches: 6, rewardDescription: "10% off one book",
            website: "https://booklarder.com", cardStyle: .stone
        ),
        Place(
            id: "gloom-coffee", clientID: "BF738CD6-C094-4467-B518-D6E2B7000606",
            name: "Gloom Coffee", neighborhood: "Seattle / Pioneer Square",
            address: "240 2nd Ave S, Seattle",
            requiredPunches: 8, rewardDescription: "Espresso",
            website: "https://gloom.coffee", cardStyle: .cloud
        )
    ]

    /// The cafes the app knows about. The dev app has a built-in sample list. The prod app starts with none: real
    /// cafes come from the server (the next phase), so customers only ever see real places and real stamps.
    #if JOEYY_DEV
    static let builtIn = samples + discoverable
    #else
    static let builtIn: [Place] = []
    #endif

    /// Every cafe the app can show: the built-in list plus the real cafes this phone has a card at (from chip
    /// taps, see LiveCafes, or added from Search, see PublishedPlaces), so real cards appear on Home like any other.
    static var catalog: [Place] { builtIn + LiveCafes.places + PublishedPlaces.places }

    /// A real place, whose stamps and rewards come from scanning its stand. In the dev app a published card with no
    /// stand gets demo stamps, so a business can try its card as a customer. The prod app has no demo stamps.
    var isLive: Bool {
        #if JOEYY_DEV
        return id.hasPrefix(LiveCafes.idPrefix) && theme == nil
        #else
        return id.hasPrefix(LiveCafes.idPrefix)
        #endif
    }

    /// The cafes shown under "Places to know" in Search.
    static var discovery: [Place] {
        #if JOEYY_DEV
        // "-no-cafes" shows what customers see until there is a real list of cafes.
        return ProcessInfo.processInfo.arguments.contains("-no-cafes") ? [] : discoverable
        #else
        return []
        #endif
    }

    func matchesCollectionSearch(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || name.localizedCaseInsensitiveContains(query) ||
            neighborhood.localizedCaseInsensitiveContains(query)
    }

    static func search(_ query: String) -> [Place] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return [] }
        if let identifier = UUID(uuidString: value) {
            return catalog.filter { UUID(uuidString: $0.clientID) == identifier }
        }
        return catalog.filter { $0.name.localizedCaseInsensitiveContains(value) }
    }
}

enum CardStyle: CaseIterable {
    case rail, cloud, stone
}

struct VisitEvent: Identifiable, Codable, Hashable {
    enum Kind: String, Codable {
        case joined, stamp, reward
    }

    var id = UUID()
    let kind: Kind
    let date: Date
    let rewardTitle: String?
    let stampCost: Int?

    init(kind: Kind, date: Date, rewardTitle: String? = nil, stampCost: Int? = nil) {
        self.kind = kind
        self.date = date
        self.rewardTitle = rewardTitle
        self.stampCost = stampCost
    }
}

struct Membership: Identifiable, Codable, Equatable {
    var id: String
    var stamps: Int
    var archived = false
    var events: [VisitEvent]
    var coupons: [Coupon] = []
    var isFavorite = false
    var pendingStamps: [StampUpdate] = []
    var savedCards: [SavedCard] = []

    /// When each stamp on the current card was added, oldest first (stamps since the last reward), for the dates
    /// under the beans on the card. Shorter than `stamps` when older stamps have no recorded event.
    var currentStampDates: [Date] {
        let ordered = events.sorted { $0.date < $1.date }
        var sinceReward = ordered.lastIndex { $0.kind == .reward }.map { Array(ordered[($0 + 1)...]) } ?? ordered
        // A real cafe's reward arrives with the last stamp, while the full card is still showing.
        if id.hasPrefix(LiveCafes.idPrefix), stamps > 0, sinceReward.isEmpty { sinceReward = ordered }
        return Array(sinceReward.filter { $0.kind == .stamp }.map(\.date).suffix(stamps))
    }

    /// Which card this is for the place: 1 for the first, 2 after one reward, and so on.
    var cardNumber: Int { coupons.count + 1 }
}

struct SavedCard: Identifiable, Codable, Hashable {
    var id = UUID()
    let stamps: Int
    let target: Int
    let reward: String
    let savedAt: Date?
}

struct CardMemory: Identifiable, Hashable {
    let place: Place
    let id: UUID
    let stamps: Int?
    let target: Int?
    let reward: String
    let savedAt: Date?
    let redemption: Redemption?

    var status: String {
        guard let redemption else { return "Saved" }
        guard let coupon = redemption.coupon else { return "Completed" }
        return coupon.usedAt == nil ? "Available" : "Used"
    }
}

struct CollectionWindow {
    let index: Int
    let pages: Int
    let range: Range<Int>

    init(count: Int, page: Int, size: Int) {
        precondition(count >= 0 && size > 0)
        pages = max(1, count / size + (count % size == 0 ? 0 : 1))
        index = min(max(0, page), pages - 1)
        let start = index * size
        range = start..<min(start + size, count)
    }
}

struct StampUpdate: Identifiable, Codable, Equatable {
    let id: UUID
    let receivedAt: Date
}

extension Membership {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(String.self, forKey: .id),
            stamps: try values.decode(Int.self, forKey: .stamps),
            archived: try values.decode(Bool.self, forKey: .archived),
            events: try values.decode([VisitEvent].self, forKey: .events),
            coupons: try values.decodeIfPresent([Coupon].self, forKey: .coupons) ?? [],
            isFavorite: try values.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false,
            pendingStamps: try values.decodeIfPresent([StampUpdate].self, forKey: .pendingStamps) ?? [],
            savedCards: try values.decodeIfPresent([SavedCard].self, forKey: .savedCards) ?? []
        )
    }
}

struct PlaceGroup: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var placeIDs: [String]
}

enum CardOrderCollection: Hashable {
    case home, group(UUID), redeemed

    var key: String {
        switch self {
        case .home: "home"
        case .group(let id): "group.\(id.uuidString)"
        case .redeemed: "redeemed"
        }
    }
}

struct LoyaltyExport: Codable {
    let memberships: [Membership]
    let groups: [PlaceGroup]
}

struct Coupon: Identifiable, Codable, Hashable {
    let id: UUID
    var usedAt: Date?
    /// Used by a scan on this phone, which then shows staff the green screen.
    var usedHere: Bool?
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }

    /// "Espresso" is given as "Free espresso", but "10% off one book" is already an offer and stays as it is.
    var asFreeReward: String {
        let lowered = lowercased()
        let isOffer = contains("%") || contains("$") || lowered.contains(" off") || lowered.contains("free")
        return isOffer ? self : "Free \(lowercasedFirst)"
    }

    /// What's given for free, whether the business typed "Espresso" or "Free espresso". Nil for offers such as "10% off".
    private var freeItem: String? {
        lowercased().hasPrefix("free ") ? String(dropFirst(5)) : asFreeReward != self ? self : nil
    }

    /// The reward in a sentence: "a free espresso", or the offer as it is.
    var withArticle: String { freeItem.map { "a free \($0.lowercasedFirst)" } ?? self }

    /// "3 more to a free espresso", or that it's ready.
    func rewardProgress(left: Int) -> String {
        if left <= 0 { return freeItem.map { "Your free \($0.lowercasedFirst) is ready" } ?? "Your reward is ready" }
        return "\(left) more to \(withArticle)"
    }
}

struct Redemption: Identifiable, Hashable {
    let place: Place
    let event: VisitEvent
    let coupon: Coupon?

    var id: UUID { event.id }
    var isAvailable: Bool { coupon.map { $0.usedAt == nil } ?? false }
}

enum DemoError: LocalizedError {
    case notJoined, insufficientStamps, unknownProgram, cardComplete, archivedCard
    case couponNotFound, couponAlreadyUsed
    case invalidGroupName, duplicateGroupName, invalidGroup
    case unreadableStorage, invalidStampUpdate
    case invalidCardOrder, unreadableCardOrder

    var errorDescription: String? {
        switch self {
        case .notJoined: "Join this card first."
        case .insufficientStamps: "Fill this card before claiming the reward."
        case .unknownProgram: "This program could not be found."
        case .cardComplete: "This card is full. Claim the reward before collecting again."
        case .archivedCard: "Return this card from Memories before collecting stamps or claiming a reward."
        case .couponNotFound: "This coupon could not be found."
        case .couponAlreadyUsed: "This coupon has already been used."
        case .invalidGroupName: "Use a group name between 1 and 40 characters."
        case .duplicateGroupName: "A group with this name already exists."
        case .invalidGroup: "This group or one of its cards could not be found."
        case .unreadableStorage: "Saved cards could not be read. They have not been changed."
        case .invalidStampUpdate: "This stamp update has an invalid date or an ID already assigned to another record."
        case .invalidCardOrder: "These cards cannot be rearranged in this collection."
        case .unreadableCardOrder: "Saved card order could not be read. It has not been changed."
        }
    }
}

@MainActor
@Observable
final class LoyaltyStore {
    private(set) var memberships: [Membership] = []
    private(set) var groups: [PlaceGroup] = []
    private(set) var storageError: String?
    private let defaults: UserDefaults
    private let key = "joeyy.memberships.v2"
    private let groupsKey = "joeyy.groups.v1"
    private let ordersKey = "joeyy.card-orders.v1"
    private(set) var cardOrders: [String: [String]] = [:]
    private var canSaveOrders = true
    private var canSaveMemberships = true

    init(defaults: UserDefaults = .standard, reset: Bool = false) {
        self.defaults = defaults
        // Real cafes first, so their saved cards are recognised when the cards load.
        LiveCafes.load(from: defaults, reset: reset)
        PublishedPlaces.load(from: defaults, reset: reset)
        if reset {
            resetDemo()
        } else if let data = defaults.data(forKey: key) {
            do {
                let saved = try JSONDecoder().decode([Membership].self, from: data)
                let couponIDs = saved.flatMap { $0.coupons.map(\.id) }
                let redemptionIDs = saved.flatMap { $0.events.filter { $0.kind == .reward }.map(\.id) }
                let updateIDs = saved.flatMap { $0.pendingStamps.map(\.id) }
                let eventIDs = saved.flatMap { $0.events.map(\.id) }
                let savedIDs = saved.flatMap { $0.savedCards.map(\.id) }
                guard Set(saved.map(\.id)).count == saved.count,
                      Set(couponIDs).count == couponIDs.count,
                      Set(redemptionIDs).count == redemptionIDs.count,
                      Set(updateIDs).count == updateIDs.count,
                      Set(eventIDs).count == eventIDs.count,
                      Set(savedIDs).count == savedIDs.count,
                      Set(savedIDs).isDisjoint(with: eventIDs + updateIDs),
                      Set(updateIDs).isDisjoint(with: eventIDs),
                      saved.allSatisfy({ member in
                          Place.catalog.contains {
                              $0.id == member.id && (0...$0.requiredPunches).contains(member.stamps)
                          } &&
                          Set(member.coupons.map(\.id)).count == member.coupons.count &&
                          Set(member.events.map(\.id)).count == member.events.count &&
                          member.events.allSatisfy {
                              $0.stampCost.map { Place.punchRange.contains($0) } ?? true
                          } &&
                          member.savedCards.allSatisfy {
                              Place.punchRange.contains($0.target) &&
                              (0...$0.target).contains($0.stamps) &&
                              !$0.reward.isEmpty &&
                              ($0.savedAt.map { $0.timeIntervalSinceReferenceDate.isFinite } ?? true)
                          } &&
                          member.coupons.allSatisfy { coupon in
                              member.events.filter { $0.id == coupon.id }.count == 1 &&
                              member.events.contains { event in
                                  event.id == coupon.id && event.kind == .reward &&
                                  event.rewardTitle?.isEmpty == false &&
                                  (event.stampCost ?? 0) > 0 &&
                                  (coupon.usedAt.map { $0 >= event.date } ?? true)
                              }
                          }
                      }) else {
                    storageError = "Saved cards could not be read."
                    canSaveMemberships = false
                    return
                }
                memberships = saved
            } catch {
                storageError = "Saved cards could not be read: \(error.localizedDescription)"
                canSaveMemberships = false
            }
        } else if AppConfiguration.isDevBuild {
            // The new programs have new identities; old demo balances must not be reassigned.
            resetDemo()
        }
        let beforeProcessing = memberships
        if canSaveMemberships {
            for index in memberships.indices {
                if memberships[index].archived, memberships[index].savedCards.isEmpty,
                   let place = Place.catalog.first(where: { $0.id == memberships[index].id }) {
                    // Legacy records did not record when a card was put away.
                    memberships[index].savedCards.append(SavedCard(
                        stamps: memberships[index].stamps, target: place.requiredPunches,
                        reward: place.rewardDescription, savedAt: nil
                    ))
                }
                applyPendingStamps(at: index)
            }
            if memberships != beforeProcessing { save() }
        }
        if let data = defaults.data(forKey: groupsKey) {
            do {
                let saved = try JSONDecoder().decode([PlaceGroup].self, from: data)
                guard Set(saved.map(\.id)).count == saved.count,
                      Set(saved.map { $0.name.lowercased() }).count == saved.count,
                      saved.allSatisfy({ group in
                          !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                          group.name.count <= 40 &&
                          Set(group.placeIDs).count == group.placeIDs.count &&
                          group.placeIDs.allSatisfy { id in memberships.contains { $0.id == id } }
                      }) else { throw DemoError.invalidGroup }
                groups = saved
            } catch {
                storageError = "Saved groups could not be read: \(error.localizedDescription)"
            }
        }
        if defaults.object(forKey: ordersKey) != nil {
            do {
                guard let data = defaults.data(forKey: ordersKey) else { throw DemoError.invalidCardOrder }
                let saved = try JSONDecoder().decode([String: [String]].self, from: data)
                guard saved.values.allSatisfy({ ids in
                    Set(ids).count == ids.count && ids.allSatisfy { id in Place.catalog.contains { $0.id == id } }
                }) else { throw DemoError.invalidCardOrder }
                cardOrders = saved
            } catch {
                canSaveOrders = false
                storageError = "Saved card order could not be read: \(error.localizedDescription)"
            }
        }
    }

    /// Goes up when a published place's card changed, since the list of places isn't observed.
    private(set) var placesRevision = 0

    /// Keeps added cards the same as what the business has published.
    func updatePublished(_ found: [PublishedPlace]) {
        let before = PublishedPlaces.saved
        for place in found where before.contains(where: { $0.id == place.id }) { PublishedPlaces.remember(place, in: defaults) }
        guard PublishedPlaces.saved != before else { return }
        placesRevision += 1
        fitStampsToTargets()
    }

    /// A business can lower its goal below the stamps a card already has. That card is then full.
    private func fitStampsToTargets() {
        let targets = Dictionary(PublishedPlaces.places.map { ($0.id, $0.requiredPunches) }, uniquingKeysWith: { first, _ in first })
        let before = memberships
        for index in memberships.indices {
            if let target = targets[memberships[index].id] { memberships[index].stamps = min(memberships[index].stamps, target) }
        }
        if memberships != before { save() }
    }

    /// Adds the card of a place found on the server.
    func join(_ published: PublishedPlace) {
        guard canSaveMemberships else { return }
        PublishedPlaces.remember(published, in: defaults)
        fitStampsToTargets()
        if let place = Place.catalog.first(where: { $0.id == published.place.id }) { join(place) }
    }

    var activePlaces: [Place] {
        _ = placesRevision
        return memberships.filter { !$0.archived }.compactMap { member in
            Place.catalog.first { $0.id == member.id }
        }
    }

    var redemptions: [Redemption] {
        memberships.flatMap { member -> [Redemption] in
            guard let place = Place.catalog.first(where: { $0.id == member.id }) else { return [] }
            return member.events.filter { $0.kind == .reward }.map { event in
                Redemption(place: place, event: event, coupon: member.coupons.first { $0.id == event.id })
            }
        }
        .sorted { $0.event.date > $1.event.date }
    }

    var memories: [CardMemory] {
        let saved = memberships.flatMap { member -> [CardMemory] in
            guard let place = Place.catalog.first(where: { $0.id == member.id }) else { return [] }
            return member.savedCards.map {
                CardMemory(
                    place: place, id: $0.id, stamps: $0.stamps, target: $0.target,
                    reward: $0.reward, savedAt: $0.savedAt, redemption: nil
                )
            }
        }
        let completed = redemptions.map {
            CardMemory(
                place: $0.place, id: $0.id, stamps: $0.event.stampCost,
                target: $0.event.stampCost, reward: $0.event.rewardTitle ?? "Reward",
                savedAt: $0.event.date, redemption: $0
            )
        }
        return (saved + completed).sorted {
            if $0.savedAt != $1.savedAt {
                return ($0.savedAt ?? .distantPast) > ($1.savedAt ?? .distantPast)
            }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    func membership(for place: Place) -> Membership? {
        memberships.first { $0.id == place.id }
    }

    func setFavorite(_ favorite: Bool, for place: Place) throws {
        guard let index = memberships.firstIndex(where: { $0.id == place.id }) else {
            throw DemoError.notJoined
        }
        memberships[index].isFavorite = favorite
        save()
    }

    func places(in group: PlaceGroup) -> [Place] {
        ordered(activePlaces.filter { group.placeIDs.contains($0.id) }, in: .group(group.id))
    }

    /// When you last used a card: your latest stamp there (or when you added it). Rewards don't count.
    func lastVisit(_ place: Place) -> Date {
        membership(for: place)?.events.filter { $0.kind != .reward }.map(\.date).max() ?? .distantPast
    }

    /// Most recently used first; cards used at the same moment keep their order.
    func recentFirst(_ places: [Place]) -> [Place] {
        places.enumerated().sorted { first, second in
            let firstVisit = lastVisit(first.element), secondVisit = lastVisit(second.element)
            return firstVisit != secondVisit ? firstVisit > secondVisit : first.offset < second.offset
        }.map(\.element)
    }

    func ordered(_ places: [Place], in collection: CardOrderCollection) -> [Place] {
        // Home is most recently used first, until you drag a card into your own order.
        if collection == .home && cardOrders[collection.key] == nil { return recentFirst(places) }
        let ids = cardOrders[collection.key] ?? (collection == .redeemed ? rewardPlaces.map(\.id) : [])
        let byID = Dictionary(uniqueKeysWithValues: places.map { ($0.id, $0) })
        let positioned = Set(ids)
        return ids.compactMap { byID[$0] } + places.filter { !positioned.contains($0.id) }
    }

    private var rewardPlaces: [Place] {
        var seen: Set<String> = []
        return redemptions.filter { $0.coupon != nil }
            .compactMap { seen.insert($0.place.id).inserted ? $0.place : nil }
    }

    func moveCard(_ id: String, to target: String, in collection: CardOrderCollection) throws {
        guard canSaveOrders else { throw DemoError.unreadableCardOrder }
        let places: [Place]
        switch collection {
        case .home:
            places = memberships.compactMap { member in Place.catalog.first { $0.id == member.id } }
        case .group(let groupID):
            guard let group = groups.first(where: { $0.id == groupID }) else { throw DemoError.invalidGroup }
            places = memberships.compactMap { member in
                Place.catalog.first { $0.id == member.id && group.placeIDs.contains($0.id) }
            }
        case .redeemed:
            places = rewardPlaces
        }
        var ids = ordered(places, in: collection).map(\.id)
        guard let source = ids.firstIndex(of: id), let destination = ids.firstIndex(of: target) else {
            throw DemoError.invalidCardOrder
        }
        guard source != destination else { return }
        ids.remove(at: source)
        ids.insert(id, at: destination)
        var updated = cardOrders
        updated[collection.key] = ids
        defaults.set(try JSONEncoder().encode(updated), forKey: ordersKey)
        cardOrders = updated
    }

    @discardableResult
    func saveGroup(id: UUID? = nil, name: String, placeIDs: [String]) throws -> PlaceGroup {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40 else { throw DemoError.invalidGroupName }
        guard !groups.contains(where: {
            $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else { throw DemoError.duplicateGroupName }
        guard Set(placeIDs).count == placeIDs.count,
              placeIDs.allSatisfy({ id in memberships.contains { $0.id == id } }),
              id == nil || groups.contains(where: { $0.id == id }) else {
            throw DemoError.invalidGroup
        }
        let group = PlaceGroup(id: id ?? UUID(), name: name, placeIDs: placeIDs)
        var updated = groups.filter { $0.id != group.id }
        updated.append(group)
        updated.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        defaults.set(try JSONEncoder().encode(updated), forKey: groupsKey)
        groups = updated
        return group
    }

    func deleteGroup(_ group: PlaceGroup) throws {
        guard groups.contains(where: { $0.id == group.id }) else { throw DemoError.invalidGroup }
        let updated = groups.filter { $0.id != group.id }
        defaults.set(try JSONEncoder().encode(updated), forKey: groupsKey)
        groups = updated
    }

    func join(_ place: Place) {
        guard canSaveMemberships else { return }
        guard Place.catalog.contains(place) else {
            storageError = DemoError.unknownProgram.localizedDescription
            return
        }
        if let index = memberships.firstIndex(where: { $0.id == place.id }) {
            memberships[index].archived = false
            applyPendingStamps(at: index)
        } else {
            memberships.insert(
                Membership(id: place.id, stamps: 0, events: [
                    VisitEvent(kind: .joined, date: .now)
                ]),
                at: 0
            )
        }
        save()
    }

    func addStamp(to place: Place) throws {
        guard Place.catalog.contains(place) else { throw DemoError.unknownProgram }
        guard let index = memberships.firstIndex(where: { $0.id == place.id }) else {
            throw DemoError.notJoined
        }
        guard !memberships[index].archived else { throw DemoError.archivedCard }
        guard memberships[index].stamps < place.requiredPunches else { throw DemoError.cardComplete }
        try enqueueStamp(to: place, id: UUID())
    }

    @discardableResult
    func enqueueStamp(to place: Place, id: UUID, receivedAt: Date = .now) throws -> Bool {
        guard canSaveMemberships else { throw DemoError.unreadableStorage }
        guard Place.catalog.contains(place) else { throw DemoError.unknownProgram }
        guard let index = memberships.firstIndex(where: { $0.id == place.id }) else {
            throw DemoError.notJoined
        }
        guard receivedAt.timeIntervalSinceReferenceDate.isFinite else { throw DemoError.invalidStampUpdate }
        guard !memberships.contains(where: { $0.savedCards.contains { $0.id == id } }) else {
            throw DemoError.invalidStampUpdate
        }
        if let owner = memberships.first(where: {
            $0.pendingStamps.contains { $0.id == id } || $0.events.contains { $0.id == id }
        }) {
            guard owner.id == place.id,
                  owner.pendingStamps.contains(where: { $0.id == id }) ||
                    owner.events.contains(where: { $0.id == id && $0.kind == .stamp }) else {
                throw DemoError.invalidStampUpdate
            }
            return false
        }
        memberships[index].pendingStamps.append(StampUpdate(id: id, receivedAt: receivedAt))
        save()
        applyPendingStamps(at: index)
        save()
        return true
    }

    private func applyPendingStamps(at index: Int) {
        guard !memberships[index].archived,
              let place = Place.catalog.first(where: { $0.id == memberships[index].id }) else { return }
        while memberships[index].stamps < place.requiredPunches,
              !memberships[index].pendingStamps.isEmpty {
            let update = memberships[index].pendingStamps.removeFirst()
            var event = VisitEvent(kind: .stamp, date: update.receivedAt)
            event.id = update.id
            memberships[index].stamps += 1
            memberships[index].events.insert(event, at: 0)
        }
    }

    @discardableResult
    func claimReward(at place: Place) throws -> Coupon {
        guard Place.catalog.contains(place) else { throw DemoError.unknownProgram }
        guard let index = memberships.firstIndex(where: { $0.id == place.id }) else {
            throw DemoError.notJoined
        }
        guard !memberships[index].archived else { throw DemoError.archivedCard }
        guard memberships[index].stamps == place.requiredPunches else { throw DemoError.insufficientStamps }
        let event = VisitEvent(
            kind: .reward, date: .now,
            rewardTitle: place.rewardDescription, stampCost: place.requiredPunches
        )
        let coupon = Coupon(id: event.id)
        memberships[index].stamps = 0
        memberships[index].events.insert(event, at: 0)
        memberships[index].coupons.insert(coupon, at: 0)
        applyPendingStamps(at: index)
        save()
        return coupon
    }

    func useCoupon(_ id: UUID) throws {
        guard let memberIndex = memberships.firstIndex(where: { member in
            member.coupons.contains { $0.id == id }
        }), let couponIndex = memberships[memberIndex].coupons.firstIndex(where: { $0.id == id }) else {
            throw DemoError.couponNotFound
        }
        guard memberships[memberIndex].coupons[couponIndex].usedAt == nil else {
            throw DemoError.couponAlreadyUsed
        }
        memberships[memberIndex].coupons[couponIndex].usedAt = .now
        save()
    }

    /// Marks a ticket used by a scan on this phone. The time never comes before the reward was earned or after now,
    /// even if the server's clock and the phone's disagree.
    func recordUse(of couponID: UUID, at date: Date) {
        for member in memberships.indices {
            guard let coupon = memberships[member].coupons.firstIndex(where: { $0.id == couponID }),
                  memberships[member].coupons[coupon].usedAt == nil else { continue }
            let earned = memberships[member].events.first { $0.id == couponID }?.date ?? .distantPast
            memberships[member].coupons[coupon].usedAt = max(earned, min(date, .now))
            memberships[member].coupons[coupon].usedHere = true
            save()
        }
    }

    /// The same for the ticket that has waited longest at a real cafe. Returns that ticket.
    func recordUse(at card: LiveCard, on date: Date) -> UUID? {
        guard let id = membership(for: card.place)?.coupons.last(where: { $0.usedAt == nil })?.id else { return nil }
        recordUse(of: id, at: date)
        return id
    }

    func setArchived(_ archived: Bool, for place: Place) {
        guard Place.catalog.contains(place) else {
            storageError = DemoError.unknownProgram.localizedDescription
            return
        }
        guard let index = memberships.firstIndex(where: { $0.id == place.id }) else { return }
        if archived, !memberships[index].archived {
            memberships[index].savedCards.insert(SavedCard(
                stamps: memberships[index].stamps, target: place.requiredPunches,
                reward: place.rewardDescription, savedAt: .now
            ), at: 0)
        }
        memberships[index].archived = archived
        if !archived { applyPendingStamps(at: index) }
        save()
    }

    func resetDemo() {
        canSaveMemberships = true
        canSaveOrders = true
        cardOrders = [:]
        defaults.removeObject(forKey: ordersKey)
        groups = []
        defaults.removeObject(forKey: groupsKey)
        let calendar = Calendar.current
        // One moment for every card, so none looks more recently used than another.
        let now = Date()
        memberships = zip(Place.samples, [5, 6, 2]).map { place, count in
            let events = (0..<count).map { day in
                VisitEvent(
                    kind: .stamp,
                    date: calendar.date(byAdding: .day, value: -day - 1, to: now) ?? now
                )
            }
            return Membership(
                id: place.id, stamps: count,
                events: events + [VisitEvent(
                    kind: .joined,
                    date: calendar.date(byAdding: .day, value: -20, to: now) ?? now
                )]
            )
        }
        seedDemoCoupons()
        save()
        if storageError == nil {
            defaults.removeObject(forKey: "joeyy.memberships.v1")
            defaults.removeObject(forKey: "joeyy.coupon-samples.v1")
        }
    }

    func deleteLocalCards() {
        memberships = []
        groups = []
        cardOrders = [:]
        canSaveOrders = true
        defaults.removeObject(forKey: ordersKey)
        defaults.removeObject(forKey: groupsKey)
        save()
    }

    private func seedDemoCoupons() {
        for (offset, place) in Place.samples.enumerated() {
            guard let index = memberships.firstIndex(where: { $0.id == place.id }) else { continue }
            let date = Calendar.current.date(byAdding: .day, value: -9 - offset, to: .now) ?? .now
            let event = VisitEvent(
                kind: .reward, date: date,
                rewardTitle: place.rewardDescription, stampCost: place.requiredPunches
            )
            memberships[index].coupons.append(Coupon(id: event.id))
            memberships[index].events.append(event)
            memberships[index].events.sort { $0.date > $1.date }
        }
    }

    private func save() {
        guard canSaveMemberships else { return }
        do {
            defaults.set(try JSONEncoder().encode(memberships), forKey: key)
            storageError = nil
        } catch {
            storageError = "Your changes could not be saved: \(error.localizedDescription)."
        }
    }
}

/// The real cafes this phone has a card at, learned from the server after chip taps and remembered between
/// launches. Each becomes a Place with id "live-<cafe id>", the cafe's real name and stamp target, and a card
/// style picked from its id, so it has its own colours.
enum LiveCafes {
    static let idPrefix = "live-"
    private static let placesKey = "joeyy.live.cafes.v1"
    private static let seenKey = "joeyy.live.seen.v1"

    /// Read on the main thread only (by the views and the store).
    nonisolated(unsafe) private(set) static var places: [Place] = []

    private struct Saved: Codable, Equatable {
        let cafeId: UUID
        let name: String
        let target: Int
        /// Nil in lists saved before servers sent a shape.
        var punch: PunchShape? = nil

        var place: Place { LiveCafes.place(cafeId: cafeId, name: name, target: target, punch: punch) }
    }

    static func place(cafeId: UUID, name: String, target: Int, punch: PunchShape? = nil) -> Place {
        let styles = CardStyle.allCases
        let pick = withUnsafeBytes(of: cafeId.uuid) { $0.reduce(0) { $0 &+ Int($1) } }
        return Place(id: idPrefix + cafeId.uuidString, clientID: cafeId.uuidString, name: name,
                     neighborhood: "", address: "", requiredPunches: min(max(target, Place.punchRange.lowerBound),
                                                                         Place.punchRange.upperBound),
                     rewardDescription: (punch ?? .bean).isDrink ? "Free drink" : "Free reward", website: "",
                     cardStyle: styles[pick % styles.count], punch: punch)
    }

    static func load(from defaults: UserDefaults, reset: Bool) {
        if reset {
            defaults.removeObject(forKey: placesKey)
            defaults.removeObject(forKey: seenKey)
        }
        let saved = defaults.data(forKey: placesKey).flatMap { try? JSONDecoder().decode([Saved].self, from: $0) } ?? []
        places = saved.map(\.place)
    }

    /// Adds (or renames) the card's cafe and remembers it.
    @discardableResult
    static func register(_ card: LiveCard, in defaults: UserDefaults) -> Place {
        let place = card.place
        var saved = defaults.data(forKey: placesKey).flatMap { try? JSONDecoder().decode([Saved].self, from: $0) } ?? []
        let entry = Saved(cafeId: card.cafeId, name: card.cafeName, target: card.target, punch: card.punch)
        if let index = saved.firstIndex(where: { $0.cafeId == card.cafeId }) {
            guard saved[index] != entry else { return place }
            saved[index] = entry
        } else {
            saved.append(entry)
        }
        defaults.set(try? JSONEncoder().encode(saved), forKey: placesKey)
        places = saved.map(\.place)
        return place
    }

    /// The server's stamp count for each cafe as of the last sync.
    static func lastSeen(in defaults: UserDefaults) -> [String: Int] {
        defaults.dictionary(forKey: seenKey) as? [String: Int] ?? [:]
    }

    static func setLastSeen(_ seen: [String: Int], in defaults: UserDefaults) {
        defaults.set(seen, forKey: seenKey)
    }
}

extension LoyaltyStore {
    /// Makes sure a real cafe and an (empty) card for it exist, without applying any new stamps yet: used to open
    /// the cafe's page first, so the stamp can then land on it.
    @discardableResult
    func prepareLive(_ card: LiveCard) -> Place {
        let place = LiveCafes.register(card, in: defaults)
        if membership(for: place) == nil { join(place) }
        if membership(for: place)?.archived == true { setArchived(false, for: place) }
        return place
    }

    /// Brings real cards from the server into the app's cards, so they show on Home, Rewards and the cafe's page like
    /// any other. The server decides how many stamps a card has and how many rewards are left: a reward used on
    /// another phone goes away here too. New stamps are dated now.
    /// `unanswered` is a card whose reward was scanned but whose reply was lost. It waits: marking its ticket used
    /// here would cost the customer the green screen, and so the drink.
    func syncLive(_ cards: [LiveCard], unanswered: UUID? = nil) {
        guard canSaveMemberships else { return }
        var seen = LiveCafes.lastSeen(in: defaults)
        let before = memberships
        for card in cards where card.id != unanswered {
            let place = LiveCafes.register(card, in: defaults)
            if membership(for: place) == nil { join(place) }
            let last = seen[place.id] ?? 0
            let added = card.stamps >= last ? card.stamps - last : card.stamps
            // Nothing new: a card moved to Memories stays there. A new stamp brings it back.
            if added > 0 { prepareLive(card) }
            guard let index = memberships.firstIndex(where: { $0.id == place.id }) else { continue }
            var member = memberships[index]
            member.pendingStamps = []
            for _ in 0..<added { member.events.insert(VisitEvent(kind: .stamp, date: .now), at: 0) }
            member.stamps = min(card.stamps, place.requiredPunches)
            let open = member.coupons.indices.filter { member.coupons[$0].usedAt == nil }
            if open.count < card.rewardsAvailable {
                for _ in open.count..<card.rewardsAvailable {
                    let event = VisitEvent(kind: .reward, date: .now, rewardTitle: place.rewardDescription, stampCost: place.requiredPunches)
                    member.events.insert(event, at: 0)
                    member.coupons.insert(Coupon(id: event.id), at: 0)
                }
            } else {
                // Newest first, so the ones that waited longest are the ones that were used.
                for coupon in open.suffix(open.count - max(0, card.rewardsAvailable)) { member.coupons[coupon].usedAt = .now }
            }
            memberships[index] = member
            seen[place.id] = card.stamps
        }
        if memberships != before { save() }
        LiveCafes.setLastSeen(seen, in: defaults)
    }
}
