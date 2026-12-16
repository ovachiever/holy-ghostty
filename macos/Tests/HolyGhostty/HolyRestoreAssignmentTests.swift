import Foundation
import Testing
@testable import Ghostty

/// Sole unclaimed candidates become exact; competing candidates remain ranked choices.
struct HolyRestoreAssignmentTests {
    private func candidate(_ id: String, _ end: Int) -> HolyRestoreResolveCandidate {
        .init(id: id, timestampEnd: end, preview: id)
    }

    @Test func oneUnclaimedConversationIsAssignedExactly() {
        let id = UUID(), match = candidate("near", 100)
        let result = HolyRestoreAssignment.assign(rows: [.init(id: id, lastActivityUnixSeconds: 100, candidates: [match])])
        #expect(result[id] == .exact(providerSessionID: match.id))
    }

    @Test func oneConversationSharedByTwoRowsRemainsAChoiceForBoth() {
        let first = UUID(), second = UUID(), match = candidate("shared", 100)
        let result = HolyRestoreAssignment.assign(rows: [
            .init(id: first, lastActivityUnixSeconds: 100, candidates: [match]),
            .init(id: second, lastActivityUnixSeconds: 1000, candidates: [match]),
        ])
        #expect(result[first] == .ambiguous(candidates: [match]))
        #expect(result[second] == .ambiguous(candidates: [match]))
    }

    @Test func multipleSameDirectoryRowsEachKeepTheirRankedSuggestions() {
        let first = UUID(), second = UUID()
        let a = candidate("a", 100), b = candidate("b", 1000)
        let result = HolyRestoreAssignment.assign(rows: [
            .init(id: first, lastActivityUnixSeconds: 100, candidates: [b, a]),
            .init(id: second, lastActivityUnixSeconds: 1000, candidates: [a, b]),
        ])
        #expect(result[first] == .ambiguous(candidates: [a, b]))
        #expect(result[second] == .ambiguous(candidates: [b, a]))
    }

    @Test func aSwarmWithMoreRowsThanConversationsDoesNotInventExactMatches() {
        let a = candidate("a", 100), b = candidate("b", 101)
        let rows = (0..<20).map { HolyRestoreAssignment.Row(id: UUID(), lastActivityUnixSeconds: 100 + $0, candidates: [a, b]) }
        let result = HolyRestoreAssignment.assign(rows: rows)
        #expect(result.count == 20)
        for verdict in result.values {
            guard case let .ambiguous(candidates) = verdict else { Issue.record("History became exact"); continue }
            #expect(candidates.count == 2)
        }
    }

    @Test func equalDistancesSortDeterministicallyWithoutChangingAuthority() {
        let id = UUID(), a = candidate("a", 90), b = candidate("b", 110)
        let result = HolyRestoreAssignment.assign(rows: [.init(id: id, lastActivityUnixSeconds: 100, candidates: [b, a])])
        #expect(result[id] == .ambiguous(candidates: [a, b]))
    }

    @Test func invalidAndDuplicateIDsAreRemoved() {
        let id = UUID(), a = candidate("a", 100)
        let result = HolyRestoreAssignment.assign(rows: [.init(id: id, lastActivityUnixSeconds: 100,
            candidates: [candidate("$(unsafe)", 100), a, a, candidate("", 100)])])
        #expect(result[id] == .exact(providerSessionID: a.id))
    }

    @Test func savedIdentitiesAreNotSuggestedAgain() {
        let id = UUID(), a = candidate("a", 100), b = candidate("b", 1000)
        let result = HolyRestoreAssignment.assign(rows: [.init(id: id, lastActivityUnixSeconds: 100, candidates: [a, b])],
            spentProviderSessionIDs: ["a"])
        #expect(result[id] == .exact(providerSessionID: b.id))
    }

    @Test func noCandidatesAndOnlySpentCandidatesRemainUnmatched() {
        for candidates in [[], [candidate("spent", 100)]] {
            let id = UUID()
            let result = HolyRestoreAssignment.assign(rows: [.init(id: id, lastActivityUnixSeconds: 100, candidates: candidates)],
                spentProviderSessionIDs: ["spent"])
            #expect(result[id] == .unmatched)
        }
    }

    @Test func aSoleUnclaimedCandidateIsExactEvenAtExtremeTimestamps() {
        let id = UUID(), a = candidate("a", Int.min)
        let result = HolyRestoreAssignment.assign(rows: [.init(id: id, lastActivityUnixSeconds: Int.max, candidates: [a])])
        #expect(result[id] == .exact(providerSessionID: a.id))
    }

    @Test(arguments: [Int.min, Int.max])
    func extremeTimestampsRankMultipleCandidatesWithoutOverflow(anchor: Int) {
        let id = UUID()
        let low = candidate("low", Int.min), middle = candidate("middle", 0), high = candidate("high", Int.max)
        let result = HolyRestoreAssignment.assign(rows: [
            .init(id: id, lastActivityUnixSeconds: anchor, candidates: [middle, high, low]),
        ])
        let ranked = anchor == Int.min ? [low, middle, high] : [high, middle, low]
        #expect(result[id] == .ambiguous(candidates: ranked))
    }
}
