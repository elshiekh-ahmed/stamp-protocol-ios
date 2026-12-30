import SwiftUI

@main
struct JOEYYApp: App {
    @State private var store: LoyaltyStore
    @State private var branding: MerchantBrandingStore
    @State private var business: PartnerStore
    private let businessAPI: any BusinessAPI
    @State private var accounts: AccountStore
    @State private var screens = ScreenTracker()
    @State private var tapLinks = TapLinkInbox()
    /// One for the whole app: Tap adds stamps with it and tickets use rewards, and both save the same unanswered scan.
    @State private var taps: TapStore
    @State private var haptics: HapticsService
    @State private var router = CardRouter()
    @Environment(\.scenePhase) private var scenePhase
    private let defaults: UserDefaults
    @AppStorage("appearance") private var appearance = "System"
    @AppStorage("accent") private var accent = AppAccent.orange.rawValue

    init() {
        // Test launch arguments (-ui-testing, -reset-demo and the fixtures) work only in the dev app. The prod app
        // ignores them, so it always uses real sign-in, real storage and no sample data.
        #if JOEYY_DEV
        let arguments = ProcessInfo.processInfo.arguments
        #else
        let arguments: [String] = []
        #endif
        let defaults: UserDefaults
        if arguments.contains("-ui-testing"),
           let testDefaults = UserDefaults(suiteName: "com.joeyy.ui-tests") {
            if arguments.contains("-reset-demo") {
                testDefaults.removePersistentDomain(forName: "com.joeyy.ui-tests")
            }
            defaults = testDefaults
        } else {
            defaults = .standard
        }
        self.defaults = defaults
        _appearance = AppStorage(wrappedValue: "System", "appearance", store: defaults)
        _accent = AppStorage(wrappedValue: AppAccent.orange.rawValue, "accent", store: defaults)
        let store = LoyaltyStore(defaults: defaults, reset: arguments.contains("-reset-demo"))
        if arguments.contains("-ui-testing") && arguments.contains("-reset-demo") &&
            arguments.contains("-many-groups") {
            do {
                for index in 1...64 {
                    try store.saveGroup(name: String(format: "Collection %03d", index), placeIDs: [])
                }
            } catch { assertionFailure("Could not create test groups: \(error.localizedDescription)") }
        }
        if arguments.contains("-ui-testing") && arguments.contains("-reset-demo") &&
            arguments.contains("-many-rewards") {
            do {
                let place = Place.samples[1]
                for _ in 0..<12 {
                    if store.membership(for: place)?.stamps != place.requiredPunches {
                        for _ in 0..<place.requiredPunches { try store.addStamp(to: place) }
                    }
                    try store.claimReward(at: place)
                }
            } catch { assertionFailure("Could not create test rewards: \(error.localizedDescription)") }
        }
        _store = State(initialValue: store)
        #if JOEYY_DEV
        _taps = State(initialValue: SampleTap.isOn ? SampleTap.store() : TapStore(mode: .prototype))
        #else
        _taps = State(initialValue: TapStore(mode: .configured))
        #endif
        _haptics = State(initialValue: HapticsService(defaults: defaults))
        let directory = URL.applicationSupportDirectory.appendingPathComponent(
            arguments.contains("-ui-testing") ? "TestBrandingPreviews" : "BrandingPreviews"
        )
        let branding = MerchantBrandingStore(defaults: defaults, directory: directory)
        if arguments.contains("-ui-testing") && arguments.contains("-reset-demo") {
            do { try branding.clear() }
            catch { assertionFailure("Could not reset test artwork: \(error.localizedDescription)") }
        }
        _branding = State(initialValue: branding)
        let business = PartnerStore(
            fileURL: PartnerStore.fileURL(testing: arguments.contains("-ui-testing")),
            reset: arguments.contains("-ui-testing") && arguments.contains("-reset-demo")
        )
        #if JOEYY_DEV
        if arguments.contains("-ui-testing") && arguments.contains("-business-sample") {
            business.loadNoremaSample()
        }
        #endif
        _business = State(initialValue: business)
        // UI tests never touch the Keychain or the network: nothing is signed in, and nothing is kept.
        let testing = arguments.contains("-ui-testing")
        if testing {
            // Transitions finish instantly, so UI tests don't wait on them.
            UIView.setAnimationsEnabled(false)
        }
        let signedIn = testing && arguments.contains("-signed-in-business")
        let keys = MemorySecureStore()
        if signedIn {
            let account = StoredAccount(method: .email, refreshToken: "test", signedInAt: .now)
            try? keys.write(JSONEncoder().encode(account), for: AccountRole.partner.rawValue)
        }
        businessAPI = testing ? UITestBusinessAPI() : HTTPBusinessAPI(baseURL: AppConfiguration.apiBaseURL)
        PublishedPhoto.api = businessAPI
        _accounts = State(initialValue: AccountStore(
            api: testing ? UITestAuthAPI(signedIn: signedIn) : HTTPAuthAPI(baseURL: AppConfiguration.apiBaseURL),
            store: testing ? keys : KeychainStore()
        ))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(branding)
                .environment(business)
                .environment(accounts)
                .environment(\.businessAPI, businessAPI)
                .environment(screens)
                .environment(tapLinks)
                .environment(taps)
                .environment(haptics)
                .environment(router)
                .onChange(of: scenePhase) { if scenePhase == .background { haptics.stop() } }
                .defaultAppStorage(defaults)
                .environment(\.appAccent, AppAccent(rawValue: accent) ?? .orange)
                .tint((AppAccent(rawValue: accent) ?? .orange).color)
                // SF Rounded everywhere (DESIGN.md). A cafe's own card still uses its chosen font.
                .fontDesign(.rounded)
                .foregroundStyle(Color.espresso)
                .environment(
                    \.simulatingReducedMotion,
                    ProcessInfo.processInfo.arguments.contains("-ui-testing") &&
                    ProcessInfo.processInfo.arguments.contains("-reduce-motion")
                )
                .preferredColorScheme(appearance == "System" ? nil : appearance == "Dark" ? .dark : .light)
                // A chip tapped with the app closed (or open) arrives here as a link on our domain.
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { tapLinks.receive(url) }
                }
                .onOpenURL { tapLinks.receive($0) }
        }
    }
}

enum AppTab: String, Hashable, CaseIterable {
    case home, search, redeemed, tap, you

    init?(name: String) { self.init(rawValue: name.lowercased()) }
}

struct RootView: View {
    @Environment(LoyaltyStore.self) private var store
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(PartnerStore.self) private var business
    @Environment(TapLinkInbox.self) private var tapLinks
    @Environment(TapStore.self) private var live
    @Environment(CardRouter.self) private var router
    @Environment(\.businessAPI) private var businessAPI
    @AppStorage("hasSeenWelcome") private var hasCompletedSetup = false
    @State private var tab = AppTab.home
    /// The side chosen on the setup landing; reopened on the next launch.
    @AppStorage("experience") private var experience = Experience.customer
    @State private var setupEntry: SetupEntry?
    @State private var homeEntry = UUID()
    @State private var showingMotionLab = false
    #if JOEYY_DEV
    @AppStorage(TapModeSwitch.key) private var tapsWithoutAccount = TapModeSwitch.startsWithoutAccount
    #endif

    var body: some View {
        Group {
            switch experience {
            case .customer:
                TabView(selection: $tab) {
                    Tab("Home", systemImage: "house", value: .home) {
                        HomeView(tab: $tab)
                            .id(homeEntry)
                    }
                    // Only once there are cafes to find.
                    if !Place.discovery.isEmpty {
                        Tab("Search", systemImage: "magnifyingglass", value: .search) {
                            SearchView()
                        }
                    }
                    Tab("Rewards", systemImage: "gift", value: .redeemed) {
                        RedeemedView()
                    }
                    .badge(store.redemptions.filter(\.isAvailable).count)
                    Tab("Tap", systemImage: "wave.3.right", value: .tap) {
                        // The signed-in account's cards. The dev app can also collect on a test card without signing in.
                        #if JOEYY_DEV
                        if tapsWithoutAccount { TapView() } else { AccountTapView() }
                        #else
                        AccountTapView()
                        #endif
                    }
                    Tab("You", systemImage: "person.crop.circle", value: .you) {
                        ProfileView(onSetup: { setupEntry = .replay })
                    }
                }
                // JOEYY's own colour. Only the business side can still pick another.
                .environment(\.appAccent, .orange)
                .tint(AppAccent.orange.color)
            case .business:
                BusinessRootView(onSetup: { setupEntry = .replay })
            }
        }
        // Real cards from the server (chip taps) are on Home from launch, not only after visiting Tap.
        .task {
            guard !ProcessInfo.processInfo.arguments.contains("-ui-testing") else { return }
            await live.refresh()
            if live.isSignedIn { store.syncLive(live.cards, unanswered: live.pending?.cardId) }
        }
        // A business may have changed its card since it was added. Without a connection the saved one stays.
        .task {
            for place in PublishedPlaces.saved {
                if let latest = try? await businessAPI.places(matching: place.id.uuidString) { store.updatePublished(latest) }
            }
        }
        .onChange(of: tapLinks.revision) { openTapTab() }
        // A cafe's card was asked for (after a tap): Home shows it.
        .onChange(of: router.request) {
            guard router.request != nil else { return }
            experience = .customer
            tab = .home
        }
        .onAppear {
            #if JOEYY_DEV
            // Tools/screenshots.sh opens each tab with "-start-tab <name>" to photograph it.
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: "-start-tab"),
               index + 1 < arguments.count {
                tab = AppTab(name: arguments[index + 1]) ?? tab
            }
            if arguments.contains("-ui-testing") && arguments.contains("-motion-lab") { showingMotionLab = true }
            #endif
            openTapTab()
            if experience == .customer && !hasCompletedSetup
                && !ProcessInfo.processInfo.arguments.contains("-skip-welcome") {
                setupEntry = .install
            }
        }
        .fullScreenCover(item: $setupEntry) { entry in
            SetupView(
                onCustomer: {
                    hasCompletedSetup = true
                    experience = .customer
                    homeEntry = UUID()
                    tab = tapLinks.url == nil ? .home : .tap
                    setupEntry = nil
                },
                onBusiness: {
                    experience = .business
                    setupEntry = nil
                },
                onClose: entry == .replay ? { setupEntry = nil } : nil
            )
        }
        #if JOEYY_DEV
        .fullScreenCover(isPresented: $showingMotionLab) {
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: "-card-page"), index + 1 < arguments.count {
                // A cafe's page on its own, for screenshots: "-motion-lab -card-page <place id>".
                NavigationStack {
                    PlaceDetailView(place: Place.samples.first { $0.id == arguments[index + 1] } ?? Place.samples[0])
                }
            } else if arguments.contains("-celebration") {
                RewardCelebration(reward: "Espresso", place: "Monorail Espresso") {}
            } else {
                MotionLabView()
            }
        }
        #endif
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error = store.storageError ?? branding.storageError ?? (experience == .business ? business.storageError : nil) {
                Text(error)
                    .font(.footnote)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(Color.surface)
                    .accessibilityAddTraits(.isStaticText)
            }
        }

    }

    /// A chip link is a customer action, so it always lands on the Tap tab, where the stamp is added.
    private func openTapTab() {
        // An open ticket takes the scan itself.
        guard tapLinks.url != nil, tapLinks.ticket == nil else { return }
        experience = .customer
        tab = .tap
    }

    private enum Experience: String {
        case customer, business
    }

    private enum SetupEntry: String, Identifiable {
        case install, replay

        var id: String { rawValue }
    }
}
