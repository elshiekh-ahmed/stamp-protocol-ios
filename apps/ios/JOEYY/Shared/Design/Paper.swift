import SwiftUI

/// Real card stock on top of a cafe's paper colour: tiny ink specks and light flecks, short fibres, and soft light
/// falling across from the top left. The same pattern every time (no randomness), drawn once per size.
struct PaperGrain: View {
    let ink: Color
    /// 1 is the everyday amount; more for big surfaces like the punch card.
    var strength: Double = 1
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // On dark paper, white flecks read as static, so they stay faint.
        let flecks = colorScheme == .dark ? 0.25 : 1.0
        Canvas { context, size in
            let area = size.width * size.height
            // Light across the sheet: a little brighter top left, a little shaded bottom right.
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: .white.opacity(0.20 * strength * (colorScheme == .dark ? 0.4 : 1)), location: 0),
                        .init(color: .clear, location: 0.45),
                        .init(color: .black.opacity(0.10 * strength), location: 1),
                    ]),
                    startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)
                )
            )
            // Specks: mostly faint ink, some light flecks.
            let specks = min(Int(area / 70), 3_000)
            for index in 0..<specks {
                let x = Self.unit(index, 1) * size.width
                let y = Self.unit(index, 2) * size.height
                let radius = 0.35 + Self.unit(index, 3) * 0.9
                let light = index.isMultiple(of: 3)
                context.fill(
                    Path(ellipseIn: CGRect(x: x, y: y, width: radius * 2, height: radius * 2)),
                    with: .color(light ? .white.opacity(0.35 * strength * flecks) : ink.opacity(0.11 * strength))
                )
            }
            // Fibres: short, slightly curved strands.
            let fibres = min(Int(area / 900), 400)
            for index in 0..<fibres {
                let start = CGPoint(x: Self.unit(index, 4) * size.width, y: Self.unit(index, 5) * size.height)
                let angle = Self.unit(index, 6) * .pi * 2
                let length = 4 + Self.unit(index, 7) * 9
                let end = CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
                let bend = CGPoint(x: (start.x + end.x) / 2 + sin(angle) * 2, y: (start.y + end.y) / 2 - cos(angle) * 2)
                var fibre = Path()
                fibre.move(to: start)
                fibre.addQuadCurve(to: end, control: bend)
                context.stroke(fibre, with: .color(index.isMultiple(of: 2)
                    ? .white.opacity(0.28 * strength * flecks) : ink.opacity(0.07 * strength)), lineWidth: 0.6)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A repeatable "random" number in 0..<1.
    private static func unit(_ index: Int, _ salt: Double) -> Double {
        let value = sin(Double(index) * 12.9898 + salt * 78.233) * 43_758.5453
        return value - value.rounded(.down)
    }
}

extension MerchantTheme {
    /// The cut edge of the card stock, a shade darker than its face, shown as the card's thickness.
    var paperEdge: Color { paper.mix(with: .black, by: 0.22) }
}
