import Foundation
import Testing
@testable import Ghostty

struct HolyHostLinkCleanupTests {
    @Test func cleanupRefusalPreservesEvidenceAndGivesTheRealUnlock() {
        let evidence = "Host studio; marker ~/.holy-host-link/cleanup-blocked-fixture; PID 22002, start darwin:123:000001, group 22002; scope holy. Open Hosts > Cleanup Blocks > Unlock."
        let failure = HolyHostLinkFailure.operationFrame([
            "code": "mutation_cleanup_unresolved", "stage": "admission", "evidence": evidence,
        ])
        let message = HolyHostLinkCleanupBlock.preparationMessage(failure)
        #expect(message.contains(evidence))
        #expect(!message.contains("Reattach to reconcile"))
    }

    @Test func ordinaryUnknownOutcomeStillExplainsReconciliation() {
        let failure = HolyHostLinkFailure(code: "outcome_unknown", stage: "operation")
        #expect(HolyHostLinkCleanupBlock.preparationMessage(failure).contains("Reattach to reconcile"))
    }

    @Test func reviewedUnlockPinsMarkerEvidenceAndOperator() throws {
        let row = HolyHostLinkCleanupBlock(marker: "cleanup-blocked-fixture", digest: "reviewed-digest",
            host: "studio", pid: "22002", start: "darwin:123:000001", pgid: "22002",
            socket: "holy", state: "live", observed: "matching process")
        let request = row.unlockOperation(actor: "operator@macbook", reason: "inspected helper")
        #expect(request.isMutation)
        #expect(request.kind == .cleanupUnlock)
        #expect(request.arguments == ["marker": row.marker, "digest": row.digest,
                                     "actor": "operator@macbook", "reason": "inspected helper"])
        for text in ["studio", "22002", "darwin:123:000001", "holy", "matching process"] {
            #expect(row.evidenceDescription.contains(text))
        }
        let encoded = """
        [{"marker":"cleanup-blocked-fixture","digest":"reviewed-digest","host":"studio","pid":"22002","start":"darwin:123:000001","pgid":"22002","socket":"holy","state":"live","observed":"matching process"}]
        """
        #expect(try HolyHostLinkCleanupBlock.decode(.init(values: ["blocks": encoded])) == [row])
    }
}
