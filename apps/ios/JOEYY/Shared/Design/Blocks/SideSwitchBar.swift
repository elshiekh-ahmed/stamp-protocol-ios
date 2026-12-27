import SwiftUI

/// A slim bar across the top of the app: a small badge, a choice between a few options, and room for one more control.
struct SideSwitchBar<Value: Hashable, Trailing: View>: View {
    let badge: String
    let title: String
    let options: [(value: Value, name: String)]
    @Binding var selection: Value
    @ViewBuilder let trailing: Trailing
    @Environment(\.appAccent) private var accent

    var body: some View {
        HStack(spacing: 12) {
            Text(badge)
                .font(.caption2.weight(.bold))
                .foregroundStyle(accent.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(accent.surfaceColor, in: RoundedRectangle(cornerRadius: 5))
                .fixedSize()
            Picker(title, selection: $selection) {
                ForEach(options, id: \.value) { Text($0.name).tag($0.value) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 210)
            .accessibilityIdentifier("side.switch")
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(Color.surface)
        .overlay(alignment: .bottom) { Color.rule.frame(height: 0.75) }
        // The bar stays slim at the largest text sizes, leaving room for the screen below it.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
