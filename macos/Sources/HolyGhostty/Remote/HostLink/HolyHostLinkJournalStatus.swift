import Foundation

/// Journal durability is independent of complete live observations.
struct HolyHostLinkJournalStatus: Sendable, Equatable {
    let state: String
    let error: String
    let lastSuccessAt: Date?
    let lagMilliseconds: Int
    let pendingScopes: Int
    let activeWorkers: Int
    let retainedScopes: Int
    let staged: Int
    let completed: Int
    let failed: Int
    let coalesced: Int
    let unsavedDeparted: Int

    init(_ value: [String: Any]) throws {
        func count(_ key: String) throws -> Int {
            guard let number = value[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue >= 0, number.doubleValue < Double(Int.max),
                  number.doubleValue == Double(number.intValue) else { throw HolyHostLinkWireError.invalidEnvelope }
            return number.intValue
        }
        guard let state = value["state"] as? String, ["healthy", "pending", "failed"].contains(state),
              let error = value["error"] as? String else { throw HolyHostLinkWireError.invalidEnvelope }
        self.state = state
        self.error = error
        if value["last_success_ms"] is NSNull {
            lastSuccessAt = nil
        } else {
            lastSuccessAt = try Date(timeIntervalSince1970: Double(count("last_success_ms")) / 1000)
        }
        lagMilliseconds = try count("lag_ms")
        pendingScopes = try count("pending_scopes")
        activeWorkers = try count("active_workers")
        retainedScopes = try count("retained_scopes")
        staged = try count("staged")
        completed = try count("completed")
        failed = try count("failed")
        coalesced = try count("coalesced")
        unsavedDeparted = try count("unsaved_departed")
        guard activeWorkers <= 1 else { throw HolyHostLinkWireError.invalidEnvelope }
        // Subtract from the validated total so malformed counters cannot
        // overflow the host integer while checking conservation.
        var remaining = staged
        for count in [completed, failed, coalesced, pendingScopes, activeWorkers] {
            guard count <= remaining else { throw HolyHostLinkWireError.invalidEnvelope }
            remaining -= count
        }
        guard remaining == 0 else {
            throw HolyHostLinkWireError.invalidEnvelope
        }
    }

    var issue: String? {
        if state == "failed" { return "Host history could not be saved: \(error). Live status is separate." }
        if state == "pending", lagMilliseconds >= 2000 { return "Host history is waiting to be saved (\(lagMilliseconds / 1000) s). Live status is separate." }
        return nil
    }
}
