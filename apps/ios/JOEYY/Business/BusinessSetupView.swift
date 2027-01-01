import SwiftUI

/// What's left after making a card, in the order it helps. Saved by name.
enum StartStep: String, CaseIterable, Identifiable {
    case card, tryIt, stand, location, logo
    var id: String { rawValue }

    var title: String {
        switch self {
        case .card: "Publish your card"
        case .tryIt: "Try it as a customer"
        case .stand: "Put your stand on the counter"
        case .location: "Add your address"
        case .logo: "Add your logo"
        }
    }

    var detail: String {
        switch self {
        case .card: "So customers can find it in Search"
        case .tryIt: "See what they see"
        case .stand: "Next to where people pay"
        case .location: "So customers can find you"
        case .logo: "Shows when customers open your card"
        }
    }

    var action: String {
        switch self {
        case .card: "Finish your card"
        case .tryIt: "Try it"
        case .stand: "It's on the counter"
        case .location: "Add address"
        case .logo: "Choose logo"
        }
    }
}

/// A new owner's first card: name it, pick one, make it yours, and sign in only to publish it.
struct BusinessSetupView: View {
    private enum Step: Int { case name, pick, reward, items, color, check, live, tryIt }

    let onDone: () -> Void
    @Environment(PartnerStore.self) private var store
    @Environment(AccountStore.self) private var accounts
    @Environment(\.businessAPI) private var api
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.reduceCardMotion) private var reduceMotion
    @State private var setup = BusinessSetup()
    @State private var step = Step.name
    @State private var hasLoaded = false
    @State private var group = ReadyCard.Group.all
    @State private var previewStamps = 4
    @State private var nameMissing = false
    @State private var logoMissing = false
    @State private var publishing = false
    @State private var signingIn = false
    @State private var replacing: String?
    @State private var failure: String?
    @State private var party = 0
    @State private var logo: UIImage?
    @FocusState private var typing: Bool
    @FocusState private var naming: Bool

    private var large: Bool { typeSize.isAccessibilitySize }
    private var draft: ProgramDraft { setup.card.flatMap { setup.drafts[$0] } ?? .starter }
    private var draftBinding: Binding<ProgramDraft> {
        Binding(get: { draft }, set: { if let card = setup.card { setup.drafts[card] = $0 } })
    }
    private var theme: MerchantTheme { draft.design.theme }
    private var name: String { setup.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var shownName: String { name.isEmpty ? "Your shop" : name }
    private var stamps: Int { min(previewStamps, draft.requiredPunches) }
    private var place: Place {
        .businessPreview(name: shownName, location: setup.location, requiredPunches: draft.requiredPunches,
                         reward: draft.rewardDescription.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    /// Only cards that were really changed are called a draft.
    private var changed: [String: ProgramDraft] {
        setup.drafts.filter { id, draft in draft != ReadyCard.all.first { $0.id == id }?.draft(from: .starter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            switch step {
            case .name: nameStep
            case .pick: pick
            case .reward, .items, .color: make
            case .check: check
            case .live: live
            case .tryIt: PracticeView(place: place, theme: theme, onDone: finish)
            }
        }
        .environment(\.cardLogo, logo)
        .onChange(of: setup.logoPNG, initial: true) { _, data in logo = data.flatMap(UIImage.init(data:)) }
        .background { AppBackground() }
        .trackScreen("Business setup")
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            setup = store.state.setup ?? BusinessSetup(name: store.business?.name ?? "", location: store.business?.location ?? "", logoPNG: store.business?.logoPNG)
            if setup.card != nil, setup.card.flatMap({ setup.drafts[$0] }) != nil { step = .reward } else if !name.isEmpty { step = .pick }
        }
        // The card is published by then, and there's nothing left to keep.
        .onChange(of: setup) { if step.rawValue < Step.live.rawValue { store.saveSetup(setup) } }
        .sheet(isPresented: $signingIn, onDismiss: {
            if accounts.account(for: .partner) != nil { publish() }
        }) {
            SignInView(role: .partner) { signingIn = false }
        }
        .confirmationDialog(
            "Replace \(replacing ?? "your other business")?",
            isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } }), titleVisibility: .visible
        ) {
            Button("Replace it", role: .destructive) { publish(replacing: true) }
                .accessibilityIdentifier("card.replace")
        } message: {
            Text(PartnerError.replaceMessage(replacing))
        }
        .asksForMissingLogo($logoMissing) {
            setup.logoPNG = $0
            publish()
        } onStar: {
            draftBinding.wrappedValue.useStarForLogo()
            publish()
        }
        .alert("Couldn't publish the card", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    // MARK: Steps

    @ViewBuilder private var header: some View {
        if step.rawValue < Step.live.rawValue {
            HStack(spacing: 8) {
                Button(action: back) {
                    Image(systemName: "chevron.left").font(.title3.weight(.heavy)).foregroundStyle(Color.primary)
                        .frame(width: 36, height: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
                .accessibilityIdentifier("setup.back")
                SetupProgress(now: step == .name ? 1 : step == .pick ? 2 : step == .check ? 4 : 3)
                BugReportButton()
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
            .padding(.top, 8)
            .disabled(publishing)
        }
    }

    private func title(_ text: String) -> some View {
        PageTitle(text: text, size: 32).accessibilityIdentifier("heading.setup")
    }

    /// The name comes first, so every card after this is already theirs.
    private var nameStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                title("What's your business called?")
                nameField("Business name", showsLabel: false)
                if !large { ReadyCardFan(name: shownName).padding(.top, 6) }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { naming = name.isEmpty }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 2) {
                Button("Next") { show(.pick) }
                    .buttonStyle(PrimaryButton())
                    .disabled(name.isEmpty)
                    .accessibilityIdentifier("setup.named")
                // Publishing asks for the name again, so nobody gets stuck here.
                if name.isEmpty {
                    Button("Not sure yet") { show(.pick) }
                        .font(.system(.subheadline, design: .rounded).weight(.heavy))
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("setup.unnamed")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background { AppBackground() }
        }
    }

    private var pick: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                title("Pick a card")
                ReadyCardGrid(group: $group, drafts: changed, name: shownName) { card in
                    if setup.drafts[card.id] == nil { setup.drafts[card.id] = card.draft(from: .starter) }
                    setup.card = card.id
                    previewStamps = 4
                    show(.reward)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func nameField(_ label: String, showsLabel: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if showsLabel { Text(label).font(.system(.subheadline, design: .rounded).weight(.heavy)) }
            TextField("Business name", text: $setup.name)
                .font(.system(.body, design: .rounded).weight(.bold))
                .textContentType(.organizationName)
                .submitLabel(step == .name ? .next : .done)
                .onSubmit { if step == .name, !name.isEmpty { show(.pick) } }
                .focused($naming)
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .background(Color.surface, in: .rect(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(nameMissing ? Color.primary : Color.rule, lineWidth: 1.5) }
                .accessibilityLabel(label)
                .accessibilityIdentifier("business.name")
                .onChange(of: setup.name) {
                    nameMissing = false
                    if setup.name.count > Business.nameLimit { setup.name = String(setup.name.prefix(Business.nameLimit)) }
                }
            if nameMissing {
                Label("Add your business name first.", systemImage: "exclamationmark.circle.fill")
                    .font(.system(.footnote, design: .rounded).weight(.bold))
                    .accessibilityIdentifier("setup.nameMissing")
            } else if setup.name.count >= Business.nameLimit - 10 {
                Text(setup.name.count < Business.nameLimit ? "\(setup.name.count) of \(Business.nameLimit) letters" : "That's the longest a name can be: \(Business.nameLimit) letters.")
                    .font(.system(.footnote, design: .rounded).weight(.bold))
                    .foregroundStyle(Color.muted)
                    .monospacedDigit()
                    .accessibilityIdentifier("setup.nameLength")
            }
        }
    }

    @ViewBuilder private var make: some View {
        if large {
            ScrollView {
                VStack(spacing: 12) {
                    LargeTextPreview(tap: tryStamp) { PunchCard(place: place, stamps: stamps, themeOverride: theme) } words: { hint }
                    tray
                }
                .padding(.top, 10)
            }
        } else {
            FittedPreview { preview }
                .padding(.horizontal, 20)
                .padding(.top, 10)
            hint
            tray
        }
    }

    /// Why the buttons don't work yet.
    private var problem: String? {
        do { _ = try draft.validated() } catch PartnerError.missingReward { return "Type a reward first." } catch { return error.localizedDescription }
        return nil
    }

    private func tryStamp() { previewStamps = stamps >= draft.requiredPunches ? 0 : stamps + 1 }

    private var preview: some View {
        PunchCard(place: place, stamps: stamps, themeOverride: theme)
            .frame(maxWidth: 420)
            .onTapGesture(perform: tryStamp)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("card.preview")
    }

    private var hint: some View {
        Button(action: tryStamp) {
            Text(stamps >= draft.requiredPunches ? "Start again" : "Tap the card to try a stamp")
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .foregroundStyle(Color.muted)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("card.addStamp")
    }

    private var question: String {
        switch step {
        case .reward: "What do they get?"
        case .items: theme.products == nil ? "What does a stamp look like?" : "What goes on the card?"
        default: "What color?"
        }
    }

    private var tray: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(question)
                .font(.system(.title3, design: .rounded).weight(.black))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("setup.question")
            Group {
                switch step {
                case .reward: RewardChoices(draft: draftBinding, typing: $typing)
                case .items:
                    if theme.products == nil { PunchPicker(theme: draftBinding.design.theme) } else { ItemChoices(theme: draftBinding.design.theme) { setup.logoPNG = $0 } }
                default: ColorChoices(theme: draftBinding.design.theme, hasPhoto: false)
                }
            }
            // One height for every question, so the card above never jumps.
            .frame(maxWidth: .infinity, minHeight: typing || large ? nil : 196, alignment: .top)
            if !typing {
                Button(step == .color ? "Looks good" : "Next") { show(step == .reward ? .items : step == .items ? .color : .check) }
                    .buttonStyle(PrimaryButton())
                    .disabled(problem != nil)
                    .accessibilityIdentifier("setup.next")
                if let problem {
                    // In the place of Skip, so nothing moves.
                    Text(problem)
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundStyle(Color.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("setup.problem")
                } else if step != .color {
                    Button("Skip, it looks good already") { show(.check) }
                        .font(.system(.subheadline, design: .rounded).weight(.heavy))
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("setup.skip")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 8)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24).fill(Color.surface)
                .shadow(color: .black.opacity(0.1), radius: 6, y: -2)
                .ignoresSafeArea(edges: .bottom)
        }
        .sensoryFeedback(.selection, trigger: theme) { _, _ in Haptic.on }
    }

    private var check: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                title("Ready to publish?")
                let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(spacing: 16))
                layout {
                    SmallCard { BusinessCardTile(name: shownName, location: "", reward: place.rewardDescription, requiredPunches: draft.requiredPunches, design: draft.design, stamps: 0) }
                        .frame(width: 104)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Collect \(draft.requiredPunches) stamps for \(place.rewardDescription.withArticle)")
                            .font(.system(.title3, design: .rounded).weight(.black))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("setup.promise")
                        Button("Change") { show(.reward) }
                            .font(.system(.body, design: .rounded).weight(.heavy))
                            .buttonStyle(TextButton())
                            .frame(minHeight: 44)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .chunkySurface()
                VStack(alignment: .leading, spacing: 18) {
                    nameField("Business name")
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Address").font(.system(.subheadline, design: .rounded).weight(.heavy))
                        LocationField(location: $setup.location)
                        Text("Helps customers find you. You can add it later.")
                            .font(.system(.footnote, design: .rounded)).foregroundStyle(Color.muted)
                    }
                }
                .padding(16)
                .chunkySurface()
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(publishing)
        .safeAreaInset(edge: .bottom) {
            if !naming {
                Button { publish() } label: {
                    if publishing { HStack(spacing: 10) { ProgressView(); Text("Publishing…") } }
                    else { Text(accounts.account(for: .partner) == nil ? "Sign in and publish" : "Publish") }
                }
                .buttonStyle(PrimaryButton())
                .disabled(publishing)
                .accessibilityIdentifier("setup.publish")
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background { AppBackground() }
            }
        }
    }

    private var live: some View {
        ScrollView {
            VStack(spacing: 22) {
                PunchCard(place: place, stamps: 0, themeOverride: theme)
                    .frame(maxWidth: 260)
                    .overlay { if !reduceMotion { ConfettiBurst(trigger: party, colors: [StampSpot.free, theme.solid, .white]).allowsHitTesting(false) } }
                VStack(spacing: 8) {
                    title("Your card is live").multilineTextAlignment(.center)
                    Text("Customers can find it in Search. Now see what they'll see.")
                        .foregroundStyle(Color.muted).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 36)
            .padding(.bottom, 24)
        }
        .onAppear { party += 1 }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 2) {
                Button("Try it as a customer") { show(.tryIt) }
                    .buttonStyle(PrimaryButton())
                    .accessibilityIdentifier("setup.try")
                Button("Later", action: finish)
                    .font(.system(.subheadline, design: .rounded).weight(.heavy))
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("setup.later")
            }
            .padding(.horizontal, 20)
            .background { AppBackground() }
        }
    }

    // MARK: Moving along

    private func show(_ next: Step) {
        typing = false
        naming = false
        step = next
    }

    private func back() {
        switch step {
        case .name: onDone()
        case .pick: show(.name)
        case .reward: show(.pick)
        case .items: show(.reward)
        case .color: show(.items)
        default: show(.color)
        }
    }

    private func finish() {
        store.saveSetup(nil)
        onDone()
    }

    private func publish(replacing replace: Bool = false) {
        guard !name.isEmpty else {
            nameMissing = true
            naming = true
            return
        }
        guard !draft.needsLogo(setup.logoPNG) else { logoMissing = true; return }
        guard accounts.account(for: .partner) != nil else { signingIn = true; return }
        guard !publishing else { return }
        naming = false
        publishing = true
        Task {
            defer { publishing = false }
            do {
                let token = try await accounts.accessToken(for: .partner)
                try store.saveBusiness(name: name, location: setup.location, logoPNG: setup.logoPNG)
                try await store.publishOnline(draft, api: api, token: token, replacing: replace)
                show(.live)
            } catch PartnerError.accountHasBusiness(let name) {
                replacing = name
            } catch AuthError.signedOut {
                await accounts.signOut(.partner)
                failure = "You were signed out. Press the button to sign in again. Your card is still here."
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// Where the owner is: four named steps.
private struct SetupProgress: View {
    let now: Int
    private let steps = ["Name", "Pick", "Design", "Publish"]
    @Environment(\.appAccent) private var accent

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, title in
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(index < now ? accent.solidColor : Color.rule).frame(height: 5)
                    Text(title)
                        .font(.system(.caption, design: .rounded).weight(.heavy))
                        .foregroundStyle(index < now ? Color.primary : Color.muted)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(now) of \(steps.count), \(steps[now - 1])")
    }
}

/// The owner's own card from a customer's side. These stamps are never saved.
struct PracticeView: View {
    let place: Place
    let theme: MerchantTheme
    var cover: UIImage?
    let onDone: () -> Void
    @Environment(PartnerStore.self) private var store
    @State private var stamps = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 8) {
                    PageTitle(text: stamps == 0 ? "Scan at the stand" : "That's all they do", size: 32)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("heading.practice")
                    Text(stamps == 0 ? "Customers hold their phone near it after they pay." : "Each visit adds one. Practice stamps never count.")
                        .foregroundStyle(Color.muted).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                PunchCard(place: place, stamps: stamps, themeOverride: theme, coverOverride: cover).frame(maxWidth: 290)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 32)
            .padding(.bottom, 24)
        }
        .background { AppBackground() }
        .trackScreen("Practice scan")
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 2) {
                if stamps == 0 {
                    Button("Practice scan", action: scan)
                        .buttonStyle(PrimaryButton())
                        .accessibilityIdentifier("practice.scan")
                } else {
                    Button("Done", action: onDone)
                        .buttonStyle(PrimaryButton())
                        .accessibilityIdentifier("practice.done")
                    Button("Add another", action: scan)
                        .font(.system(.subheadline, design: .rounded).weight(.heavy))
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityIdentifier("practice.another")
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            .background { AppBackground() }
        }
    }

    private func scan() {
        stamps = stamps >= place.requiredPunches ? 1 : stamps + 1
        store.finish(.tryIt)
    }
}
