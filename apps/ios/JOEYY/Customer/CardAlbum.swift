import SwiftUI

/// The top of Home: your cards as big swipeable posters, one cafe each, neighbours peeking in at the sides. The card
/// you most likely want is first: a reward ready to use, then the card closest to its reward, then the most recently
/// visited. Tapping a poster opens the cafe's page.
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
                            AlbumPoster(place: place, stamps: store.membership(for: place)?.stamps ?? 0,
                                        readyRewards: readyRewards(place))
                                .cardZoomSource(place.id)
                        }
                        .buttonStyle(CardPressStyle(allowsMotion: branding.theme(for: place).allowsMotion))
                        .containerRelativeFrame(.horizontal) { width, _ in width * 0.8 }
                        .scrollTransition(.interactive, axis: .horizontal) { poster, phase in
                            poster
                                .scaleEffect(reduceMotion ? 1 : 1 - abs(phase.value) * 0.08)
                                .rotationEffect(.degrees(reduceMotion ? 0 : phase.value * 3))
                                .opacity(1 - abs(phase.value) * 0.25)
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

    private func readyRewards(_ place: Place) -> Int {
        store.membership(for: place)?.coupons.filter { $0.usedAt == nil }.count ?? 0
    }

    /// Your cards in the order you'd most likely want them.
    static func ordered(_ places: [Place], in store: LoyaltyStore) -> [Place] {
        func ready(_ place: Place) -> Bool {
            guard let membership = store.membership(for: place) else { return false }
            return membership.stamps >= place.requiredPunches || membership.coupons.contains { $0.usedAt == nil }
        }
        func toGo(_ place: Place) -> Int { place.requiredPunches - (store.membership(for: place)?.stamps ?? 0) }
        func lastVisit(_ place: Place) -> Date { store.membership(for: place)?.events.map(\.date).max() ?? .distantPast }
        return places.sorted { first, second in
            if ready(first) != ready(second) { return ready(first) }
            if toGo(first) != toGo(second) { return toGo(first) < toGo(second) }
            return lastVisit(first) > lastVisit(second)
        }
    }
}

/// One cafe's poster in the album: its colour, its storefront, its name big, your beans, and what's next.
private struct AlbumPoster: View {
    let place: Place
    let stamps: Int
    let readyRewards: Int
    @Environment(MerchantBrandingStore.self) private var branding

    private var theme: MerchantTheme { branding.theme(for: place) }
    private var full: Bool { stamps >= place.requiredPunches }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MerchantCover(place: place, canRetry: false)
                .frame(height: 128)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            Text(place.name)
                .font(.system(size: 32, weight: .black, design: .rounded))
                .tracking(-0.4)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
            if !place.neighborhood.isEmpty {
                Text(place.neighborhood.uppercased())
                    .font(.system(.caption, design: .rounded).weight(.heavy))
                    .tracking(1)
            }
            Spacer(minLength: 4)
            BeanStrip(stamps: stamps, target: place.requiredPunches,
                      bean: Color(hex: theme.lightPaper).mix(with: .black, by: 0.32))
            status
        }
        .foregroundStyle(theme.ink)
        .fontDesign(.rounded)
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 360, alignment: .topLeading)
        .background { theme.paper.overlay { PaperGrain(ink: theme.ink) } }
        .clipShape(RoundedRectangle(cornerRadius: 26))
        .overlay { RoundedRectangle(cornerRadius: 26).strokeBorder(theme.ink.opacity(0.15)) }
        .background(theme.paperEdge, in: RoundedRectangle(cornerRadius: 26).offset(y: 5))
        .shadow(color: .black.opacity(0.14), radius: 12, y: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(place.name)
        .accessibilityValue("\(stamps) of \(place.requiredPunches) stamps. \(statusText)")
        .accessibilityHint("Opens the cafe and its card.")
    }

    private var statusText: String {
        if readyRewards > 0 || full { return "Your free \(place.rewardDescription.lowercased()) is ready" }
        let toGo = place.requiredPunches - stamps
        return "\(toGo) more \(toGo == 1 ? "stamp" : "stamps") to a free \(place.rewardDescription.lowercased())"
    }

    @ViewBuilder private var status: some View {
        if readyRewards > 0 || full {
            Label(statusText, systemImage: "gift.fill")
                .font(.system(.subheadline, design: .rounded).weight(.heavy))
                .foregroundStyle(Color.onReward)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.reward, in: Capsule())
        } else {
            Label(statusText, systemImage: "cup.and.saucer.fill")
                .font(.system(.subheadline, design: .rounded).weight(.heavy))
        }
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
