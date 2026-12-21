import SwiftUI

/// The app's biggest moment (game-feel: the rarest event gets the biggest show): a full-screen teal "unlocked!" with
/// a bouncing, wiggling gift, waves of confetti and the biggest vibration, before the ticket appears. With Reduce
/// Motion the gift and confetti stay still; the vibration still plays.
struct RewardCelebration: View {
    let reward: String
    let place: String
    let onContinue: () -> Void
    @Environment(HapticsService.self) private var haptics: HapticsService?
    @Environment(\.reduceCardMotion) private var reduceMotion
    @State private var bursts = 0
    @State private var landed = 0
    @State private var shown = false

    var body: some View {
        ZStack {
            Color.reward.ignoresSafeArea()
            // Soft rings behind the gift.
            ForEach(0..<3, id: \.self) { ring in
                Circle()
                    .stroke(Color.onReward.opacity(0.12), lineWidth: 26)
                    .frame(width: 210 + CGFloat(ring) * 110, height: 210 + CGFloat(ring) * 110)
                    .scaleEffect(shown || reduceMotion ? 1 : 0.6)
                    .opacity(shown || reduceMotion ? 1 : 0)
                    .animation(.spring(response: 0.6, dampingFraction: 0.7).delay(0.1 * Double(ring)), value: shown)
            }
            .offset(y: -110)

            VStack(spacing: 28) {
                Spacer()
                gift
                VStack(spacing: 12) {
                    Text("Free \(reward.lowercased()) unlocked!")
                        .font(.system(size: 36, weight: .black, design: .rounded))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("celebration.title")
                    Text("\(place) · Show your ticket at the counter.")
                        .font(.system(.body, design: .rounded).weight(.semibold))
                        .multilineTextAlignment(.center)
                        .opacity(0.9)
                }
                .foregroundStyle(Color.onReward)
                .fixedSize(horizontal: false, vertical: true)
                .offset(y: shown || reduceMotion ? 0 : 30)
                .opacity(shown || reduceMotion ? 1 : 0)
                .animation(.spring(response: 0.5, dampingFraction: 0.75).delay(0.35), value: shown)
                Spacer()
                Button("Show my ticket", action: onContinue)
                    .buttonStyle(CelebrationButton())
                    .accessibilityIdentifier("celebration.continue")
            }
            .padding(24)
            .frame(maxWidth: 560)

            if !reduceMotion {
                ConfettiBurst(trigger: bursts, colors: [.white, .yellow, .orange, .pink, Color.rewardSurface])
                    .offset(y: -140)
                    .allowsHitTesting(false)
            }
        }
        .task {
            shown = true
            try? await Task.sleep(for: .seconds(0.25))
            landed += 1
            haptics?.fire(.rewardClaimed)
            guard !reduceMotion else { return }
            for _ in 0..<3 {
                bursts += 1
                try? await Task.sleep(for: .seconds(0.55))
            }
        }
    }

    private var gift: some View {
        Image(systemName: "gift.fill")
            .font(.system(size: 92, weight: .black))
            .foregroundStyle(Color.reward)
            .frame(width: 180, height: 180)
            .background(Color.onReward, in: Circle())
            .background(Color.black.opacity(0.15), in: Circle().offset(y: 8))
            .keyframeAnimator(initialValue: GiftPose(), trigger: landed) { gift, pose in
                gift
                    .scaleEffect(reduceMotion ? 1 : pose.scale)
                    .rotationEffect(.degrees(reduceMotion ? 0 : pose.wiggle))
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    MoveKeyframe(0.2)
                    SpringKeyframe(1.25, duration: 0.25, spring: .snappy)
                    SpringKeyframe(0.92, duration: 0.15)
                    SpringKeyframe(1.0, duration: 0.4, spring: .bouncy(extraBounce: 0.2))
                }
                KeyframeTrack(\.wiggle) {
                    MoveKeyframe(0)
                    LinearKeyframe(0, duration: 0.3)
                    LinearKeyframe(-12, duration: 0.08)
                    LinearKeyframe(10, duration: 0.1)
                    LinearKeyframe(-7, duration: 0.1)
                    LinearKeyframe(4, duration: 0.1)
                    SpringKeyframe(0, duration: 0.3)
                }
            }
            .accessibilityHidden(true)
    }

    private struct GiftPose {
        var scale: CGFloat = 1
        var wiggle: Double = 0
    }

    /// A big white chunky button with teal text, pressing down onto a darker lip.
    private struct CelebrationButton: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            let pressed = configuration.isPressed
            configuration.label
                .font(.system(.title3, design: .rounded).weight(.black))
                .foregroundStyle(Color.reward)
                .frame(maxWidth: .infinity, minHeight: 30)
                .padding(.vertical, 16)
                .background(Color.onReward, in: .rect(cornerRadius: Chunky.radius))
                .offset(y: pressed ? Chunky.lip : 0)
                .background(Color.black.opacity(0.2), in: .rect(cornerRadius: Chunky.radius))
                .padding(.bottom, Chunky.lip)
                .animation(Chunky.press, value: pressed)
                .sensoryFeedback(.impact(flexibility: .soft), trigger: pressed) { _, now in now && Haptic.on }
        }
    }
}

#Preview {
    RewardCelebration(reward: "Espresso", place: "Monorail Espresso") {}
}
