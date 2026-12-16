import Foundation

/// One exact tmux server whose pane-scoped agent-state options should be read.
///
/// Callers expand any socket probing into explicit endpoints before starting the
/// monitor. That keeps every poll to exactly one `list-panes` command for one
/// host/socket pair instead of re-running the heavyweight discovery pipeline.
struct HolyTmuxAgentStateEndpoint: Hashable, Sendable {
    enum Location: Hashable, Sendable {
        case local
        case remote(sshDestination: String)
    }

    let hostID: UUID
    let hostLabel: String
    let location: Location
    let socketName: String?

    init(
        hostID: UUID,
        hostLabel: String,
        location: Location,
        socketName: String?
    ) {
        self.hostID = hostID
        self.hostLabel = hostLabel
        self.location = location
        let trimmed = socketName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.socketName = trimmed?.isEmpty == false ? trimmed : nil
    }

    var pollInterval: TimeInterval {
        switch location {
        case .local:
            1
        case .remote:
            0.75
        }
    }

    var commandTimeout: TimeInterval {
        switch location {
        case .local:
            0.8
        case .remote:
            1.2
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.location == rhs.location
            && lhs.socketName == rhs.socketName
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(location)
        hasher.combine(socketName)
    }
}

/// Stable identity for one observed tmux session.
struct HolyTmuxAgentStateObservationKey: Hashable, Sendable {
    let hostID: UUID
    let socketName: String?
    let sessionName: String
}

/// Integrity result for all pane producers found under one tmux session.
enum HolyTmuxAgentStateObservationIntegrity: String, Equatable, Sendable {
    /// The panes exist, but none has published the reserved option.
    case noState
    /// Every non-empty producer published the same valid envelope.
    case valid
    /// No valid envelope exists and at least one producer value is malformed.
    case invalid
    /// Producers disagree. Consumers must not choose a winner.
    case conflicting
}

/// A grouped, fail-closed observation of every pane producer in one session.
struct HolyTmuxAgentStateObservation: Equatable, Sendable {
    let key: HolyTmuxAgentStateObservationKey
    let observedAt: Date
    let paneIDs: [String]
    let integrity: HolyTmuxAgentStateObservationIntegrity
    let envelope: HolyAgentStateEnvelope?
    /// Independent completion register. A later `ended` or `idle` latest-state
    /// write cannot erase an unread completion while Holy is detached.
    let lastFinishedEnvelope: HolyAgentStateEnvelope?
    /// Independent committed-user-prompt register. Later tool, finish, and
    /// ended events cannot erase the only evidence allowed to earn blue.
    let lastUsedEnvelope: HolyAgentStateEnvelope?
    /// Session-scoped human acknowledgement written by any attached Holy.
    /// nil is fail-closed: a missing or malformed value never clears unread.
    let seenState: HolyAgentSeenState?
    /// Preserved only when there is a single unambiguous producer value.
    /// Conflicts intentionally expose neither candidate as authoritative.
    let rawWireValue: String?
    let rawLastFinishedWireValue: String?
    let rawLastUsedWireValue: String?
    /// Whether the single pane that published the latest-state register still
    /// runs a non-shell foreground process. A dead pane proves exit, but a
    /// shell can be a tool child. nil for shells, ambiguous producer panes,
    /// or unreadable commands: unknown must degrade to lease behavior,
    /// never invalidate a claim.
    let producerHasLiveProcess: Bool?
    /// Last output activity in the producer pane's window. Diagnostic evidence
    /// for stalled-agent handling only; pane redraws cannot renew a hook lease.
    let producerLastOutputAt: Date?
    /// When the session's armed /loop wakeup will fire. Read from
    /// the independent @holy_watcher_v1 register; nil when no pane publishes
    /// a valid claim or when multiple panes disagree.
    let watcherFireAt: Date?
    var harnessIdentityEnvelope: HolyAgentStateEnvelope?
    var harnessMetadata: HolyHarnessMetadata?
}

struct HolyTmuxAgentStateSnapshot: Equatable, Sendable {
    let endpoint: HolyTmuxAgentStateEndpoint
    let observedAt: Date
    let observations: [HolyTmuxAgentStateObservationKey: HolyTmuxAgentStateObservation]
    let failure: HolyTmuxAgentStateMonitorFailure?
    var journal: HolyHostLinkJournalStatus?
}

struct HolyTmuxAgentStateMonitorFailure: Error, Equatable, LocalizedError, Sendable {
    enum Kind: String, Equatable, Sendable {
        case invalidEndpoint
        case launchFailed
        case timedOut
        case commandFailed
        case outputTooLarge
        case malformedOutput
    }

    let kind: Kind
    let context: String

    var errorDescription: String? {
        switch kind {
        case .invalidEndpoint:
            "Invalid tmux agent-state endpoint: \(context)"
        case .launchFailed:
            "Could not launch tmux agent-state inspection: \(context)"
        case .timedOut:
            "Tmux agent-state inspection timed out: \(context)"
        case .commandFailed:
            "Tmux agent-state inspection failed: \(context)"
        case .outputTooLarge:
            "Tmux agent-state inspection exceeded its bounded output limit"
        case .malformedOutput:
            "Tmux agent-state inspection returned malformed grouped output"
        }
    }
}

/// Shared register semantics for local legacy reads and framed remote reads.
enum HolyAgentStateParser {
    private static let fieldSeparator = "\u{1F}"
    private static let maximumOutputBytes = 4 * 1_024 * 1_024
    private static let maximumLineBytes = 2 * 1_024
    private static let maximumPaneRows = 4_096
    private struct RegisterResolution {
        let envelope: HolyAgentStateEnvelope?
        let rawWireValue: String?
        let isConflicting: Bool
        let isInvalid: Bool
    }
    private struct PaneValue {
        let paneID: String
        let rawWireValue: String?
        let rawLastFinishedWireValue: String?
        let rawLastUsedWireValue: String?
        let rawSeenValue: String?
        let isDead: Bool
        let currentCommand: String?
        let windowActivityAt: Date?
        let rawWatcherValue: String?
        let rawIdentityValue: String?
    }

    static func parse(
        stdout: String,
        endpoint: HolyTmuxAgentStateEndpoint,
        observedAt: Date
    ) throws -> [HolyTmuxAgentStateObservationKey: HolyTmuxAgentStateObservation] {
        guard stdout.utf8.count <= maximumOutputBytes else {
            throw HolyTmuxAgentStateMonitorFailure(
                kind: .outputTooLarge,
                context: endpoint.hostLabel
            )
        }

        let lines = stdout.split(whereSeparator: { $0.isNewline })
        guard lines.count <= maximumPaneRows else {
            throw HolyTmuxAgentStateMonitorFailure(
                kind: .outputTooLarge,
                context: endpoint.hostLabel
            )
        }

        guard lines.allSatisfy({ $0.utf8.count <= maximumLineBytes }) else {
            throw HolyTmuxAgentStateMonitorFailure(kind: .outputTooLarge, context: endpoint.hostLabel)
        }
        return try parse(rows: lines.map { $0.components(separatedBy: fieldSeparator) }, endpoint: endpoint, observedAt: observedAt)
    }

    /// Lossless field transport. No legacy delimiter, line, or fleet-size cap
    /// is applied to framed snapshots. Register validators retain their bounds.
    static func parse(panes: [HolyHostLinkPane], endpoint: HolyTmuxAgentStateEndpoint,
                      observedAt: Date) throws -> [HolyTmuxAgentStateObservationKey: HolyTmuxAgentStateObservation] {
        let keys = ["session_name", "pane_id", "@holy_agent_state_v1", "@holy_agent_last_finished_v1",
                    "@holy_agent_last_used_v1", "@holy_seen_v1", "pane_dead", "pane_current_command",
                    "window_activity", "@holy_watcher_v1", "@holy_harness_identity_v1"]
        guard panes.allSatisfy({ pane in keys.allSatisfy { pane.fields[$0] != nil } }) else {
            throw HolyTmuxAgentStateMonitorFailure(kind: .malformedOutput, context: endpoint.hostLabel)
        }
        var observations = try parse(rows: panes.map { pane in keys.map { pane[$0] } }, endpoint: endpoint, observedAt: observedAt)
        for (sessionName, sessionPanes) in Dictionary(grouping: panes, by: { $0["session_name"] }) {
            let producers = sessionPanes.filter {
                !$0["@holy_hook_owner_v1"].isEmpty || !$0["@holy_harness_metadata_v1"].isEmpty
            }
            let candidates = producers.compactMap(HolyHarnessMetadata.init)
            // More than one producer in a session is ambiguous, even if a
            // label happens to match. Preserve the rest of the snapshot.
            if producers.count == 1 && candidates.count == 1 {
                let key = HolyTmuxAgentStateObservationKey(hostID: endpoint.hostID,
                    socketName: endpoint.socketName, sessionName: sessionName)
                observations[key]?.harnessMetadata = candidates[0]
            }
        }
        return observations
    }

    private static func parse(rows: [[String]], endpoint: HolyTmuxAgentStateEndpoint,
                              observedAt: Date) throws -> [HolyTmuxAgentStateObservationKey: HolyTmuxAgentStateObservation] {
        var grouped: [String: [PaneValue]] = [:]
        for fields in rows {
            // Accept snapshots emitted by generation 5 during a rolling upgrade.
            guard (10 ... 11).contains(fields.count),
                  !fields[0].isEmpty,
                  !fields[1].isEmpty else {
                throw HolyTmuxAgentStateMonitorFailure(
                    kind: .malformedOutput,
                    context: endpoint.hostLabel
                )
            }

            let sessionName = String(fields[0])
            let paneID = String(fields[1])
            let rawWireValue = fields[2].isEmpty ? nil : String(fields[2])
            let rawLastFinishedWireValue = fields[3].isEmpty ? nil : String(fields[3])
            grouped[sessionName, default: []].append(PaneValue(
                paneID: paneID,
                rawWireValue: rawWireValue,
                rawLastFinishedWireValue: rawLastFinishedWireValue,
                rawLastUsedWireValue: fields[4].isEmpty ? nil : String(fields[4]),
                rawSeenValue: fields[5].isEmpty ? nil : String(fields[5]),
                isDead: fields[6] == "1",
                currentCommand: fields[7].isEmpty ? nil : String(fields[7]),
                windowActivityAt: Int64(fields[8]).map { Date(timeIntervalSince1970: TimeInterval($0)) },
                rawWatcherValue: fields[9].isEmpty ? nil : String(fields[9]),
                rawIdentityValue: fields.count == 11 && !fields[10].isEmpty ? String(fields[10]) : nil
            ))
        }

        var observations: [HolyTmuxAgentStateObservationKey: HolyTmuxAgentStateObservation] = [:]
        for (sessionName, paneValues) in grouped {
            let key = HolyTmuxAgentStateObservationKey(
                hostID: endpoint.hostID,
                socketName: endpoint.socketName,
                sessionName: sessionName
            )
            let paneIDs = Array(Set(paneValues.map(\.paneID))).sorted()
            let nonEmptyValues = paneValues.compactMap(\.rawWireValue)
            let nonEmptyFinishedValues = paneValues.compactMap(\.rawLastFinishedWireValue)
            let nonEmptyUsedValues = paneValues.compactMap(\.rawLastUsedWireValue)
            let used = resolveRegister(
                nonEmptyUsedValues,
                requiringReasonCode: HolyAgentStateTransport.humanUseReasonCode
            )
            let identityValues = paneValues.compactMap(\.rawIdentityValue)
            let identity = resolveRegister(identityValues, requiringReasonCode: "identity")
            // Older hosts have no identity register. Their committed prompt
            // can supply identity, but never downgrade an explicit conflict.
            let identityEnvelope = identityValues.isEmpty ? used.envelope : identity.envelope
            let seenState = seenState(fromRawValues: paneValues.map(\.rawSeenValue))

            guard !nonEmptyValues.isEmpty || !nonEmptyFinishedValues.isEmpty else {
                observations[key] = HolyTmuxAgentStateObservation(
                    key: key,
                    observedAt: observedAt,
                    paneIDs: paneIDs,
                    integrity: .noState,
                    envelope: nil,
                    lastFinishedEnvelope: nil,
                    lastUsedEnvelope: used.envelope,
                    seenState: seenState,
                    rawWireValue: nil,
                    rawLastFinishedWireValue: nil,
                    rawLastUsedWireValue: used.rawWireValue,
                    producerHasLiveProcess: nil,
                    producerLastOutputAt: nil,
                    watcherFireAt: watcherFireAt(fromRawValues: paneValues.compactMap(\.rawWatcherValue)),
                    harnessIdentityEnvelope: identityEnvelope
                )
                continue
            }

            // A long-running tmux session can retain a pane value from before
            // harness identity rode the wire beside a newer identified value.
            // That is migration residue, not an eternal conflict. Resolve each
            // independent register by wire authority first and producer time
            // second. Equal-authority, equal-time disagreement still fails
            // closed and becomes an explicit workspace conflict.
            let current = resolveRegister(nonEmptyValues)
            let finished = resolveRegister(
                nonEmptyFinishedValues,
                requiring: .finished
            )
            let currentEnvelope = current.envelope
            let finishedEnvelope = finished.envelope

            // Process evidence belongs to the elected current producer, not to
            // every stale pane that carries a superseded register value.
            // Duplicate winning producers remain ambiguous and fail closed.
            let producerPanes = currentEnvelope.map { envelope in
                paneValues.filter { pane in
                    guard let raw = pane.rawWireValue,
                          let candidate = try? HolyAgentStateEnvelope(wireValue: raw) else {
                        return false
                    }
                    return candidate == envelope
                }
            } ?? []
            let producerHasLiveProcess: Bool?
            let producerLastOutputAt: Date?
            if producerPanes.count == 1, let producer = producerPanes.first {
                if producer.isDead {
                    producerHasLiveProcess = false
                } else if let command = producer.currentCommand {
                    if shellCommandNames.contains(command.lowercased()) {
                        // Harnesses run tool calls as shell children, so sampling
                        // zsh/bash is not proof that the producer exited. This
                        // evidence has the same authority for every wire source:
                        // unknown cannot invalidate or renew the hook lease.
                        producerHasLiveProcess = nil
                    } else {
                        producerHasLiveProcess = true
                    }
                } else {
                    producerHasLiveProcess = nil
                }
                producerLastOutputAt = producer.windowActivityAt
            } else {
                producerHasLiveProcess = nil
                producerLastOutputAt = nil
            }

            // Latest lifecycle and last-finished are separate integrity
            // domains. One malformed register cannot erase a valid envelope
            // from the other domain.
            let integrity: HolyTmuxAgentStateObservationIntegrity
            if current.isConflicting || finished.isConflicting {
                integrity = .conflicting
            } else if current.isInvalid || finished.isInvalid {
                integrity = .invalid
            } else if currentEnvelope != nil || finishedEnvelope != nil {
                integrity = .valid
            } else {
                integrity = .invalid
            }

            observations[key] = HolyTmuxAgentStateObservation(
                key: key,
                observedAt: observedAt,
                paneIDs: paneIDs,
                integrity: integrity,
                envelope: currentEnvelope,
                lastFinishedEnvelope: finishedEnvelope,
                lastUsedEnvelope: used.envelope,
                seenState: seenState,
                rawWireValue: current.rawWireValue,
                rawLastFinishedWireValue: finished.rawWireValue,
                rawLastUsedWireValue: used.rawWireValue,
                producerHasLiveProcess: producerHasLiveProcess,
                producerLastOutputAt: producerLastOutputAt,
                watcherFireAt: watcherFireAt(fromRawValues: paneValues.compactMap(\.rawWatcherValue)),
                harnessIdentityEnvelope: identityEnvelope
            )
        }

        return observations
    }

    /// Elects one authoritative pane register without letting stale migration
    /// residue become a permanent conflict. Identified envelopes outrank the
    /// legacy blank-session shape; within one shape, the newest producer
    /// timestamp wins. Only disagreement at the winning rank is ambiguous.
    private static func resolveRegister(
        _ rawValues: [String],
        requiring lifecycle: HolyAgentLifecycleState? = nil,
        requiringReasonCode reasonCode: String? = nil
    ) -> RegisterResolution {
        var validByCanonicalWire: [String: HolyAgentStateEnvelope] = [:]
        var invalidValues: Set<String> = []

        for rawValue in rawValues {
            do {
                let envelope = try HolyAgentStateEnvelope(wireValue: rawValue)
                guard lifecycle == nil || envelope.lifecycle == lifecycle,
                      reasonCode == nil || envelope.reasonCode == reasonCode else {
                    invalidValues.insert(rawValue)
                    continue
                }
                validByCanonicalWire[envelope.wireValue] = envelope
            } catch {
                invalidValues.insert(rawValue)
            }
        }

        guard !validByCanonicalWire.isEmpty else {
            return .init(
                envelope: nil,
                rawWireValue: invalidValues.count == 1 ? invalidValues.first : nil,
                isConflicting: false,
                isInvalid: !invalidValues.isEmpty
            )
        }

        // Unknown or malformed values remain a real conflict beside valid
        // state. They might be a future format with facts this build cannot
        // interpret. Only parseable stale values may be superseded.
        guard invalidValues.isEmpty else {
            return .init(
                envelope: nil,
                rawWireValue: nil,
                isConflicting: true,
                isInvalid: false
            )
        }

        let values = Array(validByCanonicalWire.values)
        let identifiedRank = values.contains(where: { $0.sessionID != nil })
        let formatCandidates = values.filter { ($0.sessionID != nil) == identifiedRank }
        let newestTimestamp = formatCandidates
            .map(\.occurredAtMilliseconds)
            .max()
        let finalists = formatCandidates.filter {
            $0.occurredAtMilliseconds == newestTimestamp
        }

        guard finalists.count == 1, let winner = finalists.first else {
            return .init(
                envelope: nil,
                rawWireValue: nil,
                isConflicting: true,
                isInvalid: false
            )
        }

        return .init(
            envelope: winner,
            rawWireValue: winner.wireValue,
            isConflicting: false,
            isInvalid: false
        )
    }

    /// A foreground shell cannot distinguish a tool child from an exited
    /// harness. Its process evidence is unknown, regardless of wire source.
    private static let shellCommandNames: Set<String> = [
        "zsh", "bash", "fish", "sh", "dash", "tcsh", "csh", "ksh", "login",
    ]

    /// Parses the independent watcher register. Exactly one distinct valid
    /// claim across the session's panes is required; disagreement or any
    /// malformed value fails closed to nil.
    private static func watcherFireAt(fromRawValues rawWatcherValues: [String]) -> Date? {
        let rawValues = Set(rawWatcherValues)
        guard rawValues.count == 1, let raw = rawValues.first else { return nil }
        let fields = raw.split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count == 5,
              fields[0] == "v1",
              fields[2] == "watching",
              let fireAtMilliseconds = Int64(fields[3]),
              fireAtMilliseconds > 0 else {
            return nil
        }
        return Date(timeIntervalSince1970: TimeInterval(fireAtMilliseconds) / 1_000)
    }

    /// A session option is inherited by each pane, so duplicates are expected.
    /// Any disagreement or malformed value is uncertainty and cannot clear an
    /// unread event from a local cache.
    private static func seenState(fromRawValues rawSeenValues: [String?]) -> HolyAgentSeenState? {
        guard !rawSeenValues.isEmpty,
              rawSeenValues.allSatisfy({ $0 != nil }) else { return nil }
        let rawValues = Set(rawSeenValues.compactMap(\.self))
        guard rawValues.count == 1, let raw = rawValues.first else { return nil }
        return try? HolyAgentSeenState(wireValue: raw)
    }

}
