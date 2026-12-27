import SwiftUI

struct TapView: View {
    private struct UsedTicket: Identifiable { let id: UUID }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(TapLinkInbox.self) private var links
    @Environment(HapticsService.self) private var haptics: HapticsService?
    @Environment(LoyaltyStore.self) private var loyalty
    @Environment(CardRouter.self) private var router
    /// A tap waiting to open its cafe's card until the Wallet sheet closes.
    @State private var pendingLanding: LiveCard?
    /// The cards as they were before the scan being handled. Shown until its cafe's card opens, so the new stamp is
    /// punched once, there, and not here first.
    @State private var cardsBeforeScan: [LiveCard]?
    @Environment(TapStore.self) private var store
    /// A free drink whose scan was answered here, from the retry button: staff still need to see it.
    @State private var usedTicket: UsedTicket?
    @State private var scanner = NFCTagScanner()
    @State private var wallet = TapWallet()
    @State private var username = ""
    @State private var password = ""
    @State private var createAccount = true
    @State private var isScanning = false
    @State private var discardConfirmation = false
    @State private var endPrototypeConfirmation = false

    private var busy: Bool { store.isBusy || isScanning || wallet.presentation != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    TapWelcomeHeader(signedIn: store.isSignedIn, prototype: store.mode == .prototype)
                    if store.isSignedIn {
                        accountControls
                        if store.lastVerification != nil, cardsBeforeScan == nil {
                            Label("Stamp confirmed by the stand", systemImage: "checkmark.seal.fill")
                                .font(.subheadline)
                                .foregroundStyle(Color.primary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("tap.verification")
                        }
                        realCards
                    } else if store.mode == .prototype {
                        prototypeControls
                    } else {
                        TapSignInForm(username: $username, password: $password,
                                      createAccount: $createAccount, busy: busy,
                                      authenticate: authenticate)
                        if store.session != nil {
                            Button("Sign out on this device", role: .destructive) {
                                Task { await store.logout() }
                            }
                            .frame(minHeight: 44)
                            .disabled(busy)
                        }
                    }
                    if store.isBusy && store.pending != nil && cardsBeforeScan == nil {
                        VerifyingTap()
                    }
                    if let message = store.message {
                        TapStatusMessage(message: message, identifier: "tap.status")
                    }
                    if let message = wallet.message {
                        TapStatusMessage(message: message, identifier: "tap.walletStatus")
                    }
                    if let message = store.walletMessage {
                        TapStatusMessage(message: message, identifier: "tap.walletDownloadStatus")
                    }
                    #if JOEYY_DEV
                    TapTestInformation(prototype: store.mode == .prototype)
                    #endif
                }
                .padding(24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background { AppBackground() }
            .scrollDismissesKeyboard(.interactively)
            .toolbarVisibility(.hidden, for: .navigationBar)
            .task {
                if opensScanner {
                    startScanning()
                    return
                }
                await store.refresh()
                #if JOEYY_DEV
                // Screenshots of the collecting state: "-tap-start" starts a test card (dev server only).
                if ProcessInfo.processInfo.arguments.contains("-tap-start") && store.mode == .prototype && !store.isSignedIn {
                    await store.startPrototype()
                }
                #endif
                syncCards()
                await openIncomingLink()
            }
            // A chip link that opened the app waits in the inbox until the screen is free to use it.
            .onChange(of: links.revision) { Task { await openIncomingLink() } }
            .onChange(of: store.isSignedIn) { Task { await openIncomingLink() } }
            .onChange(of: store.pending) { Task { await openIncomingLink() } }
            .onChange(of: busy) { Task { await openIncomingLink() } }
            .onChange(of: scenePhase) {
                if scenePhase == .active && !busy {
                    Task {
                        await store.refresh()
                        syncCards()
                    }
                }
            }
            .sheet(item: $wallet.presentation, onDismiss: {
                wallet.finished()
                if let card = pendingLanding {
                    pendingLanding = nil
                    landOnCard(card)
                }
            }) { item in
                AddLoyaltyPassSheet(pass: item.pass) { wallet.finished() }
            }
            .sheet(item: $usedTicket) { ticket in
                NavigationStack { CouponDetailView(couponID: ticket.id, inSheet: true) }
            }
            .confirmationDialog("Discard pending tap?", isPresented: $discardConfirmation) {
                Button("Discard pending tap", role: .destructive) { store.discardPending() }
            } message: {
                Text("A visit may already have been accepted. Retrying is safest and reuses the same request ID. Discarding does not undo a visit.")
            }
            .confirmationDialog("End this prototype session?", isPresented: $endPrototypeConfirmation) {
                Button("End prototype session", role: .destructive) { Task { await signOut() } }
            } message: {
                Text("This removes the anonymous session and any pending tap from this phone. Server stamps are not undone. Starting again creates a new test card; retry a pending tap first if possible.")
            }
        }
    }

    private var prototypeControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button(store.session == nil ? "Start collecting" : "Continue", systemImage: "wave.3.right") {
                Task {
                    await store.startPrototype()
                    // Starting is asking to collect, so the scanner opens without a second press.
                    if opensScanner { startScanning() }
                }
            }
            .buttonStyle(PrimaryButton())
            .disabled(busy)
            .accessibilityIdentifier("tap.startPrototype")
            if store.session != nil {
                Button("End prototype session", role: .destructive) { endPrototypeConfirmation = true }
                    .frame(minHeight: 44)
                    .disabled(busy)
            }
        }
        .padding(20)
        .modifier(SurfacePanel())
    }

    private var accountControls: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Label(store.mode == .prototype ? "Your cards" : store.session?.username ?? "",
                      systemImage: store.mode == .prototype ? "wave.3.right" : "person.crop.circle")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
                    .lineLimit(nil)
                Spacer(minLength: 0)
                Menu(store.mode == .prototype ? "Card options" : "Account options", systemImage: "ellipsis") {
                    Button("Refresh cards", systemImage: "arrow.clockwise") {
                        Task { await store.refresh() }
                    }
                    if store.mode == .prototype {
                        Button("Start over", systemImage: "xmark.circle", role: .destructive) {
                            endPrototypeConfirmation = true
                        }
                    } else {
                        Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            Task { await signOut() }
                        }
                    }
                }
                .buttonStyle(UtilityButton())
                .disabled(busy)
            }
            // Still waiting for the answer isn't a failure: that only shows once the scan has really stopped.
            if store.pending != nil && cardsBeforeScan == nil {
                Text("Your last tap didn't go through").font(.system(.headline, design: .rounded).weight(.heavy))
                Text("We couldn't reach the stand. Try again: it will never count twice.")
                    .font(.subheadline).foregroundStyle(Color.muted)
                Button("Retry pending tap") {
                    Task {
                        wallet.message = nil
                        let reward = store.pending?.cardId != nil
                        if !reward { cardsBeforeScan = store.cards }
                        if let card = await store.retry() {
                            if reward {
                                usedTicket = loyalty.recordUse(at: card, on: store.lastUse ?? .now).map(UsedTicket.init)
                                loyalty.syncLive(store.cards, unanswered: store.pending?.cardId)
                                await updateWallet(for: card, onlyIfInstalled: true)
                                return
                            }
                            await collected(card)
                        } else {
                            cardsBeforeScan = nil
                        }
                    }
                }
                .buttonStyle(PrimaryButton())
                .disabled(busy)
                Button("Discard pending tap", role: .destructive) { discardConfirmation = true }
                    .frame(minHeight: 44)
                    .disabled(busy)
            } else {
                ScanButton(scanning: isScanning, checking: cardsBeforeScan != nil) { startScanning() }
                    .disabled(busy || cardsBeforeScan != nil)
                    .frame(maxWidth: .infinity)
            }
            if isScanning {
                Button("Cancel scan") { scanner.cancel() }
                    .frame(minHeight: 44)
            }
        }
        .padding(20)
        .modifier(SurfacePanel())
    }

    @ViewBuilder private var realCards: some View {
        let cards = cardsBeforeScan ?? store.cards
        if !cards.isEmpty {
            ForEach(cards) { card in
                TapLiveCard(card: card, busy: busy) {
                    Task { await updateWallet(for: card, onlyIfInstalled: false) }
                }
            }
        } else if store.pending != nil {
            PlayfulEmptyState(
                "Tap awaiting confirmation", systemImage: "clock.arrow.circlepath",
                description: Text("Your chip read is saved. Retry when the service is available so it can confirm your balance without awarding twice.")
            )
            .accessibilityIdentifier("tap.pendingState")
        } else {
            switch store.cardLoadState {
            case .notLoaded, .loading:
                ProgressView("Loading your cards...")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("tap.loadingCards")
            case .failed:
                PlayfulEmptyState(
                    "Cards unavailable", systemImage: "wifi.exclamationmark",
                    description: Text("We couldn't check your balances. Refresh your cards when the loyalty service is available.")
                )
                .accessibilityIdentifier("tap.unavailableCards")
            case .loaded:
                PlayfulEmptyState("No verified cards yet", systemImage: "wave.3.right",
                                       description: Text("Your first verified scan enrolls you automatically."))
                    .accessibilityIdentifier("tap.emptyCards")
            }
        }
    }

    private func authenticate() {
        Task {
            await store.authenticate(username: username, password: password, create: createAccount)
            password = ""
        }
    }

    private func signOut() async {
        await store.logout()
        wallet.message = nil
        password = ""
    }

    /// Choosing Tap is asking to scan, so the scanner opens by itself. Not when a chip's link brought the person here
    /// (that scan is already done), or while an earlier one still needs an answer.
    private var opensScanner: Bool {
        NFCTagScanner.isAvailable && store.isSignedIn && store.pending == nil && links.url == nil
            && cardsBeforeScan == nil && !isScanning && wallet.presentation == nil
    }

    /// Not tied to the screen: opening the cafe's card leaves this tab before Wallet has been updated.
    private func startScanning() {
        Task {
            await scan()
            // Closed without a scan: show the latest balances instead.
            if cardsBeforeScan == nil && store.message == nil {
                await store.refresh()
                syncCards()
            }
        }
    }

    /// Brings the server's cards into the app, except while a new stamp waits to be punched on its card.
    private func syncCards() {
        guard cardsBeforeScan == nil else { return }
        loyalty.syncLive(store.cards, unanswered: store.pending?.cardId)
    }

    private func scan() async {
        guard !isScanning, wallet.presentation == nil else { return }
        isScanning = true
        wallet.message = nil
        store.message = nil
        do {
            let url = try await scanner.scan()
            // The scanner can open while the cards are still loading. That scan waits its turn, it isn't dropped.
            while store.isBusy { try await Task.sleep(for: .milliseconds(50)) }
            isScanning = false
            cardsBeforeScan = store.cards
            if let card = await store.submit(url: url) {
                await collected(card)
            } else {
                cardsBeforeScan = nil
                // The punch card owns the success thunk; a tap that didn't count gets a soft "nope".
                haptics?.fire(.scanFailed)
            }
        } catch {
            isScanning = false
            let text = (error as? TapError)?.errorDescription ?? "Could not scan this tag. Please try again."
            // Closing the scanner isn't a problem to report.
            guard !text.hasPrefix("Scan cancelled") else { return }
            store.message = text
            haptics?.fire(.scanFailed)
        }
    }

    /// The person tapped a chip and iOS opened the app with its link: add the stamp, then update Wallet,
    /// exactly as after an in-app scan.
    private func openIncomingLink() async {
        guard links.url != nil, links.ticket == nil, !busy else { return }
        wallet.message = nil
        cardsBeforeScan = store.cards
        if let card = await store.submitIncoming(from: links) {
            await collected(card)
        } else {
            cardsBeforeScan = nil
            if store.message != nil { haptics?.fire(.scanFailed) }
        }
    }

    /// A scan counted: open the cafe's card right away, and update Wallet behind it. Only a place's first stamp stops
    /// to offer Apple Wallet; after that the button on this screen does.
    private func collected(_ card: LiveCard) async {
        if store.mode == .prototype && loyalty.membership(for: card.place) == nil {
            await updateWallet(for: card, onlyIfInstalled: false)
            landOnCard(card)
        } else {
            landOnCard(card)
            await updateWallet(for: card, onlyIfInstalled: true)
        }
    }

    /// After a tap counts: open the cafe's card on Home, then add the stamp there so the punch lands in view.
    /// If the Wallet sheet is up, wait until it closes.
    private func landOnCard(_ card: LiveCard) {
        guard wallet.presentation == nil else {
            pendingLanding = card
            return
        }
        let place = loyalty.prepareLive(card)
        router.open(place)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.9))
            cardsBeforeScan = nil
            syncCards()
        }
    }

    private func updateWallet(for card: LiveCard, onlyIfInstalled: Bool) async {
        wallet.message = nil
        if let data = await store.passData(for: card) {
            wallet.accept(data, onlyIfInstalled: onlyIfInstalled)
        }
    }
}

/// Shown while the server checks a tap: the tap waves ripple and three dots bounce, so the wait feels like
/// something is happening (game-feel: no bare spinner at a big moment).
private struct VerifyingTap: View {
    @Environment(\.appAccent) private var accent
    @Environment(\.reduceCardMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "wave.3.right")
                .font(.title2.weight(.heavy))
                .foregroundStyle(accent.onSolidColor)
                .symbolEffect(.variableColor.iterative.reversing, options: .repeat(.continuous), isActive: !reduceMotion)
                .frame(width: 48, height: 48)
                .background(accent.solidColor, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text("Checking your tap")
                    .font(.system(.headline, design: .rounded).weight(.heavy))
                Text("Making sure it's a real JOEYY stand.")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Color.muted)
            }
            Spacer(minLength: 0)
            if !reduceMotion {
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(accent.solidColor)
                            .frame(width: 8, height: 8)
                            .phaseAnimator([0.0, -7.0, 0.0]) { dot, lift in
                                dot.offset(y: lift)
                            } animation: { lift in
                                .easeInOut(duration: 0.22).delay(lift == -7 ? Double(index) * 0.12 : 0)
                            }
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .padding(16)
        .chunkySurface()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Checking your tap")
    }
}

/// The Tap tab's main action: one big pulsing circle. Rings ripple out while it waits, the waves animate while
/// scanning, and it presses down onto a darker lip with a thud.
private struct ScanButton: View {
    let scanning: Bool
    /// The stand was read and its cafe's card is about to open.
    var checking = false
    let action: () -> Void
    @Environment(\.appAccent) private var accent
    @Environment(\.reduceCardMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var pulsing = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: "wave.3.right")
                    .font(.system(size: 52, weight: .heavy))
                    .symbolEffect(.variableColor.iterative.reversing, options: .repeat(.continuous), isActive: scanning || checking)
                Text(checking ? "Adding your stamp" : scanning ? "Hold near the stand" : "Tap to scan")
                    .font(.system(.headline, design: .rounded).weight(.black))
            }
        }
        .buttonStyle(ScanPress(accent: accent, enabled: isEnabled))
        .background {
            if !reduceMotion && isEnabled {
                ForEach(0..<2, id: \.self) { ring in
                    Circle()
                        .stroke(accent.solidColor.opacity(pulsing ? 0 : 0.35), lineWidth: 4)
                        .scaleEffect(pulsing ? 1.45 : 1)
                        .animation(.easeOut(duration: 1.8).repeatForever(autoreverses: false).delay(Double(ring) * 0.9),
                                   value: pulsing)
                }
            }
        }
        .frame(width: 196, height: 196)
        .padding(.vertical, 22)
        .onAppear { pulsing = true }
        .accessibilityLabel("Scan JOEYY stand")
        .accessibilityHint("Then hold the top of your iPhone near the JOEYY stand.")
    }

    private struct ScanPress: ButtonStyle {
        let accent: AppAccent
        let enabled: Bool

        func makeBody(configuration: Configuration) -> some View {
            let pressed = configuration.isPressed && enabled
            configuration.label
                .foregroundStyle(enabled ? accent.onSolidColor : Color.muted)
                .frame(width: 196, height: 196)
                .background(enabled ? accent.solidColor : Color.rule, in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.25), lineWidth: 3).padding(6) }
                .offset(y: pressed ? 6 : 0)
                .background(enabled ? accent.lipColor : Color.ruleLip, in: Circle().offset(y: 6))
                .animation(Chunky.press, value: pressed)
                .sensoryFeedback(.impact(weight: .medium), trigger: pressed) { _, now in now && Haptic.on }
        }
    }
}
