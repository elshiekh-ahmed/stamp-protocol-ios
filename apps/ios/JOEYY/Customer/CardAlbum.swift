import SwiftUI

/// The top of Home: your cards as big swipeable posters, one cafe each, neighbours peeking in at the sides, most
/// recently used first (where you last got a stamp). Tapping a poster opens the cafe's page.
struct CardAlbum: View {
    let places: [Place]
    @Environment(LoyaltyStore.self) private var store
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(\.reduceCardMotion) private var reduceMotion
    @State private var focused: String?

    var body: some View {
        VStack(spacing: 14) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(places) { place in
                        NavigationLink(value: place) {
                            poster(place)
                        }
                        .buttonStyle(CardPressStyle(allowsMotion: branding.theme(for: place).allowsMotion))
                        .containerRelativeFrame(.horizontal) { width, _ in width * 0.9 }
                        .scrollTransition(.interactive, axis: .horizontal) { poster, phase in
                            poster
                                .scaleEffect(reduceMotion ? 1 : 1 - abs(phase.value) * 0.08)
                                .rotationEffect(.degrees(reduceMotion ? 0 : phase.value * 1.5))
                        }
                        .id(place.id)
                        .accessibilityIdentifier("album.\(place.id)")
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $focused)
            .scrollIndicators(.hidden)
            .safeAreaPadding(.horizontal, 36)
            .scrollClipDisabled()
            .accessibilityIdentifier("home.album")

            if places.count > 1 {
                HStack(spacing: 6) {
                    ForEach(places) { place in
                        Capsule()
                            .fill((focused ?? places.first?.id) == place.id ? Color.espresso : Color.rule)
                            .frame(width: (focused ?? places.first?.id) == place.id ? 20 : 7, height: 7)
                    }
                }
                .animation(.snappy, value: focused)
                .accessibilityHidden(true)
            }
        }
        // The album runs edge to edge, past Home's side margins.
        .padding(.horizontal, -24)
    }

    private func poster(_ place: Place) -> some View {
        let stamps = store.membership(for: place)?.stamps ?? 0
        let ready = readyRewards(place)
        let free = ready > 0 ? "\(ready) free to use" : nil
        return PaperCard(place: place, stamps: stamps, style: .poster)
            .cardZoomSource(place.id, cornerRadius: PaperCard.cornerRadius)
            .cardShadow()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(place.name)
            .accessibilityValue(["\(stamps) of \(place.requiredPunches) stamps", place.cardStatus(stamps: stamps), free]
                .compactMap { $0 }.joined(separator: ". "))
            .accessibilityHint("Opens the cafe and its card.")
    }

    private func readyRewards(_ place: Place) -> Int {
        store.membership(for: place)?.coupons.filter { $0.usedAt == nil }.count ?? 0
    }

    /// Your cards, most recently used first.
    static func ordered(_ places: [Place], in store: LoyaltyStore) -> [Place] {
        store.recentFirst(places)
    }
}

/// What JOEYY is, in three steps, for when you have no cards yet.
struct HowItWorks: View {
    @Environment(\.appAccent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("How JOEYY works")
                .font(.system(.title3, design: .rounded).weight(.heavy))
            step(1, "wave.3.right", "Tap your phone on the JOEYY stand at the counter.")
            step(2, "cup.and.saucer.fill", "Each visit adds a coffee bean to that cafe's card.")
            step(3, "gift.fill", "Fill the card and your next drink is on the cafe.")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .chunkySurface()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.howItWorks")
    }

    private func step(_ number: Int, _ symbol: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.headline.weight(.heavy))
                .foregroundStyle(number == 3 ? Color.onReward : accent.onSolidColor)
                .frame(width: 40, height: 40)
                .background(number == 3 ? Color.reward : accent.solidColor, in: Circle())
                .accessibilityHidden(true)
            Text(text)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
