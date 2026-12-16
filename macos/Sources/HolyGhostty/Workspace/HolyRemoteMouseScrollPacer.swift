import Foundation

/// Coalesces high-frequency macOS trackpad precision scroll ticks for remote
/// mouse-captured terminals (such as `tmux` over SSH) into ~30 Hz bursts,
/// trims sub-cell momentum micro-tails, and cancels coasting the instant the
/// user touches the trackpad, clicks, or types.
///
/// The first tick of a gesture flushes with zero delay; subsequent 120 Hz ticks
/// within `coalesceInterval` combine into a single burst so `ssh` and `tmux`
/// process one batched wheel advance and emit one screen redraw instead of four.
struct HolyRemoteMouseScrollPacer: Sendable {
    struct Output: Equatable, Sendable {
        let x: Double
        let y: Double
        let isMomentum: Bool
    }

    enum Action: Equatable, Sendable {
        case none
        case flushNow(Output)
        case scheduleFlush(after: TimeInterval)
        case cancelScheduledFlush
    }

    var coalesceInterval: TimeInterval = 0.032
    var momentumTailCutoffPoints: Double = 2.0
    var maxBurstPoints: Double = 240.0

    private(set) var bufferedX: Double = 0
    private(set) var bufferedY: Double = 0
    private(set) var bufferedIsMomentum = false
    private(set) var isFlushScheduled = false
    private var suppressMomentum = false
    private var lastFlushUptime: TimeInterval = -.infinity

    var hasBufferedScroll: Bool {
        bufferedX != 0 || bufferedY != 0
    }

    /// Cancels any queued or ongoing momentum coasting immediately (e.g., when
    /// fingers touch the trackpad with `.mayBegin`/`.began`, or on click/key).
    mutating func cancelMomentum() -> Bool {
        suppressMomentum = true
        if bufferedIsMomentum || isFlushScheduled {
            if bufferedIsMomentum {
                bufferedX = 0
                bufferedY = 0
                bufferedIsMomentum = false
            }
            if !hasBufferedScroll && isFlushScheduled {
                isFlushScheduled = false
                return true
            }
        }
        return false
    }

    mutating func receive(
        x: Double,
        y: Double,
        isTouchBegin: Bool,
        isMomentum: Bool,
        isMomentumEnded: Bool,
        now: TimeInterval
    ) -> Action {
        if isTouchBegin && !isMomentum {
            let shouldCancelTimer = cancelMomentum()
            if x == 0 && y == 0 {
                return shouldCancelTimer ? .cancelScheduledFlush : .none
            }
        }

        if isMomentumEnded {
            suppressMomentum = false
            if x == 0 && y == 0 {
                return .none
            }
        }

        if isMomentum {
            if suppressMomentum {
                return .none
            }
            if abs(x) < momentumTailCutoffPoints && abs(y) < momentumTailCutoffPoints {
                // Coasting has visually settled; cut off the decaying 120 Hz micro-tail
                // so remote tmux stops repainting full screens for sub-line drift.
                suppressMomentum = true
                if hasBufferedScroll {
                    return .flushNow(drain(at: now))
                }
                if isFlushScheduled {
                    isFlushScheduled = false
                    return .cancelScheduledFlush
                }
                return .none
            }
        } else if x != 0 || y != 0 {
            suppressMomentum = false
            // Direction reversal cancels opposite-sign buffered delta immediately.
            if bufferedY * y < 0 { bufferedY = 0 }
            if bufferedX * x < 0 { bufferedX = 0 }
        }

        guard x != 0 || y != 0 else { return .none }

        bufferedX = clamp(bufferedX + x, limit: maxBurstPoints)
        bufferedY = clamp(bufferedY + y, limit: maxBurstPoints)
        bufferedIsMomentum = isMomentum

        let elapsed = now - lastFlushUptime
        if elapsed >= coalesceInterval {
            return .flushNow(drain(at: now))
        }

        if !isFlushScheduled {
            isFlushScheduled = true
            return .scheduleFlush(after: max(0.001, coalesceInterval - elapsed))
        }
        return .none
    }

    mutating func flushScheduled(now: TimeInterval) -> Output? {
        isFlushScheduled = false
        guard hasBufferedScroll else { return nil }
        return drain(at: now)
    }

    private mutating func drain(at now: TimeInterval) -> Output {
        let output = Output(x: bufferedX, y: bufferedY, isMomentum: bufferedIsMomentum)
        bufferedX = 0
        bufferedY = 0
        bufferedIsMomentum = false
        isFlushScheduled = false
        lastFlushUptime = now
        return output
    }

    private func clamp(_ value: Double, limit: Double) -> Double {
        min(max(value, -limit), limit)
    }
}
