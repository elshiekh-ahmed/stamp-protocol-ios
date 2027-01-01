import SwiftUI

/// The first screen: what JOEYY is in one line, a full stamp card, and which side you want.
struct SetupView: View {
    let onCustomer: () -> Void
    let onBusiness: () -> Void
    var onClose: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize

    private static let page = Color(hex: 0x5B230A)

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack {
                        Text("JOEYY")
                            .font(.system(.title3, design: .rounded).weight(.black))
                            .accessibilityLabel("Joeyy")
                        Spacer()
                        if let onClose {
                            Button("Close", action: onClose)
                                .font(.system(.body, design: .rounded).weight(.heavy))
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityIdentifier("setup.close")
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Fill your card.\nGet a reward.")
                            .font(.system(.largeTitle, design: .rounded).weight(.black))
                            .tracking(-0.5)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("setup.heading")
                        Text("Scan your phone at the counter to collect stamps.")
                            .font(.system(.body, design: .rounded).weight(.semibold))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    // With the largest text, the buttons need the room more than the picture does.
                    if !typeSize.isAccessibilitySize {
                        WelcomeStamps()
                            .frame(maxWidth: 330)
                            .frame(maxWidth: .infinity)
                    }
                    Spacer(minLength: 0)
                    VStack(spacing: 6) {
                        Button("Start collecting", action: onCustomer)
                            .buttonStyle(WelcomeButton())
                            .accessibilityIdentifier("setup.customer")
                        Button(action: onBusiness) {
                            Text("I run a business")
                                .font(.system(.body, design: .rounded).weight(.heavy))
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("setup.business")
                    }
                }
                .padding(24)
                .frame(maxWidth: 560, minHeight: geometry.size.height)
                .frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(.white)
        .tint(.white)
        .background { Self.page.overlay { PaperGrain() }.ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
        .interactiveDismissDisabled(onClose == nil)
    }
}

/// Eight punches from different kinds of business, then the reward.
private struct WelcomeStamps: View {
    private let colors: [UInt32] = [0xFF8A4C, 0x8CCBF7, 0xFF9FB0, 0x9CD69A, 0xBDA2F7, 0xFF8A4C, 0xDDB094, 0x8CCBF7]
    private let shapes: [PunchShape] = [.bean, .book, .flower, .leaf, .scissors, .star, .bread, .paw]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: 3), spacing: 18) {
            ForEach(0..<9, id: \.self) { index in
                Group {
                    if index < 8 {
                        StampedPunch(shape: shapes[index], color: Color(hex: colors[index]), crease: Color(hex: 0x5B230A))
                            .rotationEffect(shapes[index].tilt(index))
                    } else {
                        Circle().fill(StampSpot.free).overlay {
                            Image(systemName: "gift.fill")
                                .font(.system(size: 36, weight: .bold))
                                .foregroundStyle(Color(hex: 0x0B3F39))
                        }
                    }
                }
                .aspectRatio(1, contentMode: .fit)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct WelcomeButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Chunky.radius)
        configuration.label
            .font(.system(.headline, design: .rounded).weight(.black))
            .multilineTextAlignment(.center)
            .foregroundStyle(PaperCard.ink)
            .padding(18)
            .frame(maxWidth: .infinity)
            .background(Color(hex: 0xFF8A4C), in: shape)
            .offset(y: configuration.isPressed ? 5 : 0)
            .background(Color(hex: 0xA9481A), in: shape.offset(y: 5))
            .padding(.bottom, 5)
            .animation(Chunky.press, value: configuration.isPressed)
    }
}
