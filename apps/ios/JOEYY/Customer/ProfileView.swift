import SwiftUI

struct ProfileView: View {
    let onSetup: () -> Void
    @Environment(LoyaltyStore.self) private var store
    @AppStorage("appearance") private var appearance = "System"
    @AppStorage("accent") private var accent = AppAccent.orange.rawValue
    @AppStorage("rewardReminders") private var rewardReminders = false
    @AppStorage(HapticsService.enabledKey) private var hapticsEnabled = true
    @AppStorage("newsAndOffers") private var newsAndOffers = false
    @State private var editingServer = false
    @State private var serverText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 4) {
                        VStack(alignment: .leading, spacing: 8) {
                            PageTitle(text: "You")
                            Text("Make it feel like you.")
                                .font(.subheadline)
                                .foregroundStyle(Color.muted)
                        }
                        Spacer(minLength: 8)
                        AccountButton(role: .customer)
                    }
                    .padding(.vertical, 12)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
                    let earned = store.redemptions.count
                    let stamps = store.memberships.reduce(0) { $0 + $1.stamps }
                    RewardBanner(
                        symbol: "cup.and.heat.waves.fill",
                        title: "\(earned) \(earned == 1 ? "treat" : "treats") earned so far",
                        detail: "\(stamps) stamps on your cards right now",
                        identifier: "profile.rewards"
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
                }

                Section {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(["System", "Light", "Dark"], id: \.self) {
                            Text($0).tag($0)
                        }
                    }
                    .accessibilityIdentifier("settings.appearance")
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Accent color")
                            Spacer(minLength: 8)
                            Text(accent).font(.subheadline).foregroundStyle(Color.muted)
                                .accessibilityHidden(true)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 12)], spacing: 16) {
                            ForEach(AppAccent.allCases) { option in
                                Button {
                                    accent = option.rawValue
                                } label: {
                                    VStack(spacing: 7) {
                                        Circle()
                                            .fill(option.solidColor)
                                            .frame(width: 36, height: 36)
                                            .overlay {
                                                if accent == option.rawValue {
                                                    Image(systemName: "checkmark")
                                                        .font(.body.weight(.semibold))
                                                        .foregroundStyle(option.onSolidColor)
                                                }
                                            }
                                            .overlay {
                                                if accent == option.rawValue {
                                                    Circle().strokeBorder(Color.primary, lineWidth: 1.5)
                                                        .padding(-4)
                                                }
                                            }
                                        Text(option.rawValue)
                                            .font(.caption)
                                            .foregroundStyle(.primary)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 64)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(option.rawValue + " accent")
                                .accessibilityAddTraits(accent == option.rawValue ? .isSelected : [])
                                .accessibilityIdentifier("settings.accent.\(option.rawValue)")
                            }
                        }
                    }
                    .padding(.vertical, 8)
                } header: {
                    Text("Appearance").foregroundStyle(.tint)
                }

                Section {
                    Toggle("Vibrations", isOn: $hapticsEnabled)
                        .accessibilityIdentifier("profile.haptics")
                } header: {
                    Text("Feel").foregroundStyle(.tint)
                } footer: {
                    Text("The thunk when a stamp lands, the buzz when a card fills up, and the rest.")
                        .foregroundStyle(Color.muted)
                }

                Section {
                    Toggle("Reward reminders", isOn: $rewardReminders)
                    Toggle("News & offers", isOn: $newsAndOffers)
                } header: {
                    Text("Notifications").foregroundStyle(.tint)
                } footer: {
                    Text("Notifications aren't connected yet.")
                        .foregroundStyle(Color.muted)
                }

                Section {
                    Button(action: onSetup) {
                        HStack {
                            Text("Customer or business")
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.subheadline)
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("settings.setup")
                } header: {
                    Text("App setup").foregroundStyle(.tint)
                } footer: {
                    #if JOEYY_DEV
                    Text("Local demo. Rewards are not valid in store. Businesses are unaffiliated.")
                        .foregroundStyle(Color.muted)
                        .accessibilityIdentifier("settings.demoDisclosure")
                        // Hidden for developers: view or change the API server.
                        .onLongPressGesture {
                            serverText = AppConfiguration.apiBaseURL.absoluteString
                            editingServer = true
                        }
                    #endif
                }
            }
            #if JOEYY_DEV
            .alert("API server", isPresented: $editingServer) {
                TextField("https://…", text: $serverText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button("Save") {
                    guard let url = AppConfiguration.serverURL(serverText) else { return }
                    if url == AppConfiguration.builtInAPIBaseURL {
                        UserDefaults.standard.removeObject(forKey: AppConfiguration.apiBaseURLKey)
                    } else {
                        UserDefaults.standard.set(url.absoluteString, forKey: AppConfiguration.apiBaseURLKey)
                    }
                }
                Button("Use built-in") {
                    UserDefaults.standard.removeObject(forKey: AppConfiguration.apiBaseURLKey)
                    UserDefaults.standard.removeObject(forKey: AppConfiguration.signInBaseURLKey)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Built-in: \(AppConfiguration.builtInAPIBaseURL.absoluteString)\nChanges apply the next time you open the app.")
            }
            #endif
            .scrollContentBackground(.hidden)
            .background(Color.paper.ignoresSafeArea())
            .toolbarVisibility(.hidden, for: .navigationBar)
        }
    }
}
