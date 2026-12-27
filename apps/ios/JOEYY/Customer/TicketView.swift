import SwiftUI

/// The ticket for one free drink. Opening it uses nothing: holding the phone to the cafe's stand does, and the server
/// decides. For two minutes afterwards this is the green screen staff look for, with a moving clock that a
/// screenshot can't copy.
struct CouponDetailView: View {
    let couponID: UUID
    var inSheet = false
    @Environment(LoyaltyStore.self) private var store
    @Environment(TapStore.self) private var taps
    @Environment(TapLinkInbox.self) private var links
    @Environment(MerchantBrandingStore.self) private var branding
    @Environment(HapticsService.self) private var haptics: HapticsService?
    @Environment(\.reduceCardMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var scanner = NFCTagScanner()
    @State private var wallet = TapWallet()
    @State private var working = false
    @State private var problem: UseProblem?
    /// True for two minutes after this phone used the ticket.
    @State private var showingStaff = false
    @State private var pretendingToScan = false
    @State private var stubHeight: CGFloat = 56

    private var redemption: Redemption? { store.redemptions.first { $0.id == couponID } }
    private var theme: MerchantTheme? { redemption.map { branding.theme(for: $0.place) } }
    private var reward: String { redemption?.event.rewardTitle ?? "Reward" }
    private var offer: String { reward.asFreeReward.lowercasedFirst }
    private var isStaffScreen: Bool { showingStaff && problem == nil && redemption?.coupon?.usedAt != nil }
    /// The server's card for this ticket's cafe. Sample cafes don't have one.
    private var liveCard: LiveCard? { taps.cards.first { $0.place.id == redemption?.place.id } }
    /// This ticket's own scan, sent but not answered yet.
    private var unanswered: Bool { taps.pending?.cardId != nil && taps.pending?.cardId == liveCard?.id }

    var body: some View {
        ScrollView {
            if let entry = redemption, let coupon = entry.coupon, let theme {
                VStack(spacing: 24) {
                    if let problem {
                        problemView(problem, place: entry.place)
                    } else if isStaffScreen {
                        staffScreen(entry)
                    } else {
                        title(coupon.usedAt == nil ? "Order first, then scan the stand" : "Already used")
                        ticket(entry, usedAt: coupon.usedAt)
                        if coupon.usedAt == nil { useControls }
                    }
                }
                .foregroundStyle(isStaffScreen ? .white : theme.ink)
                .padding(24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            } else {
                PlayfulEmptyState("Ticket not found", systemImage: "ticket")
            }
        }
        .background {
            if isStaffScreen {
                Self.staffGreen.overlay { DriftingBeans(moves: !reduceMotion) }.ignoresSafeArea()
            } else if let theme {
                theme.paper.overlay { PaperGrain(ink: theme.ink) }.ignoresSafeArea()
            } else {
                AppBackground()
            }
        }
        .appNavigationTitle("")
        .toolbar {
            // The staff screen and the problem screens have their own way out.
            if inSheet, !isStaffScreen, problem == nil {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(isStaffScreen ? .white : theme?.ink)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(.visible, for: .navigationBar)
        // Nothing else to press while a queue waits: the ticket has the whole screen.
        .toolbarVisibility(.hidden, for: .tabBar)
        .task(id: redemption?.coupon?.usedAt) {
            guard let left = redemption?.coupon?.staffScreenTimeLeft(), left > 0 else { showingStaff = false; return }
            showingStaff = true
            try? await Task.sleep(for: .seconds(left))
            if !Task.isCancelled { showingStaff = false }
        }
        // While an unused ticket is open, any scan of the stand uses it, even one iPhone reads by itself.
        .onAppear { listenForScans() }
        .onChange(of: redemption?.isAvailable) { listenForScans() }
        .onDisappear { links.stopSending(to: couponID) }
        .onChange(of: links.revision) {
            guard links.ticket == couponID, let url = links.take() else { return }
            Task { await use(url: url.absoluteString) }
        }
        .alert("Scan the stand?", isPresented: $pretendingToScan) {
            Button("Pretend to scan") { pretendToScan() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This is a sample cafe with no real stand.")
        }
    }

    private static let staffGreen = Color(hex: 0x0B5F56)

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.system(.title, design: .rounded).weight(.black))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(.subheadline, design: .rounded).weight(.bold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var useControls: some View {
        VStack(spacing: 12) {
            Button(working ? "Checking..." : "Use it now", systemImage: "wave.3.right") { Task { await start() } }
                .buttonStyle(PosterButton(reward: true))
                .disabled(working)
                .accessibilityIdentifier("coupon.use")
            note("Nothing is used until you scan.")
        }
    }

    // MARK: Using it

    private func listenForScans() {
        if redemption?.isAvailable == true, redemption?.place.isLive == true { links.send(to: couponID) }
        else { links.stopSending(to: couponID) }
    }

    private func start() async {
        guard !working else { return }
        problem = nil
        guard redemption?.place.isLive == true else { pretendingToScan = true; return }
        // A scan that never got its answer goes again as it was: it may already have counted.
        if unanswered { return await use(url: nil) }
        do {
            await use(url: try await scanner.scan(prompt: "Hold near the stand to use your \(offer)."))
        } catch {
            let text = (error as? TapError)?.errorDescription ?? "Couldn't read the stand."
            if !text.hasPrefix("Scan cancelled") { show(.failed("Hold your phone close to the stand and try again.")) }
        }
    }

    private func use(url: String?) async {
        guard !working, redemption?.isAvailable == true else { return }
        working = true
        defer { working = false }
        if liveCard == nil { await taps.refresh() }
        guard let card = liveCard else { return show(.offline) }
        switch await taps.useReward(cardID: card.id, url: url) {
        case .used(let updated, let date):
            store.recordUse(of: couponID, at: date)
            store.syncLive([updated])
            finish()
            if let data = await taps.passData(for: updated) { wallet.accept(data, onlyIfInstalled: true) }
        case .wrongCafe(let text): show(.wrongCafe(text))
        case .alreadyUsed(let date):
            await taps.refresh()
            store.syncLive(taps.cards, unanswered: taps.pending?.cardId)
            show(.alreadyUsed(date))
        case .offline: show(.offline)
        case .unavailable: show(.unavailable)
        case .failed(let text): show(.failed(text))
        }
    }

    private func pretendToScan() {
        #if JOEYY_DEV
        // Screenshots and tests of the other endings: "-use-outcome wrong|offline|already".
        let arguments = ProcessInfo.processInfo.arguments
        if problem == nil, let index = arguments.firstIndex(of: "-use-outcome"), index + 1 < arguments.count {
            switch arguments[index + 1] {
            case "wrong": return show(.wrongCafe("You scanned the stand at Cloud City Coffee."))
            case "offline": return show(.offline)
            default: return show(.alreadyUsed(.now.addingTimeInterval(-3600)))
            }
        }
        #endif
        store.recordUse(of: couponID, at: .now)
        finish()
    }

    private func finish() {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.28, dampingFraction: 0.55)) {
            problem = nil
            showingStaff = true
        }
        haptics?.fire(.rewardUsed)
    }

    private func show(_ new: UseProblem) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { problem = new }
        haptics?.fire(.scanFailed)
    }

    // MARK: What people see

    private func staffScreen(_ entry: Redemption) -> some View {
        VStack(spacing: 24) {
            title("Show this to staff")
            ticket(entry, usedAt: entry.coupon?.usedAt, forStaff: true)
            note("Enjoy! This screen lasts two minutes.")
            Button("Done") { dismiss() }
                .buttonStyle(StaffDoneButton())
                .accessibilityIdentifier("coupon.done")
        }
    }

    private func problemView(_ problem: UseProblem, place: Place) -> some View {
        VStack(spacing: 20) {
            Image(systemName: problem.symbol)
                .font(.system(size: 44, weight: .black))
                .foregroundStyle(Color(hex: 0x2B1D14))
                .frame(width: 104, height: 104)
                .background(Color(hex: 0xFAF2E2), in: Circle())
                .accessibilityHidden(true)
                .padding(.top, 60)
            title(problem.title(offer: offer, place: place.name))
                .accessibilityIdentifier("coupon.problem")
            note(problem.explanation(offer: offer, place: place.name))
                .padding(.bottom, 24)
            if problem.canRetry {
                Button(working ? "Checking..." : "Try again", systemImage: "wave.3.right") { Task { await start() } }
                    .buttonStyle(PosterButton())
                    .disabled(working)
                    .accessibilityIdentifier("coupon.retry")
                note("Stand not working? Ask staff.")
            }
            Button(problem.canRetry ? "Not now" : "OK") { self.problem = nil; if !problem.canRetry { dismiss() } }
                .font(.system(.headline, design: .rounded).weight(.heavy))
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
                .disabled(working)
                .accessibilityIdentifier("coupon.dismissProblem")
        }
    }

    /// Cream card stock, like the stamp cards: it stays cream in dark mode, because paper doesn't invert.
    private func ticket(_ entry: Redemption, usedAt: Date?, forStaff: Bool = false) -> some View {
        let ink = Color(hex: 0x2B1D14)
        let shape = TicketCardShape(cornerRadius: 24, notchFromBottom: stubHeight)
        return VStack(spacing: 0) {
            MerchantCover(place: entry.place, canRetry: false)
                .frame(height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding([.horizontal, .top], 12)
            VStack(spacing: 8) {
                if forStaff || reward.asFreeReward != reward {
                    Label(forStaff ? "Free drink confirmed" : "Free", systemImage: forStaff ? "checkmark" : "gift.fill")
                        .font(.system(.headline, design: .rounded).weight(.black))
                        .foregroundStyle(usedAt == nil ? Color.onReward : .white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(forStaff ? Self.staffGreen : usedAt == nil ? Color.reward : Color(hex: 0x6B5A4A), in: Capsule())
                }
                // Big enough to read across the counter. It stops growing before a word would have to split.
                Text(reward)
                    .font(.system(size: 46, weight: .black, design: .rounded))
                    .minimumScaleFactor(0.5)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("coupon.title")
                Text(entry.place.name)
                    .font(.system(.headline, design: .rounded).weight(.bold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            VStack(spacing: 4) {
                if forStaff {
                    // The part a screenshot can't fake: staff look for the moving seconds.
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(context.date, format: .dateTime.hour().minute().second())
                            .font(.system(.largeTitle, design: .rounded).weight(.black))
                            .monospacedDigit()
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                    }
                    .accessibilityIdentifier("coupon.clock")
                }
                note(forStaff ? "Used just now" : usedAt?.usedLine ?? "Works once. Not used yet.")
                    .accessibilityIdentifier("coupon.status")
            }
            .padding(18)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .top) {
                Line().stroke(ink.opacity(0.3), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    .frame(height: 2)
                    .padding(.horizontal, 18)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stubHeight = $0 }
        }
        .fontDesign(.rounded)
        .foregroundStyle(ink)
        .environment(\.colorScheme, .light)
        .background { Color(hex: 0xFAF2E2).overlay { PaperGrain(ink: ink, strength: 1.4).environment(\.colorScheme, .light) } }
        .clipShape(shape)
        .background { shape.fill(Color(hex: 0xE2D3B8)).offset(y: 5) }
        .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 10)
        // A rubber stamp on a used ticket, over the picture so the words stay readable.
        .overlay(alignment: .top) {
            if usedAt != nil && !forStaff { UsedStamp(ink: ink).padding(.top, 36) }
        }
    }
}

/// Why a scan didn't use the ticket. In every case the reward is safe, or was already used once.
private enum UseProblem: Equatable {
    case wrongCafe(String), offline, alreadyUsed(Date?), unavailable, failed(String)

    var canRetry: Bool {
        switch self {
        // Trying again can't help when this server doesn't have free drinks yet.
        case .wrongCafe, .alreadyUsed, .unavailable: false
        case .offline, .failed: true
        }
    }

    var symbol: String {
        switch self {
        case .wrongCafe: "questionmark"
        case .offline: "wifi.exclamationmark"
        case .alreadyUsed: "cup.and.saucer.fill"
        case .unavailable, .failed: "exclamationmark"
        }
    }

    func title(offer: String, place: String) -> String {
        switch self {
        case .wrongCafe: "This one is for \(place)"
        case .offline: "We couldn't check that"
        case .alreadyUsed: "This was already used"
        case .unavailable: "Not ready here yet"
        case .failed: "That didn't work"
        }
    }

    func explanation(offer: String, place: String) -> String {
        switch self {
        case .wrongCafe(let text): "\(text) Your \(offer) is still here."
        case .offline: "Your phone couldn't reach JOEYY. Try again: it can never be used twice."
        case .alreadyUsed(let date): date.map { "\($0.usedLine), at \(place)." } ?? "It was used at \(place)."
        case .unavailable: "Free drinks can't be used in the app here yet. Your \(offer) is safe. Ask staff."
        case .failed(let text): text
        }
    }
}

extension Coupon {
    static let staffScreenLength: TimeInterval = 120

    /// Seconds left of the green staff screen, on the phone that scanned.
    func staffScreenTimeLeft(at now: Date = .now) -> TimeInterval? {
        guard usedHere == true, let usedAt else { return nil }
        let left = Self.staffScreenLength - now.timeIntervalSince(usedAt)
        return left > 0 && left <= Self.staffScreenLength ? left : nil
    }
}

/// The way back to the green screen after closing it by accident, or closing the app: on Home and Rewards while it lasts.
struct JustUsedBanner: View {
    @Environment(LoyaltyStore.self) private var store
    @State private var reopened: OpenTicket?

    private struct OpenTicket: Identifiable { let id: UUID }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            if let entry = store.redemptions.first(where: { $0.coupon?.staffScreenTimeLeft(at: context.date) != nil }) {
                RewardBanner(symbol: "checkmark", title: "\((entry.event.rewardTitle ?? "Reward").asFreeReward) confirmed",
                             detail: "Show staff", identifier: "reward.justUsed") { reopened = OpenTicket(id: entry.id) }
            }
        }
        .sheet(item: $reopened) { ticket in
            NavigationStack { CouponDetailView(couponID: ticket.id, inSheet: true) }
        }
    }
}

private struct StaffDoneButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded).weight(.black))
            .foregroundStyle(Color(hex: 0x0B5F56))
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(.white, in: .rect(cornerRadius: Chunky.radius))
            .offset(y: configuration.isPressed ? 5 : 0)
            .background(Color(hex: 0x04332E), in: .rect(cornerRadius: Chunky.radius).offset(y: 5))
            .padding(.bottom, 5)
    }
}

/// Beans floating slowly up behind the staff screen: a second sign that it's live, seen from across the counter.
private struct DriftingBeans: View {
    let moves: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moves)) { context in
            Canvas { canvas, size in
                let time = moves ? context.date.timeIntervalSinceReferenceDate : 0
                for index in 0..<9 {
                    let seed = Double(index)
                    let radius = 22 + (seed * 7).truncatingRemainder(dividingBy: 14)
                    let travel = size.height + 120
                    let y = travel - (time * (26 + seed * 4) + seed * 137).truncatingRemainder(dividingBy: travel) - 60
                    var bean = canvas
                    bean.translateBy(x: size.width * ((seed * 0.37 + 0.08).truncatingRemainder(dividingBy: 1)), y: y)
                    bean.rotate(by: .degrees(seed * 40 + time * 12))
                    bean.fill(Path(ellipseIn: CGRect(x: -radius * 0.72, y: -radius, width: radius * 1.44, height: radius * 2)),
                              with: .color(Color(hex: 0x177F73)))
                    var crease = Path()
                    crease.move(to: CGPoint(x: 0, y: -radius * 0.8))
                    crease.addCurve(to: CGPoint(x: 0, y: radius * 0.8), control1: CGPoint(x: radius * 0.5, y: -radius * 0.2),
                                    control2: CGPoint(x: -radius * 0.5, y: radius * 0.2))
                    bean.stroke(crease, with: .color(Color(hex: 0x0B5F56)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: 0, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
    }
}

/// The "USED" rubber stamp on a ticket: a tilted, double-ruled box in the cafe's ink, a little rough like real ink.
private struct UsedStamp: View {
    let ink: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill").font(.title.weight(.black))
            Text("USED").font(.system(size: 40, weight: .black, design: .rounded)).tracking(4)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(lineWidth: 5) }
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(lineWidth: 1.5).padding(8) }
        .foregroundStyle(ink)
        .background(Color(hex: 0xFAF2E2), in: RoundedRectangle(cornerRadius: 12))
        .rotationEffect(.degrees(-14))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
