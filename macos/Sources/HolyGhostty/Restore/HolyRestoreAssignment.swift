import Foundation

/// Saved identity, explicit selection, or a sole unclaimed history candidate may be exact.
enum HolyRestoreAssignmentVerdict: Equatable, Sendable {
    case exact(providerSessionID: String)
    /// Sorted best-first for this row (nearest end timestamp first).
    case ambiguous(candidates: [HolyRestoreResolveCandidate])
    /// No candidate is available; the row remains unresolved.
    /// Deliberately NOT named `none`: in optional-typed positions (like a
    /// dictionary subscript assignment) a `.none` case silently resolves to
    /// Optional.none and deletes the entry instead of storing the verdict.
    case unmatched
}

/// History coordinates rank candidates. A sole valid candidate becomes exact
/// only when no other row claims it; multiple or shared candidates remain choices.
enum HolyRestoreAssignment {
    static let nearTieToleranceSeconds = 60

    struct Row: Equatable, Sendable {
        /// The restore row's stable id (the archive id).
        let id: UUID
        /// The archived session's last-activity time, unix seconds.
        let lastActivityUnixSeconds: Int
        /// Every conversation the resolver considered plausible for this
        /// row's coordinates. Order is irrelevant here; distances are
        /// recomputed per row.
        let candidates: [HolyRestoreResolveCandidate]
    }

    /// Sanitize and rank candidates, assigning sole unclaimed identities exactly.
    static func assign(
        rows: [Row],
        spentProviderSessionIDs: Set<String> = []
    ) -> [UUID: HolyRestoreAssignmentVerdict] {
        // Sanitize per row: drop ids outside the safe charset (they could
        // never be resumed), ids identity-keyed rows already spent, and
        // duplicate ids within one row.
        let sanitized: [[HolyRestoreResolveCandidate]] = rows.map { row in
            var seen: Set<String> = []
            return row.candidates.filter {
                HolyRestoreCommandBuilder.isSafeProviderSessionID($0.id)
                    && !spentProviderSessionIDs.contains($0.id)
                    && seen.insert($0.id).inserted
            }
        }

        var candidateRowCounts: [String: Int] = [:]
        for rowCandidates in sanitized {
            for candidate in rowCandidates {
                candidateRowCounts[candidate.id, default: 0] += 1
            }
        }

        return Dictionary(uniqueKeysWithValues: rows.enumerated().map { index, row in
            let candidates = sanitized[index].sorted {
                let left = abs(Double($0.timestampEnd) - Double(row.lastActivityUnixSeconds))
                let right = abs(Double($1.timestampEnd) - Double(row.lastActivityUnixSeconds))
                return left == right ? $0.id < $1.id : left < right
            }
            guard !candidates.isEmpty else {
                return (row.id, .unmatched)
            }
            if candidates.count == 1,
               let sole = candidates.first,
               candidateRowCounts[sole.id] == 1 {
                return (row.id, .exact(providerSessionID: sole.id))
            }
            return (row.id, .ambiguous(candidates: candidates))
        })
    }
}
