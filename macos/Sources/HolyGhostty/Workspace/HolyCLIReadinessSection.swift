import SwiftUI

/// Shared setup surface. Changing the selected runtime only selects an existing
/// row; it never performs I/O. Remote checks are explicit host maintenance.
struct HolyCLIReadinessSection: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: HolyWorkspaceStore
    let host: HolyRemoteHostRecord?
    @State private var runtime = "codex"
    @State private var snapshot: HolyCLIReadinessSnapshot?
    @State private var busy = false
    @State private var error: String?
    @State private var requestID = UUID()
    @State private var confirmingRepair = false
    @State private var repairRuntime = "codex"
    @State private var removing = false

    private var route: String { host?.normalized().sshDestination ?? "local" }
    private var selectedSession: HolySession? {
        guard let session = store.selectedSession,
              HolyRestoreAttempt.host(session.record.launchSpec) == route else { return nil }
        return session
    }
    private var row: HolyCLIRuntimeReadiness? { snapshot?.runtimes.first { $0.runtime == runtime } }
    private var directory: String? { selectedSession?.workingDirectory }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("CLI Readiness").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Check") { refresh() }.disabled(busy)
            }
            Picker("Runtime", selection: $runtime) {
                Text("Claude Code").tag("claude")
                Text("Codex").tag("codex")
                Text("Antigravity").tag("antigravity")
                Text("Factory Droid").tag("droid")
                Text("Cursor Agent").tag("cursor")
                Text("Amp").tag("amp")
                Text("OpenCode").tag("opencode")
                Text("Holy Shoggoth").tag("shoggoth")
            }.pickerStyle(.menu)
            Text("Execution host: \(host?.displayTitle ?? store.localMachineDisplayName)")
                .font(.caption).foregroundStyle(.secondary)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(HolyGhosttyTheme.warning)
            }
            if let row, let snapshot {
                Text("\(row.title) \(row.version.isEmpty ? "version unavailable" : row.version) · \(row.state.rawValue.capitalized)")
                    .font(.system(size: 12, weight: .semibold))
                if !row.executable.isEmpty { Text(row.executable).font(.caption).textSelection(.enabled) }
                Text("Capability record: \(row.expectedVersion). Helper generation \(row.helperGeneration), protocol 1.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(row.facts, id: \.0) { title, fact in
                    VStack(alignment: .leading, spacing: 2) {
                        Label("\(title): \(fact.state.rawValue)", systemImage: fact.state == .healthy ? "checkmark.circle" : "exclamationmark.circle")
                            .font(.system(size: 11, weight: .semibold))
                        Text(fact.explanation).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                if !row.unavailableEvents.isEmpty {
                    Text(row.limitations.joined(separator: " "))
                        .font(.caption).foregroundStyle(HolyGhosttyTheme.warning)
                }
                Text("Checked \(snapshot.checkedAt.formatted(date: .omitted, time: .standard)) for \(snapshot.directory). Check again after changing CLI settings or versions.")
                    .font(.caption).foregroundStyle(.secondary)
                if let account = HolySetupAccount(rawValue: runtime), row.authentication.state != .healthy {
                    Button("Sign In…") {
                        guard store.openOrFocusSetupSession(for: .signIn(account), host: host,
                                                           executablePath: row.executable.isEmpty ? nil : row.executable) != nil else {
                            error = "Holy could not open a sign-in terminal on this host."
                            return
                        }
                        dismiss()
                    }.disabled(busy || row.binary.code == "executable_missing")
                }
                if ["claude", "codex", "opencode", "shoggoth", "droid", "cursor", "amp"].contains(runtime) {
                    HStack {
                        Button("Repair \(row.title)") {
                            repairRuntime = runtime
                            removing = false
                            repair()
                        }
                        Button("Remove indicators…") { confirm(runtime: runtime, remove: true) }
                    }.disabled(busy || row.integration.code == "config_override")
                } else {
                    Text("Antigravity setup uses the existing agent-do hook registration on this host. Review its status for this project, then use the native CLI for sign-in and permission choices.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if !busy && error == nil {
                Text("Not checked. Check reads this host's executable, native authentication and hook readiness without starting a conversation.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let session = selectedSession, session.displayRuntime.rawValue == runtime {
                Text(HolyCLIRuntimeReadiness.sessionEvidence(metadata: session.nativeHarnessMetadata,
                    restore: session.record.launchSpec.restoreAttempt?.observation))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Select a session of this runtime on this host to see its exact conversation evidence.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Unavailable usage numbers do not prevent launch. Authentication and approvals stay in the native CLI; Holy never selects billing or grants approval.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(HolyGhosttyTheme.bgElevated))
        .onChange(of: route) { _ in invalidate() }
        .onChange(of: directory) { _ in invalidate() }
        .onAppear {
            if let chosen = selectedSession?.displayRuntime.rawValue, HolySetupAccount.agents.contains(where: { $0.rawValue == chosen }) {
                runtime = chosen
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Returning from native login or /hooks must discard the old result.
            if snapshot != nil { refresh() }
        }
        .confirmationDialog("\(removing ? "Remove indicators for" : "Set up or repair") \(repairRuntime) on \(host?.displayTitle ?? store.localMachineDisplayName)?",
                            isPresented: $confirmingRepair, titleVisibility: .visible) {
            Button(removing ? "Remove selected runtime's indicators" : "Repair selected runtime") { repair() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(removing
                 ? "Removes only this runtime's Holy-owned adapters. Other runtime settings and the common helper stay intact."
                 : "Updates this runtime's Holy-owned adapters and the shared helper through the existing installer. Other runtime settings stay intact. Changed Codex hooks still require your review in /hooks on this host.")
        }
    }

    private func invalidate() {
        requestID = UUID()
        snapshot = nil
        error = nil
        busy = false
    }

    private func refresh() {
        invalidate()
        busy = true
        let token = requestID, target = host, project = directory
        Task {
            do {
                let next = try await HolyCLIReadinessService.shared.check(host: target, directory: project)
                guard requestID == token else { return }
                snapshot = next
                busy = false
            } catch {
                guard requestID == token else { return }
                // Do not display raw native output, config, identity or auth errors.
                self.error = "Readiness is unavailable on this host. Check the connection and native CLI setup, then retry."
                busy = false
            }
        }
    }

    private func repair() {
        invalidate()
        busy = true
        let token = requestID, target = host, selectedRuntime = repairRuntime, remove = removing
        Task {
            do {
                try await HolyCLIReadinessService.shared.repair(runtime: selectedRuntime, host: target, remove: remove)
                guard requestID == token else { return }
                refresh()
            } catch {
                guard requestID == token else { return }
                self.error = "Repair was refused or incomplete. Check for foreign adapter files or custom CLI configuration on this host."
                busy = false
            }
        }
    }

    private func confirm(runtime: String, remove: Bool) {
        repairRuntime = runtime
        removing = remove
        confirmingRepair = true
    }
}
