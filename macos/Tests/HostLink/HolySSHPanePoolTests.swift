import Darwin
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

private actor PaneStarts {
    var ids: [UUID] = []
    var failures: [UUID] = []
    func started(_ id: UUID) { ids.append(id) }
    func failed(_ id: UUID) { failures.append(id) }
}

@Suite(.serialized)
struct HolySSHPanePoolTests {
    @Test func sameRouteUsesTheWholeOpeningWindowWithoutUnboundedProcessStarts() async throws {
        let queue = HolySSHPaneLaunchQueue(), starts = PaneStarts()
        let ids = (0..<1001).map { _ in UUID() }
        for id in ids {
            await queue.enqueue(.init(id: id, route: "one", userAction: false,
                start: { await starts.started(id) }, fail: { _ in await starts.failed(id) }))
        }
        for index in ids.indices {
            let admitted = min(ids.count, index + HolySSHPaneLaunchQueue.width)
            try await eventually { await starts.ids.count == admitted }
            #expect(Set(await starts.ids) == Set(ids.prefix(admitted)))
            #expect(await queue.counts.opening == min(HolySSHPaneLaunchQueue.width, ids.count - index))
            // The retired filesystem gate's invariant belongs to this queue:
            // completing a start callback does not release its opening slot.
            // Every remaining client stays queued until complete is called.
            #expect(await queue.counts.waiting == ids.count - admitted)
            if admitted < ids.count {
                #expect(await queue.isOpening(ids[admitted]) == false)
            }
            await queue.complete(ids[index])
        }
        #expect(await queue.counts == (0, 0))
        #expect(await starts.failures.isEmpty)
    }

    @Test func openingBudgetFairnessCancellationAndRouteFailureAreIndependent() async throws {
        let queue = HolySSHPaneLaunchQueue(), starts = PaneStarts()
        let width = HolySSHPaneLaunchQueue.width
        let ids = (0..<(width + 5)).map { _ in UUID() }
        for index in ids.indices {
            await queue.enqueue(.init(id: ids[index], route: "route-\(index % 5)", userAction: index % 2 == 0,
                start: { await starts.started(ids[index]) }, fail: { _ in await starts.failed(ids[index]) }))
        }
        try await eventually { await starts.ids.count == width }
        #expect(await queue.counts.opening == width)
        await queue.complete(ids[width + 1]) // Cancel a retained row before any process.
        #expect(!(await starts.ids).contains(ids[width + 1]))
        await queue.rejectQueued(route: "route-\((width + 2) % 5)", reason: "fresh_rejected")
        #expect(await starts.failures == [ids[width + 2]])
        await queue.complete(ids[0])
        try await eventually { await starts.ids.count == width + 1 }
        #expect(await queue.counts.opening == width)
        await queue.stop("owner_lost")
        #expect(await queue.counts.waiting == 0)
        #expect(await queue.counts.opening == width) // Never terminates established work.
    }

    @Test(arguments: [false, true])
    func realSwiftOwnerUsesSharedControlEvidenceAndNativePTY(recoverOwner: Bool) async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fixture = Process(), input = Pipe(), output = Pipe()
        try #require(fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0)
        fixture.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        fixture.arguments = ["-B", root.appendingPathComponent("ssh_fixture.py").path]
        fixture.standardInput = input; fixture.standardOutput = output
        try fixture.run()
        defer {
            try? input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
            try? input.fileHandleForWriting.close()
            if fixture.isRunning { fixture.terminate() }
        }
        try input.fileHandleForReading.close(); try output.fileHandleForWriting.close()
        var line = Data()
        while let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
            if byte == Data([10]) { break }
            line.append(byte)
        }
        let manifest = try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
        let route = try #require(manifest["route"] as? String)
        let config = try #require(manifest["config"] as? String)
        let scope = try #require(manifest["socket"] as? String)
        let log = try #require(manifest["log"] as? String)
        let base = try HolyHostLinkLaunch.ssh(destination: route)
        let registry = HolyHostLinkRegistry(launch: { _ in
            .init(executable: base.executable, arguments: ["-F", config] + base.arguments, source: base.source, digest: base.digest)
        })
        let observation = try await registry.read(route: route, owner: "test", scopes: [scope], budgetMilliseconds: 10_000)
        let evidence = try HolyHostLinkEvidence(route: route, observation: observation)
        let identity = try #require(evidence.completePanes.first?.identity)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("hlp-" + UUID().uuidString.prefix(8).lowercased())
        let pool = HolySSHPanePool(directory: directory, sshConfig: config) { route, identity, viewer in
            try await registry.inspectViewer(route: route, identity: identity, viewer: viewer)
        }
        let viewer = UUID()
        let command = try pool.command(route: route, identity: identity, viewer: viewer)
        let (terminal, terminalFD) = try startPaneTerminal(command)
        defer { Darwin.close(terminalFD); pool.drain() }
        do {
            try await eventually(timeout: 15) {
                guard let data = try? Data(contentsOf: directory.appendingPathComponent("status.json")),
                      let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let counts = status["counts"] as? [String: Int] else { return false }
                return counts["attached"] == 1
            }
            let attached = try await registry.inspectViewer(route: route, identity: identity, viewer: viewer)
            #expect(attached["status"] == "attached")
            #expect(attached["client_pid"] != nil)
            if recoverOwner {
                // Actual app-owner IPC retirement. No test kills a master or
                // terminal; the old owner must drain while a new one serves.
                let oldOwner = try #require(pool.ownerPID)
                pool.ownerFailed()
                let replacementDirectory = pool.directory
                #expect(replacementDirectory != directory)
                let replacementViewer = UUID()
                let replacementCommand = try pool.command(route: route, identity: identity, viewer: replacementViewer)
                #expect(pool.ownerPID != oldOwner)
                let (replacement, replacementFD) = try startPaneTerminal(replacementCommand)
                defer {
                    if replacement.isRunning { replacement.terminate() }
                    Darwin.close(replacementFD)
                }
                try await eventually(timeout: 15) { poolCounts(replacementDirectory)?["attached"] == 1 }
                let stillAttached = try await registry.inspectViewer(route: route, identity: identity, viewer: viewer)
                #expect(stillAttached["status"] == "attached")
                #expect(stillAttached["client_pid"] == attached["client_pid"])
                #expect(terminal.isRunning)
                #expect(poolCounts(directory)?["reaped"] == 0)
                _ = Data([2, 100]).withUnsafeBytes { Darwin.write(replacementFD, $0.baseAddress, $0.count) }
                try await eventually { !replacement.isRunning }
                #expect(replacement.terminationStatus == 0)
                try await eventually {
                    let counts = poolCounts(replacementDirectory)
                    return counts?["released"] == 1 && counts?["masters_reaped"] == 1
                }
            }
            _ = Data([2, 100]).withUnsafeBytes { Darwin.write(terminalFD, $0.baseAddress, $0.count) }
            try await eventually { !terminal.isRunning }
            #expect(terminal.terminationStatus == 0)
            try await eventually {
                guard let data = try? Data(contentsOf: directory.appendingPathComponent("status.json")),
                      let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let counts = status["counts"] as? [String: Int] else { return false }
                return counts["released"] == 1 && counts["masters_reaped"] == 1
            }
            let after = try await registry.inspectViewer(route: route, identity: identity, viewer: viewer)
            #expect(after["status"] == "prepared")
            // One control session plus one session per terminal, including
            // recovery. Evidence checks must not open fresh SSH sessions.
            let sessions = try String(contentsOfFile: log, encoding: .utf8).components(separatedBy: "Starting session:").count - 1
            #expect(sessions == (recoverOwner ? 3 : 2))
        } catch {
            if terminal.isRunning { terminal.terminate() }
            throw error
        }
        await registry.release(owner: "test")
        await registry.release(owner: "pane-pool:" + route)
        pool.drain()
        try input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8))
        try input.fileHandleForWriting.close()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while fixture.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!fixture.isRunning && fixture.terminationStatus == 0)
    }
}

private func poolCounts(_ directory: URL) -> [String: Int]? {
    guard let data = try? Data(contentsOf: directory.appendingPathComponent("status.json")),
          let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return status["counts"] as? [String: Int]
}

private func startPaneTerminal(_ command: String) throws -> (Process, Int32) {
    var terminalFD: Int32 = -1, childFD: Int32 = -1
    #expect(openpty(&terminalFD, &childFD, nil, nil, nil) == 0)
    let terminal = Process()
    terminal.executableURL = URL(fileURLWithPath: "/bin/zsh")
    terminal.arguments = ["-c", "exec " + command]
    terminal.environment = ProcessInfo.processInfo.environment.merging(["TERM": "xterm-256color"]) { _, new in new }
    let tty = FileHandle(fileDescriptor: childFD, closeOnDealloc: false)
    terminal.standardInput = tty; terminal.standardOutput = tty; terminal.standardError = tty
    let readHandle = FileHandle(fileDescriptor: dup(terminalFD), closeOnDealloc: true)
    DispatchQueue(label: "p5.test.terminal").async {
        while let data = try? readHandle.read(upToCount: 4096), !data.isEmpty {}
    }
    do { try terminal.run() } catch { Darwin.close(terminalFD); Darwin.close(childFD); throw error }
    Darwin.close(childFD)
    return (terminal, terminalFD)
}

private func eventually(timeout: TimeInterval = 5, _ condition: () async -> Bool) async throws {
    let end = ProcessInfo.processInfo.systemUptime + timeout
    while ProcessInfo.processInfo.systemUptime < end {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw HolyHostLinkFailure(code: "pane_test_deadline", stage: "test")
}
