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
    /// Getting-started steps the owner ticks off. The others follow from what's saved.
    var doneSteps: Set<String>? = nil
}

/// Where a new owner is before the first publish.
struct BusinessSetup: Codable, Equatable, Sendable {
    var name = ""
    var location = ""
    var logoPNG: Data?
    /// The ready card being changed, and every card changed so far by its name.
    var card: String?
    var drafts: [String: ProgramDraft] = [:]
    /// Chosen by the owner, so picking another stamp leaves it alone. Missing in cards saved by older versions.
    var ownColor: Bool? = nil
    var ownReward: Bool? = nil
}

/// Unpublished changes in the card maker.
struct CardEdit: Codable, Equatable, Sendable {
    /// The live version they started from. After another publish they no longer apply.
    var basedOn: UUID?
    var draft: ProgramDraft
    var card: String?
    var drafts: [String: ProgramDraft] = [:]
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

/// A finished card to start from, so a new business never faces an empty one. Everything on it can be changed.
struct ReadyCard: Identifiable, Hashable, Sendable {
    enum Group: String, CaseIterable, Identifiable, Sendable {
        case all = "All", coffee = "Coffee", boba = "Boba", bakery = "Bakery", services = "Shops & services"
        var id: String { rawValue }
    }

    let name: String
    let groups: Set<Group>
    let palette: String
    var mood = CardMood.dark
    var products: [CardProduct] = []
    let punch: PunchShape
    var look = CardLook.slopes
    let reward: String

    var id: String { name }

    /// The first six are what a new owner sees before “See all”.
    static let all = [
        ReadyCard(name: "Lattes", groups: [.coffee], palette: "Red",
                  products: [.latteHeart, .latteRosetta, .latteTulip, .americano], punch: .cup, reward: "Latte"),
        // Says nothing about what a business sells, so nobody has to fit a category.
        ReadyCard(name: "Any business", groups: [.services], palette: "Tan", mood: .light,
                  products: [.tokenStar, .tokenLeaf, .tokenCheck, .tokenSun], punch: .star, reward: "Gift"),
        ReadyCard(name: "Boba tea", groups: [.boba], palette: "Plum",
                  products: [.bobaMilk, .bobaStrawberry, .bobaMatcha, .bobaThai], punch: .cup, reward: "Boba tea"),
        ReadyCard(name: "Coffee and pastries", groups: [.coffee, .bakery], palette: "Orange",
                  products: [.togoRed, .croissantPlain, .icedLatte, .cookieChip], punch: .cup, reward: "Coffee or pastry"),
        ReadyCard(name: "Iced coffee", groups: [.coffee], palette: "Blue", mood: .bright,
                  products: [.icedLatte, .coldBrew, .icedCaramel, .icedMocha], punch: .cup, reward: "Iced coffee"),
        ReadyCard(name: "Doughnuts", groups: [.bakery], palette: "Blue",
                  products: [.doughnutPink, .doughnutChocolate, .doughnutVanilla, .doughnutCherry], punch: .bread, reward: "Doughnut"),
        ReadyCard(name: "Your logo", groups: [.services], palette: "Blue",
                  products: [.tokenLogo], punch: .star, reward: "Gift"),
        ReadyCard(name: "Pastries", groups: [.bakery], palette: "Rose", mood: .bright,
                  products: [.croissantPlain, .cookieChip, .croissantChocolate, .cookieCocoa], punch: .bread, reward: "Pastry"),
        ReadyCard(name: "Coffee to go", groups: [.coffee], palette: "Green",
                  products: [.togoRed, .togoPink, .togoBlue, .togoGreen], punch: .cup, reward: "Coffee"),
        ReadyCard(name: "Coffee and doughnuts", groups: [.coffee, .bakery], palette: "Tan", mood: .light,
                  products: [.latteHeart, .doughnutPink, .latteTulip, .doughnutChocolate], punch: .cup, reward: "Latte or doughnut"),
        ReadyCard(name: "Cafe", groups: [.coffee], palette: "Orange", punch: .bean, look: .slopes, reward: "Espresso"),
        ReadyCard(name: "Bookshop", groups: [.services], palette: "Blue",
                  products: [.tokenLogo, .tokenStar], punch: .book, look: .cutOut, reward: "Paperback"),
        ReadyCard(name: "Barber", groups: [.services], palette: "Red",
                  products: [.tokenLogo, .tokenCheck], punch: .scissors, look: .stripes, reward: "Haircut"),
        ReadyCard(name: "Florist", groups: [.services], palette: "Rose", mood: .light,
                  products: [.tokenLogo, .tokenLeaf], punch: .flower, look: .print, reward: "Bouquet"),
        ReadyCard(name: "Pet shop", groups: [.services], palette: "Green",
                  products: [.tokenLogo, .tokenStar], punch: .paw, look: .bigStamp, reward: "Treat bag"),
        ReadyCard(name: "Spa", groups: [.services], palette: "Green", mood: .light,
                  products: [.tokenLogo, .tokenSun], punch: .leaf, look: .waves, reward: "Massage"),
        ReadyCard(name: "Big name", groups: [.services], palette: "Plum", punch: .star, look: .bigName, reward: ""),
    ]

    static func cards(in group: Group) -> [ReadyCard] { group == .all ? all : all.filter { $0.groups.contains(group) } }

    /// The finished card. Lettering and motion are the business's own, so they stay.
    func draft(from current: ProgramDraft) -> ProgramDraft {
        var draft = current
        CardPalette.all.first { $0.name == palette }?.apply(to: &draft.design.theme)
        draft.design.theme.cardMood = mood
        draft.design.theme.punchShape = punch
        draft.design.theme.cardLook = look
        draft.design.theme.products = products.isEmpty ? nil : products
        draft.design.coverJPEG = nil
        draft.rewardDescription = reward
        return draft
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
struct ProgramDraft: Codable, Equatable, Sendable {
    /// Same 3–12 target the customer app uses for every card.
    static let punchRange = Place.punchRange
    static let rewardLimit = 60

    var requiredPunches: Int
    var rewardDescription: String
    var design: CardDesign

    static let starter = ProgramDraft(requiredPunches: 8, rewardDescription: "", design: .starter)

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

    /// The logo stamp is on the card but there's no logo. A shop's own shape, like scissors, is a finished stamp too.
    func needsLogo(_ logo: Data?) -> Bool {
        logo == nil && design.coverJPEG == nil && design.theme.products?.contains(.tokenLogo) == true && !design.theme.punchShape.isTradeMark
    }

    /// A star where the logo would have been.
    mutating func useStarForLogo() {
        guard var products = design.theme.products, let index = products.firstIndex(of: .tokenLogo) else { return }
        if products.contains(.tokenStar) { products.remove(at: index) } else { products[index] = .tokenStar }
        design.theme.products = products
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
    /// A first card that isn't published yet, kept so closing the app never loses it.
    var setup: BusinessSetup? = nil
    /// Changes to the live card that aren't published yet, kept for the same reason.
    var edit: CardEdit? = nil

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

extension PunchShape {
    /// Says what a business does, so a seal with it looks finished without a logo.
    var isTradeMark: Bool { [.scissors, .flower, .paw, .leaf, .book].contains(self) }
}

extension PartnerError {
    /// The server keeps the business and only changes what it's called, so its customers come along.
    static func replaceMessage(_ name: String?) -> String {
        let name = name ?? "another business"
        return "This account already has \(name) on JOEYY. Publishing gives it this name, address and card. Customers of \(name) keep their stamps, and will see the new name."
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
