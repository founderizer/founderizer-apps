#if os(macOS)
import Foundation
import Testing
@testable import FleetCore

/// One program on this Mac, with its input on standard input (`LocalShell`).
struct LocalShellTests {
    /// 7 November 2026: the door round gave a server the door's bundle on standard input while that server went down
    /// for its reboot. The write to the closed pipe raised SIGPIPE, and the whole app stopped. A program that ends
    /// before it reads its input now gives its answer, and this process goes on.
    @Test func aProgramThatReadsNoneOfItsInputStopsNothingHere() async throws {
        let answer = try await LocalShell.run("/bin/sh", ["-c", "echo early; exit 3"], stdin: Data(count: 4_000_000),
                                              timeout: 30)
        #expect(answer.status == 3)
        #expect(answer.lines == ["early"])
    }

    /// **A read that did not reach the end of the output is cut, and never ok** (the audit of 30 November 2026). The
    /// program ends with status 0 while a descendant still holds its output, so the read stops after its wait with what
    /// it has. Bugs: such an answer is `ok` with a part of the output or none, which a caller reads as "the program
    /// printed nothing" or "nothing found"; or the part that came is dropped.
    @Test func aProgramWhoseDescendantHoldsItsOutputGivesACutAnswer() async throws {
        let answer = try await LocalShell.run("/bin/sh", ["-c", #"echo begun; sleep 12 & echo "held $!"; exit 0"#],
                                              timeout: 30)
        // the descendant, which would end by itself 12 s after the start
        if let held = answer.lines.last.flatMap({ $0.hasPrefix("held ") ? Int32($0.dropFirst(5)) : nil }), held > 1 {
            kill(held, SIGTERM)
        }
        #expect(answer.status == 0)
        #expect(answer.cut)
        #expect(!answer.ok)
        #expect(answer.lines.first == "begun")
    }

    /// **A program that ends gives its whole output, not cut, and ok**: more than a pipe holds (64 KiB), so the read
    /// runs while the program runs, after a pause in the output. Bugs: the read stops at its first piece or at a pause,
    /// or a whole read is marked cut, which turns every caller's `ok` false.
    @Test func aProgramThatEndsGivesItsWholeOutput() async throws {
        let program = "echo first; sleep 0.5; /usr/bin/yes example | /usr/bin/head -n 40000"
        let answer = try await LocalShell.run("/bin/sh", ["-c", program], timeout: 20)
        #expect(answer.status == 0)
        #expect(!answer.cut)
        #expect(answer.ok)
        #expect(answer.lines.first == "first")
        #expect(answer.lines.count == 40_001 && answer.lines.dropFirst().allSatisfy { $0 == "example" })
    }

    /// **More output than the run's limit is cut, and keeps its last lines** (the readers of 1 December 2026): a
    /// program prints its result at its end (the door's install ends with its `host-key:` line), and the old limit kept
    /// the first megabyte alone and called it whole. Bugs: a capped read that reads as whole, so that a part reads as
    /// the complete list; or a limit that drops the end.
    @Test func moreOutputThanTheLimitIsCutAndKeepsItsLastLine() async throws {
        let program = "/usr/bin/yes x | /usr/bin/head -c 1100000; echo END"
        let answer = try await LocalShell.run("/bin/sh", ["-c", program], timeout: 20)
        #expect(answer.status == 0)
        #expect(answer.cut)
        #expect(!answer.ok)
        #expect(answer.lines.first == "x" && answer.lines.last == "END")
        #expect(answer.output.utf8.count <= LocalShell.outputLimit + 1)
    }

    /// **The limit that a run asks for is the most output that it keeps whole** (the reader of 3 December 2026): the
    /// four reads of `tailscale status --json` ask for `largeOutputLimit`, because a large tailnet prints more than the
    /// default. Bugs: a step from `sh` to the read drops the limit, so that the default cuts such a read again; or an
    /// odd limit keeps one byte less than it says.
    @Test func theLimitThatARunAsksForIsTheMostOutputItKeepsWhole() async throws {
        let program = "/usr/bin/yes x | /usr/bin/head -c 3001"
        let small = try await LocalShell.sh(program, timeout: 20, limit: 2000)
        #expect(small.cut && !small.ok)
        #expect(small.output.utf8.count <= 2001)
        let exact = try await LocalShell.sh(program, timeout: 20, limit: 3001)
        #expect(!exact.cut && exact.ok)
        #expect(exact.output.utf8.count == 3001)
    }

    /// **A cut answer cuts no character in two** (the reader of 3 December 2026): its first part ends, and its last
    /// part starts, at the edge of a whole UTF-8 character. Bug: a cut inside a character, which the text shows as
    /// U+FFFD, the sign of a byte that is not text, and which makes the output longer than the limit.
    @Test func aCutAnswerCutsNoCharacterInTwo() async throws {
        let sign = try #require(Unicode.Scalar(UInt32(0x20AC)))      // the euro sign: three bytes in UTF-8
        let euro = String(Character(sign))
        // 3003 bytes in lines of the sign and "\n" (4 bytes). With a limit of 2002, the first 1001 bytes end in the
        // first byte of a sign, and the last 1001 start in the third byte of one.
        let answer = try await LocalShell.sh("/usr/bin/yes \(euro) | /usr/bin/head -c 3003", timeout: 20, limit: 2002)
        #expect(answer.cut)
        #expect(!answer.output.unicodeScalars.contains { $0.value == 0xFFFD })
        #expect(answer.output.utf8.count <= 2003)
        #expect(answer.lines.first == euro && answer.lines.last == euro)
    }

    /// **A program that this Mac ended at the run's limit is never ok**, also when it exits 0 at the signal: its output
    /// can stop anywhere (the readers of 1 December 2026). Bugs: `ok` reads the status alone; the run does not end the
    /// program at its limit; or a killed answer gets a line that the program did not print, which callers show as the
    /// program's own last line. The program ends by itself after about 15 s, so the second bug fails this test and
    /// holds no test run.
    @Test func aProgramEndedAtTheLimitIsNeverOk() async throws {
        // `exec 2>/dev/null`: the shell writes `Terminated: 15` to its own standard error when the signal also ends its
        // `sleep` (`Process.terminate()` probably signals the program's subtasks too), and `part` still goes to the
        // pipe.
        let program = #"trap 'exit 0' TERM; echo part; exec 2>/dev/null; "#
            + #"i=0; while [ "$i" -lt 150 ]; do sleep 0.1; i=$((i+1)); done"#
        let started = Date()
        let answer = try await LocalShell.run("/bin/sh", ["-c", program], timeout: 1)
        #expect(answer.status == 0)
        #expect(answer.killed)
        #expect(!answer.ok)
        #expect(answer.lines == ["part"])
        #expect(Date().timeIntervalSince(started) < 10, "the limit of 1 s ends the program")
        // A program that ignores SIGTERM ends by SIGKILL 5 s later (`Child`; Door's read of T06 on main): `exec` keeps
        // the ignored signal. Bug: no SIGKILL, and the run waits the 30 s of `sleep`, which `within` does not wait for.
        let stubborn = Date()
        let ignored = await Self.within(seconds: 15) {
            try await LocalShell.run("/bin/sh", ["-c", "trap '' TERM; exec /bin/sleep 30"], timeout: 1)
        }
        #expect(ignored?.killed == true && ignored?.ok == false)
        #expect(Date().timeIntervalSince(stubborn) < 12, "SIGKILL 5 s after SIGTERM ends a program that ignores it")
    }

    /// **The input is written beside the read, inside the run's limit** (the readers of 1 December 2026). `cat` prints
    /// while it reads: an input written before the read filled both pipes, and the run never ended. A program that
    /// reads none of a large input held the run until it ended by itself, past the limit. Bug: the input written
    /// first, on the run's own thread. Each run is bounded here, so such a bug fails this test and holds no test run.
    @Test func theInputIsWrittenBesideTheReadAndInsideTheLimit() async throws {
        let input = Data(repeating: UInt8(ascii: "a"), count: 600_000)
        let echoed = await Self.within(seconds: 15) {
            try await LocalShell.run("/bin/cat", [], stdin: input, timeout: 20)
        }
        #expect(echoed?.ok == true && echoed?.output.utf8.count == 600_000)
        let started = Date()
        let held = await Self.within(seconds: 15) {
            try await LocalShell.run("/bin/sleep", ["30"], stdin: Data(count: 1_000_000), timeout: 1)
        }
        #expect(held?.killed == true && held?.ok == false)
        #expect(Date().timeIntervalSince(started) < 10, "the limit of 1 s ends the run, and SIGTERM ends sleep")
    }

    /// **Cancel stops a program only when the caller asks for it (`stopsOnCancel`).** Bug: either a cancellable wait
    /// ran for its whole 600 s limit after its task left, or a root step was cut halfway by a task cancel.
    @Test(.timeLimit(.minutes(1))) func aCancelStopsTheProgram() async throws {
        let started = ContinuousClock.now
        let run = Task { try await LocalShell.run("/bin/sleep", ["30"], timeout: 60, stopsOnCancel: true) }
        try await Task.sleep(for: .milliseconds(300))
        run.cancel()
        await #expect(throws: CancellationError.self) { _ = try await run.value }
        #expect(ContinuousClock.now - started < .seconds(10))

        // With default `stopsOnCancel: false`, a started program finishes and returns its answer.
        let finish = Task { try await LocalShell.run("/bin/sh", ["-c", "sleep 0.2; echo finished"], timeout: 10) }
        try await Task.sleep(for: .milliseconds(50))
        finish.cancel()
        let answer = try await finish.value
        #expect(answer.ok && answer.lines == ["finished"])
    }

    /// **The answer comes within its wait, and the read ends soon after it**, also while a descendant of the program
    /// holds the output's pipe for ever: no thread of this Mac waits on it for ever (the readers of 1 December 2026).
    /// Bugs: a read that blocks until the end of the pipe, an answer that does not wake it, or an answer that waits for
    /// the end of the pipe with no limit. The answer is taken on a thread of the test, so each bug fails this test and
    /// holds no test run.
    @Test func theReadEndsSoonAfterTheAnswer() throws {
        let pipe = Pipe()
        let reading = LocalShell.Reading(pipe.fileHandleForReading)
        let returned = DispatchSemaphore(value: 0), answered = DispatchSemaphore(value: 0)
        let whole = Kept<Bool>()
        Thread { reading.run(); returned.signal() }.start()
        try pipe.fileHandleForWriting.write(contentsOf: Data("part\n".utf8))
        Thread { whole.put(reading.answer(within: 0.2).whole); answered.signal() }.start()
        let inTime = answered.wait(timeout: .now() + 2) == .success
        let ended = returned.wait(timeout: .now() + 1) == .success
        try pipe.fileHandleForWriting.close()       // a read or an answer that did not end ends here: no thread stays
        #expect(inTime, "the answer did not come within its wait")
        #expect(whole.value == false)
        #expect(ended, "the read did not end at the answer")
    }

    /// **The run and the read of its output take no thread of a shared pool** (30 November 2026: with the display
    /// off, each thread of the global pool stood in AppKit's animations, the read never ran, and the answer was
    /// status 0 with ""). Bug: a later change puts the read, or the run's wait, back on a pool: a dispatch queue or
    /// source, a `Task` (`Task(priority:)`, `Task {`, `Task.detached`, `async let`, a task group), a
    /// `readabilityHandler`, a read `InBackgroundAndNotify` or an `OperationQueue`. Only a `DispatchSemaphore` of
    /// Dispatch is there.
    @Test func theRunAndItsReadTakeNoSharedPool() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FleetCore/LocalShell.swift")
        let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        #expect(code.contains("Thread {"), "\(file.path) is not LocalShell's code")
        let dispatch = code.matches(of: try Regex(#"Dispatch[A-Za-z]*"#)).map { String(code[$0.range]) }
        #expect(dispatch.allSatisfy { $0 == "DispatchSemaphore" }, "LocalShell.swift names \(dispatch)")
        for pool in [#"\.global\("#, #"(^|[^A-Za-z0-9_])Task([^A-Za-z0-9_]|$)"#, #"async\s+let"#, "TaskGroup",
                     "readabilityHandler", "InBackground", "OperationQueue", "concurrentPerform"] {
            let rule = try Regex(pool)
            #expect(!code.contains(rule), "LocalShell.swift takes a shared pool: \(pool)")
        }
    }

    /// The answer of `work`, or nil when it did not come within `seconds`.
    private static func within(seconds: Double, _ work: @escaping @Sendable () async throws -> LocalShell.Answer)
        async -> LocalShell.Answer? {
        let box = Kept<LocalShell.Answer>()
        Task { box.put(try? await work()) }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let answer = box.value { return answer }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    /// One value that another thread puts, behind a lock.
    private final class Kept<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: Value?
        func put(_ value: Value?) { lock.withLock { kept = value } }
        var value: Value? { lock.withLock { kept } }
    }
}
#endif
