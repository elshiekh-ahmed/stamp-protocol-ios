import SwiftUI

struct OverviewView: View {
    @Environment(PartnerStore.self) private var store
    @Environment(\.appAccent) private var accent
    @Binding var tab: BusinessTab
    let onFinishCard: () -> Void
    @State private var period = ReportPeriod.month
    @State private var practicing = false

    /// Activity only comes from the sample so far, and a page of zeros helps nobody.
    private var hasActivity: Bool { store.isSample || store.summary(for: .all).punches > 0 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        PageHeader("Overview", identifier: "heading.overview")
                        if let business = store.business {
                            HStack(spacing: 12) {
                                if business.logoPNG != nil { LogoView(data: business.logoPNG, name: business.name, size: 40) }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(business.name)
                                        .font(.system(.headline, design: .rounded).weight(.bold))
                                        .foregroundStyle(Color.primary)
                                    if !business.location.isEmpty {
                                        Text(business.location)
                                            .font(.caption)
                                            .foregroundStyle(Color.muted)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                    }

                    // What to do next comes before the card itself.
                    if !hasActivity { GettingStarted(act: act) }

                    if let program = store.currentProgram, let business = store.business {
                        VStack(alignment: .leading, spacing: 10) {
                            Button { tab = .card } label: {
                                // Small enough to leave the numbers in view.
                                FittedPreview {
                                    BusinessCardTile(
                                        name: business.name, location: business.location,
                                        reward: program.rewardDescription, requiredPunches: program.requiredPunches,
                                        design: program.design,
                                        detail: "\(program.requiredPunches) stamps / Version \(program.version) live"
                                    )
                                }
                                .frame(height: 250)
                            }
                            .buttonStyle(CardPressStyle(allowsMotion: program.design.theme.allowsMotion))
                            .accessibilityIdentifier("overview.program")
                            if store.cardsFinishingOlderVersions > 0 {
                                Text("\(store.cardsFinishingOlderVersions) cards still finishing older versions")
                                    .font(.footnote)
                                    .foregroundStyle(Color.muted)
                                    .accessibilityIdentifier("overview.finishing")
                            }
                        }
                    }

                    if store.currentProgram != nil, store.rewardsWaiting > 0 {
                        Notice(
                            symbol: "gift",
                            title: "\(store.rewardsWaiting) rewards to redeem",
                            message: store.customersWithStackedRewards > 0
                                ? "Full cards roll over to a new card at the next stamp, so rewards can stack. \(store.customersWithStackedRewards) customers have more than one waiting."
                                : "Full cards roll over to a new card at the next stamp, so rewards keep waiting until they're redeemed."
                        )
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("overview.rewardsWaiting")
                    }

                    if hasActivity {
                        VStack(alignment: .leading, spacing: 18) {
                            SectionHeading(title: "Activity", detail: period.title)
                            Picker("Period", selection: $period) {
                                ForEach(ReportPeriod.allCases) { option in
                                    Text(option.rawValue).tag(option)
                                        .accessibilityLabel(option.title)
                                }
                            }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("overview.period")

                            let summary = store.summary(for: period)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                                MetricTile(
                                    title: "Cardholders", value: summary.enrolledCardholders,
                                    caption: "Lifetime", identifier: "enrolled"
                                )
                                MetricTile(title: "Stamps", value: summary.punches, caption: period.title, identifier: "punches")
                                MetricTile(
                                    title: "Rewards earned", value: summary.rewardsEarned,
                                    caption: period.title, identifier: "earned"
                                )
                                MetricTile(
                                    title: "Rewards redeemed", value: summary.rewardsRedeemed,
                                    caption: period.title, identifier: "redeemed"
                                )
                            }
                            Text("Stamps and rewards are recorded when customers collect at checkout. These figures come from sample data stored on this device.")
                                .font(.footnote)
                                .foregroundStyle(Color.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(20)
                        .background(Color.surface, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(24)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .background { AppBackground() }
            .toolbar(.hidden, for: .navigationBar)
            .trackScreen("Overview")
            .fullScreenCover(isPresented: $practicing) {
                if let business = store.business, let program = store.currentProgram {
                    PracticeView(
                        place: .businessPreview(name: business.name, location: business.location, requiredPunches: program.requiredPunches,
                                                reward: program.rewardDescription),
                        theme: program.design.theme, cover: program.design.coverJPEG.flatMap(UIImage.init(data:))
                    ) { practicing = false }
                }
            }
        }
    }

    private func act(on step: StartStep) {
        switch step {
        case .card: if store.currentProgram == nil { onFinishCard() } else { tab = .card }
        case .tryIt: if store.currentProgram == nil { onFinishCard() } else { practicing = true }
        case .stand: store.finish(.stand)
        case .location, .logo: tab = .business
        }
    }
}

private struct MetricTile: View {
    let title: String
    let value: Int
    let caption: String
    let identifier: String
    @Environment(\.appAccent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(Color.muted)
            Text(value, format: .number)
                .font(.title.weight(.medium).monospacedDigit())
                .foregroundStyle(accent.color)
                .contentTransition(.numericText())
            Text(caption).font(.caption).foregroundStyle(Color.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.rule))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("overview.metric.\(identifier)")
    }
}

/// A short list with one clear next step, until the business is ready for customers.
private struct GettingStarted: View {
    let act: (StartStep) -> Void
    @Environment(PartnerStore.self) private var store

    var body: some View {
        let done = StartStep.allCases.filter(store.isDone), next = StartStep.allCases.first { !store.isDone($0) }
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(next.map { "Next: \($0.title.lowercasedFirst)" } ?? "You're all set")
                    .font(.system(.title3, design: .rounded).weight(.black))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("overview.next")
                Text(next.map { "\($0.detail)." } ?? "Customers can collect stamps. Their activity isn't shown here yet.")
                    .foregroundStyle(Color.muted)
                if let next {
                    Button(next.action) { act(next) }
                        .buttonStyle(PrimaryButton())
                        .padding(.top, 8)
                        .accessibilityIdentifier(next == .card ? "overview.design" : "overview.do")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .chunkySurface()

            VStack(alignment: .leading, spacing: 4) {
                Text("Getting started").font(.system(.title3, design: .rounded).weight(.black)).accessibilityAddTraits(.isHeader)
                Text("\(done.count) of \(StartStep.allCases.count) done")
                    .font(.system(.footnote, design: .rounded).weight(.semibold)).foregroundStyle(Color.muted)
                    .accessibilityIdentifier("overview.progress")
                ForEach(StartStep.allCases) { step in
                    let isDone = done.contains(step)
                    if step != StartStep.allCases.first { Divider() }
                    Button { act(step) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                                .font(.title2).foregroundStyle(isDone ? Color.reward : Color.muted)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title).font(.system(.body, design: .rounded).weight(.bold))
                                    .foregroundStyle(isDone ? Color.muted : Color.primary)
                                if !isDone { Text(step.detail).font(.system(.footnote, design: .rounded)).foregroundStyle(Color.muted) }
                            }
                            .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 54)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // Ticking the stand off twice does nothing.
                    .disabled(isDone && step == .stand)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(step.title)
                    .accessibilityValue(isDone ? "Done" : step.detail)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("overview.step.\(step.rawValue)")
                }
            }
            .padding(18)
            .chunkySurface()
        }
    }
}
