import PhotosUI
import SwiftUI

extension MerchantTheme {
    var paper: Color { .adaptive(light: lightPaper, dark: darkPaper) }
    var ink: Color { .adaptive(light: lightInk, dark: darkInk) }
    var fontDesign: Font.Design {
        switch typeface {
        case .standard: .default
        case .rounded: .rounded
        case .serif: .serif
        case .monospaced: .monospaced
        }
    }

    var stackCoverHeight: CGFloat {
        switch artwork {
        case .rail: 180
        case .cloud: 210
        case .stone: 190
        }
    }
}

struct MerchantCover: View {
    let place: Place
    var canRetry = true
    var poster = false
    /// The drawn shop without its sky, printed straight onto whatever is behind it.
    var cutout = false
    @Environment(MerchantBrandingStore.self) private var branding
    @State private var image: UIImage?
    @State private var failure: String?
    @State private var retry = 0

    private var theme: MerchantTheme { branding.theme(for: place) }
    private var source: String {
        "\(branding.coverURL(for: place)?.absoluteString ?? "")-\(branding.revision(for: place)?.uuidString ?? "")-\(retry)"
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    if poster {
                        DiscoveryArtwork(theme: theme)
                    } else {
                        MerchantArtwork(theme: theme, showsSky: !cutout)
                    }
                    if branding.coverURL(for: place) != nil {
                        if failure != nil && !canRetry {
                            Text("Image unavailable")
                                .font(.caption)
                                .foregroundStyle(theme.ink)
                                .padding(8)
                                .background(theme.paper)
                                .frame(maxHeight: .infinity, alignment: .bottom)
                        } else if failure == nil {
                            ProgressView().tint(theme.ink)
                        }
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
        .task(id: source) {
            image = nil
            failure = nil
            guard let url = branding.coverURL(for: place) else { return }
            do {
                let data = try await ArtworkLoader.shared.load(url)
                try Task.checkCancellation()
                guard let decoded = UIImage(data: data) else { throw BrandingError.invalidImage }
                image = decoded
            } catch is CancellationError {
                // A reused card no longer needs its previous image.
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let failure, canRetry {
                Button {
                    retry += 1
                } label: {
                    Text("Retry image").font(.caption).padding(10)
                }
                .foregroundStyle(theme.ink)
                .frame(minHeight: 44)
                .background(theme.paper, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHint(failure)
                .accessibilityIdentifier("cover.retry.\(place.id)")
                .padding(8)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct MerchantArtwork: View {
    let theme: MerchantTheme
    var showsSky = true

    /// Without a photo, a cafe shows a little illustrated storefront in its colours.
    var body: some View {
        Storefront(theme: theme, showsSky: showsSky)
    }
}

private struct DiscoveryArtwork: View {
    let theme: MerchantTheme

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                theme.paper
                Circle()
                    .strokeBorder(theme.ink.opacity(0.14), lineWidth: 1)
                    .padding(geometry.size.width * 0.14)
                Image(systemName: symbol)
                    .font(.system(size: min(geometry.size.width, geometry.size.height) * 0.32,
                                  weight: .light))
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityHidden(true)
    }

    private var symbol: String {
        switch theme.artwork {
        case .rail: "takeoutbag.and.cup.and.straw"
        case .stone: "books.vertical"
        case .cloud: "cup.and.saucer"
        }
    }
}

struct WalletPlaceTile: View {
    let place: Place
    let stamps: Int
    @Environment(MerchantBrandingStore.self) private var branding

    var body: some View {
        let theme = branding.theme(for: place)
        HStack(alignment: .top, spacing: 16) {
            MerchantCover(place: place, canRetry: false)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 7) {
                Text(place.name).font(.system(.headline, design: theme.fontDesign)).fontDesign(theme.fontDesign)
                Text(place.neighborhood).font(.caption)
                Text("\(stamps) of \(place.requiredPunches) punches")
                    .font(.subheadline.monospacedDigit())
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 30)
        }
        .padding(20)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(theme.ink)
        .background(theme.paper, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(theme.ink.opacity(0.25)))
        .shadow(color: .black.opacity(0.12), radius: 4, y: -2)
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(place.name), \(place.rewardDescription)")
        .accessibilityValue("\(stamps) of \(place.requiredPunches) punches")
    }
}

struct PlaceStack: View {
    let title: String
    let places: [Place]
    let identifier: String
    let cardPrefix: String
    var titleIdentifier = ""
    var showsTitle = true
    var orderCollection: CardOrderCollection = .home
    var edit: (() -> Void)?
    @Environment(LoyaltyStore.self) private var store
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var showingGroups = false
    @State private var confirmingMemories = false
    @State private var failure: String?

    private var selectedPlaces: [Place] { store.activePlaces.filter { selected.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack { heading; Spacer(minLength: 12); controls }
                VStack(alignment: .leading, spacing: 8) { heading; controls }
            }
            // Right under the title, so it's in view however many cards follow.
            if selecting { selectionActions }
            if places.isEmpty {
                Text("No active places in this group").foregroundStyle(Color.muted)
            } else {
                LazyVStack(spacing: 20) {
                    ForEach(Array(places.enumerated()), id: \.element.id) { index, place in
                        card(place)
                            // Laid on the table by hand, so not perfectly straight.
                            .rotationEffect(.degrees(typeSize.isAccessibilitySize ? 0 : [-0.7, 0.5, -0.4][index % 3]))
                    }
                }
            }
        }
        .sheet(isPresented: $showingGroups, onDismiss: finishSelection) {
            GroupMembershipView(places: selectedPlaces)
        }
        .confirmationDialog("Move these cards to Memories?", isPresented: $confirmingMemories,
                            titleVisibility: .visible) {
            Button("Move to Memories") {
                for place in selectedPlaces { store.setArchived(true, for: place) }
                if let error = store.storageError { failure = error }
                else { finishSelection() }
            }
        } message: {
            Text("Keep their current punches. Available rewards remain usable.")
        }
        .alert("Couldn't update cards", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    @ViewBuilder private var heading: some View {
        if showsTitle {
            Text(title).font(.system(.title2, design: .rounded).weight(.black))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(titleIdentifier)
        } else {
            Text("\(places.count) \(places.count == 1 ? "cafe" : "cafes")")
                .font(.system(.subheadline, design: .rounded).weight(.bold)).foregroundStyle(Color.muted)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if !places.isEmpty {
                Button(selecting ? "Done" : "Select") {
                    if selecting { finishSelection() }
                    else { selecting = true }
                }
                .font(.system(.body, design: .rounded).weight(.heavy))
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel(selecting ? "Done selecting cards" : "Select cards in \(title)")
                .accessibilityIdentifier("\(identifier).select")
            }
            if let edit {
                Button(action: edit) {
                    Image(systemName: "square.and.pencil").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Edit \(title)")
                .accessibilityIdentifier("\(identifier).edit")
            }
        }
    }

    private func card(_ place: Place) -> some View {
        Group {
            if selecting {
                Button {
                    if selected.contains(place.id) { selected.remove(place.id) }
                    else { selected.insert(place.id) }
                } label: {
                    tile(place).cardThickness()
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: selected.contains(place.id) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 24))
                                .foregroundStyle(PaperCard.ink)
                                .frame(width: 44, height: 44)
                                .background(Color(hex: 0xFFF8EA), in: Circle())
                                .padding(8)
                        }
                        .accessibilityHidden(true)
                }
                .accessibilityLabel(place.name)
                .accessibilityValue(selected.contains(place.id) ? "Selected" : "Not selected")
                .accessibilityAddTraits(selected.contains(place.id) ? .isSelected : [])
                .accessibilityIdentifier("\(cardPrefix).\(place.id)")
            } else {
                NavigationLink(value: place) {
                    tile(place).cardZoomSource(place.id, cornerRadius: PaperCard.cornerRadius).cardThickness()
                }
            }
        }
        .buttonStyle(CardPressStyle(allowsMotion: branding.theme(for: place).allowsMotion))
        .accessibilityIdentifier("\(cardPrefix).\(place.id)")
        .modifier(CardOrderModifier(placeID: place.id, places: places, collection: orderCollection,
                                    enabled: !selecting))
    }

    private func tile(_ place: Place) -> some View {
        let member = store.membership(for: place)
        let stamps = member?.stamps ?? 0
        return PaperCard(place: place, stamps: stamps)
            .contentShape(RoundedRectangle(cornerRadius: 18))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(place.name), \(place.rewardDescription)")
            .accessibilityValue("\(stamps) of \(place.requiredPunches) punches\(member?.isFavorite == true ? ", Favorite" : "")")
            .accessibilityHint("Opens the place and its card.")
    }

    private var selectionActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack { selectedCount; Spacer(); actionButtons }
            VStack(alignment: .leading, spacing: 8) { selectedCount; actionButtons }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private var selectedCount: some View {
        Text("\(selected.count) selected").font(.subheadline)
            .fixedSize()
            .accessibilityIdentifier("\(identifier).selectedCount")
    }

    private var actionButtons: some View {
        HStack(spacing: 12) {
            let allFavorite = !selectedPlaces.isEmpty &&
                selectedPlaces.allSatisfy { store.membership(for: $0)?.isFavorite == true }
            Button {
                do {
                    for place in selectedPlaces { try store.setFavorite(!allFavorite, for: place) }
                    if let error = store.storageError { failure = error }
                    else { finishSelection() }
                } catch { failure = error.localizedDescription }
            } label: {
                Image(systemName: allFavorite ? "star.slash" : "star")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(allFavorite ? "Remove favorites" : "Favorite selected cards")
            .accessibilityIdentifier("\(identifier).favorite")
            Button { showingGroups = true } label: {
                Image(systemName: "folder.badge.plus").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Add selected cards to groups")
            .accessibilityIdentifier("\(identifier).groups")
            Button { confirmingMemories = true } label: {
                Image(systemName: "tray.and.arrow.down").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Move selected cards to Memories")
            .accessibilityIdentifier("\(identifier).memories")
        }
        .font(.system(size: 20))
        .disabled(selectedPlaces.isEmpty)
    }

    private func finishSelection() {
        selecting = false
        selected = []
    }
}

struct DiscoveryGallery: View {
    let title: String
    let places: [Place]
    let identifier: String
    let cardPrefix: String
    @Environment(LoyaltyStore.self) private var store
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var page = 0
    @State private var focusedPlace: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(title: title)
            let window = CollectionWindow(count: places.count, page: page, size: 6)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(Array(places[window.range])) { place in
                        NavigationLink(value: place) {
                            DiscoveryTile(
                                place: place,
                                isAdded: store.membership(for: place)?.archived == false
                            )
                            .cardZoomSource(place.id)
                        }
                        .buttonStyle(CardPressStyle(allowsMotion: branding.theme(for: place).allowsMotion))
                        .containerRelativeFrame(.horizontal) { width, _ in
                            typeSize.isAccessibilitySize || window.range.count == 1 ? width : width * 0.88
                        }
                        .accessibilityIdentifier("\(cardPrefix).\(place.id)")
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 14)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $focusedPlace)
            .sensoryFeedback(.selection, trigger: focusedPlace)
            .accessibilityIdentifier(identifier)
            .id(page)
            CollectionPager(page: $page, count: places.count, size: 6, identifier: identifier)
        }
        .onChange(of: places) {
            page = 0
            focusedPlace = places.first?.id
        }
        .onChange(of: page) { focusedPlace = nil }
    }
}

private struct DiscoveryTile: View {
    let place: Place
    let isAdded: Bool
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(\.reduceCardMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var theme: MerchantTheme { branding.theme(for: place) }
    private var allowsMotion: Bool { !reduceMotion && theme.allowsMotion }

    var body: some View {
        let allowsMotion = self.allowsMotion
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    MerchantCover(place: place, canRetry: false, poster: true)
                        .frame(height: 120)
                    caption.foregroundStyle(theme.ink)
                }
            } else {
                // A mini poster: the cafe's colour, its name big, and the card you'd collect.
                VStack(alignment: .leading, spacing: 10) {
                    Text(place.name.uppercased())
                        .font(.system(size: 44, weight: .black, design: .rounded))
                        .tracking(-0.5)
                        .lineLimit(3)
                        .minimumScaleFactor(0.5)
                    Text(place.neighborhood.uppercased())
                        .font(.system(.caption, design: .rounded).weight(.heavy))
                        .tracking(1)
                    Spacer(minLength: 16)
                    BeanStrip(stamps: 0, target: place.requiredPunches,
                              bean: Color(hex: theme.lightPaper).mix(with: .black, by: 0.32))
                    Label("Free \(place.rewardDescription.lowercased()) after \(place.requiredPunches) stamps",
                          systemImage: "cup.and.saucer.fill")
                        .font(.system(.subheadline, design: .rounded).weight(.heavy))
                }
                .foregroundStyle(theme.ink)
                .fontDesign(.rounded)
                .padding(22)
                .frame(maxWidth: .infinity, minHeight: 340, alignment: .topLeading)
                .background { PaperGrain(ink: theme.ink) }
            }
        }
        .background(theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(alignment: .topTrailing) {
            if isAdded {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.ink)
                    .padding(12)
                    .background(theme.paper, in: Circle())
                    .padding(16)
                    .accessibilityHidden(true)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(theme.ink.opacity(0.14)))
        .shadow(color: theme.ink.opacity(0.16), radius: 12, x: 0, y: 8)
        .contentShape(RoundedRectangle(cornerRadius: 22))
        .scrollTransition(.interactive, axis: .horizontal) { content, phase in
            content
                .scaleEffect(allowsMotion ? 1 - abs(phase.value) * 0.06 : 1)
                .rotation3DEffect(
                    .degrees(allowsMotion ? phase.value * -8 : 0),
                    axis: (x: 0, y: 1, z: 0), perspective: 0.35
                )
                .offset(y: allowsMotion ? abs(phase.value) * 8 : 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(place.name), \(place.neighborhood)")
        .accessibilityValue(
            "\(place.requiredPunches) stamps, \(place.rewardDescription)\(isAdded ? ", card added" : "")"
        )
        .accessibilityHint("Opens the place and its card.")
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(place.name)
                .font(.system(typeSize.isAccessibilitySize ? .headline : .title,
                              design: theme.fontDesign).weight(.semibold)).fontDesign(theme.fontDesign)
            Text(place.neighborhood).font(.caption)
            Text("\(place.requiredPunches) stamps / \(place.rewardDescription)")
                .font(.subheadline)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BrandingPreviewView: View {
    let place: Place
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(\.dismiss) private var dismiss
    @State private var selection: PhotosPickerItem?
    @State private var remoteURL = ""
    @State private var loading = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MerchantCover(place: place).frame(height: 200).listRowInsets(EdgeInsets())
                }
                Section {
                    PhotosPicker(selection: $selection, matching: .images, photoLibrary: .shared()) {
                        Text("Choose cover photo")
                            .frame(minHeight: 44)
                    }
                    .disabled(loading)
                    .accessibilityIdentifier("branding.choosePhoto")
                    if loading { ProgressView("Preparing image...") }
                    if branding.hasLocalPreview(for: place) {
                        Button("Remove local photo", role: .destructive) {
                            do { try branding.removeLocalPreview(for: place) }
                            catch { failure = error.localizedDescription }
                        }
                    }
                } footer: {
                    Text("Local preview only. This photo stays on this device and is not uploaded.")
                }
                Section {
                    TextField("https://", text: $remoteURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("branding.coverURL")
                    Button("Preview server image") {
                        do {
                            let value = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard let url = URL(string: value) else { throw BrandingError.invalidURL }
                            try branding.previewRemoteCover(url, for: place)
                        } catch { failure = error.localizedDescription }
                    }
                    .accessibilityIdentifier("branding.applyURL")
                    Button("Use original artwork") {
                        do {
                            try branding.previewRemoteCover(nil, for: place)
                            remoteURL = ""
                        } catch { failure = error.localizedDescription }
                    }
                } header: {
                    Text("Published image URL")
                } footer: {
                    Text("The merchant app uploads to your server. Customers load the published HTTPS image; they never receive upload credentials.")
                }
            }
            .appNavigationTitle("Preview branding")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(loading)
                }
            }
            .onAppear { remoteURL = branding.theme(for: place).coverURL?.absoluteString ?? "" }
            .task(id: selection) {
                guard let selection else { return }
                loading = true
                defer { loading = false }
                do {
                    guard let data = try await selection.loadTransferable(type: Data.self) else {
                        throw BrandingError.invalidImage
                    }
                    try await branding.savePreview(data, for: place)
                } catch is CancellationError {
                    // Closing a picker leaves the previous cover unchanged.
                } catch { failure = error.localizedDescription }
            }
            .alert("Couldn't update artwork", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("OK") { failure = nil }
            } message: { Text(failure ?? "") }
        }
        .interactiveDismissDisabled(loading)
    }
}

/// A row of coffee beans on a cream ticket strip with "5 of 8": the Home card's glance at progress.
struct BeanStrip: View {
    let stamps: Int
    let target: Int
    let bean: Color
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Beans and count side by side, or the count under the beans when large text needs the room.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 4) {
                ForEach(0..<target, id: \.self) { index in
                    Group {
                        if index == target - 1 {
                            Image(systemName: "cup.and.saucer.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(stamps >= target ? Color.onReward : Color.reward)
                                .frame(width: 20, height: 20)
                                .background { Circle().fill(stamps >= target ? Color.reward : .clear) }
                                .overlay { Circle().strokeBorder(Color.reward, style: StrokeStyle(lineWidth: 1.5, dash: stamps >= target ? [] : [2, 2])) }
                        } else if index < stamps {
                            CoffeeBean().fill(bean)
                                .overlay { CoffeeBeanCrease().stroke(Color(hex: 0xFAF2E2), style: StrokeStyle(lineWidth: 1.4, lineCap: .round)) }
                                .rotationEffect(.degrees(Double((index * 37) % 50) - 25))
                        } else {
                            Circle().strokeBorder(bean.opacity(0.4), style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
                        }
                    }
                    .frame(width: 20, height: 20)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text("\(stamps)").font(.system(.title2, design: .rounded).weight(.black))
                    .contentTransition(.numericText(value: Double(stamps)))
                    .animation(.snappy, value: stamps)
                Text("of \(target)").font(.system(.caption, design: .rounded).weight(.bold))
            }
            .monospacedDigit()
            .fixedSize()
        }
        .foregroundStyle(Color(hex: 0x2B1D14))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(hex: 0xFAF2E2), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityHidden(true)
    }
}
