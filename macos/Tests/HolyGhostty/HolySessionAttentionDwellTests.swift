import Foundation
import Testing
@testable import Ghostty

struct HolySessionAttentionDwellTests {
    @Test func launchChurnDoesNotAcknowledgeAnyOfTheTwentyFiveReportedSessions() {
        var dwell = HolySessionAttentionDwell()
        let duration = HolySessionAttentionDwell.requiredDuration
        for index in 0..<25 { // The affected fleet size in mn-a0406e's receipt.
            let ready = dwell.observe(sessionID: UUID(), eligible: true, now: Double(index) * duration / 2)
            #expect(!ready)
        }
    }

    @Test func repeatedObservationsPreserveOneContinuousDwell() {
        var dwell = HolySessionAttentionDwell()
        let session = UUID()
        let duration = HolySessionAttentionDwell.requiredDuration
        let initial = dwell.observe(sessionID: session, eligible: true, now: 0)
        let halfway = dwell.observe(sessionID: session, eligible: true, now: duration / 2)
        let ready = dwell.observe(sessionID: session, eligible: true, now: duration)
        #expect(!initial)
        #expect(!halfway)
        #expect(ready)
        #expect(dwell.remaining(at: duration) == 0)
    }

    @Test func losingVisibilityRestartsTheEntireDwell() {
        var dwell = HolySessionAttentionDwell()
        let session = UUID()
        let duration = HolySessionAttentionDwell.requiredDuration
        _ = dwell.observe(sessionID: session, eligible: true, now: 0)
        let hidden = dwell.observe(sessionID: session, eligible: false, now: duration / 2)
        let refocused = dwell.observe(sessionID: session, eligible: true, now: duration)
        let tooSoon = dwell.observe(sessionID: session, eligible: true, now: duration * 1.5)
        let ready = dwell.observe(sessionID: session, eligible: true, now: duration * 2)
        #expect(!hidden)
        #expect(!refocused)
        #expect(!tooSoon)
        #expect(ready)
    }

    @Test func returningToAnEarlierSessionCannotReuseItsPreviousDwell() {
        var dwell = HolySessionAttentionDwell()
        let first = UUID()
        let second = UUID()
        let duration = HolySessionAttentionDwell.requiredDuration
        _ = dwell.observe(sessionID: first, eligible: true, now: 0)
        _ = dwell.observe(sessionID: second, eligible: true, now: duration / 2)
        let returned = dwell.observe(sessionID: first, eligible: true, now: duration)
        #expect(!returned)
        #expect(dwell.remaining(at: duration) == duration)
    }

    @Test func nilSelectionInvalidClockAndClockRollbackFailClosed() {
        var dwell = HolySessionAttentionDwell()
        let session = UUID()
        let duration = HolySessionAttentionDwell.requiredDuration
        _ = dwell.observe(sessionID: session, eligible: true, now: duration)
        let rollback = dwell.observe(sessionID: session, eligible: true, now: 0)
        let invalid = dwell.observe(sessionID: session, eligible: true, now: .nan)
        let nilSelection = dwell.observe(sessionID: nil, eligible: true, now: duration)
        let restored = dwell.observe(sessionID: session, eligible: true, now: duration * 2)
        #expect(!rollback)
        #expect(!invalid)
        #expect(!nilSelection)
        #expect(!restored)
    }
}
