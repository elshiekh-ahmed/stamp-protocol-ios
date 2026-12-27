import SwiftUI

@main
struct JOEYYApp: App {
    @State private var store: LoyaltyStore
    @State private var branding: MerchantBrandingStore
    @State private var business: PartnerStore
    @State private var accounts: AccountStore
    @State private var screens = ScreenTracker()
    @State private var tapLinks = TapLinkInbox()
    #if JOEYY_DEV
    /// Nil in UI tests that don't ask for them with -dev-tools, so those see the app as prod shows it.
    @State private var testBusinesses: TestBusinesses?
    @State private var businessCards: BusinessCards?
    #endif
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
        #if JOEYY_DEV
        let testing = arguments.contains("-ui-testing")
        let resetting = testing && arguments.contains("-reset-demo")
        let devFolder = URL.applicationSupportDirectory.appendingPathComponent(testing ? "TestDevTools" : "DevTools")
        // The ASP.NET dev server has the test businesses, and it's where the app signs in.
        let devAPI: any DevCardAPI = testing ? InMemoryDevCardAPI() : HTTPDevCardAPI(baseURL: AppConfiguration.apiBaseURL)
        let businessCards = !testing || arguments.contains("-dev-tools")
            ? BusinessCards(api: devAPI, directory: devFolder.appendingPathComponent("BusinessCards"), reset: resetting)
            : nil
        _businessCards = State(initialValue: businessCards)
        let addedPlaces: @MainActor () -> [Place] = { businessCards?.places ?? [] }
        let publishedTheme: @MainActor (String) -> MerchantTheme? = { businessCards?.theme(for: $0) }
        #else
        let addedPlaces: @MainActor () -> [Place] = { [] }
        let publishedTheme: @MainActor (String) -> MerchantTheme? = { _ in nil }
        #endif
        let store = LoyaltyStore(
            defaults: defaults, reset: arguments.contains("-reset-demo"), addedPlaces: addedPlaces
        )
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
        let directory = URL.applicationSupportDirectory.appendingPathComponent(
            arguments.contains("-ui-testing") ? "TestBrandingPreviews" : "BrandingPreviews"
        )
        let branding = MerchantBrandingStore(defaults: defaults, directory: directory, publishedTheme: publishedTheme)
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
        if businessCards != nil {
            _testBusinesses = State(initialValue: TestBusinesses(
                store: business, api: devAPI,
                sessions: testing ? MemorySecureStore() : KeychainStore(service: "com.joeyy.dev.test-businesses"),
                directory: devFolder.appendingPathComponent("TestBusinesses"), reset: resetting
            ))
        }
        #endif
        _business = State(initialValue: business)
        // UI tests never touch the Keychain or the network: nothing is signed in, and nothing is kept.
        #if !JOEYY_DEV
        let testing = false
        #endif
        if testing {
            // Transitions finish instantly, so UI tests don't wait on them.
            UIView.setAnimationsEnabled(false)
        }
        _accounts = State(initialValue: AccountStore(
            api: testing ? UITestAuthAPI() : HTTPAuthAPI(baseURL: AppConfiguration.apiBaseURL),
            store: testing ? MemorySecureStore() : KeychainStore()
        ))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(branding)
                .environment(business)
                .environment(accounts)
                .environment(screens)
                .environment(tapLinks)
                #if JOEYY_DEV
                .environment(testBusinesses)
                .environment(businessCards)
                #endif
                .defaultAppStorage(defaults)
                .environment(\.appAccent, AppAccent(rawValue: accent) ?? .orange)
                .tint((AppAccent(rawValue: accent) ?? .orange).color)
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

enum AppTab: Hashable {
    case home, search, redeemed, tap, you
}

struct RootView: View {
    @Environment(LoyaltyStore.self) private var store
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(PartnerStore.self) private var business
    @Environment(TapLinkInbox.self) private var tapLinks
    #if JOEYY_DEV
    @Environment(TestBusinesses.self) private var testBusinesses: TestBusinesses?
    @Environment(BusinessCards.self) private var businessCards: BusinessCards?
    @Environment(\.scenePhase) private var scenePhase
    #endif
    @AppStorage("hasSeenWelcome") private var hasCompletedSetup = false
    @State private var tab = AppTab.home
    /// The side chosen on the setup landing; reopened on the next launch.
    @AppStorage("experience") private var experience = Experience.customer
    @State private var setupEntry: SetupEntry?
    @State private var homeEntry = UUID()

    var body: some View {
        #if JOEYY_DEV
        VStack(spacing: 0) {
            if testBusinesses != nil {
                SideSwitchBar(
                    badge: "DEV", title: "Side",
                    options: [(.customer, "Customer"), (.business, "Business")], selection: side
                ) {
                    if experience == .business { TestBusinessMenu() }
                }
            }
            sides
        }
        // Customers' cards follow what businesses publish, whenever the app comes back.
        .task(id: scenePhase) {
            if scenePhase == .active { await businessCards?.refresh(for: store) }
        }
        #else
        sides
        #endif
    }

    #if JOEYY_DEV
    private var side: Binding<Experience> {
        Binding(get: { experience }, set: {
            // Switching here answers the first-launch question too.
            hasCompletedSetup = true
            experience = $0
        })
    }
    #endif

    private var sides: some View {
        Group {
            switch experience {
            case .customer:
                TabView(selection: $tab) {
                    Tab("Home", systemImage: "house", value: .home) {
                        HomeView(tab: $tab)
                            .id(homeEntry)
                    }
                    Tab("Search", systemImage: "magnifyingglass", value: .search) {
                        SearchView()
                    }
                    Tab("Redeemed", systemImage: "ticket", value: .redeemed) {
                        RedeemedView()
                    }
                    .badge(store.redemptions.filter(\.isAvailable).count)
                    Tab("Tap", systemImage: "wave.3.right", value: .tap) {
                        // The anonymous NFC prototype keeps its own screen and test cards; otherwise the Tap tab
                        // shows the signed-in account's cards.
                        if TapMode.configured == .prototype { TapView() } else { AccountTapView() }
                    }
                    Tab("You", systemImage: "person.crop.circle", value: .you) {
                        ProfileView(onSetup: { setupEntry = .replay })
                    }
                }
            case .business:
                BusinessRootView(onSetup: { setupEntry = .replay })
            }
        }
        .onChange(of: tapLinks.revision) { openTapTab() }
        .onAppear {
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
        guard tapLinks.url != nil else { return }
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
