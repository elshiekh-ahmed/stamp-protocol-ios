import SwiftUI
import UniformTypeIdentifiers

struct CardOrderTransfer: Codable, Transferable {
    let placeID: String
    let collection: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

struct CardOrderModifier: ViewModifier {
    let placeID: String
    let places: [Place]
    let collection: CardOrderCollection
    var enabled = true
    @Environment(LoyaltyStore.self) private var store
    @State private var failure: String?

    func body(content: Content) -> some View {
        if enabled && places.count > 1 {
            content
                .draggable(CardOrderTransfer(placeID: placeID, collection: collection.key))
                .dropDestination(for: CardOrderTransfer.self) { items, _ in
                    guard items.count == 1, let item = items.first,
                          item.collection == collection.key,
                          places.contains(where: { $0.id == item.placeID }) else { return false }
                    return move(item.placeID, to: placeID)
                }
                .accessibilityHint("Opens the card. Touch and hold to rearrange.")
                .accessibilityActions {
                    if let index = places.firstIndex(where: { $0.id == placeID }) {
                        if index > 0 {
                            Button("Move earlier") { _ = move(placeID, to: places[index - 1].id) }
                            Button("Move to front") { _ = move(placeID, to: places[0].id) }
                        }
                        if index < places.count - 1 {
                            Button("Move later") { _ = move(placeID, to: places[index + 1].id) }
                            Button("Move to back") { _ = move(placeID, to: places[places.count - 1].id) }
                        }
                    }
                }
                .alert("Couldn't reorder cards", isPresented: Binding(
                    get: { failure != nil }, set: { if !$0 { failure = nil } }
                )) {
                    Button("OK") { failure = nil }
                } message: { Text(failure ?? "") }
        } else {
            content
        }
    }

    private func move(_ source: String, to target: String) -> Bool {
        do {
            try store.moveCard(source, to: target, in: collection)
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }
}

struct CollectionPager: View {
    @Binding var page: Int
    let count: Int
    let size: Int
    let identifier: String
    var onCardDrop: ((CardOrderTransfer, Int) -> Bool)?

    var body: some View {
        let window = CollectionWindow(count: count, page: page, size: size)
        if window.pages > 1 {
            HStack(spacing: 12) {
                Button {
                    page = window.index - 1
                } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }
                .disabled(window.index == 0)
                .accessibilityLabel("Previous page")
                .accessibilityIdentifier("\(identifier).previous")
                .dropDestination(for: CardOrderTransfer.self) { items, _ in
                    guard items.count == 1, let item = items.first,
                          onCardDrop?(item, window.index - 1) == true else { return false }
                    page = window.index - 1
                    return true
                }
                .accessibilityHint(onCardDrop == nil ? "" : "Drop a card here to move it to the previous page.")
                Spacer(minLength: 0)
                Text("\(window.index + 1) of \(window.pages)")
                    .font(.subheadline.monospacedDigit())
                    .accessibilityLabel("Page")
                    .accessibilityValue("\(window.index + 1) of \(window.pages)")
                    .accessibilityIdentifier("\(identifier).position")
                Spacer(minLength: 0)
                Button {
                    page = window.index + 1
                } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }
                .disabled(window.index == window.pages - 1)
                .accessibilityLabel("Next page")
                .accessibilityIdentifier("\(identifier).next")
                .dropDestination(for: CardOrderTransfer.self) { items, _ in
                    guard items.count == 1, let item = items.first,
                          onCardDrop?(item, window.index + 1) == true else { return false }
                    page = window.index + 1
                    return true
                }
                .accessibilityHint(onCardDrop == nil ? "" : "Drop a card here to move it to the next page.")
            }
        }
    }
}

struct SelectionRow: View {
    let title: String
    var subtitle: String? = nil
    let selected: Bool
    var partiallySelected = false
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).fixedSize(horizontal: false, vertical: true)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(Color.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : partiallySelected ? "minus.circle.fill" : "circle")
                    .font(.title3).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "Selected" : partiallySelected ? "Some selected" : "Not selected")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

enum AppAccent: String, CaseIterable, Identifiable, Sendable {
    case orange = "Orange"
    case yellow = "Yellow"
    case purple = "Purple"
    case green = "Green"
    case terracotta = "Clay"
    case moss = "Moss"
    case blue = "Ink"
    case plum = "Plum"

    var id: String { rawValue }

    private var values: (ink: UInt32, darkInk: UInt32, surface: UInt32, darkSurface: UInt32, fill: UInt32, onFill: UInt32) {
        switch self {
        case .orange: (0xC2410C, 0xFFB07C, 0xFFF1E6, 0x2E211A, 0xC84A0A, 0xFFFFFF)
        case .yellow: (0x735800, 0xF2D466, 0xFBF5DD, 0x282519, 0xF0CE4E, 0x191B18)
        case .purple: (0x7042A8, 0xC6A7EE, 0xF4EFFA, 0x231E2B, 0x7950B8, 0xFFFFFF)
        case .green: (0x2F6545, 0x9CCFAF, 0xEDF4EE, 0x1B2720, 0x32734D, 0xFFFFFF)
        case .terracotta: (0xA13F2C, 0xE6A58D, 0xFAEFEB, 0x291F1C, 0xA13F2C, 0xFFFFFF)
        case .moss: (0x426246, 0xA3C5A3, 0xEFF3EC, 0x20271E, 0x426246, 0xFFFFFF)
        case .blue: (0x335D87, 0xA7C6EB, 0xEDF2F8, 0x1C232D, 0x335D87, 0xFFFFFF)
        case .plum: (0x7B456F, 0xD8AED0, 0xF8EFF5, 0x281E26, 0x7B456F, 0xFFFFFF)
        }
    }

    var color: Color { .adaptive(light: values.ink, dark: values.darkInk) }
    var surfaceColor: Color { .adaptive(light: values.surface, dark: values.darkSurface) }
    var solidColor: Color { Color(hex: values.fill) }
    var onSolidColor: Color { Color(hex: values.onFill) }
    /// The darker edge under a chunky button, which it presses down onto.
    var lipColor: Color { Color(hex: values.fill).mix(with: .black, by: 0.25) }
}

private struct AppAccentKey: EnvironmentKey {
    static let defaultValue = AppAccent.orange
}

extension EnvironmentValues {
    @Entry var simulatingReducedMotion = false
    /// Where a tapped card zooms open from (Home and Search set it; see cardZoomSource).
    @Entry var cardZoom: Namespace.ID? = nil

    var reduceCardMotion: Bool { accessibilityReduceMotion || simulatingReducedMotion }

    var appAccent: AppAccent {
        get { self[AppAccentKey.self] }
        set { self[AppAccentKey.self] = newValue }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(Color(hex: traits.userInterfaceStyle == .dark ? dark : light))
        })
    }

    static let paper = Color.adaptive(light: 0xFFFAF4, dark: 0x131A1E)
    static let surface = Color.adaptive(light: 0xFFFFFF, dark: 0x1D262B)
    static let muted = Color.adaptive(light: 0x5F625D, dark: 0xB4BCC0)
    static let rule = Color.adaptive(light: 0xEBE4DA, dark: 0x34424A)
    /// The thicker bottom edge of chunky panels and plain buttons.
    static let ruleLip = Color.adaptive(light: 0xDDD3C6, dark: 0x2A363D)
    /// Everyday text: a very dark espresso instead of pure black (and a warm off-white in dark mode).
    static let espresso = Color.adaptive(light: 0x2B1D14, dark: 0xF6EEE7)
    /// The third colour (DESIGN.md, 60-30-10), used sparingly and only for rewards and wins.
    static var reward: Color { RewardPalette.current.fill }
    static var onReward: Color { RewardPalette.current.onFill }
    /// A soft teal for reward panels, with darker teal text and a lip that matches.
    static let rewardSurface = Color.adaptive(light: 0xD7F0EC, dark: 0x123330)
    static let rewardInk = Color.adaptive(light: 0x0B5D57, dark: 0x8EE3D7)
    static let rewardLip = Color.adaptive(light: 0xA8DBD3, dark: 0x0A2522)
}

/// A teal panel for rewards and good news (DESIGN.md: teal means "you've earned something"). With an action it's a
/// chunky button that presses down.
struct RewardBanner: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    var identifier = ""
    var action: (() -> Void)? = nil

    var body: some View {
        if let action {
            Button(action: action) { content(chevron: true) }
                .buttonStyle(RewardPress())
                .accessibilityIdentifier(identifier)
        } else {
            content(chevron: false)
                .chunkyReward(pressed: false)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(identifier)
        }
    }

    private func content(chevron: Bool) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title3.weight(.black))
                .foregroundStyle(Color.onReward)
                .frame(width: 46, height: 46)
                .background(Color.reward, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(.headline, design: .rounded).weight(.heavy))
                if let detail {
                    Text(detail).font(.system(.subheadline, design: .rounded).weight(.semibold)).opacity(0.85)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if chevron {
                Image(systemName: "chevron.right").font(.headline.weight(.black)).accessibilityHidden(true)
            }
        }
        .foregroundStyle(Color.rewardInk)
        .padding(16)
    }

    private struct RewardPress: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .chunkyReward(pressed: configuration.isPressed)
                .animation(Chunky.press, value: configuration.isPressed)
                .sensoryFeedback(.impact(flexibility: .soft), trigger: configuration.isPressed) { _, now in now && Haptic.on }
        }
    }
}

private extension View {
    func chunkyReward(pressed: Bool) -> some View {
        self
            .background(Color.rewardSurface, in: .rect(cornerRadius: Chunky.radius))
            .overlay { RoundedRectangle(cornerRadius: Chunky.radius).strokeBorder(Color.rewardLip, lineWidth: 2) }
            .offset(y: pressed ? Chunky.lip : 0)
            .background(Color.rewardLip, in: .rect(cornerRadius: Chunky.radius))
            .padding(.bottom, Chunky.lip)
    }
}

/// The reward colour options. The dev app can try another with the launch arguments "-palette gold|mint|teal".
enum RewardPalette: String, CaseIterable {
    case teal, gold, mint

    static let current: RewardPalette = {
        #if JOEYY_DEV
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-palette"), index + 1 < arguments.count,
           let palette = RewardPalette(rawValue: arguments[index + 1]) {
            return palette
        }
        #endif
        return .teal
    }()

    var fill: Color {
        switch self {
        case .teal: Color(hex: 0x0E7C74)
        case .gold: Color(hex: 0xF5B800)
        case .mint: Color(hex: 0x2FCB8F)
        }
    }

    var onFill: Color {
        switch self {
        case .teal: .white
        case .gold: Color(hex: 0x3A2A06)
        case .mint: Color(hex: 0x053B2C)
        }
    }
}

/// How tall the pressable "lip" under chunky buttons and panels is.
enum Chunky {
    static let lip: CGFloat = 4
    static let radius: CGFloat = 16
    static let press = Animation.spring(response: 0.18, dampingFraction: 0.6)
}

struct PageTitle: View {
    let text: String
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 36

    init(text: String, size: CGFloat = 36) {
        self.text = text
        _size = ScaledMetric(wrappedValue: size, relativeTo: .largeTitle)
    }

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .heavy, design: .rounded))
            .tracking(-0.6)
            .foregroundStyle(.tint)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(.caption, design: .rounded).weight(.heavy))
            .tracking(0.7)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct BrandMark: View {
    var body: some View {
        Text("JOEYY")
            .font(.system(.title3, design: .rounded).weight(.black))
            .tracking(-0.5)
            .foregroundStyle(.tint)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Joeyy")
    }
}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appAccent) private var accent

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .font(.system(.body, design: .rounded).weight(.heavy))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 24)
            .padding(.horizontal, 18)
            .padding(.vertical, 15)
            .foregroundStyle(isEnabled ? accent.onSolidColor : Color.muted)
            .background(isEnabled ? accent.solidColor : Color.rule, in: .rect(cornerRadius: Chunky.radius))
            .offset(y: pressed ? Chunky.lip : 0)
            .background(isEnabled ? accent.lipColor : Color.ruleLip, in: .rect(cornerRadius: Chunky.radius))
            .padding(.bottom, Chunky.lip)
            .animation(Chunky.press, value: pressed)
            .sensoryFeedback(.impact(flexibility: .soft), trigger: pressed) { _, now in now && Haptic.on }
    }
}

/// The chunky, Duolingo-like look shared by panels and plain buttons: a solid surface, a thin outline and a
/// thicker bottom edge.
private struct ChunkySurface: ViewModifier {
    var pressed = false
    var fill: Color = .surface

    func body(content: Content) -> some View {
        content
            .background(fill, in: .rect(cornerRadius: Chunky.radius))
            .overlay { RoundedRectangle(cornerRadius: Chunky.radius).strokeBorder(Color.rule, lineWidth: 2) }
            .offset(y: pressed ? Chunky.lip : 0)
            .background(Color.ruleLip, in: .rect(cornerRadius: Chunky.radius))
            .padding(.bottom, Chunky.lip)
    }
}

extension View {
    func chunkySurface(pressed: Bool = false, fill: Color = .surface) -> some View {
        modifier(ChunkySurface(pressed: pressed, fill: fill))
    }
}

struct SectionHeading: View {
    let title: String
    var detail: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(.title3, design: .rounded).weight(.heavy)).foregroundStyle(.primary)
            Spacer()
            if let detail {
                Text(detail).font(.system(.caption, design: .rounded).weight(.bold)).foregroundStyle(Color.muted)
            }
        }
    }
}

private struct NavigationHeading: ViewModifier {
    let title: String

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title).font(.system(.headline, design: .rounded).weight(.heavy)).foregroundStyle(.tint)
                }
            }
    }
}

extension View {
    func appNavigationTitle(_ title: String) -> some View {
        modifier(NavigationHeading(title: title))
    }
}

struct SecondaryButton: ButtonStyle {
    @Environment(\.appAccent) private var accent
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        configuration.label
            .font(.system(.subheadline, design: .rounded).weight(.heavy))
            .foregroundStyle(isEnabled ? accent.color : Color.muted)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .chunkySurface(pressed: pressed)
            .animation(Chunky.press, value: pressed)
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: pressed) { _, now in now && Haptic.on }
    }
}

struct TextButton: ButtonStyle {
    @Environment(\.appAccent) private var accent
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? accent.color : Color.muted)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct AppBackground: View {
    var body: some View {
        Color.paper.ignoresSafeArea()
    }
}

struct ClientRow: View {
    let place: Place
    @Environment(\.appAccent) private var accent

    var body: some View {
        HStack(spacing: 16) {
            MerchantCover(place: place, canRetry: false)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 6) {
                Text(place.name)
                    .font(.headline.weight(.medium))
                    .foregroundStyle(accent.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(place.neighborhood).font(.caption).foregroundStyle(Color.muted)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Color.muted)
        }
        .padding(18)
        .frame(minHeight: 88)
        .contentShape(Rectangle())
    }
}

extension CardStyle {
    var paper: Color { MerchantTheme.sample(for: self).paper }
    var ink: Color { MerchantTheme.sample(for: self).ink }
}

struct PunchCard: View {
    let place: Place
    let stamps: Int
    var compact = false
    var title: String? = nil
    var reward: String? = nil
    /// Renders an unpublished theme, such as the business side's card preview.
    var themeOverride: MerchantTheme? = nil
    var target: Int? = nil
    var rewardIdentifier = ""
    @Environment(\.reduceCardMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(MerchantBrandingStore.self) private var branding
    /// The punch card owns the stamp and full-card vibrations (one owner per moment).
    @Environment(HapticsService.self) private var haptics: HapticsService?
    @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 44
    /// The slot just punched, and counters that replay the punch, the thunk and the full-card party.
    @State private var punched: Int?
    @State private var punchTrigger = 0
    @State private var celebrateTrigger = 0
    @State private var celebrating = false

    private var theme: MerchantTheme { themeOverride ?? branding.theme(for: place) }
    private var allowsMotion: Bool { !reduceMotion && theme.allowsMotion }
    private var stock: PunchCardStock { PunchCardStock(artwork: theme.artwork) }
    private var requiredPunches: Int { target ?? place.requiredPunches }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 16 : 24) {
            if compact {
                Text(title ?? place.name).font(.system(.headline, design: theme.fontDesign)).fontDesign(theme.fontDesign)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    rewardTitle
                    Spacer(minLength: 0)
                    rewardTarget
                }
                VStack(alignment: .leading, spacing: 8) { rewardTitle; rewardTarget }
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns),
                spacing: compact ? 12 : 22
            ) {
                ForEach(0..<requiredPunches, id: \.self) { index in
                    let animatePunch = allowsMotion && !compact && index == punched
                    ZStack {
                        if index < stamps {
                            PunchHole(seed: index)
                                .stroke(.white.opacity(0.7), lineWidth: 3)
                                .offset(y: 0.8)
                            PunchHole(seed: index)
                                .stroke(theme.ink.opacity(0.55), lineWidth: 1.5)
                            PunchHole(seed: index)
                                .fill(.black)
                                .blendMode(.destinationOut)
                                .transition(.opacity)
                        } else {
                            Circle()
                                .strokeBorder(theme.ink, lineWidth: compact ? 1 : 2)
                            if index == requiredPunches - 1 {
                                // The last slot is the reward.
                                Circle().fill(Color.reward)
                                Image(systemName: "gift.fill")
                                    .font(.system(size: compact ? 10 : 18, weight: .bold))
                                    .foregroundStyle(Color.onReward)
                            } else {
                                Text("\(index + 1)")
                                    .font(.system(size: compact ? 10 : 16, weight: .bold, design: .rounded)).fontDesign(.rounded)
                                    .foregroundStyle(theme.ink)
                                    .background(theme.paper)
                            }
                        }
                    }
                    .frame(width: compact ? 24 : min(diameter, 54), height: compact ? 24 : min(diameter, 54))
                    // The hole pops open just as the punch hits, overshoots a little and settles.
                    .keyframeAnimator(initialValue: 1.0, trigger: punchTrigger) { slot, scale in
                        slot.scaleEffect(animatePunch ? scale : 1)
                    } keyframes: { _ in
                        MoveKeyframe(0.0)
                        LinearKeyframe(0.0, duration: PunchTiming.impact)
                        SpringKeyframe(1.3, duration: 0.1, spring: .snappy)
                        SpringKeyframe(1.0, duration: 0.4, spring: .bouncy(extraBounce: 0.2))
                    }
                    .rotationEffect(.degrees(index < stamps ? Double((index * 7) % 5) - 2 : 0))
                    .offset(y: index < stamps ? CGFloat(index % 3 - 1) * 1.5 : 0)
                    .overlay {
                        // Always in place (just invisible), so the animators already exist when the trigger
                        // changes; one created at that moment would never see the change and stay still.
                        if allowsMotion && !compact {
                            PunchBurst(trigger: punchTrigger, paper: theme.paper, ink: theme.ink)
                                .opacity(animatePunch ? 1 : 0)
                            PunchTool(ink: theme.ink)
                                .frame(width: 42, height: 94)
                                .keyframeAnimator(initialValue: PunchToolPose(), trigger: punchTrigger) { tool, pose in
                                    tool
                                        .scaleEffect(y: pose.squash, anchor: .bottom)
                                        .rotationEffect(.degrees(pose.rotation), anchor: .bottom)
                                        .offset(x: 8, y: pose.y)
                                        .opacity(animatePunch ? pose.opacity : 0)
                                } keyframes: { _ in
                                    PunchToolPose.keyframes
                                }
                                .allowsHitTesting(false)
                        }
                    }
                    .zIndex(animatePunch ? 1 : 0)
                    .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(stamps) of \(requiredPunches) stamps")
            .accessibilityValue(stamps == requiredPunches ? "Complete" : "Collecting")
            .accessibilityIdentifier("card.progress")
        }
        .overlay(alignment: .topTrailing) {
            if celebrating {
                Text("Card full! 🎉")
                    .font(.system(.subheadline, design: .rounded).weight(.black)).fontDesign(.rounded)
                    .foregroundStyle(Color.onReward)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.reward, in: Capsule())
                    .rotationEffect(.degrees(6))
                    .offset(x: 8, y: -14)
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(theme.ink)
        .fontDesign(theme.fontDesign)
        .padding(compact ? 16 : 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            stock
                .fill(theme.paper)
                .overlay {
                    CardStockTexture()
                        .clipShape(stock)
                }
                .overlay {
                    stock.stroke(.white.opacity(0.35), lineWidth: 0.5).padding(2)
                }
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.24), radius: 1, x: 0, y: 2)
        .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 8)
        .overlay {
            stock.stroke(theme.ink.opacity(0.22), lineWidth: 0.75)
        }
        // The card takes the hit: it dips and squashes under the punch, then springs back.
        .keyframeAnimator(initialValue: CardHit(), trigger: punchTrigger) { card, hit in
            card
                .scaleEffect(x: allowsMotion ? hit.stretch : 1, y: allowsMotion ? hit.squash : 1)
                .rotation3DEffect(.degrees(allowsMotion ? hit.tilt : 0), axis: (x: 1, y: 0.2, z: 0), perspective: 0.35)
                .offset(y: allowsMotion ? hit.dip : 0)
        } keyframes: { _ in
            CardHit.keyframes
        }
        // A full card jumps for joy and bursts into confetti.
        .keyframeAnimator(initialValue: 0.0, trigger: celebrateTrigger) { card, jump in
            card.offset(y: allowsMotion ? jump : 0)
        } keyframes: { _ in
            MoveKeyframe(0.0)
            SpringKeyframe(-16, duration: 0.18, spring: .snappy)
            SpringKeyframe(0, duration: 0.6, spring: .bouncy(extraBounce: 0.3))
        }
        .overlay {
            if allowsMotion && !compact {
                ConfettiBurst(trigger: celebrateTrigger, colors: [.reward, theme.ink, .reward, .orange, .yellow, .pink])
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: stamps) { old, new in
            guard new > old else {
                celebrating = false
                return
            }
            punched = new - 1
            punchTrigger += 1
            let full = new == requiredPunches
            Task { @MainActor in
                // The vibration lands with the punch, not when the animation starts.
                try? await Task.sleep(for: .seconds(compact || !allowsMotion ? 0 : PunchTiming.impact))
                haptics?.fire(.stamp)
                guard full else { return }
                try? await Task.sleep(for: .seconds(0.25))
                celebrateTrigger += 1
                haptics?.fire(.cardFull)
                withAnimation(allowsMotion ? .spring(response: 0.4, dampingFraction: 0.55) : .easeInOut) {
                    celebrating = true
                }
            }
        }
    }

    private var rewardTitle: some View {
        Text(reward ?? place.rewardDescription)
            .font(.system(compact ? .subheadline : .title2, design: theme.fontDesign).weight(.semibold)).fontDesign(theme.fontDesign)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(rewardIdentifier)
    }

    private var rewardTarget: some View {
        Text("\(requiredPunches) stamps").font(.caption.monospacedDigit()).fixedSize()
    }

    private var columns: Int {
        if compact && !typeSize.isAccessibilitySize { return min(requiredPunches, 6) }
        return typeSize.isAccessibilitySize ? 3 : (requiredPunches + 1) / 2
    }
}

private struct PunchCardStock: Shape {
    let artwork: MerchantTheme.Artwork

    func path(in rect: CGRect) -> Path {
        switch artwork {
        case .cloud:
            Path(roundedRect: rect, cornerRadius: 24)
        case .stone:
            Path(roundedRect: rect, cornerRadius: 3)
        case .rail:
            Path { path in
                let cut: CGFloat = min(16, rect.width / 8, rect.height / 8)
                path.move(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + cut))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX + cut, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - cut))
                path.closeSubpath()
            }
        }
    }
}

private struct CardStockTexture: View {
    var body: some View {
        Canvas { context, size in
            for index in 0..<180 {
                let x = CGFloat((index * 73 + 19) % 997) / 997 * size.width
                let y = CGFloat((index * 137 + 41) % 991) / 991 * size.height
                var fiber = Path()
                fiber.move(to: CGPoint(x: x, y: y))
                fiber.addLine(to: CGPoint(x: x + CGFloat(index % 3 + 1), y: y + 0.5))
                context.stroke(fiber, with: .color(.white.opacity(0.14)), lineWidth: 0.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PunchHole: Shape {
    let seed: Int

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for point in 0..<96 {
            let angle = Double(point) / 96 * .pi * 2
            let variation = 1 - Double((point * 13 + seed * 17) % 11) * 0.0025
            let position = CGPoint(
                x: rect.midX + cos(angle) * rect.width * 0.46 * variation,
                y: rect.midY + sin(angle) * rect.height * 0.46 * variation
            )
            if point == 0 { path.move(to: position) } else { path.addLine(to: position) }
        }
        path.closeSubpath()
        return path
    }
}

struct CardPressStyle: ButtonStyle {
    var allowsMotion = true
    @Environment(\.reduceCardMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion || !allowsMotion || !configuration.isPressed ? 1 : 0.98)
            .rotation3DEffect(
                .degrees(reduceMotion || !allowsMotion || !configuration.isPressed ? 0 : 3),
                axis: (x: 1, y: -0.3, z: 0), perspective: 0.4
            )
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(reduceMotion || !allowsMotion ? nil : .spring(response: 0.28, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct TicketShape: Shape {
    func path(in rect: CGRect) -> Path {
        let r: CGFloat = 14
        let notch = min(rect.height / 5, 12)
        var path = Path()
        path.move(to: CGPoint(x: r, y: 0))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: 0))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: r), control: CGPoint(x: rect.maxX, y: 0))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY - notch))
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.midY + notch),
            control1: CGPoint(x: rect.maxX - notch * 1.4, y: rect.midY - notch),
            control2: CGPoint(x: rect.maxX - notch * 1.4, y: rect.midY + notch)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: 0, y: rect.maxY - r), control: CGPoint(x: 0, y: rect.maxY))
        path.addLine(to: CGPoint(x: 0, y: rect.midY + notch))
        path.addCurve(
            to: CGPoint(x: 0, y: rect.midY - notch),
            control1: CGPoint(x: notch * 1.4, y: rect.midY + notch),
            control2: CGPoint(x: notch * 1.4, y: rect.midY - notch)
        )
        path.addLine(to: CGPoint(x: 0, y: r))
        path.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
        path.closeSubpath()
        return path
    }
}

struct Notice: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).symbolVariant(.fill).font(.title3).foregroundStyle(.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(.subheadline, design: .rounded).weight(.heavy)).foregroundStyle(.tint)
                Text(message).font(.footnote).foregroundStyle(Color.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .chunkySurface()
    }
}

struct PlaceMark: View {
    let place: Place
    var size: CGFloat = 24

    var body: some View {
        Text(place.initials)
        .font(.system(size: size * 0.55, weight: .semibold, design: .serif))
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Marks a card as the place its page zooms out of when opened, so the card seems to grow into the page.
private struct CardZoomSource: ViewModifier {
    let id: String
    @Environment(\.cardZoom) private var zoom

    func body(content: Content) -> some View {
        if let zoom {
            content.matchedTransitionSource(id: id, in: zoom) { $0.clipShape(RoundedRectangle(cornerRadius: 14)) }
        } else {
            content
        }
    }
}

extension View {
    func cardZoomSource(_ id: String) -> some View { modifier(CardZoomSource(id: id)) }
}

/// The app's "nothing here yet" screen, in place of the system's grey one (DESIGN.md: no stock grey islands): a
/// chunky icon badge that bobs now and then, a bold rounded title and a friendly line. Same arguments as
/// ContentUnavailableView, so it reads the same to VoiceOver and to UI tests.
struct PlayfulEmptyState: View {
    let title: String
    let systemImage: String
    var description: Text? = nil
    @Environment(\.appAccent) private var accent
    @Environment(\.reduceCardMotion) private var reduceMotion

    init(_ title: String, systemImage: String, description: Text? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage)
                .symbolVariant(.fill)
                .font(.system(size: 34, weight: .heavy))
                .foregroundStyle(accent.color)
                .symbolEffect(.bounce, options: .repeat(.periodic(delay: 2.5)), isActive: !reduceMotion)
                .frame(width: 84, height: 84)
                .background(accent.surfaceColor, in: Circle())
                .background(Color.ruleLip, in: Circle().offset(y: 4))
                .accessibilityHidden(true)
            Text(title)
                .font(.system(.title3, design: .rounded).weight(.heavy))
                .multilineTextAlignment(.center)
            if let description {
                description
                    .font(.system(.subheadline, design: .rounded).weight(.medium))
                    .foregroundStyle(Color.muted)
                    .multilineTextAlignment(.center)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
    }
}
