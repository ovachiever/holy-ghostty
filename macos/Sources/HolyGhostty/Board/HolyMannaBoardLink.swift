import Foundation

struct HolyMannaBoardLinkResolution: Sendable {
    let matches: [HolyMannaStatePayload]
    let estate: HolyMannaEstatePayload?
    /// Every board whose full item list was read, the origin included.
    var readRoots: [String] = []
    /// Registered roots that answered as holding no board at all.
    var absentRoots: [String] = []
}

/// What a search is doing, for the one line the Board shows while it waits.
/// A full estate read costs seconds per board, so silence reads as failure.
enum HolyMannaBoardLinkProgress: Equatable, Sendable {
    /// The origin does not hold the id; the host's estate is being read.
    case readingEstate
    /// `answered` of the `total` other registered boards have replied.
    case readingBoards(answered: Int, total: Int)
}

/// Why a search could not say where an id lives.
enum HolyMannaBoardLinkError: LocalizedError, Equatable {
    /// One registered board could not be read, so a match found elsewhere is
    /// not proven to be the only one.
    case unreadableBoard(root: String, reason: String)

    var errorDescription: String? {
        switch self {
        case let .unreadableBoard(root, reason):
            "\(root) could not be read, so a unique match is not proven. \(reason)"
        }
    }
}

/// A unique match is proved by reading every existing board on the originating
/// host. A failed read cannot silently turn an ambiguous id into a unique one.
///
/// A directory that holds no board is not a failed read. The estate lists
/// registered roots, and only a root's own reply says whether a board lives
/// there: on 2026-11-11 one registered root with an empty `.manna` refused
/// every cross-board link on its host, forty seconds into the search
/// (mn-8993cd). Absence, at the origin or anywhere in the estate, is an
/// answer: no item lives there.
struct HolyMannaBoardLinkResolver: Sendable {
    typealias Progress = @Sendable (HolyMannaBoardLinkProgress) async -> Void

    let client: HolyMannaBoardClient

    func resolve(
        _ id: String,
        from origin: HolyMannaBoardContext,
        progress: Progress? = nil
    ) async throws -> HolyMannaBoardLinkResolution {
        guard HolyMannaLink.isIdentifier(id) else {
            throw HolyMannaAskError.unavailable("Invalid Manna item id.")
        }
        var focusedRoot: String?
        var absentRoots: [String] = []
        if let originRoot = origin.boardRoot {
            do {
                let focused = try await client.state(for: origin)
                focusedRoot = focused.root
                if focused.item(id: id) != nil {
                    return .init(matches: [focused], estate: nil, readRoots: [focused.root])
                }
                try Self.requireCompleteItems(focused)
            } catch {
                // Transport failures, malformed replies and other refusals
                // still block resolution.
                guard Self.isAbsentBoard(error) else { throw error }
                absentRoots.append(originRoot)
            }
        }
        try Task.checkCancellation()
        await progress?(.readingEstate)
        let estate = try await client.estate(for: origin)
        guard estate.count == estate.boards.count else {
            throw HolyMannaAskError.unavailable("The estate reply is incomplete. Refresh and try again.")
        }
        var seen = Set<String>()
        if let focusedRoot { seen.insert(focusedRoot) }
        let roots = estate.boards.filter { $0.exists && seen.insert($0.root).inserted }.map(\.root)
        await progress?(.readingBoards(answered: 0, total: roots.count))
        let scan = try await withThrowingTaskGroup(of: Reading.self) { group in
            var remaining = roots.makeIterator()
            func enqueue(_ root: String) {
                group.addTask {
                    try Task.checkCancellation()
                    let payload: HolyMannaStatePayload
                    do {
                        payload = try await client.state(for: origin.selecting(boardRoot: root))
                    } catch {
                        if Self.isAbsentBoard(error) { return .absent(root) }
                        if error is CancellationError { throw error }
                        throw HolyMannaBoardLinkError.unreadableBoard(root: root, reason: error.localizedDescription)
                    }
                    guard payload.root == root else {
                        throw HolyMannaAskError.unavailable("A board answered for a different repository: \(root).")
                    }
                    try Self.requireCompleteItems(payload)
                    return .board(payload)
                }
            }
            // Respect the existing host transport rather than flooding the estate.
            for _ in 0..<4 {
                if let root = remaining.next() { enqueue(root) }
            }
            var matches: [HolyMannaStatePayload] = []
            var read: [String] = []
            var absent: [String] = []
            while let reading = try await group.next() {
                switch reading {
                case let .board(payload):
                    read.append(payload.root)
                    if payload.item(id: id) != nil { matches.append(payload) }
                case let .absent(root):
                    absent.append(root)
                }
                await progress?(.readingBoards(answered: read.count + absent.count, total: roots.count))
                if let root = remaining.next() { enqueue(root) }
            }
            return (matches: matches.sorted { $0.root < $1.root }, read: read.sorted(), absent: absent.sorted())
        }
        return .init(
            matches: scan.matches,
            estate: estate,
            readRoots: (focusedRoot.map { [$0] } ?? []) + scan.read,
            absentRoots: absentRoots + scan.absent
        )
    }

    private enum Reading: Sendable {
        case board(HolyMannaStatePayload)
        case absent(String)
    }

    /// The canonical reply of a directory without a board, local or remote.
    static func isAbsentBoard(_ error: Error) -> Bool {
        (error as? HolyMannaBoardClientError)?.isAbsentBoard == true
    }

    private static func requireCompleteItems(_ payload: HolyMannaStatePayload) throws {
        guard payload.all.count == payload.total,
              Set(payload.all.map(\.id)).count == payload.total else {
            throw HolyMannaAskError.unavailable("The full item list is unavailable for \(payload.name). Refresh and try again.")
        }
    }
}
