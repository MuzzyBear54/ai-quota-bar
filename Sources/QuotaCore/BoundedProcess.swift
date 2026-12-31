import Darwin
import Foundation

/// Runs a prepared `Process` to its end or to a time limit. Both pipes are
/// read while it runs: a child that writes more than a pipe holds (64 KB)
/// would otherwise wait for a reader until the time limit.
public enum BoundedProcess {
    public struct Result: Sendable {
        public let stdout: Data
        public let stderr: Data
        public let status: Int32
        public let timedOut: Bool
    }

    /// Collects one pipe until its end, its limit or `stop()`.
    private final class Reader: @unchecked Sendable {
        private static let limit = 4 * 1024 * 1024
        private let lock = NSLock()
        private let handle: FileHandle
        private let ended: DispatchGroup
        private var data = Data()
        private var isOpen = true

        init(_ pipe: Pipe, ended: DispatchGroup) {
            handle = pipe.fileHandleForReading
            self.ended = ended
            ended.enter()
        }

        func start() {
            handle.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                self?.receive(chunk)
            }
        }

        private func receive(_ chunk: Data) {
            lock.lock()
            defer { lock.unlock() }
            guard isOpen else { return }
            data.append(chunk)
            if chunk.isEmpty || data.count > Self.limit { finish() }
        }

        /// With the lock held.
        private func finish() {
            isOpen = false
            handle.readabilityHandler = nil
            ended.leave()
        }

        /// What has arrived. Nothing is read after this.
        func stop() -> Data {
            lock.lock()
            defer { lock.unlock() }
            if isOpen { finish() }
            return data
        }
    }

    /// Throws only when the process cannot be started.
    public static func run(_ process: Process, timeout: TimeInterval) throws -> Result {
        let outPipe = Pipe(), errPipe = Pipe()
        let ended = DispatchGroup()
        let out = Reader(outPipe, ended: ended), err = Reader(errPipe, ended: ended)
        let exited = DispatchSemaphore(value: 0)
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            _ = out.stop()
            _ = err.stop()
            throw error
        }
        out.start()
        err.start()

        let timedOut = exited.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 0.5) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        // A grandchild may keep the pipe open; what has arrived is enough.
        _ = ended.wait(timeout: .now() + 1)
        return Result(stdout: out.stop(), stderr: err.stop(), status: process.terminationStatus, timedOut: timedOut)
    }
}
