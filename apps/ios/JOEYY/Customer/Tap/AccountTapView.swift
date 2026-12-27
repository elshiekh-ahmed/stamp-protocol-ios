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
                    // Signed out, the only message left up is the one that says the sign-in ended.
                    if let store, let message = store.message, signedIn || store.sessionEnded {
                        TapStatusMessage(message: message, identifier: "tap.status")
                    }
                    if let message = wallet.message {
                        TapStatusMessage(message: message, identifier: "tap.walletStatus")
                    }
                    #if JOEYY_DEV
                    // An unanswered tap lives only on this screen, so it is settled before leaving.
                    TapModeSwitch()
                        .disabled(busy || store?.unanswered != nil)
                    #endif
                }
                .padding(24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background { AppBackground() }
            .toolbarVisibility(.hidden, for: .navigationBar)
            .task {
                if signedIn && store == nil { store = newStore() }
                await load()
            }
            // Each sign-in gets its own store: an answer still on its way for the last account lands in the old one,
            // which stays only to say why the sign-in ended.
            .onChange(of: signedIn) {
                if signedIn { store = newStore() }
                Task { await load() }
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
            Text("Sign in to collect stamps").font(.system(.headline, design: .rounded).weight(.heavy))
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
            ScanButton(scanning: isScanning) { Task { await scan() } }
                .disabled(busy)
                .frame(maxWidth: .infinity)
            // Offered beside scanning, never instead of it: a new scan or tapped chip simply replaces this tap.
            if store.unanswered != nil {
                Text("We couldn't confirm your last tap. Trying again never adds a second stamp.")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { Task { _ = await store.retry() } }
                    .buttonStyle(SecondaryButton())
                    .disabled(busy)
                    .accessibilityIdentifier("tap.retry")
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
                VStack(spacing: 0) {
                    PlayfulEmptyState("Cards unavailable", systemImage: "wifi.exclamationmark",
                                      description: Text("We couldn't load your cards. Your stamps are safe on your account."))
                        .accessibilityIdentifier("tap.unavailableCards")
                    Button("Try again") { Task { await store.refresh() } }
                        .buttonStyle(SecondaryButton())
                        .disabled(busy)
                }
            case .loaded:
                PlayfulEmptyState("No cards yet", systemImage: "wave.3.right",
                                  description: Text("Your first tap at a place starts your card there."))
                    .accessibilityIdentifier("tap.emptyCards")
            }
        }
    }

    private func newStore() -> AccountTapStore {
        AccountTapStore(api: HTTPAccountCardsAPI()) { [accounts] fresh in
            try await accounts.accessToken(for: .customer, fresh: fresh)
        } signOut: { [accounts] in
            await accounts.signOut(.customer)
        }
    }

    private func load() async {
        guard signedIn else { return }
        await store?.refresh()
        await openIncomingLink()
    }

    private func send(_ url: String, to store: AccountTapStore) async {
        _ = await store.submit(url: url)
        // The sign-in ended while the tap was being sent: it waits with the tapped links for the next sign-in.
        if !signedIn || store !== self.store, store.unanswered == url, let link = URL(string: url) { links.putBack(link) }
    }

    private func scan() async {
        guard !busy, let store else { return }
        isScanning = true
        wallet.message = nil
        do {
            let url = try await scanner.scan()
            isScanning = false
            await send(url, to: store)
        } catch {
            isScanning = false
            store.message = (error as? TapError)?.errorDescription ?? "Could not scan this tag. Please try again."
        }
    }

    /// The person tapped a chip and iOS opened the app with its link: add the stamp, as after a scan in the app.
    private func openIncomingLink() async {
        // With a reward's ticket open, the scan is for that ticket.
        guard signedIn, !busy, links.ticket == nil, let store, let url = links.take() else { return }
        wallet.message = nil
        await send(url.absoluteString, to: store)
    }

    /// Wallet keeps an added pass up to date by itself, so this is only needed once per card.
    private func addToWallet(_ card: LiveCard) async {
        wallet.message = nil
        if let data = await store?.passData(for: card) {
            wallet.accept(data, onlyIfInstalled: false)
        }
    }
}
