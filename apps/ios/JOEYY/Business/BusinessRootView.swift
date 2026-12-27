import SwiftUI

enum BusinessTab: Hashable {
    case overview, card, business, you
}

/// The business side of JOEYY, opened from the setup landing's Business destination.
struct BusinessRootView: View {
    let onSetup: () -> Void
    @Environment(PartnerStore.self) private var store
    #if JOEYY_DEV
    @Environment(TestBusinesses.self) private var testBusinesses: TestBusinesses?
    #endif
    @State private var tab = BusinessTab.overview

    /// A test business starts in the card designer, since a name is all it needed.
    private var needsCard: Bool {
        #if JOEYY_DEV
        return testBusinesses?.isOpen == true && store.currentProgram == nil
        #else
        return false
        #endif
    }

    var body: some View {
        Group {
            if store.business == nil {
                BusinessWelcomeView(onSetup: onSetup)
            } else {
                TabView(selection: $tab) {
                    Tab("Overview", systemImage: "chart.bar", value: .overview) {
                        OverviewView(tab: $tab)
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
                // Another business starts with fresh screens, so nothing typed for one is saved to the other.
                .id(store.business?.id)
            }
        }
        .onChange(of: store.business?.id) { old, new in
            if needsCard { tab = .card } else if old == nil || new == nil { tab = .overview }
        }
    }
}

/// First business screen: set up a business or explore the Norema Cafe sample.
struct BusinessWelcomeView: View {
    let onSetup: () -> Void
    @Environment(PartnerStore.self) private var store
    @Environment(AccountStore.self) private var accounts
    #if JOEYY_DEV
    @Environment(TestBusinesses.self) private var testBusinesses: TestBusinesses?
    @State private var creating = false
    #endif
    @State private var settingUp = false
    @State private var signingIn = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(spacing: 4) {
                        BrandMark()
                        Spacer()
                        Button("Customer or business", action: onSetup)
                            .font(.subheadline)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("business.switch")
                        BugReportButton()
                    }
                    PageTitle(text: "Business")
                        .accessibilityIdentifier("heading.businessWelcome")
                    BusinessCardTile(
                        name: "Your business", location: "Seattle", reward: "Your reward",
                        requiredPunches: 10, design: .starter, detail: "4 of 10 punches"
                    )
                    .accessibilityHidden(true)
                    VStack(spacing: 16) {
                        startDestination
                        #if JOEYY_DEV
                        BusinessDestination(
                            title: "Explore a sample", subtitle: "Norema Cafe, with fictional activity",
                            symbol: "cup.and.saucer", identifier: "business.sample"
                        ) {
                            if let testBusinesses { testBusinesses.loadSample() } else { store.loadNoremaSample() }
                        }
                        #endif
                        if accounts.account(for: .partner) == nil {
                            BusinessDestination(
                                title: "Sign in", subtitle: "Google or a code by email",
                                symbol: "person.crop.circle", identifier: "business.signIn"
                            ) {
                                signingIn = true
                            }
                        }
                    }
                    storageNotice
                }
                .padding(24)
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
            }
            .background { AppBackground() }
            .toolbar(.hidden, for: .navigationBar)
            .trackScreen("Business welcome")
            #if JOEYY_DEV
            .sheet(isPresented: $creating) { NewBusinessView() }
            #endif
            .sheet(isPresented: $signingIn) {
                SignInView(role: .partner) { signingIn = false }
            }
            .sheet(isPresented: $settingUp) {
                NavigationStack {
                    BusinessEditor(mode: .setup)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { settingUp = false }
                            }
                        }
                }
            }
        }
    }

    @ViewBuilder
    private var startDestination: some View {
        #if JOEYY_DEV
        if testBusinesses != nil {
            BusinessDestination(
                title: "New business", subtitle: "Just a name. No sign-in",
                symbol: "storefront", identifier: "business.new"
            ) {
                creating = true
            }
        } else {
            setupDestination
        }
        #else
        setupDestination
        #endif
    }

    private var setupDestination: some View {
        BusinessDestination(
            title: "Set up a business", subtitle: "Name, location, and logo",
            symbol: "storefront", identifier: "business.setup"
        ) {
            settingUp = true
        }
    }

    @ViewBuilder
    private var storageNotice: some View {
        #if JOEYY_DEV
        if testBusinesses != nil {
            Notice(
                symbol: "magnifyingglass",
                title: "Customers can find it",
                message: "Publish a card and anyone with JOEYY Dev can search for it and add it. It never reaches the real JOEYY app. The sample stays on this phone."
            )
        } else {
            onDeviceNotice
        }
        #else
        onDeviceNotice
        #endif
    }

    private var onDeviceNotice: some View {
        Notice(
            symbol: "iphone",
            title: "Stays on this device",
            message: "Set the stamps a reward takes, design the card customers collect, and see how often they come back. Live customer activity isn't connected yet."
        )
    }
}
