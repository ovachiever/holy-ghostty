import CryptoKit
import Foundation

/// How one session's predecessor messages relate to the messages Holy already
/// holds under the same session id.
///
/// Coverage here is a proof, never a pairing. A predecessor message is held
/// only where its exact bytes occur inside a Holy message of the same role
/// and the same time, reading both stores in order. A matching position, a
/// matching provider id, or text that merely resembles it proves nothing, so
/// every other message is unheld and the import has to store it.
struct HolyArchivePredecessorAlignment: Equatable, Sendable {
    enum Coverage: Equatable, Sendable {
        /// The same role, the same bytes, and the same time.
        case identical(native: Int)
        /// The exact bytes occur inside this longer Holy message of the same
        /// role and time, after everything held before it.
        case contained(native: Int)
        /// A row with no text. There is nothing in it to hold.
        case emptyOmitted
        /// Holy's messages do not provably hold this message at this place.
        case unheld
    }

    /// One entry per predecessor message, in predecessor order.
    var coverage: [Coverage]
    /// Holy messages that hold no predecessor message.
    var nativeOnly: Int

    var identical: Int { count { if case .identical = $0 { return true }; return false } }
    var contained: Int { count { if case .contained = $0 { return true }; return false } }
    var emptyOmitted: Int { count { $0 == .emptyOmitted } }
    /// Positions, in the predecessor's order, of the messages Holy does not hold.
    var unheld: [Int] { coverage.indices.filter { coverage[$0] == .unheld } }

    private func count(_ matches: (Coverage) -> Bool) -> Int {
        coverage.reduce(0) { $0 + (matches($1) ? 1 : 0) }
    }
}

enum HolyArchivePredecessorAligner {
    /// Both stores keep message times to the millisecond at most, and a time
    /// that went through SQLite's REAL column comes back a few
    /// ten-millionths of a second off. Half a millisecond separates "the same
    /// millisecond" from "the next one".
    static let sameMillisecondTolerance = 0.0005

    /// True when Holy's time carries the predecessor's. The predecessor
    /// stored either no time, whole seconds, or milliseconds: Holy holds it
    /// when its own time truncates to those whole seconds, or is the same
    /// millisecond.
    static func timeHeld(predecessor: Date?, native: Date?) -> Bool {
        guard let predecessor else { return true }
        guard let native else { return false }
        let stored = predecessor.timeIntervalSince1970
        let held = native.timeIntervalSince1970
        if stored == stored.rounded(.down) { return held.rounded(.down) == stored }
        return abs(held - stored) < sameMillisecondTolerance
    }

    /// The byte offset at which `needle` first occurs in `haystack` at or
    /// after `offset`. UTF-8 is self-synchronizing, so a match of whole text
    /// always starts and ends between characters.
    static func occurrence(of needle: [UInt8], in haystack: [UInt8], from offset: Int) -> Int? {
        guard !needle.isEmpty, offset >= 0, offset + needle.count <= haystack.count else { return nil }
        return haystack.withUnsafeBytes { hay -> Int? in
            needle.withUnsafeBytes { pin -> Int? in
                guard let base = hay.baseAddress, let pattern = pin.baseAddress,
                      let found = memmem(base + offset, hay.count - offset, pattern, pin.count) else { return nil }
                return base.distance(to: UnsafeRawPointer(found))
            }
        }
    }

    /// Swift compares strings by canonical equivalence. Text is compared
    /// here byte for byte, so a difference in Unicode normalization is a
    /// difference.
    static func sameBytes(_ first: String, _ second: String) -> Bool {
        let compared = first.utf8.withContiguousStorageIfAvailable { stored in
            HolyArchivePredecessorText.bytes(of: second, equal: stored)
        }
        return compared ?? first.utf8.elementsEqual(second.utf8)
    }

    static func align(
        predecessor: [HolyArchivePredecessorMessage],
        native: [HolyArchiveMessage]
    ) -> HolyArchivePredecessorAlignment {
        var coverage = [HolyArchivePredecessorAlignment.Coverage?](repeating: nil, count: predecessor.count)
        var nativeUsed = [Bool](repeating: false, count: native.count)

        // A row without text holds nothing, and Holy's parsers store none.
        let candidates = predecessor.indices.filter { !predecessor[$0].content.isEmpty }
        for index in predecessor.indices where predecessor[index].content.isEmpty {
            coverage[index] = .emptyOmitted
        }
        func holds(_ candidate: Int, _ nativeIndex: Int) -> Bool {
            predecessor[candidates[candidate]].role == native[nativeIndex].role
                && timeHeld(predecessor: predecessor[candidates[candidate]].timestamp, native: native[nativeIndex].timestamp)
        }

        // Most sessions the two stores share hold the same rows in the same
        // order; that needs no alignment at all.
        if candidates.count == native.count,
           candidates.indices.allSatisfy({
               holds($0, $0) && sameBytes(predecessor[candidates[$0]].content, native[$0].content)
           }) {
            for (offset, candidate) in candidates.enumerated() {
                coverage[candidate] = .identical(native: offset)
            }
            return .init(coverage: coverage.map { $0 ?? .emptyOmitted }, nativeOnly: 0)
        }

        let left = candidates.map { Array(predecessor[$0].content.utf8) }
        let right = native.map { Array($0.content.utf8) }

        // The longest common subsequence on (role, bytes) fixes the anchors:
        // as many messages as possible held exactly, in order.
        var tokens: [Data: Int] = [:]
        func token(_ role: HolyArchiveMessageRole, _ bytes: [UInt8]) -> Int {
            var hasher = SHA256()
            hasher.update(data: Data(role.rawValue.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(bytes))
            let key = Data(hasher.finalize())
            if let known = tokens[key] { return known }
            let next = tokens.count
            tokens[key] = next
            return next
        }
        let leftTokens = candidates.indices.map { token(predecessor[candidates[$0]].role, left[$0]) }
        let rightTokens = native.indices.map { token(native[$0].role, right[$0]) }
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in rightTokens.difference(from: leftTokens) {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }

        var gapLeft: [Int] = []
        var gapRight: [Int] = []

        // Between two anchors, a predecessor message is held only where its
        // bytes occur in a Holy message of the same role and time, after the
        // end of whatever was held before it. Two messages never share bytes.
        func flushGap() {
            var position = 0
            var offset = 0
            for candidate in gapLeft {
                var search = position
                var from = offset
                var placed: (position: Int, end: Int)?
                while search < gapRight.count {
                    let nativeIndex = gapRight[search]
                    if holds(candidate, nativeIndex),
                       let start = occurrence(of: left[candidate], in: right[nativeIndex], from: from) {
                        placed = (search, start + left[candidate].count)
                        break
                    }
                    search += 1
                    from = 0
                }
                guard let placed else {
                    coverage[candidates[candidate]] = .unheld
                    continue
                }
                let nativeIndex = gapRight[placed.position]
                coverage[candidates[candidate]] = left[candidate].count == right[nativeIndex].count
                    ? .identical(native: nativeIndex)
                    : .contained(native: nativeIndex)
                nativeUsed[nativeIndex] = true
                position = placed.position
                offset = placed.end
            }
            gapLeft = []
            gapRight = []
        }

        var leftCursor = 0
        var rightCursor = 0
        while leftCursor < left.count || rightCursor < right.count {
            let leftOpen = leftCursor < left.count && removed.contains(leftCursor)
            let rightOpen = rightCursor < right.count && inserted.contains(rightCursor)
            if leftOpen {
                gapLeft.append(leftCursor)
                leftCursor += 1
            } else if rightOpen {
                gapRight.append(rightCursor)
                rightCursor += 1
            } else if leftCursor < left.count, rightCursor < right.count {
                if holds(leftCursor, rightCursor) {
                    flushGap()
                    coverage[candidates[leftCursor]] = .identical(native: rightCursor)
                    nativeUsed[rightCursor] = true
                } else {
                    // The same role and bytes at another time is another
                    // message: both stay open and are settled with the gap.
                    gapLeft.append(leftCursor)
                    gapRight.append(rightCursor)
                }
                leftCursor += 1
                rightCursor += 1
            } else {
                // The difference accounts for every element; this is
                // unreachable for a well-formed one and leaves the rest open.
                if leftCursor < left.count { gapLeft.append(leftCursor); leftCursor += 1 }
                if rightCursor < right.count { gapRight.append(rightCursor); rightCursor += 1 }
            }
        }
        flushGap()

        return .init(
            coverage: coverage.map { $0 ?? .unheld },
            nativeOnly: nativeUsed.reduce(0) { $0 + ($1 ? 0 : 1) }
        )
    }
}
