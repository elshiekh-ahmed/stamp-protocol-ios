import CryptoKit
import Foundation
import Observation
import UIKit

/// Business-side data, stored on this device as JSON. The name, location and published card are also saved on the
/// server, where customers find them. In the dev app so is
/// the photo. Activity and the logo are only here so far.
@MainActor
@Observable
final class PartnerStore {
    /// Placeholder owner identity: the server knows the owner from their sign-in, so it isn't kept here.
    nonisolated static let localOwnerSubject = "local-device-owner"

    private(set) var state: PartnerData
    private(set) var storageError: String?
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let now: () -> Date

    init(fileURL: URL, reset: Bool = false, now: @escaping () -> Date = { .now }) {
        self.fileURL = fileURL
        self.now = now
        if reset {
            try? FileManager.default.removeItem(at: fileURL)
            state = .empty
            return
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            state = .empty
            return
        }
        do {
            state = try JSONDecoder().decode(PartnerData.self, from: Data(contentsOf: fileURL))
        } catch {
            state = .empty
            storageError = AppConfiguration.isDevBuild
                ? "Saved data couldn't be read (\(error.localizedDescription)). Load the sample or set up your business to start again."
                : "Saved data couldn't be read (\(error.localizedDescription)). Set up your business to start again."
        }
    }

    static func fileURL(testing: Bool) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(testing ? "business-ui-tests.json" : "business-data.json")
    }

    // MARK: Business profile

    var business: Business? { state.business }

    @discardableResult
    func saveBusiness(name: String, location: String, logoPNG: Data?) throws -> Business {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let location = location.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw PartnerError.missingName }
        guard name.count <= Business.nameLimit else { throw PartnerError.nameTooLong }
        guard location.count <= Business.locationLimit else { throw PartnerError.locationTooLong }

        let business: Business
        if var existing = state.business {
            existing.name = name
            existing.location = location
            existing.logoPNG = logoPNG
            business = existing
        } else {
            business = Business(
                id: UUID(), ownerSubject: Self.localOwnerSubject, name: name,
                location: location, logoPNG: logoPNG, currentProgramVersionID: nil
            )
        }
        var next = state
        next.business = business
        try persist(next)
        return business
    }

    // MARK: Program versions

    var currentProgram: ProgramVersion? {
        guard let id = state.business?.currentProgramVersionID else { return nil }
        return state.versions.first { $0.id == id }
    }

    var versionsNewestFirst: [ProgramVersion] {
        guard let businessID = state.business?.id else { return [] }
        return state.versions.filter { $0.businessID == businessID }.sorted { $0.version > $1.version }
    }

    var nextVersionNumber: Int { (versionsNewestFirst.first?.version ?? 0) + 1 }

    func usage(of version: ProgramVersion) -> VersionUsage {
        var inProgress = 0
        var completed = 0
        for card in state.cards where card.programVersionID == version.id {
            if card.status == .completed { completed += 1 } else { inProgress += 1 }
        }
        let status: VersionUsage.Status = version.id == currentProgram?.id
            ? .live
            : (inProgress > 0 ? .finishing : .retired)
        return VersionUsage(status: status, inProgress: inProgress, completed: completed)
    }

    /// In-progress cards issued under versions that are no longer live.
    var cardsFinishingOlderVersions: Int {
        guard let business = state.business else { return 0 }
        return state.cards.filter {
            $0.businessID == business.id && $0.status == .active
                && $0.programVersionID != business.currentProgramVersionID
        }.count
    }

    /// What publishing a new version would do to cards that aren't complete yet.
    func publishImpact() -> (keepRules: Int, switchToNew: Int) {
        guard let businessID = state.business?.id else { return (0, 0) }
        var keep = 0
        var move = 0
        for card in state.cards where card.businessID == businessID && card.status == .active {
            if card.punches == 0 { move += 1 } else { keep += 1 }
        }
        return (keep, move)
    }

    /// Publishes a new immutable version. Cards with punches keep their version until complete;
    /// cards with no punches yet switch to the new version, since no progress is lost.
    @discardableResult
    func publish(_ draft: ProgramDraft) throws -> ProgramVersion {
        guard var business = state.business else { throw PartnerError.missingBusiness }
        let settings = try draft.validated()
        if let currentProgram, settings.matches(currentProgram) { throw PartnerError.unchangedProgram }

        let version = ProgramVersion(
            id: UUID(), businessID: business.id, version: nextVersionNumber,
            requiredPunches: settings.requiredPunches, rewardDescription: settings.rewardDescription,
            design: settings.design, publishedAt: now()
        )
        business.currentProgramVersionID = version.id
        var next = state
        next.versions.append(version)
        next.business = business
        for index in next.cards.indices
        where next.cards[index].businessID == business.id
            && next.cards[index].status == .active && next.cards[index].punches == 0 {
            next.cards[index].programVersionID = version.id
        }
        try persist(next)
        return version
    }

    // MARK: On the server

    /// The made-up sample business is never sent to the server.
    var isSample: Bool {
        #if JOEYY_DEV
        return business?.id == SampleData.noremaBusinessID
        #else
        return false
        #endif
    }

    /// Customers can't find the business yet, or still see its old name or location.
    var isBehindOnline: Bool { isPhotoBehindOnline || areDetailsBehindOnline }

    /// The published card has a photo that was never sent.
    var isPhotoBehindOnline: Bool {
        guard AppConfiguration.sharesPhotos, let business, !isSample, let currentProgram else { return false }
        return currentProgram.design.coverJPEG != nil && business.photoVersionID != currentProgram.id
    }

    private var areDetailsBehindOnline: Bool {
        guard let business, !isSample else { return false }
        return business.online?.name != business.name || business.online?.location != business.location
    }

    /// Publishes on the server first, so this phone never says a card is live when customers can't find it.
    /// Returns the new version, or nil when the card was already published on this phone and only had to be sent.
    @discardableResult
    func publishOnline(_ draft: ProgramDraft, api: any BusinessAPI, token: String, replacing: Bool = false) async throws -> ProgramVersion? {
        guard let business else { throw PartnerError.missingBusiness }
        let settings = try draft.validated()
        if !replacing, let existing = try await api.business(token: token), existing.id != business.online?.id,
           // The same details are this business, from a try that was cut short.
           existing.name != business.name || existing.location != business.location {
            throw PartnerError.accountHasBusiness(existing.name)
        }
        let online = try await api.saveBusiness(name: business.name, location: business.location, token: token)
        func send(coverKey: String?) async throws {
            try await api.publish(PublishedPlace.Program(
                requiredPunches: settings.requiredPunches, rewardDescription: settings.rewardDescription,
                theme: .init(settings.design.theme, coverKey: coverKey)
            ), token: token)
        }
        if AppConfiguration.sharesPhotos, let photo = settings.design.coverJPEG {
            let digest = Data(SHA256.hash(data: photo)), sent = business.uploadedPhoto
            do {
                if let sent, sent.digest == digest, sent.businessID == online.id { try await send(coverKey: sent.key) }
                else { try await send(coverKey: upload(photo, digest: digest, for: online.id, api: api, token: token)) }
            } catch AuthError.server(let code, _) where code == "unknownImage" {
                // The server clears out photos that no card used for a while.
                try await send(coverKey: upload(photo, digest: digest, for: online.id, api: api, token: token))
            }
        } else {
            try await send(coverKey: nil)
        }
        try setOnline(online)
        let version = currentProgram.map(settings.matches) == true ? nil : try publish(settings)
        var next = state
        next.business?.photoVersionID = currentProgram?.id
        try persist(next)
        return version
    }

    /// Remembered straight away, so trying again after a failed publish doesn't upload it twice.
    private func upload(_ photo: Data, digest: Data, for businessID: UUID, api: any BusinessAPI, token: String) async throws -> String {
        let key = try await api.uploadPhoto(photo, token: token)
        var next = state
        next.business?.uploadedPhoto = UploadedPhoto(businessID: businessID, digest: digest, key: key)
        try persist(next)
        return key
    }

    /// Sends a changed name or location to a business customers can already find.
    func updateOnline(api: any BusinessAPI, token: String) async throws {
        guard let business, let known = business.online, areDetailsBehindOnline else { return }
        // Signed in to another account since: leave that account's business alone.
        guard try await api.business(token: token)?.id == known.id else { throw PartnerError.missingBusiness }
        try setOnline(await api.saveBusiness(name: business.name, location: business.location, token: token))
    }

    private func setOnline(_ online: OnlineBusiness) throws {
        var next = state
        next.business?.online = online
        try persist(next)
    }

    // MARK: Dashboard

    /// Rewards earned on full cards that customers haven't redeemed yet, across all time.
    /// A full card never blocks collecting: the next stamp starts a new card and the reward keeps waiting.
    var rewardsWaiting: Int {
        guard let businessID = state.business?.id else { return 0 }
        return state.rewards.filter { $0.businessID == businessID && $0.redeemedAt == nil }.count
    }

    /// Customers holding more than one unredeemed reward.
    var customersWithStackedRewards: Int {
        guard let businessID = state.business?.id else { return 0 }
        let cardOwners = Dictionary(
            state.cards.filter { $0.businessID == businessID }.map { ($0.id, $0.customerID) },
            uniquingKeysWith: { first, _ in first }
        )
        let waiting = state.rewards.filter { $0.businessID == businessID && $0.redeemedAt == nil }
        let perCustomer = Dictionary(grouping: waiting.compactMap { cardOwners[$0.cardID] }, by: { $0 })
        return perCustomer.values.filter { $0.count > 1 }.count
    }

    func summary(for period: ReportPeriod) -> DashboardSummary {
        let end = now()
        return summary(from: period.start(now: end), to: end)
    }

    /// Counts activity where `from <= timestamp < to`. Enrollment is always lifetime.
    func summary(from start: Date?, to end: Date) -> DashboardSummary {
        guard let businessID = state.business?.id else { return .zero }
        func inRange(_ date: Date) -> Bool {
            (start.map { date >= $0 } ?? true) && date < end
        }
        let cards = state.cards.filter { $0.businessID == businessID }
        let rewards = state.rewards.filter { $0.businessID == businessID }
        return DashboardSummary(
            enrolledCardholders: Set(cards.map(\.customerID)).count,
            punches: state.punches.filter { $0.businessID == businessID && inRange($0.occurredAt) }.count,
            rewardsEarned: rewards.filter { inRange($0.earnedAt) }.count,
            rewardsRedeemed: rewards.filter { $0.redeemedAt.map(inRange) ?? false }.count
        )
    }

    // MARK: Prototype data

    #if JOEYY_DEV
    func loadNoremaSample() {
        let logo = UIImage(named: "NoremaLogo")?.pngData()
        do {
            try persist(SampleData.norema(now: now(), logoPNG: logo))
        } catch {
            storageError = error.localizedDescription
        }
    }
    #endif

    func startOver() {
        do {
            try persist(.empty)
        } catch {
            storageError = error.localizedDescription
        }
    }

    private func persist(_ next: PartnerData) throws {
        do {
            let encoded = try JSONEncoder().encode(next)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try encoded.write(to: fileURL, options: .atomic)
        } catch {
            throw PartnerError.storage(error.localizedDescription)
        }
        state = next
        storageError = nil
    }
}

enum LogoProcessor {
    /// Downscales a picked image to a square-friendly PNG no larger than `maxDimension` points.
    static func normalizedPNG(from data: Data, maxDimension: CGFloat = 512) -> Data? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, maxDimension / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
