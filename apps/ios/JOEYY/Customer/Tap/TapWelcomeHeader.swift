import SwiftUI

struct TapWelcomeHeader: View {
    let signedIn: Bool
    var prototype = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.appAccent) private var accent

    var body: some View {
        VStack(spacing: 18) {
            #if JOEYY_DEV
            // Side by side, or stacked when large text can't fit both on one line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { context; if prototype { testMode } }
                VStack(spacing: 8) { context; if prototype { testMode } }
            }
            #else
            context
            #endif
            // Before you start, the illustration explains the tap; once you're collecting, the scan button is the hero.
            if !signedIn && !typeSize.isAccessibilitySize {
                TapIllustration()
                    .padding(.vertical, 4)
            }
            PageTitle(text: signedIn && !prototype ? "Your visits" : "Every visit\nadds up!", size: 40)
                .multilineTextAlignment(.center)
                .accessibilityLabel(signedIn && !prototype ? "Your visits" : "Every visit adds up!")
                .accessibilityIdentifier("tap.heading")

            Text(prototype ? "Tap your phone on the JOEYY stand at the counter. No sign-up needed." : signedIn
                 ? "Your cards, one visit at a time."
                 : "Tap your phone at the counter and watch your stamps stack up.")
                .font(.system(.body, design: .rounded).weight(.semibold))
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var context: some View {
        Eyebrow(text: "At the counter")
            .foregroundStyle(accent.color)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(accent.surfaceColor, in: Capsule())
    }

    #if JOEYY_DEV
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
    #endif
}

#Preview {
    TapWelcomeHeader(signedIn: false)
        .padding(24)
        .background { AppBackground() }
}
