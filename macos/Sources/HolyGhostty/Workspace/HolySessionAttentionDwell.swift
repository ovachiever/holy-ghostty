import Foundation

/// A selected row is navigation, not evidence of attention. The mn-a0406e
/// work order specifies a 1-2 second continuous dwell; use its upper bound.
struct HolySessionAttentionDwell {
    static let requiredDuration: TimeInterval = 2
    private var sessionID: UUID?
    private var beganAt: TimeInterval?

    mutating func observe(sessionID: UUID?, eligible: Bool, now: TimeInterval) -> Bool {
        guard eligible, let sessionID, now.isFinite else {
            self = Self()
            return false
        }
        guard self.sessionID == sessionID, let beganAt, now >= beganAt else {
            self.sessionID = sessionID
            self.beganAt = now
            return false
        }
        return now - beganAt >= Self.requiredDuration
    }

    func remaining(at now: TimeInterval) -> TimeInterval {
        guard let beganAt, now >= beganAt else { return Self.requiredDuration }
        return max(0, Self.requiredDuration - (now - beganAt))
    }
}
