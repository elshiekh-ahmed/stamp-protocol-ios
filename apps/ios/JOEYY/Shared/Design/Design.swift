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

    // Dark mode is warm espresso, not blue-grey, so it sits with the coffee palette.
    static let paper = Color.adaptive(light: 0xFFFAF4, dark: 0x1C1511)
    static let surface = Color.adaptive(light: 0xFFFFFF, dark: 0x2A201A)
    static let muted = Color.adaptive(light: 0x5F625D, dark: 0xCDBFB2)
    static let rule = Color.adaptive(light: 0xEBE4DA, dark: 0x45372C)
    /// The thicker bottom edge of chunky panels and plain buttons.
    static let ruleLip = Color.adaptive(light: 0xDDD3C6, dark: 0x34291F)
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

    @Environment(\.dynamicTypeSize) private var typeSize

    private func content(chevron: Bool) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
        return layout {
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

/// A cafe's reward card, styled as a cream paper ticket: the cafe's artwork band, "REWARD CARD" with the reward and
/// "5 of 8", coffee-bean stamps with the date each was added, dashed empty slots, a FREE slot in the reward colour,
/// ticket notches with a tear line, and "Stamp 8 is on us". The cafe's colour shows in the artwork and the beans.
/// When a stamp lands it plays the punch moment (PunchMotion.swift); a full card celebrates.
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
    /// When each stamp was added (Membership.currentStampDates), shown under the beans.
    var stampDates: [Date] = []
    /// Shown as "No.02" on the artwork band.
    var cardNumber: Int? = nil
    @Environment(\.reduceCardMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(MerchantBrandingStore.self) private var branding
    /// The punch card owns the stamp and full-card vibrations (one owner per moment).
    @Environment(HapticsService.self) private var haptics: HapticsService?
    @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 40
    @State private var footerHeight: CGFloat = 52
    /// The slot just punched, and counters that replay the punch, the thunk and the full-card party.
    @State private var punched: Int?
    @State private var punchTrigger = 0
    @State private var celebrateTrigger = 0
    @State private var celebrating = false

    private var theme: MerchantTheme { themeOverride ?? branding.theme(for: place) }
    private var allowsMotion: Bool { !reduceMotion && theme.allowsMotion }
    private var requiredPunches: Int { target ?? place.requiredPunches }
    private var shape: TicketCardShape {
        TicketCardShape(cornerRadius: compact ? 16 : 22, notchFromBottom: compact ? nil : footerHeight)
    }
    /// The cream card stock. Paper doesn't invert: in dark mode it stays cream, just a little dimmer.
    private var face: Color { Color(hex: colorScheme == .dark ? 0xEDE4D3 : 0xFAF2E2) }
    private var faceEdge: Color { Color(hex: colorScheme == .dark ? 0xA8977B : 0xE2D3B8) }
    /// The cafe's colour, deep enough to read as ink on cream.
    private var bean: Color { Color(hex: theme.lightPaper).mix(with: .black, by: 0.32) }
    private var slotSize: CGFloat { compact ? 22 : min(diameter, 48) }
    /// Small print on the cream ticket (slot numbers, dates, labels): solid, at 5.9:1 on cream, never faded.
    static let smallInk = Color(hex: 0x6B5A4A)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !compact { artworkBand }
            VStack(alignment: .leading, spacing: compact ? 12 : 16) {
                if compact {
                    Text(title ?? place.name)
                        .font(.system(.headline, design: theme.fontDesign)).fontDesign(theme.fontDesign)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .lastTextBaseline, spacing: 12) {
                        heading
                        Spacer(minLength: 0)
                        count
                    }
                    VStack(alignment: .leading, spacing: 8) { heading; count }
                }
                slots
            }
            .padding(.horizontal, compact ? 16 : 20)
            .padding(.top, compact ? 16 : 16)
            .padding(.bottom, compact ? 16 : 18)
            if !compact { footer }
        }
        .foregroundStyle(Color(hex: 0x2B1D14))
        .environment(\.colorScheme, .light)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { face.overlay { PaperGrain(ink: Color(hex: 0x2B1D14), strength: 1.4).environment(\.colorScheme, .light) } }
        .clipShape(shape)
        .overlay { shape.stroke(Color(hex: 0x2B1D14).opacity(0.12), lineWidth: 1) }
        // The card's thickness, then a soft shadow, like a ticket lying on the table.
        .background { shape.fill(faceEdge).offset(y: 5) }
        .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 10)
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
                ConfettiBurst(trigger: celebrateTrigger, colors: [.reward, bean, .reward, .orange, .yellow, .pink])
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

    // MARK: Parts

    private var artworkBand: some View {
        Group {
            if themeOverride == nil {
                MerchantCover(place: place, canRetry: true)
            } else {
                MerchantArtwork(theme: theme)
            }
        }
        .frame(height: 118)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(alignment: .topTrailing) {
            if let cardNumber {
                Text(String(format: "No.%02d", cardNumber))
                    .font(.system(.caption, design: .rounded).weight(.black)).fontDesign(.rounded)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .overlay { Capsule().strokeBorder(.white, lineWidth: 1.5) }
                    .padding(10)
                    .accessibilityLabel("Card \(cardNumber)")
            }
        }
        .padding([.horizontal, .top], 10)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("REWARD CARD")
                .font(.system(.caption2, design: .rounded).weight(.heavy)).fontDesign(.rounded)
                .tracking(1.4)
                .foregroundStyle(Self.smallInk)
                .accessibilityHidden(true)
            Text(reward ?? place.rewardDescription)
                .font(.system(compact ? .subheadline : .title3, design: .rounded).weight(.heavy))
                .fontDesign(.rounded)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(rewardIdentifier)
        }
    }

    private var count: some View {
        HStack(alignment: .lastTextBaseline, spacing: 3) {
            Text("\(stamps)")
                .font(.system(compact ? .title3 : .title, design: .rounded).weight(.black)).fontDesign(.rounded)
                .contentTransition(.numericText(value: Double(stamps)))
                .animation(.snappy, value: stamps)
            Text("of \(requiredPunches)")
                .font(.system(.subheadline, design: .rounded).weight(.bold)).fontDesign(.rounded)
        }
        .monospacedDigit()
        .fixedSize()
        .accessibilityHidden(true)
    }

    private var slots: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns),
            spacing: compact ? 10 : 14
        ) {
            ForEach(0..<requiredPunches, id: \.self) { index in
                slot(index)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(stamps) of \(requiredPunches) stamps")
        .accessibilityValue(stamps == requiredPunches ? "Complete" : "Collecting")
        .accessibilityIdentifier("card.progress")
    }

    private func slot(_ index: Int) -> some View {
        let animatePunch = allowsMotion && !compact && index == punched
        let isReward = index == requiredPunches - 1
        return VStack(spacing: 4) {
            ZStack {
                if isReward {
                    if stamps >= requiredPunches {
                        Circle().fill(Color.reward)
                            // A ready reward glows softly.
                            .phaseAnimator([false, true]) { glow, on in
                                glow.shadow(color: Color.reward.opacity(allowsMotion && on ? 0.8 : 0.3), radius: on ? 10 : 3)
                            } animation: { _ in .easeInOut(duration: 1.1) }
                    } else {
                        Circle().strokeBorder(Color.reward, style: StrokeStyle(lineWidth: compact ? 1.5 : 2, dash: [3, 3]))
                    }
                    VStack(spacing: 0) {
                        Image(systemName: "cup.and.saucer.fill")
                            .font(.system(size: compact ? 8 : 13, weight: .bold))
                        if !compact {
                            Text("FREE").font(.system(size: 7, weight: .black, design: .rounded)).fontDesign(.rounded)
                        }
                    }
                    .foregroundStyle(stamps >= requiredPunches ? Color.onReward : Color.reward)
                } else if index < stamps {
                    CoffeeBean()
                        .fill(bean)
                        .overlay { CoffeeBeanCrease().stroke(face, style: StrokeStyle(lineWidth: compact ? 1.2 : 2.2, lineCap: .round)) }
                        .padding(compact ? 2 : 3)
                        .rotationEffect(.degrees(Double((index * 37) % 50) - 25))
                        .transition(.opacity)
                } else {
                    Circle().strokeBorder(bean.opacity(0.45), style: StrokeStyle(lineWidth: compact ? 1 : 1.5, dash: [3, 3]))
                    Text("\(index + 1)")
                        .font(.system(size: compact ? 9 : 13, weight: .heavy, design: .rounded)).fontDesign(.rounded)
                        .foregroundStyle(Self.smallInk)
                }
            }
            .frame(width: slotSize, height: slotSize)
            // The bean is inked just as the punch lands: it pops in, overshoots a little and settles.
            .keyframeAnimator(initialValue: 1.0, trigger: punchTrigger) { slot, scale in
                slot.scaleEffect(animatePunch ? scale : 1)
            } keyframes: { _ in
                MoveKeyframe(0.0)
                LinearKeyframe(0.0, duration: PunchTiming.impact)
                SpringKeyframe(1.35, duration: 0.1, spring: .snappy)
                SpringKeyframe(1.0, duration: 0.4, spring: .bouncy(extraBounce: 0.2))
            }
            .overlay {
                // Always in place (just invisible), so the animators already exist when the trigger
                // changes; one created at that moment would never see the change and stay still.
                if allowsMotion && !compact {
                    PunchBurst(trigger: punchTrigger, paper: bean, ink: bean)
                        .opacity(animatePunch ? 1 : 0)
                    PunchTool(ink: bean)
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
            if !compact && !typeSize.isAccessibilitySize {
                Text(dateLabel(index))
                    .font(.system(size: 8, weight: .heavy, design: .rounded)).fontDesign(.rounded)
                    .tracking(0.4)
                    .foregroundStyle(Self.smallInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .zIndex(animatePunch ? 1 : 0)
        .accessibilityHidden(true)
    }

    private var footer: some View {
        let offer = Label(stamps >= requiredPunches ? "Your free \((reward ?? place.rewardDescription).lowercased()) is ready"
                          : "Stamp \(requiredPunches) is on us", systemImage: "cup.and.saucer.fill")
            .font(.system(.footnote, design: .rounded).weight(.heavy)).fontDesign(.rounded)
            .fixedSize(horizontal: false, vertical: true)
        let town = Text(city)
            .font(.system(.caption, design: .rounded).weight(.heavy)).fontDesign(.rounded)
            .tracking(1)
            .foregroundStyle(Self.smallInk)
            .fixedSize(horizontal: false, vertical: true)
        return Group {
            // Side by side, or stacked when large text can't fit both on one line.
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) { offer; if !city.isEmpty { town } }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 10) { offer; Spacer(minLength: 8); if !city.isEmpty { town } }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
            Line().stroke(Color(hex: 0x2B1D14).opacity(0.3), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .frame(height: 1)
                .padding(.horizontal, 16)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
    }

    // MARK: Helpers

    private var city: String {
        let first = place.neighborhood.split(separator: "/").first.map(String.init) ?? place.neighborhood
        return first.trimmingCharacters(in: .whitespaces).uppercased()
    }

    private func dateLabel(_ index: Int) -> String {
        guard index < stamps, index < stampDates.count, index != requiredPunches - 1 else {
            return index == requiredPunches - 1 && stamps >= requiredPunches ? "READY" : " "
        }
        return stampDates[index].formatted(.dateTime.month(.abbreviated).day()).uppercased()
    }

    private var columns: Int {
        if typeSize.isAccessibilitySize { return 3 }
        if compact { return min(requiredPunches, 6) }
        return requiredPunches <= 6 ? requiredPunches : (requiredPunches + 1) / 2
    }
}

/// A card shape with rounded corners and, optionally, a ticket notch on each side above the footer.
struct TicketCardShape: Shape {
    var cornerRadius: CGFloat
    /// Distance from the bottom edge to the notches' centre; nil for no notches.
    var notchFromBottom: CGFloat?
    var notchRadius: CGFloat = 9

    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: cornerRadius)
        if let notchFromBottom {
            let y = rect.maxY - notchFromBottom
            path = path.subtracting(Path(ellipseIn: CGRect(x: rect.minX - notchRadius, y: y - notchRadius,
                                                         width: notchRadius * 2, height: notchRadius * 2)))
            path = path.subtracting(Path(ellipseIn: CGRect(x: rect.maxX - notchRadius, y: y - notchRadius,
                                                         width: notchRadius * 2, height: notchRadius * 2)))
        }
        return path
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: rect.minX, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
    }
}

/// A coffee bean: a plump oval.
struct CoffeeBean: Shape {
    func path(in rect: CGRect) -> Path {
        Path(ellipseIn: rect.insetBy(dx: rect.width * 0.14, dy: 0))
    }
}

/// The S-shaped crease down the middle of a coffee bean.
struct CoffeeBeanCrease: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.12))
        path.addCurve(
            to: CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.12),
            control1: CGPoint(x: rect.midX + rect.width * 0.2, y: rect.minY + rect.height * 0.4),
            control2: CGPoint(x: rect.midX - rect.width * 0.2, y: rect.maxY - rect.height * 0.4)
        )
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
    let cornerRadius: CGFloat
    @Environment(\.cardZoom) private var zoom

    func body(content: Content) -> some View {
        if let zoom {
            content.matchedTransitionSource(id: id, in: zoom) { $0.clipShape(RoundedRectangle(cornerRadius: cornerRadius)) }
        } else {
            content
        }
    }
}

extension View {
    func cardZoomSource(_ id: String, cornerRadius: CGFloat = 14) -> some View {
        modifier(CardZoomSource(id: id, cornerRadius: cornerRadius))
    }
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

/// The main action on a cafe's colourful page: a cream pill with bold espresso text that presses down onto a darker
/// lip, like the card it sits under.
struct PosterButton: ButtonStyle {
    /// Teal, for claiming a reward (DESIGN.md: teal means you've earned something).
    var reward = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled
        let fill = reward ? Color.reward : Color.adaptive(light: 0xFAF2E2, dark: 0xEDE4D3)
        let lip = reward ? Color.reward.mix(with: .black, by: 0.3) : Color.adaptive(light: 0xCDB894, dark: 0xA8977B)
        configuration.label
            .font(.system(.headline, design: .rounded).weight(.black)).fontDesign(.rounded)
            .textCase(nil)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(reward ? Color.onReward : Color(hex: 0x2B1D14))
            .opacity(isEnabled ? 1 : 0.5)
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, minHeight: 24)
            .background(fill, in: Capsule())
            .offset(y: pressed ? 5 : 0)
            .background(lip, in: Capsule().offset(y: 5))
            .padding(.bottom, 5)
            .animation(Chunky.press, value: pressed)
            .sensoryFeedback(.impact(flexibility: .soft), trigger: pressed) { _, now in now && Haptic.on }
    }
}
