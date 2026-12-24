import SwiftUI

/// The Tap tab for the real JOEYY account: sign in once, then every scan or tapped chip adds a stamp to the
/// account's cards on the server. The website shows the same cards for the same account.
struct AccountTapView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AccountStore.self) private var accounts
    @Environment(TapLinkInbox.self) private var links
    @State private var store: AccountTapStore?
    @State private var scanner = NFCTagScanner()
    @State private var wallet = TapWallet()
    @State private var isScanning = false
    @State private var signingIn = false

    private var signedIn: Bool { accounts.account(for: .customer) != nil }
    private var busy: Bool { store?.isBusy == true || isScanning || wallet.presentation != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    TapWelcomeHeader(signedIn: signedIn)
                    if signedIn, let store {
                        controls(store)
                        cards(store)
                    } else {
                        signInPrompt
                    }
                    if let message = store?.message {
                        TapStatusMessage(message: message, identifier: "tap.status")
                    }
                    if let message = wallet.message {
                        TapStatusMessage(message: message, identifier: "tap.walletStatus")
                    }
                    TapTestInformation()
                }
                .padding(24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background { AppBackground() }
            .toolbarVisibility(.hidden, for: .navigationBar)
            .task {
                if store == nil {
                    store = AccountTapStore(api: HTTPAccountCardsAPI()) { [accounts] in
                        try await accounts.accessToken(for: .customer)
                    }
                }
                await load()
            }
            .onChange(of: signedIn) {
                if signedIn { Task { await load() } } else { store?.clear() }
            }
            // A chip link that opened the app waits in the inbox until someone is signed in and the screen is free.
            .onChange(of: links.revision) { Task { await openIncomingLink() } }
            .onChange(of: busy) { Task { await openIncomingLink() } }
            .onChange(of: scenePhase) {
                if scenePhase == .active && signedIn && !busy { Task { await store?.refresh() } }
            }
            .sheet(isPresented: $signingIn) {
                SignInView(role: .customer) { signingIn = false }
            }
            .sheet(item: $wallet.presentation, onDismiss: { wallet.finished() }) { item in
                AddLoyaltyPassSheet(pass: item.pass) { wallet.finished() }
            }
        }
    }

    private var signInPrompt: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sign in to collect stamps").font(.headline)
            Text(links.url == nil
                 ? "Your stamps are kept on your JOEYY account, so they are the same here and on the website."
                 : "Your tap is saved. Sign in and the stamp is added to your account.")
                .font(.subheadline)
                .foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button("Sign in", systemImage: "person.crop.circle") { signingIn = true }
                .buttonStyle(PrimaryButton())
                .accessibilityIdentifier("tap.signIn")
        }
        .padding(20)
        .modifier(SurfacePanel())
    }

    private func controls(_ store: AccountTapStore) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if store.unanswered != nil {
                Text("Finish your last tap").font(.headline)
                Text("We couldn't confirm it. Trying again never adds a second stamp.")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { Task { _ = await store.retry() } }
                    .buttonStyle(PrimaryButton())
                    .disabled(busy)
                    .accessibilityIdentifier("tap.retry")
            } else {
                Button("Scan cafe tag", systemImage: "wave.3.right") { Task { await scan() } }
                    .buttonStyle(PrimaryButton())
                    .disabled(busy)
            }
            if isScanning {
                Button("Cancel scan") { scanner.cancel() }
                    .frame(minHeight: 44)
            }
        }
        .padding(20)
        .modifier(SurfacePanel())
    }

    @ViewBuilder private func cards(_ store: AccountTapStore) -> some View {
        if !store.cards.isEmpty {
            ForEach(store.cards) { card in
                TapLiveCard(card: card, busy: busy) {
                    Task { await addToWallet(card) }
                }
            }
        } else {
            switch store.cardLoadState {
            case .notLoaded, .loading:
                ProgressView("Loading your cards...")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("tap.loadingCards")
            case .failed:
                ContentUnavailableView {
                    Label("Cards unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text("We couldn't load your cards. Your stamps are safe on your account.")
                } actions: {
                    Button("Try again") { Task { await store.refresh() } }
                        .buttonStyle(SecondaryButton())
                        .disabled(busy)
                }
                .accessibilityIdentifier("tap.unavailableCards")
            case .loaded:
                ContentUnavailableView("No cards yet", systemImage: "wave.3.right",
                                       description: Text("Your first tap at a cafe starts your card there."))
                    .accessibilityIdentifier("tap.emptyCards")
            }
        }
    }

    private func load() async {
        guard signedIn else { return }
        await store?.refresh()
        await openIncomingLink()
    }

    private func scan() async {
        guard !busy, let store else { return }
        isScanning = true
        wallet.message = nil
        do {
            let url = try await scanner.scan()
            isScanning = false
            _ = await store.submit(url: url)
        } catch {
            isScanning = false
            store.message = (error as? TapError)?.errorDescription ?? "Could not scan this tag. Please try again."
        }
    }

    /// The person tapped a chip and iOS opened the app with its link: add the stamp, as after a scan in the app.
    private func openIncomingLink() async {
        guard signedIn, !busy, let store, let url = links.take() else { return }
        wallet.message = nil
        _ = await store.submit(url: url.absoluteString)
    }

    /// Wallet keeps an added pass up to date by itself, so this is only needed once per card.
    private func addToWallet(_ card: LiveCard) async {
        wallet.message = nil
        if let data = await store?.passData(for: card) {
            wallet.accept(data, onlyIfInstalled: false)
        }
    }
}
