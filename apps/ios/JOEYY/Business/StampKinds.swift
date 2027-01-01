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

/// Stamps sorted so they're easy to find. Only for browsing: one card can take from all of them.
enum StampShelf: String, CaseIterable, Identifiable, Sendable {
    case drinks = "Drinks", bakery = "Bakery", shops = "Shops", anything = "Anything"

    var id: String { rawValue }

    var kinds: [StampKind] {
        let names = switch self {
        case .drinks: ["Latte", "Iced coffee", "To-go cup", "Boba"]
        case .bakery: ["Doughnut", "Croissant", "Cookie"]
        case .shops: ["Scissors", "Flower", "Paw", "Book"]
        case .anything: ["Your logo", "Star", "Check mark", "Sun", "Leaf"]
        }
        return names.compactMap { name in StampKind.all.first { $0.name == name } }
    }

    static func holding(_ kind: StampKind) -> StampShelf { allCases.first { $0.kinds.contains(kind) } ?? .anything }
}

/// A kind of stamp as a small picture.
private struct StampPicture: View {
    let kind: StampKind
    let theme: MerchantTheme
    let size: CGFloat
    @Environment(\.cardLogo) private var logo

    var body: some View {
        Color.clear.frame(height: size).overlay {
            if let product = kind.products.first, let image = product.image {
                Image(uiImage: image).resizable().scaledToFit().scaleEffect(product.isRound ? 1.3 : 1.15)
                    .overlay { if product == .tokenLogo { BadgeFace(theme: printed, size: size * 0.62).offset(y: -1) } }
            }
        }
        // A shape stays a shape, whatever the logo is.
        .environment(\.cardLogo, kind.isLogo ? logo : nil)
    }

    private var printed: MerchantTheme {
        var theme = theme
        theme.punchShape = kind.shape
        CardPalette.all.first { $0.name == kind.palette }?.apply(to: &theme)
        return theme
    }
}

/// The stamps on the card so far, and the way to add one. A tap below fills the outlined place.
struct StampSlots: View {
    let kinds: [StampKind]
    let theme: MerchantTheme
    /// The place being filled. One past the last is an empty one.
    let slot: Int
    let select: (Int) -> Void
    let remove: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                let active = index == slot
                HStack(spacing: 0) {
                    Button { select(index) } label: {
                        StampPicture(kind: kind, theme: theme, size: 36).frame(width: 46, height: 46).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(kind.name), on your card")
                    .accessibilityHint("Pick another stamp to swap it")
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("stamp.slot.\(kind.name)")
                    if active, kinds.count > 1 {
                        Button { remove(index) } label: {
                            Image(systemName: "xmark").font(.footnote.weight(.black)).foregroundStyle(Color.muted)
                                .frame(width: 44, height: 46).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(kind.name)")
                        .accessibilityIdentifier("stamp.remove")
                    }
                }
                .background(Color.surface, in: .rect(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(active ? Color.primary : Color.rule, lineWidth: active ? 2.5 : 1.5).allowsHitTesting(false) }
            }
            if !kinds.isEmpty, slot >= kinds.count {
                Button { select(kinds.count - 1) } label: {
                    Text("?").font(.system(.title3, design: .rounded).weight(.black)).foregroundStyle(Color.primary)
                        .frame(width: 46, height: 46)
                        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary, style: StrokeStyle(lineWidth: 2.5, dash: [5, 4])) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel adding a stamp")
                .accessibilityIdentifier("stamp.cancel")
            } else if !kinds.isEmpty, kinds.count < CardProduct.limit {
                SoftChip(title: kinds.count < 3 ? "+ Add another" : "+ Add", selected: false) { select(kinds.count) }
                    .fixedSize()
                    .accessibilityLabel("Add another stamp")
                    .accessibilityIdentifier("stamp.add")
            }
        }
        .frame(minHeight: 46)
    }
}

/// Every kind of stamp as a big picture, one shelf at a time.
struct StampChoices: View {
    let theme: MerchantTheme
    let chosen: [StampKind]
    @Binding var shelf: StampShelf
    /// Taller phones get taller pictures.
    let roomy: Bool
    let pick: (StampKind) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var large: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        let kinds = shelf.kinds
        VStack(spacing: 10) {
            let tabs = large ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
            tabs { ForEach(StampShelf.allCases) { tab($0) } }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: large || kinds.count == 4 ? 2 : 3), spacing: 8) {
                ForEach(kinds) { kind in
                    let selected = chosen.contains(kind)
                    Button { pick(kind) } label: { tile(kind, selected) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(kind.name)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("stamp.kind.\(kind.name)")
                }
            }
            // Two rows tall on every shelf, so the card above doesn't jump.
            .frame(minHeight: large ? nil : roomy ? 218 : 162, alignment: .top)
        }
    }

    private func tab(_ item: StampShelf) -> some View {
        let selected = item == shelf, count = chosen.count > 1 ? chosen.filter(item.kinds.contains).count : 0
        return Button { shelf = item } label: {
            HStack(spacing: 5) {
                Text(item.rawValue).lineLimit(1).minimumScaleFactor(0.7)
                if count > 0 {
                    Text("\(count)").font(.system(.caption2, design: .rounded).weight(.black)).foregroundStyle(selected ? Color.espresso : Color.paper)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(selected ? Color.paper : Color.espresso, in: .capsule)
                }
            }
            .font(.system(.subheadline, design: .rounded).weight(.heavy))
            .foregroundStyle(selected ? Color.paper : Color.primary)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(selected ? Color.espresso : Color.rule.opacity(0.55), in: .rect(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count > 0 ? "\(item.rawValue), \(count) on your card" : item.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("stamp.shelf.\(item.rawValue)")
    }

    private func tile(_ kind: StampKind, _ selected: Bool) -> some View {
        VStack(spacing: 2) {
            StampPicture(kind: kind, theme: theme, size: roomy ? 78 : 50)
            Text(kind.name)
                .font(.system(.subheadline, design: .rounded).weight(.heavy))
                .foregroundStyle(Color.primary)
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 3)
        }
        .padding(.top, 2)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity)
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
