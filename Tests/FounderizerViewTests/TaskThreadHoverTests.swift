import AppKit
import FleetCore
import Foundation
import SwiftUI
import Testing
@testable import Founderizer

/// **A hover over a task's row reads its thread only while the pointer stays, and the thread's own first read goes on
/// from there** (the resource review of 26 November 2026, and the owner's yes to its fixes). A pointer that rested on a
/// row read every page of the task's thread, 500 events each, even once it left, and kept the whole thread, so a pass
/// over a board of long tasks read their histories with no click. The real row modifier, in the window of a test, and
/// the real thread in the app's card, on a stand-in hub that keeps each request. Example data only.
@Suite(.serialized, .timeLimit(.minutes(10))) struct TaskThreadHoverTests {
    /// What a thread kept, row by row, as its view and its panel read it (`TaskActivity`).
    struct Kept: Equatable, Sendable {
        struct Row: Equatable, Sendable {
            let event: RuntimeEvent, status: String?, output: String?, locations: [RuntimeEvent.Location]
            let changes: [FileChange], subagent: RuntimeEvent.Subagent?, lastEventID: Int
        }
        let rows: [Row], cursor: Int, topRows: Int, keptScripts: Set<Int>, files: [FileChange], children: [String]

        init(_ activity: TaskActivity) {
            rows = activity.timeline.rows.map {
                Row(event: $0.event, status: $0.status, output: $0.output, locations: $0.locations, changes: $0.changes,
                    subagent: $0.subagent, lastEventID: $0.lastEventID)
            }
            cursor = activity.cursor
            topRows = activity.topRows
            keptScripts = activity.keptScripts
            files = activity.files
            children = activity.children.map { "\($0.id)/\($0.name)/\($0.status ?? "")" }
        }
    }

    private static let events = 1250
    /// The tasks, each with a thread of 1,250 events: one that a hover reads and the pointer leaves, one that no hover
    /// reads, one whose card opens while the hover's first page is on its way, one whose card shows while the pointer
    /// comes onto its row, one that the pointer passes in a race with its dwell, one whose row goes away under the
    /// pointer, the two of a row that keeps its place and opens another task, one whose window closes under the
    /// pointer; and nine for the store's most heads.
    private static let left = 7, unhovered = 8, clicked = 9, shown = 10, passed = 11, gone = 12
    private static let leadBefore = 13, leadAfter = 14, closed = 15
    /// A job of two tasks, the second one after the first, whose card shows the second one's row.
    private static let jobLead = 21, jobNext = 22
    private static let many = Array(101...109)

    /// One event of the thread, by its id: messages, a Codex script with its calls that ends in the first page, a step
    /// that starts in the first page and ends in the second, and a child agent.
    private static func event(_ id: Int) -> [String: Any] {
        var event: [String: Any] = ["id": id, "attempt": 1, "session": "root", "seq": id]
        switch id {
        case 1: event.merge(["type": "session", "runtime": "codex"]) { $1 }
        case 150: event.merge(["type": "tool_call", "title": "exec: ls", "tool_call_id": "script", "status": "in_progress"]) { $1 }
        case 151..<260:
            event.merge(["type": "tool_call", "title": "Read notes.md", "tool_call_id": "call\(id)", "status": "completed"]) { $1 }
        case 260: event.merge(["type": "tool_call_update", "tool_call_id": "script", "status": "completed",
                               "output": "Script completed"]) { $1 }
        case 499: event.merge(["type": "tool_call", "title": "Build", "tool_call_id": "build", "status": "in_progress"]) { $1 }
        case 502: event.merge(["type": "tool_call_update", "tool_call_id": "build", "status": "completed", "output": "ok"]) { $1 }
        case 800: event.merge(["type": "tool_call", "title": "Check the example page", "tool_call_id": "child",
                               "status": "in_progress", "subagent": ["name": "general-purpose"]]) { $1 }
        default: event.merge(["type": "agent_message", "text": "Step \(id) of the example work."]) { $1 }
        }
        return event
    }

    /// The hub's page of the thread's events after `after`: at most `limit` of them, as `/ui/tasks/<id>/events` gives.
    private static func page(task: Int, database: String, query: String) -> Data {
        var fields: [String: String] = [:]
        for part in query.split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { fields[pair[0]] = pair[1] }
        }
        let after = Int(fields["after"] ?? "") ?? 0, limit = Int(fields["limit"] ?? "") ?? 200
        let ids = after < events ? Array(Array((after + 1)...events).prefix(limit)) : []
        let body: [String: Any] = ["db": database, "task": task, "events": ids.map(event), "next": ids.last ?? after,
                                   "more": (ids.last ?? after) < events]
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    private static func reading(database: String, tasks: [Int], follows: [Int: Int] = [:]) throws -> Data {
        let agents: [[String: Any]] = [["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true],
                                       ["name": "remy", "role": "worker", "runtime": "codex", "can": [], "placed": true]]
        let rows: [[String: Any]] = tasks.map { id in
            ["id": id, "title": "Example work \(id)", "details": "", "done_when": "", "needs": "shell", "goal": "",
             "owner": "remy", "requester": "manager", "state": "completed", "created": 1.0, "attempt": 1, "restarts": 0,
             "nudge_level": 0, "stop_sent": 0, "follows": follows[id] as Any? ?? NSNull()]
        }
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": database, "time": Int(Date().timeIntervalSince1970), "agents": agents,
            "tasks": rows, "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [],
            "reports": [], "ui_features": ["thread_events"]] as [String: Any])
    }

    /// The first read of the first page of each task given waits at the hub until the test lets it go (at most 8 s:
    /// the hub client gives a read up after 10), so that the pointer leaves, or a card opens, while it is on its way.
    private final class Gates: @unchecked Sendable {
        private let lock = NSLock()
        private var waited: Set<Int> = []
        private let opens: [Int: DispatchSemaphore]
        init(_ tasks: [Int]) { opens = Dictionary(uniqueKeysWithValues: tasks.map { ($0, DispatchSemaphore(value: 0)) }) }
        func hold(_ task: Int, _ query: String) {
            guard query.contains("after=0&"), let open = opens[task],
                  lock.withLock({ waited.insert(task).inserted }) else { return }
            _ = open.wait(timeout: .now() + 8)
        }
        func open(_ task: Int) { opens[task]?.signal() }
    }

    /// A store of the app after its first answer from a stand-in hub that gives the threads of `tasks` and keeps each
    /// request; each answer on a thread of its own, so that a page that waits holds no other read.
    @MainActor private final class Rig {
        let hub: LoopbackHub, store: FleetStore, gates: Gates

        init(tasks: [Int], held: [Int], follows: [Int: Int] = [:]) throws {
            let database = "hover-\(UUID().uuidString)"
            let state = try TaskThreadHoverTests.reading(database: database, tasks: tasks, follows: follows)
            let hub = try LoopbackHub(state: state), gates = Gates(held)
            hub.answerApart()
            for task in tasks {
                hub.answer("GET", "/ui/tasks/\(task)/events") { request in
                    gates.hold(task, request.query)
                    return (status: 200, body: TaskThreadHoverTests.page(task: task, database: database, query: request.query))
                }
            }
            _ = ViewHost.store(try HubState.decode(state))         // the test's own defaults and folder
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            let store = FleetStore()
            Task { await store.refresh() }
            ViewHost.turn(10) { store.isFresh }
            self.hub = hub
            self.gates = gates
            self.store = store
        }

        /// The `after` and `limit` of each read of the task's events, in the order in which they came.
        func reads(_ task: Int) -> [String] {
            hub.requests.filter { $0.path == "/ui/tasks/\(task)/events" }.map { request in
                request.query.split(separator: "&").filter { $0.hasPrefix("after=") || $0.hasPrefix("limit=") }
                    .joined(separator: "&")
            }
        }
        func kept(_ task: Int) -> Kept? { (store.reading(TaskActivity.name(task)) as TaskActivity?).map(Kept.init) }
        /// The card shows the thread, and waits until the store keeps it.
        func open(_ task: Int) -> Kept? {
            store.show(.task(task))
            ViewHost.turn(20) { self.kept(task) != nil }
            return kept(task)
        }
        /// No read of a hover of the task is on its way (`FleetStore.taskPrefetch`).
        func settled(_ task: Int) -> Bool { ViewHost.turn(10) { self.store.taskPrefetch(task)?.reads != true } }
    }

    /// Rows that open the tasks given, 100 points each, side by side, and room beside them where the pointer goes when
    /// it leaves; the row of `gone` while `rows.gone` is true only, and in the place of `leadBefore` a row that opens
    /// `rows.lead` (a job card's lead row, whose task changes in place).
    @MainActor @Observable final class Rows {
        var gone = true
        var lead = TaskThreadHoverTests.leadBefore
    }
    @MainActor private static func rows(_ tasks: [Int], store: FleetStore, shown: Rows = Rows()) -> NSWindow {
        let size = NSSize(width: CGFloat(tasks.count + 1) * 100, height: 100)
        let view = NSHostingView(rootView: HStack(spacing: 0) {
            ForEach(tasks, id: \.self) { task in
                if task == leadBefore {
                    Rectangle().fill(Color.gray).frame(width: 100, height: 100).opensTask(shown.lead, store: store)
                } else if task != gone || shown.gone {
                    Rectangle().fill(Color.gray).frame(width: 100, height: 100).opensTask(task, store: store)
                } else {
                    Rectangle().fill(Color.black).frame(width: 100, height: 100)
                }
            }
            Rectangle().fill(Color.black).frame(width: 100, height: 100)
        }.frame(width: size.width, height: size.height))
        let window = ViewHost.window(showing: view, size: size)
        window.identifier = NSUserInterfaceItemIdentifier("task-rows")     // the app's main window is the other one
        return window
    }
    /// The middle of the row at `index`, and of the room beside the rows.
    private static func on(_ index: Int) -> NSPoint { NSPoint(x: CGFloat(index) * 100 + 50, y: 50) }

    /// **The pointer goes from `old` (nil: from outside the window) to `point`**, as AppKit tells the tracking areas of
    /// the window's root view: an area that held the old point and not the new one gets its exit, one that holds the new
    /// point and not the old one its entry, and each that holds the new point its move. `ViewHost.pointerComes` gives
    /// every area its entry, so a pointer that it moves never leaves a view.
    @MainActor static func pointer(to point: NSPoint, from old: NSPoint?, in window: NSWindow) {
        guard let root = window.contentView else { return }
        let now = ProcessInfo.processInfo.systemUptime
        func holds(_ area: NSTrackingArea, _ point: NSPoint?) -> Bool {
            guard let point else { return false }
            let local = root.convert(point, from: nil)
            return area.options.contains(.inVisibleRect) ? root.visibleRect.contains(local) : area.rect.contains(local)
        }
        for area in root.trackingAreas where !area.options.isDisjoint(with: [.mouseMoved, .mouseEnteredAndExited]) {
            guard let owner = area.owner as? NSResponder else { continue }
            let number = Int(bitPattern: Unmanaged.passUnretained(area).toOpaque())
            let was = holds(area, old), holdsNow = holds(area, point)
            if was != holdsNow,
               let event = NSEvent.enterExitEvent(with: holdsNow ? .mouseEntered : .mouseExited, location: point,
                                                  modifierFlags: [], timestamp: now, windowNumber: window.windowNumber,
                                                  context: nil, eventNumber: 0, trackingNumber: number, userData: nil) {
                if holdsNow { owner.mouseEntered(with: event) } else { owner.mouseExited(with: event) }
            }
            if holdsNow, area.options.contains(.mouseMoved),
               let move = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: now,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 0, pressure: 0) {
                owner.mouseMoved(with: move)
            }
        }
    }

    struct Seen: Sendable {
        /// The pointer came onto the row and left it: the store saw both.
        var entered = false, left = false
        /// The tracking areas of the rows' window, for the words of a failure: their options and their rects.
        var areas: [String] = []
        /// The hover's read had ended before the thread opened.
        var stopped = false
        /// The `after` of each read of the left thread's events by the hover, before the thread opened.
        var hoverReads: [String] = []
        /// The store kept the thread from the hover alone: the card would draw its first pages as the whole thread.
        var keptFromHover = false
        /// A hover of the task whose card shows made first pages of it.
        var shownHovered = true
        /// The reads of the threads' events, at the end.
        var reads: [Int: [String]] = [:]
        var kept: [Int: Kept] = [:]
    }

    /// The bugs that this catches: the hover reads on after the pointer left (every page of every task that it passed);
    /// the row never says that the pointer left; the store keeps the first pages as the thread, which the card would draw
    /// as the whole thread and then add the rest to (T-06: the thread comes in one frame); the thread's own first read
    /// starts again at its first page (the hover's page is lost, and read twice) or reads a page twice or leaves one out
    /// when it goes on; a card that opens while the hover's first page is on its way reads that page again (when a
    /// write answered in between, the two reads are not one, `HubReads`); a hover of the task whose card shows reads
    /// beside the card's own first read; the thread that opened after a hover is not the one that opens with none (a
    /// hover that reads pages of another size folds a script differently, `TaskActivity.append`).
    @Test func aHoverReadsOnlyWhileThePointerStaysAndTheThreadGoesOnFromItsPages() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 150) { () -> Seen in
            var seen = Seen()
            let all = [Self.left, Self.unhovered, Self.clicked, Self.shown]
            let rig = try Rig(tasks: all, held: [Self.left, Self.clicked, Self.shown])
            defer { rig.hub.stop() }
            let store = rig.store
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            let rows = Self.rows([Self.left, Self.clicked, Self.shown], store: store)
            defer { ViewHost.close(rows) }
            let beside = Self.on(3)

            // The pointer rests on a row, and leaves it while the thread's first page is on its way.
            Self.pointer(to: Self.on(0), from: nil, in: rows)
            seen.entered = ViewHost.turn(10) { !rig.reads(Self.left).isEmpty }
            Self.pointer(to: beside, from: Self.on(0), in: rows)
            seen.left = ViewHost.turn(3) { store.taskPrefetch(Self.left)?.pointer == false }
            seen.areas = rows.contentView?.trackingAreas.map { "\($0.options.rawValue) \($0.rect)" } ?? []
            // the rest of the test still runs, within the hub's 10 seconds for a read, when the row did not say it
            if !seen.left { store.leaveTask(Self.left) }
            rig.gates.open(Self.left)
            seen.stopped = rig.settled(Self.left)
            seen.hoverReads = rig.reads(Self.left)
            seen.keptFromHover = rig.kept(Self.left) != nil

            // The pointer rests on a row and its card opens while the hover's first page is on its way, after a write
            // of this Mac that the hub answered.
            Self.pointer(to: Self.on(1), from: beside, in: rows)
            ViewHost.turn(10) { !rig.reads(Self.clicked).isEmpty }
            NotificationCenter.default.post(name: HubWrites.answered, object: nil)
            store.show(.task(Self.clicked))
            // the card's first read waits for that page (`FleetStore.threadHead` ends the hover's read)
            ViewHost.turn(10) { store.taskPrefetch(Self.clicked)?.pointer == false }
            rig.gates.open(Self.clicked)
            ViewHost.turn(20) { rig.kept(Self.clicked) != nil }

            // The card of a task shows while its first read is on its way, and the pointer comes onto the task's row.
            store.show(.task(Self.shown))
            ViewHost.turn(10) { !rig.reads(Self.shown).isEmpty }
            let asks = store.taskPrefetchAsks
            Self.pointer(to: Self.on(2), from: Self.on(1), in: rows)
            ViewHost.turn(10) { store.taskPrefetchAsks > asks }      // the row asked, after its 80 ms
            seen.shownHovered = store.taskPrefetch(Self.shown) != nil
            rig.gates.open(Self.shown)
            ViewHost.turn(20) { rig.kept(Self.shown) != nil }
            Self.pointer(to: beside, from: Self.on(2), in: rows)

            // The left thread opens after its hover; then the one that no hover read.
            _ = rig.open(Self.left)
            _ = rig.open(Self.unhovered)
            for task in all {
                seen.reads[task] = rig.reads(task)
                seen.kept[task] = rig.kept(task)
            }
            return seen
        }
        let whole = ["after=0&limit=500", "after=500&limit=500", "after=1000&limit=500"]
        #expect(seen.entered, "the pointer on the row reads the thread's first page")
        #expect(seen.left, "the row tells the store that the pointer left; its window's tracking areas: \(seen.areas)")
        #expect(seen.stopped, "the hover's read ends")
        #expect(seen.hoverReads == [whole[0]], "the read stops at the end of the page on its way once the pointer left")
        #expect(!seen.keptFromHover, "the first pages alone are not kept as the thread")
        #expect(seen.reads[Self.left] == whole, "the thread goes on after the hover's page: no page twice, none left out")
        #expect(seen.reads[Self.clicked] == whole, "a card that opens while the hover's page is on its way waits for it")
        #expect(!seen.shownHovered, "a hover of the task whose card shows reads nothing: the card reads it")
        #expect(seen.reads[Self.shown] == whole && seen.reads[Self.unhovered] == whole)
        let unhovered = try #require(seen.kept[Self.unhovered])
        #expect(unhovered.cursor == Self.events)
        for task in [Self.left, Self.clicked, Self.shown] {
            #expect(seen.kept[task] == unhovered, "the thread of task \(task) is the thread that opens with no hover")
        }
        #expect(screen.stayedHis)
    }

    /// **The store keeps the first pages of at most `PageReadings.heads` threads** (the resource review of 26 November
    /// 2026): a long task that the pointer rested on and that never opens kept up to 500 events until the hub's next
    /// generation. Of the heads, the one hovered longest ago goes, but not while a read of it is on its way. The bugs that
    /// this catches: no bound, so a day of passes over a board keeps tens of thousands of events; a bound that drops a
    /// head whose page is on its way, which then is read again when its thread opens.
    @Test func theStoreKeepsTheFirstPagesOfAtMostEightThreads() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> [Int: Bool] in
            let rig = try Rig(tasks: Self.many, held: [Self.many[0]])
            defer { rig.hub.stop() }
            let store = rig.store
            // The first one's page waits at the hub; each other one reads its first page, and the pointer leaves it.
            store.prefetchTask(Self.many[0])
            ViewHost.turn(10) { !rig.reads(Self.many[0]).isEmpty }
            for task in Self.many.dropFirst() {
                store.prefetchTask(task)
                store.leaveTask(task)
                _ = rig.settled(task)
            }
            var seen: [Int: Bool] = [:]
            for task in Self.many { seen[task] = store.taskPrefetch(task) != nil }
            store.leaveTask(Self.many[0])
            rig.gates.open(Self.many[0])
            _ = rig.settled(Self.many[0])
            return seen
        }
        #expect(PageReadings.heads == 8)
        #expect(seen[Self.many[0]] == true, "the oldest head stays while its page is on its way")
        #expect(seen[Self.many[1]] == false, "the head hovered longest ago with no read on its way goes")
        #expect(Self.many.dropFirst(2).allSatisfy { seen[$0] == true }, "the others stay: \(seen)")
        #expect(screen.stayedHis)
    }

    /// **A row that the pointer passes reads nothing, also when its 80 ms end while the pointer leaves; the read of a
    /// row stops at its page when the row goes away, opens another task in its place, or its window closes, with the
    /// pointer on it** (`OpensTask`). The bugs that this catches: a dwell whose sleep ended while the main thread took
    /// the pointer's exit reads after that exit, and with no exit to come it reads the whole thread (the fault before 26
    /// November 2026, for that row); SwiftUI no longer ends the hover of a row that goes away from its window, in a window
    /// that stays or one whose content goes, and its read goes to the end; a job card's lead row that opens another task
    /// leaves the first task's read going to its thread's end. A card that closes: the next test.
    @Test func aRowThatThePointerPassesLeavesOrClosesStopsTheRead() async throws {
        struct Passed: Sendable {
            var reads: [String] = [], kept = true, gone = false, goneReads: [String] = []
            var lead = false, leadReads: [String] = [], closed = false, closedReads: [String] = []
        }
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 150) { () -> Passed in
            var seen = Passed()
            let rig = try Rig(tasks: [Self.passed, Self.gone, Self.leadBefore, Self.leadAfter, Self.closed],
                              held: [Self.gone, Self.leadBefore, Self.closed])
            defer { rig.hub.stop() }
            let store = rig.store
            let shown = Rows()
            let rows = Self.rows([Self.passed, Self.gone, Self.leadBefore], store: store, shown: shown)
            defer { ViewHost.close(rows) }
            let beside = Self.on(3)

            // The pointer comes onto a row; the main thread is busy past the row's 80 ms, and the pointer leaves then.
            // These waits are times, as no event says that the row's wait began or that nothing came after the exit: on
            // a slow Mac they can only miss the race, never fail a right build.
            Self.pointer(to: Self.on(0), from: nil, in: rows)
            ViewHost.turn(0.03)                 // the row's wait begins
            usleep(200_000)                     // its 80 ms end while the main thread is busy
            Self.pointer(to: beside, from: Self.on(0), in: rows)
            ViewHost.turn(0.5)
            _ = rig.settled(Self.passed)
            seen.reads = rig.reads(Self.passed)
            seen.kept = rig.kept(Self.passed) != nil

            // The pointer rests on a row, and the row goes away while the thread's first page is on its way.
            Self.pointer(to: Self.on(1), from: beside, in: rows)
            ViewHost.turn(10) { !rig.reads(Self.gone).isEmpty }
            shown.gone = false
            seen.gone = ViewHost.turn(3) { store.taskPrefetch(Self.gone)?.pointer == false }
            rig.gates.open(Self.gone)
            _ = rig.settled(Self.gone)
            seen.goneReads = rig.reads(Self.gone)

            // The pointer rests on a row that keeps its place and opens another task, while the first one's page is on
            // its way.
            Self.pointer(to: Self.on(2), from: Self.on(1), in: rows)
            ViewHost.turn(10) { !rig.reads(Self.leadBefore).isEmpty }
            shown.lead = Self.leadAfter
            seen.lead = ViewHost.turn(3) { store.taskPrefetch(Self.leadBefore)?.pointer == false }
            rig.gates.open(Self.leadBefore)
            _ = rig.settled(Self.leadBefore)
            seen.leadReads = rig.reads(Self.leadBefore)

            // The pointer rests on a row, and its window's content goes while the page is on its way (`ViewHost.close`).
            let card = Self.rows([Self.closed], store: store)
            Self.pointer(to: Self.on(0), from: nil, in: card)
            ViewHost.turn(10) { !rig.reads(Self.closed).isEmpty }
            ViewHost.close(card)
            seen.closed = ViewHost.turn(3) { store.taskPrefetch(Self.closed)?.pointer == false }
            rig.gates.open(Self.closed)
            _ = rig.settled(Self.closed)
            seen.closedReads = rig.reads(Self.closed)
            return seen
        }
        let first = ["after=0&limit=500"]
        #expect(seen.reads.count <= 1 && !seen.kept, "a pointer that passed reads at most a page: \(seen.reads)")
        #expect(seen.gone, "a row that goes away under the pointer counts as one that it left")
        #expect(seen.goneReads == first, "and its read stops at the end of its page")
        #expect(seen.lead, "a row that opens another task in its place counts as one that the pointer left")
        #expect(seen.leadReads == first, "and the first task's read stops at the end of its page")
        #expect(seen.closed, "a row whose window's content goes under the pointer counts as one that it left")
        #expect(seen.closedReads == first, "and its read stops at the end of its page")
        #expect(screen.stayedHis)
    }

    /// The element of this identifier in the card's panel over the window, or nil while the card does not show it.
    @MainActor private static func element(_ identifier: String, in window: NSWindow) -> NSObject? {
        var queue: [NSObject] = window.childWindows?.filter(\.isVisible).compactMap(\.contentView) ?? []
        while !queue.isEmpty {
            let object = queue.removeFirst()
            let named = NSSelectorFromString("accessibilityIdentifier")
            if object.responds(to: named), object.perform(named)?.takeUnretainedValue() as? String == identifier {
                return object
            }
            let children = NSSelectorFromString("accessibilityChildren")
            if object.responds(to: children), let kids = object.perform(children)?.takeUnretainedValue() as? [Any] {
                queue += kids.compactMap { $0 as? NSObject }
            }
        }
        return nil
    }

    /// Where an element of the accessibility tree is, in screen points.
    @MainActor private static func frame(of element: NSObject) -> NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        typealias Frame = @convention(c) (AnyObject, Selector) -> NSRect
        return element.responds(to: selector) ? unsafeBitCast(element.method(for: selector), to: Frame.self)(element, selector) : .zero
    }

    /// **A card that closes ends the hover of its task rows: an end-to-end check of the app's card path.** The pointer
    /// rests on a task row of the app's own job card, found as an assistive app finds it (`AXEnhancedUserInterface`, as
    /// `JobCardPressTests` does), and the card closes (`closeDetail`, as Esc does): the row's read stops at its page. The
    /// bug that it catches: that row's read goes on to its thread's end and keeps the thread. No single change of the
    /// hover code makes it fail alone: its break check without `FleetStore.endTaskHovers` passed (28 November 2026), as
    /// the hover also ended here by another way. Its window is off every screen, the real pointer is never on it, and
    /// the card's panel is never key in a test, so it cannot show how the app's own close ends the hover; the call is
    /// the rule that ends it there.
    @Test func aCardThatClosesEndsTheHoverOfItsTaskRows() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> (found: Bool, left: Bool, reads: [String]) in
            let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
            NSApp.accessibilitySetValue(true, forAttribute: enhanced)
            defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
            let rig = try Rig(tasks: [Self.jobLead, Self.jobNext], held: [Self.jobNext], follows: [Self.jobNext: Self.jobLead])
            defer { rig.hub.stop() }
            let store = rig.store
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            let row = "work-task-\(Self.jobNext)"
            store.show(.job("task \(Self.jobLead)", board: nil))
            ViewHost.turn(20) { Self.element(row, in: window) != nil }
            guard let panel = window.childWindows?.first(where: \.isVisible), let element = Self.element(row, in: window)
            else { return (false, false, []) }
            let place = panel.convertFromScreen(Self.frame(of: element))
            Self.pointer(to: NSPoint(x: place.midX, y: place.midY), from: nil, in: panel)
            let found = ViewHost.turn(10) { !rig.reads(Self.jobNext).isEmpty }
            store.closeDetail()
            let left = ViewHost.turn(3) { store.taskPrefetch(Self.jobNext)?.pointer == false }
            rig.gates.open(Self.jobNext)
            _ = rig.settled(Self.jobNext)
            return (found, left, rig.reads(Self.jobNext))
        }
        #expect(seen.found, "the pointer on the card's task row reads that task's first page")
        #expect(seen.left, "a card that closes ends the hover of the row that had the pointer")
        #expect(seen.reads == ["after=0&limit=500"], "and its read stops at the end of its page")
        #expect(screen.stayedHis)
    }
}
