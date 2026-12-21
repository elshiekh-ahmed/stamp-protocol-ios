import SwiftUI

struct TapWelcomeHeader: View {
    let signedIn: Bool
    var prototype = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.appAccent) private var accent

    var body: some View {
        VStack(spacing: 18) {
            // Side by side, or stacked when large text can't fit both on one line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { context; testMode }
                VStack(spacing: 8) { context; testMode }
            }
            if !signedIn && !typeSize.isAccessibilitySize {
                TapIllustration()
                    .padding(.vertical, 4)
            }
            PageTitle(text: prototype ? "Read. Verify.\nStamp." : signedIn ? "Your visits" : "Every visit\nadds up!", size: 40)
                .multilineTextAlignment(.center)
                .accessibilityLabel(prototype ? "Read. Verify. Stamp." : signedIn ? "Your visits" : "Every visit adds up!")
                .accessibilityIdentifier("tap.heading")

            Text(prototype ? "Real chip verification on the backend. No customer account needed." : signedIn
                 ? "Your cafe cards, one visit at a time."
                 : "Tap your phone at the counter and watch your stamps stack up.")
                .font(.system(.body, design: .rounded).weight(.semibold))
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var context: some View {
        Eyebrow(text: prototype ? "NFC prototype" : "At the counter")
            .foregroundStyle(accent.color)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(accent.surfaceColor, in: Capsule())
    }

    private var testMode: some View {
        Label("Test mode", systemImage: "flask.fill")
            .font(.system(.caption, design: .rounded).weight(.heavy))
            .foregroundStyle(Color.muted)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.rule, in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("tap.testMode")
    }
}

#Preview {
    TapWelcomeHeader(signedIn: false)
        .padding(24)
        .background { AppBackground() }
}
