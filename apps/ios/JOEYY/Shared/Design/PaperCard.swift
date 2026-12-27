import SwiftUI

/// A cafe's loyalty card as a thing you could pick up: thick cream card, the cafe's colour printed inside a border,
/// and a bean stamped by hand for every visit. Every card has the same layout, so none looks more important than
/// another just because of where it sits. The texture stays quiet: you notice it up close, not at first glance.
struct PaperCard: View {
    let place: Place
    let stamps: Int
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    static let cornerRadius: CGFloat = 18
    static let ink = Color(hex: 0x3A2A1C)
    private static let readyInk = Color(hex: 0x0B5D57)

    private var theme: MerchantTheme { branding.theme(for: place) }
    private var full: Bool { stamps >= place.requiredPunches }
    private var large: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            print
            if large {
                VStack(alignment: .leading, spacing: 12) {
                    beans
                    progress
                    if full { ReadyStamp() }
                }
                .padding(.horizontal, 6)
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) { beans; progress }
                    if full { ReadyStamp().fixedSize() }
                }
                .padding(.horizontal, 6)
            }
        }
        .padding(10)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fontDesign(.rounded)
        .foregroundStyle(Self.ink)
        .background { CardFace(cornerRadius: Self.cornerRadius, dimmed: colorScheme == .dark) }
        // Paper doesn't invert: at night the card stays cream and its colours stay printed.
        .environment(\.colorScheme, .light)
    }

    /// The printed part: the cafe's colour with its name and its shop.
    private var print: some View {
        let layout = large
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(place.name)
                .font(.system(.title2, design: .rounded).weight(.black))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            MerchantCover(place: place, canRetry: false, cutout: true)
                .frame(width: 112, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 2))
        }
        .foregroundStyle(Color(hex: theme.lightInk))
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 92)
        .background(Color(hex: theme.lightPaper), in: RoundedRectangle(cornerRadius: 12))
        .overlay { PaperGrain(ink: Color(hex: theme.lightInk), strength: 0.8).clipShape(RoundedRectangle(cornerRadius: 12)) }
    }

    @ViewBuilder private var beans: some View {
        if large {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 8) {
                ForEach(0..<place.requiredPunches, id: \.self, content: slot)
            }
        } else {
            // A short card's beans sit close together; a long one's share the width.
            let short = place.requiredPunches <= 6
            HStack(spacing: short ? 12 : 0) {
                ForEach(0..<place.requiredPunches, id: \.self) { slot($0).frame(maxWidth: short ? 26 : .infinity) }
            }
            .frame(height: 26)
        }
    }

    private func slot(_ index: Int) -> some View {
        BeanSlot(index: index, state: state(index), bean: Color(hex: theme.lightPaper).mix(with: .black, by: 0.42))
    }

    private func state(_ index: Int) -> BeanSlot.State {
        if index == place.requiredPunches - 1 { return full ? .rewardReady : .reward }
        return index < stamps ? .stamped : .empty
    }

    private var progress: some View {
        let layout = large
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(status)
                .foregroundStyle(full ? Self.readyInk : Self.ink)
                // Wraps rather than cutting off a long reward or larger text.
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !full {
                Text("\(stamps) of \(place.requiredPunches)")
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(stamps)))
                    .animation(.snappy, value: stamps)
                    .fixedSize()
            }
        }
        .font(.system(.subheadline, design: .rounded).weight(.heavy))
    }

    private var status: String {
        let reward = place.rewardDescription
        let isFree = reward.asFreeReward != reward
        // The stamp beside it already says "FREE", and a short line keeps every card the same height.
        if full { return isFree ? "Your \(reward.lowercasedFirst) is ready" : "Your reward is ready" }
        return "\(place.requiredPunches - stamps) more to \(isFree ? "a free \(reward.lowercasedFirst)" : reward)"
    }
}

/// The top of the card: cream, a quiet grain and a soft highlight along the upper edge.
private struct CardFace: View {
    let cornerRadius: CGFloat
    /// Under a night light: still cream, a little darker.
    let dimmed: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        shape.fill(Color(hex: dimmed ? 0xF1E6D0 : 0xFFF8EA))
            .overlay { PaperGrain(ink: PaperCard.ink, strength: 0.9).clipShape(shape) }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .top, endPoint: .center), lineWidth: 1
                )
            }
            .accessibilityHidden(true)
    }
}

/// The card's cut edge, with its layers showing, and the soft shadow it casts. It goes behind the card and outside
/// the zoom transition's source, which trims everything beyond the card's own outline.
private struct CardThickness: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.background {
            let dimmed = colorScheme == .dark
            let shape = RoundedRectangle(cornerRadius: PaperCard.cornerRadius)
            let layer = Color(hex: dimmed ? 0xCDBB9B : 0xE6D5B3)
            ZStack {
                shape.fill(Color(hex: dimmed ? 0xA8977B : 0xD3BD93)).offset(y: 5)
                    .shadow(color: .black.opacity(dimmed ? 0.4 : 0.11), radius: 5, y: 4)
                    .shadow(color: .black.opacity(dimmed ? 0.3 : 0.10), radius: 14, y: 10)
                shape.fill(layer).offset(y: 3.5)
                shape.fill(Color(hex: dimmed ? 0xF1E6D0 : 0xFFF8EA)).offset(y: 2.5)
                shape.fill(layer).offset(y: 1.2)
            }
            .accessibilityHidden(true)
        }
    }
}

extension View {
    func cardThickness() -> some View { modifier(CardThickness()) }
}

/// One spot on the card: a bean stamped a little crooked, a shallow dent waiting for one, or the free drink.
private struct BeanSlot: View {
    enum State { case stamped, empty, reward, rewardReady }

    let index: Int
    let state: State
    let bean: Color

    var body: some View {
        ZStack {
            switch state {
            case .stamped:
                CoffeeBean().fill(bean)
                    .overlay {
                        CoffeeBeanCrease().stroke(Color(hex: 0xFFF8EA), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    }
                    // No two stamps land quite the same: each has its own angle and amount of ink.
                    .rotationEffect(.degrees(Double((index * 37) % 50) - 25))
                    .offset(y: CGFloat((index * 5) % 3) - 1)
                    .opacity(1 - Double((index * 3) % 4) * 0.04)
            case .empty:
                Circle()
                    .fill(Color(hex: 0xF7EDD9).shadow(.inner(color: Color(hex: 0x5A3C1E).opacity(0.22), radius: 1.5, y: 1.5)))
                    .overlay { Circle().strokeBorder(Color(hex: 0xD3C0A0), lineWidth: 1.2) }
            case .reward, .rewardReady:
                let ready = state == .rewardReady
                Circle().fill(ready ? Color.reward : .clear)
                    .overlay { Circle().strokeBorder(Color.reward, lineWidth: 1.5) }
                    .overlay {
                        Image(systemName: "cup.and.saucer.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(ready ? Color.onReward : Color.reward)
                    }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 26, maxHeight: 26)
        .accessibilityHidden(true)
    }
}

/// The rubber stamp on a full card.
private struct ReadyStamp: View {
    var body: some View {
        VStack(spacing: 0) {
            Text("FREE").font(.system(size: 19, weight: .black, design: .rounded)).tracking(1)
            Text("READY").font(.system(size: 11, weight: .black, design: .rounded)).tracking(0.8)
        }
        .foregroundStyle(Color(hex: 0x0B6A61))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(hex: 0x0B6A61), lineWidth: 2.5) }
        .rotationEffect(.degrees(-9))
        .accessibilityHidden(true)
    }
}
