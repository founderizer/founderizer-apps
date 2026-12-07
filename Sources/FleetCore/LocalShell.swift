#if os(macOS)
import Foundation

/// One program on this Mac, its whole output and its status.
///
/// The install of a machine of a fleet runs `ssh` here, and the installer on an always-on Mac runs the join line
/// and `verify` there. Both need the same three things: the input written beside the read and then closed (which is how
/// a Tailscale key reaches a machine without ever standing in an argument, without deadlocking full pipes), output that
/// is bounded, and a program that is stopped when it takes too long.
public enum LocalShell {
    /// The most output that an answer keeps whole, unless a run asks for more. More output than this gives a cut
    /// answer, which keeps the first half and the last half, so that the last lines, where a program prints its result,
    /// stay.
    public static let outputLimit = 1_048_576
    /// The limit of a read whose correct output can pass `outputLimit`: `tailscale status --json` on a tailnet of some
    /// hundreds of devices (about 2 KB each).
    public static let largeOutputLimit = 8 * 1_048_576

    public struct Answer: Sendable, Equatable {
        public let status: Int32
        public let output: String
        /// **The output is not whole**: the read did not reach the end of the pipe in its wait after the program ended
        /// (a descendant of the program still holds the pipe, or the read failed), or the program printed more than
        /// the run's limit, and the answer keeps only its first and its last half. An empty output is then not "the
        /// program printed nothing", and such an answer is never `ok` (30 November 2026: a read that never ran gave
        /// status 0 and "", which callers took for "nothing found").
        public let cut: Bool
        /// **This Mac ended the program at the run's limit** (SIGTERM, and SIGKILL 5 s later). The status is then the
        /// program's answer to the signal, which can be 0, and the output can stop anywhere: such an answer is never
        /// `ok`.
        public let killed: Bool
        public var ok: Bool { status == 0 && !cut && !killed }
        /// The output as lines, with the empty ones left out.
        public var lines: [String] {
            output.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }

        init(status: Int32, output: String, cut: Bool = false, killed: Bool = false) {
            self.status = status
            self.output = output
            self.cut = cut
            self.killed = killed
        }
    }

    public enum Failure: LocalizedError, Equatable, Sendable {
        case cannotStart(String)
        public var errorDescription: String? {
            switch self { case .cannotStart(let says): return says }
        }
    }

    /// **One run.** `limit`: the most output that the answer keeps (`outputLimit`); more output than the limit gives a
    /// cut answer. When `stopsOnCancel` is true, cancelling the awaiting task stops the program (SIGTERM, and SIGKILL
    /// five seconds later) and throws `CancellationError`, and an already-cancelled task starts nothing. When false
    /// (the default, for root steps and gates that must finish once started), cancellation lets the run complete up to
    /// `timeout`.
    public static func run(_ executable: String, _ arguments: [String], stdin: Data? = nil,
                           timeout: Double = 600, limit: Int = outputLimit,
                           stopsOnCancel: Bool = false) async throws -> Answer {
        let child = Child()
        // A thread of its own, never a shared pool: the run waits for its program as long as `timeout`, and a pool that
        // is full (30 November 2026: with the display off, each thread of the global pool stood in AppKit's
        // animations) held back the start of the run, and the read of its output, for as long.
        let start: @Sendable () async throws -> Answer = {
            try await withCheckedThrowingContinuation { continuation in
                let thread = Thread {
                    do {
                        continuation.resume(returning: try blocking(executable, arguments, stdin: stdin,
                                                                    timeout: timeout, limit: limit, child: child))
                    } catch { continuation.resume(throwing: error) }
                }
                thread.name = "LocalShell run"
                thread.start()
            }
        }
        guard stopsOnCancel else { return try await start() }
        return try await withTaskCancellationHandler {
            try await start()
        } onCancel: {
            child.stop(.cancelled)
        }
    }

    /// One shell program, with the Homebrew folders in PATH: a Mac's own Python, git and tmux are there, and a
    /// non-interactive session does not have them otherwise.
    public static func sh(_ program: String, stdin: Data? = nil, timeout: Double = 600,
                          limit: Int = outputLimit, stopsOnCancel: Bool = false) async throws -> Answer {
        try await run("/bin/sh", ["-c", "PATH=/opt/homebrew/bin:/usr/local/bin:$PATH; export PATH; " + program],
                      stdin: stdin, timeout: timeout, limit: limit, stopsOnCancel: stopsOnCancel)
    }

    private static func blocking(_ executable: String, _ arguments: [String], stdin: Data?,
                                 timeout: Double, limit: Int, child: Child) throws -> Answer {
        let process = Process(), output = Pipe(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        process.standardInput = stdin == nil ? FileHandle.nullDevice : input
        var environment = ProcessInfo.processInfo.environment
        environment["SSH_ASKPASS"] = "/usr/bin/false"      // nothing asks the owner for a password, ever
        environment["DISPLAY"] = nil
        process.environment = environment
        process.terminationHandler = { _ in child.exited() }
        do {
            guard try child.start(process) else { throw CancellationError() }
        } catch let error as CancellationError {
            throw error
        } catch {
            throw Failure.cannotStart(String(l10n: "This Mac could not start \(executable): \(error.localizedDescription)"))
        }
        // The read starts before the input is written, and the input is written beside it, inside the limit: a program
        // that prints while it reads its input (cat) filled its output's pipe and waited, while this thread waited on
        // its input's, for ever; and a program that read none of a large input held the run past its limit.
        let reading = Reading(output.fileHandleForReading, limit: limit,
                              input: stdin == nil ? nil : input.fileHandleForWriting, writing: stdin ?? Data())
        let reader = Thread { reading.run() }
        reader.name = "LocalShell output"
        reader.start()
        let deadline = Date().addingTimeInterval(timeout)
        while !child.isEnded && child.stopReason == nil && process.isRunning {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 {
                child.stop(.timedOut)
                break
            }
            _ = child.wake.wait(wallTimeout: .now() + min(1, left))
        }
        if child.stopReason != nil {
            if !ended(process, child.ended, by: Date().addingTimeInterval(5)) {
                child.killIfStopping()
            }
        }
        process.waitUntilExit()
        child.reaped()
        let read = reading.answer(within: child.cancelled ? 0 : 5)
        if child.cancelled { throw CancellationError() }
        return Answer(status: process.terminationStatus, output: read.output, cut: !read.whole, killed: child.timedOut)
    }

    /// **The one program of a run, as one closed state**: not started, running, stopping (for its time limit or a
    /// cancel), or ended, with the reason of a stop. A SIGKILL goes only to the very program that still stops: once it
    /// ended, its number can be another process's.
    private final class Child: @unchecked Sendable {
        enum Stop: Equatable { case timedOut, cancelled }

        private enum Phase {
            case ready
            case cancelledBeforeStart
            case running(Process)
            case stopping(Process, Stop)
            case ended(Stop?)
        }

        private let lock = NSLock()
        private var phase: Phase = .ready
        /// Signalled once, when the program ended.
        let ended = DispatchSemaphore(value: 0)
        /// Signalled when the program ended or a stop was asked, to wake the run's wait.
        let wake = DispatchSemaphore(value: 0)

        /// Starts the program, unless a cancel came first: then false, and nothing starts.
        func start(_ process: Process) throws -> Bool {
            try lock.withLock {
                guard case .ready = phase else { return false }
                do { try process.run() } catch {
                    phase = .ended(nil)
                    throw error
                }
                phase = .running(process)
                return true
            }
        }

        func stop(_ reason: Stop) {
            let (process, shouldWake): (Process?, Bool) = lock.withLock {
                switch phase {
                case .ready:
                    phase = reason == .cancelled ? .cancelledBeforeStart : phase
                    return (nil, reason == .cancelled)
                case .running(let process):
                    phase = .stopping(process, reason)
                    return (process, true)
                case .stopping(let process, _) where reason == .cancelled:
                    phase = .stopping(process, .cancelled)      // a cancel after the time limit is a cancel
                    return (nil, false)
                case .stopping, .cancelledBeforeStart, .ended:
                    return (nil, false)
                }
            }
            if let process { process.terminate() }
            if shouldWake { wake.signal() }
        }

        /// Sends SIGKILL only if the very program that entered `.stopping` is still running: once it ended, its pid
        /// could belong to another process.
        func killIfStopping() {
            lock.withLock {
                guard case .stopping(let process, _) = phase, process.isRunning else { return }
                kill(process.processIdentifier, SIGKILL)
            }
        }

        /// The program ended (its termination handler): the run's wait wakes, once.
        func exited() {
            if end() {
                ended.signal()
                wake.signal()
            }
        }

        /// `waitUntilExit` came back: the program was reaped, whether or not its termination handler ran yet, so no
        /// later SIGKILL can reach its number.
        func reaped() { _ = end() }

        /// Running or stopping becomes ended, keeping the reason of a stop. true only for the call that ended it.
        private func end() -> Bool {
            lock.withLock {
                switch phase {
                case .running: phase = .ended(nil); return true
                case .stopping(_, let reason): phase = .ended(reason); return true
                case .ready, .cancelledBeforeStart, .ended: return false
                }
            }
        }

        var isEnded: Bool {
            lock.withLock {
                if case .ended = phase { return true }
                return false
            }
        }

        var stopReason: Stop? {
            lock.withLock {
                switch phase {
                case .stopping(_, let reason): reason
                case .ended(let reason): reason
                case .cancelledBeforeStart: .cancelled
                case .ready, .running: nil
                }
            }
        }

        var cancelled: Bool { stopReason == .cancelled }
        var timedOut: Bool { stopReason == .timedOut }
    }

    /// Whether the program ended before `deadline`, which is wall-clock time (a Mac that sleeps does not move it). The
    /// wait wakes at the program's end, and once a second to look at `isRunning`, in case that notice comes late.
    private static func ended(_ child: Process, _ exited: DispatchSemaphore, by deadline: Date) -> Bool {
        while child.isRunning {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { return false }
            if exited.wait(wallTimeout: .now() + min(1, left)) == .success { return true }
        }
        return true
    }

    /// **The input and the output of one program, on a thread of its own** (never a shared pool, which can be full).
    /// It writes the input, if there is one, and reads the output at the same time, so a program that prints while it
    /// reads never waits on this Mac. The output is bounded, so a program that prints without end cannot fill this
    /// Mac's memory: the first and the last half of the limit stay, and the answer is cut when more came. The thread
    /// sleeps in `poll` until a pipe or the run's answer wakes it, and it ends at the answer: a descendant that holds a
    /// pipe for ever does not hold this thread too.
    final class Reading: @unchecked Sendable {
        private let output: FileHandle
        private let input: FileHandle?
        private let given: Data
        /// The most bytes of the start, and of the end, that a cut answer keeps: together the limit, also an odd one.
        private let headSize: Int, tailSize: Int
        private let wake = Pipe()
        private let outputEnded = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var head = Data()
        private var tail = Data()
        private var capped = false
        private var reachedEnd = false

        /// `input`: the write end of the program's input, which gets `writing` and is then closed.
        init(_ output: FileHandle, limit: Int = LocalShell.outputLimit, input: FileHandle? = nil,
             writing: Data = Data()) {
            self.output = output
            self.input = input
            self.given = writing
            let size = max(1, limit)
            self.headSize = size - size / 2
            self.tailSize = size / 2
        }

        func run() {
            let out = output.fileDescriptor, stop = wake.fileHandleForReading.fileDescriptor
            var reading = true, writing = input != nil, sent = 0
            if let input {
                // A program that ends before it has read all of its input closes the pipe: the write then fails with
                // EPIPE and raises no SIGPIPE, which stopped the whole app (7 November 2026: a server went down for its
                // reboot while the door round gave it the door's bundle).
                _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
                _ = fcntl(input.fileDescriptor, F_SETFL, fcntl(input.fileDescriptor, F_GETFL) | O_NONBLOCK)
                if given.isEmpty { writing = false; try? input.close() }
            }
            defer {
                if writing { try? input?.close() }
                if reading { outputEnded.signal() }
            }
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while reading || writing {
                var looks = [pollfd(fd: stop, events: Int16(POLLIN), revents: 0),
                             pollfd(fd: reading ? out : -1, events: Int16(POLLIN), revents: 0),
                             pollfd(fd: writing ? input?.fileDescriptor ?? -1 : -1, events: Int16(POLLOUT), revents: 0)]
                if poll(&looks, 3, -1) < 0 {
                    if errno == EINTR { continue }
                    return                          // a poll that failed: the output is not whole
                }
                if looks[0].revents != 0 { return }    // the run has taken its answer
                if looks[1].revents != 0 {
                    let count = Darwin.read(out, &buffer, 65_536)
                    if count > 0 {
                        keep(buffer[0..<count])
                    } else if count == 0 || errno != EINTR {
                        if count == 0 { lock.withLock { reachedEnd = true } }
                        reading = false
                        outputEnded.signal()
                    }
                }
                if writing, looks[2].revents != 0, let input {
                    let count = given.withUnsafeBytes { bytes in
                        Darwin.write(input.fileDescriptor, bytes.baseAddress! + sent, min(65_536, bytes.count - sent))
                    }
                    if count > 0 { sent += count }
                    // all of it, or a program that takes no more (EPIPE): the program reads the end of its input
                    if sent == given.count || (count < 0 && errno != EINTR && errno != EAGAIN) {
                        writing = false
                        try? input.close()
                    }
                }
            }
        }

        /// The first `headSize` bytes and the last `tailSize`: a program prints its result at its end.
        private func keep(_ piece: ArraySlice<UInt8>) {
            lock.withLock {
                let first = min(piece.count, max(0, headSize - head.count))
                head.append(contentsOf: piece.prefix(first))
                guard first < piece.count else { return }
                tail.append(contentsOf: piece.dropFirst(first))
                if tail.count > 2 * tailSize {
                    tail = Data(tail.suffix(tailSize))
                    capped = true
                }
            }
        }

        /// What the read has after at most `seconds` more, and whether that is the whole output: the read reached the
        /// end of the pipe, and nothing was dropped. From here on the read takes nothing more, and its thread ends.
        func answer(within seconds: Double) -> (output: String, whole: Bool) {
            _ = outputEnded.wait(timeout: .now() + seconds)
            let (kept, whole): (Data, Bool) = lock.withLock {
                let dropped = capped || tail.count > tailSize
                // A cut cuts no character in two, which the text shows as U+FFFD, the sign of a byte that is not text.
                var all = dropped ? Self.withoutASplitEnd(head) : head
                if dropped { all.append(0x0A) }     // the line that was cut in two does not join its other end
                all.append(dropped ? Self.withoutASplitStart(Data(tail.suffix(tailSize))) : tail)
                return (all, reachedEnd && !dropped)
            }
            var one: UInt8 = 1
            while Darwin.write(wake.fileHandleForWriting.fileDescriptor, &one, 1) < 0, errno == EINTR {}
            return (String(decoding: kept, as: UTF8.self), whole)
        }

        /// `bytes` without a last character that the cut split: in UTF-8 a character's first byte says how many bytes
        /// it has (1 to 4), and each byte after the first is 10xxxxxx.
        private static func withoutASplitEnd(_ bytes: Data) -> Data {
            var start = bytes.endIndex
            while start > bytes.startIndex, bytes.endIndex - start < 3, bytes[start - 1] & 0xC0 == 0x80 { start -= 1 }
            guard start > bytes.startIndex else { return bytes }
            let lead = bytes[start - 1]
            let size = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
            return bytes.endIndex - (start - 1) < size ? Data(bytes[..<(start - 1)]) : bytes
        }

        /// `bytes` without the last bytes (10xxxxxx) of a first character that the cut split.
        private static func withoutASplitStart(_ bytes: Data) -> Data {
            var start = bytes.startIndex
            while start < bytes.endIndex, start - bytes.startIndex < 3, bytes[start] & 0xC0 == 0x80 { start += 1 }
            return Data(bytes[start...])
        }
    }
}
#endif
