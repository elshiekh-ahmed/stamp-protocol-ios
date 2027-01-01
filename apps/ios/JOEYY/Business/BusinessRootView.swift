import SwiftUI

enum BusinessTab: Hashable {
    case overview, card, business, you
}

/// The business side of JOEYY, opened from the setup landing's Business destination.
struct BusinessRootView: View {
    let onSetup: () -> Void
    @Environment(PartnerStore.self) private var store
    @State private var tab = BusinessTab.overview
    /// Stays open past the first publish, which is when the business starts to exist.
    @State private var settingUp = false
    @State private var logo: UIImage?

    var body: some View {
        Group {
            if settingUp {
                BusinessSetupView { settingUp = false }
            } else if store.business == nil {
                BusinessWelcomeView(onSetup: onSetup) { settingUp = true }
            } else {
                TabView(selection: $tab) {
                    Tab("Overview", systemImage: "chart.bar", value: .overview) {
                        OverviewView(tab: $tab) { settingUp = true }
                    }
                    Tab("Card", systemImage: "rectangle.portrait.on.rectangle.portrait", value: .card) {
                        CardDesignerView()
                    }
                    Tab("Business", systemImage: "storefront", value: .business) {
                        BusinessProfileView()
                    }
                    Tab("You", systemImage: "person.crop.circle", value: .you) {
                        BusinessSettingsView(onSetup: onSetup)
                    }
                }
            }
        }
        .environment(\.cardLogo, logo)
        .onChange(of: store.business?.logoPNG, initial: true) { _, data in logo = data.flatMap(UIImage.init(data:)) }
        .onChange(of: store.business == nil) { tab = .overview }
    }
}

/// First business screen: what you'll make, and one button to start. Signing in waits until there's a card to publish.
struct BusinessWelcomeView: View {
    let onSetup: () -> Void
    let onStart: () -> Void
    @Environment(PartnerStore.self) private var store
    @Environment(AccountStore.self) private var accounts
    @Environment(\.businessAPI) private var api
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var signingIn = false
    @State private var restoring = false
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 4) {
                    BrandMark()
                    Spacer()
                    Button("Customer or business", action: onSetup)
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("business.switch")
                    BugReportButton()
                }
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                PageTitle(text: "Make a stamp card for your shop")
                    .accessibilityIdentifier("heading.businessWelcome")
                Text("Name it, pick a stamp, publish.")
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                // Very large text needs the whole page, so the buttons scroll with it instead of covering it.
                if typeSize.isAccessibilitySize { actions.padding(.horizontal, -24) } else { ReadyCardFan(name: "Your shop") }
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background { AppBackground() }
        .safeAreaInset(edge: .bottom) { if !typeSize.isAccessibilitySize { actions } }
        .trackScreen("Business welcome")
        .sheet(isPresented: $signingIn, onDismiss: {
            if accounts.account(for: .partner) != nil { restore() }
        }) {
            SignInView(role: .partner) { signingIn = false }
        }
        .alert("Your account", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private var actions: some View {
        VStack(spacing: 2) {
            Button(store.state.setup?.card == nil ? "Make your card" : "Continue your card", action: onStart)
                .buttonStyle(PrimaryButton())
                .accessibilityIdentifier("business.setup")
            Group {
                Button { accounts.account(for: .partner) == nil ? signingIn = true : restore() } label: {
                    if restoring { ProgressView() } else { Text("I already have an account") }
                }
                .accessibilityIdentifier("business.signIn")
                #if JOEYY_DEV
                Button("Explore a sample") { store.loadNoremaSample() }
                    .foregroundStyle(Color.muted)
                    .accessibilityIdentifier("business.sample")
                #endif
            }
            .font(.system(.subheadline, design: .rounded).weight(.heavy))
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .disabled(restoring)
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .background { AppBackground() }
    }

    private func restore() {
        guard !restoring else { return }
        restoring = true
        Task {
            defer { restoring = false }
            do {
                let token = try await accounts.accessToken(for: .partner)
                if try await !store.restore(api: api, token: token) {
                    message = "You're signed in. This account has no card yet, so make your first one."
                }
            } catch AuthError.signedOut {
                await accounts.signOut(.partner)
                message = "You were signed out. Sign in again to open your business."
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

/// Three ready cards for different kinds of business, so nobody feels it's only for cafes.
struct ReadyCardFan: View {
    let name: String

    var body: some View {
        let shown = ["Doughnuts", "Any business", "Lattes"].compactMap { name in ReadyCard.all.first { $0.name == name } }
        ZStack {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, card in
                let draft = card.draft(from: .starter), side = CGFloat([-1, 1, 0][index])
                SmallCard {
                    BusinessCardTile(name: name, location: "", reward: draft.rewardDescription, requiredPunches: draft.requiredPunches,
                                     design: draft.design, stamps: [6, 5, 5][index])
                }
                .frame(width: 176)
                .rotationEffect(.degrees(side * 10))
                .offset(x: side * 76, y: abs(side) * 12)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 250)
        .accessibilityHidden(true)
    }
}
