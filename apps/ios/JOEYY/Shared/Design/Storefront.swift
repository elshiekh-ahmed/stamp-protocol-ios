import SwiftUI

/// A little illustrated cafe front, drawn in the cafe's colours, for when a cafe has no photo: a sky in a light tint
/// of its colour, a cream shopfront with a dark sign, an awning in its colour (striped, scalloped or flat, by its
/// card style), warm windows, a door, a street lamp and the pavement. It scales from a small icon to a full band.
struct Storefront: View {
    let theme: MerchantTheme
    /// The word on the sign.
    var sign = "COFFEE"
    /// Off when the shop is printed onto a card that already has the cafe's colour.
    var showsSky = true

    private let cream = Color(hex: 0xFAF2E2)
    private let glow = Color(hex: 0xFFD98A)
    /// The dark parts of the drawing stay dark in dark mode; the theme's text colour would turn them pale.
    private var ink: Color { Color(hex: theme.lightInk) }

    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            let left = w * 0.16, right = w * 0.84, width = right - left
            let top = h * 0.26, ground = h * 0.88
            ZStack(alignment: .topLeading) {
                // Sky, with a soft sun and a couple of clouds.
                if showsSky {
                    theme.paper.mix(with: .white, by: 0.38)
                    Circle().fill(.white.opacity(0.35)).frame(width: h * 0.34).position(x: w * 0.86, y: h * 0.16)
                    cloud.frame(width: w * 0.2, height: h * 0.11).position(x: w * 0.2, y: h * 0.14)
                    cloud.frame(width: w * 0.14, height: h * 0.08).position(x: w * 0.55, y: h * 0.09)
                }

                // The building and its roof line.
                Rectangle().fill(cream)
                    .frame(width: width, height: ground - top).offset(x: left, y: top)
                Rectangle().fill(ink)
                    .frame(width: width + w * 0.03, height: h * 0.045).offset(x: left - w * 0.015, y: top)

                // Upper windows.
                ForEach(0..<2, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2).fill(glow.opacity(0.85))
                        .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(ink.opacity(0.8), lineWidth: max(1, h * 0.012)) }
                        .frame(width: width * 0.16, height: h * 0.09)
                        .offset(x: left + width * (index == 0 ? 0.2 : 0.64), y: top + h * 0.075)
                }

                // The sign.
                Rectangle().fill(ink)
                    .frame(width: width * 0.78, height: h * 0.085)
                    .overlay {
                        Text(sign)
                            .font(.system(size: max(6, h * 0.05), weight: .black, design: .rounded))
                            .tracking(max(1, h * 0.012))
                            .foregroundStyle(cream)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                    .offset(x: left + width * 0.11, y: top + h * 0.2)

                // Awning.
                awning(width: width + w * 0.04, height: h * 0.11)
                    .offset(x: left - w * 0.02, y: top + h * 0.31)

                // Shop windows and the door.
                RoundedRectangle(cornerRadius: 2).fill(glow.opacity(0.7))
                    .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(ink.opacity(0.8), lineWidth: max(1, h * 0.012)) }
                    .frame(width: width * 0.3, height: ground - top - h * 0.47)
                    .offset(x: left + width * 0.07, y: top + h * 0.45)
                RoundedRectangle(cornerRadius: 2).fill(glow.opacity(0.7))
                    .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(ink.opacity(0.8), lineWidth: max(1, h * 0.012)) }
                    .frame(width: width * 0.3, height: ground - top - h * 0.47)
                    .offset(x: left + width * 0.63, y: top + h * 0.45)
                Rectangle().fill(ink.opacity(0.9))
                    .frame(width: width * 0.16, height: ground - top - h * 0.45)
                    .offset(x: left + width * 0.42, y: top + h * 0.45)

                // Street lamp.
                Rectangle().fill(ink).frame(width: max(1.5, w * 0.008), height: h * 0.42)
                    .offset(x: w * 0.07, y: ground - h * 0.42)
                Circle().fill(glow).frame(width: h * 0.07)
                    .overlay { Circle().strokeBorder(ink, lineWidth: max(1, h * 0.01)) }
                    .offset(x: w * 0.07 - h * 0.031, y: ground - h * 0.46)

                // Pavement.
                Rectangle().fill(ink.opacity(0.85))
                    .frame(width: w, height: h - ground).offset(y: ground)
            }
            .frame(width: w, height: h, alignment: .topLeading)
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private var cloud: some View {
        HStack(spacing: -6) {
            Circle()
            Circle().scaleEffect(1.35)
            Circle()
        }
        .foregroundStyle(.white.opacity(0.8))
    }

    @ViewBuilder
    private func awning(width: CGFloat, height: CGFloat) -> some View {
        let stripes = 8
        switch theme.artwork {
        case .rail:
            // Bold stripes in the cafe's colour and cream.
            HStack(spacing: 0) {
                ForEach(0..<stripes, id: \.self) { index in
                    Rectangle().fill(index.isMultiple(of: 2) ? theme.paper.mix(with: .black, by: 0.12) : cream)
                }
            }
            .frame(width: width, height: height)
            .overlay(alignment: .bottom) { Rectangle().fill(ink.opacity(0.25)).frame(height: max(1, height * 0.12)) }
        case .cloud:
            // A solid awning with a scalloped edge.
            VStack(spacing: 0) {
                Rectangle().fill(theme.paper.mix(with: .black, by: 0.15)).frame(height: height * 0.65)
                HStack(spacing: 0) {
                    ForEach(0..<stripes, id: \.self) { _ in
                        Circle().fill(theme.paper.mix(with: .black, by: 0.15))
                            .frame(width: width / CGFloat(stripes), height: width / CGFloat(stripes))
                            .frame(height: height * 0.35, alignment: .top)
                            .clipped()
                    }
                }
            }
            .frame(width: width, height: height)
        case .stone:
            // A flat awning with a darker trim.
            Rectangle().fill(theme.paper.mix(with: .black, by: 0.2))
                .overlay(alignment: .bottom) { Rectangle().fill(ink.opacity(0.7)).frame(height: max(1.5, height * 0.18)) }
                .frame(width: width, height: height * 0.8)
        }
    }
}

#Preview {
    VStack {
        Storefront(theme: .sample(for: .rail)).frame(height: 150)
        Storefront(theme: .sample(for: .cloud)).frame(height: 150)
        Storefront(theme: .sample(for: .stone)).frame(width: 60, height: 60)
    }
    .padding()
}
