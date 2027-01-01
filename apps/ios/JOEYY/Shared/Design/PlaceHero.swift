import SwiftUI

/// The top of an opened card: the store photo, the logo beside the name, then the same card as on Home. The business's
/// colour and stamp stand in for pictures it doesn't have. The card maker shows this same view.
struct PlaceHero<Card: View>: View {
    let name: String
    let location: String
    let theme: MerchantTheme
    var storePhoto: UIImage?
    var logo: UIImage?
    /// The page's side margins, which the photo runs across.
    var margin: CGFloat = 24
    @ViewBuilder let card: Card
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat = 354

    static func page(_ theme: MerchantTheme, _ scheme: ColorScheme) -> Color { scheme == .dark ? .paper : theme.tint }
    private var page: Color { Self.page(theme, colorScheme) }
    /// How much of the banner shows below the bar with the back button.
    private var bannerHeight: CGFloat { storePhoto == nil ? 30 : 48 }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                mark
                    .overlay { Circle().strokeBorder(page, lineWidth: 4) }
                    .frame(width: 72, height: 72)
                    .padding(.top, -34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name)
                        .font(.system(.title, design: theme.fontDesign).weight(.black)).fontDesign(theme.fontDesign)
                        .tracking(-0.4)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("detail.cover")
                    if !location.isEmpty {
                        Text(location).font(.system(.subheadline, design: .rounded).weight(.bold))
                    }
                }
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, bannerHeight + 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background(alignment: .top) { banner }
            // Under a photo the card is a little smaller, so the button below it stays in view.
            card.frame(maxWidth: storePhoto == nil || typeSize.isAccessibilitySize ? 420 : 328)
                .frame(maxWidth: .infinity)
                .zIndex(1)
        }
    }

    @ViewBuilder private var mark: some View {
        if let logo {
            LogoCircle(image: logo)
        } else {
            Circle().fill(theme.deep)
                .overlay { StampedPunch(shape: theme.punchShape, color: theme.solid, crease: theme.deep).padding(17) }
        }
    }

    /// Runs past the top and sides of the page, so it also fills the space behind the clock and when pulled down.
    private var banner: some View {
        theme.solid
            .overlay(alignment: .bottomTrailing) {
                if storePhoto == nil {
                    StampedPunch(shape: theme.punchShape, color: theme.solid.mix(with: theme.deep, by: 0.22, in: .device), crease: theme.solid)
                        .frame(width: 150, height: 150)
                        .rotationEffect(.degrees(-14))
                        .offset(x: -880, y: 24)
                }
            }
            .overlay { PaperGrain() }
            .overlay(alignment: .bottom) {
                if let storePhoto {
                    let across = width + margin * 2
                    Image(uiImage: storePhoto).resizable().scaledToFill()
                        .frame(width: across, height: across / PictureKind.store.aspect)
                        .clipped()
                        // Keeps the clock and battery readable on any photo.
                        .overlay(alignment: .top) {
                            LinearGradient(colors: [page.opacity(0.75), page.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 76)
                        }
                }
            }
            .frame(width: 2_000, height: 1_000)
            .clipped()
            .frame(height: bannerHeight, alignment: .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A logo in a round spot. A square one fills it; a wide or cut-out one is shown whole on white.
struct LogoCircle: View {
    let image: UIImage

    var body: some View {
        GeometryReader { room in
            let whole = image.needsRoomInACircle
            Image(uiImage: image).resizable().aspectRatio(contentMode: whole ? .fit : .fill)
                .padding(whole ? room.size.width * 0.16 : 0)
                .frame(width: room.size.width, height: room.size.height)
        }
        .background(.white)
        .clipShape(.circle)
    }
}

extension UIImage {
    /// Not square, or with see-through corners, so filling a circle would cut it off.
    var needsRoomInACircle: Bool {
        guard size.width > 0, size.height > 0 else { return false }
        if max(size.width / size.height, size.height / size.width) > 1.1 { return true }
        var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
        guard let cgImage, let context = CGContext(
            data: &pixels, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        return [0, 7, 56, 63].contains { pixels[$0 * 4 + 3] < 128 }
    }
}

extension View {
    /// Loads a published picture. Until it's there, or without a connection, whatever stands in for it stays.
    func loads(_ url: URL?, into image: Binding<UIImage?>) -> some View {
        task(id: url) {
            guard let url else { image.wrappedValue = nil; return }
            guard let data = try? await ArtworkLoader.shared.load(url), !Task.isCancelled else { return }
            image.wrappedValue = UIImage(data: data)
        }
    }
}
