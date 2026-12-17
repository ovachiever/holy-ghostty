import AppKit
import SwiftUI

struct HolyIntelligenceRoleControls: View {
    @Binding var selection: HolyIntelligenceSelection
    var compact = false
    @State private var modelDraft = ""
    @FocusState private var modelFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Picker("Source", selection: Binding(get: { selection.source }, set: {
                selection = .init(source: $0, model: "", effort: selection.effort)
            })) {
                ForEach(HolyIntelligenceSource.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            TextField("Default model", text: $modelDraft)
                .textFieldStyle(.roundedBorder)
                .focused($modelFocused)
                .onSubmit { selection.model = modelDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
                .help("Leave blank to use each source's default model.")
            if !compact {
                Picker("Effort", selection: $selection.effort) {
                    ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { Text($0).tag($0) }
                }
                .frame(maxWidth: 135)
            }
        }
        .controlSize(.small)
        .labelsHidden()
        .onAppear { modelDraft = selection.model }
        .onChange(of: selection.model) { modelDraft = $0 }
        .onChange(of: modelFocused) { focused in
            if !focused { selection.model = modelDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }
}

struct HolyIntelligenceSettingsView: View {
    @ObservedObject var board: HolyMannaBoardModeStore
    @ObservedObject var archive: HolyArchiveModeStore
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("holy.archive.embedding.provider") private var embeddingProvider = "openai"
    @AppStorage("holy.intelligence.embed.model") private var openAIEmbeddingModel = "text-embedding-3-small"
    @AppStorage("holy.archive.embedding.voyage.model") private var voyageEmbeddingModel = "voyage-3.5"
    @AppStorage("holy.archive.embedding.cohere.model") private var cohereEmbeddingModel = "embed-v4.0"
    @State private var keysExpanded = false
    @State private var readiness: HolyCLIReadinessSnapshot?
    @State private var keyReadiness: [String: Bool] = [:]
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !embedded { Text("AI & Models").font(.title2.weight(.semibold)) }
            Text("Auto uses your signed-in CLIs first, then configured API keys. Leave Model blank to use the source default.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if embedded {
                settings
            } else {
                ScrollView { settings.padding(.vertical, 4) }
            }
            HStack {
                Button("Check Readiness") { Task { await checkReadiness() } }.disabled(checking)
                if checking { ProgressView().controlSize(.small) }
                Spacer()
                if !embedded { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
        .padding(embedded ? 0 : 24)
        .frame(width: embedded ? nil : 720, height: embedded ? nil : 680)
        .onChange(of: embeddingProvider) { _ in archive.refreshEmbeddingConfiguration() }
        .onChange(of: openAIEmbeddingModel) { _ in archive.refreshEmbeddingConfiguration() }
        .onChange(of: voyageEmbeddingModel) { _ in archive.refreshEmbeddingConfiguration() }
        .onChange(of: cohereEmbeddingModel) { _ in archive.refreshEmbeddingConfiguration() }
        .task { await checkReadiness() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await checkReadiness() }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 16) {
            row("Board AI Summaries", status: status(board.fastIntelligence.source)) {
                HolyIntelligenceRoleControls(selection: $board.fastIntelligence)
            }
            row("Board Ask", status: status(board.deepIntelligence.source)) {
                HolyIntelligenceRoleControls(selection: $board.deepIntelligence).disabled(board.isAsking)
            }
            row("Library Ask", status: keyStatus(archive.researchProvider.keyName)) {
                HStack {
                    Picker("Source", selection: Binding(get: { archive.researchProvider }, set: archive.selectResearchProvider)) {
                        ForEach(HolyArchiveResearchProvider.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    TextField("Model", text: Binding(get: { archive.researchModel }, set: {
                        archive.selectResearchModel($0, provider: archive.researchProvider)
                    })).textFieldStyle(.roundedBorder)
                    Picker("Effort", selection: Binding(get: { archive.reasoningEffort }, set: archive.selectResearchEffort)) {
                        ForEach(archive.researchModelOption.efforts, id: \.self) { Text($0).tag($0) }
                    }
                    .frame(maxWidth: 135)
                }
                .disabled(archive.isResearching)
            }
            row("Library Semantic Search", status: embeddingProvider == "off" ? "Off" : keyStatus(embeddingKey)) {
                HStack {
                    Picker("Source", selection: $embeddingProvider) {
                        ForEach(["off", "openai", "voyage", "cohere"], id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    TextField("Model", text: embeddingModel).textFieldStyle(.roundedBorder).disabled(embeddingProvider == "off")
                }
                .disabled(!archive.canChangeEmbeddingConfiguration)
                Text("Keyword search works without keys. Changes apply to your next search; existing embeddings are kept.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            row("Default Worker Dispatch", status: cliStatus(board.workerRuntime.rawValue)) {
                HStack {
                    Picker("Runtime", selection: $board.workerRuntime) {
                        ForEach(HolyMannaWorkerProfile.runtimes, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    TextField("Default model", text: $board.workerModel).textFieldStyle(.roundedBorder)
                    Picker("Level", selection: $board.workerLevel) {
                        ForEach(HolyMannaWorkerLevel.supported(for: board.workerRuntime)) { Text($0.effort).tag($0) }
                    }
                    .frame(maxWidth: 135)
                }
            }
            DisclosureGroup("API Keys (Optional)", isExpanded: $keysExpanded) {
                HolyArchiveProviderKeysView(onSave: { _ in await checkReadiness() }, embedded: true)
                    .padding(.top, 12)
            }
        }
        .controlSize(.small)
    }

    private func row<Content: View>(_ title: String, status: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text(status).font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(HolyGhosttyTheme.bgElevated))
            }
            content()
            Divider()
        }
    }

    private var embeddingKey: String {
        switch embeddingProvider {
        case "voyage": "VOYAGE_API_KEY"
        case "cohere": "COHERE_API_KEY"
        default: "OPENAI_API_KEY"
        }
    }

    private var embeddingModel: Binding<String> {
        switch embeddingProvider {
        case "voyage": $voyageEmbeddingModel
        case "cohere": $cohereEmbeddingModel
        default: $openAIEmbeddingModel
        }
    }

    private func keyStatus(_ key: String) -> String {
        guard let available = keyReadiness[key] else { return "Not checked" }
        return available ? "Key configured" : "Key needed"
    }

    private func cliStatus(_ runtime: String) -> String {
        guard let row = readiness?.runtimes.first(where: { $0.runtime == runtime }) else { return "Not checked" }
        switch HolyWelcomeHarnessStatus.of(row) {
        case .signedIn: return "Signed in"
        case .notInstalled: return "Not installed"
        case .signInRequired: return "Sign in needed"
        default: return "Unverified"
        }
    }

    private func status(_ source: HolyIntelligenceSource) -> String {
        switch source {
        case .off: return "Off"
        case .auto:
            let candidates = HolyIntelligenceSource.automaticOrder.map(status)
            if candidates.contains("Signed in") { return "CLI signed in" }
            if candidates.contains("Key configured") { return "Key configured" }
            return checking ? "Checking…" : candidates.contains("Not checked") ? "Not checked" : "Sign in or add a key"
        case .claudeCLI: return cliStatus("claude")
        case .codexCLI: return cliStatus("codex")
        case .antigravityCLI: return cliStatus("antigravity")
        case .openAIAPI: return keyStatus("OPENAI_API_KEY")
        case .anthropicAPI: return keyStatus("ANTHROPIC_API_KEY")
        }
    }

    private func checkReadiness() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        readiness = try? await HolyCLIReadinessService.shared.check(host: nil, directory: nil)
        for key in ["OPENAI_API_KEY", "ANTHROPIC_API_KEY", "VOYAGE_API_KEY", "COHERE_API_KEY"] {
            keyReadiness[key] = await HolyArchiveProviderCredentials.lookup.value(key) != nil
        }
    }
}
