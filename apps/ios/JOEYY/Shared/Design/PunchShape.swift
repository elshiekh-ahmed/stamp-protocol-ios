import SwiftUI

/// The shape a business punches into its card: a bean for a cafe, a book for a bookshop. Ready-made shapes rather than
/// uploads, so every card stays sharp, readable when small and in the same cut-paper style.
enum PunchShape: String, Codable, CaseIterable, Identifiable, Sendable {
    case bean, book, bread, cup, flower, paw, scissors, star, heart, leaf

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    /// A shape this version doesn't know yet shows as a bean, instead of making the whole card unreadable.
    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .bean
    }

    /// Whether the reward at the end of the card is a drink rather than a gift.
    var isDrink: Bool { self == .bean || self == .cup }

    /// The reward at the end of the card.
    var rewardSymbol: String {
        isDrink ? "cup.and.saucer.fill" : "gift.fill"
    }

    /// Hand-stamped, so never quite straight. Only a bean still looks right turned a long way.
    func tilt(_ index: Int) -> Angle {
        .degrees([24, -18, 14, -26, 20][index % 5] * (self == .bean ? 1 : 0.3))
    }

    /// The inked part of the shape.
    func body(in rect: CGRect) -> Path {
        if self == .bean { return CoffeeBean().path(in: rect) }
        return outline.applying(Self.fit(rect))
    }

    /// The lines left without ink: a bean's crease, a book's spine.
    func detail(in rect: CGRect) -> Path {
        if self == .bean {
            return CoffeeBeanCrease().path(in: rect).strokedPath(.init(lineWidth: rect.width * 0.07, lineCap: .round))
        }
        return creases.applying(Self.fit(rect))
    }

    /// The shapes are drawn on a 40 by 40 square.
    private static func fit(_ rect: CGRect) -> CGAffineTransform {
        let scale = min(rect.width, rect.height) / 40
        return CGAffineTransform(translationX: rect.midX - 20 * scale, y: rect.midY - 20 * scale).scaledBy(x: scale, y: scale)
    }

    private static func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    private static func circle(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> Path {
        Path(ellipseIn: CGRect(x: x - width, y: y - height, width: width * 2, height: height * 2))
    }

    private static func line(_ width: Double, _ points: [CGPoint]...) -> Path {
        Path { path in points.forEach { path.addLines($0) } }.strokedPath(.init(lineWidth: width, lineCap: .round))
    }

    private var outline: Path {
        let p = Self.point
        switch self {
        case .bean:
            return Path()
        case .book:
            return Path {
                $0.move(to: p(20, 11))
                $0.addCurve(to: p(3, 8.5), control1: p(15, 7), control2: p(8, 6.5))
                $0.addLine(to: p(3, 30.5))
                $0.addCurve(to: p(20, 33), control1: p(8, 28.5), control2: p(15, 29))
                $0.addCurve(to: p(37, 30.5), control1: p(25, 29), control2: p(32, 28.5))
                $0.addLine(to: p(37, 8.5))
                $0.addCurve(to: p(20, 11), control1: p(32, 6.5), control2: p(25, 7))
                $0.closeSubpath()
            }
        case .bread:
            return Path {
                $0.move(to: p(8, 20))
                $0.addCurve(to: p(12, 7), control1: p(1, 15), control2: p(5, 7))
                $0.addLine(to: p(28, 7))
                $0.addCurve(to: p(32, 20), control1: p(35, 7), control2: p(39, 15))
                $0.addLine(to: p(32, 31))
                $0.addQuadCurve(to: p(29, 34), control: p(32, 34))
                $0.addLine(to: p(11, 34))
                $0.addQuadCurve(to: p(8, 31), control: p(8, 34))
                $0.closeSubpath()
            }
        case .cup:
            var path = Path {
                $0.move(to: p(5, 9))
                $0.addLine(to: p(28, 9))
                $0.addLine(to: p(28, 19))
                $0.addCurve(to: p(16.5, 31), control1: p(28, 26), control2: p(23, 31))
                $0.addCurve(to: p(5, 19), control1: p(10, 31), control2: p(5, 26))
                $0.closeSubpath()
            }
            path.addPath(Path {
                $0.move(to: p(27, 12.5))
                $0.addCurve(to: p(26, 23.5), control1: p(38, 11), control2: p(37, 24))
            }.strokedPath(.init(lineWidth: 3.4, lineCap: .round)))
            path.addRoundedRect(in: CGRect(x: 5, y: 33, width: 23, height: 3.4), cornerSize: CGSize(width: 1.7, height: 1.7))
            return path
        case .flower:
            return Path { path in
                for petal in 0..<5 {
                    let angle = Double(petal) * 2 * .pi / 5
                    path.addPath(Self.circle(20 + 9.5 * sin(angle), 20 - 9.5 * cos(angle), 7.6, 7.6))
                }
                path.addPath(Self.circle(20, 20, 6, 6))
            }
        case .paw:
            return Path { path in
                path.addPath(Self.circle(20, 27, 10, 8.5))
                path.addPath(Self.circle(7, 18, 4, 5))
                path.addPath(Self.circle(15, 10, 4, 5.5))
                path.addPath(Self.circle(25, 10, 4, 5.5))
                path.addPath(Self.circle(33, 18, 4, 5))
            }
        case .scissors:
            var path = Self.line(4, [p(14, 26), p(27, 5)], [p(26, 26), p(13, 5)])
            path.addPath(Self.circle(11, 31, 5, 5).strokedPath(.init(lineWidth: 4)))
            path.addPath(Self.circle(29, 31, 5, 5).strokedPath(.init(lineWidth: 4)))
            return path
        case .star:
            let star = Path {
                $0.addLines((0..<10).map { corner in
                    let angle = Double(corner) * .pi / 5, radius = corner.isMultiple(of: 2) ? 16.0 : 7.6
                    return p(20 + radius * sin(angle), 21 - radius * cos(angle))
                })
                $0.closeSubpath()
            }
            return star.union(star.strokedPath(.init(lineWidth: 3, lineJoin: .round)))
        case .heart:
            return Path {
                $0.move(to: p(20, 35))
                $0.addCurve(to: p(4, 14), control1: p(6, 26), control2: p(3, 20))
                $0.addCurve(to: p(20, 12), control1: p(5, 4), control2: p(16, 3))
                $0.addCurve(to: p(36, 14), control1: p(24, 3), control2: p(35, 4))
                $0.addCurve(to: p(20, 35), control1: p(37, 20), control2: p(34, 26))
                $0.closeSubpath()
            }
        case .leaf:
            return Path {
                $0.move(to: p(34, 5))
                $0.addCurve(to: p(7, 32), control1: p(14, 5), control2: p(4, 14))
                $0.addCurve(to: p(34, 5), control1: p(25, 35), control2: p(35, 25))
                $0.closeSubpath()
            }
        }
    }

    private var creases: Path {
        let p = Self.point
        switch self {
        case .book: return Self.line(2.6, [p(20, 12), p(20, 31)])
        case .bread: return Self.line(2.8, [p(15, 14), p(13, 20)], [p(22, 14), p(20, 20)], [p(29, 14), p(27, 20)])
        case .flower: return Self.circle(20, 20, 4.6, 4.6)
        case .leaf: return Self.line(2.8, [p(7, 32), p(24, 16)])
        default: return Path()
        }
    }
}

/// One stamp printed by a rubber stamp: flat ink that thins a little in places.
struct StampedPunch: View {
    var shape = PunchShape.bean
    let color: Color
    let crease: Color

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(shape.body(in: rect), with: .color(color))
            context.fill(shape.detail(in: rect), with: .color(crease))
        }
        .mask { Image(uiImage: PaperTexture.ink).resizable(resizingMode: .tile) }
    }
}
