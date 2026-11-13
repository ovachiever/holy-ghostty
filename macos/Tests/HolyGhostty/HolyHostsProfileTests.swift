import AppKit
import Combine
import Darwin
import Foundation
import SwiftUI
import Testing
@testable import Ghostty

/// A measurement of the production Hosts sheet under refresh, not a pass/fail
/// gate. It uses only API that exists both before and after mn-bad108, so the
/// same file profiles either tree and the two reports can be laid side by side.
///
/// Isolated: discovery is a fixture, no session is created, and the sheet's
/// window is transparent and far from every screen. Inspections answer after
/// ten milliseconds where a real one takes about six tenths of a second, so
/// the timeline is compressed: main-thread work per refresh is comparable to
/// production, and stall counts are, if anything, pessimistic.
///
/// Each scenario prints one `HOSTS_PROFILE {json}` line and the report is
/// written to `.dev/hosts-profile` at the root of the checkout.
@MainActor
@Suite(.serialized)
struct HolyHostsProfileTests {
    init() throws { try requireHolyInteractiveTestSession() }

    enum Shape: String, CaseIterable, Sendable {
        /// Rows as this Mac's tmux reports them.
        case local
        /// Rows shaped like another host's: a host label in the title, a git
        /// summary, and a task on every row.
        case remote
    }

    struct Fixture: Sendable, CustomTestStringConvertible {
        let shape: Shape
        let count: Int
        var testDescription: String { "\(shape.rawValue)-\(count)" }
    }

    @Test(arguments: [
        Fixture(shape: .local, count: 60), Fixture(shape: .remote, count: 60),
        Fixture(shape: .local, count: 200), Fixture(shape: .remote, count: 200),
    ])
    func refreshUnderTheOpenSheet(fixture: Fixture) async throws {
        let config = try TemporaryConfig("command = /bin/sleep 600\nshell-integration = none\nwindow-vsync = false\n")
        let ghostty = Ghostty.App(configPath: config.temporaryFile.path)
        _ = try #require(ghostty.app)
        let supervisor = HolySessionSupervisor(ghostty: ghostty, seedDefaultSession: false, saveWorkspace: { _, _, _, _ in })
        let tmux = ProfileTmux(fixture: fixture)
        let store = HolyWorkspaceStore(sessionSupervisor: supervisor, localDiscovery: { host, progress in
            try await tmux.discover(host: host, progress: progress)
        })
        // Read once here, outside any view update.
        _ = store.localMachineDisplayName

        var workspacePublications = 0
        let workspace = store.objectWillChange.sink { workspacePublications += 1 }
        defer { workspace.cancel() }
        var hostsPublications: Int?
        var hostsObservation: AnyCancellable?
        if let model = Mirror(reflecting: store).children.first(where: { $0.label == "hosts" })?.value as? any ObservableObject,
           let publisher = Self.publisher(of: model) {
            hostsPublications = 0
            hostsObservation = publisher.sink { hostsPublications = (hostsPublications ?? 0) + 1 }
        }
        defer { hostsObservation?.cancel() }

        let size = NSSize(width: 1_180, height: 760)
        let hosting = NSHostingView(rootView: HolyRemoteHostsSheet(store: store))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.hasShadow = false
        window.contentView = hosting
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        store.remoteHostsPresented = true
        await Self.pump(hosting, window, for: .milliseconds(200))
        // The sheet asks for a refresh as it appears. That one is not measured.
        await Self.waitUntilIdle(store)

        let framesPerSecond = NSScreen.main?.maximumFramesPerSecond ?? 60
        var scenarios: [[String: Any]] = []
        func measure(_ name: String, refreshes: Int, search: [String] = []) async {
            let probe = MainThreadProbe(frame: 1 / Double(framesPerSecond))
            let scroller = ScrollDriver(hosting: hosting, frame: 1 / Double(framesPerSecond))
            let workspaceBefore = workspacePublications, hostsBefore = hostsPublications
            let cpuBefore = Self.mainThreadCPUSeconds()
            let clock = ContinuousClock()
            let started = clock.now
            probe.start()
            scroller.start()
            for index in 0..<max(refreshes, 1) {
                if refreshes > 0 {
                    store.refreshLocalTmuxSessions()
                    if index < search.count { Self.setSearch(search[index], in: hosting) }
                    await Self.waitUntilIdle(store)
                } else {
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            await Self.pump(hosting, window, for: .milliseconds(100))
            let scroll = scroller.stop()
            let latencies = probe.stop()
            let wall = clock.now - started
            let cpu = Self.mainThreadCPUSeconds() - cpuBefore
            let frame = 1 / Double(framesPerSecond)
            let sorted = latencies.sorted()
            func percentile(_ p: Double) -> Double {
                sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
            }
            var row: [String: Any] = [
                "scenario": name,
                "refreshes": refreshes,
                "wall_ms": Self.milliseconds(wall),
                "main_thread_cpu_ms": (cpu * 1_000).rounded(),
                "main_thread_busy_percent": (cpu / max(Self.seconds(wall), 0.001) * 100).rounded(),
                "stall_probes": latencies.count,
                "stall_p50_ms": (percentile(0.5) * 10_000).rounded() / 10,
                "stall_p95_ms": (percentile(0.95) * 10_000).rounded() / 10,
                "stall_max_ms": ((sorted.last ?? 0) * 10_000).rounded() / 10,
                "stalls_over_1_frame": latencies.filter { $0 > frame }.count,
                "stalls_over_2_frames": latencies.filter { $0 > 2 * frame }.count,
                "scroll_steps": scroll.steps,
                "scroll_steps_expected": Int(Self.seconds(wall) * Double(framesPerSecond)),
                "scroll_gap_max_ms": (scroll.maxGap * 10_000).rounded() / 10,
                "scroll_gaps_over_2_frames": scroll.gapsOverTwoFrames,
                "workspace_store_publications": workspacePublications - workspaceBefore,
                "rows": store.discoveredLocalTmuxSessions.count,
            ]
            if let hostsPublications, let hostsBefore {
                row["hosts_model_publications"] = hostsPublications - hostsBefore
            }
            scenarios.append(row)
        }

        await measure("idle display, scrolling", refreshes: 0)
        await measure("unchanged refresh, scrolling", refreshes: 1)
        await measure("refresh burst of three, scrolling", refreshes: 3)
        await measure("refresh while searching, scrolling", refreshes: 3, search: ["worker-1", "worker-12", ""])
        await tmux.retitleEveryTenth()
        await measure("refresh with one in ten rows changed, scrolling", refreshes: 1)

        #expect(store.discoveredLocalTmuxSessions.count == fixture.count)
        var report: [String: Any] = [
            "fixture": fixture.testDescription,
            "shape": fixture.shape.rawValue,
            "sessions": fixture.count,
            "display_frames_per_second": framesPerSecond,
            "window": "\(Int(size.width))x\(Int(size.height)), transparent, off every screen",
            "inspection_delay_ms": 10,
            "inspection_width": HolyRemoteTmuxDiscoveryService.localInspectionWidth,
            "has_hosts_model": hostsPublications != nil,
            "scenarios": scenarios,
        ]
        report["hardware"] = Self.sysctl("machdep.cpu.brand_string")
        report["cores"] = ProcessInfo.processInfo.activeProcessorCount
        report["os"] = ProcessInfo.processInfo.operatingSystemVersionString
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("HOSTS_PROFILE " + (String(data: data, encoding: .utf8) ?? "{}"))
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appendingPathComponent(".dev/hosts-profile", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(fixture.testDescription + ".json"))
        withExtendedLifetime(ghostty) {}
    }

    // MARK: Helpers

    private static func publisher<Model: ObservableObject>(of model: Model) -> ObservableObjectPublisher? {
        model.objectWillChange as? ObservableObjectPublisher
    }

    private static func waitUntilIdle(_ store: HolyWorkspaceStore) async {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(600)
        while store.localTmuxDiscoveryBusy, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func pump(_ hosting: NSView, _ window: NSWindow, for duration: Duration) async {
        let clock = ContinuousClock()
        let deadline = clock.now + duration
        while clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
            hosting.needsLayout = true
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
    }

    private static func setSearch(_ text: String, in hosting: NSView) {
        var queue: [NSView] = [hosting]
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let field = view as? NSTextField, field.isEditable {
                field.stringValue = text
                NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
                return
            }
            queue.append(contentsOf: view.subviews)
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        (seconds(duration) * 1_000).rounded()
    }

    private static func sysctl(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname(name, &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    /// CPU time the calling thread has used. Called on the main thread.
    private static func mainThreadCPUSeconds() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let thread = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, thread) }
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1e6
            + Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1e6
    }
}

/// A fixture tmux for the profile: one socket of sessions whose inspections
/// answer after a short delay, the way results trickle in from a real fleet.
private actor ProfileTmux {
    let fixture: HolyHostsProfileTests.Fixture
    private var retitled = false

    init(fixture: HolyHostsProfileTests.Fixture) {
        self.fixture = fixture
    }

    func retitleEveryTenth() {
        retitled = true
    }

    private nonisolated func name(_ index: Int) -> String {
        String(format: "holy-worker-%03d", index)
    }

    private nonisolated func row(_ index: Int, inspected: Bool, retitled: Bool) -> String {
        let name = name(index)
        guard inspected else {
            return [name, "0", "1", "", "", "", "/Users/fixture/Projects/\(name)", "", "", ""].joined(separator: "\u{1F}")
        }
        let runtime = ["claude", "codex", "opencode", "shell"][index % 4]
        let changed = retitled && index.isMultiple(of: 10)
        var fields = [
            name, index.isMultiple(of: 5) ? "1" : "0", "1",
            changed ? "Renamed \(index)" : "Project \(index % 37)", runtime,
            "Objective \(index)", "/Users/fixture/Projects/project-\(index % 37)", "\(runtime) --resume",
        ]
        switch fixture.shape {
        case .local:
            fields += ["", ""]
        case .remote:
            fields += ["mn-\(String(index, radix: 16)) fixture task", "manna",
                       "/Users/fixture/Projects/project-\(index % 37)", "main", "0", "\(index % 3)", "0", "0",
                       "\(index % 4)", "0", "0"]
        }
        return fields.joined(separator: "\u{1F}")
    }

    func discover(
        host: HolyRemoteHostRecord,
        progress: @escaping HolyRemoteTmuxDiscoveryService.HostsProgress
    ) async throws -> [HolyDiscoveredTmuxSession] {
        let count = fixture.count, retitled = retitled
        let source: HolyRemoteHostRecord
        switch fixture.shape {
        case .local:
            source = host
        case .remote:
            // The store's own host id and probe, with another machine's label
            // and address on every row.
            source = HolyRemoteHostRecord(id: host.id, label: "Fixture Studio", sshDestination: "fixture-studio")
        }
        let census = (0..<count).map { row($0, inspected: false, retitled: retitled) }.joined(separator: "\n")
        return try await HolyRemoteTmuxDiscoveryService.localHostsDiscoveryForTesting(
            host: source,
            inventory: ["default": .output(""), "holy": .output(census)],
            onProgress: progress,
            detail: { [self] _, sessionName in
                try? await Task.sleep(for: .milliseconds(10))
                guard let index = Int(sessionName.suffix(3)) else { return nil }
                return .output(row(index, inspected: true, retitled: retitled))
            }
        )
    }
}

/// How late the main queue runs work it is handed, sampled twice per frame.
private final class MainThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var latencies: [Double] = []
    private var running = false
    private let interval: TimeInterval

    init(frame: TimeInterval) {
        interval = frame / 2
    }

    func start() {
        lock.lock()
        running = true
        lock.unlock()
        let thread = Thread { [self] in
            while isRunning {
                let sent = DispatchTime.now().uptimeNanoseconds
                DispatchQueue.main.async { [self] in
                    let late = Double(DispatchTime.now().uptimeNanoseconds - sent) / 1e9
                    lock.lock()
                    if running { latencies.append(late) }
                    lock.unlock()
                }
                Thread.sleep(forTimeInterval: interval)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    func stop() -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        running = false
        return latencies
    }
}

/// Scrolls the tallest list in the sheet one step per display frame, down and
/// back, and records how regularly the steps actually happened.
@MainActor
private final class ScrollDriver {
    struct Result {
        let steps: Int
        let maxGap: Double
        let gapsOverTwoFrames: Int
    }

    private let hosting: NSView
    private let frame: TimeInterval
    private var timer: DispatchSourceTimer?
    private var steps = 0
    private var last: UInt64 = 0
    private var maxGap = 0.0
    private var gapsOverTwoFrames = 0
    private var direction: CGFloat = 1

    init(hosting: NSView, frame: TimeInterval) {
        self.hosting = hosting
        self.frame = frame
    }

    private func scrollView() -> NSScrollView? {
        var best: NSScrollView?
        var queue: [NSView] = [hosting]
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let scrollView = view as? NSScrollView,
               (scrollView.documentView?.frame.height ?? 0) > (best?.documentView?.frame.height ?? 0) {
                best = scrollView
            }
            queue.append(contentsOf: view.subviews)
        }
        return best
    }

    func start() {
        last = DispatchTime.now().uptimeNanoseconds
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now() + frame, repeating: frame, leeway: .nanoseconds(0))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.step() }
        }
        timer.resume()
        self.timer = timer
    }

    private func step() {
        let now = DispatchTime.now().uptimeNanoseconds
        let gap = Double(now - last) / 1e9
        last = now
        steps += 1
        maxGap = max(maxGap, gap)
        if gap > 2 * frame { gapsOverTwoFrames += 1 }
        guard let scrollView = scrollView(), let document = scrollView.documentView else { return }
        let limit = max(0, document.frame.height - scrollView.contentView.bounds.height)
        var y = scrollView.contentView.bounds.origin.y + direction * 24
        if y >= limit { y = limit; direction = -1 }
        if y <= 0 { y = 0; direction = 1 }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func stop() -> Result {
        timer?.cancel()
        timer = nil
        return Result(steps: steps, maxGap: maxGap, gapsOverTwoFrames: gapsOverTwoFrames)
    }
}
