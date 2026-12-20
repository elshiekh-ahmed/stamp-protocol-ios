import SwiftUI

/// The Tap tab's hero: a chunky loyalty card with stamps filling in, and a pulsing tap badge. It floats gently;
/// with Reduce Motion it stands still.
struct TapIllustration: View {
    @Environment(\.appAccent) private var accent
    @Environment(\.reduceCardMotion) private var reduceMotion
    @State private var floating = false
    @State private var pulsing = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            // The card behind, peeking out.
            RoundedRectangle(cornerRadius: 22)
                .fill(accent.surfaceColor)
                .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(Color.rule, lineWidth: 2) }
                .frame(width: 210, height: 134)
                .rotationEffect(.degrees(8))
                .offset(x: 10, y: -16)

            card
                .rotationEffect(.degrees(-6))
                .offset(y: floating ? -6 : 0)

            badge
                .offset(x: 18, y: 22)
        }
        .frame(width: 250, height: 190)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { floating = true }
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulsing = true }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("JOEYY").font(.system(.headline, design: .rounded).weight(.black)).tracking(0.5)
                Spacer()
                Image(systemName: "cup.and.heat.waves.fill").font(.title3)
            }
            HStack(spacing: 10) {
                ForEach(0..<5) { index in
                    ZStack {
                        Circle().fill(index < 3 ? accent.solidColor : Color.paper)
                        if index < 3 {
                            Image(systemName: "checkmark").font(.caption.weight(.black)).foregroundStyle(accent.onSolidColor)
                        } else {
                            Circle().strokeBorder(Color.rule, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                        }
                    }
                    .frame(width: 28, height: 28)
                }
            }
        }
        .foregroundStyle(accent.color)
        .padding(20)
        .frame(width: 214, height: 138, alignment: .leading)
        .chunkySurface()
    }

    private var badge: some View {
        ZStack {
            Circle()
                .stroke(accent.solidColor.opacity(pulsing ? 0 : 0.5), lineWidth: 3)
                .frame(width: 64, height: 64)
                .scaleEffect(pulsing ? 1.7 : 1)
            Image(systemName: "wave.3.right")
                .font(.title2.weight(.heavy))
                .foregroundStyle(accent.onSolidColor)
                .frame(width: 64, height: 64)
                .background(accent.solidColor, in: Circle())
                .background(accent.lipColor, in: Circle().offset(y: 4))
                .overlay { Circle().strokeBorder(Color.paper, lineWidth: 4) }
        }
    }
}

#Preview {
    TapIllustration().padding(40).background { AppBackground() }
}
