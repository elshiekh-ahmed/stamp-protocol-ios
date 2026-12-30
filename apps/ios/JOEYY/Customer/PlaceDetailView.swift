import SwiftUI
import UIKit

struct PlaceDetailView: View {
    let place: Place
    /// Set when the place was found on the server, so its card can be added.
    var published: PublishedPlace? = nil
    @Environment(LoyaltyStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.reduceCardMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(HapticsService.self) private var haptics: HapticsService?
    @State private var celebrating: ClaimedReward?
    @State private var lastClaimed: UUID?
    @State private var sheet: DetailSheet?
    @State private var confirmingRedemption = false
    @State private var confirmingArchive = false
    @State private var feedback: String?
    @State private var failure: String?

    private var membership: Membership? { store.membership(for: place) }
    private var stamps: Int { membership?.stamps ?? 0 }
    private var active: Bool { membership?.archived == false }
    private var complete: Bool { stamps == place.requiredPunches }
    private var theme: MerchantTheme { branding.theme(for: place) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                posterHero
                loyaltySection
                if !place.address.isEmpty {
                    Text(place.address.uppercased())
                    .font(.system(.caption, design: .rounded).weight(.heavy)).fontDesign(.rounded)
                    .tracking(1.2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(theme.ink.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .fixedSize(horizontal: false, vertical: true)
                }

                if let feedback {
                    Label(feedback, systemImage: "checkmark.circle")
                        .font(.footnote).foregroundStyle(.tint)
                        .accessibilityIdentifier("detail.feedback")
                }

                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(place.address)
                        if let url = URL(string: place.website) {
                            Link("Business website", destination: url)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Client ID").font(.caption).foregroundStyle(.tint)
                            Text(place.clientID)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                                .accessibilityIdentifier("detail.clientID")
                            Button("Copy client ID", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = place.clientID
                                feedback = "Client ID copied."
                            }
                            .frame(minHeight: 44)
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
                    .padding(.top, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Place details").font(.subheadline.weight(.medium))
                }
                .padding(20)
                .modifier(SurfacePanel())

                if let membership {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(membership.events.prefix(3)) { HistoryRow(event: $0) }
                            if membership.events.count > 3 {
                                Button("See all activity") { sheet = .history }
                                    .font(.subheadline).frame(minHeight: 44)
                            }
                        }
                        .padding(.top, 16)
                    } label: {
                        Text("Activity").font(.subheadline.weight(.medium))
                    }
                    .padding(20)
                    .modifier(SurfacePanel())
                }
            }
            .padding(24)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        // The whole page on a pale sheet of the cafe's colour; plain dark paper at night.
        .background { (colorScheme == .dark ? Color.paper : theme.tint).overlay { PaperGrain(strength: 0.6) }.ignoresSafeArea() }
        .appNavigationTitle("")
        .tint(theme.ink)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarVisibility(.visible, for: .navigationBar)
        .toolbar {
            if active {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Card options", systemImage: "ellipsis") {
                        Button(membership?.isFavorite == true ? "Remove favorite" : "Favorite", systemImage: "star") {
                            do { try store.setFavorite(membership?.isFavorite != true, for: place) }
                            catch { failure = error.localizedDescription }
                        }
                        Button("Groups", systemImage: "folder") { sheet = .groups }
                        Button("Preview branding", systemImage: "photo") { sheet = .branding }
                        #if JOEYY_DEV
                        if !place.isLive {
                        Button("Queue demo stamp", systemImage: "clock.badge.plus") {
                            do {
                                try store.enqueueStamp(to: place, id: UUID())
                                feedback = "Stamp received."
                            } catch { failure = error.localizedDescription }
                        }
                        .accessibilityIdentifier("detail.queueStamp")
                        }
                        #endif
                        Button("Move to Memories", systemImage: "tray.and.arrow.down") { confirmingArchive = true }
                    }
                    .buttonStyle(UtilityButton())
                    .accessibilityLabel("Card options")
                }
            }
        }
        .fullScreenCover(item: $celebrating, onDismiss: {
            if let claimed = lastClaimed { sheet = .coupon(claimed) }
        }) { claimed in
            RewardCelebration(reward: place.rewardDescription, place: place.name) {
                lastClaimed = claimed.id
                celebrating = nil
            }
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .branding:
                BrandingPreviewView(place: place)
            case .groups:
                GroupMembershipView(place: place)
            case .history:
                NavigationStack {
                    List(membership?.events ?? []) { event in
                        HistoryRow(event: event).listRowBackground(Color.surface)
                    }
                    .scrollContentBackground(.hidden)
                    .background { AppBackground() }
                    .appNavigationTitle("Activity")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { sheet = nil }
                        }
                    }

                }
            case .coupon(let id):
                NavigationStack {
                    CouponDetailView(couponID: id, inSheet: true)
                }
            }
        }
        .alert("Claim \(place.rewardDescription)?", isPresented: $confirmingRedemption) {
            Button("Claim reward") {
                do {
                    let coupon = try store.claimReward(at: place)
                    // The big moment first; the ticket follows when they tap through.
                    celebrating = ClaimedReward(id: coupon.id)
                } catch {
                    failure = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Save the ticket in Rewards and start your next card.")
        }
        .confirmationDialog("Move this card to Memories?", isPresented: $confirmingArchive, titleVisibility: .visible) {
            Button("Move to Memories") {
                store.setArchived(true, for: place)
                dismiss()
            }
        } message: {
            Text("Keep this card's current punches in Memories. Available rewards stay usable.")
        }
        .alert("Unable to update card", isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private var tapToStamp: some View {
        Label("Tap your phone on the JOEYY stand at the counter to collect a stamp.", systemImage: "wave.3.right")
            .font(.system(.subheadline, design: .rounded).weight(.bold))
            .foregroundStyle(theme.ink)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("detail.tapToStamp")
    }

    /// The cafe's name, its cut paper growing with every stamp, and the card itself.
    private var posterHero: some View {
        VStack(alignment: .leading, spacing: 18) {
            if theme.drawnLook == .bigName && branding.coverURL(for: place) == nil {
                // The name is the picture.
                CardNameplate(name: place.name, detail: place.printedLocation, theme: theme, size: 29)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("detail.cover")
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
                    .background { CafeArt(place: place, stamps: stamps) }
                    .cutCard(cornerRadius: PaperCard.cornerRadius)
                    .cardShadow()
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(place.name)
                        .font(.system(.largeTitle, design: theme.fontDesign).weight(.black)).fontDesign(theme.fontDesign)
                        .tracking(-0.5)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("detail.cover")
                    if !place.neighborhood.isEmpty {
                        Text(place.printedLocation).font(.system(.subheadline, design: .rounded).weight(.bold))
                    }
                }
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                // The layers go up with the stamps, so a card that isn't added yet shows the finished picture.
                CafeArt(place: place, stamps: membership == nil ? place.requiredPunches : stamps)
                    .frame(height: 170)
                    .cutCard(cornerRadius: PaperCard.cornerRadius)
                    .cardShadow()
            }
            PunchCard(place: place, stamps: stamps, stampDates: membership?.currentStampDates ?? [], showsArt: false)
                .zIndex(1)
        }
    }

    private var loyaltySection: some View {
        VStack(alignment: .leading, spacing: 18) {
            if active {
                if let membership {
                    if !membership.pendingStamps.isEmpty {
                        Label(
                            "\(membership.pendingStamps.count) \(membership.pendingStamps.count == 1 ? "stamp" : "stamps") queued",
                            systemImage: "clock"
                        )
                        .font(.subheadline)
                        .accessibilityIdentifier("detail.pendingStamps")
                    }
                    // Newest first, so the last one has waited longest: that's the ticket to use next.
                    let available = membership.coupons.filter { $0.usedAt == nil }
                    if let next = available.last, !(place.isLive && complete) {
                        RewardBanner(
                            symbol: "gift.fill",
                            // On a full card, tell these apart from the new reward still to claim below.
                            title: "\(available.count) \(complete ? "earlier " : "")\(available.count == 1 ? "reward" : "rewards") ready",
                            detail: "Show ticket",
                            identifier: "detail.availableRewards"
                        ) { sheet = .coupon(next.id) }
                    }
                }
                if complete, place.isLive {
                    // A real cafe's full card already has its ticket: nothing to claim first.
                    if let next = membership?.coupons.last(where: { $0.usedAt == nil }) {
                        Button("Use your reward", systemImage: "gift.fill") { sheet = .coupon(next.id) }
                            .buttonStyle(PosterButton(reward: true))
                            .accessibilityIdentifier("detail.useReward")
                    }
                } else if complete {
                    Button("Claim reward", systemImage: "gift.fill") { confirmingRedemption = true }
                        .buttonStyle(PosterButton(reward: true))
                        .accessibilityIdentifier("detail.claim")
                } else {
                    #if JOEYY_DEV
                    if place.isLive {
                        tapToStamp
                    } else {
                    Button("Add demo stamp") {
                        do {
                            try withAnimation(reduceMotion || !theme.allowsMotion ? nil : .spring(response: 0.25, dampingFraction: 0.8)) {
                                try store.addStamp(to: place)
                            }
                        } catch { failure = error.localizedDescription }
                    }
                    .buttonStyle(PosterButton())
                    .accessibilityIdentifier("detail.simulateVisit")
                    }
                    #else
                    // Stamps come only from tapping the cafe's JOEYY stand (the Tap tab), never from a button.
                    tapToStamp
                    #endif
                }
            } else {
                Button(membership == nil ? "Add card" : "Restore card") {
                    if let published { store.join(published) } else { store.join(place) }
                    haptics?.fire(.cardAdded)
                }
                    .buttonStyle(PosterButton())
                    .accessibilityIdentifier("detail.join")
            }
        }
    }
}

private enum DetailSheet: Identifiable {
    case history, branding, groups
    case coupon(UUID)

    var id: String {
        switch self {
        case .branding: "branding"
        case .groups: "groups"
        case .history: "history"
        case .coupon(let id): "coupon.\(id.uuidString)"
        }
    }
}

struct HistoryRow: View {
    let event: VisitEvent
    @Environment(\.appAccent) private var accent

    private var title: String {
        switch event.kind {
        case .joined: "Program joined"
        case .stamp: "Stamp collected"
        case .reward: event.rewardTitle ?? "Reward redeemed"
        }
    }

    private var change: String {
        switch event.kind {
        case .joined: "Joined"
        case .stamp: "+1"
        case .reward: event.stampCost.map { "-\($0)" } ?? "Used"
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: event.kind == .reward ? "gift" : event.kind == .joined ? "plus.circle" : "checkmark.seal")
                .foregroundStyle(.tint).frame(width: 25)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline)
                Text(event.date, format: .dateTime.month(.abbreviated).day().year())
                    .font(.footnote.weight(.medium)).foregroundStyle(Color.primary)
            }
            Spacer()
            Text(change).font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(accent.color)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// A reward just claimed, shown in the celebration before its ticket.
private struct ClaimedReward: Identifiable {
    let id: UUID
}
