import AppKit
import Foundation
import Testing

/// **A stop of the main run loop that comes between two bodies ends no test process** (`ViewHost.keepTheMainLoop`,
/// `ViewHost.keeperRuns`). The bugs that this catches: AppKit stops the main run loop (CFRunLoopStop) after the window
/// server's events and after a posted event. A test process never runs `NSApp.run()`, so the outermost run of its main
/// run loop is Swift's main executor; a stop that came while no body waited ended that run, and Swift ended the
/// process: exit 0, half of the view group's tests not run, and no end line (each run of the group of 27 and 28
/// November 2026 after 21:00 UTC, after 6 to 98 s, so that no ship of the app's views could pass). And a body that ran
/// before the keeper: bodies one after the other put the keeper's start off, and a stop in a gap between two of them
/// ended the process all the same (three shards of the ship batch of 30 November 2026; in one of them this test's own
/// stop, which it made with no keeper). Here the first body must already run inside the keeper; then a body makes a
/// stop come after its own end, and the test waits outside every body until it came: no wait of a body can take it.
/// Then a second body must still come. Without the keeper, the process ends before it, and ViewHost's end on the main
/// thread says so and fails the run.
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

    /// **The wait for the keeper never waits for the main actor once the keeper runs** (`ViewHost.keeperRuns`). The bug
    /// that this catches: each test went to the main actor before its turn, so a body that held the main thread outside
    /// `turn` (a read of Vision that waits for a thread of the system's pool, as on 27 November 2026, or a semaphore)
    /// held every later test there: none reached `Turnstile.enter`, so none failed at once behind a body past its limit
    /// (`Turnstile.overran`), and the shard stood silent until the line's silence limit (the second reader of
    /// 94569ebbf). Here a body holds the main thread while a task of another thread waits for the keeper.
    @Test func aWaitForTheKeeperNeedsNoMainThread() async throws {
        let (returned, _) = try await ViewHost.onMainLoop { () -> Bool in
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                do {
                    try await ViewHost.keeperRuns(within: 5)
                    done.signal()
                } catch {}
            }
            return done.wait(timeout: .now() + 10) == .success     // the main thread held, outside `turn`
        }
        #expect(returned, "the wait for the keeper waited for the main thread, which a body held")
    }

    /// **A window or a store of the views comes only once the keeper runs** (`ViewHost.keeperHolds`). The bug that
    /// this catches: AppKit starts in the keeper's timer (`startAppKit`), so a window made outside a body before it came
    /// with no NSApp and no `.prohibited` policy: a Dock icon, or the owner's focus taken (Hub core's read of
    /// c1014c684). Each maker of ViewHost asks before it makes anything, and a refusal names the test.
    @MainActor @Test func aWindowBeforeTheKeeperIsRefused() throws {
        withKnownIssue("ViewHost refuses a window that comes before the keeper") {
            #expect(!ViewHost.keeperHolds("window", running: false))
        }
        #expect(ViewHost.keeperHolds("window", running: true))
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("ViewHost.swift"), encoding: .utf8)
        for (maker, made) in [("static func store(", "FleetStore("), ("static func window(_ store", "NSHostingView("),
                              ("static func window(showing", "KeyWindow(")] {
            let body = try #require(source.range(of: maker)).upperBound
            let asked = try #require(source.range(of: "keeperHolds(", range: body..<source.endIndex)).lowerBound
            let making = try #require(source.range(of: made, range: body..<source.endIndex)).lowerBound
            #expect(asked < making, "\(maker) makes \(made) before it asks keeperHolds")
        }
    }

    @Test func aStopOfTheMainRunLoopBetweenTwoBodiesEndsNoTestProcess() async throws {
        // the first body of this test runs inside the keeper, whatever ran before it; with no keeper, the stop below
        // would end the process itself, so it comes only after this check
        let (keeping, _) = try await ViewHost.onMainLoop { () -> Bool in ViewHost.keeping }
        try #require(keeping, "a body ran before the keeper of the main run loop")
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
        #expect(stopped.done && after, "the stop of the main run loop did not come in 5 s, so this test proves nothing")
    }
}
