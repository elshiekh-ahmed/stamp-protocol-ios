import SwiftUI
import UIKit

/// The faint tooth of coloured card, laid over a flat colour (behind any text). Yesake picked this amount ("2.5") from
/// a side-by-side of four: enough to feel like card, never speckled or blotchy.
/// The texture is made once, from a fixed seed, so every card looks the same every time.
struct PaperGrain: View {
    /// Kept so call sites read naturally; the texture works on any colour.
    var ink: Color = .black
    var strength: Double = 1

    var body: some View {
        Image(uiImage: PaperTexture.grain)
            .resizable(resizingMode: .tile)
            .opacity(strength)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The paper textures, generated once.
enum PaperTexture {
    /// Fine grain on a clear background: some spots a touch lighter, some a touch darker. 128 pt tile.
    static let grain: UIImage = {
        let size = 256
        let noise = smoothNoise(size: size, seed: 0x4A4F_4559, passes: 1)
        let spread = (noise.reduce(0) { $0 + $1 * $1 } / Double(noise.count)).squareRoot()
        return grey(size: size) { x, y in
            let value = noise[y * size + x] / spread
            return value > 0 ? (255, min(value * 0.042, 0.14) * 255) : (38, min(-value * 0.042, 0.14) * 255)
        }
    }()

    /// How much ink a rubber stamp leaves: mostly solid, thinner in soft patches. Used as a mask.
    static let ink: UIImage = {
        let size = 256
        let blotch = smoothNoise(size: size, seed: 0x494E_4B21, passes: 5)
        return grey(size: size) { x, y in
            (255, min(max(1.06 + blotch[y * size + x] * 1.1, 0.7), 1) * 255)
        }
    }()

    /// Random heights around zero, blurred `passes` times, wrapping at the edges so the tile has no seam.
    private static func smoothNoise(size: Int, seed: UInt64, passes: Int) -> [Double] {
        var random = SeededRandom(seed: seed)
        var values = (0..<(size * size)).map { _ in random.unit() - 0.5 }
        for _ in 0..<passes {
            let source = values
            for y in 0..<size {
                let up = ((y + size - 1) % size) * size, row = y * size, down = ((y + 1) % size) * size
                for x in 0..<size {
                    let left = (x + size - 1) % size, right = (x + 1) % size
                    values[row + x] = (source[row + x] * 2 + source[row + left] + source[row + right]
                                       + source[up + x] + source[down + x]) / 6
                }
            }
        }
        return values
    }

    /// A 2x tile from a grey level and an opacity (0...255) for each pixel.
    private static func grey(size: Int, _ pixel: (Int, Int) -> (Double, Double)) -> UIImage {
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let (level, alpha) = pixel(x, y)
                let index = (y * size + x) * 4
                let value = UInt8(clamping: Int(min(max(level, 0), 255) * alpha / 255))
                pixels[index] = value
                pixels[index + 1] = value
                pixels[index + 2] = value
                pixels[index + 3] = UInt8(clamping: Int(alpha))
            }
        }
        guard let image = makeContext(&pixels, size: size)?.makeImage() else { return UIImage() }
        return UIImage(cgImage: image, scale: 2, orientation: .up)
    }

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
