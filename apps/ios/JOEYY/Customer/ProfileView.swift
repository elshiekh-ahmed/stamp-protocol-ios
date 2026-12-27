import SwiftUI

/// The You tab: what you've collected and where, then your account, history and a few settings.
struct ProfileView: View {
    let onSetup: () -> Void
    @Environment(LoyaltyStore.self) private var store
    @AppStorage("appearance") private var appearance = "System"
    @AppStorage(HapticsService.enabledKey) private var hapticsEnabled = true
    @State private var showingPastCards = false
    @State private var reportingBug = false
    @State private var editingServer = false
    @State private var serverText = ""

    /// Every place with a stamp, the most collected first.
    private var visited: [CollectedPlace] {
        store.memberships.compactMap { member in
            guard let place = Place.catalog.first(where: { $0.id == member.id }) else { return nil }
            // Older stamps may have no recorded event, so never show fewer than are on the card now.
            let stamps = max(member.stamps, member.events.filter { $0.kind == .stamp }.count)
            return stamps > 0 ? CollectedPlace(place: place, stamps: stamps) : nil
        }
        .sorted { $0.stamps > $1.stamps }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    collected
                    AccountCard()
                    if !store.memberships.isEmpty { history }
                    settings
                    help
                    footer
                }
                .padding(20)
                .padding(.bottom, 44) // Clear of the tab bar's fade.
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .background { AppBackground() }
            .navigationTitle("You")
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(for: Place.self) { PlaceDetailView(place: $0) }
            .sheet(isPresented: $showingPastCards) { MemoriesView(title: "Past cards") }
            .sheet(isPresented: $reportingBug) { BugReportView(screen: "You") }
            #if JOEYY_DEV
            .alert("API server", isPresented: $editingServer) {
                TextField("https://…", text: $serverText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button("Save") {
                    guard let url = AppConfiguration.serverURL(serverText) else { return }
                    if url == AppConfiguration.builtInAPIBaseURL {
                        UserDefaults.standard.removeObject(forKey: AppConfiguration.apiBaseURLKey)
                    } else {
                        UserDefaults.standard.set(url.absoluteString, forKey: AppConfiguration.apiBaseURLKey)
                    }
                }
                Button("Use built-in") {
                    UserDefaults.standard.removeObject(forKey: AppConfiguration.apiBaseURLKey)
                    UserDefaults.standard.removeObject(forKey: AppConfiguration.signInBaseURLKey)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Built-in: \(AppConfiguration.builtInAPIBaseURL.absoluteString)\nChanges apply the next time you open the app.")
            }
            #endif
        }
    }

    @ViewBuilder private var collected: some View {
        let places = visited
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(text: "You")
            if places.isEmpty {
                FirstStamp()
            } else {
                let stamps = places.reduce(0) { $0 + $1.stamps }
                Text("\(stamps) \(stamps == 1 ? "stamp" : "stamps") at \(places.count) \(places.count == 1 ? "place" : "places")")
                    .font(.system(.title3, design: .rounded).weight(.heavy))
                    .accessibilityIdentifier("profile.summary")
                PaperStack(places: Array(places.prefix(5)))
                if places.count > 5 {
                    Text("And \(places.count - 5) more on Home")
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundStyle(Color.muted)
                }
                let earned = store.redemptions.count, used = store.redemptions.filter { $0.coupon?.usedAt != nil }.count
                if earned > 0 {
                    Text("\(earned) \(earned == 1 ? "reward" : "rewards") earned, \(used) used")
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundStyle(Color.muted)
                        .accessibilityIdentifier("profile.rewards")
                }
            }
        }
    }

    private var history: some View {
        SettingsGroup(title: "Your history") {
            NavigationLink { UsedRewardsView() } label: { SettingsRow(title: "Used rewards", symbol: "chevron.right") }
                .accessibilityIdentifier("profile.usedRewards")
            SettingsDivider()
            Button { showingPastCards = true } label: { SettingsRow(title: "Past cards", symbol: "chevron.right") }
                .accessibilityIdentifier("profile.pastCards")
        }
    }

    private var settings: some View {
        SettingsGroup(title: "Settings") {
            let shown = appearance == "System" ? "Same as phone" : appearance
            Menu {
                Picker("Appearance", selection: $appearance) {
                    Text("Same as phone").tag("System")
                    Text("Light").tag("Light")
                    Text("Dark").tag("Dark")
                }
            } label: {
                SettingsRow(title: "Appearance", value: shown, symbol: "chevron.up.chevron.down")
            }
            .accessibilityLabel("Appearance, \(shown)")
            .accessibilityIdentifier("settings.appearance")
            SettingsDivider()
            Toggle("Vibrations", isOn: $hapticsEnabled)
                .tint(Color.reward)
                .font(.system(.body, design: .rounded).weight(.bold))
                .padding(.horizontal, 18)
                .frame(minHeight: 54)
                .accessibilityIdentifier("profile.haptics")
        }
    }

    private var help: some View {
        SettingsGroup(title: "Help") {
            NavigationLink {
                ScrollView { HowItWorks().padding(20).frame(maxWidth: 620).frame(maxWidth: .infinity) }
                    .background { AppBackground() }
                    .appNavigationTitle("How JOEYY works")
                    .toolbar(.visible, for: .navigationBar)
            } label: {
                SettingsRow(title: "How JOEYY works", symbol: "chevron.right")
            }
            .accessibilityIdentifier("profile.how")
            // Reports open on GitHub, which testers have an account for and customers don't.
            #if JOEYY_DEV
            SettingsDivider()
            Button { reportingBug = true } label: { SettingsRow(title: "Report a bug", symbol: "chevron.right") }
                .accessibilityIdentifier("profile.bug")
            #endif
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Button("I run a business", action: onSetup)
                .buttonStyle(TextButton())
                .font(.system(.headline, design: .rounded).weight(.heavy))
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("settings.setup")
            #if JOEYY_DEV
            Text("Local demo. Rewards are not valid in store. Businesses are unaffiliated.")
                .font(.footnote)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("settings.demoDisclosure")
                // Hidden for developers: view or change the API server.
                .onLongPressGesture {
                    serverText = AppConfiguration.apiBaseURL.absoluteString
                    editingServer = true
                }
            #endif
        }
    }
}

// MARK: - What you've collected

private struct CollectedPlace: Identifiable {
    let place: Place
    let stamps: Int
    var id: String { place.id }
}

/// Each place as a straight sheet of its own paper, laid over the one above, with its newest punches in its own shape.
private struct PaperStack: View {
    let places: [CollectedPlace]
    @Environment(MerchantBrandingStore.self) private var branding

    private static let radius: CGFloat = 22

    var body: some View {
        VStack(spacing: 0) {
            ForEach(places) { entry in
                let theme = branding.theme(for: entry.place)
                NavigationLink(value: entry.place) { sheet(entry, theme: theme) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(entry.place.name), \(entry.stamps) \(entry.stamps == 1 ? "stamp" : "stamps")")
                    .accessibilityHint("Opens the place and its card.")
                    .accessibilityIdentifier("profile.place.\(entry.id)")
            }
        }
        .cutCard(cornerRadius: Self.radius)
        .cardShadow(cornerRadius: Self.radius)
    }

    private func sheet(_ entry: CollectedPlace, theme: MerchantTheme) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(entry.place.name)
                    .font(.system(.title3, design: .rounded).weight(.black))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text("\(entry.stamps)")
                    .font(.system(.title2, design: .rounded).weight(.black))
                    .monospacedDigit()
            }
            HStack(spacing: 5) {
                ForEach(0..<min(entry.stamps, 11), id: \.self) { index in
                    StampedPunch(shape: theme.punchShape, color: theme.deep, crease: theme.solid)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 23)
                        .rotationEffect(theme.punchShape.tilt(index))
                }
                Spacer(minLength: 0)
            }
            .frame(height: 23)
        }
        .foregroundStyle(PaperCard.ink)
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            theme.solid.overlay { PaperGrain() }.shadow(color: .black.opacity(0.3), radius: 2, y: -1)
        }
        .contentShape(Rectangle())
        // Paper doesn't invert: at night the sheets keep their colours.
        .environment(\.colorScheme, .light)
    }
}

/// Before the first stamp: what will be here, hinting that JOEYY is for more than coffee.
private struct FirstStamp: View {
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                ForEach([(PunchShape.bean, 0xD9622B), (.book, 0x3F83B3), (.bread, 0xA9644A)] as [(PunchShape, UInt32)], id: \.0) {
                    StampedPunch(shape: $0.0, color: Color(hex: $0.1), crease: Color(hex: 0xFAF2E2)).frame(width: 52, height: 52)
                }
            }
            .accessibilityHidden(true)
            Text("Your first stamp starts your story")
                .font(.system(.title2, design: .rounded).weight(.black))
            Text("Scan the stand at any JOEYY place and it shows up here.")
                .font(.system(.body, design: .rounded).weight(.semibold))
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(PaperCard.ink)
        .padding(24)
        .frame(maxWidth: .infinity)
        .background { Color(hex: 0xF0DFC8).overlay { PaperGrain() } }
        .cutCard(cornerRadius: 22)
        .cardShadow(cornerRadius: 22)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("profile.empty")
    }
}

// MARK: - Account and rows

/// Signing in, in plain sight, or which sign-in is used and the way out.
private struct AccountCard: View {
    @Environment(AccountStore.self) private var accounts
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var signingIn = false
    @State private var signingOut = false

    var body: some View {
        let account = accounts.account(for: .customer)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text("Account").font(.system(.headline, design: .rounded).weight(.black))
                Text(account.map { "Signed in with \($0.method.label)" } ?? "You're not signed in")
                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                    .foregroundStyle(Color.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(account == nil ? "Sign in" : "Sign out") {
                if account == nil { signingIn = true } else { signingOut = true }
            }
            .buttonStyle(.plain)
            .font(.system(.body, design: .rounded).weight(.heavy))
            .foregroundStyle(account == nil ? Color.paper : Color.espresso)
            .padding(.horizontal, 18)
            .frame(minHeight: 46)
            .background(account == nil ? Color.espresso : Color.rule, in: .rect(cornerRadius: 14))
            .accessibilityIdentifier("account.button")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .chunkySurface()
        .sheet(isPresented: $signingIn) { SignInView(role: .customer) { signingIn = false } }
        .confirmationDialog("Sign out?", isPresented: $signingOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await accounts.signOut(.customer) } }
        } message: {
            Text("Your cards stay on this device for now.")
        }
    }
}

private struct SettingsGroup<Rows: View>: View {
    let title: String
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(.headline, design: .rounded).weight(.black))
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { rows }
                .buttonStyle(.plain)
                .chunkySurface()
        }
    }
}

private struct SettingsRow: View {
    let title: String
    var value = ""
    let symbol: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(Color.espresso)
            Spacer(minLength: 8)
            if !value.isEmpty { Text(value).foregroundStyle(Color.muted).multilineTextAlignment(.trailing) }
            Image(systemName: symbol).font(.caption.weight(.black)).foregroundStyle(Color.muted).accessibilityHidden(true)
        }
        .font(.system(.body, design: .rounded).weight(.bold))
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 54)
        .contentShape(Rectangle())
    }
}

private struct SettingsDivider: View {
    var body: some View { Color.rule.frame(height: 1).padding(.horizontal, 18).accessibilityHidden(true) }
}
