import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import HolyHostLinkCore
#else
@testable import Ghostty
#endif

struct HolyObservedWorkerConvergeGateTests {
    private let start = Date(timeIntervalSince1970: 1_797_000_000)
    private let worker = Self.worker("manna-worker-mn-123456-abcdef")

    private static func endpoint(_ socketName: String?) -> HolyTmuxAgentStateEndpoint {
        .init(hostID: UUID(), hostLabel: "This Mac", location: .local, socketName: socketName)
    }

    private static func worker(_ name: String, socketName: String? = "holy") -> HolyObservedWorker {
        .init(endpoint: endpoint(socketName), sessionName: name)
    }

    /// Feeds one second-by-second observation per tick and returns the ticks
    /// that requested a sweep.
    private func requests(
        _ gate: inout HolyObservedWorkerConvergeGate, seconds: ClosedRange<Int>
    ) -> [Int] {
        seconds.filter { gate.shouldRequestConverge(for: worker, at: start.addingTimeInterval(TimeInterval($0))) }
    }

    @Test func repeatedObservationsRequestOneSweepWhileItIsScheduledAndRunning() {
        var gate = HolyObservedWorkerConvergeGate()
        #expect(requests(&gate, seconds: 0...3) == [0])
        gate.beginSweep(reconsideringSettled: false)
        #expect(requests(&gate, seconds: 4...30).isEmpty)
    }

    @Test func aWorkerArrivingMidSweepRequestsOneFollowUpAndIsNotDecidedByTheRunningSweep() {
        var gate = HolyObservedWorkerConvergeGate()
        let late = Self.worker("holy-worker-late")
        let first = gate.shouldRequestConverge(for: worker, at: start)
        gate.beginSweep(reconsideringSettled: false)
        let arrival = gate.shouldRequestConverge(for: late, at: start)
        let repeats = [late, worker].map { gate.shouldRequestConverge(for: $0, at: start) }
        #expect(first && arrival)
        #expect(repeats == [false, false])

        // The running sweep listed sessions before `late` existed. Neither
        // answer it gives may settle or delay that worker.
        var asked: [HolyObservedWorker] = []
        gate.finishSweep(at: start) { asked.append($0); return true }
        #expect(asked == [worker])
        gate.beginSweep(reconsideringSettled: false)
        asked = []
        gate.finishSweep(at: start) { asked.append($0); return true }
        #expect(asked == [late])
    }

    @Test func aDeliberatelySkippedWorkerStaysSettledUntilItVanishesAndReturns() {
        var gate = HolyObservedWorkerConvergeGate()
        #expect(requests(&gate, seconds: 0...0) == [0])
        gate.beginSweep(reconsideringSettled: false)
        gate.finishSweep(at: start) { _ in true }
        #expect(requests(&gate, seconds: 1...600).isEmpty)

        // Another server losing the same name says nothing about this one.
        gate.retain(sessionNames: [], on: Self.endpoint(nil))
        gate.retain(sessionNames: [worker.sessionName], on: worker.endpoint)
        #expect(requests(&gate, seconds: 601...610).isEmpty)
        gate.retain(sessionNames: [], on: worker.endpoint)
        #expect(requests(&gate, seconds: 611...620) == [611])
    }

    @Test func onlyAnExplicitSweepReconsidersASettledWorker() {
        var gate = HolyObservedWorkerConvergeGate()
        #expect(requests(&gate, seconds: 0...0) == [0])
        gate.beginSweep(reconsideringSettled: false)
        gate.finishSweep(at: start) { _ in true }

        var asked = 0
        gate.beginSweep(reconsideringSettled: false)
        gate.finishSweep(at: start) { _ in asked += 1; return false }
        #expect(asked == 0)
        #expect(requests(&gate, seconds: 1...60).isEmpty)

        gate.beginSweep(reconsideringSettled: true)
        gate.finishSweep(at: start.addingTimeInterval(60)) { _ in asked += 1; return false }
        #expect(asked == 1)
        #expect(requests(&gate, seconds: 61...65) == [65])
    }

    @Test func failedSweepsBackOffToOneRetryAMinute() {
        var gate = HolyObservedWorkerConvergeGate()
        var second = 0
        #expect(requests(&gate, seconds: 0...0) == [0])
        for delay in [5, 15, 30, 60, 60] {
            gate.beginSweep(reconsideringSettled: false)
            gate.finishSweep(at: start.addingTimeInterval(TimeInterval(second))) { _ in false }
            #expect(requests(&gate, seconds: (second + 1)...(second + delay)) == [second + delay])
            second += delay
        }
    }

    @Test func anAdoptedWorkerIsForgottenAndLeavesNoBackoffBehind() {
        var gate = HolyObservedWorkerConvergeGate()
        #expect(requests(&gate, seconds: 0...0) == [0])
        gate.beginSweep(reconsideringSettled: false)
        gate.finishSweep(at: start) { _ in false }
        gate.forget(worker)
        #expect(requests(&gate, seconds: 1...3) == [1])
    }
}
