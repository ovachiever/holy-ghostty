import Darwin

struct HolyKernelProcessIncarnation: Equatable, Sendable {
    let pid: Int32
    let startSeconds: UInt64
    let startMicroseconds: UInt64

    static func currentIncarnation(of pid: Int32) -> Self? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard Darwin.proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return .init(pid: pid, startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
    }
}

/// A socket path can move while its original server and workers remain alive.
/// Keep the original kernel incarnation until it exits or the socket returns.
struct HolyLocalTmuxServerIncarnationTracker {
    enum Observation: Equatable {
        case authoritative
        case shadowed(liveServerPID: Int32, observedServerPID: Int32?)

        func warning(socketName: String?) -> String? {
            guard case let .shadowed(liveServerPID, _) = self else { return nil }
            return "This Mac (\(socketName ?? "default")): tmux socket is shadowed while server PID \(liveServerPID) is still running; existing sessions preserved."
        }
    }

    private var tracked: [String: HolyKernelProcessIncarnation] = [:]
    private let probe: (Int32) -> HolyKernelProcessIncarnation?

    init(probe: @escaping (Int32) -> HolyKernelProcessIncarnation? = HolyKernelProcessIncarnation.currentIncarnation) {
        self.probe = probe
    }

    mutating func observe(socketName: String?, observedPID: Int32?) -> Observation {
        let scope = socketName ?? "default"
        let current = observedPID.flatMap(probe)
        if let previous = tracked[scope] {
            let previousIsAlive = observedPID == previous.pid ? current == previous : probe(previous.pid) == previous
            if previousIsAlive, observedPID != previous.pid {
                return .shadowed(liveServerPID: previous.pid, observedServerPID: observedPID)
            }
        }
        tracked[scope] = current
        return .authoritative
    }
}
