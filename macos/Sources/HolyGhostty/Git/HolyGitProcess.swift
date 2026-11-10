import Darwin
import Foundation

/// A local Git read owns only its newly launched child. Both pipes drain
/// while it runs; cancellation and the same 30 s budget used by remote Git
/// reads release the caller even if a descendant keeps a pipe open.
final class HolyGitProcess: @unchecked Sendable {
    enum Failure: Error { case cancelled, timedOut, readFailed(Int32) }

    private let queue = DispatchQueue(label: "org.holyghostty.git-read", qos: .utility)
    private let process = Process()
    private let stdout = Pipe()
    private let stderr = Pipe()
    private var sources: [DispatchSourceRead] = []
    private var output = [Data(), Data()]
    private var eof: Set<Int> = []
    private var exitCode: Int32?
    private var continuation: CheckedContinuation<HolyGitCommandResult, Error>?
    private var cancelled = false
    private var finished = false
    private var deadline: DispatchWorkItem?

    static func run(executable: String = "/usr/bin/git", arguments: [String],
                    timeout: TimeInterval = 30) async throws -> HolyGitCommandResult {
        let invocation = HolyGitProcess()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                invocation.queue.async {
                    invocation.start(executable: executable, arguments: arguments,
                                     timeout: timeout, continuation: continuation)
                }
            }
        } onCancel: {
            invocation.queue.async {
                invocation.cancelled = true
                if invocation.continuation != nil { invocation.fail(Failure.cancelled) }
            }
        }
    }

    private func start(executable: String, arguments: [String], timeout: TimeInterval,
                       continuation: CheckedContinuation<HolyGitCommandResult, Error>) {
        self.continuation = continuation
        guard !cancelled else { fail(Failure.cancelled); return }
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        process.terminationHandler = { [self] child in
            queue.async { self.exitCode = child.terminationStatus; self.completeIfDrained() }
        }
        do { try process.run() } catch { fail(error); return }
        for (index, pipe) in [stdout, stderr].enumerated() {
            let fd = pipe.fileHandleForReading.fileDescriptor
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [self] in drain(fd, index: index) }
            source.setCancelHandler { try? pipe.fileHandleForReading.close() }
            sources.append(source)
            source.resume()
        }
        let deadline = DispatchWorkItem { [self] in fail(Failure.timedOut) }
        self.deadline = deadline
        queue.asyncAfter(deadline: .now() + timeout, execute: deadline)
    }

    private func drain(_ fd: Int32, index: Int) {
        guard !finished else { return }
        var bytes = [UInt8](repeating: 0, count: 65_536)
        // Yield between chunks so cancellation cannot starve behind output.
        for _ in 0..<4 {
            let count = read(fd, &bytes, bytes.count)
            if count > 0 { output[index].append(contentsOf: bytes.prefix(count)); continue }
            if count == 0 {
                eof.insert(index)
                sources[index].cancel()
                completeIfDrained()
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                fail(Failure.readFailed(errno))
            }
            return
        }
    }

    private func completeIfDrained() {
        guard !finished, let exitCode, eof.count == 2 else { return }
        complete(.success(.init(stdout: String(decoding: output[0], as: UTF8.self),
                               stderr: String(decoding: output[1], as: UTF8.self), exitCode: exitCode)))
    }

    private func fail(_ error: Error) {
        guard !finished else { return }
        if process.isRunning {
            process.terminate()
            // This Process is the child this invocation created, never an
            // existing Git, tmux server, session, or terminal process.
            queue.asyncAfter(deadline: .now() + 0.25) { [process] in
                if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            }
        }
        complete(.failure(error))
    }

    private func complete(_ result: Result<HolyGitCommandResult, Error>) {
        guard !finished else { return }
        finished = true
        deadline?.cancel()
        deadline = nil
        sources.forEach { $0.setEventHandler(handler: nil); $0.cancel() }
        if sources.isEmpty {
            try? stdout.fileHandleForReading.close()
            try? stderr.fileHandleForReading.close()
        }
        process.terminationHandler = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
