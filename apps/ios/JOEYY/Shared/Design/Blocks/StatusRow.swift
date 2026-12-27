import SwiftUI

/// One line about something in progress or something that went wrong, with an optional button.
struct StatusRow: View {
    let message: String
    var isLoading = false
    var symbol = "exclamationmark.circle"
    var actionTitle: String?
    var action: () -> Void = {}
    var identifier = ""

    var body: some View {
        HStack(spacing: 12) {
            if isLoading {
                ProgressView()
            } else {
                Image(systemName: symbol).foregroundStyle(.tint).accessibilityHidden(true)
            }
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(identifier)
            Spacer(minLength: 0)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(TextButton())
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("\(identifier).action")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SurfacePanel())
    }
}
