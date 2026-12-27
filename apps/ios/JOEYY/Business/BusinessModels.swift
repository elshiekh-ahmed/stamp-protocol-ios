import Foundation

// Business-side (merchant) models. These mirror the planned partner API tables
// (Business, ProgramVersion, Card, PunchEvent, Reward). Card appearance uses the same
// MerchantTheme the customer app renders, and the punch target uses Place.punchRange.

struct Business: Codable, Equatable, Sendable {
    static let nameLimit = 40
    static let locationLimit = 120

    let id: UUID
    /// The signed-in owner's identity-provider user ID. This prototype uses a device placeholder.
    let ownerSubject: String
    var name: String
    /// A place chosen from Apple Maps suggestions: a city, street address, or map listing.
    var location: String
    var logoPNG: Data?
    /// The place itself, shown across the top of the opened card.
    var storePhotoJPEG: Data? = nil
    var currentProgramVersionID: UUID?
    /// What customers can find, as last saved on the server. Nil until the first publish.
    var online: OnlineBusiness? = nil
    /// The last photo uploaded, so publishing again doesn't send the same one twice.
    var uploadedPhoto: UploadedPhoto? = nil
    /// The same for the logo and store photo, by kind.
    var uploadedPictures: [String: UploadedPhoto]? = nil
    /// The version whose photo customers have.
    var photoVersionID: UUID? = nil
}

struct UploadedPhoto: Codable, Equatable, Sendable {
    let businessID: UUID
    let digest: Data
    let key: String
}

/// Contrast-safe light and dark card colors. Every preset passes MerchantTheme's 4.5:1 check.
struct CardPalette: Identifiable, Hashable, Sendable {
    let name: String
    let lightPaper: UInt32
    let lightInk: UInt32
    let darkPaper: UInt32
    let darkInk: UInt32

    var id: String { name }

    static let all: [CardPalette] = [
        CardPalette(name: "Orange", lightPaper: 0xFF8A4C, lightInk: 0x2A1006, darkPaper: 0x7A2E14, darkInk: 0xFFE3D1),
        CardPalette(name: "Red", lightPaper: 0xDE5A47, lightInk: 0x2A0906, darkPaper: 0x4F140D, darkInk: 0xF8CFC6),
        CardPalette(name: "Rose", lightPaper: 0xEC8795, lightInk: 0x451420, darkPaper: 0x561A26, darkInk: 0xF9D3D7),
        CardPalette(name: "Plum", lightPaper: 0xB484C4, lightInk: 0x2A1334, darkPaper: 0x3E2049, darkInk: 0xE9D8ED),
        CardPalette(name: "Blue", lightPaper: 0x5FA8D8, lightInk: 0x0C2740, darkPaper: 0x14324A, darkInk: 0xCFE6F6),
        CardPalette(name: "Green", lightPaper: 0x6DB58A, lightInk: 0x0F2E20, darkPaper: 0x163C2B, darkInk: 0xD2E8D9),
        CardPalette(name: "Tan", lightPaper: 0xC98B6B, lightInk: 0x331A0E, darkPaper: 0x4A2A1B, darkInk: 0xEFD8CB),
        CardPalette(name: "Ink", lightPaper: 0xA39C99, lightInk: 0x26211F, darkPaper: 0x26211F, darkInk: 0xE4E1E0),
    ]

    func matches(_ theme: MerchantTheme) -> Bool {
        theme.lightPaper == lightPaper && theme.lightInk == lightInk
            && theme.darkPaper == darkPaper && theme.darkInk == darkInk
    }

    func apply(to theme: inout MerchantTheme) {
        theme.lightPaper = lightPaper
        theme.lightInk = lightInk
        theme.darkPaper = darkPaper
        theme.darkInk = darkInk
    }
}

extension MerchantTheme.Typeface {
    var title: String {
        switch self {
        case .standard: "Clean"
        case .rounded: "Round"
        case .serif: "Classic"
        case .monospaced: "Typed"
        }
    }
}

/// How the business's card looks to customers.
struct CardDesign: Codable, Equatable, Sendable {
    /// Colors, typeface, card stock, and motion, exactly as the customer app renders them.
    /// `coverURL` stays empty here; the photo itself is in `coverJPEG`.
    var theme: MerchantTheme
    /// Optional cover photo (JPEG, at most 1600 px), shown instead of the generated artwork.
    var coverJPEG: Data?

    static let starter = CardDesign(
        theme: MerchantTheme(
            lightPaper: 0xFF8A4C, lightInk: 0x2A1006, darkPaper: 0x7A2E14, darkInk: 0xFFE3D1,
            typeface: .rounded, artwork: .rail, allowsMotion: true
        ),
        coverJPEG: nil
    )
}

/// A finished card to start from, so a new business never faces an empty one.
struct BusinessKind: Identifiable, Hashable, Sendable {
    let name: String
    let punch: PunchShape
    let palette: String
    let look: CardLook
    let reward: String

    var id: String { name }

    static let all = [
        BusinessKind(name: "Cafe", punch: .bean, palette: "Orange", look: .slopes, reward: "Espresso"),
        BusinessKind(name: "Bookshop", punch: .book, palette: "Blue", look: .cutOut, reward: "Paperback"),
        BusinessKind(name: "Bakery", punch: .bread, palette: "Tan", look: .checks, reward: "Loaf"),
        BusinessKind(name: "Barber", punch: .scissors, palette: "Red", look: .stripes, reward: "Haircut"),
        BusinessKind(name: "Florist", punch: .flower, palette: "Rose", look: .print, reward: "Bouquet"),
        BusinessKind(name: "Pet shop", punch: .paw, palette: "Green", look: .bigStamp, reward: "Treat bag"),
        BusinessKind(name: "Spa", punch: .leaf, palette: "Green", look: .waves, reward: "Massage"),
        BusinessKind(name: "Other", punch: .star, palette: "Plum", look: .bigName, reward: ""),
    ]

    func apply(to draft: inout ProgramDraft) {
        CardPalette.all.first { $0.name == palette }?.apply(to: &draft.design.theme)
        draft.design.theme.punchShape = punch
        draft.design.theme.cardLook = look
        draft.rewardDescription = reward
    }
}

/// A published, immutable set of loyalty rules and card appearance.
struct ProgramVersion: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let businessID: UUID
    let version: Int
    let requiredPunches: Int
    let rewardDescription: String
    let design: CardDesign
    let publishedAt: Date
}

/// Editable, unpublished program settings.
struct ProgramDraft: Equatable, Sendable {
    /// Same 3–12 target the customer app uses for every card.
    static let punchRange = Place.punchRange
    static let rewardLimit = 60

    var requiredPunches: Int
    var rewardDescription: String
    var design: CardDesign

    static let starter = ProgramDraft(requiredPunches: 10, rewardDescription: "", design: .starter)

    init(requiredPunches: Int, rewardDescription: String, design: CardDesign) {
        self.requiredPunches = requiredPunches
        self.rewardDescription = rewardDescription
        self.design = design
    }

    init(version: ProgramVersion) {
        self.init(
            requiredPunches: version.requiredPunches,
            rewardDescription: version.rewardDescription,
            design: version.design
        )
    }

    /// Returns trimmed settings, or throws the first validation problem.
    func validated() throws -> ProgramDraft {
        var result = self
        result.rewardDescription = rewardDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.punchRange.contains(requiredPunches) else { throw PartnerError.invalidPunches }
        guard !result.rewardDescription.isEmpty else { throw PartnerError.missingReward }
        guard result.rewardDescription.count <= Self.rewardLimit else { throw PartnerError.rewardTooLong }
        do { try design.theme.validate() } catch { throw PartnerError.invalidTheme }
        return result
    }

    func matches(_ version: ProgramVersion) -> Bool {
        var trimmed = self
        trimmed.rewardDescription = rewardDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == ProgramDraft(version: version)
    }
}

enum CardStatus: String, Codable, Sendable {
    case active, completed
}

/// One customer's punch card. Once it has a punch, it keeps the rules of its version until complete.
struct LoyaltyCard: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let businessID: UUID
    let customerID: UUID
    /// Reassigned to a newly published version only while the card has no punches.
    var programVersionID: UUID
    var punches: Int
    var status: CardStatus
    let createdAt: Date
}

struct PunchEvent: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let businessID: UUID
    let cardID: UUID
    /// The validated external (NFC) event identifier, used to deduplicate retries.
    let eventID: String
    let occurredAt: Date
}

struct Reward: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let businessID: UUID
    let cardID: UUID
    let earnedAt: Date
    var redeemedAt: Date?
}

struct PartnerData: Codable, Equatable, Sendable {
    var business: Business?
    var versions: [ProgramVersion]
    var cards: [LoyaltyCard]
    var punches: [PunchEvent]
    var rewards: [Reward]

    static let empty = PartnerData(business: nil, versions: [], cards: [], punches: [], rewards: [])
}

enum ReportPeriod: String, CaseIterable, Identifiable, Sendable {
    case today = "Today"
    case week = "7D"
    case month = "30D"
    case quarter = "90D"
    case all = "All"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "Today"
        case .week: "Last 7 days"
        case .month: "Last 30 days"
        case .quarter: "Last 90 days"
        case .all: "All time"
        }
    }

    /// The inclusive start of the period, or `nil` for all time.
    func start(now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .today: calendar.startOfDay(for: now)
        case .week: calendar.date(byAdding: .day, value: -7, to: now)
        case .month: calendar.date(byAdding: .day, value: -30, to: now)
        case .quarter: calendar.date(byAdding: .day, value: -90, to: now)
        case .all: nil
        }
    }
}

/// How a published version is being used by customers' cards.
struct VersionUsage: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        /// New cards are issued under this version.
        case live
        /// No longer issued, but customers are still completing cards under it.
        case finishing
        /// No longer issued and no cards are still in progress.
        case retired
    }

    var status: Status
    /// Cards not yet complete, including fresh cards with no punches.
    var inProgress: Int
    var completed: Int
}

struct DashboardSummary: Equatable, Sendable {
    /// Lifetime unique customers holding any card from this business.
    var enrolledCardholders: Int
    var punches: Int
    var rewardsEarned: Int
    var rewardsRedeemed: Int

    static let zero = DashboardSummary(enrolledCardholders: 0, punches: 0, rewardsEarned: 0, rewardsRedeemed: 0)
}

enum PartnerError: LocalizedError, Equatable {
    case missingBusiness, missingName, nameTooLong, locationTooLong, invalidLogo
    case invalidPunches, missingReward, rewardTooLong, invalidTheme, unchangedProgram
    case storage(String)
    /// The account already has another business, and publishing would replace it.
    case accountHasBusiness(String)

    var errorDescription: String? {
        switch self {
        case .missingBusiness: "Set up your business first."
        case .missingName: "Enter your business name."
        case .nameTooLong: "Use \(Business.nameLimit) characters or fewer for the business name."
        case .locationTooLong: "Use \(Business.locationLimit) characters or fewer for the location."
        case .invalidLogo: "That image couldn't be used as a logo. Choose a different photo."
        case .invalidPunches: "Choose between \(ProgramDraft.punchRange.lowerBound) and \(ProgramDraft.punchRange.upperBound) punches."
        case .missingReward: "Describe the reward customers earn."
        case .rewardTooLong: "Use \(ProgramDraft.rewardLimit) characters or fewer for the reward."
        case .invalidTheme: "Card colors must provide at least 4.5:1 text contrast in light and dark mode."
        case .unchangedProgram: "This matches the published card. Make a change before publishing."
        case .accountHasBusiness(let name): "This account already has \(name) on JOEYY."
        case .storage(let message): "Couldn't save on this device: \(message)"
        }
    }
}

extension Place {
    /// A stand-in Place so the business preview renders with the customer app's own card views.
    static func businessPreview(name: String, location: String, requiredPunches: Int, reward: String) -> Place {
        Place(
            id: "business-preview", clientID: "", name: name, neighborhood: location, address: location,
            requiredPunches: min(max(requiredPunches, Place.punchRange.lowerBound), Place.punchRange.upperBound),
            rewardDescription: reward.isEmpty ? "Reward" : reward,
            website: "", cardStyle: .rail
        )
    }
}
