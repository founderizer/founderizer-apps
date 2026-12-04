import Foundation
import os
import Testing
@testable import FleetCore

/// **The reads of the cache take the index of their field, never wait for its writer, and keep the board's rows of the
/// older blocks** (Slice 1). The bugs that these catch: a narrow read that scans every row of its kind (its partial
/// index not named); a read that waits for a write's commit, or sees a write before it; a kept board that differs from
/// SQL's (a task, its order or state, a count, a lane's page, a request or a message), that outlives a change of the
/// blocks, or that keeps rows of other logins in memory; a timeline that reads a page again at each draw, or decodes a
/// row as the wrong type.
struct ClientStatePerfTests {
    private static let day = 86_400.0
    private struct Shown: Decodable { let id: Int }

    private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    private func task(_ id: Int, _ state: String, owner: String, day: Double, _ more: [String: Any] = [:]) -> [String: Any] {
        var row: [String: Any] = ["id": id, "title": "Task \(id)", "details": "", "done_when": "Checked", "needs": "none",
                                  "goal": "", "owner": owner, "requester": "manager", "state": state, "created": day * Self.day,
                                  "attempt": 1, "restarts": 0, "nudge_level": 0, "stop_sent": 0]
        if state != "submitted" { row["started"] = day * Self.day; row["last_activity"] = day * Self.day + 60 }
        return row.merging(more) { $1 }
    }

    private func message(_ id: String, at created: Double) -> [String: Any] {
        ["request_id": id, "kind": "message", "text": id, "event_id": Int(created), "created": created, "client": "mac", "recipient": "agent-1"]
    }

    /// The window: 100 tasks, and three of the block's back at work; a stop of a routine result, his request and a message.
    private func snapshot(_ seq: Int, mask: String) throws -> Data {
        let states = ["working", "submitted", "completed", "failed"]
        var shown: [[String: Any]] = (2_001...2_100).map { (id: Int) -> [String: Any] in
            task(id, states[id % 4], owner: id % 2 == 0 ? "agent-1" : "agent-2", day: 80 + Double(id - 2_000) / 100,
                 id % 4 == 2 ? ["accepted": 1] : [:])
        }
        shown += [task(4, "working", owner: "agent-1", day: 80), task(6, "completed", owner: "agent-2", day: 80, ["accepted": 1]),
                  task(9, "failed", owner: "agent-1", day: 80, ["job": 8])]
        let agents: [[String: Any]] = ["manager", "agent-1", "agent-2"].map {
            ["name": $0, "role": $0 == "manager" ? "manager" : "worker", "runtime": "codex", "can": [String]()]
        }
        let need: [String: Any] = ["id": 7, "title": "Pick", "why": "", "todo": "", "raised": 9.0, "by": "manager", "ask": "ask-3"]
        return try json(["schema_version": 1, "db": "one", "seq": seq, "mask": mask, "time": 81 * Self.day, "agents": agents,
                         "tasks": shown, "notes": [], "permissions": [], "reports": [], "outcomes": [], "needs": [need],
                         "messages": [message("ask-1", at: 50)],
                         "holds": [["id": 1, "task": 12, "kind": "pause", "state": "stopped", "attempt": 1] as [String: Any]]])
    }

    /// 2,000 tasks in an older block: 500 routine results, 500 results of the jobs that those begin (40 asks), failed
    /// tasks, follow-ups and open ones; and his messages of the 40 asks in an older block of messages.
    private func fleet(in folder: URL) throws -> ClientStateDB {
        let cache = try ClientStateDB(file: folder.appendingPathComponent("state.sqlite"))
        try cache.applySnapshot(snapshot(1, mask: "a"))
        let older = (1...2_000).map { id -> [String: Any] in
            let owner = id % 3 == 0 ? "agent-2" : "agent-1", day = Double(id) / 25
            switch id % 4 {
            case 0: return task(id, "completed", owner: owner, day: day, ["accepted": 1])
            case 1: return task(id, "completed", owner: owner, day: day, ["job": id - 1, "ask": "ask-\(id % 40)"])
            case 2: return task(id, id % 8 == 2 ? "failed" : "submitted", owner: owner, day: day)
            default: return task(id, "working", owner: owner, day: day, id % 8 == 3 ? ["follows": id - 3] : [:])
            }
        }
        try cache.putBlock(json(["db": "one", "from": 0, "mark": "t", "tasks": older]), db: "one", list: "tasks", from: 0,
                           mark: "t", mask: "a")
        try cache.putBlock(json(["db": "one", "from": 0, "mark": "m", "messages": (0..<40).map { message("ask-\($0)", at: Double($0)) }]),
                           db: "one", list: "messages", from: 0, mark: "m", mask: "a")
        return cache
    }

    /// The board in each way that the app reads it, kept and from every row: the same tasks, counts, requests, and messages.
    private func expectSameBoards(_ cache: ClientStateDB, _ when: String, every: Bool) throws {
        let state = try HubState.decode(cache.projection())
        let agents: [String?] = every ? [nil, "agent-1"] : [nil]
        let pages: [[ActivityColumn: Int]] = every ? [[:], [.waiting: 3, .inProgress: 2]] : [[.waiting: 3, .inProgress: 2]]
        for period in [ActivityPeriod.all, .week] { for agent in agents { for folded in [false, true] { for limits in pages {
            func board(everyRow: Bool, includeFoldedCount: Bool = true) throws -> String {
                let read = try cache.boardReading(state, period: period, since: nil, agent: agent, includeFolded: folded,
                                                  limits: limits, including: [16, 2_001],
                                                  includeFoldedCount: includeFoldedCount, everyRow: everyRow)
                let lanes = read.deferred.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key) \($0.value)" }
                let tasks = read.state.tasks.map { "\($0.id) \($0.state)" }.sorted()
                let msgs = read.state.messages.map(\.request_id).sorted()
                return "\(tasks) \(read.folded) \(lanes) \(read.state.needs.map(\.id)) \(msgs)"
            }
            #expect(try board(everyRow: false) == board(everyRow: true),
                    "\(when): \(period) \(agent ?? "every agent") \(folded) \(limits)")
        }}}}
        // `includeFoldedCount: false` skips the folded count (`folded == 0`) while keeping identical tasks, needs, and messages.
        let full = try cache.boardReading(state, including: [16, 2_001], includeFoldedCount: true)
        let withoutCount = try cache.boardReading(state, including: [16, 2_001], includeFoldedCount: false)
        #expect(withoutCount.folded == 0)
        #expect(withoutCount.state.tasks.map(\.id).sorted() == full.state.tasks.map(\.id).sorted())
        #expect(withoutCount.state.needs.map(\.id) == full.state.needs.map(\.id))
        #expect(withoutCount.state.messages.map(\.request_id).sorted() == full.state.messages.map(\.request_id).sorted())
    }

    @Test func eachNarrowReadSearchesTheIndexOfItsField() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = try ClientStateDB(file: folder.appendingPathComponent("state.sqlite"))
        let tables = ["tasks": "tasks", "notes": "related", "permissions": "related", "messages": "rows", "reports": "rows"]
        for (kind, field) in ClientStateDB.narrow {
            let plans = try cache.narrowPlans(kind: kind, field: field)
            for table in [tables[kind] ?? kind, "history"] {
                let index = ClientStateDB.narrowIndex(table, kind: kind, field: field)
                #expect(plans.contains { $0.contains("USING INDEX \(index) (<expr>=?") }, "\(kind).\(field): \(plans)")
            }
            #expect(!plans.contains { $0.contains("PRIMARY KEY (kind=?)") }, "\(kind).\(field) reads its whole kind: \(plans)")
        }
    }

    @Test func theKeptBoardIsSQLsBoardAcrossADeltaABlockAndOtherLogins() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = try fleet(in: folder)
        try expectSameBoards(cache, "cold, then warm", every: true)
        #expect(cache.cachedOlderCount >= 1_500, "the board kept older rows in memory: \(cache.cachedOlderCount)")
        // One task of the window changes: the older rows stay decoded across deltas.
        let decodesBeforeDelta = cache.cardDecodes
        let change: [String: Any] = ["kind": "tasks", "key": "2001",
                                     "value": task(2_001, "completed", owner: "agent-2", day: 81, ["accepted": 1])]
        try cache.applyDelta(json(["db": "one", "since": 1, "seq": 2, "reset": false, "tombstones": [], "changes": [change]]))
        try expectSameBoards(cache, "after a delta", every: false)
        #expect(cache.cardDecodes == decodesBeforeDelta, "delta re-decoded older cards")
        // A new block: its tasks are on the board at once.
        let block = [task(3_001, "completed", owner: "agent-1", day: 81, ["accepted": 1]),
                     task(3_002, "working", owner: "agent-1", day: 81, ["job": 3_001]), task(3_003, "submitted", owner: "agent-2", day: 81)]
        try cache.putBlock(json(["db": "one", "from": 3_000, "mark": "u", "tasks": block]), db: "one", list: "tasks",
                           from: 3_000, mark: "u", mask: "a")
        try expectSameBoards(cache, "after a block", every: false)
        // Other logins: the blocks leave the file, and each row decoded from them leaves memory at that commit.
        try cache.applySnapshot(snapshot(3, mask: "b"))
        #expect(cache.cachedOlderCount == 0, "older rows lingered in memory after mask change: \(cache.cachedOlderCount)")
        try expectSameBoards(cache, "other logins", every: false)
    }

    @Test func aReadNeverWaitsForTheWriterAndSeesOnlyWhatItCommitted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = try fleet(in: folder)
        let state = try HubState.decode(cache.projection())
        let cursor = try #require(try cache.cursor())
        let version = try cache.version(cursor)
        let reading: @Sendable () throws -> String = {
            let board = try cache.boardReading(state)
            let seq = try cache.cursor()?.seq ?? -1
            let chat = try cache.chatPageTyped(agent: "agent-1", limit: 5).map(\.kind)
            let task = try version.one(Shown.self, kind: "tasks", key: "9")?.id ?? 0
            let tasks = try cache.summary().tasks
            return "\(seq) \(chat) \(board.state.tasks.count) \(board.folded) \(task) \(tasks)"
        }
        let before = try reading()
        let said = OSAllocatedUnfairLock<String?>(initialState: nil)
        try cache.whileWriting {
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                let words = (try? reading()) ?? "a read failed"
                said.withLock { $0 = words }
                done.signal()
            }
            #expect(done.wait(timeout: .now() + 10) == .success, "a read waited for the writer's open write")
        }
        #expect(said.withLock { $0 } == before)
    }

    @Test func aTimelineReadsEachPageAndCountOnceAndEachRowAsItsKind() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = try ClientStateDB(file: folder.appendingPathComponent("state.sqlite"))
        let reports = (1...6).map { (id: Int) -> [String: Any] in
            ["id": id, "agent": id <= 3 ? "agent-1" : "manager", "text": "Report \(id)", "about": "", "created": Double(id <= 3 ? 2 * id : id)]
        }
        try cache.applySnapshot(json(["db": "one", "seq": 1, "tasks": [], "needs": [], "agents": [], "reports": reports,
                                      "messages": (1...3).map { message("m\($0)", at: Double(2 * $0 - 1)) }]))
        let timeline = ChatTimeline(database: cache)
        let reads = cache.chatReads
        let chat = timeline.entries(for: "agent-1").map(\.id)
        #expect(chat == ["message-m1", "report-1", "message-m2", "report-2", "message-m3", "report-3"])
        #expect(timeline.entries(for: "agent-1").map(\.id) == chat
                && timeline.entries(for: "agent-1", limit: 2).map(\.id) == ["message-m3", "report-3"])
        #expect(timeline.count(for: "agent-1") == 6)
        #expect(cache.chatReads == reads + 1, "one chat was read \(cache.chatReads - reads) times")
        // A chat longer than its page: its count is one read, once.
        #expect(timeline.entries(for: "manager", limit: 2).map(\.id) == ["report-5", "report-6"])
        #expect(timeline.count(for: "manager") == 3 && timeline.count(for: "manager") == 3)
        #expect(cache.chatReads == reads + 3)
    }
}
