import Foundation

@MainActor
enum HolyWorkspaceRepository {
    static func loadSnapshot() -> HolyWorkspaceSnapshot {
        var restoredSnapshot = HolyWorkspaceDatabasePersistence.load()
        if restoredSnapshot == nil {
            HolyMigrationService.importLegacyWorkspaceIfNeeded()
            restoredSnapshot = HolyWorkspaceDatabasePersistence.load()
        }

        return restoredSnapshot ?? HolyWorkspacePersistence.load()
    }

    static func save(
        snapshot: HolyWorkspaceSnapshot,
        activeSessions: [HolySession],
        attentionBySessionID: [UUID: HolySessionAttention],
        pendingEvents: [HolySessionEventDraft]
    ) {
        HolyWorkspaceDatabasePersistence.save(
            snapshot,
            activeSessions: activeSessions,
            attentionBySessionID: attentionBySessionID,
            pendingEvents: pendingEvents
        )
    }

    static func scheduleSave(
        snapshot: HolyWorkspaceSnapshot,
        activeSessions: [HolySession],
        attentionBySessionID: [UUID: HolySessionAttention],
        pendingEvents: [HolySessionEventDraft]
    ) {
        HolyWorkspaceDatabasePersistence.startRetentionMaintenance()
        HolyWorkspaceSaveQueue.shared.schedule(.init(
            snapshot: snapshot,
            liveSessionStates: activeSessions.map(HolyWorkspaceLiveSessionState.init(session:)),
            budgetSamples: activeSessions.map(HolyBudgetSampleDraft.init(session:)),
            attentionBySessionID: attentionBySessionID,
            pendingEvents: pendingEvents
        ))
    }
}
