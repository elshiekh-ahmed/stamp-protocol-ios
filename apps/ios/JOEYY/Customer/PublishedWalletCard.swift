#if JOEYY_DEV
import PassKit
import SwiftUI

/// Test app only: puts a card made on the business side into Apple Wallet. The server draws and signs it with the demo
/// stamps on this phone. After every stamp, claim and used reward the new card replaces the one in Wallet.
struct PublishedWalletCard: View {
    let place: Place
    let stamps: Int
    let rewards: Int
    @Environment(\.businessAPI) private var api
    @Environment(\.openURL) private var openURL
    @State private var wallet = TapWallet()
    @State private var installed: PKPass?
    @State private var loading = false
    /// Replacing the card in Wallet. It keeps going after this page closes.
    @State private var refreshing: Task<Void, Never>?
    @State private var updating = false
    /// What the card in Wallet shows, once it's known to be right.
    @State private var shown: Counts?
    @Environment(\.scenePhase) private var scenePhase
    @State private var problem: String?

    /// A published card whose stamps are demo ones. A cafe with a stand has its own Wallet card.
    static func shows(for place: Place) -> Bool {
        place.id.hasPrefix(LiveCafes.idPrefix) && !place.isLive && UUID(uuidString: place.clientID) != nil
    }

    private struct Counts: Equatable { let stamps, rewards: Int }
    private var counts: Counts { Counts(stamps: stamps, rewards: rewards) }

    var body: some View {
        VStack(spacing: 10) {
            if let installed {
                Button(updating ? "Updating your Wallet card…" : "See it in Wallet", systemImage: "wallet.pass.fill") {
                    if let url = installed.passURL { openURL(url) }
                }
                .font(.system(.headline, design: .rounded))
                .frame(maxWidth: .infinity, minHeight: 48)
                .accessibilityIdentifier("detail.wallet.open")
            } else {
                AddPassButton { Task { await update(adding: true) } }
                    .frame(height: 50)
                    .clipShape(.rect(cornerRadius: 16))
                    .opacity(loading ? 0.5 : 1)
                    .disabled(loading)
                    .accessibilityIdentifier("detail.wallet.add")
            }
            if let problem {
                Text(problem)
                    .font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("detail.wallet.problem")
            }
        }
        .frame(maxWidth: .infinity)
        // Runs when the page opens too, which catches a reward used on another page.
        .onChange(of: counts, initial: true) { refresh() }
        // Coming back after an update that didn't make it.
        .onChange(of: scenePhase) { if scenePhase == .active, shown != counts, !updating { refresh() } }
        .sheet(item: $wallet.presentation, onDismiss: {
            wallet.finished()
            installed = wallet.installed(place.clientID)
        }) { item in
            AddLoyaltyPassSheet(pass: item.pass) { wallet.presentation = nil }
        }
    }

    /// The server takes a few seconds to draw the card, and people leave for Wallet sooner than that. So iOS is asked for
    /// time to finish, and closing the page doesn't stop it. Only a newer stamp does.
    private func refresh() {
        refreshing?.cancel()
        installed = wallet.installed(place.clientID)
        guard installed != nil else { return }
        updating = true
        refreshing = Task {
            let extra = UIApplication.shared.beginBackgroundTask(withName: "Wallet card")
            await update(adding: false)
            if !Task.isCancelled { updating = false }
            UIApplication.shared.endBackgroundTask(extra)
        }
    }

    private func update(adding: Bool) async {
        guard let id = UUID(uuidString: place.clientID) else { return }
        loading = adding
        defer { loading = false }
        problem = nil
        do {
            let data = try await api.walletCard(for: id, stamps: stamps, rewards: rewards)
            // A newer stamp has started its own update.
            try Task.checkCancellation()
            wallet.message = nil
            wallet.accept(data, onlyIfInstalled: !adding)
            installed = wallet.installed(place.clientID)
            if wallet.replaced { shown = counts }
            // A card already in Wallet that couldn't be replaced has to say so, or it just looks stuck.
            if wallet.presentation == nil, installed == nil || !wallet.replaced { problem = wallet.message }
        } catch is CancellationError {
        } catch AuthError.server(let code, _) where code == "notFound" {
            problem = "The test server can't make Wallet cards yet."
        } catch {
            problem = adding ? "Couldn't make the Wallet card. Check your connection and try again."
                : "The card in Wallet wasn't updated. Open this page again when you're online."
        }
    }
}

/// Apple's own button, in the phone's language.
private struct AddPassButton: UIViewRepresentable {
    let action: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeUIView(context: Context) -> PKAddPassButton {
        let button = PKAddPassButton(addPassButtonStyle: .black)
        button.addTarget(context.coordinator, action: #selector(Coordinator.pressed), for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: PKAddPassButton, context: Context) { context.coordinator.action = action }

    @MainActor final class Coordinator: NSObject {
        var action: @MainActor () -> Void
        init(action: @escaping @MainActor () -> Void) { self.action = action }
        @objc func pressed() { action() }
    }
}
#endif
