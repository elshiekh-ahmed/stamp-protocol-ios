import SwiftUI

/// The picture on a business's card. Slopes and waves are the original cut paper and are saved as the card's artwork;
/// the others are saved as `MerchantTheme.look`.
enum CardLook: String, Codable, CaseIterable, Identifiable, Sendable {
    case slopes, waves, cutOut, bigStamp, print, stripes, checks, bigName

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slopes: "Slopes"
        case .waves: "Waves"
        case .cutOut: "Cut-out"
        case .bigStamp: "Big stamp"
        case .print: "Print"
        case .stripes: "Stripes"
        case .checks: "Checks"
        case .bigName: "Big name"
        }
    }

    /// A look this version doesn't know yet shows as slopes, instead of making the whole card unreadable.
    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .slopes
    }
}

/// The colour of the half of the card that holds the stamps.
enum CardMood: String, Codable, CaseIterable, Identifiable, Sendable {
    case dark, light, bright

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .dark
    }
}

extension MerchantTheme {
    /// What the look picker shows and changes. Nil for older cards with stacked stones, which aren't offered any more.
    var cardLook: CardLook? {
        get { drawnLook ?? (artwork == .rail ? .slopes : artwork == .cloud ? .waves : nil) }
        set {
            look = nil
            switch newValue {
            case .slopes: artwork = .rail
            case .waves: artwork = .cloud
            default: look = newValue
            }
        }
    }

    /// The look, unless it's one of the original cut papers.
    var drawnLook: CardLook? { look == .slopes || look == .waves ? nil : look }

    /// Dark is saved as "no choice", so older cards aren't changed by picking it again.
    var cardMood: CardMood {
        get { mood ?? .dark }
        set { mood = newValue == .dark ? nil : newValue }
    }

    /// Behind the stamps.
    var panel: Color {
        switch cardMood {
        case .dark: deep
        case .light: tint.mix(with: .white, by: 0.62, in: .device)
        case .bright: solid
        }
    }

    /// Text on the panel.
    var panelInk: Color { cardMood == .dark ? .white : deep.mix(with: .black, by: 0.5, in: .device) }

    /// The stamps on the panel, and the lines left without ink in them.
    var stampInk: Color {
        switch cardMood {
        case .dark: solid
        case .light: solid.mix(with: deep, by: 0.3, in: .device)
        case .bright: panelInk
        }
    }

    /// The outline of an empty place on the panel.
    var stampRim: Color {
        switch cardMood {
        case .dark: .white.opacity(0.42)
        case .light: deep.opacity(0.6)
        case .bright: panelInk.opacity(0.7)
        }
    }

    /// The reward on the panel. Teal, except on a bright card, where teal can't be read until it's filled in.
    var rewardInk: Color {
        switch cardMood {
        case .dark: StampSpot.free
        case .light: StampSpot.deepFree
        case .bright: panelInk
        }
    }
}

/// The looks that aren't a stack of cut paper, drawn from the business's own colour and stamp.
struct LookArt: View {
    let look: CardLook
    let theme: MerchantTheme

    private static let white = Color(hex: 0xFFFAF6)

    var body: some View {
        Canvas { context, size in
            let ground = switch look {
            case .cutOut, .stripes: theme.tint
            case .checks: Self.white
            default: theme.solid
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(ground))
            switch look {
            case .cutOut: cutOut(context, size)
            case .bigStamp: bigStamp(context, size)
            case .print: pattern(context, size)
            case .stripes: stripes(context, size)
            case .checks: checks(context, size)
            case .bigName, .slopes, .waves: break
            }
        }
        .overlay { PaperGrain() }
        .clipped()
        .accessibilityHidden(true)
    }

    /// Small pictures of a look put the shape in the middle, so it can be recognised.
    private func isSmall(_ size: CGSize) -> Bool { size.width < 110 }

    private func stamp(_ context: GraphicsContext, at center: CGPoint, size: CGFloat, degrees: Double,
                       color: Color, crease: Color) {
        var context = context
        context.translateBy(x: center.x, y: center.y)
        context.rotate(by: .degrees(degrees))
        let rect = CGRect(x: -size / 2, y: -size / 2, width: size, height: size)
        context.fill(theme.punchShape.body(in: rect), with: .color(color))
        context.fill(theme.punchShape.detail(in: rect), with: .color(crease))
    }

    /// The stamp cut through sheet after sheet of paper.
    private func cutOut(_ context: GraphicsContext, _ size: CGSize) {
        let side = min(size.height * 0.92, size.width * 0.62)
        let center = isSmall(size) ? CGPoint(x: size.width / 2, y: size.height * 0.54)
            : CGPoint(x: size.width - side * 0.66, y: size.height * (size.height > 200 ? 0.62 : 0.55))
        let colors = [theme.solid, theme.solid.mix(with: theme.deep, by: 0.3, in: .device),
                      theme.solid.mix(with: theme.deep, by: 0.65, in: .device), theme.tint]
        for (scale, color) in zip([1.36, 1, 0.64, 0.3], colors) {
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.34), radius: 1.5, x: 0, y: -0.8))
                stamp(layer, at: center, size: side * scale, degrees: -8, color: color, crease: color)
            }
        }
    }

    /// One large stamp running off the edge.
    private func bigStamp(_ context: GraphicsContext, _ size: CGSize) {
        let side = min(size.height * 1.32, size.width * (isSmall(size) ? 1.1 : 0.8))
        let center = isSmall(size) ? CGPoint(x: size.width * 0.6, y: size.height * 0.66)
            : CGPoint(x: size.width - side * 0.34, y: size.height - side * 0.22)
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 1.5))
            stamp(layer, at: center, size: side, degrees: -14, color: theme.deep, crease: theme.solid)
        }
    }

    /// The stamp over and over, like wrapping paper.
    private func pattern(_ context: GraphicsContext, _ size: CGSize) {
        let gap = isSmall(size) ? 32.0 : 52.0
        for row in 0...Int(size.height / (gap * 0.8)) + 1 {
            for column in 0...Int(size.width / gap) + 1 {
                stamp(context,
                      at: CGPoint(x: Double(column) * gap + (row.isMultiple(of: 2) ? 0 : gap / 2), y: Double(row) * gap * 0.8 + 8),
                      size: gap * 0.6, degrees: Double((column * 47 + row * 31) % 50 - 25),
                      color: (column + row).isMultiple(of: 3) ? theme.deep : theme.tint, crease: theme.solid)
            }
        }
    }

    /// Striped, with the rounded edge of a shop's awning.
    private func stripes(_ context: GraphicsContext, _ size: CGSize) {
        let count = isSmall(size) ? 3 : max(7, Int(size.width / 39) | 1), width = size.width / Double(count)
        for index in 0..<count {
            let rect = CGRect(x: Double(index) * width, y: -width, width: width, height: size.height + width - 6)
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.2), radius: 1.5, x: 0, y: 1.5))
                layer.fill(Path(roundedRect: rect, cornerRadius: width / 2),
                           with: .color(index.isMultiple(of: 2) ? theme.solid : Self.white))
            }
        }
    }

    private func checks(_ context: GraphicsContext, _ size: CGSize) {
        let side = isSmall(size) ? 14.0 : 25.0, ink = GraphicsContext.Shading.color(theme.solid.opacity(0.5))
        for column in stride(from: 0, to: size.width, by: side * 2) {
            context.fill(Path(CGRect(x: column, y: 0, width: side, height: size.height)), with: ink)
        }
        for row in stride(from: 0, to: size.height, by: side * 2) {
            context.fill(Path(CGRect(x: 0, y: row, width: size.width, height: side)), with: ink)
        }
    }
}

/// The business's name on top of its picture, in its own lettering: on a paper label where the picture is busy,
/// or as large as it goes when the name is the picture.
struct CardNameplate: View {
    let name: String
    var detail = ""
    let theme: MerchantTheme
    var size: CGFloat = 22
    /// A photo can be any colour, so the name always gets a label on it.
    var onPhoto = false

    private var needsLabel: Bool {
        if onPhoto { return true }
        return switch theme.drawnLook {
        case .print, .stripes, .checks: true
        case .cutOut, .bigStamp: name.count > 12
        default: false
        }
    }

    /// Sized so the longest word stays in one piece.
    private var bigSize: CGFloat {
        let longest = name.split(separator: " ").map(\.count).max() ?? 1
        return min(size * 2, 430 / CGFloat(max(1, longest)))
    }

    var body: some View {
        let big = theme.drawnLook == .bigName && !onPhoto
        VStack(alignment: .leading, spacing: 3) {
            Text(name)
                .font(.system(size: big ? bigSize : size, weight: .black, design: theme.fontDesign))
                .fontDesign(theme.fontDesign)
                .tracking(big ? -1 : -0.3)
                .lineLimit(big ? 3 : 2)
                .minimumScaleFactor(0.6)
            if !detail.isEmpty {
                Text(detail).font(.system(.subheadline, design: .rounded).weight(.bold)).fontDesign(.rounded)
            }
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(PaperCard.ink)
        .padding(.horizontal, needsLabel ? 14 : 0)
        .padding(.vertical, needsLabel ? 7 : 0)
        .background {
            if needsLabel {
                RoundedRectangle(cornerRadius: 13).fill(Color(hex: 0xFFFAF6)).shadow(color: .black.opacity(0.25), radius: 2, y: 1.5)
            }
        }
    }
}
