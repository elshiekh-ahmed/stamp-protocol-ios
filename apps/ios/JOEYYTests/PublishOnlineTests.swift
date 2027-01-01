import XCTest
@testable import JOEYY

/// Publishing a business's card on the server, and finding it again as a customer.
@MainActor
final class PublishOnlineTests: XCTestCase {
    private var file: URL!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        defaults = UserDefaults(suiteName: "PublishOnlineTests")
        defaults.removePersistentDomain(forName: "PublishOnlineTests")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: file)
        PublishedPlaces.load(from: defaults, reset: true)
        super.tearDown()
    }

    /// The server, with switches for what can go wrong.
    private actor Server: BusinessAPI {
        var saved: OnlineBusiness?
        var program: PublishedPlace.Program?
        var refuses = false
        var photos: [String: Data] = [:]
        var uploads = 0
        var beforeStorePhotos = false

        init(saved: OnlineBusiness? = nil) { self.saved = saved }
        func refuse(_ value: Bool) { refuses = value }
        func forgetPhotos() { photos = [:] }
        func setBeforeStorePhotos(_ value: Bool) { beforeStorePhotos = value }
        func uploadPhoto(_ data: Data, kind: PictureKind, token: String) throws -> String {
            if beforeStorePhotos, kind == .store { throw AuthError.server(code: "invalidImageKind", message: "") }
            uploads += 1
            let key = "businesses/\(saved!.id)/\(kind.rawValue)/\(UUID())"
            photos[key] = data
            return key
        }
        func photo(_ key: String) throws -> Data {
            guard let photo = photos[key] else { throw BrandingError.unavailable }
            return photo
        }
        func business(token: String) -> OnlineBusiness? { saved }
        func walletCard(for place: UUID, stamps: Int, rewards: Int) -> Data { Data() }
        func saveBusiness(name: String, location: String, pictures: BusinessPictures?, token: String) throws -> OnlineBusiness {
            for key in [pictures?.logoKey, pictures?.storePhotoKey].compactMap(\.self) where photos[key] == nil {
                throw AuthError.server(code: "unknownImage", message: "")
            }
            let pictures = pictures ?? saved?.pictures
            let business = OnlineBusiness(id: saved?.id ?? UUID(), name: name, location: location,
                                          logoKey: pictures?.logoKey, storePhotoKey: pictures?.storePhotoKey)
            saved = business
            return business
        }
        func publish(_ program: PublishedPlace.Program, token: String) throws {
            if refuses { throw AuthError.network }
            if let key = program.theme.coverKey, photos[key] == nil { throw AuthError.server(code: "unknownImage", message: "") }
            self.program = program
        }
        func places(matching query: String) -> [PublishedPlace] {
            guard let saved, let program else { return [] }
            return [PublishedPlace(id: saved.id, name: saved.name, location: saved.location, program: program,
                                   logoKey: saved.logoKey, storePhotoKey: saved.storePhotoKey)]
        }
    }

    private func draft() -> ProgramDraft {
        var draft = ReadyCard.all.first { $0.name == "Bookshop" }!.draft(from: .starter)
        draft.design.theme.cardMood = .light
        draft.design.theme.typeface = .serif
        return draft
    }

    func testACardKeepsItsProductsAndSkipsOnesThisVersionDoesNotKnow() throws {
        let theme = ReadyCard.all.first { $0.name == "Boba tea" }!.draft(from: .starter).design.theme
        let sent = try JSONEncoder().encode(PublishedPlace.Theme(theme))
        XCTAssertEqual(try JSONDecoder().decode(PublishedPlace.Theme.self, from: sent).merchantTheme, theme)
        let newer = String(decoding: sent, as: UTF8.self).replacingOccurrences(of: "bobaMilk", with: "smoothie")
        XCTAssertEqual(try JSONDecoder().decode(PublishedPlace.Theme.self, from: Data(newer.utf8)).merchantTheme?.products,
                       [.bobaStrawberry, .bobaMatcha, .bobaThai])
    }

    func testACardSavedWithTheFirstHeartAndSmileyOpensWithTodaysSeals() throws {
        let saved = Data(#"["tokenStar","tokenHeart","tokenCheck","tokenSmile"]"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode([CardProduct].self, from: saved), [.tokenStar, .tokenLeaf, .tokenCheck, .tokenSun])
        XCTAssertThrowsError(try JSONDecoder().decode([CardProduct].self, from: Data(#"["tokenSurfboard"]"#.utf8)))
    }

    func testAPublishedCardIsFoundExactlyAsItWasDesigned() async throws {
        let store = PartnerStore(fileURL: file), server = Server()
        try store.saveBusiness(name: "Elm Street Books", location: "Fremont, Seattle", logoPNG: nil)
        XCTAssertTrue(store.isBehindOnline)
        try await store.publishOnline(draft(), api: server, token: "t")
        XCTAssertFalse(store.isBehindOnline)
        XCTAssertEqual(store.currentProgram?.version, 1)
        XCTAssertFalse(PartnerStore(fileURL: file).isBehindOnline, "Remembered for the next launch")

        // As a customer: through JSON, like the real server.
        let data = try JSONEncoder().encode(await server.places(matching: "elm"))
        let found = try XCTUnwrap(JSONDecoder().decode([PublishedPlace].self, from: data).first)
        XCTAssertEqual(found.place.name, "Elm Street Books")
        XCTAssertEqual(found.place.rewardDescription, "Paperback")
        XCTAssertEqual(MerchantTheme.sample(for: found.place), draft().design.theme)

        // Added, it's on Home now and after the next launch, and follows the business's changes.
        let cards = LoyaltyStore(defaults: defaults, reset: true)
        cards.join(found)
        XCTAssertTrue(cards.activePlaces.contains(found.place))
        let again = LoyaltyStore(defaults: defaults)
        XCTAssertNil(again.storageError)
        XCTAssertTrue(again.activePlaces.contains(found.place))
        try store.saveBusiness(name: "Elm Books", location: "Fremont, Seattle", logoPNG: nil)
        XCTAssertTrue(store.isBehindOnline)
        try await store.updateOnline(api: server, token: "t")
        again.updatePublished(await server.places(matching: "elm"))
        XCTAssertTrue(again.activePlaces.contains { $0.name == "Elm Books" })
    }

    func testAFailedPublishKeepsThePhoneAndTheServerInStep() async throws {
        let store = PartnerStore(fileURL: file), server = Server()
        try store.saveBusiness(name: "Elm Street Books", location: "", logoPNG: nil)
        await server.refuse(true)
        do {
            try await store.publishOnline(draft(), api: server, token: "t")
            XCTFail("Should have failed")
        } catch { XCTAssertEqual(error as? AuthError, .network) }
        XCTAssertNil(store.currentProgram, "Nothing is called live when customers can't find it")
        XCTAssertTrue(store.isBehindOnline)
        // The name got there, but trying again isn't mistaken for another business.
        await server.refuse(false)
        try await store.publishOnline(draft(), api: server, token: "t")
        XCTAssertFalse(store.isBehindOnline)
    }

    func testABusinessTheAccountAlreadyHasIsNotReplacedWithoutAsking() async throws {
        let store = PartnerStore(fileURL: file)
        let other = OnlineBusiness(id: UUID(), name: "Yemo tavern", location: "Belltown")
        let server = Server(saved: other)
        try store.saveBusiness(name: "Elm Street Books", location: "", logoPNG: nil)
        do {
            try await store.publishOnline(draft(), api: server, token: "t")
            XCTFail("Should have asked")
        } catch { XCTAssertEqual(error as? PartnerError, .accountHasBusiness("Yemo tavern")) }
        let untouched = await server.saved
        XCTAssertEqual(untouched, other)
        try await store.publishOnline(draft(), api: server, token: "t", replacing: true)
        XCTAssertFalse(store.isBehindOnline)
    }

    func testACardPublishedOnlyOnThisPhoneCanStillBeSent() async throws {
        let store = PartnerStore(fileURL: file), server = Server()
        try store.saveBusiness(name: "Elm Street Books", location: "", logoPNG: nil)
        try store.publish(draft())
        XCTAssertTrue(store.isBehindOnline)
        let version = try await store.publishOnline(draft(), api: server, token: "t")
        XCTAssertNil(version)
        XCTAssertEqual(store.versionsNewestFirst.count, 1)
        XCTAssertFalse(store.isBehindOnline)
    }

    func testTheDevAppCanFillACreatedCardAndALoweredGoalKeepsItReadable() throws {
        func published(_ target: Int) -> PublishedPlace {
            PublishedPlace(id: id, name: "Elm Street Books", location: "",
                           program: .init(requiredPunches: target, rewardDescription: "Paperback", theme: .init(draft().design.theme)))
        }
        let id = UUID(), cards = LoyaltyStore(defaults: defaults, reset: true)
        cards.join(published(6))
        XCTAssertFalse(published(6).place.isLive, "Demo stamps, not a stand")
        for _ in 0..<5 { try cards.addStamp(to: published(6).place) }
        cards.updatePublished([published(4)])
        XCTAssertEqual(cards.membership(for: published(4).place)?.stamps, 4)
        let again = LoyaltyStore(defaults: defaults)
        XCTAssertNil(again.storageError)
        try again.claimReward(at: published(4).place)
        try again.addStamp(to: published(4).place)
        XCTAssertEqual(again.membership(for: published(4).place)?.currentStampDates.count, 1)
    }

    private func picture(_ size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    func testAPhotoReachesCustomersAndIsSentOnce() async throws {
        let store = PartnerStore(fileURL: file), server = Server()
        try store.saveBusiness(name: "Elm Street Books", location: "", logoPNG: nil)
        var design = draft()
        design.design.coverJPEG = picture(CGSize(width: 300, height: 200)).jpegData(compressionQuality: 0.9)
        // Published before photos were sent.
        try store.publish(design)
        XCTAssertTrue(store.isPhotoBehindOnline)
        await server.refuse(true)
        try? await store.publishOnline(design, api: server, token: "t")
        await server.refuse(false)
        try await store.publishOnline(design, api: server, token: "t")
        XCTAssertFalse(store.isBehindOnline)
        let uploads = await server.uploads
        XCTAssertEqual(uploads, 1, "Trying again doesn't upload it again")

        let found = await server.places(matching: "elm")
        let url = try XCTUnwrap(MerchantTheme.sample(for: found[0].place).coverURL)
        PublishedPhoto.api = server
        let shown = try await ArtworkLoader.shared.load(url)
        XCTAssertEqual(UIImage(data: shown)?.size, CGSize(width: 300, height: 200))
        // Kept on the phone, so it's there without a connection.
        await server.forgetPhotos()
        let kept = try await ArtworkLoader().load(url)
        XCTAssertEqual(kept, shown)

        // The server cleared the upload out, so it's sent again. Without a photo, none is shown.
        design.requiredPunches = 5
        try await store.publishOnline(design, api: server, token: "t")
        design.design.coverJPEG = nil
        try await store.publishOnline(design, api: server, token: "t")
        let plain = await server.places(matching: "elm")
        XCTAssertNil(MerchantTheme.sample(for: plain[0].place).coverURL)
        XCTAssertFalse(store.isBehindOnline)
    }

    func testTheLogoAndStorePhotoReachCustomersWithoutANewCardVersion() async throws {
        let store = PartnerStore(fileURL: file), server = Server()
        let logo = try XCTUnwrap(picture(CGSize(width: 80, height: 80)).pngData())
        let photo = try XCTUnwrap(picture(CGSize(width: 400, height: 200)).jpegData(compressionQuality: 0.9))
        try store.saveBusiness(name: "Elm Street Books", location: "", logoPNG: logo)
        try await store.publishOnline(draft(), api: server, token: "t")
        XCTAssertFalse(store.isBehindOnline)
        var found = await server.places(matching: "elm")
        XCTAssertNotNil(found[0].place.logoURL)
        XCTAssertNil(found[0].place.storePhotoURL)

        // Added later, it goes out on its own.
        try store.savePicture(photo, kind: .store)
        XCTAssertTrue(store.arePicturesBehindOnline)
        let version = try await store.publishOnline(draft(), api: server, token: "t")
        XCTAssertNil(version)
        XCTAssertFalse(PartnerStore(fileURL: file).isBehindOnline, "Remembered for the next launch")
        var uploads = await server.uploads
        XCTAssertEqual(uploads, 2, "The logo isn't sent again")
        found = await server.places(matching: "elm")
        PublishedPhoto.api = server
        let shown = try await ArtworkLoader.shared.load(XCTUnwrap(found[0].place.storePhotoURL))
        XCTAssertEqual(UIImage(data: shown)?.size, CGSize(width: 400, height: 200))

        // The server cleared them out before they were used, so they're sent again.
        await server.forgetPhotos()
        try store.savePicture(nil, kind: .store)
        try await store.updateOnline(api: server, token: "t")
        uploads = await server.uploads
        XCTAssertEqual(uploads, 3)
        found = await server.places(matching: "elm")
        XCTAssertNil(found[0].place.storePhotoURL)
        XCTAssertNotNil(found[0].place.logoURL)
        XCTAssertFalse(store.isBehindOnline)
    }

    func testAServerFromBeforeStorePhotosStillPublishesTheRest() async throws {
        let store = PartnerStore(fileURL: file), server = Server()
        await server.setBeforeStorePhotos(true)
        try store.saveBusiness(name: "Elm Street Books", location: "", logoPNG: picture(CGSize(width: 80, height: 80)).pngData())
        try store.savePicture(picture(CGSize(width: 400, height: 200)).jpegData(compressionQuality: 0.9), kind: .store)
        try await store.publishOnline(draft(), api: server, token: "t")
        let found = await server.places(matching: "elm")
        XCTAssertNotNil(found[0].place.logoURL)
        XCTAssertTrue(store.arePicturesBehindOnline, "Sent once the server can take it")
        await server.setBeforeStorePhotos(false)
        try await store.publishOnline(draft(), api: server, token: "t")
        XCTAssertFalse(store.isBehindOnline)
    }

    func testOnlyALogoThatFillsItsSpotIsCutRound() {
        XCTAssertFalse(picture(CGSize(width: 80, height: 80)).needsRoomInACircle)
        XCTAssertTrue(picture(CGSize(width: 200, height: 80)).needsRoomInACircle)
        let round = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 80)).image { context in
            UIColor.red.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 80, height: 80))
        }
        XCTAssertTrue(round.needsRoomInACircle)
    }

    func testTheChosenPartOfAPhotoIsCutOut() throws {
        let frame = CGSize(width: 300, height: 200), tall = CGSize(width: 600, height: 1200)
        XCTAssertEqual(PhotoCropView.cropRect(image: tall, zoom: 1, offset: .zero, frame: frame), CGRect(x: 0, y: 400, width: 600, height: 400))
        // Dragged down as far as it goes, the top shows, and never past the edge.
        XCTAssertEqual(PhotoCropView.cropRect(image: tall, zoom: 1, offset: CGSize(width: 90, height: 9_000), frame: frame),
                       CGRect(x: 0, y: 0, width: 600, height: 400))
        XCTAssertEqual(PhotoCropView.cropRect(image: tall, zoom: 2, offset: .zero, frame: frame), CGRect(x: 150, y: 500, width: 300, height: 200))
        let data = try XCTUnwrap(PhotoCropView.crop(picture(tall), zoom: 1, offset: .zero, frame: frame))
        XCTAssertEqual(UIImage(data: data)?.size, CGSize(width: 600, height: 400))
    }

    func testTheSampleIsNeverSentAndNewerSettingsAreStillShown() throws {
        let store = PartnerStore(fileURL: file)
        store.loadNoremaSample()
        XCTAssertFalse(store.isBehindOnline)
        let json = ##"{"id":"\##(UUID())","name":"New","location":"","program":{"requiredPunches":40,"rewardDescription":"Tea","theme":{"lightPaper":"#FF8A4C","lightInk":"#2A1006","darkPaper":"#7A2E14","darkInk":"#FFE3D1","typeface":"wobbly","artwork":"rail","allowsMotion":true,"punch":"surfboard","look":"steps","mood":"gloomy","coverKey":null}}}"##
        let place = try JSONDecoder().decode(PublishedPlace.self, from: Data(json.utf8)).place
        XCTAssertEqual(place.requiredPunches, 12)
        let theme = MerchantTheme.sample(for: place)
        XCTAssertEqual(theme.punchShape, .bean)
        XCTAssertEqual(theme.cardLook, .slopes)
    }

    func testSigningInOnANewPhoneBringsTheCardBack() async throws {
        let server = Server(), first = PartnerStore(fileURL: file)
        try first.saveBusiness(name: "Kite Repair", location: "Seattle", logoPNG: nil)
        let draft = ReadyCard.all.first { $0.name == "Any business" }!.draft(from: .starter)
        try await first.publishOnline(draft, api: server, token: "t")
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: other) }
        let second = PartnerStore(fileURL: other)
        let found = try await second.restore(api: server, token: "t")
        XCTAssertTrue(found)
        XCTAssertEqual(second.business?.name, "Kite Repair")
        XCTAssertEqual(second.currentProgram?.design.theme.products, draft.design.theme.products)
        XCTAssertEqual(second.currentProgram?.requiredPunches, 8)
        XCTAssertFalse(second.isBehindOnline, "There's nothing to send")
    }

    func testAnAccountWithoutABusinessHasNothingToBringBack() async throws {
        let store = PartnerStore(fileURL: file)
        let found = try await store.restore(api: Server(), token: "t")
        XCTAssertFalse(found)
        XCTAssertNil(store.business)
    }
}
