#if JOEYY_DEV
import SwiftUI

/// Lists the businesses on this phone, switches between them and makes new ones. Sits in the dev bar, so it's on
/// every business screen.
struct TestBusinessMenu: View {
    @Environment(TestBusinesses.self) private var businesses
    @State private var creating = false

    private var openName: String {
        guard let id = businesses.openID else { return businesses.onPhoneName ?? "Businesses" }
        return businesses.entries.first { $0.id == id }?.name ?? "Businesses"
    }

    var body: some View {
        Menu {
            Button("New business", systemImage: "plus") { creating = true }
                .accessibilityIdentifier("testBusiness.new")
            if !businesses.entries.isEmpty {
                Section("On the dev server") {
                    ForEach(businesses.entries) { entry in
                        choice(entry.name, id: entry.id)
                    }
                }
            }
            if let name = businesses.onPhoneName {
                Section("Only on this phone") { choice(name, id: nil) }
            }
        } label: {
            HStack(spacing: 4) {
                if businesses.isBusy { ProgressView().controlSize(.mini) }
                Text(openName).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .font(.subheadline)
            .frame(minHeight: 32)
        }
        .disabled(businesses.isBusy)
        .accessibilityLabel("Business: \(openName)")
        .accessibilityIdentifier("testBusiness.menu")
        .sheet(isPresented: $creating) { NewBusinessView() }
        .alert("Test businesses", isPresented: Binding(
            get: { businesses.notice != nil },
            set: { if !$0 { businesses.notice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(businesses.notice ?? "")
        }
    }

    private func choice(_ name: String, id: UUID?) -> some View {
        Button {
            businesses.open(id)
        } label: {
            if businesses.openID == id { Label(name, systemImage: "checkmark") } else { Text(name) }
        }
    }
}

/// Makes a test business from just a name.
struct NewBusinessView: View {
    @Environment(TestBusinesses.self) private var businesses
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var creating = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        PageTitle(text: "New business")
                        Text("A name is enough. Next you design its card, and customers in JOEYY Dev can find it once you publish.")
                            .font(.subheadline)
                            .foregroundStyle(Color.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 12)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 4, trailing: 0))
                Section {
                    TextField("Business name", text: $name)
                        .textContentType(.organizationName)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(create)
                        .disabled(creating)
                        .accessibilityIdentifier("newBusiness.name")
                } footer: {
                    Text("Test only. Don't use a real customer's details.").foregroundStyle(Color.muted)
                }
                Section {
                    if let failure {
                        StatusRow(message: failure, identifier: "newBusiness.error")
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                    }
                    Button(creating ? "Creating\u{2026}" : "Create business", action: create)
                        .buttonStyle(PrimaryButton())
                        .disabled(trimmed.isEmpty || creating)
                        .accessibilityIdentifier("newBusiness.create")
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(creating)
                }
            }
            .onAppear { focused = true }
        }
        .interactiveDismissDisabled(creating)
    }

    private func create() {
        guard !trimmed.isEmpty, !creating else { return }
        creating = true
        failure = nil
        Task {
            defer { creating = false }
            do {
                try await businesses.create(name: trimmed)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
#endif
