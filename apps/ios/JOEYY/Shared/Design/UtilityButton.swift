import SwiftUI

struct UtilityButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .labelStyle(.iconOnly)
            .font(.body.weight(.heavy))
            .foregroundStyle(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.muted))
            .frame(width: 44, height: 44)
            .background(Color.surface.opacity(pressed ? 0.8 : 1), in: Circle())
            .overlay { Circle().strokeBorder(Color.rule, lineWidth: 2) }
            .offset(y: pressed ? 3 : 0)
            .background(Color.ruleLip, in: Circle().offset(y: 3))
            .animation(Chunky.press, value: pressed)
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: pressed) { _, now in now && Haptic.on }
    }
}
