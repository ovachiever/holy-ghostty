import AppKit
import SwiftUI

struct HolyHarnessLaunchSheet: View {
    @ObservedObject var store: HolyWorkspaceStore
    @State private var optionsExpanded: Bool
    @State private var liveBackendURLs: Set<String> = []

    init(store: HolyWorkspaceStore, initiallyExpanded: Bool = false) {
        self.store = store
        self._optionsExpanded = State(initialValue: initiallyExpanded)
    }

    private var isShoggoth: Bool {
        store.launchSheetDraft.mode == .harness(.shoggoth)
    }

    private var selectedProfile: HolyLaunchProfile {
        if let id = store.launchSheetDraft.selectedProfileID,
           let match = store.launchProfiles.first(where: { $0.id == id }) {
            return match
        }
        return store.defaultLaunchProfile ?? HolyLaunchProfile.localDefault()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sheetHeader

            Rectangle()
                .fill(HolyGhosttyTheme.border)
                .frame(height: 0.5)

            if isShoggoth, let descriptor = store.launchSheetDraft.mode.harnessDescriptor {
                shoggothAppleDeck(for: descriptor)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .task {
                        await probeShoggothBackends()
                    }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    if store.launchProfiles.count > 1 {
                        hostSection
                    }

                    directorySection

                    if let descriptor = store.launchSheetDraft.mode.harnessDescriptor {
                        optionsSection(for: descriptor)
                        if descriptor.kind == .antigravity {
                            Text("Uses your signed-in Antigravity account. Commands run without the terminal sandbox so Manna can verify identity. Native permission prompts stay in effect; MCP servers must be disabled.")
                                .font(.system(size: 11))
                                .foregroundStyle(HolyGhosttyTheme.textSecondary)
                        }
                    }
                }
                .padding(16)
            }

            Rectangle()
                .fill(HolyGhosttyTheme.border)
                .frame(height: 0.5)

            footerBar
        }
        .frame(width: isShoggoth ? 940 : 460)
        .background(HolyGhosttyTheme.bg)
    }

    // MARK: - Header

    private var sheetHeader: some View {
        HStack(spacing: 8) {
            Text(store.launchSheetDraft.mode.sheetTitle)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(HolyGhosttyTheme.halo)

            Spacer()

            if store.launchProfiles.count <= 1 {
                Text(selectedProfile.name)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(HolyGhosttyTheme.bgSurface)
                    )
                    .overlay(
                        Capsule()
                            .stroke(HolyGhosttyTheme.border, lineWidth: 0.5)
                    )
            }
        }
        .padding(.horizontal, isShoggoth ? 18 : 16)
        .padding(.vertical, 10)
        .background(HolyGhosttyTheme.bgElevated)
    }

    // MARK: - Host

    private var hostSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            sectionLabel("Host")

            let binding = Binding<UUID>(
                get: { selectedProfile.id },
                set: { newID in
                    store.selectLaunchSheetHost(profileID: newID)
                }
            )

            if store.launchProfiles.count <= 3 {
                Picker("Host", selection: binding) {
                    ForEach(store.launchProfiles) { profile in
                        Text(profile.name).tag(profile.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Picker("Host", selection: binding) {
                    ForEach(store.launchProfiles) { profile in
                        Text(profile.name).tag(profile.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
        }
    }

    // MARK: - Directory

    private var directorySection: some View {
        VStack(alignment: .leading, spacing: 5) {
            sectionLabel("Directory")

            HStack(spacing: 8) {
                TextField("/path/to/project", text: $store.launchSheetDraft.workingDirectory)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(HolyGhosttyTheme.bgSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(HolyGhosttyTheme.border, lineWidth: 0.5)
                    )
                    .foregroundStyle(HolyGhosttyTheme.textPrimary)
                    .onChange(of: store.launchSheetDraft.workingDirectory) { _ in
                        store.launchSheetErrorMessage = nil
                    }

                if selectedProfile.isRemote {
                    let recents = store.recentDirectories(for: selectedProfile)
                    if !recents.isEmpty {
                        Menu {
                            ForEach(recents, id: \.self) { directory in
                                Button(directory) {
                                    store.launchSheetDraft.workingDirectory = directory
                                    store.launchSheetErrorMessage = nil
                                }
                            }
                        } label: {
                            Label("Recent", systemImage: "folder")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .menuStyle(.borderedButton)
                        .fixedSize()
                    }
                } else {
                    Button("Browse…") {
                        browseForLocalDirectory()
                    }
                    .buttonStyle(HolyGhosttyActionButtonStyle())
                }
            }
        }
    }

    // MARK: - Collapsible Options

    private func optionsSection(for descriptor: HolyHarnessDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                optionsExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: optionsExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(HolyGhosttyTheme.textSecondary)
                        .frame(width: 10)

                    Text("Options")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HolyGhosttyTheme.textSecondary)

                    let activeCount = store.launchSheetDraft.nonDefaultOptionCount
                    if activeCount > 0 {
                        Text("\(activeCount) active")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(HolyGhosttyTheme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(
                                Capsule()
                                    .fill(HolyGhosttyTheme.accent.opacity(0.14))
                            )
                    }

                    Spacer()

                    if !optionsExpanded, let preview = store.launchSheetDraft.commandLine() {
                        Text(preview)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(HolyGhosttyTheme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if optionsExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(descriptor.toggles) { toggle in
                        VStack(alignment: .leading, spacing: 2) {
                            Toggle(
                                isOn: Binding(
                                    get: { store.launchSheetDraft.enabledToggleIDs.contains(toggle.id) },
                                    set: { isOn in
                                        if isOn {
                                            store.launchSheetDraft.enabledToggleIDs.insert(toggle.id)
                                        } else {
                                            store.launchSheetDraft.enabledToggleIDs.remove(toggle.id)
                                        }
                                    }
                                )
                            ) {
                                HStack(spacing: 6) {
                                    Text(toggle.label)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(HolyGhosttyTheme.textPrimary)
                                    Text(toggle.flag)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(HolyGhosttyTheme.textTertiary)
                                }
                            }
                            .toggleStyle(.checkbox)

                            Text(toggle.summary)
                                .font(.system(size: 10))
                                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                                .padding(.leading, 20)
                        }
                    }

                    ForEach(descriptor.choices) { choice in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(choice.label)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(HolyGhosttyTheme.textPrimary)
                                Text(choice.flag)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                            }
                            Spacer()
                            Picker(
                                choice.label,
                                selection: Binding(
                                    get: { store.launchSheetDraft.selectedChoices[choice.id] ?? "" },
                                    set: { store.launchSheetDraft.selectedChoices[choice.id] = $0 }
                                )
                            ) {
                                Text("Default").tag("")
                                ForEach(choice.choices, id: \.self) { option in
                                    Text(option).tag(option)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 170)
                        }
                    }

                    ForEach(descriptor.textOptions) { option in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                sectionLabel(option.label)
                                Text(option.flag)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                            }
                            TextField(
                                option.placeholder,
                                text: Binding(
                                    get: { store.launchSheetDraft.textValues[option.id] ?? "" },
                                    set: {
                                        store.launchSheetDraft.textValues[option.id] = $0
                                        store.launchSheetErrorMessage = nil
                                    }
                                )
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(HolyGhosttyTheme.bg)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .stroke(HolyGhosttyTheme.border, lineWidth: 0.5)
                            )
                            .foregroundStyle(HolyGhosttyTheme.textPrimary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        sectionLabel("Additional Flags")
                        TextField("Optional CLI flags", text: $store.launchSheetDraft.additionalFlags)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(HolyGhosttyTheme.bg)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .stroke(HolyGhosttyTheme.border, lineWidth: 0.5)
                            )
                            .foregroundStyle(HolyGhosttyTheme.textPrimary)
                            .onChange(of: store.launchSheetDraft.additionalFlags) { _ in
                                store.launchSheetErrorMessage = nil
                            }
                    }

                    if let commandLine = store.launchSheetDraft.commandLine() {
                        HStack(spacing: 6) {
                            Text("$")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HolyGhosttyTheme.halo)
                            Text(commandLine)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(HolyGhosttyTheme.textSecondary)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(HolyGhosttyTheme.bg)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .stroke(HolyGhosttyTheme.border, lineWidth: 0.5)
                        )
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(HolyGhosttyTheme.bgSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(HolyGhosttyTheme.border, lineWidth: 0.5)
                )
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 10) {
            if let errorMessage = store.launchSheetErrorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.danger)
                    .lineLimit(2)
            } else if isShoggoth, let commandLine = store.launchSheetDraft.commandLine() {
                HStack(spacing: 6) {
                    Text("$")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HolyGhosttyTheme.halo)
                    Text(commandLine)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(HolyGhosttyTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(HolyGhosttyTheme.bg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(HolyGhosttyTheme.border, lineWidth: 0.5)
                )
            }

            Spacer()

            Button("Cancel") {
                store.dismissLaunchSheet()
            }
            .buttonStyle(HolyGhosttyActionButtonStyle())
            .keyboardShortcut(.cancelAction)

            if isShoggoth {
                Button(store.launchSheetChecking ? "Checking…" : "Launch") {
                    _ = store.launchFromSheetDraft()
                }
                .buttonStyle(HolyGhosttyProminentButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canLaunch || store.launchSheetChecking)
            } else {
                Button(store.launchSheetChecking ? "Checking…" : "Launch") {
                    _ = store.launchFromSheetDraft()
                }
                .buttonStyle(HolyGhosttyActionButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canLaunch || store.launchSheetChecking)
            }
        }
        .padding(.horizontal, isShoggoth ? 18 : 16)
        .padding(.vertical, 10)
        .background(HolyGhosttyTheme.bgElevated)
    }

    private var canLaunch: Bool {
        let trimmedDir = store.launchSheetDraft.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmedDir.isEmpty && !store.launchSheetDraft.hasNewlineInOptions
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(HolyGhosttyTheme.textTertiary)
            .textCase(.uppercase)
            .tracking(0.5)
    }

    private func browseForLocalDirectory() {
        let panel = NSOpenPanel()
        panel.title = "Choose Starting Directory"
        panel.prompt = "Select"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        let expanded = (store.launchSheetDraft.workingDirectory as NSString).expandingTildeInPath
        if !expanded.isEmpty, FileManager.default.fileExists(atPath: expanded) {
            panel.directoryURL = URL(fileURLWithPath: expanded, isDirectory: true)
        } else {
            panel.directoryURL = URL(fileURLWithPath: HolyLocalTmuxDefaults.workingDirectory, isDirectory: true)
        }

        if panel.runModal() == .OK, let url = panel.url {
            store.launchSheetDraft.workingDirectory = url.path
            store.launchSheetErrorMessage = nil
        }
    }

    // MARK: - Holy Shoggoth Apple-Style 3-Column Selection Deck

    private static let shoggothListHeight: CGFloat = 352
    private static let shoggothInspectorHeight: CGFloat = 92

    private var selectedShoggothMode: HolyShoggothModeSpec {
        HolyShoggothGuide.modeSpec(for: store.launchSheetDraft.selectedChoices["mode"] ?? "")
    }

    private var selectedShoggothFrame: HolyShoggothFrameSpec {
        HolyShoggothGuide.frameSpec(for: store.launchSheetDraft.selectedChoices["frame"] ?? "")
    }

    private var selectedShoggothBackend: HolyShoggothBackendSpec {
        HolyShoggothGuide.backendSpec(for: store.launchSheetDraft.selectedChoices["backend"] ?? "")
    }

    private var hasCustomShoggothSelection: Bool {
        selectedShoggothMode.id != "dialogue"
            || selectedShoggothFrame.id != "salon"
            || selectedShoggothBackend.id != "auto"
    }

    private func shoggothAppleDeck(for descriptor: HolyHarnessDescriptor) -> some View {
        ScrollViewReader { modelScrollProxy in
            VStack(alignment: .leading, spacing: 14) {
                shoggothTopHostAndDirectoryRow
                shoggothQuickStartBar(scrollProxy: modelScrollProxy)

                HStack(alignment: .top, spacing: 12) {
                    shoggothModeColumn
                        .frame(width: 266)
                    shoggothFrameColumn
                        .frame(width: 274)
                    shoggothBackendColumn
                        .frame(width: 340)
                }

                shoggothTuningStrip(for: descriptor)
            }
        }
    }

    private var shoggothTopHostAndDirectoryRow: some View {
        HStack(alignment: .bottom, spacing: 14) {
            if store.launchProfiles.count > 1 {
                hostSection
                    .frame(width: 196, alignment: .leading)
            }
            directorySection
        }
    }

    private func isPresetActive(_ preset: HolyShoggothPresetSpec) -> Bool {
        selectedShoggothMode.id == preset.mode
            && selectedShoggothFrame.id == preset.frame
            && selectedShoggothBackend.id == preset.backend
    }

    private func shoggothQuickStartBar(scrollProxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                sectionLabel("Quick Start")
                Text("One click sets Mode, Mindset & Model")
                    .font(.system(size: 10))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
                Spacer()
                if hasCustomShoggothSelection {
                    Button {
                        store.launchSheetDraft.selectedChoices["mode"] = ""
                        store.launchSheetDraft.selectedChoices["frame"] = ""
                        store.launchSheetDraft.selectedChoices["backend"] = ""
                        withAnimation(.easeInOut(duration: 0.18)) {
                            scrollProxy.scrollTo("auto", anchor: .top)
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("Reset")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(HolyGhosttyTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 6) {
                ForEach(HolyShoggothGuide.presets) { preset in
                    let active = isPresetActive(preset)
                    Button {
                        HolyShoggothGuide.applyPreset(preset, to: &store.launchSheetDraft)
                        withAnimation(.easeInOut(duration: 0.18)) {
                            scrollProxy.scrollTo(preset.backend, anchor: .center)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: preset.symbol)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(active ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textSecondary)
                            Text(preset.title)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(active ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textPrimary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6.5)
                        .frame(maxWidth: .infinity)
                        .background(
                            Capsule()
                                .fill(active ? HolyGhosttyTheme.halo.opacity(0.15) : HolyGhosttyTheme.bgElevated)
                        )
                        .overlay(
                            Capsule()
                                .stroke(active ? HolyGhosttyTheme.halo.opacity(0.75) : HolyGhosttyTheme.borderActive, lineWidth: active ? 1 : 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("\(preset.recipeBadge) — \(preset.summary)")
                }
            }
        }
    }

    private var shoggothModeColumn: some View {
        let activeID = selectedShoggothMode.id
        let modes = HolyShoggothGuide.modes
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionLabel("1. Mode")
                Spacer()
                Text("How turns run")
                    .font(.system(size: 9.5))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
            }

            VStack(spacing: 0) {
                ForEach(Array(modes.enumerated()), id: \.element.id) { index, spec in
                    let selected = spec.id == activeID
                    Button {
                        store.launchSheetDraft.selectedChoices["mode"] = (spec.id == "dialogue") ? "" : spec.id
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(spec.title)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(selected ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(spec.badge)
                                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .foregroundStyle(selected ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textTertiary)
                                    .lineLimit(1)
                            }
                            Text(spec.tagline)
                                .font(.system(size: 9.5))
                                .foregroundStyle(HolyGhosttyTheme.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(selected ? HolyGhosttyTheme.halo.opacity(0.13) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(selected ? HolyGhosttyTheme.halo.opacity(0.55) : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < modes.count - 1 {
                        Rectangle()
                            .fill(Color.white.opacity(0.035))
                            .frame(height: 0.5)
                            .padding(.horizontal, 10)
                    }
                }
            }
            .padding(5)
            .frame(height: Self.shoggothListHeight)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(HolyGhosttyTheme.bgElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(HolyGhosttyTheme.borderActive, lineWidth: 0.5)
            )

            shoggothInspectorCard(
                title: selectedShoggothMode.title,
                meta: "--mode \(selectedShoggothMode.id)",
                bodyText: selectedShoggothMode.explanation,
                whenText: selectedShoggothMode.whenToUse
            )
        }
    }

    private var shoggothFrameColumn: some View {
        let activeID = selectedShoggothFrame.id
        let frames = HolyShoggothGuide.frames
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionLabel("2. Mindset")
                Spacer()
                Text("Thinking lens")
                    .font(.system(size: 9.5))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)
            }

            VStack(spacing: 0) {
                ForEach(Array(frames.enumerated()), id: \.element.id) { index, spec in
                    let selected = spec.id == activeID
                    Button {
                        store.launchSheetDraft.selectedChoices["frame"] = (spec.id == "salon") ? "" : spec.id
                    } label: {
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 0.5) {
                                Text(spec.title)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(selected ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textPrimary)
                                    .lineLimit(1)
                                Text(spec.tagline)
                                    .font(.system(size: 9))
                                    .foregroundStyle(HolyGhosttyTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Text(spec.shortTemp)
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(selected ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textTertiary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selected ? HolyGhosttyTheme.halo.opacity(0.13) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(selected ? HolyGhosttyTheme.halo.opacity(0.55) : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < frames.count - 1 {
                        Rectangle()
                            .fill(Color.white.opacity(0.03))
                            .frame(height: 0.5)
                            .padding(.horizontal, 10)
                    }
                }
            }
            .padding(5)
            .frame(height: Self.shoggothListHeight)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(HolyGhosttyTheme.bgElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(HolyGhosttyTheme.borderActive, lineWidth: 0.5)
            )

            shoggothInspectorCard(
                title: selectedShoggothFrame.title,
                meta: selectedShoggothFrame.badge,
                bodyText: selectedShoggothFrame.explanation,
                whenText: selectedShoggothFrame.whenToUse
            )
        }
    }

    private var shoggothBackendColumn: some View {
        let activeID = selectedShoggothBackend.id
        let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                sectionLabel("3. Model")
                Spacer()
                HStack(spacing: 8) {
                    HStack(spacing: 3.5) {
                        Circle().fill(HolyGhosttyTheme.success).frame(width: 5.5, height: 5.5)
                        Text("Warm")
                    }
                    HStack(spacing: 3.5) {
                        Circle().fill(HolyGhosttyTheme.warning).frame(width: 5.5, height: 5.5)
                        Text("Auto-wake")
                    }
                }
                .font(.system(size: 9))
                .foregroundStyle(HolyGhosttyTheme.textTertiary)
            }

            ZStack(alignment: .bottom) {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(HolyShoggothBackendGroup.allCases, id: \.self) { group in
                            let groupItems = HolyShoggothGuide.backends(in: group)
                            Text(group.rawValue)
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(HolyGhosttyTheme.accentSoft)
                                .textCase(.uppercase)
                                .tracking(0.5)
                                .padding(.horizontal, 10)
                                .padding(.top, group == .pureBase ? 5 : 10)
                                .padding(.bottom, 3)

                            ForEach(Array(groupItems.enumerated()), id: \.element.id) { index, spec in
                                let selected = spec.id == activeID
                                let isLive = spec.probeURL.map { liveBackendURLs.contains($0) } ?? false
                                let isCloud = spec.group == .cloud
                                Button {
                                    store.launchSheetDraft.selectedChoices["backend"] = (spec.id == "auto") ? "" : spec.id
                                } label: {
                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(isCloud ? HolyGhosttyTheme.accent : (isLive ? HolyGhosttyTheme.success : HolyGhosttyTheme.warning.opacity(0.8)))
                                            .frame(width: 6, height: 6)

                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(spec.title)
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(selected ? HolyGhosttyTheme.halo : HolyGhosttyTheme.textPrimary)
                                                .lineLimit(1)
                                            Text(spec.shortSubtitle)
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(HolyGhosttyTheme.textSecondary)
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 6)

                                        VStack(alignment: .trailing, spacing: 1) {
                                            Text(spec.speed)
                                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(selected ? HolyGhosttyTheme.halo : HolyGhosttyTheme.accent)
                                                .lineLimit(1)
                                            Text(spec.memory)
                                                .font(.system(size: 8.5, design: .monospaced))
                                                .foregroundStyle(HolyGhosttyTheme.textTertiary)
                                                .lineLimit(1)
                                        }
                                        .fixedSize(horizontal: true, vertical: false)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(selected ? HolyGhosttyTheme.halo.opacity(0.13) : Color.clear)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .stroke(selected ? HolyGhosttyTheme.halo.opacity(0.55) : Color.clear, lineWidth: 1)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(spec.id)

                                if index < groupItems.count - 1 {
                                    Rectangle()
                                        .fill(Color.white.opacity(0.03))
                                        .frame(height: 0.5)
                                        .padding(.leading, 23)
                                        .padding(.trailing, 10)
                                }
                            }
                        }
                    }
                    .padding(5)
                    .padding(.bottom, 10)
                }

                LinearGradient(
                    colors: [HolyGhosttyTheme.bgElevated.opacity(0), HolyGhosttyTheme.bgElevated],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 16)
                .allowsHitTesting(false)
            }
            .frame(height: Self.shoggothListHeight)
            .background(cardShape.fill(HolyGhosttyTheme.bgElevated))
            .clipShape(cardShape)
            .overlay(cardShape.stroke(HolyGhosttyTheme.borderActive, lineWidth: 0.5))

            shoggothInspectorCard(
                title: selectedShoggothBackend.title,
                meta: "\(selectedShoggothBackend.kindBadge) · \(selectedShoggothBackend.speed) · \(selectedShoggothBackend.memory)",
                bodyText: selectedShoggothBackend.tagline,
                whenText: selectedShoggothBackend.whyPick
            )
        }
    }

    private func shoggothInspectorCard(title: String, meta: String, bodyText: String, whenText: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(HolyGhosttyTheme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(meta)
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(HolyGhosttyTheme.halo.opacity(0.85))
                    .lineLimit(1)
            }

            Text(bodyText)
                .font(.system(size: 9.5))
                .foregroundStyle(HolyGhosttyTheme.textSecondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Text("When to pick: \(whenText)")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(HolyGhosttyTheme.accent)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: Self.shoggothInspectorHeight, maxHeight: Self.shoggothInspectorHeight, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(HolyGhosttyTheme.bgSurface.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(HolyGhosttyTheme.border, lineWidth: 0.5)
        )
    }

    private func shoggothTuningStrip(for descriptor: HolyHarnessDescriptor) -> some View {
        HStack(spacing: 16) {
            ForEach(descriptor.toggles) { toggle in
                Toggle(
                    isOn: Binding(
                        get: { store.launchSheetDraft.enabledToggleIDs.contains(toggle.id) },
                        set: { isOn in
                            if isOn {
                                store.launchSheetDraft.enabledToggleIDs.insert(toggle.id)
                            } else {
                                store.launchSheetDraft.enabledToggleIDs.remove(toggle.id)
                            }
                        }
                    )
                ) {
                    Text(toggle.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HolyGhosttyTheme.textSecondary)
                }
                .toggleStyle(.checkbox)
            }

            Spacer()

            ForEach(descriptor.textOptions) { option in
                HStack(spacing: 6) {
                    Text(option.label)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HolyGhosttyTheme.textSecondary)
                    TextField(
                        option.placeholder,
                        text: Binding(
                            get: { store.launchSheetDraft.textValues[option.id] ?? "" },
                            set: {
                                store.launchSheetDraft.textValues[option.id] = $0
                                store.launchSheetErrorMessage = nil
                            }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 46)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(HolyGhosttyTheme.bgElevated)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(HolyGhosttyTheme.borderActive, lineWidth: 0.5)
                    )
                    .foregroundStyle(HolyGhosttyTheme.textPrimary)
                }
            }
        }
        .padding(.top, 2)
    }

    private func probeShoggothBackends() async {
        let urls = Set(HolyShoggothGuide.backends.compactMap(\.probeURL))
        guard !urls.isEmpty else { return }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 0.35
        config.timeoutIntervalForResource = 0.45
        let session = URLSession(configuration: config)
        let reachable = await withTaskGroup(of: String?.self, returning: Set<String>.self) { group in
            for raw in urls {
                group.addTask {
                    guard let url = URL(string: raw) else { return nil }
                    do {
                        let (_, response) = try await session.data(from: url)
                        if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                            return raw
                        }
                    } catch {}
                    return nil
                }
            }
            var live: Set<String> = []
            for await hit in group {
                if let hit { live.insert(hit) }
            }
            return live
        }
        liveBackendURLs = reachable
    }
}
