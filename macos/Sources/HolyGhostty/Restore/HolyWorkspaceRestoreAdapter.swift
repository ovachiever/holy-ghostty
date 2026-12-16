import Foundation

/// Thin box between the restore engine and the workspace store. The engine
/// owns this object strongly; the store reference inside is weak, so the
/// store → engine → adapter chain never cycles.
@MainActor
final class HolyWorkspaceRestoreAdapter: HolyRestoreWorkspaceAdapting {
    private weak var store: HolyWorkspaceStore?

    init(store: HolyWorkspaceStore) {
        self.store = store
    }

    var restoreCandidateBatch: HolyCrashRestoreBatch {
        store?.crashRestoreBatch ?? .empty
    }

    func rosterOwnsSession(withHolyID id: UUID) -> Bool {
        store?.sessions.contains { $0.id == id } ?? false
    }

    func rosterOwnsTmuxSessionName(_ name: String) -> Bool {
        store?.sessions.contains {
            $0.record.launchSpec.tmux?.normalized.sessionName == name
        } ?? false
    }

    func rosterOwnsTarget(_ spec: HolySessionLaunchSpec) -> Bool {
        store?.sessions.contains {
            let existing = $0.record.launchSpec
            return HolyRestoreAttempt.host(existing) == HolyRestoreAttempt.host(spec)
                && existing.tmux?.normalized.socketName == spec.tmux?.normalized.socketName
                && existing.tmux?.normalized.sessionName == spec.tmux?.normalized.sessionName
        } ?? false
    }

    func persistPlannedLaunchSpec(archiveID: UUID, launchSpec: HolySessionLaunchSpec) {
        store?.updateArchivedSessionLaunchSpecForRestore(
            archiveID: archiveID,
            launchSpec: launchSpec
        )
    }

    func rosterOwnsConversation(_ id: String, spec: HolySessionLaunchSpec) -> Bool {
        store?.sessions.contains {
            $0.record.effectiveHarnessSessionID == id
                && $0.record.launchSpec.runtime == spec.runtime
                && HolyRestoreAttempt.host($0.record.launchSpec) == HolyRestoreAttempt.host(spec)
        } ?? false
    }

    func launchSibling(_ spec: HolySessionLaunchSpec) -> UUID? {
        store?.createSession(with: spec, origin: .directLaunch)?.id
    }

    func persistRecoveryLaunchSpec(archiveID: UUID, launchSpec: HolySessionLaunchSpec) throws {
        guard let store else { throw CocoaError(.fileNoSuchFile) }
        try store.persistRecoveryLaunchSpec(archiveID: archiveID, launchSpec: launchSpec)
    }

    func attachRestoredArchive(archiveID: UUID, launchSpec: HolySessionLaunchSpec) -> Bool {
        store?.attachRestoredArchivedSession(
            archiveID: archiveID,
            launchSpec: launchSpec
        ) ?? false
    }

    func deleteArchives(archiveIDs: [UUID]) {
        store?.deleteArchives(withIDs: archiveIDs)
    }

    var lastShutdown: HolyRestoreShutdownEvent? {
        store?.lastShutdown
    }

    func recordRestoreRun(_ run: HolyRestoreRunRecord) throws {
        guard let store else { throw CocoaError(.fileNoSuchFile) }
        try store.recordRestoreRun(run)
    }
}
