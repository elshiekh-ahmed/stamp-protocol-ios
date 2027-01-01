import SwiftUI

/// Something a business sells, as a 3D picture. On a product card every stamp puts one of these in its cut-out place.
/// Saved by name, so only ever add to this list. The pictures are in Products, one see-through file for each name.
enum CardProduct: String, Codable, CaseIterable, Identifiable, Sendable {
    case latteHeart, latteRosetta, latteTulip, americano
    case icedLatte, coldBrew, icedCaramel, icedMocha
    case togoRed, togoPink, togoGreen, togoBlue
    case bobaMilk, bobaStrawberry, bobaMatcha, bobaThai
    case doughnutPink, doughnutChocolate, doughnutVanilla, doughnutCherry
    case croissantPlain, croissantChocolate, cookieChip, cookieCocoa
    case tokenStar, tokenHeart, tokenCheck, tokenSmile, tokenLogo

    /// The most a card mixes.
    static let limit = 4

    enum Family: CaseIterable, Sendable { case latte, iced, togo, boba, doughnut, croissant, cookie, star, heart, badge }

    var id: String { rawValue }

    var family: Family {
        switch self {
        case .latteHeart, .latteRosetta, .latteTulip, .americano: .latte
        case .icedLatte, .coldBrew, .icedCaramel, .icedMocha: .iced
        case .togoRed, .togoPink, .togoGreen, .togoBlue: .togo
        case .bobaMilk, .bobaStrawberry, .bobaMatcha, .bobaThai: .boba
        case .doughnutPink, .doughnutChocolate, .doughnutVanilla, .doughnutCherry: .doughnut
        case .croissantPlain, .croissantChocolate: .croissant
        case .cookieChip, .cookieCocoa: .cookie
        case .tokenStar: .star
        case .tokenHeart: .heart
        case .tokenCheck, .tokenSmile, .tokenLogo: .badge
        }
    }

    var title: String {
        switch self {
        case .latteHeart: "Heart latte"
        case .latteRosetta: "Rosetta latte"
        case .latteTulip: "Tulip latte"
        case .americano: "Americano"
        case .icedLatte: "Iced latte"
        case .coldBrew: "Cold brew"
        case .icedCaramel: "Iced caramel latte"
        case .icedMocha: "Iced mocha"
        case .togoRed: "Red to-go cup"
        case .togoPink: "Pink to-go cup"
        case .togoGreen: "Green to-go cup"
        case .togoBlue: "Blue to-go cup"
        case .bobaMilk: "Milk tea boba"
        case .bobaStrawberry: "Strawberry boba"
        case .bobaMatcha: "Matcha boba"
        case .bobaThai: "Thai tea boba"
        case .doughnutPink: "Pink doughnut"
        case .doughnutChocolate: "Chocolate doughnut"
        case .doughnutVanilla: "Vanilla doughnut"
        case .doughnutCherry: "Cherry doughnut"
        case .croissantPlain: "Croissant"
        case .croissantChocolate: "Chocolate croissant"
        case .cookieChip: "Chocolate chip cookie"
        case .cookieCocoa: "Cocoa cookie"
        case .tokenStar: "Star"
        case .tokenHeart: "Heart"
        case .tokenCheck: "Check mark"
        case .tokenSmile: "Smiley"
        case .tokenLogo: "Your logo"
        }
    }

    /// Goes with any business, so it says nothing about what's sold.
    var isForAnyone: Bool { [.star, .heart, .badge].contains(family) }

    /// What a business usually gives away when it sells this.
    var reward: String {
        switch family {
        case .latte: "Latte"
        case .iced: "Iced coffee"
        case .togo: "Coffee"
        case .boba: "Boba tea"
        case .doughnut: "Doughnut"
        case .croissant: "Croissant"
        case .cookie: "Cookie"
        case .star, .heart, .badge: "Gift"
        }
    }

    /// Seen from above and about as wide as it is tall, unlike a standing cup.
    var isRound: Bool {
        switch family {
        case .latte, .doughnut, .croissant, .cookie, .star, .heart, .badge: true
        case .iced, .togo, .boba: false
        }
    }

    @MainActor var image: UIImage? { ProductPictures.image(self) }
}

@MainActor private enum ProductPictures {
    private static var loaded: [CardProduct: UIImage] = [:]

    static func image(_ product: CardProduct) -> UIImage? {
        if let image = loaded[product] { return image }
        guard let url = Bundle.main.url(forResource: product.rawValue, withExtension: "webp"),
              let image = UIImage(contentsOfFile: url.path)?.preparingForDisplay() else { return nil }
        loaded[product] = image
        return image
    }
}

// MARK: - Where the products go

/// Places for 3 to 12 products: as many rows as make them largest, each row in the middle of the card.
struct ProductLayout {
    struct Spot { let center: CGPoint; let product: CardProduct }

    /// How much bigger than its drawing size everything is.
    let scale: CGFloat
    let cell: CGSize
    let spots: [Spot]
    /// Standing cups set the spacing, and anything round beside them is drawn smaller to match.
    let hasCups: Bool

    init(products: [CardProduct], count: Int, in size: CGSize) {
        hasCups = products.contains { !$0.isRound }
        let unit = hasCups ? CGSize(width: 82, height: 143) : CGSize(width: 110, height: 94)
        let largest: CGFloat = hasCups ? 1.3 : 1.2
        func fit(_ rows: Int) -> CGFloat {
            let columns = CGFloat((count + rows - 1) / rows)
            return min(largest, size.width / (columns * unit.width), size.height / (CGFloat(rows) * unit.height))
        }
        let rows = (1...4).max { fit($0) < fit($1) } ?? 2
        scale = max(0.01, fit(rows))
        cell = CGSize(width: unit.width * scale, height: unit.height * scale)
        let base = count / rows, extra = count % rows
        // One left over goes in the middle row, two go in the outer rows: 3, 2, 3.
        let widths = (0..<rows).map { row -> Int in
            guard rows == 3 else { return base + (row < extra ? 1 : 0) }
            return base + (extra == 1 ? (row == 1 ? 1 : 0) : extra == 2 ? (row == 1 ? 0 : 1) : 0)
        }
        var spots: [Spot] = []
        for (row, width) in widths.enumerated() {
            for column in 0..<width {
                let x = size.width / 2 + (CGFloat(column) - CGFloat(width - 1) / 2) * cell.width
                let y = size.height / 2 + (CGFloat(row) - CGFloat(rows - 1) / 2) * cell.height
                spots.append(Spot(center: CGPoint(x: x, y: y), product: Self.product(spots.count, from: products)))
            }
        }
        self.spots = spots
    }

    /// The products take turns. Each time round starts one further on, so the same one isn't always above itself.
    static func product(_ index: Int, from products: [CardProduct]) -> CardProduct {
        guard !products.isEmpty else { return .latteHeart }
        let shift = products.count > 2 ? index / products.count * 2 : 0
        return products[(index + shift) % products.count]
    }
}

/// The tray of a product card: every place at its own spot. `place` draws one, so the opened card can animate it.
struct ProductTray<Place: View>: View {
    let products: [CardProduct]
    let count: Int
    @ViewBuilder let place: (Int, CardProduct, ProductSpot) -> Place

    var body: some View {
        GeometryReader { room in
            let layout = ProductLayout(products: products, count: count, in: room.size)
            ForEach(Array(layout.spots.enumerated()), id: \.offset) { index, spot in
                place(index, spot.product, ProductSpot(product: spot.product, scale: layout.scale, besideCups: layout.hasCups))
                    .frame(width: layout.cell.width, height: layout.cell.height)
                    .position(spot.center)
            }
        }
        .accessibilityHidden(true)
    }
}

/// How one product sits in its cell. Drawing sizes: a cup stands on a point near the bottom, anything round is centred.
struct ProductSpot {
    let product: CardProduct
    let scale: CGFloat
    let besideCups: Bool

    private var shrinks: Bool { product.isRound && besideCups }
    var unit: CGFloat { scale * (shrinks ? 0.72 : 1) }

    /// The point the picture and cut-out are drawn from.
    func origin(in size: CGSize) -> CGPoint {
        if !product.isRound { return CGPoint(x: size.width / 2, y: size.height - 6 * scale) }
        return CGPoint(x: size.width / 2, y: shrinks ? size.height - 54 * scale : size.height / 2)
    }

    var pictureSize: CGSize {
        product.isRound ? CGSize(width: 176 * unit, height: 176 * unit) : CGSize(width: 170 * unit, height: 214 * unit)
    }

    func pictureCenter(in size: CGSize) -> CGPoint {
        let origin = origin(in: size)
        return CGPoint(x: origin.x, y: origin.y + (product.isRound ? 0 : -55 * unit))
    }

    func transform(in size: CGSize) -> CGAffineTransform {
        let origin = origin(in: size)
        return CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: unit, y: unit)
    }
}

/// The product itself, with its own shadow.
struct ProductPicture: View {
    let spot: ProductSpot
    let theme: MerchantTheme

    var body: some View {
        GeometryReader { room in
            if let image = spot.product.image {
                Image(uiImage: image).resizable().interpolation(.high)
                    .overlay { if spot.product == .tokenLogo { BadgeFace(theme: theme, size: 70 * spot.unit).offset(y: -2 * spot.unit) } }
                    .frame(width: spot.pictureSize.width, height: spot.pictureSize.height)
                    .position(spot.pictureCenter(in: room.size))
            }
        }
        .allowsHitTesting(false)
    }
}

/// What's printed on the logo badge. Without a logo it's the business's own stamp shape in its colour.
struct BadgeFace: View {
    let theme: MerchantTheme
    let size: CGFloat
    @Environment(\.cardLogo) private var logo

    var body: some View {
        if let logo {
            Image(uiImage: logo).resizable().scaledToFill().frame(width: size, height: size).clipShape(.circle)
                // The same soft light as the badge, so it looks printed on.
                .overlay { Circle().fill(LinearGradient(colors: [.white.opacity(0.22), .clear, .black.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)) }
        } else {
            StampedPunch(shape: theme.punchShape, color: theme.shade(brightness: 0.52), crease: Color(hex: 0xFBF5EC))
                .frame(width: size * 0.62, height: size * 0.62)
        }
    }
}

extension EnvironmentValues {
    /// The logo of the business whose card is drawn. The business side sets it from this phone.
    @Entry var cardLogo: UIImage?
}

/// Loads a published business's logo when its stamps need it. One that's already known wins.
private struct StampLogo: ViewModifier {
    let url: URL?
    @Environment(\.cardLogo) private var known
    @State private var loaded: UIImage?

    func body(content: Content) -> some View {
        content.environment(\.cardLogo, known ?? loaded).loads(known == nil ? url : nil, into: $loaded)
    }
}

extension View {
    func stampLogo(for place: Place, on products: [CardProduct]) -> some View {
        modifier(StampLogo(url: products.contains(.tokenLogo) ? place.logoURL : nil))
    }
}

/// An empty place: the product's outline cut into the card. The last one is mint from the start, because it's the reward.
struct ProductHole: View {
    let spot: ProductSpot
    let theme: MerchantTheme
    let isReward: Bool

    /// A croissant curves away from its own middle.
    private var giftHeight: CGFloat { spot.product.family == .croissant ? 13 : spot.product.isRound ? 0 : 44 }

    var body: some View {
        GeometryReader { room in
            let move = spot.transform(in: room.size), unit = spot.unit
            let fill = isReward ? StampSpot.free : theme.trayHole
            let family = spot.product.family
            ZStack {
                if let straw = ProductOutline.straw(family)?.applying(move) { straw.fill(fill) }
                let outline = ProductOutline.body(family).applying(move)
                outline.fill(fill.shadow(.inner(color: .black.opacity(isReward ? 0.3 : 0.5), radius: 4.5 * unit, x: 2.5 * unit, y: 3.5 * unit)))
                outline.stroke(.white.opacity(0.3), lineWidth: 0.8)
                if family == .doughnut, !isReward {
                    // The card shows through the middle.
                    Path(ellipseIn: CGRect(x: -10, y: -9.6, width: 20, height: 17.2)).applying(move).fill(theme.trayPaper)
                }
                if isReward {
                    Image(systemName: "gift.fill").font(.system(size: 25 * unit, weight: .bold)).foregroundStyle(StampSpot.deepFree)
                        .position(x: room.size.width / 2, y: spot.origin(in: room.size).y - giftHeight * unit)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// One place on a card that isn't moving.
struct ProductPlace: View {
    let index: Int
    let stamps: Int
    let target: Int
    let theme: MerchantTheme
    let spot: ProductSpot

    var body: some View {
        if index < stamps { ProductPicture(spot: spot, theme: theme) } else { ProductHole(spot: spot, theme: theme, isReward: index == target - 1) }
    }
}

/// Cut-out outlines, in the same drawing sizes as the pictures.
private enum ProductOutline {
    static func body(_ family: CardProduct.Family) -> Path {
        switch family {
        case .latte: Path(ellipseIn: CGRect(x: -48.5, y: -45, width: 97, height: 88))
        case .doughnut: Path(ellipseIn: CGRect(x: -50, y: -44.5, width: 100, height: 89))
        case .cookie: Path(ellipseIn: CGRect(x: -48, y: -45, width: 96, height: 90))
        case .croissant: smooth(croissant)
        case .star: smooth(star)
        case .heart: smooth(heart)
        case .badge: Path(ellipseIn: CGRect(x: -45.5, y: -45.5, width: 91, height: 89))
        case .boba:
            cup(top: 30.5, height: 84, rim: 34) { path in
                path.addArc(center: CGPoint(x: 0, y: -91.5), radius: 30.5, startAngle: .zero, endAngle: .degrees(180), clockwise: true,
                            transform: CGAffineTransform(translationX: 0, y: -91.5).scaledBy(x: 1, y: 0.77).translatedBy(x: 0, y: 91.5))
            }
        case .iced:
            cup(top: 31, height: 90, rim: 34.5) { path in
                path.addLine(to: CGPoint(x: 28, y: -102))
                path.addLine(to: CGPoint(x: -28, y: -102))
            }
        case .togo:
            cup(top: 30.5, height: 95, rim: 33.8) { path in
                path.addLine(to: CGPoint(x: 27.5, y: -109))
                path.addQuadCurve(to: CGPoint(x: 20.5, y: -113.5), control: CGPoint(x: 26.5, y: -113))
                path.addLine(to: CGPoint(x: -20.5, y: -113.5))
                path.addQuadCurve(to: CGPoint(x: -27.5, y: -109), control: CGPoint(x: -26.5, y: -113))
            }
        }
    }

    private static let croissant: [(CGFloat, CGFloat)] = [
        (-14, -37), (0, -38), (14, -37), (28, -30), (38, -21), (44, -11), (49, -2), (50, 7),
        (48, 20), (43, 28), (36, 32), (29, 28), (21, 19), (10, 13), (-2, 12), (-11, 16),
        (-19, 25), (-24, 35), (-32, 36.5), (-42, 30), (-46, 20), (-48, 8), (-43, -9), (-34, -24),
    ]

    private static let star: [(CGFloat, CGFloat)] = [
        (-0.2, -42.8), (6.8, -44.7), (11.2, -35.8), (14.2, -29), (16.7, -24), (19.8, -20.8), (24.2, -18.5), (31, -16.7), (40.4, -14), (44.7, -7.9),
        (37.5, -0.8), (31.4, 4.2), (27.4, 8.2), (25.3, 12.2), (24.6, 17.2), (24.8, 24.2), (25.3, 34.2), (19.9, 38.7), (11.2, 34), (4.7, 30.1),
        (-0.2, 27.7), (-4.6, 27), (-9.5, 28), (-16.2, 30.7), (-25.1, 33.6), (-31.8, 30.9), (-29.9, 20.8), (-28.4, 13.6), (-27.4, 8), (-28.1, 3.6),
        (-30.6, -0.8), (-35, -6.3), (-41, -14.1), (-39.8, -21), (-29.9, -22.4), (-22.2, -22.8), (-16.8, -23.7), (-12.8, -25.6), (-9.3, -29), (-5.5, -34.7),
    ]

    private static let heart: [(CGFloat, CGFloat)] = [
        (-1.3, -26.8), (4.6, -33.1), (12.4, -37.4), (21.3, -38.9), (30.1, -37.2), (37.8, -32.5), (42.9, -25.2), (45.2, -16.6), (44.8, -7.8),
        (42.3, 0.3), (39, 7.4), (35.1, 13.6), (31, 19), (26.6, 23.8), (22.1, 28.3), (17.3, 32.6), (11.9, 36.6), (5.6, 39.7),
        (-1.3, 39), (-7.8, 36.7), (-13.5, 33.7), (-18.7, 30.3), (-23.6, 26.9), (-28.5, 23.1), (-32.9, 18.6), (-37.6, 13.5), (-41.7, 7.4),
        (-45.5, 0.3), (-47.4, -7.8), (-47, -16.3), (-43.9, -24.2), (-37.8, -30.3), (-30, -33.9), (-21.5, -34.6), (-13.3, -32.7), (-6.4, -28.4),
    ]

    /// A soft line through the middle of each pair of points.
    private static func smooth(_ points: [(CGFloat, CGFloat)]) -> Path {
        func middle(_ index: Int) -> CGPoint {
            let first = points[index % points.count], second = points[(index + 1) % points.count]
            return CGPoint(x: (first.0 + second.0) / 2, y: (first.1 + second.1) / 2)
        }
        return Path { path in
            path.move(to: middle(points.count - 1))
            for (index, point) in points.enumerated() { path.addQuadCurve(to: middle(index), control: CGPoint(x: point.0, y: point.1)) }
            path.closeSubpath()
        }
    }

    static func straw(_ family: CardProduct.Family) -> Path? {
        switch family {
        case .boba: straw(from: CGPoint(x: 6.4, y: -106), to: CGPoint(x: 10.6, y: -130), width: 4.2)
        case .iced: straw(from: CGPoint(x: 7, y: -98), to: CGPoint(x: 11.4, y: -134), width: 3)
        default: nil
        }
    }

    private static func straw(from start: CGPoint, to end: CGPoint, width: CGFloat) -> Path {
        Path {
            $0.move(to: CGPoint(x: start.x + width, y: start.y))
            $0.addLine(to: CGPoint(x: end.x + width, y: end.y))
            $0.addLine(to: CGPoint(x: end.x - width, y: end.y - 1))
            $0.addLine(to: CGPoint(x: start.x - width, y: start.y))
            $0.closeSubpath()
        }
    }

    private static func cup(top: CGFloat, height: CGFloat, rim: CGFloat, lid: (inout Path) -> Void) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: -19.5, y: -1))
        path.addLine(to: CGPoint(x: 19.5, y: -1))
        path.addQuadCurve(to: CGPoint(x: 21.8, y: -3), control: CGPoint(x: 21.5, y: -1))
        path.addLine(to: CGPoint(x: top, y: -height))
        path.addQuadCurve(to: CGPoint(x: rim, y: -height - 3.5), control: CGPoint(x: rim, y: -height - 0.5))
        path.addQuadCurve(to: CGPoint(x: top, y: -height - 7.5), control: CGPoint(x: rim, y: -height - 7))
        lid(&path)
        path.addLine(to: CGPoint(x: -top, y: -height - 7.5))
        path.addQuadCurve(to: CGPoint(x: -rim, y: -height - 3.5), control: CGPoint(x: -rim, y: -height - 7))
        path.addQuadCurve(to: CGPoint(x: -top, y: -height), control: CGPoint(x: -rim, y: -height - 0.5))
        path.addLine(to: CGPoint(x: -21.8, y: -3))
        path.addQuadCurve(to: CGPoint(x: -19.5, y: -1), control: CGPoint(x: -21.5, y: -1))
        path.closeSubpath()
        return path
    }
}

// MARK: - The card

/// A card of products: one sheet of the business's colour with the name on top, the tray, and what's left to collect.
/// The same four by five as every other card.
struct ProductFace<Tray: View>: View {
    let theme: MerchantTheme
    let name: String
    var detail = ""
    let stamps: Int
    let target: Int
    let status: String
    var statusIdentifier = ""
    var hidesName = false
    var showsCount = true
    @ViewBuilder let tray: Tray
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title2) private var nameSize: CGFloat = 25

    /// The whole card turns the colour of something earned.
    private var isFull: Bool { showsCount && stamps >= target }

    var body: some View {
        ProductFaceLayout {
            heading
            tray
            Text(status)
                .font(.system(.title3, design: .rounded).weight(.black))
                .tracking(-0.2)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.leading)
                .accessibilityIdentifier(statusIdentifier)
        }
        .foregroundStyle(isFull ? Color(hex: 0x06382F) : theme.trayInk)
        .background {
            (isFull ? StampSpot.free : theme.trayPaper)
                .overlay { LinearGradient(colors: [.white.opacity(0.09), .clear, .black.opacity(0.09)], startPoint: .topLeading, endPoint: .bottomTrailing) }
                .overlay { PaperGrain() }
        }
        .fontDesign(.rounded)
        .cutCard(cornerRadius: PaperCard.cornerRadius)
        // Paper doesn't invert: at night the card keeps its colours.
        .environment(\.colorScheme, .light)
    }

    private var heading: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(.system(size: nameSize, weight: .black, design: theme.fontDesign)).fontDesign(theme.fontDesign)
                    .tracking(-0.3)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(0.6)
                    .accessibilityHidden(hidesName)
                if !detail.isEmpty { Text(detail).font(.system(.subheadline, design: .rounded).weight(.bold)).lineLimit(1) }
            }
            .multilineTextAlignment(.leading)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if showsCount {
                Text("\(stamps) of \(target)")
                    .font(.system(.callout, design: .rounded).weight(.black))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(stamps)))
                    .animation(.snappy, value: stamps)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Words keep the height they need and the tray gets the rest. Only large text makes the card taller.
private struct ProductFaceLayout: Layout {
    private let side: CGFloat = 18, top: CGFloat = 15, bottom: CGFloat = 18, gap: CGFloat = 8

    private func words(_ subviews: Subviews, width: CGFloat) -> (heading: CGFloat, line: CGFloat) {
        let room = ProposedViewSize(width: max(0, width - side * 2), height: nil)
        return (subviews[0].sizeThatFits(room).height, subviews[2].sizeThatFits(room).height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 400)).width
        let words = words(subviews, width: width)
        return CGSize(width: width, height: max(width * 1.25, top + words.heading + gap + width * 0.72 + gap + words.line + bottom))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let words = words(subviews, width: bounds.width), width = bounds.width - side * 2
        subviews[0].place(at: CGPoint(x: bounds.minX + side, y: bounds.minY + top), proposal: .init(width: width, height: words.heading))
        let trayTop = bounds.minY + top + words.heading + gap, lineTop = bounds.maxY - bottom - words.line
        subviews[1].place(at: CGPoint(x: bounds.minX + 12, y: trayTop),
                          proposal: .init(width: bounds.width - 24, height: max(0, lineTop - gap - trayTop)))
        subviews[2].place(at: CGPoint(x: bounds.minX + side, y: lineTop), proposal: .init(width: width, height: words.line))
    }
}

extension MerchantTheme {
    /// Products on the card, unless the business's own photo fills it.
    func cardProducts(hasPhoto: Bool) -> [CardProduct]? {
        guard !hasPhoto, let products, !products.isEmpty else { return nil }
        return products
    }

    /// One flat sheet of the business's colour: rich enough for white words when the card is dark.
    var trayPaper: Color {
        switch cardMood {
        case .dark: shade(brightness: 0.52)
        case .light: solid.mix(with: .white, by: 0.68, in: .device)
        case .bright: solid
        }
    }

    var trayInk: Color { panelInk }

    var trayHole: Color {
        switch cardMood {
        case .dark: shade(brightness: 0.26)
        case .light: solid.mix(with: deep, by: 0.28, in: .device)
        case .bright: solid.mix(with: deep, by: 0.62, in: .device)
        }
    }
}
