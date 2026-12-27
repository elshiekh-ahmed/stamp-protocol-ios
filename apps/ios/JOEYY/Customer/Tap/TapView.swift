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
                        if let verification = store.lastVerification {
                            Label("Stamp confirmed by the cafe's stand", systemImage: "checkmark.seal.fill")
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
                    if store.isBusy && store.cardLoadState != .loading {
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
                await store.refresh()
                #if JOEYY_DEV
                // Screenshots of the collecting state: "-tap-start" starts a test card (dev server only).
                if ProcessInfo.processInfo.arguments.contains("-tap-start") && store.mode == .prototype && !store.isSignedIn {
                    await store.startPrototype()
                }
                #endif
                loyalty.syncLive(store.cards, unanswered: store.pending?.cardId)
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
                        loyalty.syncLive(store.cards, unanswered: store.pending?.cardId)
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
                Task { await store.startPrototype() }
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
            if store.pending != nil {
                Text("Your last tap didn't go through").font(.system(.headline, design: .rounded).weight(.heavy))
                Text("We couldn't reach the cafe's stand. Try again: it will never count twice.")
                    .font(.subheadline).foregroundStyle(Color.muted)
                Button("Retry pending tap") {
                    Task {
                        wallet.message = nil
                        let reward = store.pending?.cardId != nil
                        if let card = await store.retry() {
                            if reward {
                                usedTicket = loyalty.recordUse(at: card, on: store.lastUse ?? .now).map(UsedTicket.init)
                                loyalty.syncLive(store.cards, unanswered: store.pending?.cardId)
                                await updateWallet(for: card, onlyIfInstalled: true)
                                return
                            }
                            await updateWallet(for: card, onlyIfInstalled: store.mode != .prototype)
                            landOnCard(card)
                        }
                    }
                }
                .buttonStyle(PrimaryButton())
                .disabled(busy)
                Button("Discard pending tap", role: .destructive) { discardConfirmation = true }
                    .frame(minHeight: 44)
                    .disabled(busy)
            } else {
                ScanButton(scanning: isScanning) { Task { await scan() } }
                    .disabled(busy)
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
        if !store.cards.isEmpty {
            ForEach(store.cards) { card in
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

    private func scan() async {
        guard !busy else { return }
        isScanning = true
        wallet.message = nil
        do {
            let url = try await scanner.scan()
            isScanning = false
            if let card = await store.submit(url: url) {
                await updateWallet(for: card, onlyIfInstalled: store.mode != .prototype)
                landOnCard(card)
            } else {
                // The punch card owns the success thunk; a tap that didn't count gets a soft "nope".
                haptics?.fire(.scanFailed)
            }
        } catch {
            isScanning = false
            let text = (error as? TapError)?.errorDescription ?? "Could not scan this tag. Please try again."
            store.message = text
            if !text.hasPrefix("Scan cancelled") { haptics?.fire(.scanFailed) }
        }
    }

    /// The person tapped a chip and iOS opened the app with its link: add the stamp, then update Wallet,
    /// exactly as after an in-app scan.
    private func openIncomingLink() async {
        guard links.url != nil, links.ticket == nil, !busy else { return }
        wallet.message = nil
        if let card = await store.submitIncoming(from: links) {
            await updateWallet(for: card, onlyIfInstalled: store.mode != .prototype)
            landOnCard(card)
        } else if store.message != nil {
            haptics?.fire(.scanFailed)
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
            loyalty.syncLive(store.cards, unanswered: store.pending?.cardId)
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
                    .symbolEffect(.variableColor.iterative.reversing, options: .repeat(.continuous), isActive: scanning)
                Text(scanning ? "Hold near the stand" : "Tap to scan")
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
        .accessibilityLabel("Scan cafe tag")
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
