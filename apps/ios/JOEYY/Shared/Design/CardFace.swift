import SwiftUI

/// A business's card, the same shape everywhere: four wide and five tall. Its own photo fills the whole card, or JOEYY
/// draws the top from its colour and stamp over a deep lower half. The words and stamps always sit in the lower half.
struct CardFace<Content: View>: View {
    let place: Place
    let theme: MerchantTheme
    /// How many layers of cut paper show, for the looks that grow with every stamp.
    let artStamps: Int
    let hasPhoto: Bool
    /// An unpublished design and photo, in place of the ones customers have.
    var themeOverride: MerchantTheme? = nil
    var coverOverride: UIImage? = nil
    @ViewBuilder let content: Content

    var body: some View {
        CardFaceLayout(overlapsArt: hasPhoto) {
            CafeArt(place: place, stamps: artStamps, theme: themeOverride, cover: coverOverride)
                .overlay { if theme.namesThePicture(hasPhoto: hasPhoto) { BigName(name: place.name, theme: theme) } }
            content
                .foregroundStyle(theme.onCard(hasPhoto: hasPhoto).panelInk)
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 17)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .background {
                    if hasPhoto {
                        // Dark enough behind the words to read them on any photo, fading out above them.
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black.opacity(0.58)], startPoint: .top, endPoint: .bottom).frame(height: 70)
                            LinearGradient(colors: [.black.opacity(0.58), .black.opacity(0.76)], startPoint: .top, endPoint: .bottom)
                        }
                        .padding(.top, -70)
                    } else {
                        theme.panel.overlay { PaperGrain() }.shadow(color: .black.opacity(0.4), radius: 1.5, y: -1)
                    }
                }
        }
        .fontDesign(.rounded)
        .cutCard(cornerRadius: PaperCard.cornerRadius)
        // Paper doesn't invert: at night the card keeps its colours.
        .environment(\.colorScheme, .light)
    }
}

/// Keeps the card four by five, and lets it grow taller only when large text needs the room.
private struct CardFaceLayout: Layout {
    /// A photo runs behind the words; drawn art stops where they start.
    let overlapsArt: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 400)).width
        let words = subviews[1].sizeThatFits(.init(width: width, height: nil)).height
        return CGSize(width: width, height: max(width * 1.25, words + width * 0.34))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ideal = subviews[1].sizeThatFits(.init(width: bounds.width, height: nil)).height
        let words = max(ideal, bounds.height * 0.515)
        subviews[0].place(at: bounds.origin, proposal: .init(width: bounds.width, height: overlapsArt ? bounds.height : bounds.height - words + 2))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - words), proposal: .init(width: bounds.width, height: words))
    }
}

/// The lower half of a card: name and count, two rows of places for stamps, and what's left to collect.
struct CardWords<Slots: View>: View {
    let name: String
    let theme: MerchantTheme
    let stamps: Int
    let target: Int
    let status: String
    var statusIdentifier = ""
    var hidesName = false
    let hasPhoto: Bool
    @ViewBuilder let slots: Slots
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title2) private var nameSize: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if typeSize.isAccessibilitySize {
                title().fixedSize(horizontal: false, vertical: true)
                count
            } else {
                // A little smaller on one line beats two lines, which cover more of the picture.
                ViewThatFits(in: .horizontal) {
                    top { title().lineLimit(1) }
                    top { title(scale: 0.86).lineLimit(1) }
                    top { title(scale: 0.86).lineLimit(2).minimumScaleFactor(0.8) }
                }
            }
            slots
            if !namesPicture { line }
        }
    }

    private var namesPicture: Bool { theme.namesThePicture(hasPhoto: hasPhoto) }

    private func top(@ViewBuilder _ title: () -> some View) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 10) {
            title()
            Spacer(minLength: 0)
            count
        }
    }

    @ViewBuilder private func title(scale: CGFloat = 1) -> some View {
        // When the name is the picture, what's left to collect takes its place.
        if namesPicture { line } else {
            Text(name)
                .font(.system(size: nameSize * scale, weight: .black, design: theme.fontDesign)).fontDesign(theme.fontDesign)
                .tracking(-0.3)
                .multilineTextAlignment(.leading)
                .accessibilityHidden(hidesName)
        }
    }

    private var line: some View {
        Text(status)
            .font(.system(.callout, design: .rounded).weight(.heavy))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(statusIdentifier)
    }

    private var count: some View {
        Text("\(stamps) of \(target)")
            .font(.system(.callout, design: .rounded).weight(.black))
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(stamps)))
            .animation(.snappy, value: stamps)
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// The places for stamps, in at most two rows.
struct CardSlots<Slot: View>: View {
    let target: Int
    @ViewBuilder let slot: (Int) -> Slot

    static func columns(for target: Int) -> Int { target <= 5 ? target : (target + 1) / 2 }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: Self.columns(for: target)), spacing: 8) {
            ForEach(0..<target, id: \.self) { slot($0).frame(maxWidth: 58) }
        }
    }
}

/// The business's name as large as it goes, for the look where the name is the picture.
struct BigName: View {
    let name: String
    let theme: MerchantTheme

    /// Sized so the longest word stays in one piece.
    private var size: CGFloat {
        min(56, 430 / CGFloat(max(1, name.split(separator: " ").map(\.count).max() ?? 1)))
    }

    var body: some View {
        Text(name)
            .font(.system(size: size, weight: .black, design: theme.fontDesign)).fontDesign(theme.fontDesign)
            .tracking(-1)
            .lineLimit(3)
            .minimumScaleFactor(0.4)
            .multilineTextAlignment(.leading)
            .foregroundStyle(PaperCard.ink)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

extension MerchantTheme {
    /// A photo is always shaded dark behind the words, whatever the card's own mood.
    func onCard(hasPhoto: Bool) -> MerchantTheme {
        guard hasPhoto else { return self }
        var theme = self
        theme.cardMood = .dark
        return theme
    }

    func namesThePicture(hasPhoto: Bool) -> Bool { drawnLook == .bigName && !hasPhoto }

    /// A hole punched through the card shows the pale page behind it. On a light card a pale hole couldn't be seen.
    var holeColor: Color { cardMood == .dark ? Color(hex: 0xFBF6F4) : stampInk }
}

/// A stamp punched right through the card, with a darker edge where the light doesn't reach. Lines inside the shape
/// stay part of the card, so its picture shows in them.
struct PunchedHole: View {
    let shape: PunchShape
    let color: Color

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size), hole = shape.body(in: rect)
            context.fill(hole, with: .color(color.mix(with: .black, by: 0.4, in: .device)))
            context.drawLayer { layer in
                layer.clip(to: hole)
                layer.translateBy(x: 0, y: max(1, size.height * 0.035))
                layer.fill(hole, with: .color(color))
            }
            context.blendMode = .destinationOut
            context.fill(shape.detail(in: rect), with: .color(.black))
        }
    }
}
