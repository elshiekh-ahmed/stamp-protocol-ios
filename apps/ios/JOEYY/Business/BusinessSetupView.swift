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

/// A new owner's first card, one question at a time: its name, stamp, color and text. Signing in waits until it's published.
struct BusinessSetupView: View {
    private enum Step: Int { case name, stamp, color, text, check, live, tryIt }
    /// Where the one card being made is saved.
    private static let mine = "Your card"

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
    @State private var showingExamples = false
    /// The stamp a tap below changes. One past the last adds another.
    @State private var slot = 0
    @State private var shelf = StampShelf.drinks
    @State private var roomy = false
    @State private var pickingLogo = false
    @State private var note: String?
    /// A logo taken off for another stamp, so coming back to it doesn't mean choosing it again.
    @State private var spareLogo: Data?
    @State private var previewStamps = 4
    @State private var nameMissing = false
    @State private var typedAddress = ""
    @State private var addressing = false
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
    private var saved: ProgramDraft? { setup.card.flatMap { setup.drafts[$0] } }
    private var draft: ProgramDraft { saved ?? Self.blank }
    /// Plain paper with empty places, until a stamp is picked.
    private static let blank: ProgramDraft = {
        var draft = ProgramDraft.starter
        CardPalette.all.first { $0.name == "Ink" }?.apply(to: &draft.design.theme)
        draft.design.theme.cardMood = .light
        draft.design.theme.products = [.tokenStar]
        return draft
    }()
    private var draftBinding: Binding<ProgramDraft> {
        Binding(get: { draft }, set: { if let card = setup.card { setup.drafts[card] = $0 } })
    }
    private var theme: MerchantTheme { draft.design.theme }
    private var name: String { setup.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var shownName: String { name.isEmpty ? "Your shop" : name }
    private var stamps: Int { saved == nil ? 0 : min(previewStamps, draft.requiredPunches) }
    private var place: Place {
        .businessPreview(name: shownName, location: setup.location, requiredPunches: draft.requiredPunches,
                         reward: draft.rewardDescription.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    var body: some View {
        VStack(spacing: 0) {
            header
            switch step {
            case .name: nameStep
            case .stamp, .color, .text: make
            case .check: check
            case .live: live
            case .tryIt: PracticeView(place: place, theme: theme, onDone: finish)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.height > 700 } action: { roomy = $0 }
        .environment(\.cardLogo, logo)
        .onChange(of: setup.logoPNG, initial: true) { _, data in logo = data.flatMap(UIImage.init(data:)) }
        .background { AppBackground() }
        .trackScreen("Business setup")
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            setup = store.state.setup ?? BusinessSetup(name: store.business?.name ?? "", location: store.business?.location ?? "", logoPNG: store.business?.logoPNG)
            if let first = kinds.first { shelf = .holding(first) }
            if saved != nil || !name.isEmpty { step = .stamp }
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
        .picksLogo($pickingLogo) { setup.logoPNG = $0 }
        .sheet(isPresented: $showingExamples) { examples.environment(\.cardLogo, logo) }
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
                SetupProgress(now: step.rawValue + 1)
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
                Button("Next") { show(.stamp) }
                    .buttonStyle(PrimaryButton())
                    .disabled(name.isEmpty)
                    .accessibilityIdentifier("setup.named")
                // Publishing asks for the name again, so nobody gets stuck here.
                if name.isEmpty {
                    Button("Not sure yet") { show(.stamp) }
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

    /// Finished cards, for anyone who'd rather start from one.
    private var examples: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Spacer()
                    Button("Close") { showingExamples = false }
                        .font(.system(.body, design: .rounded).weight(.heavy))
                        .buttonStyle(TextButton())
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("setup.examples.close")
                }
                title("Start from an example")
                Text("You can change everything on it.")
                    .font(.system(.body, design: .rounded).weight(.semibold)).foregroundStyle(Color.muted)
                ReadyCardGrid(group: $group, drafts: [:], name: shownName, onlyProducts: true) { card in
                    setup.card = Self.mine
                    setup.drafts = [Self.mine: card.draft(from: .starter)]
                    setup.ownColor = true
                    setup.ownReward = nil
                    let kinds = StampKind.on(draft.design.theme)
                    settleLogo(kinds)
                    slot = 0
                    if let first = kinds.first { shelf = .holding(first) }
                    previewStamps = 4
                    note = nil
                    showingExamples = false
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background { AppBackground() }
    }

    private var kinds: [StampKind] { saved.map { StampKind.on($0.design.theme) } ?? [] }

    /// Fills the outlined place. A stamp that's already on the card comes off, unless it's the only one.
    private func pick(_ kind: StampKind) {
        var kinds = kinds
        note = nil
        if let index = kinds.firstIndex(of: kind) {
            if slot >= kinds.count { slot = index; return }
            guard kinds.count > 1 else {
                if kind.isLogo { pickingLogo = true }
                return
            }
            return remove(index)
        }
        if slot < kinds.count { kinds[slot] = kind } else { kinds.append(kind) }
        if let other = kinds.first(where: { StampKind.clash(kind, with: [$0]) }) {
            note = "A card fits one cream seal, so \(kind.isLogo ? "your logo" : "the \(kind.name.lowercased())") replaced \(other.isLogo ? "your logo" : "the \(other.name.lowercased())")."
            kinds.removeAll { $0 == other }
        }
        apply(kinds)
        slot = self.kinds.firstIndex(of: kind) ?? 0
        if kind.isLogo, setup.logoPNG == nil { pickingLogo = true }
    }

    private func remove(_ index: Int) {
        var kinds = kinds
        guard kinds.count > 1, kinds.indices.contains(index) else { return }
        kinds.remove(at: index)
        note = nil
        apply(kinds)
        slot = kinds.count - 1
    }

    private func select(_ index: Int) {
        note = nil
        slot = index
        if kinds.indices.contains(index) { shelf = .holding(kinds[index]) }
    }

    private func apply(_ kinds: [StampKind]) {
        var draft = draft
        StampKind.set(kinds, on: &draft.design)
        if let first = kinds.first {
            if setup.ownColor != true {
                CardPalette.all.first { $0.name == first.palette }?.apply(to: &draft.design.theme)
                draft.design.theme.cardMood = first.mood
            }
            if setup.ownReward != true { draft.rewardDescription = first.reward }
        }
        settleLogo(kinds)
        previewStamps = min(4, draft.requiredPunches - 1)
        setup.card = Self.mine
        setup.drafts = [Self.mine: draft]
    }

    /// A shape like the scissors is printed where a logo would be, so the logo steps aside while one is on the card.
    private func settleLogo(_ kinds: [StampKind]) {
        if kinds.contains(where: { $0.isPrinted && !$0.isLogo }) {
            if let logo = setup.logoPNG { spareLogo = logo; setup.logoPNG = nil }
        } else if setup.logoPNG == nil { setup.logoPNG = spareLogo }
    }

    private func nameField(_ label: String, showsLabel: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if showsLabel { Text(label).font(.system(.subheadline, design: .rounded).weight(.heavy)) }
            TextField("Business name", text: $setup.name)
                .font(.system(.body, design: .rounded).weight(.bold))
                .textContentType(.organizationName)
                .submitLabel(step == .name ? .next : .done)
                .onSubmit { if step == .name, !name.isEmpty { show(.stamp) } }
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
                    LargeTextPreview(tap: tryStamp) { PunchCard(place: place, stamps: stamps, themeOverride: theme) } words: { if step != .stamp { hint } }
                    if step == .stamp, saved != nil {
                        ScrollView(.horizontal) { slots.padding(.horizontal, 20) }.scrollIndicators(.hidden)
                    }
                    tray
                }
                .padding(.top, 10)
            }
        } else {
            FittedPreview { preview }
                .padding(.horizontal, 20)
                .padding(.top, 10)
            if step == .stamp { slots.padding(.top, 8).padding(.bottom, 10) } else { hint }
            tray
        }
    }

    /// Why the button doesn't work yet, said on the button itself.
    private var problem: String? {
        if saved == nil { return "Pick a stamp first" }
        guard step == .text else { return nil }
        do { _ = try draft.validated() } catch PartnerError.missingReward { return "Type a reward first" } catch { return error.localizedDescription }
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

    private var slots: some View {
        StampSlots(kinds: kinds, theme: theme, slot: slot, select: { select($0) }, remove: { remove($0) })
    }

    private var question: String {
        switch step {
        case .stamp: !kinds.isEmpty && slot >= kinds.count ? "Add another stamp" : "Pick your stamp"
        case .color: "Pick your color"
        default: "What do they get for free?"
        }
    }

    private var colorBinding: Binding<MerchantTheme> {
        Binding(get: { theme }, set: { draftBinding.wrappedValue.design.theme = $0; setup.ownColor = true })
    }
    private var rewardBinding: Binding<ProgramDraft> {
        Binding(get: { draft }, set: { new in
            if new.rewardDescription != draft.rewardDescription { setup.ownReward = true }
            draftBinding.wrappedValue = new
        })
    }

    private var tray: some View {
        VStack(alignment: .leading, spacing: 10) {
            let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
            layout {
                Text(note ?? question)
                    .font(.system(note == nil ? .title3 : .subheadline, design: .rounded).weight(note == nil ? .black : .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("setup.question")
                if !large { Spacer(minLength: 8) }
                if step == .stamp {
                    let onLogo = kinds.indices.contains(slot) && kinds[slot].isLogo
                    Button(onLogo ? (logo == nil ? "Add logo" : "Change logo") : "See examples") { if onLogo { pickingLogo = true } else { showingExamples = true } }
                        .font(.system(.subheadline, design: .rounded).weight(.heavy))
                        .buttonStyle(TextButton())
                        .fixedSize()
                        .accessibilityIdentifier(onLogo ? "stamp.logo" : "setup.examples")
                }
            }
            .frame(minHeight: 44)
            Group {
                switch step {
                case .stamp:
                    StampChoices(theme: theme, chosen: kinds, shelf: $shelf, roomy: roomy) { pick($0) }
                case .color:
                    VStack(alignment: .leading, spacing: 10) {
                        Text(setup.ownColor == true ? "You can change it any time." : "We picked one that goes with your stamp.")
                            .font(.system(.subheadline, design: .rounded).weight(.semibold)).foregroundStyle(Color.muted)
                        ColorChoices(theme: colorBinding, hasPhoto: false)
                    }
                default:
                    VStack(alignment: .leading, spacing: 12) {
                        RewardChoices(draft: rewardBinding, typing: $typing, showsRange: false)
                        if !typing {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Lettering for your name")
                                    .font(.system(.body, design: .rounded).weight(.heavy))
                                    .accessibilityAddTraits(.isHeader)
                                LetteringChoices(theme: draftBinding.design.theme)
                            }
                        }
                    }
                }
            }
            // The same height while a question is open, so the card above never jumps.
            .frame(maxWidth: .infinity, minHeight: typing || large ? nil : 222, alignment: .top)
            // The card gives way, not the choices.
            .fixedSize(horizontal: false, vertical: true)
            if !typing {
                let row = large ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
                row {
                    // Beside Next, where people look once they've picked a stamp.
                    if step == .stamp, !kinds.isEmpty, slot < kinds.count, kinds.count < CardProduct.limit {
                        Button("+ Add another") { select(kinds.count) }
                            .buttonStyle(TintedButton())
                            .accessibilityLabel("Add another stamp")
                            .accessibilityIdentifier("stamp.add")
                    }
                    Button(problem ?? "Next") { show(step == .stamp ? .color : step == .color ? .text : .check) }
                        .buttonStyle(PrimaryButton())
                        .disabled(problem != nil)
                        .accessibilityIdentifier("setup.next")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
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
                        Button("Change") { show(.text) }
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
                        Text("Address (optional)").font(.system(.subheadline, design: .rounded).weight(.heavy))
                        LocationField(location: $setup.location, unsaved: $typedAddress, isTyping: $addressing)
                        Text("Helps customers find you.")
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
            if !naming && !addressing {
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

    /// An address typed in full counts, even when no suggestion was picked. The to-do list only asks when there is none.
    private func keepTypedAddress() {
        if !typedAddress.isEmpty { setup.location = typedAddress }
        typedAddress = ""
        addressing = false
    }

    private func show(_ next: Step) {
        keepTypedAddress()
        typing = false
        naming = false
        note = nil
        slot = max(0, min(slot, kinds.count - 1))
        step = next
    }

    private func back() {
        switch step {
        case .name: onDone()
        case .stamp: show(.name)
        case .color: show(.stamp)
        case .text: show(.color)
        default: show(.text)
        }
    }

    private func finish() {
        store.saveSetup(nil)
        onDone()
    }

    private func publish(replacing replace: Bool = false) {
        keepTypedAddress()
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

/// Where the owner is, by name.
private struct SetupProgress: View {
    let now: Int
    private let steps = ["Name", "Stamp", "Color", "Text", "Publish"]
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
