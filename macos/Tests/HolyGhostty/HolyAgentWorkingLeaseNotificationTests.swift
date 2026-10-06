import Foundation
import Testing
@testable import Ghostty

struct HolyAgentWorkingLeaseNotificationTests {
    private let startedAt = Date(timeIntervalSince1970: 1_750_000_000)
    private var deadline: Date { startedAt.addingTimeInterval(HolySessionIndicatorPolicy.workingLease) }

    private func working(token: String = "turn-a", at date: Date? = nil) throws -> HolyAgentStateEnvelope {
        try .init(
            source: HolyAgentStateSource.codex, lifecycle: .working,
            occurredAt: date ?? startedAt, eventToken: token, reasonCode: "user-prompt"
        )
    }

    private func evidence(_ envelope: HolyAgentStateEnvelope, now: Date) -> HolyAgentNotificationEvidence {
        .init(
            envelope: envelope, observedAt: startedAt,
            trackingStartedAt: startedAt, lastNotifiedEventID: nil,
            lastNotifiedOccurredAtMilliseconds: nil, processExited: false, now: now
        )
    }

    @Test func theHookDeadlineProducesOneAlertWithoutCreatingAWireLifecycle() throws {
        let envelope = try working()
        #expect(!HolyAgentNotificationPolicy.shouldNotify(for: evidence(envelope, now: deadline.addingTimeInterval(-1))))
        #expect(HolyAgentNotificationPolicy.shouldNotify(for: evidence(envelope, now: deadline)))
        #expect(envelope.lifecycle == .working)
        #expect(HolyAgentNotificationPolicy.eventID(for: envelope) != envelope.eventIdentity)
        #expect(HolyAgentNotificationPolicy.workingLeaseEvidenceDetail(for: envelope).contains(envelope.eventIdentity))
        #expect(HolyAgentNotificationPolicy.workingLeaseEvidenceDetail(for: envelope).contains(deadline.ISO8601Format()))
    }

    @Test func anAcknowledgedDeadlineSurvivesRestartWithoutRepeatingTheAlert() throws {
        let envelope = try working()
        var metadata = HolySessionAttentionMetadata(sessionID: UUID())
        let didAcknowledge = metadata.acknowledgeAuthoritativeNotification(
            eventID: HolyAgentNotificationPolicy.eventID(for: envelope),
            occurredAtMilliseconds: HolyAgentNotificationPolicy.alertOccurredAtMilliseconds(
                envelope: envelope, observedAt: startedAt
            ), at: deadline
        )
        #expect(didAcknowledge)
        let restored = try JSONDecoder().decode(
            HolySessionAttentionMetadata.self, from: JSONEncoder().encode(metadata)
        )
        #expect(!HolyAgentNotificationPolicy.shouldNotify(for: .init(
            envelope: envelope, observedAt: deadline,
            trackingStartedAt: startedAt, lastNotifiedEventID: restored.lastNotifiedAuthoritativeEventID,
            lastNotifiedOccurredAtMilliseconds: restored.lastNotifiedEventAtMilliseconds,
            processExited: false, now: deadline.addingTimeInterval(1)
        )))
    }

    @Test func repeatedObservationAndANewerHookHaveDifferentAuthority() throws {
        let original = try working()
        #expect(HolyAgentNotificationPolicy.shouldNotify(for: .init(
            envelope: original, observedAt: deadline,
            trackingStartedAt: startedAt, lastNotifiedEventID: nil,
            lastNotifiedOccurredAtMilliseconds: nil, processExited: false,
            producerProcessAlive: true, now: deadline
        )))
        let newer = try working(token: "turn-b", at: deadline)
        #expect(!HolyAgentNotificationPolicy.shouldNotify(for: evidence(newer, now: deadline)))
        #expect(HolyAgentNotificationPolicy.eventID(for: original) != HolyAgentNotificationPolicy.eventID(for: newer))
        let future = try working(token: "future", at: deadline.addingTimeInterval(1))
        #expect(!HolyAgentNotificationPolicy.shouldNotify(for: evidence(future, now: deadline)))
    }

    @Test func deadProcessesDoNotProduceStallAlerts() throws {
        let envelope = try working()
        for processExited in [false, true] {
            #expect(!HolyAgentNotificationPolicy.shouldNotify(for: .init(
                envelope: envelope, observedAt: startedAt,
                trackingStartedAt: startedAt, lastNotifiedEventID: nil,
                lastNotifiedOccurredAtMilliseconds: nil, processExited: processExited,
                producerProcessAlive: false, now: deadline
            )))
        }
        #expect(!HolyAgentNotificationPolicy.shouldNotify(for: .init(
            envelope: envelope, observedAt: startedAt,
            trackingStartedAt: startedAt, lastNotifiedEventID: nil,
            lastNotifiedOccurredAtMilliseconds: nil, processExited: true,
            producerProcessAlive: true, now: deadline
        )))
    }

    @Test func historicalExpiryIsSilentButAnOfflineExpiryNotifies() throws {
        let envelope = try working()
        #expect(!HolyAgentNotificationPolicy.shouldNotify(for: .init(
            envelope: envelope, observedAt: deadline,
            trackingStartedAt: deadline.addingTimeInterval(1), lastNotifiedEventID: nil,
            lastNotifiedOccurredAtMilliseconds: nil, processExited: false,
            now: deadline.addingTimeInterval(1)
        )))
        #expect(HolyAgentNotificationPolicy.shouldNotify(for: evidence(envelope, now: deadline.addingTimeInterval(1))))
    }

    @Test func sharedReadBeforeExpiryCannotSuppressTheLaterWarning() throws {
        let envelope = try working()
        let readWhileWorking = try #require(HolyAgentSeenState.seen(
            acknowledgingEventAtMilliseconds: envelope.occurredAtMilliseconds,
            at: startedAt, after: nil
        ))
        let readAfterExpiry = try #require(HolyAgentSeenState.seen(
            acknowledgingEventAtMilliseconds: HolyAgentNotificationPolicy.alertOccurredAtMilliseconds(
                envelope: envelope, observedAt: deadline
            ), at: deadline, after: readWhileWorking
        ))
        #expect(!HolyAgentNotificationPolicy.sharedSeenAcknowledges(envelope, state: readWhileWorking))
        #expect(HolyAgentNotificationPolicy.sharedSeenAcknowledges(envelope, state: readAfterExpiry))
        let newer = try working(token: "turn-b", at: deadline)
        #expect(!HolyAgentNotificationPolicy.sharedSeenAcknowledges(newer, state: readAfterExpiry))
    }

    @Test func aProducerTokenCannotMasqueradeAsADerivedExpiry() throws {
        let envelope = try working(token: "working-lease-expired")
        #expect(!HolyAgentNotificationPolicy.isWorkingLeaseEventID(envelope.eventIdentity))
        #expect(HolyAgentNotificationPolicy.isWorkingLeaseEventID(HolyAgentNotificationPolicy.eventID(for: envelope)))
    }
}
