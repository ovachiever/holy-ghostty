import Foundation
import Testing
@testable import Ghostty

/// The consumer never moves focus, selection or windows, and the delivery
/// program never types into a terminal. Checked against the source itself.
struct HolyCoordWakeBoundaryTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let coordSources = root.appendingPathComponent("Sources/HolyGhostty/Coord", isDirectory: true)
    private static let notifyProgram = root.appendingPathComponent("Sources/HolyGhostty/Remote/HostLink/holy_host_notify.py")

    @Test func coordSourcesInvokeNoFocusSelectionOrWindowAPIs() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.coordSources.path).filter { $0.hasSuffix(".swift") }
        #expect(files.count == 6)
        let forbidden = ["makeKeyAndOrderFront", "orderFront", "orderFrontRegardless", "NSApp.activate", ".activate(", "activate(ignoringOtherApps",
                         "selectSession(", "selectedSessionID", "becomeFirstResponder", "makeFirstResponder", "NSWorkspace.shared.open",
                         "handleRosterSelect", "focusedPaneSlot", "enterSplit(", "NSRunningApplication", "send-keys", "sendKeys", "CGEvent", "AXUIElement"]
        for file in files {
            let text = try String(contentsOf: Self.coordSources.appendingPathComponent(file), encoding: .utf8)
            for token in forbidden {
                #expect(!text.contains(token), "\(file) must not contain \(token)")
            }
        }
    }

    @Test func deliveryProgramNeverTypesIntoATerminal() throws {
        let text = try String(contentsOf: Self.notifyProgram, encoding: .utf8)
        for token in ["send-keys", "paste-buffer", "load-buffer", "pipe-pane", "capture-pane", "/dev/tty", "osascript", "CGEvent"] {
            #expect(!text.contains(token), "the delivery program must not contain \(token)")
        }
        #expect(text.contains("socket.AF_UNIX"))
        #expect(text.contains("\"type\": \"user\""))
        #expect(text.contains("frame[\"session_id\"] = session_id"))
    }

    @Test func readinessNamesItsRuntimeAuthority() {
        #expect(HolyCoordWakeReadinessPolicy.runtimeIdleReasonSource.contains("idle_prompt"))
        #expect(HolyCoordWakeReadinessPolicy.inboxRuntimes == [.claude])
    }
}
