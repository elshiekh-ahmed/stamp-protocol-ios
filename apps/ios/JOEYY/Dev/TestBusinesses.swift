#if JOEYY_DEV
import Foundation
import Observation

/// The test businesses made on this phone. Each is a real business on the dev server, made from just a name, with
/// its own saved session, so customers in JOEYY Dev on any phone can find its card. Separate from `AccountStore`:
/// signing in is untouched.
///
/// One is open at a time, and `PartnerStore` shows it. When none is, the store shows the business kept only on this
/// phone (one set up before, or the Norema Cafe sample), which is never uploaded.
///
/// Every change goes to the server first and to the phone second, so a failure never looks saved.
@MainActor
@Observable
final class TestBusinesses {
    struct Entry: Codable, Identifiable, Equatable, Sendable {
        let id: UUID
        var name: String
    }

    private struct Index: Codable {
        var entries: [Entry]
        var openID: UUID?
    }

    private(set) var entries: [Entry] = []
    private(set) var openID: UUID?
    /// A change is on its way to the server. Switching waits, so the answer is saved to the right business.
    private(set) var isBusy = false
    /// A problem to show the person, wherever they are.
    var notice: String?

    /// The business kept only on this phone, if there is one.
    var onPhoneName: String? { openID == nil ? store.business?.name : closedOnPhoneName }
    var isOpen: Bool { openID != nil }

    private var closedOnPhoneName: String?
    @ObservationIgnored private let store: PartnerStore
    @ObservationIgnored private let api: any DevCardAPI
    @ObservationIgnored private let sessions: any SecureStore
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let onPhoneURL: URL
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var accessTokens: [UUID: (token: String, expiresAt: Date)] = [:]
    /// The last image sent, so trying again after a failure doesn't send it twice.
    @ObservationIgnored private var lastUpload: (business: UUID, kind: ImageKind, data: Data, key: String)?

    /// - Parameter store: The business side's store, showing the business kept only on this phone.
    init(
        store: PartnerStore, api: any DevCardAPI, sessions: any SecureStore, directory: URL,
        reset: Bool = false, now: @escaping () -> Date = { .now }
    ) {
        self.store = store
        self.api = api
        self.sessions = sessions
        self.directory = directory
        self.now = now
        onPhoneURL = store.fileURL
        if reset { try? FileManager.default.removeItem(at: directory) }
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return }
        do {
            let saved = try JSONDecoder().decode(Index.self, from: Data(contentsOf: indexURL))
            entries = saved.entries
            if let id = saved.openID, entries.contains(where: { $0.id == id }) {
                closedOnPhoneName = store.business?.name
                store.open(fileURL(id))
                openID = id
            }
        } catch {
            notice = "The list of test businesses couldn't be read (\(error.localizedDescription))."
        }
    }

    // MARK: Create, switch, delete

    /// Makes a business on the dev server and opens it.
    func create(name: String) async throws {
        let (name, _) = try PartnerStore.validated(name: name, location: "")
        try await working {
            let made = try await api.createBusiness(name: name)
            let id = made.business.id
            do {
                try save(made.session, for: id)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                entries.append(Entry(id: id, name: made.business.name))
                try show(id)
                try store.saveBusiness(name: made.business.name, location: "", logoPNG: nil, id: id)
            } catch {
                // This phone couldn't keep it, so don't leave it on the server where nobody can edit it.
                try? await api.deleteBusiness(token: made.session.accessToken)
                try? forget(id)
                throw error
            }
        }
    }

    /// Opens another business, or with nil the one kept only on this phone.
    func open(_ id: UUID?) {
        guard !isBusy, id != openID, id == nil || entries.contains(where: { $0.id == id }) else { return }
        do { try show(id) } catch { notice = error.localizedDescription }
    }

    /// Opens the Norema Cafe sample. It replaces the business kept only on this phone, never a test business.
    func loadSample() {
        guard !isBusy else { return }
        open(nil)
        guard openID == nil else { return }
        store.loadNoremaSample()
    }

    /// Deletes the open test business from the server and this phone.
    func deleteOpen() async throws {
        let id = try openBusiness()
        try await working {
            do {
                try await api.deleteBusiness(token: accessToken(for: id))
            } catch TestBusinessError.sessionEnded {
                notice = "Removed from this phone. Its card may still be on the dev server, because this phone can no longer change it."
            }
            try forget(id)
        }
    }

    // MARK: Save and publish

    func save(name: String, location: String, logoPNG: Data?) async throws {
        let id = try openBusiness()
        let (name, location) = try PartnerStore.validated(name: name, location: location)
        try await working {
            let token = try await accessToken(for: id)
            let logo: LogoChange
            if logoPNG == store.business?.logoPNG {
                logo = .keep
            } else if let logoPNG {
                logo = .set(try await upload(logoPNG, kind: .logo, for: id, token: token))
            } else {
                logo = .remove
            }
            try await api.saveBusiness(name: name, location: location, logo: logo, token: token)
            try store.saveBusiness(name: name, location: location, logoPNG: logoPNG)
            if let index = entries.firstIndex(where: { $0.id == id }) {
                entries[index].name = name
                try saveIndex()
            }
        }
    }

    @discardableResult
    func publish(_ draft: ProgramDraft) async throws -> ProgramVersion {
        let id = try openBusiness()
        let draft = try draft.validated()
        if let current = store.currentProgram, draft.matches(current) { throw PartnerError.unchangedProgram }
        return try await working {
            let token = try await accessToken(for: id)
            var coverKey: String?
            if let cover = draft.design.coverJPEG {
                coverKey = try await upload(cover, kind: .cover, for: id, token: token)
            }
            let card: ServerCard
            do {
                card = try await api.publish(draft, coverKey: coverKey, token: token)
            } catch AuthError.server(let code, _) where code == "unchangedProgram" {
                // An earlier try got through, but its answer never reached this phone.
                card = try await api.currentCard(token: token)
            }
            return try store.publish(draft, id: card.versionId, version: card.version, publishedAt: card.publishedAt.date)
        }
    }

    // MARK: Helpers

    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private func fileURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }

    private func openBusiness() throws -> UUID {
        guard let openID, store.business?.id == openID else { throw PartnerError.missingBusiness }
        return openID
    }

    private func working<Result>(_ work: () async throws -> Result) async throws -> Result {
        guard !isBusy else { throw TestBusinessError.busy }
        isBusy = true
        defer { isBusy = false }
        return try await work()
    }

    private func show(_ id: UUID?) throws {
        if openID == nil { closedOnPhoneName = store.business?.name }
        openID = id
        store.open(id.map(fileURL) ?? onPhoneURL)
        try saveIndex()
    }

    /// Drops a business from this phone, then opens another test business, or the one kept only on this phone.
    private func forget(_ id: UUID) throws {
        entries.removeAll { $0.id == id }
        accessTokens[id] = nil
        try? sessions.write(nil, for: id.uuidString)
        if openID == id { try show(entries.last?.id) } else { try saveIndex() }
        try? FileManager.default.removeItem(at: fileURL(id))
    }

    private func saveIndex() throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(Index(entries: entries, openID: openID)).write(to: indexURL, options: .atomic)
        } catch {
            throw PartnerError.storage(error.localizedDescription)
        }
    }

    private func upload(_ data: Data, kind: ImageKind, for id: UUID, token: String) async throws -> String {
        if let lastUpload, lastUpload.business == id, lastUpload.kind == kind, lastUpload.data == data {
            return lastUpload.key
        }
        let key = try await api.uploadImage(data, kind: kind, token: token)
        lastUpload = (id, kind, data, key)
        return key
    }

    /// A valid access token, refreshed when it has less than a minute left. Only called from `working`, so two
    /// refreshes never overlap: the server ends a session when a used refresh token comes back.
    private func accessToken(for id: UUID) async throws -> String {
        if let cached = accessTokens[id], cached.expiresAt.timeIntervalSince(now()) > 60 { return cached.token }
        guard let data = sessions.read(id.uuidString) else { throw TestBusinessError.sessionEnded }
        do {
            let tokens = try await api.refresh(String(decoding: data, as: UTF8.self))
            try save(tokens, for: id)
            return tokens.accessToken
        } catch AuthError.signedOut {
            throw TestBusinessError.sessionEnded
        }
    }

    private func save(_ tokens: TokenResponse, for id: UUID) throws {
        try sessions.write(Data(tokens.refreshToken.utf8), for: id.uuidString)
        accessTokens[id] = (tokens.accessToken, now().addingTimeInterval(TimeInterval(tokens.expiresIn)))
    }
}

enum TestBusinessError: LocalizedError, Equatable {
    case busy, sessionEnded

    var errorDescription: String? {
        switch self {
        case .busy: "Still saving the last change. Try again in a moment."
        case .sessionEnded: "This phone can no longer change this test business. Make a new one."
        }
    }
}
#endif
