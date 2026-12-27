import SwiftUI

/// The Rewards tab: every reward you can use, each with its ticket one press away. Used ones are a page further in.
struct RedeemedView: View {
    @Environment(LoyaltyStore.self) private var store

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    let ready = store.redemptions.filter(\.isAvailable).count
                    VStack(alignment: .leading, spacing: 6) {
                        PageTitle(text: "Rewards")
                        if ready > 0 {
                            Text("\(ready) ready to use")
                                .font(.system(.headline, design: .rounded).weight(.bold))
                                .contentTransition(.numericText())
                                .accessibilityIdentifier("redeemed.summary")
                        }
                    }
                    CardHistoryCollection(collection: .available)
                    if store.redemptions.contains(where: { $0.coupon?.usedAt != nil }) {
                        NavigationLink {
                            UsedRewardsView()
                        } label: {
                            HStack(spacing: 6) {
                                Text("Used rewards")
                                Image(systemName: "chevron.right").font(.caption.weight(.black))
                            }
                            .font(.system(.headline, design: .rounded).weight(.heavy))
                            .foregroundStyle(.tint)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("redeemed.used")
                    }
                }
                .padding(20)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .background { AppBackground() }
            .toolbarVisibility(.hidden, for: .navigationBar)
        }
    }
}

private struct UsedRewardsView: View {
    var body: some View {
        ScrollView {
            CardHistoryCollection(collection: .used)
                .padding(20)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
        }
        .background { AppBackground() }
        .appNavigationTitle("Used rewards")
        .toolbar(.visible, for: .navigationBar)
    }
}

struct CardHistoryCollection: View {
    enum Kind: Hashable {
        case memories, available, used
    }

    let collection: Kind
    @Environment(LoyaltyStore.self) private var store
    @Environment(MerchantBrandingStore.self) private var branding
    @State private var query = ""
    @State private var page = 0
    @State private var failure: String?

    private var included: [CardMemory] {
        store.memories.filter {
            switch collection {
            case .memories: true
            case .available: $0.redemption?.isAvailable == true
            case .used: $0.redemption?.coupon?.usedAt != nil
            }
        }
    }

    private var entries: [CardMemory] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return included.filter {
            $0.place.matchesCollectionSearch(query) || $0.reward.localizedCaseInsensitiveContains(query)
        }
    }

    /// A handful of rewards fits on one screen, so searching them only gets in the way.
    private var searchable: Bool { collection == .memories || included.count > 6 }

    private var places: [Place] {
        var seen: Set<String> = []
        let places = entries.compactMap { seen.insert($0.place.id).inserted ? $0.place : nil }
        return collection == .memories ? places : store.ordered(places, in: .redeemed)
    }

    private var prefix: String { collection == .memories ? "memory" : "coupon" }
    private var cardDropHandler: ((CardOrderTransfer, Int) -> Bool)? {
        guard collection != .memories else { return nil }
        return { moveToPage($0, $1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if searchable {
                CollectionSearchField(prompt: "Find a cafe", query: $query, identifier: "\(prefix).query")
            }
            if places.isEmpty {
                PlayfulEmptyState(
                    query.isEmpty ? emptyTitle : "No matching cards",
                    systemImage: collection == .memories ? "rectangle.stack" : "gift",
                    description: query.isEmpty && collection == .available
                        ? Text("Fill a card and your reward shows up here.") : nil
                )
            }
            // Every place in one list; no pages of three.
            ForEach(places) { place in
                let cards = entries.filter { $0.place == place }
                if let first = cards.first {
                    NavigationLink {
                        CardHistoryStack(place: place, cards: cards)
                    } label: {
                        cover(first, count: cards.count)
                            .accessibilityElement(children: .ignore)
                            .accessibilityHidden(true)
                    }
                    .buttonStyle(CardPressStyle(allowsMotion: branding.theme(for: place).allowsMotion))
                    .accessibilityLabel(label(first, count: cards.count))
                    .accessibilityValue(summary(first))
                    .accessibilityIdentifier("\(prefix).\(place.id).stack")
                    .modifier(CardOrderModifier(placeID: place.id, places: places, collection: .redeemed,
                                                enabled: collection != .memories))
                }
            }
        }
        .onChange(of: query) { page = 0 }
        .alert("Couldn't reorder cards", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    @ViewBuilder private func cover(_ memory: CardMemory, count: Int) -> some View {
        switch collection {
        case .memories: MemoryStackCover(memory: memory, count: count)
        case .available: ReadyRewardCard(memory: memory, count: count)
        case .used: UsedRewardRow(memory: memory, count: count)
        }
    }

    private func label(_ memory: CardMemory, count: Int) -> String {
        if collection == .memories { return "\(memory.place.name), \(count) \(count == 1 ? "card" : "cards")" }
        let reward = "\(memory.reward.asFreeReward), \(memory.place.name)"
        return count == 1 ? "\(reward), show ticket" : "\(reward), \(count) tickets"
    }

    private func moveToPage(_ item: CardOrderTransfer, _ destination: Int) -> Bool {
        let window = CollectionWindow(count: places.count, page: destination, size: 3)
        guard destination == window.index, item.collection == CardOrderCollection.redeemed.key,
              places.contains(where: { $0.id == item.placeID }),
              let target = places[window.range].first else { return false }
        do {
            try store.moveCard(item.placeID, to: target.id, in: .redeemed)
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }

    private func summary(_ memory: CardMemory) -> String {
        if collection == .available { return "Ready to use" }
        if let usedAt = memory.redemption?.coupon?.usedAt, collection == .used { return usedAt.usedLine }
        guard let stamps = memory.stamps, let target = memory.target else { return memory.status }
        return "\(memory.status), \(stamps) of \(target) punches"
    }

    private var emptyTitle: String {
        switch collection {
        case .memories: "No memories yet"
        case .available: "No rewards ready yet"
        case .used: "No used rewards yet"
        }
    }
}

extension Date {
    /// "Used Dec 26 at 5:30 PM", so staff and customers can tell when a ticket was spent.
    var usedLine: String {
        "Used \(formatted(.dateTime.month(.abbreviated).day())) at \(formatted(.dateTime.hour().minute()))"
    }
}

/// A reward you can use now: what it is, where, and one big button to its ticket. The whole card is the button.
private struct ReadyRewardCard: View {
    let memory: CardMemory
    let count: Int
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = branding.theme(for: memory.place)
        let shape = RoundedRectangle(cornerRadius: 24)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
        VStack(alignment: .leading, spacing: 14) {
            layout {
                MerchantCover(place: memory.place, canRetry: false)
                    .frame(width: 96, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 4) {
                    Text(memory.reward.asFreeReward)
                        .font(.system(.title2, design: .rounded).weight(.black))
                    Text(memory.place.name)
                        .font(.system(.body, design: .rounded).weight(.bold))
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Label(count == 1 ? "Show ticket" : "Show \(count) tickets", systemImage: "gift.fill")
                .font(.system(.headline, design: .rounded).weight(.black))
                .foregroundStyle(Color.onReward)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
                .background(Color.reward, in: Capsule())
                .background(Color.reward.mix(with: .black, by: 0.3), in: Capsule().offset(y: 5))
                .padding(.bottom, 5)
        }
        .fontDesign(.rounded)
        .foregroundStyle(theme.ink)
        .padding(14)
        .background { theme.paper.overlay { PaperGrain(ink: theme.ink) } }
        .clipShape(shape)
        .background(theme.paperEdge, in: shape.offset(y: 5))
        .padding(.bottom, 5)
        .contentShape(shape)
    }
}

/// A reward already spent: quiet, with when it was used and no button.
private struct UsedRewardRow: View {
    let memory: CardMemory
    let count: Int
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            MerchantCover(place: memory.place, canRetry: false)
                .frame(width: 68, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(memory.reward.asFreeReward).font(.system(.headline, design: .rounded).weight(.heavy))
                Text(memory.place.name).font(.system(.subheadline, design: .rounded).weight(.semibold))
                if let usedAt = memory.redemption?.coupon?.usedAt {
                    Text(count == 1 ? usedAt.usedLine : "\(count) used, last \(usedAt.formatted(.dateTime.month(.abbreviated).day()))")
                        .font(.system(.footnote, design: .rounded).weight(.medium))
                        .foregroundStyle(Color.muted)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.footnote.weight(.black)).foregroundStyle(Color.muted)
        }
        .foregroundStyle(Color.espresso)
        .padding(14)
        .chunkySurface()
    }
}

private struct MemoryStackCover: View {
    let memory: CardMemory
    let count: Int
    @Environment(MerchantBrandingStore.self) private var branding

    var body: some View {
        let theme = branding.theme(for: memory.place)
        let isTicket = memory.redemption?.coupon != nil
        let stock = isTicket
            ? AnyShape(TicketShape())
            : AnyShape(RoundedRectangle(cornerRadius: 16))
        let name = Text(memory.place.name)
            .font(.system(.headline, design: theme.fontDesign)).fontDesign(theme.fontDesign)
        let countLabel = Label("\(count)", systemImage: "rectangle.stack")
            .font(.subheadline.monospacedDigit())
            .fixedSize(horizontal: true, vertical: false)
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    if isTicket {
                        PlaceMark(place: memory.place, size: 30)
                            .accessibilityHidden(true)
                    }
                    name.fixedSize()
                    Spacer(minLength: 0)
                    countLabel
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 12) {
                        if isTicket {
                            PlaceMark(place: memory.place, size: 30)
                                .accessibilityHidden(true)
                        }
                        name
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    countLabel
                }
            }
            if memory.redemption?.isAvailable == true {
                Label("Ready to claim", systemImage: "gift.fill")
                    .font(.system(.caption, design: .rounded).weight(.heavy)).fontDesign(.rounded)
                    .foregroundStyle(Color.onReward)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.reward, in: Capsule())
                    .accessibilityHidden(true)
            }
            if let stamps = memory.stamps, let target = memory.target {
                PunchCard(place: memory.place, stamps: stamps, compact: true,
                          title: memory.status, reward: memory.reward, target: target)
            } else {
                Text(memory.status).font(.subheadline)
                Text(memory.reward).font(.subheadline)
            }
        }
        .foregroundStyle(theme.ink)
        .padding(18)
        .background {
            stock.fill(theme.paper)
                .shadow(color: .black.opacity(isTicket ? 0.12 : 0), radius: 6, x: 0, y: 4)
        }
        .overlay(stock.stroke(theme.ink.opacity(0.2)))
        .background {
            if count > 1 {
                stock
                    .fill(theme.paper)
                    .overlay(stock.stroke(theme.ink.opacity(0.2)))
                    .padding(.horizontal, 6)
                    .offset(y: -7)
            }
        }
        .padding(.top, count > 1 ? 7 : 0)
    }
}

private struct CardHistoryStack: View {
    let place: Place
    @State private var ids: [UUID]
    @State private var page = 0
    @State private var failure: String?
    @Environment(LoyaltyStore.self) private var store
    @Environment(MerchantBrandingStore.self) private var branding

    init(place: Place, cards: [CardMemory]) {
        self.place = place
        _ids = State(initialValue: cards.map(\.id))
    }

    private var cards: [CardMemory] {
        let memories = Dictionary(uniqueKeysWithValues: store.memories.map { ($0.id, $0) })
        return ids.compactMap { memories[$0] }
    }

    var body: some View {
        let window = CollectionWindow(count: cards.count, page: page, size: 1)
        let isTicket = cards[window.range].first?.redemption?.coupon != nil
        Group {
            if let memory = cards[window.range].first {
                if let redemption = memory.redemption, redemption.coupon != nil {
                    CouponDetailView(couponID: redemption.id)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            Eyebrow(text: memory.status)
                            if let stamps = memory.stamps, let target = memory.target {
                                PunchCard(place: place, stamps: stamps,
                                          reward: memory.reward, target: target)
                            } else {
                                Text(memory.reward).font(.title2)
                                Text("The original punch count was not recorded.")
                                    .font(.subheadline).foregroundStyle(Color.muted)
                            }
                            if let date = memory.savedAt {
                                Text(date, format: .dateTime.month(.abbreviated).day().year())
                                    .font(.subheadline).foregroundStyle(Color.muted)
                            }
                            if store.membership(for: place)?.archived == true,
                               store.membership(for: place)?.savedCards.first?.id == memory.id {
                                Button("Return to Home") {
                                    store.join(place)
                                    failure = store.storageError
                                }
                                .buttonStyle(PrimaryButton())
                                .accessibilityIdentifier("memory.restore")
                            }
                        }
                        .padding(24)
                        .frame(maxWidth: 620)
                        .frame(maxWidth: .infinity)
                    }
                    .background { AppBackground() }
                }
            } else {
                PlayfulEmptyState("Card not found", systemImage: "rectangle.stack")
            }
        }
        .safeAreaInset(edge: .top) {
            if cards.count > 1 {
                CollectionPager(page: $page, count: cards.count, size: 1, identifier: "history")
                    .padding(.horizontal, 24)
                    .foregroundStyle(isTicket ? branding.theme(for: place).ink : Color.espresso)
                    .background(isTicket ? branding.theme(for: place).paper : Color.paper)
            }
        }
        .appNavigationTitle(isTicket ? "" : place.name)
        .toolbar(.visible, for: .navigationBar)
        .alert("Couldn't return card", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }
}

/// The ticket staff look at. Opening it spends nothing; only "Mark as used" does, and it asks first.
struct CouponDetailView: View {
    let couponID: UUID
    @Environment(LoyaltyStore.self) private var store
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(HapticsService.self) private var haptics: HapticsService?
    @Environment(\.reduceCardMotion) private var reduceMotion
    @State private var confirmingUse = false
    @State private var justUsed = false
    @State private var failure: String?
    @State private var stubHeight: CGFloat = 56

    private var redemption: Redemption? { store.redemptions.first { $0.id == couponID } }
    private var theme: MerchantTheme? { redemption.map { branding.theme(for: $0.place) } }
    private var reward: String { redemption?.event.rewardTitle ?? "Reward" }

    var body: some View {
        ScrollView {
            if let entry = redemption, let coupon = entry.coupon, let theme {
                VStack(spacing: 24) {
                    Text(coupon.usedAt == nil ? "Show this to staff first" : justUsed ? "Enjoy!" : "Already used")
                        .font(.system(.title, design: .rounded).weight(.black))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    ticket(entry, usedAt: coupon.usedAt)
                    if coupon.usedAt == nil {
                        VStack(spacing: 12) {
                            Button("Mark as used", systemImage: "checkmark") { confirmingUse = true }
                                .buttonStyle(PosterButton(reward: true))
                                .accessibilityIdentifier("coupon.use")
                            Text("We'll ask once more before it's used up.")
                                .font(.system(.subheadline, design: .rounded).weight(.bold))
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .foregroundStyle(theme.ink)
                .padding(24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            } else {
                PlayfulEmptyState("Ticket not found", systemImage: "ticket")
            }
        }
        .background {
            if let theme {
                theme.paper.overlay { PaperGrain(ink: theme.ink) }.ignoresSafeArea()
            } else {
                AppBackground()
            }
        }
        .appNavigationTitle("")
        .tint(theme?.ink)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(.visible, for: .navigationBar)
        // Nothing else to press while a queue waits: the ticket has the whole screen.
        .toolbarVisibility(.hidden, for: .tabBar)
        .alert("Use your \(reward.asFreeReward.lowercasedFirst)?", isPresented: $confirmingUse) {
            Button("Mark as used") {
                do {
                    try withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.28, dampingFraction: 0.55)) {
                        try store.useCoupon(couponID)
                        justUsed = true
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(reduceMotion ? 0 : 0.14))
                        haptics?.fire(.rewardUsed)
                    }
                } catch {
                    failure = error.localizedDescription
                }
            }
            Button("Not yet", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
        .alert("Couldn't use this ticket", isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    /// Cream card stock, like the stamp cards: it stays cream in dark mode, because paper doesn't invert.
    private func ticket(_ entry: Redemption, usedAt: Date?) -> some View {
        let ink = Color(hex: 0x2B1D14)
        let shape = TicketCardShape(cornerRadius: 24, notchFromBottom: stubHeight)
        return VStack(spacing: 0) {
            MerchantCover(place: entry.place, canRetry: false)
                .frame(height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding([.horizontal, .top], 12)
            VStack(spacing: 8) {
                if reward.asFreeReward != reward {
                    Label("Free", systemImage: "gift.fill")
                        .font(.system(.headline, design: .rounded).weight(.black))
                        .foregroundStyle(usedAt == nil ? Color.onReward : .white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(usedAt == nil ? Color.reward : Color(hex: 0x6B5A4A), in: Capsule())
                }
                // Big enough to read across the counter. It stops growing before a word would have to split.
                Text(reward)
                    .font(.system(size: 46, weight: .black, design: .rounded))
                    .minimumScaleFactor(0.5)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("coupon.title")
                Text(entry.place.name)
                    .font(.system(.headline, design: .rounded).weight(.bold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            Text(usedAt?.usedLine ?? "Works once. Not used yet.")
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("coupon.status")
                .padding(18)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .top) {
                    Line().stroke(ink.opacity(0.3), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                        .frame(height: 2)
                        .padding(.horizontal, 18)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stubHeight = $0 }
        }
        .fontDesign(.rounded)
        .foregroundStyle(ink)
        .environment(\.colorScheme, .light)
        .background { Color(hex: 0xFAF2E2).overlay { PaperGrain(ink: ink, strength: 1.4).environment(\.colorScheme, .light) } }
        .clipShape(shape)
        .background { shape.fill(Color(hex: 0xE2D3B8)).offset(y: 5) }
        .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 10)
        // A rubber stamp slams onto a used ticket, over the picture so the words stay readable.
        .overlay(alignment: .top) {
            if usedAt != nil {
                UsedStamp(ink: ink)
                    .padding(.top, 36)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .scale(scale: 2.6).combined(with: .opacity),
                        removal: .opacity
                    ))
            }
        }
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: 0, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
    }
}

/// The "USED" rubber stamp on a ticket: a tilted, double-ruled box in the cafe's ink, a little rough like real ink.
private struct UsedStamp: View {
    let ink: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill").font(.title.weight(.black))
            Text("USED").font(.system(size: 40, weight: .black, design: .rounded)).tracking(4)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(lineWidth: 5) }
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(lineWidth: 1.5).padding(8) }
        .foregroundStyle(ink)
        .background(Color(hex: 0xFAF2E2), in: RoundedRectangle(cornerRadius: 12))
        .rotationEffect(.degrees(-14))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
