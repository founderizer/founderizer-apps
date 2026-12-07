import Foundation
import Testing
@testable import FleetCore

/// **An update of the hub loads no list of the history** (R24b; the agent avatars' reader, 2 December 2026). Each update
/// is a new reading, and the first read of `HubState.tasks` (or of another `CursorList`) on a reading of the cache
/// decodes the whole history of that list (`ClientStateDB.Version.complete`): 25,000 tasks on a large fleet. The views and
/// the store's work at each reading read the window, a task by its number, a task's subtasks and notes, his answer to a
/// request and his messages about a task: the window first, then one narrow read of the cache. The bugs that this
/// catches: `patching` reads the reading of before through its whole lists; a lookup by id, `hasTask`, a narrow read,
/// `sameRows`, the card's `has`, the sidebar's count of Needs you, the work in flight of an agent or a frame that changes
/// a hold loads a whole list; a narrow read misses a row of an older block, or takes the block's copy of a row that the
/// window has.
struct HistoryReadsTests {
    private func task(_ id: Int, _ state: String = "completed", owner: String = "agent-1", parent: Int? = nil) -> [String: Any] {
        var row: [String: Any] = ["id": id, "title": "Task \(id)", "details": "", "done_when": "Checked", "needs": "none",
                                  "goal": "", "owner": owner, "requester": "manager", "state": state, "created": Double(id),
                                  "attempt": 1, "restarts": 0, "nudge_level": 0, "stop_sent": 0]
        row["parent"] = parent
        return row
    }

    private func hold(_ id: Int, task: Int, _ state: String) -> [String: Any] {
        ["id": id, "task": task, "kind": "pause", "state": state, "attempt": 1]
    }

    private func message(_ id: String, at created: Double, need: Int? = nil, about task: Int? = nil) -> [String: Any] {
        var row: [String: Any] = ["request_id": id, "kind": need == nil ? "message" : "answer", "text": id,
                                  "event_id": Int(created), "created": created, "client": "mac", "recipient": "agent-1"]
        row["need_id"] = need
        row["about"] = task.map { ["task": $0] }
        return row
    }

    private func note(_ id: Int, task: Int, _ text: String) -> [String: Any] {
        ["id": id, "task": task, "agent": "agent-2", "ts": Double(id), "text": text]
    }

    private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    /// The fleet of both tests at seq 1. The window: task 10, back at work, the 100 newest tasks and an open one. 599
    /// ended tasks are in an older block, with a note of task 1 and a stop of task 5 that he did not confirm; two of his
    /// messages are in an older block of messages.
    private func fleet(in folder: URL) throws -> ClientStateDB {
        let cache = try ClientStateDB(file: folder.appendingPathComponent("state.sqlite"))
        let agents: [[String: Any]] = ["manager", "agent-1"].map {
            ["name": $0, "role": $0 == "manager" ? "manager" : "worker", "runtime": "codex", "can": []]
        }
        let shown: [[String: Any]] = [task(10, "working")] + (600...699).map { task($0) } + [task(700, "working")]
        let older: [[String: Any]] = (1...599).map { task($0, owner: "agent-2", parent: $0 == 2 ? 1 : nil) }
        let snapshot: [String: Any] = [
            "schema_version": 1, "db": "one", "seq": 1, "time": 1_000.0, "agents": agents, "tasks": shown,
            "notes": [], "permissions": [], "needs": [], "reports": [], "holds": [hold(1, task: 700, "stopped")],
            "messages": [message("cccc-3", at: 300, about: 1)],
            "older_tasks": ["before": 600, "block": 100, "mark": "t", "tasks": 599] as [String: Any],
            "older_rows": ["messages": ["before": 100, "block": 100, "mark": "m", "rows": 2] as [String: Any]]]
        try cache.applySnapshot(json(snapshot))
        let block: [String: Any] = ["db": "one", "from": 0, "mark": "t", "tasks": older, "notes": [note(1, task: 1, "Done")],
                                    "holds": [hold(2, task: 5, "not_confirmed")]]
        try cache.putBlock(json(block), db: "one", list: "tasks", from: 0, mark: "t")
        let rows: [String: Any] = ["db": "one", "from": 0, "mark": "m",
                                   "messages": [message("aaaa-1", at: 100, need: 7), message("bbbb-2", at: 200, about: 1)]]
        try cache.putBlock(json(rows), db: "one", list: "messages", from: 0, mark: "m")
        return cache
    }

    private func frame(_ seq: Int, _ changes: [[String: Any]], gone: [[String: Any]] = []) throws -> Data {
        try json(["db": "one", "since": seq - 1, "seq": seq, "reset": false, "tombstones": gone, "changes": changes])
    }

    @Test func anUpdateAndEachNarrowReadLoadNoListOfTheHistory() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = try fleet(in: folder)
        let window = try HubState.decode(cache.projection())
        let state = window.withHistory(try cache.version(.init(db: "one", seq: 1)), previous: nil, changed: nil)
        let loads = cache.completeLoads     // a first reading loads its small lists whole (its holds), once
        // One update: task 700 ends, task 701 comes under task 1 of the block, and the holds change.
        try cache.applyDelta(frame(2, [
            ["kind": "tasks", "key": "700", "value": task(700)],
            ["kind": "tasks", "key": "701", "value": task(701, "working", parent: 1)],
            ["kind": "holds", "key": "1", "value": hold(1, task: 700, "released")],
            ["kind": "holds", "key": "3", "value": hold(3, task: 701, "stopped")]]))
        let keys: [String: Set<String>] = ["tasks": ["700", "701"], "holds": ["1", "3"]]
        let patch = try HubState.decode(cache.projection(changed: keys))
        let whole = try HubState.decode(cache.projection())
        // `patching` reads the windows alone, also of a reading of the cache.
        #expect(patch.patching(state, changed: keys).windowTasks.map(\.id) == whole.windowTasks.map(\.id))
        let next = patch.patching(window, changed: keys)
            .withHistory(try cache.version(.init(db: "one", seq: 2)), previous: state, changed: keys)
        #expect(next.task(id: 1)?.title == "Task 1" && next.task(id: 10)?.state == "working")
        #expect(next.task(id: 700)?.state == "completed" && next.task(id: 9_999) == nil)
        #expect(next.hasTask() && next.hasTask(owner: "agent-2") && !next.hasTask(owner: "nobody"))
        #expect(next.subtasks(of: 1).map(\.id) == [2, 701] && next.notes(ofTask: 1).map(\.text) == ["Done"])
        #expect(next.has(.task(1)) && next.sameRows(as: next))
        #expect(next.holds?.map(\.id) == [1, 2, 3] && next.holds?.first?.state == "released")
        #expect(next.message(requestID: "AAAA-1")?.need_id == 7 && next.answers(to: 7).map(\.request_id) == ["aaaa-1"])
        #expect(next.messages(aboutTask: 1).map(\.request_id) == ["bbbb-2", "cccc-3"])
        // The sidebar's count at each update: the stop of task 5 in the block, found by its number (`ownerTasks`).
        #expect(next.needsYouCount == 1 && next.ownerTasks.map(\.id) == [5])
        #expect(next.working("agent-1").map(\.id) == [10, 701])
        #expect(cache.completeLoads == loads, "an update and the narrow reads loaded \(cache.completeLoads - loads) whole lists")
        // The whole list stays for a caller that asks for it: one load, the window's row over its copy in the block.
        #expect(next.tasks.map(\.id) == Array(1...701) && next.tasks[9].state == "working")
        #expect(cache.completeLoads == loads + 1)
    }

    /// **A reading that the store holds on screen while he scrolls stays whole** (`FleetStore.readingsRest`; the second
    /// reader of R24b): the store writes the next delta into the cache first, and the views of the reading of before
    /// draw again for up to nine seconds. The bug that this catches: each of its narrow reads finds the cache at a later
    /// cursor and gives the window alone, so an old task's card loses its task, its notes and his messages about it, and
    /// a badge its mark; or a read takes a row of the later delta, or the window's row of a task over the reading's own.
    @Test func aReadingHeldWhileTheCacheTakesTheNextDeltaReadsItsOwnRows() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = try fleet(in: folder)
        let window = try HubState.decode(cache.projection())
        let held = window.withHistory(try cache.version(.init(db: "one", seq: 1)), previous: nil, changed: nil)
        let whole = window.withHistory(try cache.version(.init(db: "one", seq: 1)), previous: nil, changed: nil)
        let loads = cache.completeLoads
        // Task 3 of the block comes back to work, task 10 ends, task 699 leaves, and a subtask, a note and a message come.
        try cache.applyDelta(frame(2, [
            ["kind": "tasks", "key": "3", "value": task(3, "working", owner: "agent-2")],
            ["kind": "tasks", "key": "10", "value": task(10)],
            ["kind": "tasks", "key": "701", "value": task(701, "working", parent: 1)],
            ["kind": "notes", "key": "2", "value": note(2, task: 1, "Again")],
            ["kind": "messages", "key": "dddd-4", "value": message("dddd-4", at: 400, about: 1)]],
            gone: [["kind": "tasks", "key": "699"]]))
        #expect(held.task(id: 3)?.state == "completed" && held.task(id: 10)?.state == "working")
        #expect(held.task(id: 699) != nil && held.task(id: 701) == nil && held.hasTask(owner: "agent-2"))
        #expect(held.subtasks(of: 1).map(\.id) == [2] && held.notes(ofTask: 1).map(\.text) == ["Done"])
        #expect(held.messages(aboutTask: 1).map(\.request_id) == ["bbbb-2", "cccc-3"])
        #expect(held.message(requestID: "AAAA-1")?.need_id == 7 && held.answers(to: 7).map(\.request_id) == ["aaaa-1"])
        #expect(cache.completeLoads == loads, "the held reading loaded \(cache.completeLoads - loads) whole lists")
        // Its whole list: its own window with the block's rows, also at the later cursor.
        #expect(whole.tasks.map(\.id) == Array(1...700) && whole.tasks[2].state == "completed" && whole.tasks[9].state == "working")
        // Other logins hold the cache now: the reading keeps its window alone.
        try cache.applyDelta(frame(3, [["kind": "header", "key": "mask", "value": "other"]]))
        #expect(held.task(id: 3) == nil && held.task(id: 10) != nil)
    }

    /// **The agent's table of tasks reads the board's reading of the agent** (`AgentTaskTable.entries` with the store's
    /// cache, as `AgentTasksModal` and `AgentTasksPage` call it; the second reader of R24b, round 3): its rows read
    /// `jobs(of:)` and `ownerWaits`, which read every task, and the modal or the agent's tab Tasks drew them at each
    /// update of the hub. The bugs that this catches: the table reads the store's reading whole again, or its narrow
    /// reading misses a row of the whole one: a routine result of the period in an older block, the old first task of a
    /// job, a task that waits for him (his request, a stop), an agent's part of another agent's job, or the spend of a
    /// task before the period (24 hours, 7, 30 and 90 days, with and without the spend that no row has).
    @Test func theAgentsTableOfTasksLoadsNoListAndHasEachRowOfTheWholeReading() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = try ClientStateDB(file: folder.appendingPathComponent("state.sqlite"))
        let day = 86_400.0, now = 100 * day
        // A task's row, made `days` days into the fleet, with its links.
        func at(_ days: Double, _ row: [String: Any], _ links: [String: Any] = [:]) -> [String: Any] {
            var row = row.merging(links) { $1 }
            row["created"] = days * day
            return row
        }
        // An older block: a routine result each day, of agent-1 and of agent-2 (each third); task 31 failed, task 32 was
        // canceled, and task 8 has a stop that he did not confirm.
        let older: [[String: Any]] = (1...60).map { id in
            at(Double(id) + 0.5, task(id, id == 31 ? "failed" : id == 32 ? "canceled" : "completed",
                                      owner: id % 3 == 0 ? "agent-2" : "agent-1"))
        }
        // The window: results of the last day and of two weeks ago, open work (task 102, which agent-2's task 106
        // joins), a task that waits on his request 7, and later tasks of the jobs of the old tasks 5 and 7.
        let shown: [[String: Any]] = [
            at(99.5, task(100)), at(85.5, task(101)), at(97, task(102, "working")),
            at(50, task(103, "submitted"), ["waiting_on": "N-7"]), at(96, task(104, "working"), ["job": 5]),
            at(40, task(105), ["follows": 7]), at(98, task(106, "working", owner: "agent-2"), ["job": 102])]
        let agents: [[String: Any]] = ["manager", "agent-1", "agent-2"].map {
            ["name": $0, "role": $0 == "manager" ? "manager" : "worker", "runtime": "codex", "can": []]
        }
        let need: [String: Any] = ["id": 7, "title": "Pick an account", "why": "", "todo": "", "raised": 9.0, "by": "manager"]
        let snapshot: [String: Any] = [
            "schema_version": 1, "db": "one", "seq": 1, "time": now, "agents": agents, "tasks": shown, "notes": [],
            "permissions": [], "needs": [need], "reports": [], "messages": [], "holds": [hold(1, task: 8, "not_confirmed")],
            "older_tasks": ["before": 100, "block": 100, "mark": "t", "tasks": 60] as [String: Any]]
        try cache.applySnapshot(json(snapshot))
        let block: [String: Any] = ["db": "one", "from": 0, "mark": "t", "tasks": older]
        try cache.putBlock(json(block), db: "one", list: "tasks", from: 0, mark: "t")
        let window = try HubState.decode(cache.projection())
        let reading = window.withHistory(try cache.version(.init(db: "one", seq: 1)), previous: nil, changed: nil)
        let whole = window.withHistory(try cache.version(.init(db: "one", seq: 1)), previous: nil, changed: nil)
        let loads = cache.completeLoads
        // The spend of agent-1's tasks 20 (before each period but 90 days) and 100, of agent-2's task 21, and of a task
        // that the fleet has no more.
        let spend = TaskCostBreakdown(series: TaskTokenSeries(db: "one", zone: "UTC", rows: [20, 21, 100, 9_999].map {
            TaskTokenSeries.Row(day: "d", task: $0, model: nil, input: $0, cache_read: 0, cache_write: 0, output: 0,
                                calls: 1, cost: nil)
        }), days: ["d"])
        let utc = try #require(TimeZone(identifier: "UTC"))
        func table(_ state: HubState, _ narrow: ClientStateDB?, _ days: Int, _ orphans: Bool) -> [AgentTaskTable.Entry] {
            AgentTaskTable.entries(agent: "agent-1", state: state, cache: narrow, breakdown: spend, periodDays: days,
                                   sort: .when, ascending: false, includeOrphanSpend: orphans, zone: utc, now: now)
        }
        // What a row shows and opens, with the tasks of its job.
        func rows(_ entries: [AgentTaskTable.Entry]) -> [String] {
            entries.map { (e) -> String in
                let job = e.job?.tasks.map(\.id) ?? []
                let subtasks = e.subtasks.map { "\($0.id) \($0.symbol) \($0.tint) \($0.statusWords) \($0.totals.tokens)" }
                let marks = "\(e.column) \(e.isFailed) \(e.symbol) \(e.tint) \(e.statusWords)"
                let words = "\(e.needsWords ?? "-") \(e.failedWords ?? "-") \(e.duration?.text ?? "-") \(e.whenTime ?? -1)"
                return "\(e.id) \(e.title) \(e.task?.id ?? 0) \(job) \(subtasks) \(marks) \(words) \(e.totals.tokens)"
            }
        }
        let cases = [1, 7, 30, 90].flatMap { days in [false, true].map { (days, $0) } }
        let narrow = cases.map { table(reading, cache, $0.0, $0.1) }
        #expect(cache.completeLoads == loads, "the agent's table loaded \(cache.completeLoads - loads) whole lists")
        // 7 days with the spend that no row has: what waits for him, the jobs of open work, agent-1's part of agent-2's
        // job, the old task with spend and the result of the last day; the spend of agent-2's task and of a task gone.
        #expect(Set(narrow[3].map(\.id)) == ["task 8", "task 20", "task 100", "task 102 of agent-1", "task 103", "task 5",
                                             "task-21", "task-9999"])
        #expect(narrow[7].count > narrow[3].count + 20)
        let all = cases.map { rows(table(whole, nil, $0.0, $0.1)) }
        #expect(narrow.map(rows) == all)
        #expect(cache.completeLoads > loads, "the whole reading, which the table read at each update, loaded nothing")
    }

    /// CLI-06: Version invalidates on nil-mask snapshot, ABA mask reuse, and removeBlocks; delta mask change wipes history.
    @Test func versionInvalidatesOnNilMaskABARemoveBlocksAndDeltaMaskWipesHistory() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cli06-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = try ClientStateDB(file: folder.appendingPathComponent("state.sqlite"))
        func snap(_ seq: Int, mask: String?) throws -> Data {
            var obj: [String: Any] = [
                "schema_version": 1, "db": "one", "seq": seq, "time": 1000.0,
                "agents": [], "tasks": [task(100, "working")], "notes": [], "permissions": [],
                "needs": [], "reports": [], "messages": [], "holds": []
            ]
            if let mask { obj["mask"] = mask }
            return try json(obj)
        }
        let block = try json(["db": "one", "from": 0, "mark": "t", "tasks": [task(1, "completed")]])

        // 1. nil == nil bypass: a second snapshot with mask == nil wipes history and must invalidate held Version.
        try cache.applySnapshot(snap(1, mask: nil))
        try cache.putBlock(block, db: "one", list: "tasks", from: 0, mark: "t", mask: nil)
        let vNil = try cache.version(.init(db: "one", seq: 1))
        try cache.applySnapshot(snap(2, mask: nil))
        #expect(throws: ClientStateDB.Failure.self) { _ = try vNil.complete(FleetTask.self, kind: "tasks") }

        // 2. ABA mask collision ("m1" -> "m2" -> "m1") must still invalidate a Version opened at the first "m1".
        try cache.applySnapshot(snap(3, mask: "m1"))
        try cache.putBlock(block, db: "one", list: "tasks", from: 0, mark: "t", mask: "m1")
        let vABA = try cache.version(.init(db: "one", seq: 3))
        try cache.applySnapshot(snap(4, mask: "m2"))
        try cache.applySnapshot(snap(5, mask: "m1"))
        #expect(throws: ClientStateDB.Failure.self) { _ = try vABA.complete(FleetTask.self, kind: "tasks") }

        // 3. Additive putBlock of a new block keeps active Version alive, while replacing an existing block or removeBlocks invalidates it.
        try cache.applySnapshot(snap(6, mask: "m1"))
        try cache.putBlock(block, db: "one", list: "tasks", from: 0, mark: "t", mask: "m1")
        let vAdd = try cache.version(.init(db: "one", seq: 6))
        let block2 = try json(["db": "one", "from": 100, "mark": "t2", "tasks": [task(2, "completed")]])
        try cache.putBlock(block2, db: "one", list: "tasks", from: 100, mark: "t2", mask: "m1")
        #expect(try vAdd.complete(FleetTask.self, kind: "tasks").map(\.id).contains(1))
        try cache.putBlock(block, db: "one", list: "tasks", from: 0, mark: "t", mask: "m1")
        #expect(throws: ClientStateDB.Failure.self) { _ = try vAdd.complete(FleetTask.self, kind: "tasks") }

        let vRem = try cache.version(.init(db: "one", seq: 6))
        try cache.removeBlocks(db: "one", list: "tasks", blocks: [0])
        #expect(throws: ClientStateDB.Failure.self) { _ = try vRem.complete(FleetTask.self, kind: "tasks") }

        // 4. applyDelta changing header.mask must wipe history, block_marks, and history_heads.
        try cache.putBlock(block, db: "one", list: "tasks", from: 0, mark: "t", mask: "m1")
        try cache.indexed(db: "one", list: "tasks", mark: "t")
        let vMask = try cache.version(.init(db: "one", seq: 6))
        try cache.applyDelta(frame(7, [["kind": "header", "key": "mask", "value": "m2"]]))
        #expect(try cache.blockMarks(list: "tasks").isEmpty)
        #expect(try cache.indexedHeads().isEmpty)
        #expect(try cache.boardPage(state: "completed", limit: 10).isEmpty)
        #expect(throws: ClientStateDB.Failure.self) { _ = try vMask.complete(FleetTask.self, kind: "tasks") }
    }
}
