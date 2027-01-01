import SwiftUI

/// What a new business's stamps look like. Picking one is the first choice, because it says what the business does:
/// it brings a color and a reward that go with it, and both can be changed next.
struct StampKind: Identifiable, Hashable, Sendable {
    let name: String
    /// Every version of it. Alone on a card they take turns, so the card isn't the same picture eight times.
    let products: [CardProduct]
    /// Printed on the cream seal, and the card's shape wherever a product can't be drawn.
    let shape: PunchShape
    let palette: String
    var mood = CardMood.dark
    let reward: String
    /// A second reward to suggest.
    let idea: String

    var id: String { name }
    var isLogo: Bool { name == "Your logo" }
    /// Uses the one seal a card can print on, for the logo or for a shape.
    var isPrinted: Bool { products == [.tokenLogo] }

    /// The first eight are what a new owner sees before "See more".
    static let few = 8
    static let all = [
        StampKind(name: "Latte", products: [.latteHeart, .latteRosetta, .latteTulip, .americano], shape: .cup, palette: "Red", reward: "Latte", idea: "Drink of your choice"),
        StampKind(name: "Boba", products: [.bobaMilk, .bobaStrawberry, .bobaMatcha, .bobaThai], shape: .cup, palette: "Plum", reward: "Boba tea", idea: "Drink of your choice"),
        StampKind(name: "Doughnut", products: [.doughnutPink, .doughnutChocolate, .doughnutVanilla, .doughnutCherry], shape: .bread, palette: "Blue", reward: "Doughnut", idea: "Pastry"),
        // Says nothing about what a business sells, so nobody has to fit a category.
        StampKind(name: "Star", products: [.tokenStar], shape: .star, palette: "Tan", mood: .light, reward: "Gift", idea: "Free visit"),
        StampKind(name: "Scissors", products: [.tokenLogo], shape: .scissors, palette: "Red", reward: "Haircut", idea: "Beard trim"),
        StampKind(name: "Flower", products: [.tokenLogo], shape: .flower, palette: "Rose", mood: .light, reward: "Bouquet", idea: "Gift"),
        StampKind(name: "Paw", products: [.tokenLogo], shape: .paw, palette: "Green", reward: "Treat bag", idea: "Wash"),
        StampKind(name: "Your logo", products: [.tokenLogo], shape: .star, palette: "Blue", reward: "Gift", idea: "Free visit"),
        StampKind(name: "Iced coffee", products: [.icedLatte, .coldBrew, .icedCaramel, .icedMocha], shape: .cup, palette: "Blue", mood: .bright, reward: "Iced coffee", idea: "Drink of your choice"),
        StampKind(name: "To-go cup", products: [.togoRed, .togoPink, .togoBlue, .togoGreen], shape: .cup, palette: "Green", reward: "Coffee", idea: "Drink of your choice"),
        StampKind(name: "Croissant", products: [.croissantPlain, .croissantChocolate], shape: .bread, palette: "Rose", mood: .bright, reward: "Croissant", idea: "Pastry"),
        StampKind(name: "Cookie", products: [.cookieChip, .cookieCocoa], shape: .bread, palette: "Tan", mood: .light, reward: "Cookie", idea: "Pastry"),
        StampKind(name: "Book", products: [.tokenLogo], shape: .book, palette: "Blue", reward: "Paperback", idea: "Coffee"),
        StampKind(name: "Leaf", products: [.tokenLeaf], shape: .leaf, palette: "Green", mood: .light, reward: "Massage", idea: "Free visit"),
        StampKind(name: "Check mark", products: [.tokenCheck], shape: .star, palette: "Ink", mood: .light, reward: "Gift", idea: "Free visit"),
        StampKind(name: "Sun", products: [.tokenSun], shape: .star, palette: "Orange", reward: "Class", idea: "Free visit"),
    ]

    /// The kinds on a card, in the order they come.
    static func on(_ theme: MerchantTheme) -> [StampKind] {
        var kinds: [StampKind] = []
        for product in theme.products ?? [] {
            let kind = product == .tokenLogo
                ? all.first { $0.isPrinted && $0.shape == theme.punchShape } ?? all.first { $0.isLogo }
                : all.first { $0.products.contains(product) }
            if let kind, !kinds.contains(kind) { kinds.append(kind) }
        }
        return kinds
    }

    /// One kind shows all its versions, two take turns evenly, and three or four give one each.
    static func products(for kinds: [StampKind]) -> [CardProduct] {
        if kinds.count == 1 { return kinds[0].products }
        let each = kinds.count == 2 ? min(2, kinds.map(\.products.count).min() ?? 1) : 1
        return (0..<each).flatMap { version in kinds.map { $0.products[version] } }
    }

    /// Puts kinds on a card. Two that use the printed seal can't share it, so the newest one wins.
    static func set(_ kinds: [StampKind], on design: inout CardDesign) {
        guard let first = kinds.first else { return }
        let printed = kinds.last(where: \.isPrinted)
        let kept = kinds.filter { !$0.isPrinted || $0 == printed }
        design.theme.products = products(for: kept)
        design.theme.punchShape = printed?.shape ?? first.shape
        design.coverJPEG = nil
    }

    static func clash(_ kind: StampKind, with kinds: [StampKind]) -> Bool { kind.isPrinted && kinds.contains { $0.isPrinted && $0 != kind } }
}

/// Every kind of stamp as a picture, with "See more" and "Mix it up" under it.
struct StampChoices: View {
    let theme: MerchantTheme
    let hasPicked: Bool
    @Binding var mixing: Bool
    let pick: (StampKind) -> Void
    let chooseLogo: () -> Void
    @State private var showsAll = false
    @Environment(\.cardLogo) private var logo
    @Environment(\.dynamicTypeSize) private var typeSize

    private var large: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        let chosen = hasPicked ? StampKind.on(theme) : []
        VStack(spacing: 10) {
            if large { grid(chosen) } else {
                ScrollViewReader { reader in
                    ScrollView { grid(chosen).padding(2) }
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: 164)
                        .padding(-2)
                        .onAppear { if let last = chosen.first(where: { !StampKind.all.prefix(StampKind.few).contains($0) }) { showsAll = true; reveal(last, reader) } }
                        .onChange(of: showsAll) { if showsAll, chosen.allSatisfy({ StampKind.all.prefix(StampKind.few).contains($0) }) { reveal(StampKind.all[StampKind.few], reader) } }
                }
            }
            let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                SoftChip(title: showsAll ? "See less" : "See more", selected: false) { showsAll.toggle() }
                    .accessibilityIdentifier("stamp.more")
                SoftChip(title: "Mix it up", selected: mixing) { mixing.toggle() }
                    .accessibilityIdentifier("stamp.mix")
                if chosen.contains(where: \.isLogo) {
                    SoftChip(title: logo == nil ? "Add logo" : "Change logo", selected: false, action: chooseLogo)
                        .accessibilityIdentifier("stamp.logo")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The next row peeks out above and below, so it's clear there is more to scroll to.
    private func reveal(_ kind: StampKind, _ reader: ScrollViewProxy) {
        Task { withAnimation(.snappy) { reader.scrollTo(kind.id, anchor: .center) } }
    }

    private func grid(_ chosen: [StampKind]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: large ? 2 : 4), spacing: 8) {
            ForEach(showsAll ? StampKind.all : Array(StampKind.all.prefix(StampKind.few))) { kind in
                let selected = chosen.contains(kind)
                Button { pick(kind) } label: { tile(kind, selected) }
                    .buttonStyle(.plain)
                    .id(kind.id)
                    .accessibilityLabel(kind.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("stamp.kind.\(kind.name)")
            }
        }
    }

    private func tile(_ kind: StampKind, _ selected: Bool) -> some View {
        VStack(spacing: 1) {
            Color.clear.frame(height: 52).overlay {
                if let product = kind.products.first, let image = product.image {
                    Image(uiImage: image).resizable().scaledToFit().scaleEffect(product.isRound ? 1.3 : 1.15)
                        .overlay { if product == .tokenLogo { BadgeFace(theme: printed(kind), size: 32).offset(y: -1) } }
                }
            }
            // A shape stays a shape, whatever the logo is.
            .environment(\.cardLogo, kind.isLogo ? logo : nil)
            Text(kind.name)
                .font(.system(.caption, design: .rounded).weight(.heavy))
                .foregroundStyle(Color.primary)
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 3)
        }
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, minHeight: 76)
        .background(Color.paper)
        .clipShape(.rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? Color.primary : .clear, lineWidth: 2.5) }
        .overlay(alignment: .topTrailing) {
            if selected {
                Image(systemName: "checkmark.circle.fill").font(.body.weight(.bold))
                    .symbolRenderingMode(.palette).foregroundStyle(Color.paper, Color.espresso).padding(4)
            }
        }
        .contentShape(Rectangle())
    }

    private func printed(_ kind: StampKind) -> MerchantTheme {
        var theme = theme
        theme.punchShape = kind.shape
        CardPalette.all.first { $0.name == kind.palette }?.apply(to: &theme)
        return theme
    }
}

/// How the business's name is written on the card, each in its own lettering.
struct LetteringChoices: View {
    @Binding var theme: MerchantTheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 8) {
            ForEach(MerchantTheme.Typeface.allCases, id: \.self) { typeface in
                let selected = theme.typeface == typeface
                Button { theme.typeface = typeface } label: {
                    Text(typeface.title)
                        .font(.system(.subheadline, design: typeface.fontDesign).weight(.black)).fontDesign(typeface.fontDesign)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(selected ? Color.paper : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selected ? Color.espresso : Color.rule.opacity(0.55), in: .rect(cornerRadius: 14))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(typeface.title) lettering")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("card.typeface.\(typeface.rawValue)")
            }
        }
    }
}
