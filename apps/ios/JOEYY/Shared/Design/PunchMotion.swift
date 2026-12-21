import SwiftUI

// The hole-punch moment (DESIGN.md: "Big moments get a show"). PunchCard plays these when a stamp lands:
// the punch swoops down and slams, the card dips under it, the hole pops open, paper bits fly out with a ring,
// and the phone thunks. A full card then jumps and bursts into confetti. With Reduce Motion none of this plays.

enum PunchTiming {
    /// Seconds from the stamp arriving to the punch hitting the card. Everything else lines up on this.
    static let impact: TimeInterval = 0.22
}

/// Where the punch tool is during the slam.
struct PunchToolPose {
    var y: CGFloat = -95
    var rotation: Double = -30
    var squash: CGFloat = 1
    var opacity: Double = 0

    @KeyframesBuilder<PunchToolPose>
    static var keyframes: some Keyframes<PunchToolPose> {
        KeyframeTrack(\.y) {
            MoveKeyframe(-95)
            LinearKeyframe(-95, duration: 0.06)
            LinearKeyframe(-24, duration: PunchTiming.impact - 0.06, timingCurve: .easeIn)
            LinearKeyframe(-24, duration: 0.1)
            SpringKeyframe(-110, duration: 0.3, spring: .smooth)
        }
        KeyframeTrack(\.rotation) {
            MoveKeyframe(-30)
            LinearKeyframe(-30, duration: 0.06)
            LinearKeyframe(-6, duration: PunchTiming.impact - 0.06, timingCurve: .easeIn)
            LinearKeyframe(-6, duration: 0.1)
            LinearKeyframe(-22, duration: 0.3, timingCurve: .easeOut)
        }
        KeyframeTrack(\.squash) {
            MoveKeyframe(1)
            LinearKeyframe(1, duration: PunchTiming.impact)
            LinearKeyframe(0.72, duration: 0.04)
            SpringKeyframe(1, duration: 0.22, spring: .bouncy)
        }
        KeyframeTrack(\.opacity) {
            MoveKeyframe(1)
            LinearKeyframe(1, duration: 0.42)
            LinearKeyframe(0, duration: 0.12)
        }
    }
}

/// How the card reacts to the punch: a quick dip, squash and tilt, then a bouncy recovery.
struct CardHit {
    var squash: CGFloat = 1
    var stretch: CGFloat = 1
    var tilt: Double = 0
    var dip: CGFloat = 0

    @KeyframesBuilder<CardHit>
    static var keyframes: some Keyframes<CardHit> {
        KeyframeTrack(\.squash) {
            MoveKeyframe(1)
            LinearKeyframe(1, duration: PunchTiming.impact)
            LinearKeyframe(0.965, duration: 0.05)
            SpringKeyframe(1, duration: 0.45, spring: .bouncy(extraBounce: 0.15))
        }
        KeyframeTrack(\.stretch) {
            MoveKeyframe(1)
            LinearKeyframe(1, duration: PunchTiming.impact)
            LinearKeyframe(1.015, duration: 0.05)
            SpringKeyframe(1, duration: 0.45, spring: .bouncy(extraBounce: 0.15))
        }
        KeyframeTrack(\.tilt) {
            MoveKeyframe(0)
            LinearKeyframe(0, duration: PunchTiming.impact)
            LinearKeyframe(-4, duration: 0.05)
            SpringKeyframe(0, duration: 0.5, spring: .bouncy(extraBounce: 0.2))
        }
        KeyframeTrack(\.dip) {
            MoveKeyframe(0)
            LinearKeyframe(0, duration: PunchTiming.impact)
            LinearKeyframe(5, duration: 0.05)
            SpringKeyframe(0, duration: 0.45, spring: .bouncy(extraBounce: 0.2))
        }
    }
}

/// A cheap, repeatable "random" number in 0..<1, so the same piece always flies the same way.
private func scatter(_ index: Int, _ salt: Double) -> Double {
    let value = sin(Double(index) * 12.9898 + salt * 78.233) * 43_758.5453
    return value - value.rounded(.down)
}

/// Bits flying off the new stamp (ink drops when `paper` is the ink colour), and a ring that ripples out from it.
struct PunchBurst: View {
    let trigger: Int
    let paper: Color
    let ink: Color

    var body: some View {
        KeyframeAnimator(initialValue: 0.0, trigger: trigger) { t in
            let live = t > 0 && t < 1
            ZStack {
                Circle()
                    .stroke(ink.opacity(0.55 * (1 - t)), lineWidth: 3)
                    .scaleEffect(1 + 1.3 * t)
                ForEach(0..<10, id: \.self) { index in
                    // Fanned upward, then gravity pulls them down past the hole.
                    let angle = -Double.pi / 2 + (Double(index) - 4.5) * 0.36 + (scatter(index, 1) - 0.5) * 0.3
                    let distance = 60 + scatter(index, 2) * 45
                    let size = 9 + scatter(index, 3) * 6
                    Circle()
                        .fill(paper)
                        .overlay { Circle().strokeBorder(ink, lineWidth: 1.5) }
                        .frame(width: size, height: size)
                        .scaleEffect(y: 0.55 + 0.45 * abs(cos(t * 9 + Double(index))))
                        .rotationEffect(.degrees(t * 420 * (index.isMultiple(of: 2) ? 1 : -1)))
                        .offset(x: cos(angle) * distance * t, y: sin(angle) * distance * t + 110 * t * t)
                        .opacity(t < 0.7 ? 1 : (1 - t) / 0.3)
                }
            }
            .opacity(live ? 1 : 0)
        } keyframes: { _ in
            MoveKeyframe(0.0)
            LinearKeyframe(0.0, duration: PunchTiming.impact)
            LinearKeyframe(1.0, duration: 0.8, timingCurve: .easeOut)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A cartoon hole punch in the cafe's ink colour: a chunky handle on a rounded head.
struct PunchTool: View {
    let ink: Color

    var body: some View {
        ZStack(alignment: .bottom) {
            Capsule()
                .fill(ink)
                .overlay(alignment: .top) {
                    Capsule().fill(.white.opacity(0.35)).frame(width: 5, height: 34).padding(.top, 8)
                }
                .frame(width: 20, height: 74)
                .offset(y: -22)
            RoundedRectangle(cornerRadius: 10)
                .fill(.white)
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(ink, lineWidth: 3) }
                .frame(width: 34, height: 30)
            Circle()
                .fill(ink)
                .frame(width: 10, height: 10)
                .offset(y: -11)
        }
        .shadow(color: .black.opacity(0.25), radius: 0, x: 0, y: 3)
        .accessibilityHidden(true)
    }
}

/// A burst of confetti from the middle of a full card.
struct ConfettiBurst: View {
    let trigger: Int
    let colors: [Color]

    var body: some View {
        KeyframeAnimator(initialValue: 0.0, trigger: trigger) { t in
            ZStack {
                ForEach(0..<56, id: \.self) { index in
                    let angle = -Double.pi / 2 + (scatter(index, 4) - 0.5) * 2.6
                    let speed = 230 + scatter(index, 5) * 220
                    let spin = (scatter(index, 6) - 0.5) * 900
                    Group {
                        if index.isMultiple(of: 3) {
                            Circle().frame(width: 11, height: 11)
                        } else {
                            RoundedRectangle(cornerRadius: 3).frame(width: 9, height: 16)
                        }
                    }
                    .foregroundStyle(colors[index % colors.count])
                    .rotation3DEffect(.degrees(t * spin), axis: (x: 1, y: scatter(index, 7), z: 0.3))
                    .offset(x: cos(angle) * speed * t, y: sin(angle) * speed * t + 420 * t * t)
                    .opacity(t < 0.7 ? 1 : (1 - t) / 0.3)
                }
            }
            .opacity(t > 0 && t < 1 ? 1 : 0)
        } keyframes: { _ in
            MoveKeyframe(0.0)
            LinearKeyframe(1.0, duration: 1.6, timingCurve: .easeOut)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
