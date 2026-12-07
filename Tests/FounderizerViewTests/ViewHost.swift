import AppKit
import os
import FleetCore
import SwiftUI
import Testing
import Vision
@testable import Founderizer

/// **The room of the tests of the Mac app's views** (the areas App shell and look and Release, ship and tests, 21
/// November 2026): the real views, in a window that no screen shows, of an app that never comes in front.
///
/// - Once for each test process, before anything reads them: the app's defaults are a test's own (`TestDefaults`, in a
///   temporary folder) and its folder is that folder (`AppDefaults`, `AppFolders`), so no test reads or writes the
///   owner's settings, outbox or kept readings. The hub's address is one where no server answers (port 9 of this
///   Mac), so no read reaches a hub. The folder goes when the process ends. The Do it icons' agent apps are the
///   host's own (`AgentApps.use`): both, and a press opens nothing.
/// - Each test has one window (`window`), and closes it at its end (`close`): borderless, clear (alpha 0) and far off
///   every screen, with the identifier of the app's main window, as the code that looks for the main window finds it.
///   It is the key window by its own word, so the app is never activated. Events go to it through `NSApp.sendEvent`,
///   which runs the app's own key monitors, never through the window server. A key that no view takes plays no alert
///   sound, and a test can read it (`LostKeys`, in place before the first window).
/// - A test's body runs from the main run loop itself (`onMainLoop`), as AppKit runs the app's events, and gives back
///   what it saw; the test checks it after. `Screen` says whether the owner's screen stayed his. **Every test of the
///   target makes its windows and sends its events inside such a body**, one body at a time: a test that does it on
///   its own runs beside the others, and their windows mix. The main run loop runs in a block of its own, inside the
///   run of Swift's main executor (`keepTheMainLoop`), so that AppKit's stops of it end no test process.
/// - The views draw English, whatever the Mac's language: in a test process `Localized.bundle` is the test program's
///   own bundle, which holds no table of the app's languages, so each word is its English key (`ready` checks it).
///   A test names a word as the app writes it (`String(l10n:)`), and Vision reads English (`middle`).
/// - A test waits for what it reads, never for a time: on a busy Mac it takes longer, never wrongly (`turn`, `middle`).
/// - Not behind the seam: the setup diagnosis that a store starts (`SetupChannel.attach`) reads, never writes,
///   whether agent programs exist under the home folder (`AgentPrograms.found`). A test of that diagnosis needs a seam
///   for it first.
@MainActor enum ViewHost {
    private static let ready: Void = {
        let defaults = TestDefaults("founderizer-views")
        AppDefaults.use(defaults)
        AppFolders.use(support: defaults.folder)
        defaults.set("http://127.0.0.1:9", forKey: "hubAddress")
        kept = defaults
        madeFolder = defaults.folder.path
        // **No view reads this Mac's agent apps, and no Do it icon opens one** (`PromptIcons`): the host's apps are
        // Claude Code and Codex at a place that is not on the Mac, so each picture holds both icons, whatever the Mac
        // has, and a press opens nothing. When a test read the apps before this host was ready, the views keep this
        // Mac's: that test fails with these words, not the whole process.
        let place = URL(fileURLWithPath: "/Applications/Example.app")
        if !AgentApps.use(AgentApps(find: { [.claude: place, .codex: place] }, open: { _, _ in })) {
            Issue.record(Comment(rawValue: "ViewHost: the Do it apps were read before the host was ready "
                                 + "(AgentApps.shared), so the views keep this Mac's apps: build each view of the "
                                 + "test inside ViewHost"))
        }
        // **The executor's run of the main run loop that ends under the tests fails the process with these words**,
        // in place of a silent exit 0 with half of its tests not run (`keepTheMainLoop`, `MainLoopKeeperTests`). The
        // end is judged by the code that called exit (`endFails`), not by its thread. It comes before the folder's
        // removal in this list, so it runs after it.
        atexit {
            var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 32)
            let count = Int(backtrace(&frames, Int32(frames.count)))
            let images = frames.prefix(count).map { address -> String in
                var info = Dl_info()
                guard let address, dladdr(address, &info) != 0, let path = info.dli_fname else { return "?" }
                return (String(cString: path) as NSString).lastPathComponent
            }
            guard ViewHost.endFails(below: images) else { return }
            let caller = ViewHost.caller(below: images) ?? "?"
            FileHandle.standardError.write(Data(("ViewHost: the process ends while its tests run: the main run loop's "
                + "outermost run (Swift's main executor) ended, or a test ended the app (exit called from \(caller)). "
                + "The run fails here, before the rest of its tests.\n").utf8))
            fflush(nil)                 // _exit writes out no buffer of stdio: the run's last printed lines with it
            _exit(1)
        }
        atexit { if let folder = madeFolder { try? FileManager.default.removeItem(atPath: folder) } }
        // **No window of a test comes or goes with AppKit's animation** (`WindowAnimationTests`), before AppKit reads
        // it: such an animation (`_NSWindowTransformAnimation`) holds a thread of the system's pool until a display's
        // frames end it, and while the Mac's display is off it never ends. On 27 November 2026, with the display off,
        // a run of the view group held 79 of them, the pool's 80 threads were full, and a picture's reading (Vision)
        // waited for a thread for ever: the run stood until its silence ended it. The registration domain is this
        // process's own, so nothing is written.
        TestDefaults.registerForThisProcess(["NSAutomaticWindowAnimationsEnabled": false])
        // AppKit starts in the keeper's timer (`startAppKit`), not here: a stop that its start leaves would end the
        // executor's run in this pass, before the keeper holds it
        keepTheMainLoop()
        precondition(Set(Localized.bundle.localizations).isSubset(of: ["en", "Base"]),
                     "the views of a test draw English: the bundle of the app's words holds another language")
    }()
    private static var kept: TestDefaults?

    /// **AppKit's start**, in the keeper's timer before it holds the main run loop (`keepTheMainLoop`), never in `ready`
    /// (the second reader of 94569ebbf): `ready` runs in a job of the main queue, in the executor's own run, and a stop
    /// that AppKit's start leaves behind ended that run in the same pass. In the timer, such a stop meets only the
    /// executor's run, whose stop is never read again, or one of the keeper's turns.
    private static func startAppKit() {
        _ = NSApplication.shared
        LostKeys.install()              // before the first window: a key that goes nowhere plays no sound
        NSApp.setActivationPolicy(.prohibited)
        // the queue of the app's events runs, so that a key that a view posts again comes back through it
        NSApp.finishLaunching()
    }

    /// The waits of the bodies (`turn`) that run now, one inside the other.
    private static var turning = 0
    /// Whether the keeper of the main run loop runs (`keepTheMainLoop`).
    private(set) static var keeping = false
    /// The same, for a read from any thread with no wait for the main actor (`keeperRuns`).
    nonisolated static let started = OSAllocatedUnfairLock(initialState: false)
    /// Whether a test touched `ready` already from `keeperRuns`, and the one end of the wait for the keeper in this
    /// process (`keeperRuns`).
    nonisolated private static let touched = OSAllocatedUnfairLock(initialState: false)
    nonisolated private static let keeperDeadline = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

    /// **A stop of the main run loop ends no test process** (`MainLoopKeeperTests`). AppKit stops the main run loop
    /// (CFRunLoopStop) after the window server's events and after a posted event, to end its own wait for the next
    /// event: a run of the view group of 28 November 2026 had 245 such stops in 250 s, from blocks performed on the
    /// main run loop and from `-[NSEvent _postAtStart:]`. This process never runs `NSApp.run()`: the outermost run of
    /// its main run loop is Swift's main executor (CFRunLoopRun). A stop that came while no body waited in `turn`
    /// ended that run, and Swift then ended the process: exit 0, with half of the group's tests not run and no end
    /// line (each run of the group of 27 and 28 November 2026 after 21:00 UTC, after 6 to 98 s). So the main run loop
    /// runs inside that run, in this timer's call, for ever: a stop ends one of its turns, never the executor's run.
    /// The bodies (`alone`), the main actor's jobs and the app's events all run inside it; Swift Testing ends the
    /// process itself, from its own thread, when its tests end.
    ///
    /// It starts from a timer, and never from a block performed on the run loop: the run loop takes the blocks of one
    /// pass as one list, so a block that never ends holds the blocks that came with it for ever, and a body among
    /// them never runs (two of three runs of the group of 28 November 2026 lost a body so, and each test after it
    /// failed). It starts outside every wait of a body: inside one, it would never let that wait end. No body runs
    /// before it (`keeperRuns`), so no body's wait puts its start off. Nothing that the tests run as a job of the main
    /// queue runs the main run loop outside `turn`, so it never starts inside such a job, where the main queue's later
    /// jobs would wait for it.
    private static func keepTheMainLoop(after seconds: Double = 0) {
        let at = CFAbsoluteTimeGetCurrent() + seconds
        let start = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, at, 0, 0, 0) { _ in
            MainActor.assumeIsolated {
                guard turning == 0 else { return keepTheMainLoop(after: 0.05) }   // inside a wait: after it
                startAppKit()
                keeping = true
                started.withLock { $0 = true }
                while true {
                    // a mode with nothing to run returns at once: a short rest, and not a loop that takes a core
                    if CFRunLoopRunInMode(.defaultMode, 1e10, false) == .finished {
                        Thread.sleep(forTimeInterval: 0.01)
                    }
                }
            }
        }
        CFRunLoopAddTimer(CFRunLoopGetMain(), start, .defaultMode)
    }

    /// The image of the code that called `exit`, from the images of an exit's frames, innermost first: the first frame
    /// below `exit` (libsystem_c). Nil when no frame of libsystem_c stands in them.
    nonisolated static func caller(below images: [String]) -> String? {
        guard let exit = images.firstIndex(of: "libsystem_c.dylib") else { return nil }
        return images[exit...].first { $0 != "libsystem_c.dylib" }
    }

    /// **Whether an exit ends the process under its tests**, by the code that called it, on any thread: Swift's main
    /// executor after its run ended (libswift_Concurrency: the drain of the main queue calls exit when the outermost
    /// run of the main run loop returns), or the app's end (AppKit: `terminate`). Swift Testing's own end of a run
    /// (its image, Testing, or the generated runner in the test program) passes. Not by the thread: Swift Testing
    /// calls exit from its own thread today, but its entry point became `nonisolated(nonsending)` on 6 November 2026,
    /// and with a toolchain that has it, its good end can come on the main thread (the security reader of the
    /// artifacts session, 28 November 2026).
    nonisolated static func endFails(below images: [String]) -> Bool {
        guard let caller = caller(below: images) else { return false }
        return caller.hasPrefix("libswift_Concurrency") || caller == "AppKit"
    }

    /// A hub's reading with the manager and the items given, on a hub that names the features given. Each reading is
    /// of a database of its own, so that what the app keeps in memory by hub and database (a card's unsent words) is
    /// not an earlier test's.
    static func reading(needs: [[String: Any]], features: [String]) throws -> HubState {
        let agents: [[String: Any]] = [["name": "manager", "role": "manager", "runtime": "claude", "can": [],
                                        "placed": true]]
        let state: [String: Any] = ["schema_version": 1, "db": "view-test-\(UUID().uuidString)",
                                    "time": Int(Date().timeIntervalSince1970),
                                    "agents": agents, "tasks": [], "holds": [], "outcomes": [], "notes": [],
                                    "needs": needs, "permissions": [], "messages": [], "reports": [],
                                    "ui_features": features]
        return try HubState.decode(JSONSerialization.data(withJSONObject: state))
    }

    /// A store of the app on the test's defaults and folder, with a reading in place of the hub's first answer. The
    /// defaults hold only the hub's address: no draft or choice of an earlier test.
    static func store(_ state: HubState, pageWrites: NotificationCenter = .default) -> FleetStore {
        _ = ready
        if keeperHolds("store"), let kept {
            for key in kept.dictionaryRepresentation().keys { kept.removeObject(forKey: key) }
            kept.set("http://127.0.0.1:9", forKey: "hubAddress")
        }
        let store = FleetStore(pageWrites: pageWrites)
        store.state = state
        return store
    }

    /// The app's main window for one test, drawn and laid out, in the dark look that the app's window takes
    /// (`FounderizerApp`), whatever the Mac's look.
    static func window(_ store: FleetStore, size: NSSize = NSSize(width: 1180, height: 900)) -> NSWindow {
        _ = ready
        guard keeperHolds("window") else { return unshown(size) }
        let host = NSHostingView(rootView: FleetView(store: store)
            .preferredColorScheme(.dark)
            .environment(\.glyphTeam, store.state?.agents.map(\.name) ?? [])
            .frame(width: size.width, height: size.height))
        host.sizingOptions = []
        return window(showing: host, size: size)
    }

    /// The same window, for any view, laid out. With `titleBar`, it has the app's title bar
    /// (`.windowStyle(.hiddenTitleBar)`): the window's three buttons over a view that runs to the window's top edge.
    static func window(showing view: NSView, size: NSSize, titleBar: Bool = false) -> NSWindow {
        _ = ready
        guard keeperHolds("window") else { return unshown(size) }
        let window = KeyWindow(contentRect: NSRect(origin: NSPoint(x: -40000, y: -40000), size: size),
                               styleMask: titleBar ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
                                                   : [.borderless],
                               backing: .buffered, defer: false)
        if titleBar {
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
        }
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.identifier = NSUserInterfaceItemIdentifier(SetupChannel.fleetWindow)
        window.contentView = view
        view.frame = NSRect(origin: .zero, size: size)
        window.orderFront(nil)
        window.makeKey()
        turn(0.2)                       // its first draw; a test then waits for what it reads (`middle`)
        return window
    }

    /// **A window or a store of the views comes only once the keeper runs** (Hub core's read of c1014c684). AppKit
    /// starts in the keeper's timer (`startAppKit`), so before it a window would come with no NSApp and no
    /// `.prohibited` policy: a Dock icon, or the owner's focus taken. Every body runs after it (`keeperRuns`); a test
    /// that makes one outside a body before the keeper runs fails with these words, which name it, and gets a window
    /// that is never shown (`unshown`), or a store that leaves what all the tests share as it was.
    static func keeperHolds(_ step: String, running: Bool = keeping) -> Bool {
        if running { return true }
        let test = Test.current?.name ?? "a test"
        Issue.record(Comment(rawValue: "ViewHost.\(step) ran before the keeper of the main run loop, in \(test): AppKit "
            + "has not started, so a window would have no .prohibited policy. Make it inside ViewHost.onMainLoop."))
        return false
    }

    /// A window that is never shown and holds nothing: what a step that `keeperHolds` refused gives back.
    private static func unshown(_ size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false     // a test's `close` must not release it one more time
        return window
    }

    /// The end of a test's window, and of what its store kept in the test's folder (an outbox's request).
    static func close(_ window: NSWindow) {
        window.identifier = nil         // no wait of the app finds it as its main window after the test
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer"))
    }

    /// **A test's body, run from the main run loop itself**, on the main thread, as AppKit runs the app's events: its
    /// waits (`turn`) run the main actor's tasks and the view's draws, as the app's own run loop does. A test on the
    /// main actor runs as a job of the main queue, and inside such a job the run loop serves no other job of it: the
    /// tasks of the views wait until the test ends. `Seen` comes back, with the state of the owner's screen before and
    /// after the body; the test checks both after (an issue is a test's own, and the run loop's block is not in it).
    /// A body that has not ended in `limit` seconds fails the test, and ends no run (its result, if it comes later,
    /// is dropped).
    ///
    /// **One body at a time, in every suite of the target** (`Turnstile`): Swift Testing runs suites side by side, and
    /// `.serialized` orders only the tests of one suite. A body that waits (`turn`) runs the main run loop, which would
    /// run the next suite's body inside it: two windows of the app at once, and the keys of one test in the other's
    /// window (the first ship run of the marks' hover tag, 21 November 2026).
    ///
    /// **So a view suite's time limit is 10 minutes, and `limit` is the check of a slow body**: Swift Testing applies
    /// a suite's limit to each test, and its clock runs while the test waits here for its turn behind the bodies of
    /// the other suites. A limit of 1 minute failed tests that never ran late on a busy Mac (Release's measurement of
    /// 26 November 2026: SecretCardTests in 4 of 4 first tries, CardGiveNamesTests, OwnFileMenuTests and others; each
    /// passed alone). `limit` starts only when the body has its turn (a whole run takes about 6 minutes). At a
    /// suite's 10 minutes Swift Testing records an issue and cancels the test's task, but the waits here
    /// (`Turnstile.enter`, `alone`) are checked continuations, which do not see a cancel: a wait that is stuck does not
    /// end there. Only a body's `limit` ends it, and then the silence limit of the Mac's test line. **A body that runs
    /// past `limit` fails the tests behind it at once** (`Turnstile.overran`): it keeps the main loop, so they could
    /// not run, and each would wait for it, one after the other in a serialized suite, while the line waits behind
    /// the run.
    nonisolated static func onMainLoop<Seen: Sendable>(limit: Double = 50,
                                                       _ body: @escaping @MainActor () throws -> Seen) async throws
        -> (seen: Seen, screen: Screen) {
        try await keeperRuns(within: limit)
        let turn = try await Turnstile.shared.enter()
        // the turn ends when the body itself has ended on the main loop, not when the test stops waiting for it: a
        // body that outlived its limit still runs, and the next one must not run inside it (review of 21 November
        // 2026); while it runs past its limit, the tests that wait and those that come fail at once (`overran`)
        return try await alone(limit: limit, body,
                               overran: { words in Task { await Turnstile.shared.overran(turn, words) } },
                               ended: { Task { await Turnstile.shared.leave() } })
    }

    /// **No body runs before the keeper of the main run loop** (`keepTheMainLoop`, `MainLoopKeeperTests`). The keeper
    /// starts from its timer only while no body waits in `turn`, so bodies that came one after the other put its start
    /// off again and again: the timer fired inside a body's wait each time. In each short gap between two bodies the
    /// only run of the main run loop was then Swift's main executor's, and one of AppKit's stops there ended the
    /// process (three view shards of the ship batch of 30 November 2026, 00:24 UTC, after 2 to 50 s). So each test
    /// waits here, before its turn, until the keeper runs: no body waits when the timer fires, and the keeper starts at
    /// its first fire. It still starts only from its timer, never from a block performed on the run loop or a job of
    /// the main queue (`keepTheMainLoop`). Bounded by the body's own limit (`onMainLoop`'s `limit`, 50 s by default),
    /// counted once for the process from the first test that waits: a test of the main actor that does not go through
    /// ViewHost can hold the main thread, and the timer's fire with it, on a busy Mac (Hub core's read of 30 November
    /// 2026), so a shorter bound would be a new early end. It never waits for the main actor: `started` is read under a
    /// lock.
    nonisolated static func keeperRuns(within seconds: Double) async throws {
        // Once the keeper runs, no wait at all, and never for the main actor (the second reader of 94569ebbf): a body
        // that holds the main thread outside `turn` past its limit must not hold the next test here, before
        // `Turnstile.enter`, where it fails at once (`overran`).
        if started.withLock({ $0 }) { return }
        // The first touch of `ready` makes the keeper's timer; it goes to the main actor with no wait for it.
        if touched.withLock({ was in defer { was = true }; return !was }) { Task { @MainActor in _ = ready } }
        // One end for the whole process, from the first test that waits: a keeper that never starts fails each later
        // test at once, not after its own limit each time.
        let end = keeperDeadline.withLock { $0 = $0 ?? .now + .milliseconds(Int(seconds * 1000)); return $0! }
        while ContinuousClock.now < end {
            if started.withLock({ $0 }) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        if started.withLock({ $0 }) { return }
        throw Missing(description: "the keeper of the main run loop did not start before this process's deadline")
    }

    /// The wait of the test bodies for their turn, in the order in which they came. Each turn has its number, so a
    /// late word of an earlier turn (`overran`) never touches the turn after it.
    actor Turnstile {
        static let shared = Turnstile()
        private var busy = false
        private var turn = 0
        /// The words of the body that holds the turn and ran past its limit, while it still holds it.
        private var stuck: String?
        private var waiting: [CheckedContinuation<Int, Error>] = []
        /// The tests that wait for their turn now (`TurnstileTests`).
        var waitingCount: Int { waiting.count }

        /// The number of the turn that this test gets, once the turns before it have ended; it throws while the body
        /// that holds the turn runs past its limit.
        func enter() async throws -> Int {
            if let stuck { throw Missing(description: stuck) }
            guard busy else { busy = true; turn += 1; return turn }
            return try await withCheckedThrowingContinuation { waiting.append($0) }
        }

        /// The body of turn `number` ran past its limit and still holds the main loop: each test that waits, and each
        /// that comes until that body ends (`leave`), fails at once with these words.
        func overran(_ number: Int, _ words: String) {
            guard busy, number == turn else { return }
            let said = "an earlier test's body still holds the main loop: \(words)"
            stuck = said
            let all = waiting
            waiting = []
            for wait in all { wait.resume(throwing: Missing(description: said)) }
        }

        func leave() {
            stuck = nil
            if waiting.isEmpty { busy = false } else { turn += 1; waiting.removeFirst().resume(returning: turn) }
        }
    }

    private nonisolated static func alone<Seen: Sendable>(limit: Double,
                                                          _ body: @escaping @MainActor () throws -> Seen,
                                                          overran: @escaping @Sendable (String) -> Void,
                                                          ended: @escaping @Sendable () -> Void) async throws
        -> (seen: Seen, screen: Screen) {
        try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<(seen: Seen, screen: Screen), Error>) in
            let once = Once(waiting)
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
                let words = "the test's body did not end in \(Int(limit)) s"
                if once.resume(throwing: Missing(description: words)) { overran(words) }
            }
            let done = once
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
                MainActor.assumeIsolated {
                    _ = ready
                    // every body runs inside the keeper's run (`keeperRuns`), where AppKit has started: a body before
                    // it would leave the gap after it to the executor's own run, which one of AppKit's stops ends with
                    // the process, and `Screen.now` would read an NSApp that AppKit has not made yet
                    guard keeping else {
                        ended()
                        done.resume(throwing: Missing(description: "a body ran before the keeper of the main run loop"))
                        return
                    }
                    let before = Screen.now
                    var cameActive = false
                    let watch = NotificationCenter.default.addObserver(
                        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in cameActive = true }
                    defer { NotificationCenter.default.removeObserver(watch); ended() }
                    do {
                        let seen = try body()
                        done.resume(returning: (seen, Screen(before: before, after: Screen.now, cameActive: cameActive)))
                    } catch { done.resume(throwing: error) }
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    /// The test's wait, resumed once: by its body, or by the time limit, whichever comes first.
    private final class Once<Value: Sendable>: Sendable {
        private let waiting: OSAllocatedUnfairLock<CheckedContinuation<Value, Error>?>

        init(_ waiting: CheckedContinuation<Value, Error>) { self.waiting = OSAllocatedUnfairLock(initialState: waiting) }

        func resume(returning value: Value) { take()?.resume(returning: value) }
        /// Whether this was the first resume: false when the body had ended first.
        @discardableResult func resume(throwing error: Error) -> Bool {
            guard let waiting = take() else { return false }
            waiting.resume(throwing: error)
            return true
        }

        private func take() -> CheckedContinuation<Value, Error>? {
            waiting.withLock { waiting in
                defer { waiting = nil }
                return waiting
            }
        }
    }

    /// **The owner's screen stayed his**: the app in front was not this process before the body or after it, and
    /// this process never became the active app, also not for a moment during the body (the app's own code asks for
    /// the front on some paths, as for a click that it drops: the policy "prohibited" refuses it).
    struct Screen: Sendable {
        let stayedHis: Bool

        fileprivate static var now: (front: pid_t?, active: Bool) {
            (NSWorkspace.shared.frontmostApplication?.processIdentifier, NSApp.isActive)
        }

        fileprivate init(before: (front: pid_t?, active: Bool), after: (front: pid_t?, active: Bool), cameActive: Bool) {
            let me = ProcessInfo.processInfo.processIdentifier
            stayedHis = before.front != me && after.front != me && !before.active && !after.active && !cameActive
        }
    }

    /// A step of a test that cannot go on: the words say which.
    struct Missing: Error, CustomStringConvertible {
        let description: String
    }

    /// **The middle of these words where the window shows them, in the window's own points**, found as a person finds
    /// them: in the window's picture, by the Mac's own text recognition (Vision, on this Mac, with no network), in
    /// English, as the views draw it here. A SwiftUI window makes its accessibility elements only in a process that an
    /// assistive app reads, or that sets it on its own app:
    /// `NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))`,
    /// and sets it back to false at its end (found by the session "Task details modal and feedback", 21 November 2026);
    /// this reads the picture, as a person does, with neither. Give the
    /// words as the app writes them (`String(l10n:)`). It waits,
    /// up to `seconds`, until the window shows them.
    static func middle(of words: String, in window: NSWindow, seconds: Double = 20) throws -> NSPoint? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if let found = try read(words, in: window) { return found }
            turn(0.3)
        } while Date() < end
        return nil
    }

    private static func read(_ words: String, in window: NSWindow) throws -> NSPoint? {
        guard let view = window.contentView else { return nil }
        view.layoutSubtreeIfNeeded()
        view.display()
        guard let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: picture)
        guard let image = picture.cgImage else { return nil }
        let reading = VNRecognizeTextRequest()
        reading.recognitionLevel = .accurate
        reading.recognitionLanguages = ["en-US"]      // the views draw English (`ready`)
        reading.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([reading])
        for line in reading.results ?? [] {
            for text in line.topCandidates(3) {
                guard let range = text.string.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]),
                      let box = try text.boundingBox(for: range)?.boundingBox else { continue }
                // the picture's share of its width and height, from its lower left corner, as the window counts points
                return NSPoint(x: box.midX * view.bounds.width, y: box.midY * view.bounds.height)
            }
        }
        return nil
    }

    /// **The pointer comes onto `point` of the window**, as AppKit tells the window's own tracking areas: the window
    /// server sends no move to a window that no screen shows, so the test gives each area of the window's root view
    /// that follows the pointer its entry and its move. A chat's message under the pointer takes its badges' presses
    /// (`ChatSelection`). The owner's own pointer does not move.
    static func pointerComes(to point: NSPoint, in window: NSWindow) {
        guard let root = window.contentView else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for area in root.trackingAreas where area.options.contains(.mouseMoved) {
            guard let owner = area.owner as? NSResponder else { continue }
            // the event's tracking number is its area, which `NSEvent.trackingArea` gives back
            if let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: point, modifierFlags: [], timestamp: now,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                  trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
                                                  userData: nil) {
                owner.mouseEntered(with: enter)
            }
            if let move = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: now,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 0, pressure: 0) {
                owner.mouseMoved(with: move)
            }
        }
    }

    /// A press of the pointer at a point of the window: its down and its up.
    static func click(_ point: NSPoint, in window: NSWindow) -> [NSEvent] {
        [NSEvent.EventType.leftMouseDown, .leftMouseUp].compactMap { type in
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
    }

    /// The keys of these words, a down and an up for each; "\r" is Return.
    static func keys(_ words: String, in window: NSWindow) -> [NSEvent] {
        let codes: [Character: UInt16] = ["h": 4, "e": 14, "l": 37, "o": 31, "k": 40, "2": 19, " ": 49, "\r": 36]
        return words.flatMap { character in
            guard let code = codes[character] else {
                preconditionFailure("ViewHost.keys: no key code for \(character.debugDescription); add it to the table")
            }
            return [NSEvent.EventType.keyDown, .keyUp].compactMap { type in
                NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                 context: nil, characters: String(character),
                                 charactersIgnoringModifiers: String(character), isARepeat: false,
                                 keyCode: code)
            }
        }
    }

    /// **A busy Mac**: the events, one after the other, with no turn of the app between them, as an app that was
    /// held takes what waited in its queue. No view is drawn and no task runs between them.
    static func atOnce(_ events: [NSEvent]) {
        for event in events { NSApp.sendEvent(event) }
    }

    /// The app runs (`onMainLoop`) for this long, or until `done` is true: its tasks on the main actor, its draws, and
    /// the events that a view posted again. A busy Mac takes longer, so a test waits for what it reads, not for a time.
    @discardableResult
    static func turn(_ seconds: Double, until done: () -> Bool = { false }) -> Bool {
        turning += 1
        defer { turning -= 1 }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            while let event = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        return done()
    }

    /// The text of the field that has the keys, if a field has them.
    static func fieldWords(in window: NSWindow) -> String? {
        (window.firstResponder as? NSTextView)?.string
    }

    /// **A picture of the window as it draws now, for a person's look**, as a PNG file in the folder that
    /// `FOUNDERIZER_PICTURES` names, and nothing when a run does not name one.
    static func picture(of window: NSWindow, as name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["FOUNDERIZER_PICTURES"] else { return }
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw Missing(description: "no picture of the window")
        }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw Missing(description: "no PNG of the window")
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }
}

/// The key window of an app that is not in front: AppKit gives the keys to the key window, and an app that is not
/// active has none.
private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    /// While it stands, as the app's one window does; a closed test's window is no key window.
    override var isKeyWindow: Bool { isVisible }
    /// Where the test put it, off every screen: AppKit would bring a title bar onto a screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

nonisolated(unsafe) private var madeFolder: String?
