import SwiftUI

/// The Tap tab's hero, telling the whole story on a loop: a phone swoops down and taps the card's badge, a ripple
/// goes out, and the next stamp pops in with a tick, until the card is full and it starts again. With Reduce
/// Motion it's a still picture.
struct TapIllustration: View {
    @Environment(\.appAccent) private var accent
    @Environment(\.reduceCardMotion) private var reduceMotion
    @State private var filled = 3
    @State private var taps = 0

    private let slots = 5

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            // The card behind, peeking out.
            RoundedRectangle(cornerRadius: 22)
                .fill(Color.reward)
                .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(Color.rewardLip, lineWidth: 2) }
                .frame(width: 210, height: 134)
                .rotationEffect(.degrees(8))
                .offset(x: 10, y: -16)

            card
                .rotationEffect(.degrees(-6))
                // The card gives a little under each tap.
                .keyframeAnimator(initialValue: 0.0, trigger: taps) { card, dip in
                    card.offset(y: dip)
                } keyframes: { _ in
                    MoveKeyframe(0.0)
                    LinearKeyframe(0.0, duration: Self.contact)
                    LinearKeyframe(4.0, duration: 0.06)
                    SpringKeyframe(0.0, duration: 0.4, spring: .bouncy)
                }

            badge
                .offset(x: 18, y: 22)

            phone
                .offset(x: 18, y: 22)
        }
        .frame(width: 250, height: 190)
        // A soft teal spot behind it all, the reward colour. A background, so it never changes the layout.
        .background {
            Circle()
                .fill(Color.rewardSurface)
                .frame(width: 230, height: 230)
                .offset(x: -6, y: 4)
        }
        .accessibilityHidden(true)
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            try? await Task.sleep(for: .seconds(0.8))
            while !Task.isCancelled {
                taps += 1
                try? await Task.sleep(for: .seconds(Self.contact))
                withAnimation(.spring(response: 0.35, dampingFraction: 0.5)) {
                    filled = filled >= slots ? 1 : filled + 1
                }
                try? await Task.sleep(for: .seconds(filled == slots ? 2.2 : 1.5))
            }
        }
    }

    /// Seconds from the phone setting off to it touching the badge.
    private static let contact: TimeInterval = 0.45

    private var card: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("JOEYY").font(.system(.headline, design: .rounded).weight(.black)).tracking(0.5)
                Spacer()
                Image(systemName: "cup.and.heat.waves.fill").font(.title3)
            }
            HStack(spacing: 10) {
                ForEach(0..<slots, id: \.self) { index in
                    ZStack {
                        Circle().fill(Color.paper)
                        Circle().strokeBorder(Color.rule, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                        if index == slots - 1 && index >= filled {
                            // The last slot is the reward.
                            Circle().fill(Color.reward)
                                .overlay {
                                    Image(systemName: "gift.fill").font(.caption.weight(.black))
                                        .foregroundStyle(Color.onReward)
                                }
                        }
                        if index < filled {
                            Circle().fill(accent.solidColor)
                                .overlay {
                                    Image(systemName: "checkmark").font(.caption.weight(.black))
                                        .foregroundStyle(accent.onSolidColor)
                                }
                                .transition(.scale(scale: 0.1).combined(with: .opacity))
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
            // A ripple each time the phone touches the badge.
            Circle()
                .stroke(accent.solidColor, lineWidth: 3)
                .frame(width: 64, height: 64)
                .keyframeAnimator(initialValue: 0.0, trigger: taps) { ring, t in
                    ring.scaleEffect(1 + 0.9 * t).opacity(t > 0 && t < 1 ? 0.7 * (1 - t) : 0)
                } keyframes: { _ in
                    MoveKeyframe(0.0)
                    LinearKeyframe(0.0, duration: Self.contact)
                    LinearKeyframe(1.0, duration: 0.7, timingCurve: .easeOut)
                }
            Image(systemName: "wave.3.right")
                .font(.title2.weight(.heavy))
                .foregroundStyle(accent.onSolidColor)
                .symbolEffect(.bounce, value: taps)
                .frame(width: 64, height: 64)
                .background(accent.solidColor, in: Circle())
                .background(accent.lipColor, in: Circle().offset(y: 4))
                .overlay { Circle().strokeBorder(Color.paper, lineWidth: 4) }
        }
    }

    /// A chunky cartoon phone that swoops down onto the badge and back up.
    private var phone: some View {
        RoundedRectangle(cornerRadius: 11)
            .fill(Color.adaptive(light: 0x2A2F33, dark: 0xE9EEF0))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .fill(accent.surfaceColor)
                    .overlay {
                        Image(systemName: "cup.and.heat.waves.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(accent.color)
                    }
                    .padding(4)
            }
            .frame(width: 40, height: 70)
            .keyframeAnimator(initialValue: PhonePose(), trigger: taps) { phone, pose in
                phone
                    .rotationEffect(.degrees(pose.rotation))
                    .offset(x: pose.x, y: pose.y)
                    .opacity(reduceMotion ? 0 : pose.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.x) {
                    MoveKeyframe(30)
                    LinearKeyframe(4, duration: Self.contact, timingCurve: .easeIn)
                    LinearKeyframe(4, duration: 0.12)
                    SpringKeyframe(30, duration: 0.5, spring: .smooth)
                }
                KeyframeTrack(\.y) {
                    MoveKeyframe(-130)
                    LinearKeyframe(-42, duration: Self.contact, timingCurve: .easeIn)
                    LinearKeyframe(-42, duration: 0.12)
                    SpringKeyframe(-130, duration: 0.5, spring: .smooth)
                }
                KeyframeTrack(\.rotation) {
                    MoveKeyframe(16)
                    LinearKeyframe(6, duration: Self.contact, timingCurve: .easeIn)
                    LinearKeyframe(6, duration: 0.12)
                    SpringKeyframe(16, duration: 0.5, spring: .smooth)
                }
                KeyframeTrack(\.opacity) {
                    MoveKeyframe(0)
                    LinearKeyframe(1, duration: 0.12)
                    LinearKeyframe(1, duration: Self.contact + 0.1)
                    LinearKeyframe(0, duration: 0.35)
                }
            }
    }

    private struct PhonePose {
        var x: CGFloat = 30
        var y: CGFloat = -130
        var rotation: Double = 16
        var opacity: Double = 0
    }
}

#Preview {
    TapIllustration().padding(40).background { AppBackground() }
}
