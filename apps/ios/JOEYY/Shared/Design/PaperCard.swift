import SwiftUI

/// A business's loyalty card: the full card on Home (see CardFace), or a plain bar of its colour in lists.
struct PaperCard: View {
    /// `row` is the short bar in a list, `poster` the tall card at the top of Home.
    enum Style { case row, poster }

    let place: Place
    let stamps: Int
    var style: Style = .row
    /// Off while a list is being selected, where the tick takes the count's place. At the largest text sizes the count
    /// has its own line, so it stays.
    var showsCount = true
    /// An unpublished design, such as the one in the business's card maker.
    var themeOverride: MerchantTheme? = nil
    var coverOverride: UIImage? = nil
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(\.dynamicTypeSize) private var typeSize

    static let cornerRadius: CGFloat = 15
    static let rowRadius: CGFloat = 13
    /// Text on a cafe's colour.
    static let ink = Color(hex: 0x26170F)

    private var large: Bool { typeSize.isAccessibilitySize }
    private var theme: MerchantTheme { themeOverride ?? branding.theme(for: place) }
    private var hasPhoto: Bool { coverOverride != nil || (themeOverride == nil && branding.coverURL(for: place) != nil) }

    var body: some View {
        Group {
            if style == .poster { poster } else { row }
        }
        .fontDesign(.rounded)
        .foregroundStyle(Self.ink)
        // Paper doesn't invert: at night the card keeps its colours.
        .environment(\.colorScheme, .light)
    }

    @ViewBuilder private var poster: some View {
        if let products = theme.cardProducts(hasPhoto: hasPhoto) {
            ProductFace(theme: theme, name: place.name, stamps: stamps, target: place.requiredPunches,
                        status: place.cardStatus(stamps: stamps)) {
                ProductTray(products: products, count: place.requiredPunches) { index, _, spot in
                    ProductPlace(index: index, stamps: stamps, target: place.requiredPunches, theme: theme, spot: spot)
                }
            }
            .stampLogo(for: place, on: products)
        } else { paperPoster }
    }

    private var paperPoster: some View {
        let inks = theme.onCard(hasPhoto: hasPhoto)
        return CardFace(place: place, theme: theme, artStamps: stamps, hasPhoto: hasPhoto,
                        themeOverride: themeOverride, coverOverride: coverOverride) {
            CardWords(name: place.name, theme: theme, stamps: stamps, target: place.requiredPunches,
                      status: place.cardStatus(stamps: stamps), hasPhoto: hasPhoto) {
                CardSlots(target: place.requiredPunches) { index in
                    StampSpot(index: index, stamps: stamps, target: place.requiredPunches, theme: inks, onPhoto: hasPhoto, isPunched: true)
                }
            }
        }
    }

    private var row: some View {
        let layout = large
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(place.name).font(.system(.title3, design: theme.fontDesign).weight(.black)).fontDesign(theme.fontDesign)
                Text(place.cardStatus(stamps: stamps)).font(.system(.subheadline, design: .rounded).weight(.bold))
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("\(stamps)")
                    .font(.system(.largeTitle, design: .rounded).weight(.black))
                    .contentTransition(.numericText(value: Double(stamps)))
                    .animation(.snappy, value: stamps)
                Text("/\(place.requiredPunches)").font(.system(.headline, design: .rounded).weight(.black))
            }
            .monospacedDigit()
            .fixedSize()
            .opacity(showsCount || large ? 1 : 0)
            .accessibilityHidden(!(showsCount || large))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
        .background { theme.solid.overlay { PaperGrain() } }
        .cutCard(cornerRadius: Self.rowRadius)
    }
}

extension Place {
    /// What a card says under its stamps: how many are left, or that the reward is ready.
    func cardStatus(stamps: Int) -> String { rewardDescription.rewardProgress(left: requiredPunches - stamps) }

    /// "Seattle / Pike St" the way it's printed on a card: "Pike St, Seattle".
    var printedLocation: String {
        neighborhood.components(separatedBy: " / ").reversed().joined(separator: ", ")
    }
}

extension MerchantTheme {
    /// The cafe's colour itself, the same day and night.
    var solid: Color { Color(hex: lightPaper) }
    /// A pale sheet of the same colour, behind the cut shapes.
    var tint: Color { solid.mix(with: .white, by: 0.55, in: .device) }

    /// The same hue, dark enough for white text and for the cafe's own colour on top of it.
    var deep: Color {
        shade(brightness: 0.36)
    }

    func shade(brightness wanted: Double) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        UIColor(solid).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        // Greys and creams stay quiet; anything with a colour of its own gets a rich one.
        let rich = saturation < 0.08 ? saturation : min(0.88, 0.55 + saturation * 0.5)
        return Color(hue: hue, saturation: rich, brightness: saturation < 0.08 ? wanted * 0.47 : wanted)
    }

    /// One layer of cut paper: the first stamps are the deepest, the last the lightest.
    func layer(_ index: Int, of count: Int) -> Color {
        let step = Double(index) / Double(max(1, count - 1))
        let middle = deep.mix(with: solid, by: 0.45, in: .device)
        return step < 0.5 ? middle.mix(with: solid, by: 0.5 + step, in: .device)
            : solid.mix(with: .white, by: (step - 0.5) * 0.6, in: .device)
    }
}

// MARK: - Cut paper shapes

/// The shape a cafe's stamps stack up in. Sample cafes have their own; others follow the artwork the cafe chose.
enum CafePattern {
    case tracks, puffs, stones, hills, books, peaks

    init(placeID: String, artwork: MerchantTheme.Artwork) {
        switch placeID {
        case "saint-bread": self = .hills
        case "book-larder": self = .books
        case "gloom-coffee": self = .peaks
        default: self.init(artwork: artwork)
        }
    }

    init(artwork: MerchantTheme.Artwork) {
        switch artwork {
        case .rail: self = .tracks
        case .cloud: self = .puffs
        case .stone: self = .stones
        }
    }
}

/// A cafe's art for its card: the cafe's own photo if it has one, otherwise its cut paper.
struct CafeArt: View {
    let place: Place
    let stamps: Int
    /// An unpublished design and photo, in place of the ones customers have.
    var theme: MerchantTheme? = nil
    var cover: UIImage? = nil
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(\.reduceCardMotion) private var reduceMotion
    /// Layers a new card starts with, so its picture is never empty.
    private static let firstLayers = 4

    var body: some View {
        if let cover {
            Color.clear.overlay { Image(uiImage: cover).resizable().scaledToFill() }.clipped()
                // Clipping only hides the rest of the photo, which would still catch taps meant for buttons around it.
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else if theme == nil, branding.coverURL(for: place) != nil {
            MerchantCover(place: place)
        } else {
            let theme = theme ?? branding.theme(for: place)
            CutPaper(pattern: CafePattern(placeID: place.id, artwork: theme.artwork), theme: theme,
                     level: Double(stamps + Self.firstLayers), count: place.requiredPunches + Self.firstLayers)
                // A new stamp slides its own piece of paper up into place.
                .animation(reduceMotion || !theme.allowsMotion ? nil : .spring(response: 0.6, dampingFraction: 0.72), value: stamps)
        }
    }
}

/// Pieces of coloured card laid over each other, one per stamp, each with a small shadow on the one behind.
struct CutPaper: View, @MainActor Animatable {
    let pattern: CafePattern
    let theme: MerchantTheme
    var level: Double
    let count: Int

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    var body: some View {
        if let look = theme.drawnLook { LookArt(look: look, theme: theme) } else { layers }
    }

    private var layers: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(theme.tint))
            let pieces = Int(level.rounded(.up))
            // Later layers sit further back, so they're drawn first. Stones and books stand side by side.
            for index in (0..<max(0, pieces)).reversed() {
                let hidden = 1 - min(1, max(0, level - Double(index)))
                let path = piece(index, in: size).applying(.init(translationX: 0, y: hidden * size.height))
                context.drawLayer { layer in
                    layer.addFilter(.shadow(color: Color(hex: 0x321206).opacity(0.36), radius: 1.3, x: 0, y: -0.8))
                    layer.fill(path, with: .color(theme.layer(tone(index), of: count)))
                }
                if pattern == .books {
                    let spine = path.boundingRect
                    context.fill(Path(roundedRect: CGRect(x: spine.midX - spine.width * 0.22, y: spine.minY + 15,
                                                          width: spine.width * 0.44, height: 4), cornerRadius: 2),
                                 with: .color(theme.deep))
                }
            }
        }
        .background(theme.tint)
        .overlay { PaperGrain() }
        .clipped()
        .accessibilityHidden(true)
    }

    /// Neighbouring stones and books take turns being lighter and darker, so each one shows.
    private func tone(_ index: Int) -> Int {
        switch pattern {
        case .stones: [1, 4, 0, 3, 6][index % 5] * count / 10
        case .books: [0, 3, 1, 4, 2, 3][index % 6] * count / 6
        default: index
        }
    }

    private func piece(_ index: Int, in size: CGSize) -> Path {
        let w = size.width, h = size.height, step = Double(index + 1) / Double(max(1, count))
        switch pattern {
        case .tracks:
            let slope = min(26, h * 0.2), y = h - step * (h - slope - 4)
            return Path {
                $0.move(to: CGPoint(x: 0, y: y + slope))
                $0.addLine(to: CGPoint(x: w, y: y - slope))
                $0.addLine(to: CGPoint(x: w, y: h * 2))
                $0.addLine(to: CGPoint(x: 0, y: h * 2))
                $0.closeSubpath()
            }
        case .puffs:
            let across = max(2, (w / 76).rounded()), puff = w / across, rise = puff * 0.42
            let y = h - step * (h - rise - 4), start = index.isMultiple(of: 2) ? 0 : -puff / 2
            return Path { path in
                for number in 0...Int(across) {
                    path.addEllipse(in: CGRect(x: start + Double(number) * puff, y: y - rise, width: puff, height: rise * 2))
                }
                path.addRect(CGRect(x: 0, y: y, width: w, height: h * 2))
            }
        case .peaks:
            let across = max(3, (w / 50).rounded()), peak = w / across, y = h - step * (h - 24)
            let start = index.isMultiple(of: 2) ? 0 : -peak / 2
            return Path { path in
                path.move(to: CGPoint(x: start, y: y))
                for number in 0...Int(across) {
                    path.addLine(to: CGPoint(x: start + (Double(number) + 0.5) * peak, y: y - 20))
                    path.addLine(to: CGPoint(x: start + Double(number + 1) * peak, y: y))
                }
                path.addLine(to: CGPoint(x: w + peak, y: h * 2))
                path.addLine(to: CGPoint(x: start, y: h * 2))
                path.closeSubpath()
            }
        case .hills:
            let radius = h * (0.42 + step * 0.94)
            return Path(ellipseIn: CGRect(x: w / 2 - radius, y: h * 1.4 - radius, width: radius * 2, height: radius * 2))
        case .books:
            let width = w / Double(count), height = h * [0.72, 0.94, 0.64, 0.86, 0.76, 0.98][index % 6]
            return Path(roundedRect: CGRect(x: Double(index) * width, y: h - height, width: width - 2, height: height + 12),
                        cornerRadius: 5)
        case .stones:
            // Little piles of five, one after another.
            let piles = Double((count + 4) / 5), pile = Double(index / 5), row = index % 5
            let height = (h - 6) / 5, slot = w / piles
            let width = slot * [0.88, 0.74, 0.8, 0.56, 0.4][row]
            let nudge = [0, 0.03, -0.025, 0.025, -0.01][row] * slot * (index / 5 == 0 ? 1 : -1)
            return Path(roundedRect: CGRect(x: slot * (pile + 0.5) - width / 2 + nudge, y: h - Double(row + 1) * height - 3,
                                            width: width, height: height - 3), cornerRadius: height / 2)
        }
    }
}

// MARK: - Stamps

/// One place on the card: an empty circle pressed into it, a hand-stamped punch in the business's shape, or the reward at the end.
struct StampSpot: View {
    let index: Int
    let stamps: Int
    let target: Int
    let theme: MerchantTheme
    /// A photo shows through the empty places.
    var onPhoto = false
    /// On a full card, stamps are holes through it and empty places are numbered. Smaller cards print them.
    var isPunched = false

    /// The light teal of the reward on a cafe's deep colour. Teal always means something you've earned.
    static let free = Color(hex: 0x8FE8D6)
    /// The same teal on a light or bright card.
    static let deepFree = Color(hex: 0x0B5F56)

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            ZStack {
                if index == target - 1 {
                    let ready = stamps >= target
                    let dark = theme.cardMood == .dark
                    if ready { Circle().fill(dark ? Self.free : Self.deepFree) } else { pressed(theme.rewardInk, side: side) }
                    Image(systemName: theme.punchShape.rewardSymbol)
                        .font(.system(size: side * 0.4, weight: .bold))
                        .foregroundStyle(ready ? (dark ? theme.deep : .white) : theme.rewardInk)
                } else if index < stamps {
                    Group {
                        if isPunched {
                            PunchedHole(shape: theme.punchShape, color: theme.holeColor)
                        } else {
                            StampedPunch(shape: theme.punchShape, color: theme.stampInk, crease: theme.panel)
                        }
                    }
                    .rotationEffect(theme.punchShape.tilt(index))
                } else {
                    pressed(onPhoto ? .white.opacity(0.72) : theme.stampRim, side: side)
                    if isPunched {
                        Text("\(index + 1)").font(.system(size: side * 0.3, weight: .heavy, design: .rounded)).foregroundStyle(theme.panelInk)
                    }
                }
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func pressed(_ rim: Color, side: CGFloat) -> some View {
        Circle()
            .fill((onPhoto ? Color.black.opacity(0.2) : theme.panel).shadow(.inner(color: .black.opacity(theme.cardMood == .dark ? 0.5 : 0.2), radius: side * 0.05, y: side * 0.04)))
            .overlay { Circle().strokeBorder(rim, lineWidth: max(1.3, side * 0.035)) }
    }
}

// MARK: - The edge of the card

extension View {
    /// Trims a view to a piece of card: light on the top edge, a darker cut edge below.
    func cutCard(cornerRadius: CGFloat) -> some View {
        clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(
                    LinearGradient(stops: [.init(color: .white.opacity(0.55), location: 0), .init(color: .clear, location: 0.12),
                                           .init(color: .clear, location: 0.88), .init(color: .black.opacity(0.28), location: 1)],
                                   startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
    }

    /// The small shadow a card casts. Goes outside the zoom transition's source, which trims anything past the outline.
    func cardShadow(cornerRadius: CGFloat = PaperCard.cornerRadius) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius).fill(Color(hex: 0x3C1C0C))
                .padding(1)
                .shadow(color: .black.opacity(0.26), radius: 1, y: 1)
                .shadow(color: .black.opacity(0.2), radius: 5, y: 4)
                .accessibilityHidden(true)
        }
    }
}
