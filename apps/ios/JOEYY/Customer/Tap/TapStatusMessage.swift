import SwiftUI

struct TapStatusMessage: View {
    let message: String
    let identifier: String
    @Environment(\.appAccent) private var accent

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "info")
                .font(.subheadline.weight(.black))
                .foregroundStyle(accent.onSolidColor)
                .frame(width: 28, height: 28)
                .background(accent.solidColor, in: Circle())
                .accessibilityHidden(true)
            Text(message)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .chunkySurface(fill: accent.surfaceColor)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}
