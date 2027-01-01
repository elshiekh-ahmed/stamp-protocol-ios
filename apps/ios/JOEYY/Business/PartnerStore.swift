import CryptoKit
import Foundation
import Observation
import UIKit

/// Business-side data, stored on this device as JSON. The name, location and published card are also saved on the
/// server, where customers find them. In the dev app so are
/// the pictures. Activity is only here so far.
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

    // MARK: Getting started

    func saveSetup(_ setup: BusinessSetup?) {
        guard state.setup != setup else { return }
        var next = state
        next.setup = setup
        do { try persist(next) } catch { storageError = error.localizedDescription }
    }

    func saveEdit(_ edit: CardEdit?) {
        guard state.edit != edit else { return }
        var next = state
        next.edit = edit
        do { try persist(next) } catch { storageError = error.localizedDescription }
    }

    func finish(_ step: StartStep) {
        guard state.business != nil else { return }
        var next = state
        next.business?.doneSteps = (state.business?.doneSteps ?? []).union([step.rawValue])
        do { try persist(next) } catch { storageError = error.localizedDescription }
    }

    func isDone(_ step: StartStep) -> Bool {
        switch step {
        case .card: currentProgram != nil
        case .location: business?.location.isEmpty == false
        case .logo: business?.logoPNG != nil
        case .tryIt, .stand: business?.doneSteps?.contains(step.rawValue) == true
        }
    }

    /// Brings back the business an account already has, with its card and pictures. False when it has none.
    func restore(api: any BusinessAPI, token: String) async throws -> Bool {
        guard let online = try await api.business(token: token) else { return false }
        let found = try await api.places(matching: online.id.uuidString).first { $0.id == online.id }
        func picture(_ key: String?) async throws -> Data? {
            guard AppConfiguration.sharesPhotos, let key else { return nil }
            return try await api.photo(key)
        }
        // All of it or none of it, so publishing later never removes a picture that failed to load.
        let logo = try await picture(online.logoKey), store = try await picture(online.storePhotoKey)
        let coverKey = found?.program.theme.coverKey, cover = try await picture(coverKey)
        var business = Business(id: UUID(), ownerSubject: Self.localOwnerSubject, name: online.name, location: online.location,
                                logoPNG: logo, storePhotoJPEG: store, online: online)
        var sent: [String: UploadedPhoto] = [:]
        if let logo, let key = online.logoKey { sent[PictureKind.logo.rawValue] = UploadedPhoto(businessID: online.id, digest: Self.digest(logo), key: key) }
        if let store, let key = online.storePhotoKey { sent[PictureKind.store.rawValue] = UploadedPhoto(businessID: online.id, digest: Self.digest(store), key: key) }
        business.uploadedPictures = sent
        var next = PartnerData.empty
        next.setup = state.setup
        if let program = found?.program, let theme = program.theme.merchantTheme {
            var design = CardDesign.starter
            design.theme = theme
            design.theme.coverURL = nil
            design.coverJPEG = cover
            let version = ProgramVersion(id: UUID(), businessID: business.id, version: 1, requiredPunches: program.requiredPunches,
                                         rewardDescription: program.rewardDescription, design: design, publishedAt: now())
            next.versions = [version]
            next.setup = nil
            business.currentProgramVersionID = version.id
            business.photoVersionID = version.id
            if let cover, let coverKey { business.uploadedPhoto = UploadedPhoto(businessID: online.id, digest: Self.digest(cover), key: coverKey) }
        }
        next.business = business
        try persist(next)
        return true
    }

    /// The picture on this phone that belongs to the business itself. The card's own is in its design.
    func picture(_ kind: PictureKind) -> Data? {
        switch kind {
        case .logo: business?.logoPNG
        case .store: business?.storePhotoJPEG
        case .cover: nil
        }
    }

    func savePicture(_ data: Data?, kind: PictureKind) throws {
        guard state.business != nil else { throw PartnerError.missingBusiness }
        var next = state
        switch kind {
        case .logo: next.business?.logoPNG = data
        case .store: next.business?.storePhotoJPEG = data
        case .cover: return
        }
        try persist(next)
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
    var isBehindOnline: Bool { isPhotoBehindOnline || areDetailsBehindOnline || arePicturesBehindOnline }

    /// The published card has a photo that was never sent.
    var isPhotoBehindOnline: Bool {
        guard AppConfiguration.sharesPhotos, let business, !isSample, let currentProgram else { return false }
        return currentProgram.design.coverJPEG != nil && business.photoVersionID != currentProgram.id
    }

    /// Customers don't see the logo or store photo as it is on this phone.
    var arePicturesBehindOnline: Bool {
        guard AppConfiguration.sharesPhotos, let business, !isSample else { return false }
        func behind(_ kind: PictureKind, _ key: String?) -> Bool {
            guard let data = picture(kind) else { return key != nil }
            let sent = business.uploadedPictures?[kind.rawValue]
            return key == nil || sent?.key != key || sent?.digest != Self.digest(data)
        }
        return behind(.logo, business.online?.logoKey) || behind(.store, business.online?.storePhotoKey)
    }

    private static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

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
        var online = try await api.saveBusiness(name: business.name, location: business.location, pictures: nil, token: token)
        online = try await sendPictures(to: online, api: api, token: token)
        func send(coverKey: String?) async throws {
            try await api.publish(PublishedPlace.Program(
                requiredPunches: settings.requiredPunches, rewardDescription: settings.rewardDescription,
                theme: .init(settings.design.theme, coverKey: coverKey)
            ), token: token)
        }
        if AppConfiguration.sharesPhotos, let photo = settings.design.coverJPEG {
            let digest = Self.digest(photo), sent = business.uploadedPhoto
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

    /// Uploads the logo and store photo if the server doesn't have them yet, and gives them to the business.
    private func sendPictures(to online: OnlineBusiness, api: any BusinessAPI, token: String) async throws -> OnlineBusiness {
        guard AppConfiguration.sharesPhotos else { return online }
        func key(_ kind: PictureKind) async throws -> String? {
            guard let data = picture(kind) else { return nil }
            let digest = Self.digest(data)
            if let sent = state.business?.uploadedPictures?[kind.rawValue], sent.digest == digest, sent.businessID == online.id { return sent.key }
            let key: String
            do { key = try await api.uploadPhoto(data, kind: kind, token: token) }
            // A server from before store photos. The rest is still published, and this one stays on the phone.
            catch AuthError.server(let code, _) where code == "invalidImageKind" { return nil }
            // Remembered straight away, so trying again after a failed publish doesn't upload it twice.
            var next = state
            var uploaded = next.business?.uploadedPictures ?? [:]
            uploaded[kind.rawValue] = UploadedPhoto(businessID: online.id, digest: digest, key: key)
            next.business?.uploadedPictures = uploaded
            try persist(next)
            return key
        }
        func save() async throws -> OnlineBusiness {
            let pictures = BusinessPictures(logoKey: try await key(.logo), storePhotoKey: try await key(.store))
            guard pictures != online.pictures else { return online }
            return try await api.saveBusiness(name: online.name, location: online.location, pictures: pictures, token: token)
        }
        do { return try await save() }
        catch AuthError.server(let code, _) where code == "unknownImage" {
            // The server clears out uploads that nothing used for a while.
            var next = state
            next.business?.uploadedPictures = nil
            try persist(next)
            return try await save()
        }
    }

    /// Remembered straight away, so trying again after a failed publish doesn't upload it twice.
    private func upload(_ photo: Data, digest: Data, for businessID: UUID, api: any BusinessAPI, token: String) async throws -> String {
        let key = try await api.uploadPhoto(photo, kind: .cover, token: token)
        var next = state
        next.business?.uploadedPhoto = UploadedPhoto(businessID: businessID, digest: digest, key: key)
        try persist(next)
        return key
    }

    /// Sends a changed name, location, logo or store photo to a business customers can already find.
    func updateOnline(api: any BusinessAPI, token: String) async throws {
        guard let business, let known = business.online, areDetailsBehindOnline || arePicturesBehindOnline else { return }
        // Signed in to another account since: leave that account's business alone.
        guard try await api.business(token: token)?.id == known.id else { throw PartnerError.missingBusiness }
        let online = try await api.saveBusiness(name: business.name, location: business.location, pictures: nil, token: token)
        try setOnline(await sendPictures(to: online, api: api, token: token))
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
