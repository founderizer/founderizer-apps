import Foundation
import Testing
@testable import FleetCore

// Explicit test data only, in the shape of the hub's answers of owner API 1.370 (`hub.py` `state_answer`, as
// test_state_changes reads them): a whole window with its id, and the changes from it.
struct StateChangesTests {
    private let hub = URL(string: "http://hub.example:8765/")!

    private func task(_ id: Int, title: String? = nil, attempt: Any = 1) -> [String: Any] {
        ["id": id, "title": title ?? "Task \(id)", "details": "The long words of task \(id)", "done_when": "Checked",
         "needs": "none", "goal": "", "owner": "dev", "requester": "manager", "state": "working",
         "created": 100.0 + Double(id), "attempt": attempt, "restarts": 0, "nudge_level": 0, "stop_sent": 0]
    }

    private func agent(_ name: String, seen: Double) -> [String: Any] {
        let can: [String] = []
        return ["name": name, "role": name == "manager" ? "manager" : "worker", "runtime": "codex", "can": can,
                "last_seen": seen]
    }

    private func message(_ id: String, created: Double) -> [String: Any] {
        ["request_id": id, "kind": "message", "text": "Message \(id)", "event_id": 1000, "created": created,
         "client": "mac-app", "recipient": "manager"]
    }

    /// The whole window of the first read, as the hub gives it with `changes=1`: its values, and `window` last.
    private var first: [String: Any] {
        let none: [Any] = []
        let tasks: [[String: Any]] = (1...4).map { task($0) }
        let agents: [[String: Any]] = [agent("manager", seen: 990), agent("dev", seen: 991)]
        let messages: [[String: Any]] = [message("m1", created: 10), message("m2", created: 20),
                                         message("m3", created: 30)]
        return ["schema_version": 1, "db": "db", "time": 1000.0, "token": "b.1.1", "manager_flag": "fine",
                "repository": "git@example.com:shop/fleet.git", "ui_features": [StateChanges.feature],
                "tasks": tasks, "notes": none, "permissions": none, "needs": none, "reports": none, "agents": agents,
                "messages": messages, "window": "w1"]
    }

    /// The whole window of the next moment: task 2 renamed, task 3 gone, task 5 new and first; the agent dev seen
    /// again; the messages in a new order; a value that comes, one that turns from a string to null, one that goes.
    private var second: [String: Any] {
        var state = first
        let tasks: [[String: Any]] = [task(5), task(1), task(2, title: "Task 2, renamed"), task(4)]
        let agents: [[String: Any]] = [agent("manager", seen: 990), agent("dev", seen: 1002)]
        let messages: [[String: Any]] = [message("m3", created: 5), message("m1", created: 10),
                                         message("m2", created: 20)]
        state["time"] = 1003.0
        state["token"] = "b.2.4"
        state["tasks"] = tasks
        state["agents"] = agents
        state["messages"] = messages
        state["door_grant_waits"] = 1700.5
        state["manager_flag"] = NSNull()
        state["repository"] = nil
        state["window"] = "w2"
        return state
    }

    /// The changes of one list of rows: its key, its new order and its new or changed rows, and `more` beside them.
    private func rows(_ name: String, key: String = "id", order: [Any], set: [[String: Any]] = [],
                      more: [String: Any] = [:]) -> [String: Any] {
        var part: [String: Any] = ["key": key, "order": order, "set": set]
        part.merge(more) { _, new in new }
        let all: [String: Any] = [name: part]
        return ["rows": all]
    }

    /// The hub's changes from `first` to `second`, or the parts given, from the window `base` of the generation `db`.
    private func changes(base: String = "w1", db: String = "db", parts: [String: Any]? = nil) -> [String: Any] {
        let tasks: [String: Any] = ["key": "id", "order": [5, 1, 2, 4],
                                    "set": [task(5), task(2, title: "Task 2, renamed")]]
        let agents: [String: Any] = ["key": "name", "order": ["manager", "dev"], "set": [agent("dev", seen: 1002)]]
        let messages: [String: Any] = ["key": "request_id", "order": ["m3", "m1", "m2"],
                                       "set": [message("m3", created: 5)]]
        let set: [String: Any] = ["door_grant_waits": 1700.5, "manager_flag": NSNull()]
        let rows: [String: Any] = ["tasks": tasks, "agents": agents, "messages": messages]
        let all: [String: Any] = ["set": set, "rows": rows, "remove": ["repository"]]
        return ["schema_version": 1, "db": db, "time": 1003.0, "token": "b.2.4", "window": "w2", "base": base,
                "changes": parts ?? all]
    }

    private func json(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    /// The window that this Mac holds after the first read.
    private func held() throws -> StateChanges.Window {
        try #require(try StateChanges.apply(json(first), base: nil, hub: hub).window)
    }

    private func applied(_ object: [String: Any]) throws -> StateChanges.Applied {
        try StateChanges.apply(json(object), base: held(), hub: hub)
    }

    /// The same JSON: the same names, each list in the same order, and each string, number, true, false and null the
    /// same, true and false never a number (`NSNumber` compares true with 1).
    private func same(_ a: Any, _ b: Any) -> Bool {
        switch (a, b) {
        case let (a as [String: Any], b as [String: Any]):
            return Set(a.keys) == Set(b.keys) && a.allSatisfy { same($0.value, b[$0.key]!) }
        case let (a as [Any], b as [Any]):
            return a.count == b.count && zip(a, b).allSatisfy { same($0, $1) }
        case let (a as NSNumber, b as NSNumber):
            return (CFGetTypeID(a) == CFBooleanGetTypeID()) == (CFGetTypeID(b) == CFBooleanGetTypeID()) && a == b
        case let (a as String, b as String):
            return a == b
        case (is NSNull, is NSNull):
            return true
        default:
            return false
        }
    }

    /// **The changes and the window they come from are the whole window of that moment**: every value, row and order,
    /// and a value that changes its type is the hub's new value. A changed row left out, a row that left and stays, an
    /// order not followed, a value that went and stays or a value that keeps its old type would show the owner a fleet
    /// that is not the hub's, until the next whole read.
    @Test func theChangesFromTheWindowMakeTheWholeWindow() throws {
        let made = try applied(changes())
        #expect(!made.whole)
        #expect(made.window?.id == "w2")
        #expect(made.window?.db == "db")
        #expect(same(try JSONSerialization.jsonObject(with: made.data), second))
        let state = try HubState.decode(made.data)
        #expect(state.tasks.map(\.id) == [5, 1, 2, 4])
        #expect(state.tasks.first { $0.id == 2 }?.title == "Task 2, renamed")
        #expect(state.messages.map(\.request_id) == ["m3", "m1", "m2"])
        #expect(state.agents.first { $0.name == "dev" }?.last_seen == 1002)
        #expect(state.door_grant_waits == 1700.5)
        #expect(state.manager_flag == nil)
        #expect(state.time == 1003)
        #expect(state.token == "b.2.4")
        // The next changes apply to the window that these made.
        let goes: [String: Any] = ["set": [String: Any](), "rows": [String: Any](), "remove": ["door_grant_waits"]]
        let answer: [String: Any] = ["schema_version": 1, "db": "db", "time": 1006.0, "token": "b.3.4", "window": "w3",
                                     "base": "w2", "changes": goes]
        let next = try StateChanges.apply(json(answer), base: #require(made.window), hub: hub)
        var third = second
        third["door_grant_waits"] = nil
        third["time"] = 1006.0
        third["token"] = "b.3.4"
        third["window"] = "w3"
        #expect(same(try JSONSerialization.jsonObject(with: next.data), third))
    }

    /// **A whole answer is kept as it came**: its own bytes go to the decoder and to the disk, its values are the next
    /// base, and a hub before owner API 1.370, which gives no window, leaves no base.
    @Test func aWholeAnswerIsKeptAsItCame() throws {
        let data = try json(first)
        let kept = try StateChanges.apply(data, base: nil, hub: hub)
        #expect(kept.whole)
        #expect(kept.data == data)
        #expect(kept.window?.id == "w1")
        #expect(kept.window?.db == "db")
        #expect(kept.window?.hub == hub)
        // A whole answer to a read from a base that the hub no longer holds is a whole answer too.
        #expect(try StateChanges.apply(json(second), base: held(), hub: hub).window?.id == "w2")
        var older = first
        older["window"] = nil
        #expect(try StateChanges.apply(json(older), base: nil, hub: hub).window == nil)
    }

    /// **Changes from another window or generation do not apply**: applied to the window that this Mac holds, they
    /// would make a fleet that the hub never had.
    @Test func changesOfAnotherWindowOrGenerationDoNotApply() throws {
        #expect(throws: StateChanges.Failure.otherBase) { try applied(changes(base: "w0")) }
        #expect(throws: StateChanges.Failure.otherGeneration) { try applied(changes(db: "db-2")) }
        #expect(throws: StateChanges.Failure.otherBase) {
            try StateChanges.apply(json(changes()), base: nil, hub: hub)
        }
    }

    /// **A part that this build does not know does not apply**: a newer hub can say more than this build reads, and a
    /// part left out would leave a value as it was.
    @Test func aPartThatThisBuildDoesNotKnowDoesNotApply() throws {
        let moved: [String: Any] = ["set": [String: Any](), "rows": [String: Any](), "remove": [String](),
                                    "moved": ["tasks"]]
        #expect(throws: StateChanges.Failure.unknownPart("moved")) { try applied(changes(parts: moved)) }
        #expect(throws: StateChanges.Failure.unknownPart("tasks.moved")) {
            try applied(changes(parts: rows("tasks", order: [1, 2, 3, 4], more: ["moved": [2]])))
        }
        var nameless = changes()
        nameless["window"] = nil
        #expect(throws: StateChanges.Failure.unknownPart("window")) { try applied(nameless) }
    }

    /// **A row that left is gone, and a row that no side has does not apply**: the order is the whole list.
    @Test func aRowThatLeftIsGoneAndARowThatNoSideHasDoesNotApply() throws {
        let made = try applied(changes(parts: rows("tasks", order: [1, 2, 4])))
        #expect(try HubState.decode(made.data).tasks.map(\.id) == [1, 2, 4])
        #expect(throws: StateChanges.Failure.noRow("tasks")) {
            try applied(changes(parts: rows("tasks", order: [1, 9])))
        }
        #expect(throws: StateChanges.Failure.notRows("repository")) {
            try applied(changes(parts: rows("repository", order: [])))
        }
        #expect(throws: StateChanges.Failure.notRows("tasks")) {
            try applied(changes(parts: rows("tasks", order: [1], set: [["title": "no id"]])))
        }
    }

    /// The names of a list of rows by their UTF-8 bytes, which tell "René" with é as one character from "René" with e
    /// and an accent, as the hub does; Swift's == does not.
    private func names(_ data: Data, _ list: String) throws -> [[UInt8]] {
        try seen(data, list).map(\.name)
    }

    /// Each row of a list as (its name's UTF-8 bytes, its last_seen), from the JSON itself: `HubState.decode` refuses
    /// two agents whose names Swift reads as one, for a whole answer too, which is the app's rule and not this one's.
    private func seen(_ data: Data, _ list: String) throws -> [(name: [UInt8], seen: Double?)] {
        let state = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(state[list] as? [[String: Any]])
        return rows.map { (Array(($0["name"] as? String ?? "").utf8), ($0["last_seen"] as? NSNumber)?.doubleValue) }
    }

    /// **Two keys that Swift reads as one stay two rows** (the second reader and Codex, 26 November 2026): the hub keeps
    /// "René" with é as one character and with e and an accent as two agents, and a Swift dictionary would keep one.
    /// One agent would be shown twice and the other one not at all.
    @Test func twoKeysThatSwiftReadsAsOneStayTwoRows() throws {
        let composed = "Ren\u{E9}", decomposed = "Rene\u{301}"
        #expect(composed == decomposed)                     // Swift's own comparison, which the hub does not make
        let made = try applied(changes(parts: rows("agents", key: "name", order: ["manager", "dev", composed, decomposed],
                                                   set: [agent(composed, seen: 1001), agent(decomposed, seen: 1002)])))
        #expect(try names(made.data, "agents") == ["manager", "dev", composed, decomposed].map { Array($0.utf8) })
        #expect(try seen(made.data, "agents").map(\.seen) == [990, 991, 1001, 1002])
    }

    /// **A row that left beside a twin that Swift reads as one is gone, and its twin stays**: a window with both names,
    /// then changes that remove one, with no changed row. Read by Swift's ==, the base would keep one of the two under
    /// the one key, and the order could bring back the row that left.
    @Test func aRowThatLeftBesideATwinThatSwiftReadsAsOneIsGone() throws {
        let composed = "Ren\u{E9}", decomposed = "Rene\u{301}"
        var both = first
        both["agents"] = [agent("manager", seen: 990), agent(composed, seen: 1), agent(decomposed, seen: 2)]
        let window = try #require(try StateChanges.apply(json(both), base: nil, hub: hub).window)
        let made = try StateChanges.apply(json(changes(parts: rows("agents", key: "name", order: ["manager", composed]))),
                                          base: window, hub: hub)
        #expect(try names(made.data, "agents") == ["manager", composed].map { Array($0.utf8) })
        #expect(try seen(made.data, "agents").map(\.seen) == [990, 1])
    }

    /// **One key twice does not apply**: the hub never sends one, in the window's rows, in the order or in the changed
    /// rows, so such a window or such changes are not the hub's.
    @Test func oneKeyTwiceDoesNotApply() throws {
        var twice = first
        twice["agents"] = [agent("manager", seen: 990), agent("dev", seen: 1), agent("dev", seen: 2)]
        let window = try #require(try StateChanges.apply(json(twice), base: nil, hub: hub).window)
        #expect(throws: StateChanges.Failure.duplicateRow("agents")) {
            try StateChanges.apply(json(changes(parts: rows("agents", key: "name", order: ["manager", "dev"]))),
                                   base: window, hub: hub)
        }
        #expect(throws: StateChanges.Failure.duplicateRow("agents")) {
            try applied(changes(parts: rows("agents", key: "name", order: ["manager", "dev", "manager"])))
        }
        #expect(throws: StateChanges.Failure.duplicateRow("agents")) {
            try applied(changes(parts: rows("agents", key: "name", order: ["manager", "dev"],
                                            set: [agent("dev", seen: 1), agent("dev", seen: 2)])))
        }
    }

    /// **A changes answer that does not apply, or whose window does not decode, is read once more whole**: the screen
    /// gets the hub's fleet at the same read, and a hub that keeps failing is asked twice, not in a loop. A request
    /// that fails is no such answer: the read fails as before, with no second request.
    @Test func aChangesAnswerThatDoesNotApplyIsReadOnceMoreWhole() async throws {
        let base = try held()
        let other = try json(changes(base: "w0")), whole = try json(second)
        let undecodable = try json(changes(parts: rows("tasks", order: [1, 2, 3, 4], set: [task(2, attempt: "one")])))
        for (kind, answer) in [("other", other), ("undecodable", undecodable)] {
            var asked: [String?] = []
            let read = try await HubClient.changesReading(hub: hub, base: base) { from in
                asked.append(from?.id)
                return from == nil ? whole : answer
            }
            #expect(asked == ["w1", nil], "\(kind)")
            #expect(read.whole, "\(kind)")
            #expect(read.fellBack, "\(kind)")      // the store pauses changes for it (StateChanges.paused)
            #expect(read.window?.id == "w2", "\(kind)")
            #expect(read.state.tasks.map(\.id) == [5, 1, 2, 4], "\(kind)")
        }
        // Changes that apply, and a whole answer to a base that the hub no longer holds: no fall-back, no pause.
        let good = try json(changes()), missed = try json(second)
        for answer in [good, missed] {
            let read = try await HubClient.changesReading(hub: hub, base: base) { _ in answer }
            #expect(!read.fellBack)
            #expect(read.whole == (answer == missed))
        }
        var asked = 0
        do {
            _ = try await HubClient.changesReading(hub: hub, base: base) { _ in
                asked += 1
                throw URLError(.timedOut)
            }
            Issue.record("a request that failed gave a read")
        } catch is URLError {}
        #expect(asked == 1)
        asked = 0
        do {
            _ = try await HubClient.changesReading(hub: hub, base: base) { _ in
                asked += 1
                return undecodable
            }
            Issue.record("an answer that never decodes gave a read")
        } catch {}
        #expect(asked == 2)
    }

    /// **The whole window comes once a minute, and changes pause for ten minutes after a changes answer that did not
    /// apply** (the readers of 27 November 2026). Without the minute a silent error of an apply or of the hub's changes
    /// would stand for as long as the hub keeps the base; without the pause a later hub with a new shape of changes
    /// would cost two requests at each read. The clock is the Mac's uptime.
    @Test func theWholeWindowComesOnceAMinuteAndChangesPauseAfterOneThatDidNotApply() {
        let now: TimeInterval = 50_000
        #expect(StateChanges.wholeDue(lastWhole: nil, now: now))
        #expect(!StateChanges.wholeDue(lastWhole: now - 59, now: now))
        #expect(StateChanges.wholeDue(lastWhole: now - 60, now: now))
        #expect(!StateChanges.paused(failedAt: nil, now: now))
        #expect(StateChanges.paused(failedAt: now - 1, now: now))
        #expect(StateChanges.paused(failedAt: now - 599, now: now))
        #expect(!StateChanges.paused(failedAt: now - 600, now: now))
    }

    /// **A read asks for changes only from a window of this hub and generation**, and for the whole window at the
    /// minute's resync, which bounds a silent error of an apply or of the hub's changes to that minute (the reading on
    /// the disk may hold an applied window: LastStateOnDiskTests). A hub without the feature is read as before, and so
    /// is any hub while changes are paused. Each read keeps the headers of every read: presence and what this build
    /// draws.
    @Test func aReadAsksForChangesOnlyFromAWindowOfThisHubAndGeneration() throws {
        let window = try held()
        func base(_ ask: StateChanges.Ask?) -> String? {
            guard let ask else { return "as before" }
            if case .from(let held) = ask { return held.id }
            return nil
        }
        let features = [StateChanges.feature]
        let other = URL(string: "http://other.example:8765/")!
        func asks(_ features: [String], held: StateChanges.Window?, on: URL? = nil, db: String = "db",
                  wholeDue: Bool = false, paused: Bool = false) -> String? {
            base(StateChanges.ask(features: features, held: held, hub: on ?? hub, db: db, wholeDue: wholeDue,
                                  paused: paused))
        }
        #expect(asks(["live_changes"], held: window) == "as before")
        #expect(asks(features, held: window) == "w1")
        #expect(asks(features, held: nil) == nil)
        #expect(asks(features, held: window, db: "db-2") == nil)
        #expect(asks(features, held: window, on: other) == nil)
        #expect(asks(features, held: window, wholeDue: true) == nil)
        #expect(asks(features, held: window, paused: true) == "as before")
        func query(_ ask: StateChanges.Ask?) -> String? {
            guard let request = try? HubClient.stateRequest(hub, present: true, asking: ask) else { return nil }
            #expect(request.value(forHTTPHeaderField: OwnerPresence.header) == OwnerPresence.value)
            #expect(request.value(forHTTPHeaderField: AppDraws.header) == AppDraws.value)
            return request.url?.query
        }
        #expect(query(nil) == "tasks=window&rest=window")
        #expect(query(.whole) == "tasks=window&rest=window&changes=1")
        #expect(query(.from(window)) == "tasks=window&rest=window&changes=1&base=w1")
    }
}
