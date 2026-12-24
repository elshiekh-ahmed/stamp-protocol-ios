import SwiftUI
import UIKit

struct PlaceDetailView: View {
    let place: Place
    @Environment(LoyaltyStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.reduceCardMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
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
        // The whole page in the cafe's colour, on the same card stock as its card.
        .background { theme.paper.overlay { PaperGrain(ink: theme.ink) }.ignoresSafeArea() }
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
                    CouponDetailView(couponID: id)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { sheet = nil }
                            }
                        }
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
            Text("Save the ticket in Redeemed and start your next card.")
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

    /// The cafe's name as a poster, split above and below its card. The card never covers the words.
    private var posterHero: some View {
        let words = place.name.split(separator: " ").map(String.init)
        let cut = max(1, words.count / 2)
        let top = words.prefix(cut).joined(separator: " ")
        let bottom = words.dropFirst(cut).joined(separator: " ")
        return VStack(spacing: 0) {
            posterWord(top)
                .padding(.bottom, 6)
                .accessibilityLabel(place.name)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("detail.cover")
            PunchCard(place: place, stamps: stamps, stampDates: membership?.currentStampDates ?? [])
                .padding(.horizontal, 6)
                .zIndex(1)
            if !bottom.isEmpty {
                posterWord(bottom)
                    .padding(.top, 10)
                    .accessibilityHidden(true)
            }
        }
        .padding(.top, 8)
    }

    private func posterWord(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 78, weight: .black, design: .rounded)).fontDesign(.rounded)
            .tracking(-1)
            .lineLimit(1)
            .minimumScaleFactor(0.3)
            .foregroundStyle(theme.ink.opacity(0.88))
            .frame(maxWidth: .infinity)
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
                    let available = membership.coupons.filter { $0.usedAt == nil }.count
                    if available > 0 {
                        Label("\(available) \(available == 1 ? "reward" : "rewards") ready in Redeemed", systemImage: "gift.fill")
                            .font(.system(.subheadline, design: .rounded).weight(.heavy))
                            .foregroundStyle(Color.onReward)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.reward, in: Capsule())
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("detail.availableRewards")
                    }
                }
                if complete {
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
                    store.join(place)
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
