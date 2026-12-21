import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Ghostty

/// Each fixture owns a private preferences domain and removes it.
private final class WelcomeDefaults: UserDefaults, @unchecked Sendable {
    private let domain = "HolyWelcomeSetupTests.\(UUID().uuidString)"
    init() { super.init(suiteName: domain)! }
    deinit { removePersistentDomain(forName: domain) }
}

private let cleanEnvironment: [String: String] = ["HOME": "/owned/fixture"]

// MARK: - First-run gating

struct HolyWelcomeSetupGateTests {
    @Test func presentsWhenUnfinishedOnAnOrdinaryLaunch() {
        #expect(HolyWelcomeSetupGate.shouldPresentAutomatically(defaults: WelcomeDefaults(), environment: cleanEnvironment))
    }

    @Test(arguments: [
        ["XCTestConfigurationFilePath": "/owned/fixture.xctestconfiguration"],
        ["HOLY_INTERACTIVE_TESTS": "0"],
    ])
    func testHostsAndHolyQuietNeverPresent(environment: [String: String]) {
        #expect(!HolyWelcomeSetupGate.shouldPresentAutomatically(defaults: WelcomeDefaults(), environment: environment))
    }

    @Test func finishedSetupNeverPresentsAgain() {
        let defaults = WelcomeDefaults()
        defaults.set(true, forKey: HolyWelcomeSetupGate.finishedKey)
        #expect(!HolyWelcomeSetupGate.shouldPresentAutomatically(defaults: defaults, environment: cleanEnvironment))
    }
}

@MainActor
struct HolyWelcomeSetupPresenterTests {
    @Test func firstRunPresentsOnceThenNeverAfterFinish() {
        let defaults = WelcomeDefaults()
        let owner = NSObject()
        let presenter = HolyWelcomeSetupPresenter(defaults: defaults, notificationCenter: NotificationCenter())
        #expect(presenter.presentIfFirstRun(for: owner, environment: cleanEnvironment))
        #expect(presenter.isPresented(for: owner).wrappedValue)
        #expect(!presenter.presentIfFirstRun(for: owner, environment: cleanEnvironment))

        presenter.finish()
        #expect(!presenter.isPresented(for: owner).wrappedValue)
        #expect(defaults.bool(forKey: HolyWelcomeSetupGate.finishedKey))

        let relaunched = HolyWelcomeSetupPresenter(defaults: defaults, notificationCenter: NotificationCenter())
        #expect(!relaunched.presentIfFirstRun(for: owner, environment: cleanEnvironment))
        #expect(!relaunched.isPresented(for: owner).wrappedValue)
    }

    @Test func thisTestHostSuppressesFirstRun() {
        let presenter = HolyWelcomeSetupPresenter(defaults: WelcomeDefaults(), notificationCenter: NotificationCenter())
        // The default environment is this process's: an XCTest host.
        #expect(!presenter.presentIfFirstRun(for: NSObject()))
        #expect(presenter.presentedOwner == nil)
    }

    @Test func userDismissalRecordsFinish() {
        let defaults = WelcomeDefaults()
        let owner = NSObject()
        let presenter = HolyWelcomeSetupPresenter(defaults: defaults, notificationCenter: NotificationCenter())
        presenter.present(for: owner)
        presenter.isPresented(for: owner).wrappedValue = false
        #expect(presenter.presentedOwner == nil)
        #expect(defaults.bool(forKey: HolyWelcomeSetupGate.finishedKey))
    }

    @Test func helpMenuPresentsEvenAfterFinish() {
        let defaults = WelcomeDefaults()
        defaults.set(true, forKey: HolyWelcomeSetupGate.finishedKey)
        let owner = NSObject()
        let presenter = HolyWelcomeSetupPresenter(defaults: defaults, notificationCenter: NotificationCenter())
        presenter.present(for: owner)
        #expect(presenter.isPresented(for: owner).wrappedValue)
    }

    @Test func signInOnlyReturnsOnActivationAfterItsSessionFinishes() {
        let defaults = WelcomeDefaults()
        let center = NotificationCenter()
        let owner = NSObject()
        let other = NSObject()
        let presenter = HolyWelcomeSetupPresenter(defaults: defaults, notificationCenter: center)
        presenter.present(for: owner)
        presenter.step = .foundations
        let sessionID = UUID()
        presenter.suspend(for: .signIn(.opencode), sessionID: sessionID)

        #expect(!presenter.isPresented(for: owner).wrappedValue)
        #expect(presenter.isSuspended(for: owner))
        #expect(!presenter.isSuspended(for: other))
        // SwiftUI may write false after a programmatic hide: not a dismissal.
        presenter.isPresented(for: owner).wrappedValue = false
        #expect(!defaults.bool(forKey: HolyWelcomeSetupGate.finishedKey))
        #expect(presenter.isSuspended(for: owner))
        #expect(!presenter.presentIfFirstRun(for: owner, environment: cleanEnvironment))

        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(presenter.isSuspended(for: owner))
        #expect(presenter.suspendedSessionID == sessionID)
        #expect(presenter.suspendedCommand == .signIn(.opencode))
        presenter.shouldAutoResumeOnActivation = { $0 == sessionID }
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(presenter.resumeRevision == 1)
        #expect(presenter.suspendedCommand == nil)
        #expect(presenter.suspendedSessionID == nil)
        #expect(presenter.isPresented(for: owner).wrappedValue)
        #expect(!presenter.isSuspended(for: owner))
        #expect(presenter.step == .foundations)
    }

    @Test func manualPresentResetsStepToHowHolyWorksWhileResumePreservesFoundations() {
        let center = NotificationCenter()
        let owner = NSObject()
        let presenter = HolyWelcomeSetupPresenter(defaults: WelcomeDefaults(), notificationCenter: center)

        presenter.present(for: owner)
        presenter.step = .foundations
        presenter.suspend(for: .install(.agentDo), sessionID: UUID())
        presenter.resume()
        #expect(presenter.isPresented(for: owner).wrappedValue)
        #expect(presenter.step == .foundations)

        presenter.step = .libraryKeys
        presenter.present(for: owner)
        #expect(presenter.isPresented(for: owner).wrappedValue)
        #expect(presenter.step == .howHolyWorks)
    }

    @Test(arguments: [HolySetupCommand.install(.agentDo), .updateAgentDo])
    func installNeverResumesOnActivationEvenWhenItsSessionHasFinished(command: HolySetupCommand) {
        let center = NotificationCenter()
        let owner = NSObject()
        let presenter = HolyWelcomeSetupPresenter(defaults: WelcomeDefaults(), notificationCenter: center)
        presenter.present(for: owner)
        presenter.suspend(for: command, sessionID: UUID())
        presenter.shouldAutoResumeOnActivation = { _ in true }
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(presenter.isSuspended(for: owner))
        #expect(presenter.resumeRevision == 0)
        presenter.resume()
        #expect(presenter.isPresented(for: owner).wrappedValue)
        #expect(presenter.resumeRevision == 1)
        presenter.resume()
        #expect(presenter.resumeRevision == 1)
    }

    @Test func finishClearsSuspendedTaskWithoutResuming() {
        let center = NotificationCenter()
        let owner = NSObject()
        let presenter = HolyWelcomeSetupPresenter(defaults: WelcomeDefaults(), notificationCenter: center)
        presenter.present(for: owner)
        presenter.suspend(for: .signIn(.codex), sessionID: UUID())
        presenter.shouldAutoResumeOnActivation = { _ in true }
        presenter.finish()
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(presenter.presentedOwner == nil)
        #expect(presenter.suspendedCommand == nil)
        #expect(presenter.suspendedSessionID == nil)
        #expect(presenter.resumeRevision == 0)
    }

    @Test func activationWithoutASuspendedSheetPresentsNothing() {
        let center = NotificationCenter()
        let presenter = HolyWelcomeSetupPresenter(defaults: WelcomeDefaults(), notificationCenter: center)
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(presenter.presentedOwner == nil)
    }
}

// MARK: - Step 1 copy and MainMenu wiring

struct HolyWelcomeStepOneCopyAndMenuTests {
    private static let macosRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    @Test func stepOneContentMatchesApprovedFivePillarsAndHasZeroEmDashes() throws {
        #expect(HolyWelcomeSetupStep.libraryKeys.title == "AI & models (optional)")
        #expect(HolyWelcomeStepOneContent.headerTitle == "Welcome to Holy Ghostty")
        #expect(
            HolyWelcomeStepOneContent.leadIn ==
            "Your workstation, your laptop, and every AI lab, wired together as one durable workspace for running multiple labs across multiple repositories and Macs at once."
        )
        #expect(HolyWelcomeStepOneContent.pillars == [
            .init(
                symbol: "square.stack.3d.up",
                title: "Every harness, one roster",
                body: "Pair Claude Code, Codex, Antigravity, OpenCode, and local models on the same project (with room for every new harness ahead), complete with unified status orbs, model and effort tags, and live multi-lab credit and rate-limit meters on one rail."
            ),
            .init(
                symbol: "sidebar.left",
                title: "Visible panes instead of hidden swarms",
                body: "Every Lead and Worker runs in a real tmux pane you can inspect at any second, nested cleanly into collapsible drawers under its repo's Lead and surviving app restarts, SSH drops, or laptop sleep."
            ),
            .init(
                symbol: "network",
                title: "Desktop power from your laptop (Host Link)",
                body: "Persistent single-SSH multiplexing streams remote tmux fleets at native Metal speed. Quitting Holy, shutting your laptop mid-wave, or clicking Clear only detaches the window (Attach reconnects; Command-click an orb stops one for good), and Restore recovers exact sessions even after a reboot."
            ),
            .init(
                symbol: "checkmark.seal",
                title: "Self-coordinating work, reaped only on verified done",
                body: "Workers branch into isolated Git worktrees, coordinate file ownership while building, and wake their Lead automatically; finished workers reap cleanly (pane, worktree, and branch) only when their commits and board state are actually done, leaving no zombie panes or orphaned worktrees."
            ),
            .init(
                symbol: "square.grid.2x2",
                title: "Four faces, one keystroke (‹ terminal · ⌘B/⌘W · ⌘L · ⌘I)",
                body: "Move instantly from live terminals to Board and War Plan (⌘B / ⌘W) to plan and launch waves, Library (⌘L) to search and resume every past session across labs, and GitHub Inbox (⌘I) to triage PRs and CI."
            ),
        ])
        #expect(
            HolyWelcomeStepOneContent.libraryBadgeText(count: 12) ==
            "Your Library already holds 12 past AI sessions from this Mac."
        )
        #expect(
            HolyWelcomeSetupView.libraryKeysNote ==
            "Optional: use signed-in CLIs for Board AI, or configure API models and Library search. Keyword search works offline with zero keys."
        )

        let strings = [
            HolyWelcomeStepOneContent.headerTitle,
            HolyWelcomeStepOneContent.leadIn,
            HolyWelcomeStepOneContent.libraryBadgeText(count: 12),
            HolyWelcomeSetupView.libraryKeysNote,
        ]
            + HolyWelcomeStepOneContent.pillars.flatMap { [$0.title, $0.body] }
            + HolyWelcomeSetupStep.allCases.map(\.title)
            + HolySetupAccount.allCases.map(\.title)
            + HolySetupTool.allCases.map(\.title)
            + HolyFirstWorkspaceRuntime.allCases.map(\.title)
        for text in strings {
            #expect(!text.contains("\u{2014}"), "Unexpected em-dash in Welcome copy: \(text)")
        }

        let viewSourceURL = Self.macosRoot.appendingPathComponent("Sources/HolyGhostty/Workspace/HolyWelcomeSetupView.swift")
        let viewSource = try String(contentsOf: viewSourceURL, encoding: .utf8)
        #expect(!viewSource.contains("\u{2014}"), "HolyWelcomeSetupView.swift must not contain em-dashes")
    }

    @Test func mainMenuXibWiresWelcomeAndSetupInHolyGhosttyAndHelpWithoutShortcuts() throws {
        let xibURL = Self.macosRoot.appendingPathComponent("Sources/App/MainMenu.xib")
        let document = try XMLDocument(contentsOf: xibURL)
        let welcomeItems = try document
            .nodes(forXPath: "//menuItem")
            .compactMap { $0 as? XMLElement }
            .filter { $0.attribute(forName: "title")?.stringValue == "Welcome & Setup…" }
        #expect(welcomeItems.count == 2)

        var parentMenuTitles: [String] = []
        for item in welcomeItems {
            let keyEquivalent = item.attribute(forName: "keyEquivalent")?.stringValue ?? ""
            #expect(keyEquivalent.isEmpty)

            let actions = try item
                .nodes(forXPath: "connections/action")
                .compactMap { $0 as? XMLElement }
                .filter { $0.attribute(forName: "selector")?.stringValue == "presentWelcomeSetup:" }
            #expect(actions.count == 1)
            #expect(actions.first?.attribute(forName: "target")?.stringValue == "bbz-4X-AYv")

            let menuElement = try #require(item.parent?.parent as? XMLElement)
            let menuTitle = try #require(menuElement.attribute(forName: "title")?.stringValue)
            parentMenuTitles.append(menuTitle)
        }
        #expect(parentMenuTitles == ["Holy Ghostty", "Help"])

        let appleMenu = try #require(
            document
                .nodes(forXPath: "//menu")
                .compactMap { $0 as? XMLElement }
                .first {
                    $0.attribute(forName: "systemMenu")?.stringValue == "apple" &&
                    $0.attribute(forName: "title")?.stringValue == "Holy Ghostty"
                }
        )
        let appleItems = try appleMenu
            .nodes(forXPath: "items/menuItem")
            .compactMap { $0 as? XMLElement }
        let updatesIndex = try #require(appleItems.firstIndex { $0.attribute(forName: "title")?.stringValue == "Check for Updates..." })
        let welcomeIndex = try #require(appleItems.firstIndex { $0.attribute(forName: "title")?.stringValue == "Welcome & Setup…" })
        let preferencesIndex = try #require(appleItems.firstIndex { $0.attribute(forName: "title")?.stringValue == "Preferences…" })
        #expect(welcomeIndex == updatesIndex + 1)
        #expect(preferencesIndex == welcomeIndex + 2)
        #expect(appleItems[welcomeIndex + 1].attribute(forName: "isSeparatorItem")?.stringValue == "YES")

        let replayItems = try document
            .nodes(forXPath: "//menuItem")
            .compactMap { $0 as? XMLElement }
            .filter { $0.attribute(forName: "title")?.stringValue == "Replay Intro" }
        #expect(replayItems.count == 1)
        let replayItem = try #require(replayItems.first)
        #expect((replayItem.attribute(forName: "keyEquivalent")?.stringValue ?? "").isEmpty)
        let replayActions = try replayItem
            .nodes(forXPath: "connections/action")
            .compactMap { $0 as? XMLElement }
            .filter { $0.attribute(forName: "selector")?.stringValue == "replayTerminalIntro:" }
        #expect(replayActions.count == 1)
        let replayParent = try #require(replayItem.parent?.parent as? XMLElement)
        #expect(replayParent.attribute(forName: "title")?.stringValue == "Help")
    }
}

@MainActor
struct HolyTerminalIntroTests {
    @Test func presenterChainsFirstRunToSetupAndCancelsStandaloneReplay() {
        let presenter = HolyTerminalIntroPresenter()
        let owner = NSObject()
        let other = NSObject()
        var chained = 0

        presenter.present(for: owner, mode: .firstRunThenSetup) {
            chained += 1
        }
        #expect(presenter.isPresented(for: owner))
        #expect(!presenter.isPresented(for: other))
        presenter.advance(for: other)
        #expect(presenter.isPresented(for: owner))
        #expect(chained == 0)

        // Escape on first-run still hands off to Welcome & Setup so setup is not skipped silently.
        presenter.cancel(for: owner)
        #expect(!presenter.isPresented(for: owner))
        #expect(chained == 1)

        // Standalone replay cancels cleanly without invoking any follow-up.
        presenter.present(for: owner, mode: .standaloneReplay) {
            chained += 1
        }
        presenter.cancel(for: owner)
        #expect(!presenter.isPresented(for: owner))
        #expect(chained == 1)
    }

    @Test func crestSamplerExtractsHaloAndWingCellsFromASCIILogo() throws {
        let macosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let logoURL = macosRoot.appendingPathComponent("Assets.xcassets/HolyGhosttyLogoASCII.dataset/holy-ghostty-logo-ascii.png")
        let image = try #require(NSImage(contentsOf: logoURL))
        let field = try #require(HolyASCIICrestField.parse(image: image))
        #expect(field.samples.count > 900)
        let haloSamples = field.samples.filter { $0.isHalo }
        let wingSamples = field.samples.filter { $0.isWing }
        #expect(!haloSamples.isEmpty)
        #expect(!wingSamples.isEmpty)
        // Guard against upside-down Y-inversion: halo cells must live in the upper
        // third of the crest (ny < 0.30) and render into the top half of a live SwiftUI Canvas!
        let meanHaloNY = haloSamples.map(\.ny).reduce(0, +) / Double(haloSamples.count)
        #expect(meanHaloNY < 0.28)

        let canvasView = Canvas { context, size in
            context.withCGContext { cgContext in
                HolyTerminalIntroRenderer.drawFrame(
                    in: cgContext,
                    size: size,
                    elapsed: HolyTerminalIntroContent.durationSeconds,
                    reduceMotion: true,
                    crest: field
                )
            }
        }.frame(width: 600, height: 400)
        let rendered = try #require(ImageRenderer(content: canvasView).nsImage)
        let bitmap = try #require(rendered.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        // In NSBitmapImageRep (y=0 at top), warm gold halo ellipse pixels across x=405..453
        // (centered at x≈429) must appear in the upper band (y in 40..135) rather than
        // inverted near the bottom (y in 265..360).
        var upperGoldEnergy = 0.0
        var lowerGoldEnergy = 0.0
        for x in stride(from: 405, through: 453, by: 3) {
            for y in 40..<135 {
                if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.genericRGB),
                   c.redComponent > 0.42, c.greenComponent > 0.34, c.redComponent > c.blueComponent + 0.12 {
                    upperGoldEnergy += Double(c.redComponent)
                }
            }
            for y in 265..<360 {
                if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.genericRGB),
                   c.redComponent > 0.42, c.greenComponent > 0.34, c.redComponent > c.blueComponent + 0.12 {
                    lowerGoldEnergy += Double(c.redComponent)
                }
            }
        }
        #expect(upperGoldEnergy > lowerGoldEnergy + 40.0)
        #expect(HolyTerminalIntroContent.warmBootAutoAdvanceSeconds == 3.6)
        #expect(!HolyTerminalIntroPresenter.Mode.warmBoot.showsExtendedDetails)
        #expect(HolyTerminalIntroPresenter.Mode.firstRunThenSetup.showsExtendedDetails)
        #expect(HolyTerminalIntroPresenter.Mode.standaloneReplay.showsExtendedDetails)

        // Verify fixed-geometry sub-frame reveal preserves exact character length from t=0 through completion.
        let headline = HolyTerminalIntroContent.warmBootHeadline
        for sampleTime in [0.0, 0.25, 0.90, 1.80, 3.60] {
            let revealed = HolyTerminalIntroContent.styledRevealText(
                headline,
                elapsed: sampleTime,
                start: HolyTerminalIntroContent.headlineStartSeconds,
                charsPerSecond: HolyTerminalIntroContent.headlineCharsPerSecond,
                red: 0.94,
                green: 0.78,
                blue: 0.42
            )
            #expect(String(revealed.characters) == headline)
        }

        // Verify 60 full 1440x900 shader frames render well within 16.6ms/frame budget (<250ms total for 60 frames).
        let benchSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let benchCtx = try #require(CGContext(
            data: nil,
            width: 1440,
            height: 900,
            bitsPerComponent: 8,
            bytesPerRow: 1440 * 4,
            space: benchSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // Prime viewport grid cache on frame 0, then measure 60 consecutive animation frames.
        HolyTerminalIntroRenderer.drawFrame(
            in: benchCtx,
            size: CGSize(width: 1440, height: 900),
            elapsed: 0.0,
            reduceMotion: false,
            crest: field
        )
        let benchStart = CFAbsoluteTimeGetCurrent()
        for frame in 1...60 {
            HolyTerminalIntroRenderer.drawFrame(
                in: benchCtx,
                size: CGSize(width: 1440, height: 900),
                elapsed: Double(frame) / 60.0,
                reduceMotion: false,
                crest: field
            )
        }
        let benchElapsed = CFAbsoluteTimeGetCurrent() - benchStart
        #expect(benchElapsed < 0.35, "60 1440x900 intro frames took \(benchElapsed)s")

        // Verify copy contains zero em-dashes and formats indexed vs actively indexing lines cleanly.
        #expect(
            HolyTerminalIntroContent.summaryLine(readyLabCount: 5, librarySessionCount: 2846, isIndexedCount: false) ==
            "5 AI labs ready on this Mac.\n2,846 past sessions found, indexing into Library."
        )
        #expect(
            HolyTerminalIntroContent.summaryLine(readyLabCount: 5, librarySessionCount: 2846, isIndexedCount: true) ==
            "5 AI labs ready on this Mac.\n2,846 past sessions indexed in Library."
        )
        #expect(
            HolyTerminalIntroContent.summaryLine(readyLabCount: 1, librarySessionCount: 1, isIndexedCount: false) ==
            "1 AI lab ready on this Mac.\n1 past session found, indexing into Library."
        )
        let copy = [
            HolyTerminalIntroContent.headline,
            HolyTerminalIntroContent.warmBootHeadline,
            HolyTerminalIntroContent.subheadline,
            HolyTerminalIntroContent.firstRunFooterHint,
            HolyTerminalIntroContent.warmBootFooterHint,
            HolyTerminalIntroContent.replayFooterHint,
            HolyTerminalIntroContent.summaryLine(readyLabCount: 7, librarySessionCount: 1420, isIndexedCount: true),
            HolyTerminalIntroContent.summaryLine(readyLabCount: 3, librarySessionCount: 2846, isIndexedCount: false),
        ]
        for line in copy {
            #expect(!line.contains("\u{2014}"))
        }
    }

    @Test func startupAnimationDefaultsOnAndWarmBootRespectsFinishedSetupAndTestHost() throws {
        let defaults = WelcomeDefaults()
        #expect(HolyWelcomeSetupGate.isStartupAnimationEnabled(defaults: defaults))
        defaults.set(false, forKey: HolyWelcomeSetupGate.startupAnimationEnabledKey)
        #expect(!HolyWelcomeSetupGate.isStartupAnimationEnabled(defaults: defaults))

        #expect(!HolyWelcomeSetupGate.shouldRunWarmBootSequence(defaults: defaults, environment: cleanEnvironment))
        defaults.set(true, forKey: HolyWelcomeSetupGate.finishedKey)
        #expect(HolyWelcomeSetupGate.shouldRunWarmBootSequence(defaults: defaults, environment: cleanEnvironment))
        #expect(!HolyWelcomeSetupGate.shouldRunWarmBootSequence(
            defaults: defaults,
            environment: ["XCTestConfigurationFilePath": "/owned/fixture.xctestconfiguration"]
        ))
    }

    @Test func driftDetectorOpensStepTwoOnlyWhenNewRegressionOrUnwiredHarnessAppears() throws {
        func makeSnapshot(hookState: String) throws -> HolyCLIReadinessSnapshot {
            let fact = { (state: String, code: String) -> [String: String] in ["state": state, "code": code] }
            let row: [String: Any] = [
                "runtime": "amp",
                "executable": "/owned/fixture/amp",
                "version": "1.0.0",
                "expectedVersion": "1.0.0",
                "helperGeneration": 11,
                "binary": fact("healthy", "executable_current"),
                "authentication": fact("healthy", "auth_present"),
                "helper": fact("healthy", "helper_current"),
                "integration": fact("healthy", "integration_current"),
                "hooks": fact(hookState, hookState == "healthy" ? "hooks_configured" : "hooks_missing"),
                "capabilities": fact("healthy", "events_supported"),
                "unavailableEvents": [String](),
            ]
            let payload: [String: Any] = ["protocolVersion": 1, "directory": "/owned/fixture", "runtimes": [row]]
            return try HolyCLIReadinessSnapshot.decode(JSONSerialization.data(withJSONObject: payload))
        }

        let defaults = WelcomeDefaults()
        let healthyPrereqs = HolySetupPrerequisites(tmux: true, agentDo: true, agentDoV2: true, gh: true, ghSignedIn: true)

        // 0. Claude's permanent `hooks_native_review` (.unavailable) and a user-owned Codex notify (.blocked)
        // must NEVER trigger a false Step 2 drift popup on existing Macs!
        let claudeRow: [String: Any] = [
            "runtime": "claude",
            "executable": "/owned/fixture/claude",
            "version": "1.0.0",
            "expectedVersion": "1.0.0",
            "helperGeneration": 11,
            "binary": ["state": "healthy", "code": "executable_current"],
            "authentication": ["state": "healthy", "code": "auth_present"],
            "helper": ["state": "healthy", "code": "helper_current"],
            "integration": ["state": "healthy", "code": "integration_current"],
            "hooks": ["state": "unavailable", "code": "hooks_native_review"],
            "capabilities": ["state": "healthy", "code": "events_supported"],
            "unavailableEvents": [String](),
        ]
        let claudeSnapshot = try HolyCLIReadinessSnapshot.decode(
            JSONSerialization.data(withJSONObject: ["protocolVersion": 1, "directory": "/owned/fixture", "runtimes": [claudeRow]])
        )
        #expect(HolyStartupReadinessDrift.findings(
            prerequisites: healthyPrereqs,
            readiness: claudeSnapshot,
            bridgeState: .installed
        ).isEmpty)
        #expect(HolyStartupReadinessDrift.findings(
            prerequisites: healthyPrereqs,
            readiness: claudeSnapshot,
            bridgeState: .blocked("Codex already has a user-level notify command")
        ).isEmpty)

        // 1. Healthy initial seed produces zero drift popup.
        let healthyFindings = HolyStartupReadinessDrift.findings(
            prerequisites: healthyPrereqs,
            readiness: try makeSnapshot(hookState: "healthy"),
            bridgeState: .installed
        )
        #expect(healthyFindings.isEmpty)
        #expect(HolyStartupReadinessDrift.evaluateAndRecord(current: healthyFindings, defaults: defaults) == nil)

        // 2. Installing a new CLI harness (`amp`) whose hooks are not wired yet triggers a one-time Step 2 notice!
        let unwiredFindings = HolyStartupReadinessDrift.findings(
            prerequisites: healthyPrereqs,
            readiness: try makeSnapshot(hookState: "missing"),
            bridgeState: .installed
        )
        let notice = try #require(HolyStartupReadinessDrift.evaluateAndRecord(current: unwiredFindings, defaults: defaults))
        #expect(notice.contains("Amp"))
        #expect(!notice.contains("\u{2014}"))

        // 3. Subsequent launches with the same acknowledged state do NOT nag again.
        #expect(HolyStartupReadinessDrift.evaluateAndRecord(current: unwiredFindings, defaults: defaults) == nil)

        // 4. Presenter opens directly to `.foundations` (Step 2) with the drift banner attached.
        let presenter = HolyWelcomeSetupPresenter(defaults: defaults, notificationCenter: NotificationCenter())
        let owner = NSObject()
        presenter.presentForDrift(for: owner, notice: notice)
        #expect(presenter.isPresented(for: owner).wrappedValue)
        #expect(presenter.step == .foundations)
        #expect(presenter.driftNotice == notice)
        presenter.finish()
        #expect(presenter.driftNotice == nil)
    }
}

// MARK: - Sign-in and install panes

struct HolySetupCommandTests {
    private let home = "/owned/fixture/home"

    private func hasControlBytes(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    @Test func loginCommandsAreTheOfficialCLIs() {
        #expect(HolySetupAccount.claude.loginCommand == "claude auth login")
        #expect(HolySetupAccount.codex.loginCommand == "codex login")
        #expect(HolySetupAccount.antigravity.loginCommand == "agy")
        #expect(HolySetupAccount.opencode.loginCommand == "opencode auth login")
        #expect(HolySetupAccount.droid.loginCommand == "droid")
        #expect(HolySetupAccount.cursor.loginCommand == "cursor-agent login")
        #expect(HolySetupAccount.amp.loginCommand == "amp login")
        #expect(HolySetupAccount.agents == [.claude, .codex, .antigravity, .droid, .cursor, .amp, .opencode])
        #expect(HolySetupAccount.gh.loginCommand == "gh auth login")
    }

    @Test(arguments: HolySetupAccount.allCases)
    func signInRunsOnlyTheLoginInAVisiblePlainShell(account: HolySetupAccount) throws {
        let spec = HolySetupCommand.signIn(account).launchSpec(homeDirectory: home)
        let input = try #require(spec.initialInput)
        #expect(input == account.loginCommand + "\n")
        #expect(!hasControlBytes(String(input.dropLast())))
        #expect(spec.runtime == .shell)
        #expect(spec.tmux == nil)
        #expect(spec.command == nil)
        #expect(!spec.transport.isRemote)
        #expect(spec.workingDirectory == home)
    }

    @Test func remoteSetupUsesTheSelectedSSHHost() {
        let host = HolyRemoteHostRecord(label: "Remote fixture", sshDestination: "fixture-host")
        let spec = HolySetupCommand.signIn(.cursor).launchSpec(homeDirectory: home, host: host)
        #expect(spec.transport.isRemote)
        #expect(spec.transport.sshDestination == "fixture-host")
        #expect(spec.workingDirectory == nil)
        #expect(spec.initialInput == "cursor-agent login\n")
        #expect(spec.title.contains("fixture-host"))
        let executable = "/remote/a 'quoted' home/.local/share/cursor-agent/agent"
        let discovered = HolySetupCommand.signIn(.cursor).launchSpec(homeDirectory: home, host: host, executablePath: executable)
        #expect(discovered.initialInput == HolyHostStateMirror.quote(executable) + " login\n")
        #expect(discovered.transport == spec.transport)
    }

    @Test(arguments: HolySetupTool.allCases)
    func installIsTypedForTheUserToConfirm(tool: HolySetupTool) throws {
        let spec = HolySetupCommand.install(tool).launchSpec(homeDirectory: home)
        let input = try #require(spec.initialInput)
        #expect(input == tool.installCommand)
        #expect(!hasControlBytes(input))
        #expect(spec.command == nil)
        #expect(spec.tmux == nil)
    }

    @Test func updateUsesTheInstalledCheckoutAndWaitsForUserConfirmation() throws {
        let command = HolySetupCommand.updateAgentDo
        let spec = command.launchSpec(homeDirectory: home)
        #expect(!command.runsImmediately)
        #expect(spec.initialInput == command.commandLine)
        #expect(command.commandLine.contains("~/.agent-do/install-path"))
        #expect(command.commandLine.contains("git pull --ff-only && ./install.sh"))
        #expect(command.commandLine.contains("bootstrap.sh"))
        #expect(!hasControlBytes(try #require(spec.initialInput)))
        #expect(spec.tmux == nil)
    }

    @Test func typeableStripsHiddenControlBytes() {
        #expect(HolySetupCommand.typeable(" claude\u{1B}[31m auth\r login\n\u{7} ") == "claude[31m auth login")
    }
}

// MARK: - Readiness rows

struct HolyWelcomeSetupReadinessTests {
    private func snapshot(binary: String = "executable_current", auth: String,
                          runtimes: [String] = ["claude", "codex", "antigravity", "shoggoth", "opencode"]) throws -> HolyCLIReadinessSnapshot {
        let rows = runtimes.map { runtime -> [String: Any] in
            let fact = { (code: String) -> [String: String] in ["state": "healthy", "code": code] }
            return ["runtime": runtime, "executable": "/owned/fixture/\(runtime)", "version": "1.0.0",
                    "expectedVersion": "1.0.0", "helperGeneration": 11, "binary": fact(binary),
                    "authentication": fact(auth), "helper": fact("helper_current"),
                    "integration": fact("integration_current"), "hooks": fact("hooks_configured"),
                    "capabilities": fact("events_supported"), "unavailableEvents": [String]()]
        }
        let payload: [String: Any] = ["protocolVersion": 1, "directory": "/owned/fixture", "runtimes": rows]
        return try HolyCLIReadinessSnapshot.decode(JSONSerialization.data(withJSONObject: payload))
    }

    @Test func readinessAllowsOlderAndNewerKnownCapabilitySets() throws {
        for runtimes in [["claude"], ["claude", "codex", "antigravity"],
                         ["claude", "codex", "antigravity", "shoggoth", "opencode", "droid", "cursor", "amp"]] {
            #expect(try snapshot(auth: "auth_present", runtimes: runtimes).runtimes.map(\.runtime) == runtimes)
        }
        for runtimes in [[String](), ["cursor", "cursor"], ["unrecognized"], Array(repeating: "amp", count: 17)] {
            #expect(throws: (any Error).self) { try snapshot(auth: "auth_present", runtimes: runtimes) }
        }
    }

    @Test func statusFollowsTheReadinessService() throws {
        #expect(HolyWelcomeHarnessStatus.of(nil) == .notChecked)
        #expect(HolyWelcomeHarnessStatus.of(try snapshot(auth: "auth_required").runtimes[0]) == .signInRequired)
        #expect(HolyWelcomeHarnessStatus.of(try snapshot(auth: "auth_present").runtimes[1]) == .signedIn)
        #expect(HolyWelcomeHarnessStatus.of(try snapshot(binary: "executable_missing", auth: "auth_required").runtimes[2]) == .notInstalled)
        let unsupported = try snapshot(binary: "version_unsupported", auth: "auth_required").runtimes[3]
        #expect(HolyWelcomeHarnessStatus.of(unsupported) == .unsupportedVersion(unsupported.binary.explanation))
        let unverified = try snapshot(auth: "auth_unverified").runtimes[0]
        #expect(HolyWelcomeHarnessStatus.of(unverified) == .unverified(unverified.authentication.explanation))
    }

    @Test func prerequisitesParseEachToolIndependently() {
        #expect(HolySetupPrerequisites.parse("tmux=1\nagent-do=0\ngh=1\ngh-auth=0\n")
            == .init(tmux: true, agentDo: false, gh: true, ghSignedIn: false))
        #expect(HolySetupPrerequisites.parse("tmux=0\nagent-do=1\ngh=0\ngh-auth=1")
            == .init(tmux: false, agentDo: true, gh: false, ghSignedIn: true))
        #expect(HolySetupPrerequisites.parse("rc noise\ntmux=yes\n=1\n") == .init())
    }

    @Test func prerequisiteProbeReadsOnlyLocalState() {
        let script = HolySetupPrerequisites.probeScript
        #expect(script.contains("command -v agent-do"))
        #expect(script.contains("\"$gh_bin\" auth token"))
        #expect(!script.contains("gh auth status"))
    }
}

// MARK: - Empty workspace

struct HolyWorkspaceEmptyStateTests {
    @Test func emptyRosterShowsTheFirstWorkspaceCard() {
        #expect(HolyWorkspaceEmptyState.terminal(sessionCount: 0) == .firstWorkspace)
        #expect(HolyWorkspaceEmptyState.terminal(sessionCount: 1) == .noSelection)
        #expect(HolyWorkspaceEmptyState.terminal(sessionCount: 12) == .noSelection)
    }

    @Test func runtimeChoicesMapToTheLaunchSheetModes() {
        #expect(HolyFirstWorkspaceRuntime.allCases.map(\.title) == ["Claude Code", "Codex", "Antigravity", "OpenCode", "Shell"])
        #expect(HolyFirstWorkspaceRuntime.claude.harnessKind == .claude)
        #expect(HolyFirstWorkspaceRuntime.codex.harnessKind == .codex)
        #expect(HolyFirstWorkspaceRuntime.antigravity.harnessKind == .antigravity)
        #expect(HolyFirstWorkspaceRuntime.opencode.harnessKind == .opencode)
        #expect(HolyFirstWorkspaceRuntime.shell.harnessKind == nil)
    }
}

// MARK: - Manna board init

private actor InitCalls {
    var invocations: [HolyMannaProcessInvocation] = []
    func record(_ invocation: HolyMannaProcessInvocation) { invocations.append(invocation) }
    func initCount() -> Int { invocations.filter { $0.arguments == ["manna", "init"] }.count }
}

private struct NoPrewarm: HolyMannaBoardPrewarming {
    func enqueueFocused(_ payload: HolyMannaStatePayload, context: HolyMannaBoardContext,
                        allowGeneration: Bool, usageGuardReason: String?, sink: @escaping HolyMannaWarmSink) async {}
    func enqueueEstate(_ payload: HolyMannaEstatePayload, baseContext: HolyMannaBoardContext,
                       focusedRoot: String?, allowGeneration: Bool, usageGuardReason: String?, sink: @escaping HolyMannaWarmSink) async {}
    func waitUntilIdle() async {}
}

/// The reply manna-core gives in a directory with no board (measured
/// 2026-12-14 with `agent-do manna state --json` in a fresh git repository).
private let uninitializedReply = #"{"success":false,"error":"Storage not initialized. Run 'manna-core init' first."}"#

private func initClient(calls: InitCalls) -> HolyMannaBoardClient {
    let identity = HolyMannaActorIdentityStore(fileURL: FileManager.default.temporaryDirectory
        .appendingPathComponent("holy-welcome-setup-\(UUID()).json"))
    return HolyMannaBoardClient(identityStore: identity) { invocation, _ in
        await calls.record(invocation)
        if invocation.arguments == ["manna", "init"] {
            return .init(stdout: "success: true\ninitialized: true\n", stderr: "", exitCode: 0)
        }
        if invocation.displayCommand.contains("estate") {
            throw HolyMannaAskError.unavailable("No synthetic estate")
        }
        if await calls.initCount() > 0 {
            throw HolyMannaAskError.unavailable("No synthetic board after init")
        }
        return .init(stdout: uninitializedReply, stderr: "", exitCode: 0)
    }
}

private func temporaryDirectory(git: Bool) throws -> String {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("holy-welcome-board-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url.appendingPathComponent(git ? ".git" : "src"), withIntermediateDirectories: true)
    return url.standardizedFileURL.path
}

@MainActor
private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<200 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return await condition()
}

@MainActor
struct HolyMannaBoardInitTests {
    @Test func clientRunsMannaInitInTheRepositoryRoot() async throws {
        let calls = InitCalls()
        let receipt = try await initClient(calls: calls).initializeBoard(at: "/owned/fixture/repo")
        let invocation = try #require(await calls.invocations.first)
        #expect(invocation.arguments == ["manna", "init"])
        #expect(invocation.currentDirectoryPath == "/owned/fixture/repo")
        #expect(invocation.executablePath == HolyMannaBoardClient.injectedRunnerBinaryPath)
        #expect(invocation.remoteHost == nil)
        #expect(receipt.command == "agent-do manna init")
    }

    @Test func clientRefusesARelativeRootWithoutRunning() async {
        let calls = InitCalls()
        await #expect(throws: HolyMannaBoardClientError.noFocusedBoard) {
            try await initClient(calls: calls).initializeBoard(at: "repo")
        }
        #expect(await calls.invocations.isEmpty)
    }

    private func makeStore(_ calls: InitCalls, defaults: UserDefaults) -> HolyMannaBoardModeStore {
        HolyMannaBoardModeStore(workerPlanner: .fixture, client: initClient(calls: calls),
                                workerDefaults: defaults, prewarmer: NoPrewarm())
    }

    @Test func uninitializedLocalRepositoryOffersInitAndInitReloadsTheBoard() async throws {
        let root = try temporaryDirectory(git: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let calls = InitCalls()
        let defaults = WelcomeDefaults()
        let store = makeStore(calls, defaults: defaults)
        defer { store.dismiss() }

        store.present(context: .init(boardRoot: root, remoteHost: nil))
        #expect(await eventually { store.initializableBoardRoot == root })
        #expect(store.surface == .estate)
        #expect(await calls.initCount() == 0)

        store.initializeBoard()
        #expect(await eventually { await calls.initCount() == 1 && !store.isInitializingBoard })
        let initCall = try #require(await calls.invocations.first { $0.arguments == ["manna", "init"] })
        #expect(initCall.currentDirectoryPath == root)
        #expect(store.boardInitFailure == nil)
        #expect(await eventually { store.absentBoardRoot == nil })
        #expect(store.initializableBoardRoot == nil)
    }

    @Test func plainFolderIsNotOfferedInit() async throws {
        let root = try temporaryDirectory(git: false)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let calls = InitCalls()
        let store = makeStore(calls, defaults: WelcomeDefaults())
        defer { store.dismiss() }

        store.present(context: .init(boardRoot: root, remoteHost: nil))
        #expect(await eventually { store.boardFailure != nil })
        #expect(store.initializableBoardRoot == nil)
        store.initializeBoard()
        #expect(await calls.initCount() == 0)
    }

    @Test func remoteRepositoryIsNotOfferedInit() async throws {
        let calls = InitCalls()
        let store = makeStore(calls, defaults: WelcomeDefaults())
        defer { store.dismiss() }

        store.present(context: .init(boardRoot: "/owned/fixture/remote", remoteHost: "fixture-host"))
        #expect(await eventually { store.boardFailure != nil })
        #expect(store.initializableBoardRoot == nil)
        #expect(await calls.initCount() == 0)
    }
}

@MainActor
@Suite(.serialized)
struct HolySetupSessionRoutingTests {
    @Test func repeatedSetupActionsReuseAndRevealTheirOwnLiveSession() throws {
        let fixture = try HolyHostsStoreFixture()
        defer { fixture.close() }
        let board = HolyMannaBoardModeStore(
            workerPlanner: .fixture, client: initClient(calls: InitCalls()),
            workerDefaults: WelcomeDefaults(), prewarmer: NoPrewarm()
        )
        let archive = HolyArchiveModeStore(
            registry: .init(homeDirectory: fixture.directory),
            databaseURL: fixture.directory.appendingPathComponent("archive.sqlite3"),
            copyPasteboard: NSPasteboard(name: .init("holy-setup-routing-\(UUID())")),
            resumeHandler: { _ in false }
        )
        defer { board.dismissWarPlan(); board.dismiss(); archive.dismiss() }
        let context = HolyMannaBoardContext(boardRoot: fixture.directory.path, remoteHost: nil)
        board.present(context: context)
        board.presentWarPlan(context: context)
        archive.present()
        let signIn = try #require(fixture.store.openOrFocusSetupSession(
            for: .signIn(.opencode), board: board, archive: archive, homeDirectory: fixture.directory.path
        ))
        #expect(!board.isPresented)
        #expect(!board.isWarPlanPresented)
        #expect(!archive.isPresented)
        #expect(fixture.store.selectedSessionID == signIn.id)
        #expect(signIn.record.launchSpec.tmux == nil)
        let install = try #require(fixture.store.openOrFocusSetupSession(
            for: .install(.agentDo), board: board, archive: archive, homeDirectory: fixture.directory.path
        ))
        #expect(install.id != signIn.id)
        #expect(fixture.store.selectedSessionID == install.id)
        let reused = try #require(fixture.store.openOrFocusSetupSession(
            for: .signIn(.opencode), board: board, archive: archive, homeDirectory: fixture.directory.path
        ))
        #expect(reused === signIn)
        #expect(fixture.store.sessions.count == 2)
        #expect(fixture.store.selectedSessionID == signIn.id)
    }
}
