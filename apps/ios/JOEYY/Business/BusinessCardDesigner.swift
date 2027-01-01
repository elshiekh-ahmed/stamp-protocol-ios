import PhotosUI
import SwiftUI

/// The card maker. The card stays in view on top while every choice sits in one tray below it, so each press shows
/// straight away what it does.
struct CardDesignerView: View {
    private enum Tray: String, CaseIterable, Identifiable {
        case reward, items, look, color, stamp, lettering, pictures
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    @Environment(PartnerStore.self) private var store
    @Environment(AccountStore.self) private var accounts
    @Environment(\.businessAPI) private var api
    @Environment(\.appAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @State private var draft = ProgramDraft.starter
    @State private var hasLoaded = false
    /// A new business picks a finished card first, then changes it. Anyone can come back to pick another.
    @State private var picking = false
    @State private var pickedCard = false
    @State private var group = ReadyCard.Group.all
    /// Cards already changed, so looking at another one doesn't lose the work.
    @State private var drafts: [String: ProgramDraft] = [:]
    @State private var readyCard: String?
    @State private var itemsNote: String?
    @State private var itemOrder: [CardProduct] = []
    @State private var tray = Tray.reward
    @State private var previewStamps = 4
    @State private var confirmingPublish = false
    @State private var publishing = false
    @State private var signingIn = false
    /// The business the account already has, while asking whether to replace it.
    @State private var replacing: String?
    @State private var showingHistory = false
    @State private var coverItem: PhotosPickerItem?
    @State private var loadingCover = false
    @State private var cover: UIImage?
    /// The whole photo, kept while this screen is open so it can be moved again.
    @State private var originals: [PictureKind: UIImage] = [:]
    @State private var pictureToPick = PictureKind.cover
    @State private var logo: UIImage?
    @State private var storePhoto: UIImage?
    @State private var cropping: CropRequest?
    @State private var pickingPhoto = false
    @State private var feedback: String?
    @State private var failure: String?
    @FocusState private var typing: Bool

    private var current: ProgramVersion? { store.currentProgram }
    private var theme: MerchantTheme { draft.design.theme }
    private var stamps: Int { min(previewStamps, draft.requiredPunches) }
    private var choosingCard: Bool { picking || (current == nil && !pickedCard) }

    /// Only what changes this kind of card. A photo replaces the products, and a product card has no look or punch.
    private var trays: [Tray] {
        theme.cardProducts(hasPhoto: cover != nil) != nil ? [.reward, .items, .color, .lettering, .pictures]
            : [.reward, .look, .color, .stamp, .lettering, .pictures]
    }

    private var hasChanges: Bool {
        guard let current else { return true }
        return !draft.matches(current)
    }

    private var validationMessage: String? {
        do {
            _ = try draft.validated()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private var canPublish: Bool { (hasChanges || store.isBehindOnline) && validationMessage == nil && !loadingCover && !publishing }

    private var place: Place {
        .businessPreview(
            name: store.business?.name ?? "Your business", location: store.business?.location ?? "",
            requiredPunches: draft.requiredPunches,
            reward: draft.rewardDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private var publishTitle: String { current == nil || !hasChanges ? "Publish card" : "Publish version \(store.nextVersionNumber)" }

    /// Explains which customers keep their current rules and which get the new version.
    private var publishImpact: String {
        guard current != nil else {
            return "Customers can then find this card in Search."
        }
        let next = store.nextVersionNumber
        let impact = store.publishImpact()
        func cards(_ count: Int) -> String { count == 1 ? "1 card" : "\(count) cards" }
        return """
            Publishing creates version \(next). \(cards(impact.keepRules)) with stamps keep the rules and \
            look they started with until complete, so no customer loses progress. \
            \(cards(impact.switchToNew)) with no stamps yet, new customers, and customers starting their \
            next card get version \(next).
            """
    }

    var body: some View {
        NavigationStack {
            Group {
                if choosingCard {
                    picker
                } else if typeSize.isAccessibilitySize {
                    // Very large text needs the room, so everything scrolls together.
                    ScrollView {
                        VStack(spacing: 16) {
                            header
                            status
                            addStamp
                            card.padding(.horizontal, 20)
                            trayContent
                        }
                    }
                } else {
                    VStack(spacing: 0) {
                        header
                        HStack(spacing: 4) { status; addStamp }
                            .padding(.trailing, 8)
                        FittedPreview { card }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                        trayContent
                    }
                }
            }
            .background { AppBackground() }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showingHistory) { VersionHistoryView() }
            .trackScreen("Card designer")
            .onAppear {
                if !hasLoaded { loadDraft() }
            }
            .onChange(of: current?.id) { loadDraft() }
            .onChange(of: trays) { if !trays.contains(tray) { tray = .reward } }
            .onChange(of: draft) {
                if hasChanges { feedback = nil }
            }
            .onChange(of: draft.design.coverJPEG, initial: true) { _, data in cover = data.flatMap(UIImage.init(data:)) }
            .onChange(of: store.business?.logoPNG, initial: true) { _, data in logo = data.flatMap(UIImage.init(data:)) }
            .onChange(of: store.business?.storePhotoJPEG, initial: true) { _, data in storePhoto = data.flatMap(UIImage.init(data:)) }
            .task(id: coverItem) {
                guard let coverItem else { return }
                let kind = pictureToPick
                loadingCover = true
                defer {
                    loadingCover = false
                    self.coverItem = nil
                }
                do {
                    guard let data = try await coverItem.loadTransferable(type: Data.self) else { return }
                    if kind == .logo {
                        guard let png = await Task.detached(operation: { LogoProcessor.normalizedPNG(from: data) }).value else {
                            throw PartnerError.invalidLogo
                        }
                        save(png, as: .logo)
                        return
                    }
                    let prepared = try await Task.detached { try ArtworkLoader.prepare(data) }.value
                    guard let photo = UIImage(data: prepared) else { throw BrandingError.invalidImage }
                    cropping = CropRequest(image: photo, kind: kind)
                } catch is CancellationError {
                    // Choosing another photo replaces this one.
                } catch {
                    failure = error.localizedDescription
                }
            }
            .photosPicker(isPresented: $pickingPhoto, selection: $coverItem, matching: .images, photoLibrary: .shared())
            .fullScreenCover(item: $cropping) { request in
                PhotoCropView(image: request.image, kind: request.kind) { cropping = nil } onDone: { photo in
                    originals[request.kind] = request.image
                    save(photo, as: request.kind)
                    cropping = nil
                }
            }
            .confirmationDialog("\(publishTitle)?", isPresented: $confirmingPublish, titleVisibility: .visible) {
                Button(publishTitle) { publish() }
            } message: {
                Text(publishImpact)
            }
            // What's on screen is what's being sent.
            .disabled(publishing)
            .sheet(isPresented: $signingIn, onDismiss: {
                if accounts.account(for: .partner) != nil { publish() }
            }) {
                SignInView(role: .partner) { signingIn = false }
            }
            .confirmationDialog(
                "Replace \(replacing ?? "your other business")?",
                isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } }), titleVisibility: .visible
            ) {
                Button("Replace it", role: .destructive) { publish(replacing: true) }
                    .accessibilityIdentifier("card.replace")
            } message: {
                Text("This account already has \(replacing ?? "a business") on JOEYY. Publishing changes its name, location and card to this one.")
            }
            .alert("Couldn't update the card", isPresented: Binding(
                get: { failure != nil },
                set: { if !$0 { failure = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
    }

    // MARK: The top of the screen

    private var header: some View {
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if !large {
                Button {
                    typing = false
                    keepDraft()
                    picking = true
                } label: {
                    Image(systemName: "chevron.left").font(.title3.weight(.heavy)).foregroundStyle(Color.primary)
                        .frame(width: 32, height: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Pick another card")
                .accessibilityIdentifier("card.change")
            }
            PageTitle(text: "Card", size: large ? 36 : 28).lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("heading.card")
            if !large { Spacer(minLength: 8) }
            HStack(spacing: 10) { headerButtons }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var headerButtons: some View {
        Group {
            Menu("Card options", systemImage: "ellipsis") {
                Button("Pick another card", systemImage: "rectangle.portrait.on.rectangle.portrait") { keepDraft(); picking = true }
                if current != nil && hasChanges { Button("Discard changes", systemImage: "arrow.uturn.backward") { loadDraft() } }
                if !store.versionsNewestFirst.isEmpty {
                    Button("Published versions", systemImage: "clock") { showingHistory = true }
                }
                Toggle("Card motion", systemImage: "sparkles", isOn: $draft.design.theme.allowsMotion)
            }
            .buttonStyle(UtilityButton())
            .accessibilityIdentifier("card.options")
            BugReportButton()
            Button {
                typing = false
                if current == nil || !hasChanges { publish() } else { confirmingPublish = true }
            } label: {
                Text("Publish")
                    .font(.system(.subheadline, design: .rounded).weight(.heavy))
                    .foregroundStyle(canPublish ? accent.onSolidColor : Color.muted)
                    .fixedSize()
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(canPublish ? accent.solidColor : Color.rule, in: .rect(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .disabled(!canPublish)
            .accessibilityLabel(publishTitle)
            .accessibilityIdentifier("card.publish")
        }
    }

    /// One line that always says where the card stands.
    private var status: some View {
        Group {
            if publishing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Publishing…")
                }
            } else if let feedback {
                Label(feedback, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(accent.color)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("card.feedback")
            } else if hasChanges, let validationMessage {
                Text(validationMessage)
            } else if current != nil, !hasChanges, store.isBehindOnline {
                Text(store.business?.online == nil ? "Only on this phone. Publish it so customers can find it."
                    : store.isPhotoBehindOnline ? "Publish to show customers your photo."
                    : store.arePicturesBehindOnline ? "Publish to show customers your new pictures."
                    : "Publish to show customers your new details.")
                    .accessibilityIdentifier("card.behind")
            } else if let current, !hasChanges {
                Text("Version \(current.version) is live").accessibilityIdentifier("card.upToDate")
            } else {
                Text(current == nil ? "Ready to publish" : "Changes not published yet")
            }
        }
        .font(.system(.subheadline, design: .rounded).weight(.semibold))
        .foregroundStyle(Color.muted)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    private var addStamp: some View {
        Button(action: tryStamp) {
            Label(stamps >= draft.requiredPunches ? "Start again" : "Add a stamp",
                  systemImage: stamps >= draft.requiredPunches ? "arrow.counterclockwise" : "plus")
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityHint("Only in this preview")
        .accessibilityIdentifier("card.addStamp")
    }

    private func tryStamp() { previewStamps = stamps >= draft.requiredPunches ? 0 : stamps + 1 }

    /// The same card customers see on Home. While choosing pictures, the page they see when they open it.
    private var card: some View {
        let card = PunchCard(place: place, stamps: stamps, themeOverride: theme, coverOverride: cover).frame(maxWidth: 420)
            .onTapGesture(perform: tryStamp)
        return Group {
            if tray == .pictures, !choosingCard {
                PlaceHero(name: place.name, location: place.printedLocation, theme: theme, storePhoto: storePhoto, logo: logo) { card }
                    .padding(.horizontal, 24)
                    .padding(.top, 116)
                    .padding(.bottom, 24)
                    .background(PlaceHero<EmptyView>.page(theme, colorScheme))
                    .clipShape(.rect(cornerRadius: 30))
                    .overlay { RoundedRectangle(cornerRadius: 30).strokeBorder(Color.rule, lineWidth: 1.5) }
            } else {
                card
            }
        }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("card.preview")
    }

    // MARK: The tray

    private var trayContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !typeSize.isAccessibilitySize { trayTabs } else {
                Picker("Change", selection: $tray) { ForEach(trays) { Text($0.title).tag($0) } }
            }
            switch tray {
            case .reward: reward
            case .items: items
            case .look: looks
            case .pictures: pictures
            case .color: colors
            case .stamp: PunchPicker(theme: $draft.design.theme)
            case .lettering: lettering
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        // One height for every tab, so the card above never jumps. Typing takes only what it needs.
        .frame(maxWidth: .infinity, minHeight: typing || typeSize.isAccessibilitySize ? nil : 258, alignment: .top)
        .padding(.bottom, 12)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24).fill(Color.surface)
                .shadow(color: .black.opacity(0.1), radius: 6, y: -2)
                .ignoresSafeArea(edges: .bottom)
        }
        .sensoryFeedback(.selection, trigger: theme) { _, _ in Haptic.on }
    }

    private var trayTabs: some View {
        HStack(spacing: 0) {
            ForEach(trays) { item in
                if item != trays.first { Spacer(minLength: 0) }
                let selected = tray == item
                Button { tray = item } label: {
                    Text(item.title)
                        .font(.system(.footnote, design: .rounded).weight(.heavy))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(selected ? Color.paper : Color.primary)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(selected ? Color.espresso : .clear, in: .rect(cornerRadius: 13))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("card.tab.\(item.rawValue)")
            }
        }
    }

    private func grid(_ count: Int) -> [GridItem] {
        typeSize.isAccessibilitySize ? [GridItem(.adaptive(minimum: 130), spacing: 10)]
            : Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
    }

    // MARK: Picking a card

    private var picker: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 4) {
                    if picking {
                        Button { picking = false } label: {
                            Image(systemName: "chevron.left").font(.title3.weight(.heavy)).foregroundStyle(Color.primary)
                                .frame(width: 36, height: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Back to your card")
                        .accessibilityIdentifier("card.pick.back")
                    }
                    PageTitle(text: "Pick a card").accessibilityAddTraits(.isHeader).accessibilityIdentifier("heading.card")
                    Spacer(minLength: 8)
                    BugReportButton()
                }
                Text("Start with a finished card. You can change everything next.")
                    .font(.system(.body, design: .rounded).weight(.semibold)).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(ReadyCard.Group.allCases) { item in
                            SoftChip(title: item.rawValue, selected: group == item) { group = item }
                                .accessibilityIdentifier("card.group.\(item.rawValue)")
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
                .padding(.horizontal, -20)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 22) {
                    ForEach(ReadyCard.cards(in: group)) { readyTile($0) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .sensoryFeedback(.selection, trigger: group) { _, _ in Haptic.on }
    }

    private func readyTile(_ card: ReadyCard) -> some View {
        let saved = drafts[card.id], shown = saved ?? card.draft(from: .starter)
        return Button {
            draft = saved ?? card.draft(from: current == nil ? .starter : draft)
            readyCard = card.id
            pickedCard = true
            picking = false
            tray = .reward
            previewStamps = 4
        } label: {
            VStack(spacing: 9) {
                SmallCard {
                    BusinessCardTile(name: place.name, location: place.neighborhood, reward: shown.rewardDescription,
                                     requiredPunches: shown.requiredPunches, design: shown.design, stamps: min(5, shown.requiredPunches - 1))
                }
                Text(saved == nil ? card.name : "\(card.name), your draft")
                    .font(.system(.subheadline, design: .rounded).weight(.heavy))
                    .foregroundStyle(Color.primary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(saved == nil ? card.name : "\(card.name), your draft")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("card.ready.\(card.name)")
    }

    /// Remembers changes to a card before looking at the others.
    private func keepDraft() {
        guard let readyCard, draft != ReadyCard.all.first(where: { $0.id == readyCard })?.draft(from: .starter) else { return }
        drafts[readyCard] = draft
    }

    // MARK: Each tab

    private var items: some View {
        let chosen = theme.products ?? []
        // The kind already on the card comes first.
        let families = Set(chosen.map(\.family))
        let products = CardProduct.allCases.filter { $0.image != nil }
        let ordered = products.filter { families.contains($0.family) } + products.filter { !families.contains($0.family) }
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal) {
                LazyHGrid(rows: [GridItem(.fixed(78), spacing: 8), GridItem(.fixed(78))], spacing: 8) {
                    ForEach(itemOrder.isEmpty ? ordered : itemOrder) { product in
                        let place = chosen.firstIndex(of: product)
                        Button { toggle(product) } label: {
                            ItemTile(product: product, selected: place != nil)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(product.title)
                        .accessibilityAddTraits(place != nil ? .isSelected : [])
                        .accessibilityIdentifier("card.item.\(product.rawValue)")
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -16)
            Text(itemsNote ?? "Mix up to four, drinks and pastries.")
                .font(.system(.footnote, design: .rounded).weight(itemsNote == nil ? .regular : .bold))
                .foregroundStyle(itemsNote == nil ? Color.muted : Color.primary)
                .accessibilityIdentifier("card.items.note")
        }
        // Worked out once, so tiles don't jump about while choosing.
        .onAppear { itemOrder = ordered }
        .onDisappear { itemOrder = []; itemsNote = nil }
    }

    private func toggle(_ product: CardProduct) {
        var chosen = theme.products ?? []
        itemsNote = nil
        if let index = chosen.firstIndex(of: product) {
            guard chosen.count > 1 else { itemsNote = "A card needs at least one."; return }
            chosen.remove(at: index)
        } else {
            guard chosen.count < CardProduct.limit else { itemsNote = "You have four. Take one off first."; return }
            chosen.append(product)
        }
        draft.design.theme.products = chosen
    }

    /// Rewards that go with what's on the card, one press each.
    private var rewardIdeas: [String] {
        var ideas: [String] = []
        for idea in (theme.products ?? []).map(\.reward) + ["Drink of your choice", "Pastry"] where !ideas.contains(idea) { ideas.append(idea) }
        return theme.products == nil ? [] : ideas
    }

    private var reward: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("What they get, such as Espresso", text: $draft.rewardDescription)
                .font(.system(.body, design: .rounded).weight(.semibold))
                .focused($typing)
                .submitLabel(.done)
                .padding(.horizontal, 14)
                .frame(minHeight: 50)
                .background(Color.paper, in: .rect(cornerRadius: 14))
                .accessibilityLabel("Reward")
                .accessibilityIdentifier("card.reward")
            if !typing, !rewardIdeas.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(rewardIdeas, id: \.self) { idea in
                            SoftChip(title: idea, selected: draft.rewardDescription == idea) { draft.rewardDescription = idea }
                                .accessibilityIdentifier("card.idea.\(idea)")
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
                .padding(.horizontal, -16)
            }
            Stepper(value: $draft.requiredPunches, in: ProgramDraft.punchRange) {
                Text("\(draft.requiredPunches) stamps for a reward")
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .monospacedDigit()
            }
            .accessibilityIdentifier("card.punches")
            if !typing {
                Text("Any number from \(ProgramDraft.punchRange.lowerBound) to \(ProgramDraft.punchRange.upperBound), one each visit.")
                    .font(.system(.footnote, design: .rounded)).foregroundStyle(Color.muted)
            }
        }
    }

    private var looks: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: grid(4), spacing: 10) { lookTiles }
            if cover != nil {
                Text("Your card picture is showing. Pick a look to use that instead.")
                    .font(.system(.footnote, design: .rounded)).foregroundStyle(Color.muted)
            }
        }
    }

    private var lookTiles: some View {
        ForEach(CardLook.allCases) { look in
            Button {
                draft.design.theme.cardLook = look
                draft.design.coverJPEG = nil
            } label: {
                ChoiceTile(title: look.title, selected: cover == nil && theme.cardLook == look) {
                    if look == .bigName {
                        Text("Aa").font(.system(size: 26, weight: .black, design: theme.fontDesign)).fontDesign(theme.fontDesign)
                            .foregroundStyle(PaperCard.ink)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.solid)
                    } else {
                        CutPaper(pattern: look == .waves ? .puffs : .tracks, theme: showing(look), level: 5, count: 8)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(look.title)
            .accessibilityAddTraits(cover == nil && theme.cardLook == look ? .isSelected : [])
            .accessibilityIdentifier("card.look.\(look.rawValue)")
        }
    }

    private var pictures: some View {
        VStack(spacing: 6) {
            pictureRow(.cover, "Card picture", cover == nil ? theme.products != nil ? "Replaces the drinks and pastries" : "Using the \((theme.cardLook ?? .slopes).title) look until you add one"
                       : "Fills the whole card, under the stamps", image: cover)
            pictureRow(.store, "Store photo", storePhoto == nil ? "Your color shows until you add one" : "Across the top of the opened card", image: storePhoto)
            pictureRow(.logo, "Logo", logo == nil ? "Your stamp shows until you add one" : "Beside your name on the opened card", image: logo)
        }
    }

    /// Opens the photo library, or once there is a picture, the choice to move or replace it.
    @ViewBuilder private func pictureRow(_ kind: PictureKind, _ title: String, _ detail: String, image: UIImage?) -> some View {
        let label = pictureLabel(kind, title, detail, image: image)
        Group {
            if let image {
                Menu {
                    if kind != .logo {
                        Button("Move photo", systemImage: "crop") { cropping = CropRequest(image: originals[kind] ?? image, kind: kind) }
                    }
                    Button("Choose another", systemImage: "photo") { pick(kind) }
                    Button("Remove", systemImage: "trash", role: .destructive) { save(nil, as: kind) }
                } label: { label }
            } else {
                Button { pick(kind) } label: { label }
            }
        }
        .buttonStyle(.plain)
        .disabled(loadingCover)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .accessibilityIdentifier("card.picture.\(kind.rawValue)")
    }

    private func pictureLabel(_ kind: PictureKind, _ title: String, _ detail: String, image: UIImage?) -> some View {
        HStack(spacing: 12) {
            Group {
                if loadingCover, pictureToPick == kind { ProgressView() } else if let image {
                    if kind == .logo { LogoCircle(image: image) } else {
                        Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.clipShape(.rect(cornerRadius: 7))
                    }
                } else {
                    Image(systemName: "photo.badge.plus").font(.title3)
                }
            }
            .frame(width: kind == .store ? 56 : kind == .logo ? 40 : 34, height: kind == .store ? 32 : 42)
            .frame(width: 56)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(.subheadline, design: .rounded).weight(.heavy))
                Text(detail).font(.system(.footnote, design: .rounded).weight(.semibold)).foregroundStyle(Color.muted)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            Image(systemName: image == nil ? "plus" : "ellipsis").font(.footnote.weight(.heavy)).accessibilityHidden(true)
        }
        .foregroundStyle(Color.primary)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background(Color.paper, in: .rect(cornerRadius: 14))
        .contentShape(Rectangle())
    }

    private func pick(_ kind: PictureKind) {
        pictureToPick = kind
        pickingPhoto = true
    }

    /// The card picture is part of the draft. The other two belong to the business, and go out with the next publish.
    private func save(_ data: Data?, as kind: PictureKind) {
        if data == nil { originals[kind] = nil }
        if kind == .cover { draft.design.coverJPEG = data; return }
        do {
            try store.savePicture(data, kind: kind)
            feedback = nil
        } catch { failure = error.localizedDescription }
    }

    private func showing(_ look: CardLook) -> MerchantTheme {
        var theme = theme
        theme.cardLook = look
        return theme
    }

    private var colors: some View {
        VStack(spacing: 14) {
            LazyVGrid(columns: grid(4), spacing: 10) {
                ForEach(CardPalette.all) { palette in
                    let selected = palette.matches(theme)
                    Button { palette.apply(to: &draft.design.theme) } label: {
                        ChoiceTile(title: palette.name, selected: selected, height: 36) {
                            let paper = colored(palette)
                            VStack(spacing: 0) { paper.solid; paper.deep }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(palette.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("card.palette.\(palette.name)")
                }
            }
            if cover == nil {
                Picker("Card", selection: $draft.design.theme.cardMood) {
                    ForEach(CardMood.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("card.mood")
            } else {
                Text("Your color shows around your card when it's open.")
                    .font(.system(.footnote, design: .rounded)).foregroundStyle(Color.muted)
            }
        }
    }

    private func colored(_ palette: CardPalette) -> MerchantTheme {
        var theme = theme
        palette.apply(to: &theme)
        return theme
    }

    /// Every lettering is shown in the business's own name.
    private var lettering: some View {
        LazyVGrid(columns: grid(2), spacing: 10) {
            ForEach(MerchantTheme.Typeface.allCases, id: \.self) { typeface in
                let selected = theme.typeface == typeface, design = typeface.fontDesign
                Button { draft.design.theme.typeface = typeface } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(place.name)
                            .font(.system(.title3, design: design).weight(.black)).fontDesign(design)
                            .lineLimit(1).minimumScaleFactor(0.6)
                        Text(typeface.title).font(.system(.footnote, design: .rounded).weight(.semibold))
                    }
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
                    .background(Color.paper, in: .rect(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? Color.primary : .clear, lineWidth: 2.5) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(typeface.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("card.typeface.\(typeface.rawValue)")
            }
        }
    }

    private func loadDraft() {
        if current?.design.coverJPEG != draft.design.coverJPEG { originals[.cover] = nil }
        draft = current.map(ProgramDraft.init(version:)) ?? .starter
        drafts = [:]
        readyCard = nil
        hasLoaded = true
    }

    private func publish(replacing replace: Bool = false) {
        if store.isSample {
            do { finish(try store.publish(draft)) } catch { failure = error.localizedDescription }
            return
        }
        guard accounts.account(for: .partner) != nil else {
            signingIn = true
            return
        }
        guard !publishing else { return }
        publishing = true
        Task {
            defer { publishing = false }
            do {
                let token = try await accounts.accessToken(for: .partner)
                finish(try await store.publishOnline(draft, api: api, token: token, replacing: replace), online: true)
            } catch PartnerError.accountHasBusiness(let name) {
                replacing = name
            } catch AuthError.signedOut {
                await accounts.signOut(.partner)
                failure = "You were signed out. Press Publish to sign in again. Your card is still here."
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func finish(_ version: ProgramVersion?, online: Bool = false) {
        let hasPhoto = draft.design.coverJPEG != nil || logo != nil || storePhoto != nil
        loadDraft()
        var text = version.map { $0.version == 1 ? "Card published." : "Version \($0.version) published." } ?? "Card published."
        if online { text += " Customers can find it in Search." }
        if online && hasPhoto && !AppConfiguration.sharesPhotos { text += " Your pictures only show on this phone for now." }
        else if online && store.arePicturesBehindOnline { text += " Your store photo only shows on this phone for now." }
        feedback = text
    }
}

private struct CropRequest: Identifiable {
    let id = UUID()
    let image: UIImage
    let kind: PictureKind
}

/// Shrinks the card just enough to fit the room it has, so all of it is always in view.
struct FittedPreview<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 1

    var body: some View {
        GeometryReader { room in
            content
                .frame(width: min(room.size.width, 400))
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .scaleEffect(min(1, room.size.height / max(1, height)))
                .frame(width: room.size.width, height: room.size.height)
        }
    }
}

/// A whole card at the size it has on Home, made small, so it's exactly what customers will see.
struct SmallCard<Content: View>: View {
    @ViewBuilder let content: Content
    private let full: CGFloat = 350

    var body: some View {
        Color.clear.aspectRatio(0.8, contentMode: .fit).overlay {
            GeometryReader { room in
                content
                    .dynamicTypeSize(.large)
                    .frame(width: full)
                    .scaleEffect(room.size.width / full, anchor: .topLeading)
                    .frame(width: room.size.width, height: room.size.height, alignment: .topLeading)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct SoftChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(.subheadline, design: .rounded).weight(.heavy))
                .foregroundStyle(selected ? Color.paper : Color.primary)
                .padding(.horizontal, 15)
                .frame(minHeight: 44)
                .background(selected ? Color.espresso : Color.rule.opacity(0.55), in: .rect(cornerRadius: 14))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ItemTile: View {
    let product: CardProduct
    let selected: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 14).fill(Color.paper)
            .overlay {
                if let image = product.image {
                    Image(uiImage: image).resizable().scaledToFit().scaleEffect(product.isRound ? 1.35 : 1.25)
                }
            }
            .clipShape(.rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? Color.primary : .clear, lineWidth: 2.5) }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill").font(.body.weight(.bold))
                        .symbolRenderingMode(.palette).foregroundStyle(Color.paper, Color.espresso).padding(4)
                }
            }
            .frame(width: 74, height: 78)
            .contentShape(Rectangle())
    }
}

/// A small picture of a choice with its name under it.
private struct ChoiceTile<Picture: View>: View {
    let title: String
    let selected: Bool
    var height: CGFloat = 54
    @ViewBuilder let picture: Picture

    var body: some View {
        VStack(spacing: 4) {
            Color.clear.frame(height: height).overlay { picture.allowsHitTesting(false) }.clipShape(.rect(cornerRadius: 11))
            Text(title)
                .font(.system(.caption, design: .rounded).weight(.bold))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(4)
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? Color.primary : .clear, lineWidth: 2.5) }
        .contentShape(Rectangle())
    }
}

/// The ready-made punch shapes. Picking one changes the card above straight away.
private struct PunchPicker: View {
    @Binding var theme: MerchantTheme
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 36

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: size + 24), spacing: 8)], spacing: 10) {
            ForEach(PunchShape.allCases) { shape in
                let selected = theme.punchShape == shape
                Button {
                    theme.punchShape = shape
                } label: {
                    StampedPunch(shape: shape, color: selected ? .paper : .espresso, crease: selected ? .espresso : .paper)
                        .frame(width: size, height: size)
                        .frame(maxWidth: .infinity, minHeight: size + 38)
                        .background(selected ? Color.espresso : Color.paper, in: .rect(cornerRadius: 14))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(shape.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("card.punch.\(shape.rawValue)")
            }
        }
    }
}

struct VersionHistoryView: View {
    @Environment(PartnerStore.self) private var store

    var body: some View {
        Form {
            Section {
                Notice(
                    symbol: "arrow.triangle.branch",
                    title: "How versions work",
                    message: "A card with stamps keeps the rules and look of its version until it's complete, so customers never lose progress. Cards with no stamps yet switch to a newly published version. Every new card uses the live version."
                )
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            }

            ForEach(store.versionsNewestFirst) { version in
                let usage = store.usage(of: version)
                Section {
                    LabeledContent("Status") {
                        Text(statusText(usage.status)).foregroundStyle(.tint)
                    }
                    .accessibilityIdentifier("history.status.\(version.version)")
                    LabeledContent("Rule", value: "\(version.requiredPunches) stamps")
                    LabeledContent("Reward", value: version.rewardDescription)
                    LabeledContent("Cards in progress", value: "\(usage.inProgress)")
                    LabeledContent("Cards completed", value: "\(usage.completed)")
                } header: {
                    HStack {
                        Text("Version \(version.version)").foregroundStyle(.tint)
                        Spacer()
                        Text(version.publishedAt.formatted(date: .abbreviated, time: .shortened))
                    }
                } footer: {
                    Text(statusDetail(usage))
                        .foregroundStyle(Color.muted)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.paper.ignoresSafeArea())
        .appNavigationTitle("Version history")
        .toolbar(.visible, for: .navigationBar)
        .trackScreen("Version history")
    }

    private func statusText(_ status: VersionUsage.Status) -> String {
        switch status {
        case .live: "Live"
        case .finishing: "Finishing"
        case .retired: "Retired"
        }
    }

    private func statusDetail(_ usage: VersionUsage) -> String {
        switch usage.status {
        case .live:
            "New cards are issued under this version."
        case .finishing:
            "No longer issued. \(usage.inProgress == 1 ? "1 customer is" : "\(usage.inProgress) customers are") still completing cards under these rules."
        case .retired:
            "No longer issued, and every card under this version is complete."
        }
    }
}
