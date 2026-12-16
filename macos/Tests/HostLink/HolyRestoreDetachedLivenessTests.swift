import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

// Clear archives every row while tmux keeps the sessions running. On
// 2026-12-15 the server then died, and Restore knew nothing of the 64 sessions
// it took down. These cover the record that closes the gap and the launch
// check that decides which recorded sessions are really gone (mn-0fc5fb).

private typealias LiveSession = HolyRestoreLivenessLedger.LiveSession

private let boot = HolyBootIdentity(sessionUUID: "BOOT-A", bootTime: Date(timeIntervalSince1970: 1_797_000_000))
private let nextBoot = HolyBootIdentity(sessionUUID: "BOOT-B", bootTime: Date(timeIntervalSince1970: 1_797_090_000))

private func entry(
    _ id: UUID = UUID(), name: String? = nil, socket: String? = "holy", isLocal: Bool = true
) -> LiveSession {
    .init(sourceSessionID: id, title: "Lane", isLocal: isLocal, tmuxSocketName: socket,
          tmuxSessionName: name ?? "holy-\(id.uuidString)")
}

private func recorded(_ entries: [LiveSession]) -> [UUID: LiveSession] {
    Dictionary(uniqueKeysWithValues: entries.map { ($0.sourceSessionID, $0) })
}

struct HolyRestoreDetachedRecordTests {
    @Test func aDetachedRecordStandsWhileItsArchiveExistsAndNothingHoldsTheSession() {
        let kept = entry(), deleted = entry(), readopted = entry(), attachedAsNewRow = entry(name: "shared")
        let standing = HolyRestoreDetachedLiveness.standing(
            recorded([kept, deleted, readopted, attachedAsNewRow]),
            attached: [readopted, entry(name: "shared")],
            archivedSourceIDs: [kept.sourceSessionID, attachedAsNewRow.sourceSessionID, readopted.sourceSessionID]
        )
        #expect(standing == recorded([kept]))
    }

    @Test func theSameNameOnAnotherSocketOrHostIsAnotherSession() {
        let detached = entry(name: "main", socket: "holy")
        let standing = HolyRestoreDetachedLiveness.standing(recorded([detached]), attached: [
            entry(name: "main", socket: nil),
            entry(name: "main", socket: "holy", isLocal: false),
        ])
        #expect(standing == recorded([detached]))
    }

    @Test func ledgerOrderIsStableForTheSameSet() {
        let entries = (0..<64).map { _ in entry() }
        #expect(HolyRestoreDetachedLiveness.ordered(recorded(entries))
            == HolyRestoreDetachedLiveness.ordered(recorded(entries.reversed())))
    }
}

struct HolyRestoreDetachedLedgerTests {
    @Test func aLedgerWrittenBeforeDetachedSessionsExistedDecodesWithNone() throws {
        let current = HolyRestoreLivenessLedger(
            boot: boot, recordedAt: Date(timeIntervalSince1970: 1_797_000_100),
            liveSessions: [entry()], detachedLiveSessions: [entry()]
        )
        var json = try #require(JSONSerialization.jsonObject(
            with: HolyRestoreFileCoding.encoder.encode(current)
        ) as? [String: Any])
        #expect(json.removeValue(forKey: "detachedLiveSessions") != nil)
        let old = try HolyRestoreFileCoding.decoder.decode(
            HolyRestoreLivenessLedger.self, from: JSONSerialization.data(withJSONObject: json)
        )
        #expect(old.version == 1)
        #expect(old.liveSessions == current.liveSessions)
        #expect(old.detachedLiveSessions.isEmpty)
    }

    @Test func detachedSessionsSurviveTheDurableFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("holy-detached-ledger-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = HolyRestoreLivenessLedgerStore.url(in: directory)
        let ledger = HolyRestoreLivenessLedger(
            boot: boot, recordedAt: Date(timeIntervalSince1970: 1_797_000_100),
            liveSessions: [], detachedLiveSessions: (0..<64).map { _ in entry() }
        )
        try HolyRestoreLivenessLedgerStore.save(ledger, to: url)
        #expect(HolyRestoreLivenessLedgerStore.load(from: url) == ledger)
    }

    @Test func candidatesAreLocalRosterRowsThenDetachedOnesEachOnce() {
        let attached = entry(), both = entry(), detached = entry(), remote = entry(isLocal: false)
        let ledger = HolyRestoreLivenessLedger(
            boot: boot, recordedAt: .now,
            liveSessions: [attached, remote, both], detachedLiveSessions: [both, detached]
        )
        #expect(ledger.localSessionsLiveAtExit == [attached, both, detached])
    }

    @Test func theShutdownKindComesFromTheBootThenTheExitRecord() {
        var ledger = HolyRestoreLivenessLedger(boot: boot, recordedAt: .now, liveSessions: [])
        #expect(ledger.shutdownKind(currentBoot: boot) == .appRelaunch)
        ledger.cleanExitAt = .now
        #expect(ledger.shutdownKind(currentBoot: boot) == .cleanQuit)
        #expect(ledger.shutdownKind(currentBoot: nextBoot) == .reboot)
    }
}

struct HolyRestoreDetachedProbeTests {
    @Test func onlyAServersOwnAnswerProvesASessionDead() {
        let alive = entry(name: "alive"), gone = entry(name: "gone")
        let serverDied = entry(name: "a", socket: "dead"), unanswered = entry(name: "b", socket: "slow")
        var asked: [String] = []
        let running = HolyRestoreDetachedLiveness.stillRunningSourceIDs(
            of: [alive, gone, serverDied, unanswered]
        ) { socket in
            asked.append(socket)
            switch socket {
            case "holy": return .running(["alive"])
            case "dead": return .serverAbsent
            default: return .unknown
            }
        }
        #expect(running == [alive.sourceSessionID, unanswered.sourceSessionID])
        #expect(asked.sorted() == ["dead", "holy", "slow"])
    }

    @Test func aMissingSocketNameMeansTheDefaultServer() {
        var asked: [String] = []
        _ = HolyRestoreDetachedLiveness.stillRunningSourceIDs(
            of: [entry(socket: nil), entry(socket: "default")]
        ) { asked.append($0); return .unknown }
        #expect(asked == ["default"])
    }

    @Test(arguments: [
        ("no server running on /private/tmp/tmux-501/holy", HolyRestoreDetachedLiveness.SocketAnswer.serverAbsent),
        ("error connecting to /private/tmp/tmux-501/holy (No such file or directory)", .serverAbsent),
        ("profile noise\nno server running on /private/tmp/tmux-501/holy\n", .serverAbsent),
        ("error connecting to /private/tmp/tmux-501/holy (Permission denied)", .unknown),
        ("zsh:1: command not found: tmux", .unknown),
        ("", .unknown),
    ])
    func aFailureIsReadByWhatTmuxSaid(stderr: String, expected: HolyRestoreDetachedLiveness.SocketAnswer) {
        #expect(HolyRestoreDetachedLiveness.answer(exitCode: 1, stdout: "", stderr: stderr) == expected)
    }

    @Test func aProbePastItsBudgetIsUnknownAndDoesNotHoldLaunch() {
        let started = ContinuousClock.now
        #expect(HolyRestoreDetachedLiveness.run("/bin/sleep", ["30"], budget: 0.2) == .unknown)
        // The child is gone but a descendant still holds both pipes.
        #expect(HolyRestoreDetachedLiveness.run("/bin/sh", ["-c", "sleep 20 & exit 0"], budget: 0.5) == .unknown)
        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(HolyRestoreDetachedLiveness.run("/nonexistent/tmux", [], budget: 1) == .unknown)
    }
}

/// Real tmux on private sockets this suite creates and kills itself. It never
/// names the user's default or holy server.
@Suite(.serialized, .enabled(if: PrivateTmux.isInstalled))
struct HolyRestoreDetachedRealTmuxTests {
    @Test func theProbeSeesSurvivorsThenADeadSessionThenADeadServer() throws {
        let server = try PrivateTmux()
        defer { server.close() }
        let kept = entry(name: "holy-kept", socket: server.socket)
        // Non-ASCII on purpose: without -u tmux would list it as underscores.
        let ended = entry(name: "holy-\u{00E9}t\u{00E9}", socket: server.socket)
        for session in [kept, ended] {
            #expect(server.tmux(["new-session", "-d", "-s", session.tmuxSessionName ?? "", "sleep 600"]) == 0)
        }
        let detached = [kept, ended]
        #expect(server.stillRunning(detached) == Set(detached.map(\.sourceSessionID)))

        #expect(server.tmux(["kill-session", "-t", "=holy-kept"]) == 0)
        #expect(server.stillRunning(detached) == [ended.sourceSessionID])

        #expect(server.tmux(["kill-server"]) == 0)
        #expect(server.stillRunning(detached).isEmpty)

        // The socket file itself gone, as after its directory is cleaned.
        try? FileManager.default.removeItem(atPath: server.socket)
        #expect(server.stillRunning(detached).isEmpty)
    }
}

private struct PrivateTmux {
    static let isInstalled = shell(["-lc", "command -v tmux"]) == 0

    let directory: URL
    var socket: String { directory.appendingPathComponent("s").path }

    init() throws {
        // A Unix socket path has to stay short; the temporary directory is not.
        directory = URL(fileURLWithPath: "/private/tmp/holy-dl-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    func tmux(_ arguments: [String]) -> Int32 {
        Self.shell(["-lc", #"exec tmux "$@""#, "zsh", "-u", "-f", "/dev/null", "-S", socket] + arguments)
    }

    /// The production probe with room for a loaded test machine.
    func stillRunning(_ detached: [HolyRestoreLivenessLedger.LiveSession]) -> Set<UUID> {
        HolyRestoreDetachedLiveness.stillRunningSourceIDs(of: detached) {
            let answer = HolyRestoreDetachedLiveness.probeSocket($0, budget: 30)
            #expect(answer != .unknown)
            return answer
        }
    }

    func close() {
        _ = tmux(["kill-server"])
        try? FileManager.default.removeItem(at: directory)
    }

    private static func shell(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
