import SwiftUI

/// Chooses the part of a photo that shows. On a card the lower half is shaded, because that's where the stamps go.
struct PhotoCropView: View {
    let image: UIImage
    var kind = PictureKind.cover
    let onCancel: () -> Void
    let onDone: (Data) -> Void
    @State private var zoom: CGFloat = 1
    @State private var offset = CGSize.zero
    @State private var width: CGFloat = 1
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch: CGFloat = 1

    private var frame: CGSize { CGSize(width: width, height: width / kind.aspect) }
    private var liveZoom: CGFloat { min(max(zoom * pinch, 1), 4) }
    private var liveOffset: CGSize {
        Self.clamped(CGSize(width: offset.width + drag.width, height: offset.height + drag.height),
                     image: image.size, frame: frame, zoom: liveZoom)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PageTitle(text: "Move your photo")
                        .accessibilityAddTraits(.isHeader)
                    Text(kind == .cover ? "Drag and zoom. Keep the best part near the top, above the stamps."
                        : "Drag and zoom. Your logo covers the bottom left corner.")
                        .foregroundStyle(Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    photo
                    HStack(spacing: 14) {
                        Image(systemName: "minus.magnifyingglass").accessibilityHidden(true)
                        Slider(value: $zoom, in: 1...4) { Text("Zoom") }
                            .accessibilityIdentifier("crop.zoom")
                            .onChange(of: zoom) {
                                offset = Self.clamped(offset, image: image.size, frame: frame, zoom: zoom)
                            }
                        Image(systemName: "plus.magnifyingglass").accessibilityHidden(true)
                    }
                    .foregroundStyle(Color.muted)
                    Button("Use this photo") {
                        if let data = Self.crop(image, zoom: zoom, offset: offset, frame: frame) { onDone(data) }
                    }
                    .buttonStyle(PrimaryButton())
                    .accessibilityIdentifier("crop.done")
                }
                .padding(24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background { AppBackground() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel).accessibilityIdentifier("crop.cancel")
                }
            }
        }
    }

    private var photo: some View {
        Color.clear
            .aspectRatio(kind.aspect, contentMode: .fit)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max(1, $0) }
            .overlay {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: frame.width, height: frame.height)
                    .scaleEffect(liveZoom)
                    .offset(liveOffset)
                    .allowsHitTesting(false)
            }
            .clipShape(.rect(cornerRadius: PaperCard.cornerRadius))
            .overlay {
                if kind == .cover {
                    VStack(spacing: 0) {
                        Color.clear
                        ZStack {
                            Color.black.opacity(0.5)
                            Text("Your name and stamps go here")
                                .font(.system(.subheadline, design: .rounded).weight(.heavy)).foregroundStyle(.white)
                                .multilineTextAlignment(.center).padding(12)
                        }
                        .frame(height: frame.height * 0.515)
                    }
                    .clipShape(.rect(cornerRadius: PaperCard.cornerRadius))
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .updating($drag) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        offset = Self.clamped(CGSize(width: offset.width + value.translation.width, height: offset.height + value.translation.height),
                                              image: image.size, frame: frame, zoom: zoom)
                    }
                    .simultaneously(with: MagnifyGesture()
                        .updating($pinch) { value, state, _ in state = value.magnification }
                        .onEnded { value in zoom = min(max(zoom * value.magnification, 1), 4) })
            )
            .accessibilityElement()
            .accessibilityLabel("Your photo")
            .accessibilityIdentifier("crop.photo")
            .frame(maxWidth: kind == .cover ? 340 : 512)
            .frame(maxWidth: .infinity)
    }

    /// The size the whole photo is drawn at.
    private static func drawn(_ image: CGSize, frame: CGSize, zoom: CGFloat) -> CGSize {
        let scale = max(frame.width / image.width, frame.height / image.height) * zoom
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    /// The photo always covers the whole frame.
    static func clamped(_ offset: CGSize, image: CGSize, frame: CGSize, zoom: CGFloat) -> CGSize {
        let size = drawn(image, frame: frame, zoom: zoom)
        let x = max(0, (size.width - frame.width) / 2), y = max(0, (size.height - frame.height) / 2)
        return CGSize(width: min(max(offset.width, -x), x), height: min(max(offset.height, -y), y))
    }

    /// The part of the photo inside the frame, in the photo's own pixels.
    static func cropRect(image: CGSize, zoom: CGFloat, offset: CGSize, frame: CGSize) -> CGRect {
        let size = drawn(image, frame: frame, zoom: zoom), scale = image.width / size.width
        let offset = clamped(offset, image: image, frame: frame, zoom: zoom)
        return CGRect(
            x: ((size.width - frame.width) / 2 - offset.width) * scale, y: ((size.height - frame.height) / 2 - offset.height) * scale,
            width: frame.width * scale, height: frame.height * scale
        )
    }

    static func crop(_ image: UIImage, zoom: CGFloat, offset: CGSize, frame: CGSize) -> Data? {
        guard let pixels = image.cgImage else { return nil }
        let size = CGSize(width: pixels.width, height: pixels.height)
        return pixels.cropping(to: cropRect(image: size, zoom: zoom, offset: offset, frame: frame).integral)
            .flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.85) }
    }
}
