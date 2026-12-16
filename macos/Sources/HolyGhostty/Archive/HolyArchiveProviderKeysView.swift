import SwiftUI

/// Secrets are entered only in a masked field and cleared when the sheet closes.
struct HolyArchiveProviderKeysView: View {
    let onSave: @MainActor (HolyArchiveResearchProvider) async -> Void
    /// Inside Welcome & Setup the host sheet owns the title and closing.
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @State private var provider: HolyArchiveResearchProvider = .openai
    @State private var key = ""
    @State private var message: String?
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !embedded { Text("Holy API keys").font(.headline) }
            Text("Save a key for Holy's Library research and search. macOS Keychain keeps it protected between launches.")
                .foregroundStyle(.secondary)
            Picker("Provider", selection: $provider) {
                ForEach(HolyArchiveResearchProvider.allCases, id: \.self) { provider in
                    Text(provider.title).tag(provider)
                }
            }
            SecureField("API key", text: $key)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Import stored key") { save(importing: true) }
                    .help("Read the existing key through agent-do once. Approve any macOS Keychain prompt yourself.")
                Spacer()
                Button("Save in Holy") { save(importing: false) }
                    .disabled(key.holyArchiveNilIfBlank == nil)
            }
            if isSaving { ProgressView().controlSize(.small) }
            if let message { Text(message).fixedSize(horizontal: false, vertical: true) }
            if !embedded {
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(embedded ? 0 : 24)
        .frame(width: embedded ? nil : 420)
        .disabled(isSaving)
        .interactiveDismissDisabled(isSaving)
        .onChange(of: provider) { _ in key = ""; message = nil }
        .onDisappear { key = "" }
    }

    private func save(importing: Bool) {
        isSaving = true
        message = nil
        Task {
            defer { isSaving = false }
            do {
                if importing {
                    try await HolyArchiveProviderCredentials.importStoredKey(for: provider)
                } else {
                    let value = key
                    let selected = provider
                    try await Task.detached(priority: .userInitiated) {
                        try HolyArchiveProviderCredentials.save(value, for: selected)
                    }.value
                }
                key = ""
                message = "\(provider.title) key saved in Holy."
                await onSave(provider)
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
