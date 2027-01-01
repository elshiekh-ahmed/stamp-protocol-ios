import PhotosUI
import SwiftUI

// The choices that make up a card. The guided setup and the card maker show the same ones.

/// Finished cards to start from. The best few come first, so a new owner isn't faced with all of them.
struct ReadyCardGrid: View {
    @Binding var group: ReadyCard.Group
    /// Cards already changed, shown as they were left.
    let drafts: [String: ProgramDraft]
    let name: String
    var location = ""
    /// Only cards made of stamps the guided setup can also pick.
    var onlyProducts = false
    let pick: (ReadyCard) -> Void
    @State private var showsAll = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private let few = 6

    var body: some View {
        let cards = ReadyCard.cards(in: group).filter { !onlyProducts || !$0.products.isEmpty }, shortened = group == .all && !showsAll
        VStack(alignment: .leading, spacing: 18) {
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
                ForEach(shortened ? Array(cards.prefix(few)) : cards) { tile($0) }
            }
            if shortened {
                Button("See all \(cards.count) cards") { showsAll = true }
                    .buttonStyle(SecondaryButton())
                    .accessibilityIdentifier("card.seeAll")
            }
        }
        .sensoryFeedback(.selection, trigger: group) { _, _ in Haptic.on }
    }

    private func tile(_ card: ReadyCard) -> some View {
        let saved = drafts[card.id], shown = saved ?? card.draft(from: .starter)
        let title = saved == nil ? card.name : "\(card.name), your draft"
        return Button { pick(card) } label: {
            VStack(spacing: 8) {
                SmallCard {
                    BusinessCardTile(name: name, location: location, reward: shown.rewardDescription,
                                     requiredPunches: shown.requiredPunches, design: shown.design, stamps: min(5, shown.requiredPunches - 1))
                }
                Text(title)
                    .font(.system(.subheadline, design: .rounded).weight(.heavy))
                    .foregroundStyle(Color.primary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("card.ready.\(card.name)")
    }
}

/// What customers get, and how many stamps it takes.
struct RewardChoices: View {
    @Binding var draft: ProgramDraft
    @FocusState.Binding var typing: Bool
    var showsRange = true

    /// Rewards that go with what's on the card, one press each.
    private var ideas: [String] {
        let kinds = StampKind.on(draft.design.theme)
        var ideas: [String] = []
        for idea in kinds.map(\.reward) + kinds.map(\.idea) + (kinds.isEmpty ? ["Free visit"] : []) + ["$5 off"] where !ideas.contains(idea) { ideas.append(idea) }
        return ideas
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("What they get, such as a free visit", text: $draft.rewardDescription)
                .font(.system(.body, design: .rounded).weight(.semibold))
                .focused($typing)
                .submitLabel(.done)
                .padding(.horizontal, 14)
                .frame(minHeight: 50)
                .background(Color.paper, in: .rect(cornerRadius: 14))
                .accessibilityLabel("Reward")
                .accessibilityIdentifier("card.reward")
            if !typing {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(ideas, id: \.self) { idea in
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
            if !typing, showsRange {
                Text("Any number from \(ProgramDraft.punchRange.lowerBound) to \(ProgramDraft.punchRange.upperBound), one each visit.")
                    .font(.system(.footnote, design: .rounded)).foregroundStyle(Color.muted)
            }
        }
    }
}

/// Up to four things to mix on a product card.
struct ItemChoices: View {
    @Binding var theme: MerchantTheme
    /// Called with the logo as a PNG when one is chosen for the badge.
    let onLogo: (Data) -> Void
    @Environment(\.cardLogo) private var logo
    @State private var logoItem: PhotosPickerItem?
    @State private var pickingLogo = false
    @State private var note: String?
    @State private var order: [CardProduct] = []

    private var chosen: [CardProduct] { theme.products ?? [] }

    /// The kind already on the card comes first.
    private var sorted: [CardProduct] {
        let families = Set(chosen.map(\.family)), forAnyone = chosen.contains(where: \.isForAnyone)
        func isClose(_ product: CardProduct) -> Bool { families.contains(product.family) || (forAnyone && product.isForAnyone) }
        let all = CardProduct.allCases.filter { $0.image != nil }
        return all.filter(isClose) + all.filter { !isClose($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal) {
                LazyHGrid(rows: [GridItem(.fixed(78), spacing: 8), GridItem(.fixed(78))], spacing: 8) {
                    ForEach(order.isEmpty ? sorted : order) { product in
                        let selected = chosen.contains(product)
                        Button { toggle(product) } label: { ItemTile(product: product, theme: theme, selected: selected) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(product.title)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("card.item.\(product.rawValue)")
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -16)
            if chosen.contains(.tokenLogo), note == nil {
                Button { pickingLogo = true } label: {
                    Label(logo != nil ? "Change your logo" : theme.punchShape.isTradeMark ? "Swap the \(theme.punchShape.rawValue) for your logo" : "Add your logo",
                          systemImage: "photo")
                        .font(.system(.subheadline, design: .rounded).weight(.heavy))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TextButton())
                .padding(.vertical, -8)
                .accessibilityIdentifier("card.items.logo")
            } else {
                Text(note ?? "Mix up to four of anything here.")
                    .font(.system(.footnote, design: .rounded).weight(note == nil ? .regular : .bold))
                    .foregroundStyle(note == nil ? Color.muted : Color.primary)
                    .accessibilityIdentifier("card.items.note")
            }
        }
        .photosPicker(isPresented: $pickingLogo, selection: $logoItem, matching: .images)
        .task(id: logoItem) {
            guard let logoItem else { return }
            let data = try? await logoItem.loadTransferable(type: Data.self)
            let png = await Task.detached { data.flatMap { LogoProcessor.normalizedPNG(from: $0) } }.value
            guard !Task.isCancelled else { return }
            if let png { onLogo(png) } else { note = "That picture couldn't be used. Try another." }
            self.logoItem = nil
        }
        // Worked out once, so tiles don't jump about while choosing.
        .onAppear { order = sorted }
    }

    private func toggle(_ product: CardProduct) {
        var chosen = chosen
        note = nil
        if let index = chosen.firstIndex(of: product) {
            guard chosen.count > 1 else { note = "A card needs at least one."; return }
            chosen.remove(at: index)
        } else {
            guard chosen.count < CardProduct.limit else { note = "You have four. Take one off first."; return }
            chosen.append(product)
            if product == .tokenLogo, logo == nil { pickingLogo = true }
        }
        theme.products = chosen
    }
}

/// The card's colour, and how dark it is.
struct ColorChoices: View {
    @Binding var theme: MerchantTheme
    let hasPhoto: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 14) {
            LazyVGrid(columns: typeSize.isAccessibilitySize ? [GridItem(.adaptive(minimum: 130), spacing: 10)]
                : Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
                ForEach(CardPalette.all) { palette in
                    let selected = palette.matches(theme)
                    Button { palette.apply(to: &theme) } label: {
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
            if hasPhoto {
                Text("Your color shows around your card when it's open.")
                    .font(.system(.footnote, design: .rounded)).foregroundStyle(Color.muted)
            } else {
                Picker("Card", selection: $theme.cardMood) {
                    ForEach(CardMood.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("card.mood")
            }
        }
    }

    private func colored(_ palette: CardPalette) -> MerchantTheme {
        var theme = theme
        palette.apply(to: &theme)
        return theme
    }
}

/// Opens the photo library for a logo, and hands it over as a PNG.
private struct LogoPicker: ViewModifier {
    @Binding var picking: Bool
    let onLogo: (Data) -> Void
    @State private var item: PhotosPickerItem?
    @State private var failed = false

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $picking, selection: $item, matching: .images)
            .task(id: item) {
                guard let item else { return }
                let data = try? await item.loadTransferable(type: Data.self)
                let png = await Task.detached { data.flatMap { LogoProcessor.normalizedPNG(from: $0) } }.value
                guard !Task.isCancelled else { return }
                if let png { onLogo(png) } else { failed = true }
                self.item = nil
            }
            .alert("That picture couldn't be used", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Try another one.")
            }
    }
}

/// Asked before publishing a card with a logo stamp and no logo, which customers would see as a plain shape.
private struct MissingLogo: ViewModifier {
    @Binding var asking: Bool
    let onLogo: (Data) -> Void
    let onStar: () -> Void
    @State private var picking = false

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Add your logo?", isPresented: $asking, titleVisibility: .visible) {
                Button("Choose logo") { picking = true }
                Button("Use a star instead", action: onStar)
            } message: {
                Text("One of your stamps is your logo, and you haven't added it yet.")
            }
            .picksLogo($picking, onLogo: onLogo)
    }
}

extension View {
    func picksLogo(_ picking: Binding<Bool>, onLogo: @escaping (Data) -> Void) -> some View { modifier(LogoPicker(picking: picking, onLogo: onLogo)) }

    func asksForMissingLogo(_ asking: Binding<Bool>, onLogo: @escaping (Data) -> Void, onStar: @escaping () -> Void) -> some View {
        modifier(MissingLogo(asking: asking, onLogo: onLogo, onStar: onStar))
    }
}

/// With very large text the whole card would push the choices off the screen, so it's small, beside its words.
struct LargeTextPreview<Card: View, Words: View>: View {
    let tap: () -> Void
    @ViewBuilder let card: Card
    @ViewBuilder let words: Words

    var body: some View {
        HStack(spacing: 14) {
            SmallCard { card }
                .frame(width: 112)
                .contentShape(Rectangle())
                .onTapGesture(perform: tap)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("card.preview")
            VStack(alignment: .leading, spacing: 4) { words }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
    }
}

struct SoftChip: View {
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

struct ItemTile: View {
    let product: CardProduct
    let theme: MerchantTheme
    let selected: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 14).fill(Color.paper)
            .overlay {
                if let image = product.image {
                    Image(uiImage: image).resizable().scaledToFit().scaleEffect(product.isRound ? 1.35 : 1.25)
                        .overlay { if product == .tokenLogo { BadgeFace(theme: theme, size: 33).offset(y: -1) } }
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
struct ChoiceTile<Picture: View>: View {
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
struct PunchPicker: View {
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
