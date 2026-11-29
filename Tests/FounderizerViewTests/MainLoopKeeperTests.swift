import AppKit
import Testing

/// **A stop of the main run loop that comes between two bodies ends no test process** (`ViewHost.keepTheMainLoop`).
/// The bug that this catches: AppKit stops the main run loop (CFRunLoopStop) after the window server's events and
/// after a posted event. A test process never runs `NSApp.run()`, so the outermost run of its main run loop is Swift's
/// main executor; a stop that came while no body waited ended that run, and Swift ended the process: exit 0, half of
/// the view group's tests not run, and no end line (each run of the group of 27 and 28 November 2026 after 21:00 UTC,
/// after 6 to 98 s, so that no ship of the app's views could pass). Here a body makes such a stop come after its own
/// end, and the test waits outside every body until it came: no wait of a body can take it. Then a second body must
/// still come. Without the keeper, the process ends before it, and ViewHost's end on the main thread says so and
/// fails the run.
@Suite(.timeLimit(.minutes(10))) struct MainLoopKeeperTests {
    /// Whether the stop came: set on the main thread, read on the test's own.
    private final class Came: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var done: Bool { lock.withLock { value } }
    }

    /// **The end of a run is judged by the code that called exit, on any thread** (`ViewHost.endFails`). The bugs that
    /// this catches: a judge by the thread, which fails each good run once Swift Testing ends its runs on the main
    /// thread (its entry point became `nonisolated(nonsending)` on 6 November 2026), and a judge that lets the end of
    /// Swift's main executor pass. The images are those of two exits of runs of the view group of 28 November 2026,
    /// innermost first, and the shape of an end of the app (AppKit's `terminate`).
    @Test func anEndIsJudgedByItsCallerAndNotByItsThread() {
        let swiftTesting = ["FounderizerViewTests", "FounderizerViewTests", "libsystem_c.dylib", "libsystem_c.dylib",
                            "Testing", "FounderizerViewTests", "FounderizerViewTests", "FounderizerViewTests",
                            "FounderizerViewTests", "FounderizerViewTests", "libswift_Concurrency.dylib"]
        let executor = ["FounderizerViewTests", "FounderizerViewTests", "libsystem_c.dylib", "libsystem_c.dylib",
                        "libswift_Concurrency.dylib", "libswift_Concurrency.dylib", "FounderizerViewTests",
                        "swiftpm-testing-helper", "swiftpm-testing-helper", "dyld"]
        let appEnd = ["FounderizerViewTests", "FounderizerViewTests", "libsystem_c.dylib", "libsystem_c.dylib",
                      "AppKit", "AppKit", "FounderizerViewTests", "libdispatch.dylib"]
        #expect(!ViewHost.endFails(below: swiftTesting), "Swift Testing's own end of a run fails it")
        #expect(ViewHost.endFails(below: executor), "the end of Swift's main executor's run passes")
        #expect(ViewHost.endFails(below: appEnd), "an end of the app that a test made passes")
    }

    @Test func aStopOfTheMainRunLoopBetweenTwoBodiesEndsNoTestProcess() async throws {
        // the keeper starts after the first body of the process, between two bodies: a few bodies that end at once
        var keeping = false
        for _ in 0..<20 where !keeping {
            (keeping, _) = try await ViewHost.onMainLoop { () -> Bool in ViewHost.keeping }
        }
        let stopped = Came()
        _ = try await ViewHost.onMainLoop { () -> Bool in
            // the body's last step: the stop comes after its end, in the run that performs the bodies
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
                stopped.set()
                CFRunLoopStop(CFRunLoopGetMain())
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
            return true
        }
        for _ in 0..<500 where !stopped.done { try await Task.sleep(for: .milliseconds(10)) }
        let (after, _) = try await ViewHost.onMainLoop { () -> Bool in true }
        #expect(keeping, "the keeper of the main run loop did not run after 20 bodies")
        #expect(stopped.done && after, "the stop of the main run loop did not come in 5 s, so this test proves nothing")
    }
}
