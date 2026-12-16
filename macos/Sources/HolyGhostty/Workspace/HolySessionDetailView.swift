import SwiftUI
import GhosttyKit

struct HolySessionDetailView: View {
    let session: HolySession?
    let coordination: HolySessionCoordination
    let ghosttyApp: Ghostty.App?
    var focusMode: Bool = false
    var showsSessionHeader: Bool = true
    var splitSurface: Bool = false
    /// Fog readings and Fresh Lead warm-ups; nil hides the accessory.
    var freshLead: HolyFreshLeadCoordinator?
    var canOfferFreshLead: Bool = false
    var onFreshLead: ((HolySession) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let session {
                if showsSessionHeader {
                    HolyObservedSessionContent(session: session) { observed in
                        sessionHeader(observed)
                    }
                }

                HolyGhosttySurfaceFrame(halo: true) {
                    activeSurface(session: session)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, focusMode ? 0 : 6)
                .padding(.top, showsSessionHeader || focusMode ? 0 : 6)
                .padding(.bottom, focusMode ? 0 : 6)
            } else {
                HolyGhosttyEmptyStateView(
                    title: "No session selected",
                    subtitle: "Create a session or choose one from the roster.",
                    symbol: "rectangle.stack.badge.plus"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Session Header (minimal: title + objective)

    private func sessionHeader(_ session: HolySession) -> some View {
        HStack(alignment: .center, spacing: 8) {
            HolyGhosttyStatusDot(color: phaseColor(for: session))

            Text(session.displayLineTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(HolyGhosttyTheme.textPrimary)
                .lineLimit(1)

            if let subtitle = headerSubtitle(for: session) {
                Text("—")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(HolyGhosttyTheme.textTertiary)

                Text(subtitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HolyGhosttyTheme.textPrimary)
                    .lineLimit(1)
            }

            Spacer()

            if let freshLead {
                HolySessionFreshLeadAccessory(
                    session: session,
                    coordinator: freshLead,
                    canOffer: canOfferFreshLead && onFreshLead != nil,
                    onFreshLead: { onFreshLead?(session) }
                )
            }

            if let headerStatus = headerStatus(for: session) {
                Text(headerStatus.text)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(headerStatus.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func headerSubtitle(for session: HolySession) -> String? {
        var parts: [String] = [HolySessionPresentation.runtimeAndModel(for: session)]
        let launchSpec = session.record.launchSpec

        if launchSpec.transport.isRemote {
            parts.append(launchSpec.transport.summaryText)
        }

        if let tmux = launchSpec.tmux,
           let sessionName = tmux.sessionName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sessionName.isEmpty,
           !session.displayLineTitle.localizedCaseInsensitiveContains(sessionName) {
            parts.append("tmux \(sessionName)")
        }

        return parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    // MARK: - Header Status

    // MARK: - Surface

    @ViewBuilder
    private func activeSurface(session: HolySession) -> some View {
        if session.awaitsRemoteObservation {
            HolyGhosttyEmptyStateView(title: "Waiting for remote session",
                subtitle: session.remoteAttachmentIssue ?? "Holy will reconnect after verifying this session. Open Attach to check again.", symbol: "network")
        } else if let ghosttyApp {
            Ghostty.SurfaceWrapper(surfaceView: session.surfaceView, isSplit: splitSurface)
                .environmentObject(ghosttyApp)
                .id(ObjectIdentifier(session))
        } else {
            HolyGhosttyEmptyStateView(
                title: "Surface unavailable",
                subtitle: "No Ghostty app object injected.",
                symbol: "app.badge"
            )
        }
    }

    // MARK: - Colors

    private func headerStatus(for session: HolySession) -> (text: String, color: Color)? {
        if let runtimeSummary = session.runtimeTelemetrySummaryText {
            return (runtimeSummary, runtimeColor(for: session.runtimeTelemetry.activityKind))
        }

        if let coordinationSummary = coordinationStatusText(for: session) {
            return (coordinationSummary, coordinationStatusColor(for: session))
        }

        if let git = session.gitSnapshot, !git.isClean {
            return (session.changeSummaryText, changeColor(for: session))
        }

        if session.budget.isConfigured || session.budgetTelemetry.hasUsage {
            return (session.budgetSummaryText, budgetColor(for: session))
        }

        return (session.statusText, phaseColor(for: session))
    }

    private func coordinationStatusText(for session: HolySession) -> String? {
        if !coordination.overlappingFiles.isEmpty {
            return HolyCoordinationPhrase.overlappingFiles(count: coordination.overlappingFiles.count)
        }

        if !coordination.sharedWorktreeSessionIDs.isEmpty {
            let count = coordination.sharedWorktreeSessionIDs.count
            let colocation = count == 1 ? "same worktree as 1 session" : "same worktree as \(count) sessions"
            let changedFileCount = coordination.sharedWorktreeChangedFiles.count
            guard changedFileCount > 0 else { return colocation }
            return "\(colocation) · \(HolyCoordinationPhrase.uncommittedFiles(count: changedFileCount))"
        }

        if coordination.hasSharedBranch {
            let count = coordination.sharedBranchSessionIDs.count
            return count == 1 ? "same branch as 1 session" : "same branch as \(count) sessions"
        }

        if session.hasBranchOwnershipDrift {
            return "branch drift"
        }

        return nil
    }

    private func coordinationStatusColor(for session: HolySession) -> Color {
        // Asks the model what counts as blocking rather than reading the
        // overlap list, which no longer carries shared-checkout co-location.
        if coordination.hasBlockingConflict || session.hasBranchOwnershipDrift {
            return HolyGhosttyTheme.warning
        }

        return HolyGhosttyTheme.textTertiary
    }

    private func phaseColor(for session: HolySession?) -> Color {
        guard let session else { return HolyGhosttyTheme.textTertiary }
        switch session.phase {
        case .active:
            return HolyGhosttyTheme.textTertiary
        case .working:
            return HolyAgentPalette.workingBlue
        case .waitingInput:
            return HolyWaitingFreshness(age: Date.now.timeIntervalSince(session.activityAt)).color
        case .completed:
            return HolyAgentPalette.done
        case .failed:       return HolyGhosttyTheme.danger
        }
    }

    private func branchColor(for session: HolySession) -> Color {
        if session.hasBranchOwnershipDrift { return HolyGhosttyTheme.warning }
        if session.gitSnapshot?.hasConflicts == true { return HolyGhosttyTheme.danger }
        return session.gitSnapshot == nil ? HolyGhosttyTheme.textTertiary : HolyGhosttyTheme.accentSoft
    }

    private func changeColor(for session: HolySession) -> Color {
        guard let gitSnapshot = session.gitSnapshot else { return HolyGhosttyTheme.textTertiary }
        if gitSnapshot.hasConflicts { return HolyGhosttyTheme.danger }
        return gitSnapshot.isClean ? HolyGhosttyTheme.success : HolyGhosttyTheme.warning
    }

    private func budgetColor(for session: HolySession) -> Color {
        switch session.budgetStatus {
        case .none:
            return HolyGhosttyTheme.textTertiary
        case .healthy:
            return HolyGhosttyTheme.success
        case .warning:
            return HolyGhosttyTheme.warning
        case .exceeded:
            return HolyGhosttyTheme.danger
        }
    }

    private func runtimeColor(for kind: HolySessionActivityKind) -> Color {
        switch kind {
        case .approval:
            guard let session else { return HolyAgentPalette.agingWait }
            return HolyWaitingFreshness(age: Date.now.timeIntervalSince(session.activityAt)).color
        case .planningQuestion:
            return HolyAgentPalette.planningQuestion
        case .stalled, .looping:
            return HolyAgentPalette.stalled
        case .failure:
            return HolyGhosttyTheme.danger
        case .completion:
            return HolyAgentPalette.done
        case .swarming:
            return HolyAgentPalette.swarmGold
        case .progress, .reading, .editing, .command:
            return HolyAgentPalette.workingBlue
        case .idle:
            return HolyGhosttyTheme.textTertiary
        }
    }
}

/// All session surfaces read the existing session model evidence. A launch
/// preference alone never becomes a claim about the current model.
@MainActor
enum HolySessionPresentation {
    static func modelLabel(for session: HolySession) -> String {
        inlineModelLabel(for: session) ?? "Model unavailable"
    }

    static func inlineModelLabel(for session: HolySession) -> String? {
        guard session.displayRuntime != .shell,
              let selection = session.modelSelection, selection.runtime == session.displayRuntime else { return nil }
        return selection.shorthand
    }

    static func runtimeAndModel(for session: HolySession) -> String {
        guard session.displayRuntime != .shell else { return session.displayRuntime.displayName }
        return "\(session.displayRuntime.displayName) · \(modelLabel(for: session))"
    }
}

/// The quiet fog tag, Lead indicator, and one-click non-destructive Fresh Lead
/// pill button.
struct HolySessionFreshLeadAccessory: View {
    @ObservedObject var session: HolySession
    @ObservedObject var coordinator: HolyFreshLeadCoordinator
    let canOffer: Bool
    let onFreshLead: () -> Void

    static let freshLeadHelp = "Open a clean Antigravity Lead (gemini-4-carbon, medium) beside this session "
        + "(keeping this session open so you can close it whenever you want): same repository, host, and tmux "
        + "server, with zero baton carried over. The new Lead immediately takes focus and warms up over three "
        + "rounds: code and commits, meaning, and the live war plan."

    var body: some View {
        let reading = coordinator.reading(for: session.id)
        let inFog = reading?.level == .fog
        let warmup = coordinator.warmup(for: session.id)
        let isBooting = warmup.map { !$0.isFinished } ?? false

        HStack(spacing: 8) {
            if canOffer, !isBooting {
                let opening = coordinator.isReplacing(session.id)
                let pillAccent = inFog ? HolyGhosttyTheme.warning : HolyGhosttyTheme.leadAccent
                Button {
                    coordinator.clearError(for: session.id)
                    onFreshLead()
                } label: {
                    Text(opening ? "Opening Lead…" : "Fresh Lead")
                        .font(.system(size: 10, weight: inFog ? .semibold : .medium))
                        .foregroundStyle(opening ? HolyGhosttyTheme.textTertiary : pillAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule().fill(opening ? HolyGhosttyTheme.bgSurface : pillAccent.opacity(inFog ? 0.14 : 0.10))
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                opening ? Color.white.opacity(0.12) : pillAccent.opacity(inFog ? 0.48 : 0.34),
                                lineWidth: 1
                            )
                        )
                }
                .buttonStyle(.plain)
                .disabled(opening)
                .help(Self.freshLeadHelp)
            }

            if let warmup, let status = warmup.statusText {
                let badgeColor = warmup.failure == nil ? HolyGhosttyTheme.leadAccent : HolyGhosttyTheme.warning
                Text(status)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(badgeColor.opacity(0.12)))
                    .overlay(Capsule().strokeBorder(badgeColor.opacity(0.34), lineWidth: 0.8))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(Self.warmupHelp(warmup))
            }

            let tag: String? = if let activeTag = reading?.tagText {
                activeTag
            } else if session.isLeadSession {
                if let tokens = reading?.contextTokens {
                    "0x compact · \(HolySessionFreshnessReading.thousands(tokens)) ctx"
                } else {
                    "0x compact"
                }
            } else {
                nil
            }
            if let tag {
                Text(tag)
                    .font(.system(size: 10, weight: inFog ? .semibold : .medium))
                    .foregroundStyle(inFog ? HolyGhosttyTheme.warning : HolyGhosttyTheme.textTertiary)
                    .lineLimit(1)
                    .help(reading?.detailText ?? "0 compactions in this conversation; no context size reported yet. Fresh Lead starts a clean conversation beside this session.")
            }

            if let error = coordinator.error(for: session.id) {
                Button {
                    coordinator.clearError(for: session.id)
                } label: {
                    Text("Fresh Lead: \(error) ×")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(HolyGhosttyTheme.warning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 320, alignment: .leading)
                }
                .buttonStyle(.plain)
                .help(error + " Click to dismiss.")
            }
        }
    }

    static func warmupHelp(_ warmup: HolyFreshLeadWarmup) -> String {
        var lines: [String] = []
        if let failure = warmup.failure { lines.append(failure) }
        if let hold = warmup.hold { lines.append("Held: \(hold)") }
        if let prompt = warmup.prompts.prompt(round: warmup.round) { lines.append("Round \(warmup.round): \(prompt)") }
        if let note = warmup.prompts.overrideNote { lines.append(note) }
        lines += warmup.receipts
        return lines.joined(separator: "\n")
    }
}

struct HolyObservedSessionContent<Content: View>: View {
    @ObservedObject var session: HolySession
    @ViewBuilder var content: (HolySession) -> Content

    var body: some View { content(session) }
}
