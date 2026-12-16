import Foundation
import Testing
@testable import Ghostty

@MainActor
struct HolyConvergeGateTests {
    @Test func neverStartsWhileRunning() {
        #expect(!HolyWorkspaceStore.shouldStartConverge(
            now: Date(timeIntervalSince1970: 100),
            lastStartedAt: Date(timeIntervalSince1970: 0),
            isRunning: true,
            reason: .launch
        ))
    }

    @Test func launchBypassesDebounce() {
        #expect(HolyWorkspaceStore.shouldStartConverge(
            now: Date(timeIntervalSince1970: 5),
            lastStartedAt: Date(timeIntervalSince1970: 0),
            isRunning: false,
            reason: .launch
        ))
    }

    @Test func wakeWithinDebounceWindowIsSkipped() {
        #expect(!HolyWorkspaceStore.shouldStartConverge(
            now: Date(timeIntervalSince1970: 5),
            lastStartedAt: Date(timeIntervalSince1970: 0),
            isRunning: false,
            reason: .wake
        ))
    }

    @Test func periodicWithinDebounceWindowIsSkipped() {
        #expect(!HolyWorkspaceStore.shouldStartConverge(
            now: Date(timeIntervalSince1970: 5),
            lastStartedAt: Date(timeIntervalSince1970: 0),
            isRunning: false,
            reason: .periodic
        ))
    }

    @Test func wakeAfterDebounceWindowRuns() {
        #expect(HolyWorkspaceStore.shouldStartConverge(
            now: Date(timeIntervalSince1970: 11),
            lastStartedAt: Date(timeIntervalSince1970: 0),
            isRunning: false,
            reason: .wake
        ))
    }

    @Test func firstRunAlwaysAllowed() {
        #expect(HolyWorkspaceStore.shouldStartConverge(
            now: Date(),
            lastStartedAt: nil,
            isRunning: false,
            reason: .wake
        ))
    }
}
