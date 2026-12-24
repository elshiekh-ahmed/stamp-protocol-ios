import SwiftUI
import UIKit

/// Card stock on top of a cafe's paper colour. Real paper is felt more than seen, so this stays quiet:
/// - a fine grain (a tiled noise texture with a few faint fibres baked in) that only nudges the colour a little
///   lighter or darker, never changing its hue;
/// - soft, cloudy tone, like the uneven density of real card;
/// - a whisper of light across the sheet.
/// The textures are made once, from a fixed seed, so every card looks the same every time.
struct PaperGrain: View {
    /// Kept so call sites read naturally; the texture works on any colour.
    let ink: Color
    /// 1 is the everyday amount; a little more for big surfaces like the reward card.
    var strength: Double = 1
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            Image(uiImage: PaperTexture.mottle)
                .resizable(resizingMode: .tile)
                .blendMode(.softLight)
                .opacity((dark ? 0.4 : 0.7) * strength)
            Image(uiImage: PaperTexture.grain)
                .resizable(resizingMode: .tile)
                .blendMode(.overlay)
                .opacity((dark ? 0.55 : 0.9) * strength)
            LinearGradient(
                stops: [
                    .init(color: .white.opacity((dark ? 0.03 : 0.08) * strength), location: 0),
                    .init(color: .clear, location: 0.5),
                    .init(color: .black.opacity(0.05 * strength), location: 1),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The two paper textures, generated once.
enum PaperTexture {
    /// Fine grain: per-pixel grey noise around mid-grey (which `overlay` leaves unchanged), with faint fibres.
    /// 256 px at 2x, so the grain is half a point and the tile repeats every 128 pt.
    static let grain: UIImage = {
        let size = 256
        var random = SeededRandom(seed: 0x4A4F_4559)
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for index in 0..<(size * size) {
            // Mostly gentle variation, an occasional slightly stronger fleck of tooth.
            let spread = random.unit() < 0.05 ? 56.0 : 26.0
            let value = UInt8(clamping: Int(128 + (random.unit() + random.unit() - 1) * spread))
            pixels[index * 4] = value
            pixels[index * 4 + 1] = value
            pixels[index * 4 + 2] = value
            pixels[index * 4 + 3] = 255
        }
        guard let context = makeContext(&pixels, size: size) else { return UIImage() }
        // A few long, thin, faint fibres.
        context.setLineWidth(0.6)
        context.setLineCap(.round)
        for _ in 0..<26 {
            let light = random.unit() < 0.5
            context.setStrokeColor(gray: light ? 0.66 : 0.36, alpha: 0.6)
            let start = CGPoint(x: random.unit() * Double(size), y: random.unit() * Double(size))
            let angle = random.unit() * .pi * 2
            let length = 10 + random.unit() * 22
            let end = CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
            let bend = CGPoint(x: (start.x + end.x) / 2 + sin(angle) * 4, y: (start.y + end.y) / 2 - cos(angle) * 4)
            context.move(to: start)
            context.addQuadCurve(to: end, control: bend)
            context.strokePath()
        }
        guard let image = context.makeImage() else { return UIImage() }
        return UIImage(cgImage: image, scale: 2, orientation: .up)
    }()

    /// Cloudy tone: soft round patches, a little lighter or darker than mid-grey, tiling seamlessly every 320 pt.
    static let mottle: UIImage = {
        let size = 320
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return UIImage() }
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        var random = SeededRandom(seed: 0x5041_5045)
        for _ in 0..<34 {
            let center = CGPoint(x: random.unit() * Double(size), y: random.unit() * Double(size))
            let radius = 40 + random.unit() * 90
            let tone: CGFloat = random.unit() < 0.5 ? 0.35 : 0.65
            guard let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceGray(),
                colors: [CGColor(gray: tone, alpha: 0.22), CGColor(gray: tone, alpha: 0)] as CFArray,
                locations: [0, 1]
            ) else { continue }
            // Drawn again one tile over in each direction, so patches crossing an edge continue on the other side.
            for dx in [-1, 0, 1] {
                for dy in [-1, 0, 1] {
                    let shifted = CGPoint(x: center.x + Double(dx * size), y: center.y + Double(dy * size))
                    context.drawRadialGradient(gradient, startCenter: shifted, startRadius: 0,
                                               endCenter: shifted, endRadius: radius, options: [])
                }
            }
        }
        guard let image = context.makeImage() else { return UIImage() }
        return UIImage(cgImage: image, scale: 1, orientation: .up)
    }()

    /// A drawing context that owns its memory, starting from `pixels` (RGBA, `size` x `size`).
    private static func makeContext(_ pixels: inout [UInt8], size: Int) -> CGContext? {
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let owned = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        // The pixel buffer is only valid inside this closure, so draw it into the owned context here.
        pixels.withUnsafeMutableBytes { buffer in
            if let start = CGContext(data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                     bytesPerRow: size * 4, space: space, bitmapInfo: info)?.makeImage() {
                owned.draw(start, in: CGRect(x: 0, y: 0, width: size, height: size))
            }
        }
        return owned
    }
}

/// A tiny repeatable random number generator (SplitMix64), so the textures never change between launches.
private struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func unit() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        return Double(value >> 11) / Double(1 << 53)
    }
}

extension MerchantTheme {
    /// The cut edge of the card stock, a shade darker than its face, shown as the card's thickness.
    var paperEdge: Color { paper.mix(with: .black, by: 0.22) }
}
