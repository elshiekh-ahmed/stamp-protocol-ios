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
                    JustUsedBanner()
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
        return count == 1 ? "\(reward), use it" : "\(reward), use one of \(count)"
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
            Label(count == 1 ? "Use it" : "Use one of \(count)", systemImage: "gift.fill")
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
                    // A fresh screen for each ticket, so one's scan or problem never shows on the next.
                    CouponDetailView(couponID: redemption.id).id(redemption.id)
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
