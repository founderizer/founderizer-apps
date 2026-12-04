import Foundation
import SQLite3
import Testing
@testable import FleetCore

/// **The Mac's reads of the board and of the chats keep their time while the fleet's history grows** (R24, the Mac's
/// half). The Mac reads the board at each reading of the hub (`FleetStore.boardState`), the board's filter its owners and
/// each chat its count at each draw; each of them counted, or decoded, every row of the whole history each time.
/// Synthetic data only.
@Suite(.serialized) struct BoardScaleTests {
    private static let now = 1_790_000_000.0
    private static let agents = ["ops", "dev", "sales"]

    /// One task as the hub writes it, with `more` over the common fields, its moves `age` seconds earlier.
    private static func task(_ id: Int, _ state: String, owner: String?, _ more: String = "", age: Double = 0) -> String {
        let at = now - Double(100_000 - id) - age
        let who = owner.map { #""owner":"\#($0)","# } ?? #""owner":"","#
        return #"{"id":\#(id),"title":"Task \#(id)","details":"","done_when":"Checked","needs":"none","goal":"",\#(who)"requester":"manager","state":"\#(state)","created":\#(at - 60),"started":\#(at),"last_activity":\#(at),"attempt":1,"restarts":0,"nudge_level":0,"stop_sent":0\#(more)}"#
    }

    /// A mix of the board's kinds of task, by id: routine results (completed or canceled, unlinked), results of jobs
    /// and of what he asked for, failed tasks, and open ones.
    private static func mixed(_ id: Int, age: Double = 0) -> String {
        let owner = agents[id % agents.count]
        switch id % 10 {
        case 0, 1, 2, 3: return task(id, "completed", owner: owner, #","accepted":1"#, age: age)
        case 4: return task(id, "canceled", owner: owner, age: age)
        case 5: return task(id, "completed", owner: owner, #","accepted":1,"job":\#(max(1, id - 5))"#, age: age)
        case 6: return task(id, "completed", owner: owner, #","accepted":1,"ask":"m\#(id)""#, age: age)
        case 7: return task(id, "failed", owner: owner, age: age)
        case 8: return task(id, "completed", owner: owner, #","accepted":0"#, age: age)
        default: return task(id, id % 20 == 9 ? "working" : "submitted", owner: owner, age: age)
        }
    }

    /// A task of the time check's older blocks: `mixed`'s, or when `aged` a routine result a month old (`mixed`'s where
    /// it is one, else a completed and accepted task with no link), so that those blocks grow by routine results. Those
    /// are not most of a real history: on one fleet's cache, 19 % of the older tasks were routine results and 81 % cards
    /// (reader B of R24). `cardHeavy` is the history of that shape, for the check of the work.
    private static func older(_ id: Int, aged: Bool) -> String {
        guard aged else { return mixed(id) }
        return id % 10 < 5 ? mixed(id, age: 30 * 86_400)
            : task(id, "completed", owner: agents[id % agents.count], #","accepted":1"#, age: 30 * 86_400)
    }

    /// A task of the work check's older blocks, of a real history's shape (reader B of R24: on one fleet's cache 81 % of
    /// the older tasks were cards), by id: routine results (0 and 1; links name each 0), results of jobs and subtasks
    /// whose job, parent or follows link names a task of their ten (2 to 5), results of what he asked for, whose
    /// messages the older blocks hold (6 and 7), a failed task (8) and a result that he did not accept (9), whose job is
    /// an id that no block holds (a key that the cache looks for once in each write of the blocks). No open task:
    /// the window holds each one. When `aged`, its moves are a month old. The owner goes by the id's last three digits,
    /// so that the newest older tasks have the same owners with 1,000 and with 20,000 older tasks.
    private static func cardHeavy(_ id: Int, aged: Bool) -> String {
        let owner = agents[id % 1_000 % agents.count], age = aged ? 30 * 86_400.0 : 0, ten = id - id % 10
        switch id % 10 {
        case 0: return task(id, "completed", owner: owner, #","accepted":1"#, age: age)
        case 1: return task(id, "canceled", owner: owner, age: age)
        case 2: return task(id, "completed", owner: owner, #","accepted":1,"job":\#(ten)"#, age: age)
        case 3: return task(id, "completed", owner: owner, #","accepted":1,"job":\#(ten + 2)"#, age: age)
        case 4: return task(id, "completed", owner: owner, #","accepted":1,"parent":\#(ten + 3)"#, age: age)
        case 5: return task(id, "failed", owner: owner, #","follows":\#(ten + 2)"#, age: age)
        case 6, 7: return task(id, "completed", owner: owner, #","accepted":1,"ask":"a\#(id)""#, age: age)
        case 8: return task(id, "failed", owner: owner, age: age)
        default: return task(id, "completed", owner: owner, #","accepted":0,"job":\#(id + 1_000_000)"#, age: age)
        }
    }

    /// The lines of SQLite's `plan` that read the older blocks (`history`, as `h`) other than by a key, by the index of
    /// moves from a moment on, or by the index of open tasks for one state: each of those walks every older row of its
    /// kind, so its time grows with the fleet's age.
    private static func walks(_ plan: [String]) -> [String] {
        plan.filter { line in
            line.range(of: #"^(SCAN|SEARCH|BLOOM FILTER ON) (h|history)( |$)"#, options: .regularExpression) != nil
                && line != "SEARCH h USING PRIMARY KEY (kind=? AND key=?)"
                && line.range(of: #"^SEARCH h USING (COVERING )?INDEX history_board_(done \(<expr>>\?\)|open \(<expr>=\?\))$"#,
                              options: .regularExpression) == nil
        }
    }

    /// A report of an agent's chat, and a message of his to an agent, each with the fields that the app's models need
    /// (`ManagerReport`, `OwnerMessage`): the scale's snapshot is decoded as a reading of the hub.
    private static func report(_ id: Int) -> String {
        #"{"id":\#(id),"agent":"\#(agents[id % 3])","created":\#(id),"text":"Report \#(id)","about":""}"#
    }
    private static func message(_ id: Int) -> String { message("r\(id)", created: id) }
    /// A message of his with the request id `name`, and the first message of the earlier ask that it goes on with.
    private static func message(_ name: String, created: Int, ask: String? = nil) -> String {
        let more = ask.map { #","ask":"\#($0)""# } ?? ""
        return #"{"request_id":"\#(name)","recipient":"\#(agents[created % 3])","kind":"message","created":\#(created),"text":"Message \#(name)","event_id":\#(created),"client":"mac"\#(more)}"#
    }

    private static func snapshot(db: String = "board", seq: Int, mask: String = "a", tasks: [String], messages: [String] = [],
                                 reports: [String] = []) -> Data {
        let team = (["manager"] + agents).map {
            #"{"name":"\#($0)","role":"\#($0 == "manager" ? "manager" : "worker")","runtime":"codex","can":[]}"#
        }.joined(separator: ",")
        let rows = #""messages":[\#(messages.joined(separator: ","))],"reports":[\#(reports.joined(separator: ","))]"#
        return Data(#"{"schema_version":1,"db":"\#(db)","seq":\#(seq),"mask":"\#(mask)","time":\#(now),"agents":[\#(team)],"tasks":[\#(tasks.joined(separator: ","))],"holds":[],"outcomes":[],"notes":[],"needs":[],"permissions":[],\#(rows)}"#.utf8)
    }

    /// An older block of `list` (tasks, messages or reports) with these rows.
    private static func block(db: String = "board", list: String = "tasks", from: Int, rows: [String]) -> Data {
        Data(#"{"db":"\#(db)","from":\#(from),"mark":"m","\#(list)":[\#(rows.joined(separator: ","))]}"#.utf8)
    }

    /// A change of the window: `changes` as (kind, key, value), and the tombstones as (kind, key).
    private static func delta(since: Int, changes: [(String, String, String)] = [], gone: [(String, String)] = []) -> Data {
        let changed = changes.map { #"{"kind":"\#($0.0)","key":"\#($0.1)","value":\#($0.2)}"# }.joined(separator: ",")
        let tombstones = gone.map { #"{"kind":"\#($0.0)","key":"\#($0.1)"}"# }.joined(separator: ",")
        return Data(#"{"db":"board","since":\#(since),"seq":\#(since + 1),"reset":false,"changes":[\#(changed)],"tombstones":[\#(tombstones)]}"#.utf8)
    }

    private static func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    /// The tasks of a board's reading as their ids, owners and states, and its messages as their request ids and
    /// moments, each in order: an older row kept from an earlier write of the older blocks, or one that takes the place
    /// of the window's row, has the id of that row, not its owner, its state or its moment.
    private static func rows(_ reading: HubState) -> [String] {
        reading.tasks.map { "\($0.id) \($0.owner) \($0.state)" }.sorted()
            + reading.messages.map { "\($0.request_id) \($0.created)" }.sorted()
    }

    /// Each kept count against the same count of every row: the folded results of every owner and of each one, the
    /// board's owners, and each chat's rows.
    private static func expectSameCounts(_ cache: ClientStateDB, _ step: String,
                                         sourceLocation: SourceLocation = #_sourceLocation) throws {
        for agent in [nil, "ops", "dev", "sales"] as [String?] {
            let kept = try cache.foldedCount(agent: agent), full = try cache.foldedByFullCount(agent: agent)
            #expect(kept == full, "\(step), folded of \(agent ?? "every owner"): kept \(kept), every row \(full)",
                    sourceLocation: sourceLocation)
        }
        #expect(try cache.boardOwners().sorted() == cache.boardOwnersOfEveryRow().sorted(), "\(step), the owners",
                sourceLocation: sourceLocation)
        for agent in ["manager"] + agents {
            let kept = try cache.chatCount(agent: agent), full = try cache.chatCountOfEveryRow(agent: agent)
            #expect(kept == full, "\(step), the chat of \(agent): kept \(kept), every row \(full)", sourceLocation: sourceLocation)
        }
        // the board itself, with the kept cards of the older blocks: made again after each write of the blocks
        guard let cursor = try cache.cursor() else { return }
        let state = try HubState.decode(Self.snapshot(db: cursor.db, seq: Int(cursor.seq), tasks: []))
        for limits in [[:], [ActivityColumn.waiting: 2, .inProgress: 2]] as [[ActivityColumn: Int]] {
            let kept = try cache.boardReading(state, limits: limits), full = try cache.boardReading(state, limits: limits, everyRow: true)
            #expect(kept.folded == full.folded && kept.deferred == full.deferred && rows(kept.state) == rows(full.state),
                    "\(step), the board\(limits.isEmpty ? "" : "'s page")", sourceLocation: sourceLocation)
        }
    }

    /// **The counts that SQLite keeps are the counts of every row** (`ClientStateDB.keptCountsMake`): the board's folded
    /// results, its owners and each chat's rows. Bugs that this catches: a row counted twice when the window and an
    /// older block both hold its key, or once more when a block moves a row (a REPLACE that fires no delete trigger); a
    /// result that stays counted after a change links it to a job or a tombstone takes it away; a count that a snapshot
    /// of another database leaves behind, or that a snapshot's rows did not make.
    @Test func theKeptCountsAreTheCountsOfEveryRow() throws {
        let place = Self.folder()
        defer { try? FileManager.default.removeItem(at: place) }
        let cache = try ClientStateDB(file: place.appendingPathComponent("board.sqlite"))
        // 42 names the window's open task 9 (its parent), and the older block's 170 names the older open task 109: a
        // paged reading keeps each of them whole, also below its lane's page (reader A of R24, its Must 1 on b0331529a5)
        try cache.applySnapshot(Self.snapshot(seq: 1, tasks: (1...40).map { Self.mixed($0) }
                                              + [Self.task(41, "completed", owner: nil, #","accepted":1"#),
                                                 Self.task(42, "failed", owner: "dev", #","parent":9"#)],
                                              messages: (1...9).map { Self.message($0) }, reports: (1...12).map { Self.report($0) }))
        try Self.expectSameCounts(cache, "the first snapshot")
        #expect(try cache.foldedCount(agent: nil) > 0 && cache.chatCount(agent: "ops") > 0)
        // a routine result linked to a job, an open task that ends, a routine result and a report taken away, a new message
        try cache.applyDelta(Self.delta(since: 1, changes: [
            ("tasks", "10", Self.task(10, "completed", owner: "dev", #","accepted":1,"job":2"#)),
            ("tasks", "19", Self.task(19, "completed", owner: "dev", #","accepted":1"#)),
            ("messages", "r50", Self.message(50))], gone: [("tasks", "11"), ("reports", "3")]))
        try Self.expectSameCounts(cache, "a delta")
        // a message of the window to another agent, and a report of the window from another one (`rows`' update)
        try cache.applyDelta(Self.delta(since: 2, changes: [
            ("messages", "r1", #"{"request_id":"r1","recipient":"sales","kind":"message","created":1,"text":"Message 1","event_id":1,"client":"mac"}"#),
            ("reports", "1", #"{"id":1,"agent":"sales","created":1,"text":"Report 1","about":""}"#)]))
        try Self.expectSameCounts(cache, "rows that change their chat")
        // older blocks: keys that the window holds (its rows win), and other rows
        try cache.putBlock(Self.block(from: 0, rows: [Self.task(12, "completed", owner: "ops", #","accepted":1"#)]
                                      + (100...160).map { Self.mixed($0) } + [Self.task(170, "failed", owner: "ops", #","parent":109"#)]),
                           db: "board", list: "tasks", from: 0, mark: "m", mask: "a")
        try cache.putBlock(Self.block(list: "reports", from: 0, rows: (4...30).map { Self.report($0) }), db: "board",
                           list: "reports", from: 0, mark: "m", mask: "a")
        try Self.expectSameCounts(cache, "blocks")
        // a row moves to another block: the second block replaces the first one's row of the same key
        try cache.putBlock(Self.block(from: 200, rows: [Self.task(100, "canceled", owner: "sales"),
                                                       Self.task(101, "completed", owner: "sales", #","accepted":1"#)]),
                           db: "board", list: "tasks", from: 200, mark: "m", mask: "a")
        try cache.putBlock(Self.block(list: "reports", from: 200, rows: (25...35).map { Self.report($0) }), db: "board",
                           list: "reports", from: 200, mark: "m", mask: "a")
        try Self.expectSameCounts(cache, "rows that moved to another block")
        // the window lets go of keys that an older block holds: the block's rows count again
        try cache.applyDelta(Self.delta(since: 3, gone: [("tasks", "12"), ("reports", "5")]))
        try Self.expectSameCounts(cache, "tombstones of keys that a block holds")
        try cache.removeBlocks(db: "board", list: "tasks", blocks: [0])
        try cache.removeBlocks(db: "board", list: "reports", blocks: [0])
        try Self.expectSameCounts(cache, "blocks taken away")
        // a snapshot of the same database and logins keeps the blocks; another database takes them out. Its window holds
        // keys of the older block 200 (tasks 100 and 101, reports 25 to 30), which it hides: the window's share of both
        // counts takes their older rows out (reader A of R24, its Should 3), and the next snapshot counts them again.
        try cache.applySnapshot(Self.snapshot(seq: 9, tasks: (1...30).map { Self.mixed($0) } + [Self.mixed(100), Self.mixed(101)],
                                              reports: (1...30).map { Self.report($0) }))
        try Self.expectSameCounts(cache, "a snapshot that keeps the blocks")
        try cache.applyDelta(Self.delta(since: 9, changes: [("tasks", "31", Self.mixed(31)), ("reports", "21", Self.report(21))]))
        try Self.expectSameCounts(cache, "a delta after a snapshot")
        try cache.applySnapshot(Self.snapshot(seq: 11, tasks: (1...30).map { Self.mixed($0) }, reports: (1...20).map { Self.report($0) }))
        try Self.expectSameCounts(cache, "a snapshot that lets go of keys that a block holds")
        try cache.applySnapshot(Self.snapshot(db: "other", seq: 1, tasks: (50...70).map { Self.mixed($0) }))
        try Self.expectSameCounts(cache, "a snapshot of another database")
    }

    /// **A database of an earlier version gets its counts at its first open** (`ClientStateDB.init`). The bug that this
    /// catches: the tables made empty, or the triggers made with no first count, so the board shows no folded results
    /// and each chat no rows until each one is written again.
    @Test func anEarlierDatabaseGetsItsCountsAtItsFirstOpen() throws {
        let place = Self.folder()
        defer { try? FileManager.default.removeItem(at: place) }
        let file = place.appendingPathComponent("board.sqlite")
        do {
            let cache = try ClientStateDB(file: file)
            try cache.applySnapshot(Self.snapshot(seq: 1, tasks: (1...60).map { Self.mixed($0) }, reports: (1...30).map { Self.report($0) }))
            try cache.putBlock(Self.block(from: 0, rows: (100...180).map { Self.mixed($0) }), db: "board", list: "tasks", from: 0,
                               mark: "m", mask: "a")
        }
        // the file as an earlier version left it: no table of counts and no trigger
        var handle: OpaquePointer?
        #expect(sqlite3_open(file.path, &handle) == SQLITE_OK)
        #expect(sqlite3_exec(handle, ClientStateDB.keptCountsDrop + "DROP TABLE board_folded; DROP TABLE chat_counts;",
                             nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)
        let opened = try ClientStateDB(file: file)
        #expect(try opened.foldedCount(agent: nil) > 0 && opened.chatCount(agent: "ops") > 0)
        try Self.expectSameCounts(opened, "the first open of an earlier database")
        try opened.applyDelta(Self.delta(since: 1, changes: [("tasks", "61", Self.mixed(61)), ("reports", "31", Self.report(31))]))
        try Self.expectSameCounts(opened, "a delta after the first open")
        let again = try ClientStateDB(file: file)
        try Self.expectSameCounts(again, "the next open")
    }

    /// **The board's reading and a snapshot find each older row by a key or by an index, never by reading every older
    /// row** (readers A and B of R24). With no ANALYZE, SQLite's planner took the primary key's first column (`kind`) on
    /// the older blocks: the window's share of the kept counts at each snapshot (1.9 ms with 1,000 older rows, 16.7 ms
    /// with 60,000, under the cache's lock), a week's count of results (2.1 and 38.6 ms with 1,000 and 20,000), each
    /// lane's count and page (0.9 and 17.4 ms), and the older open keys at each paged reading (0.6 and 13.5 ms), as
    /// reader B measured. A plan is SQLite's own and the same at each size, so this check is exact where a ratio of
    /// times is not. The bugs that this catches: a join with the history as its outer loop, a period's comparison that
    /// the index of moves cannot take (`CAST`), a period's count or a lane with no index, a read of the older open keys
    /// at each reading, and the board's owners or a chat's count read from every row at each draw.
    @Test func theReadsFindEachOlderRowByAKeyOrAnIndex() throws {
        let place = Self.folder()
        defer { try? FileManager.default.removeItem(at: place) }
        let cache = try ClientStateDB(file: place.appendingPathComponent("board.sqlite"))
        try cache.applySnapshot(Self.snapshot(seq: 1, tasks: (1...40).map { Self.mixed($0) },
                                              messages: (1...9).map { Self.message($0) }, reports: (1...12).map { Self.report($0) }))
        try cache.putBlock(Self.block(from: 0, rows: (100...160).map { Self.mixed($0) }), db: "board", list: "tasks", from: 0,
                           mark: "m", mask: "a")
        // the window's share: the window outside, and each older row of its keys by the primary key
        for sign in [1, -1] {
            for statement in ClientStateDB.windowShareStatements(sign) where statement.contains("history h") {
                let plan = try cache.queryPlan(statement)
                #expect(plan.contains("SEARCH h USING PRIMARY KEY (kind=? AND key=?)") && Self.walks(plan).isEmpty,
                        "the window's share reads the older rows so: \(plan)")
            }
        }
        // the older rows that a reading names, read once for each write of the older blocks: each by its key
        for statement in [ClientStateDB.olderTasksQuery, ClientStateDB.olderMessagesQuery] {
            let plan = try cache.queryPlan(statement)
            #expect(plan.contains("SEARCH h USING PRIMARY KEY (kind=? AND key=?)") && Self.walks(plan).isEmpty,
                    "the older rows that a reading names are read so: \(plan)")
        }
        // each statement of a reading, after its first one (which decodes the older cards once)
        let state = try HubState.decode(Self.snapshot(seq: 1, tasks: []))
        _ = try cache.boardReading(state)
        let page: [ActivityColumn: Int] = [.waiting: 48, .inProgress: 48]
        for (period, agent, limits, folded) in [(.all, nil, [:], false), (.week, nil, page, false), (.week, "ops", [:], false),
                                                (.week, "ops", page, false), (.week, nil, [:], true)]
            as [(ActivityPeriod, String?, [ActivityColumn: Int], Bool)] {
            let read = try cache.recordingReads {
                try cache.boardReading(state, period: period, agent: agent, includeFolded: folded, limits: limits)
            }
            #expect(read.statements.count >= 3)
            for statement in read.statements {
                let walks = Self.walks(try cache.queryPlan(statement))
                #expect(walks.isEmpty, "\(period), \(agent ?? "every owner")\(limits.isEmpty ? "" : ", a page")\(folded ? ", Done open" : ""): \(walks) in \(statement.prefix(300))")
            }
        }
        // the board's filter and each chat's count, at each draw: from the kept counts
        let counts = try cache.recordingReads {
            _ = try cache.boardOwners()
            for agent in ["manager"] + Self.agents { _ = try cache.chatCount(agent: agent) }
        }
        #expect(counts.statements.count == 5)
        for statement in counts.statements {
            let walks = Self.walks(try cache.queryPlan(statement))
            #expect(walks.isEmpty, "the owners or a chat's count: \(walks) in \(statement.prefix(300))")
        }
    }

    /// **The board's reading, its owners and a chat's count keep their time while the history grows by routine results,
    /// messages and reports, and give what every row gives** (R24). The bugs that this catches: a read that counts every
    /// row of the whole history at each reading of the hub or each draw (its time grows with the fleet's age: a history
    /// 20 times larger took about 20 times longer); a reading that decodes the older cards again (`cardDecodes`); and a
    /// kept count or a kept card that differs from what every row gives. The
    /// window is the same in both caches, with older copies of some of its tasks; only the older blocks differ. Times
    /// are of the second and later readings of one history, as each reading after the first is: the older blocks' cards
    /// are decoded once for each change of the blocks. The ratio is of the medians of 20 reads, and the time's guard of
    /// their 95th percentile (the PC readers' lesson: two pauses fail a ratio of percentiles). A snapshot that keeps the
    /// older blocks must not grow with them either, and the readings after it and after a delta decode no older card.
    /// The reads are the board of all time and the Tasks page's first board (a week, 48 tasks in each lane; reader B of
    /// R24). The older blocks grow by routine results a month old; the newest 200 older tasks, with their cards and open
    /// tasks, are the same in both caches (`older`). A real history grows mostly by cards (`cardHeavy`):
    /// `theReadsDoTheSameWorkWhenTheHistoryGrowsByCards` checks that the reading's SQL and decodes stay the same with
    /// them; its Swift work over the older cards still grows (with half of the older tasks as cards, before the older
    /// rows that the cards name were kept, the reads took 10.9 ms with 1,000 and 108 ms with 20,000 on the MacBook,
    /// f0bdf2000f). `theReadsFindEachOlderRowByAKeyOrAnIndex` is the exact check of the reads' SQL.
    @Test func theReadsKeepTheirTimeWhenTheHistoryGrows() throws {
        let snapshot = Self.snapshot(seq: 9, tasks: (100_001...100_300).map { Self.mixed($0) },
                                     messages: (1...50).map { Self.message($0) }, reports: (100_001...100_200).map { Self.report($0) })
        func cache(history: Int, in place: URL) throws -> (ClientStateDB, HubState) {
            let cache = try ClientStateDB(file: place.appendingPathComponent("board-\(history).sqlite"))
            try cache.applySnapshot(snapshot)
            for from in stride(from: 1, through: history, by: 500) {
                let ids = from..<min(from + 500, history + 1)
                try cache.putBlock(Self.block(from: from, rows: ids.map { Self.older($0, aged: $0 + 200 <= history) }), db: "board",
                                   list: "tasks", from: from, mark: "m", mask: "a")
                try cache.putBlock(Self.block(list: "reports", from: from, rows: ids.map { Self.report($0) }), db: "board",
                                   list: "reports", from: from, mark: "m", mask: "a")
            }
            // older copies of 20 of the window's tasks, ended or failed: the window's rows win
            let copies = (100_001...100_020).map { Self.task($0, $0 % 2 == 0 ? "failed" : "completed", owner: "ops",
                                                             $0 % 2 == 0 ? "" : #","accepted":1"#) }
            try cache.putBlock(Self.block(from: history + 1, rows: copies), db: "board", list: "tasks", from: history + 1,
                               mark: "m", mask: "a")
            return (cache, try HubState.decode(snapshot))
        }
        /// The median and the 95th percentile of 20 reads.
        func time(_ read: () throws -> Void) rethrows -> (median: Duration, p95: Duration) {
            var times: [Duration] = []
            for _ in 0..<20 {
                let start = ContinuousClock.now
                try read()
                times.append(ContinuousClock.now - start)
            }
            times.sort()
            return (times[10], times[18])
        }
        let place = Self.folder()
        defer { try? FileManager.default.removeItem(at: place) }
        let (small, smallState) = try cache(history: 1_000, in: place)
        let (large, largeState) = try cache(history: 20_000, in: place)
        // the same board as from every row: the folded count, the lanes' deferred counts, the tasks and the lanes
        let page: [ActivityColumn: Int] = [.waiting: 48, .inProgress: 48]
        for (db, state) in [(small, smallState), (large, largeState)] {
            for (period, agent, limits, folded) in [(.all, nil, [:], false), (.all, "ops", [:], false), (.all, nil, page, false),
                                                    (.week, nil, page, false), (.week, "ops", [:], false), (.week, nil, [:], true)]
                as [(ActivityPeriod, String?, [ActivityColumn: Int], Bool)] {
                let kept = try db.boardReading(state, period: period, agent: agent, includeFolded: folded, limits: limits)
                let full = try db.boardReading(state, period: period, agent: agent, includeFolded: folded, limits: limits,
                                               everyRow: true)
                #expect(kept.folded == full.folded && kept.deferred == full.deferred, "\(period), \(agent ?? "every owner")")
                #expect(Self.rows(kept.state) == Self.rows(full.state), "\(period), \(agent ?? "every owner")")
                let lanes = kept.state.board(period: period, agent: agent), every = full.state.board(period: period, agent: agent)
                #expect(lanes.mapValues { $0.map(\.id) } == every.mapValues { $0.map(\.id) })
            }
            try Self.expectSameCounts(db, "the scale's cache")
        }
        #expect(try large.boardReading(largeState).folded > 5_000 && large.chatCount(agent: "ops") > 6_000)
        func reads(_ db: ClientStateDB, _ state: HubState) throws {
            _ = try db.boardReading(state)
            _ = try db.boardReading(state, period: .week, limits: page)
            _ = try db.boardOwners()
            for agent in Self.agents { _ = try db.chatCount(agent: agent) }
        }
        let smallTime = try time { try reads(small, smallState) }
        let largeTime = try time { try reads(large, largeState) }
        let everyRow = try time {
            _ = try large.boardReading(largeState, everyRow: true)
            _ = try large.boardReading(largeState, period: .week, limits: page, everyRow: true)
            _ = try large.boardOwnersOfEveryRow()
            for agent in Self.agents { _ = try large.chatCountOfEveryRow(agent: agent) }
        }
        print("BoardScaleTests: the reads with 1,000 older tasks and reports \(smallTime), with 20,000 \(largeTime), "
              + "from every row \(everyRow)")
        #expect(largeTime.median < smallTime.median * 3 + .milliseconds(10),
                "with 20 times the history, the reads took \(largeTime.median) where they took \(smallTime.median)")
        #expect(largeTime.p95 < .milliseconds(150), "the reads with 20,000 older tasks took \(largeTime.p95) (95th percentile)")
        // A snapshot that keeps the older blocks (the cursor's resync, at least each ten minutes) changes the counts by
        // the window's share only, and decodes no older card again (reader A of R24, its Must 1).
        let decodes = large.cardDecodes
        let smallSnapshot = try time { try small.applySnapshot(snapshot) }
        let largeSnapshot = try time { try large.applySnapshot(snapshot) }
        print("BoardScaleTests: a snapshot with 1,000 older tasks and reports \(smallSnapshot), with 20,000 \(largeSnapshot)")
        #expect(largeSnapshot.median < smallSnapshot.median * 3 + .milliseconds(10),
                "with 20 times the history, a snapshot took \(largeSnapshot.median) where it took \(smallSnapshot.median)")
        try Self.expectSameCounts(large, "the scale's cache after its snapshots")
        // the work, beside the time: a reading after a delta of the window decodes no older card
        try large.applyDelta(Self.delta(since: 9, changes: [("tasks", "100001", Self.mixed(100_001))]))
        _ = try large.boardReading(try HubState.decode(Self.snapshot(seq: 10, tasks: [])))
        #expect(large.cardDecodes == decodes, "the readings after snapshots and a delta decoded \(large.cardDecodes - decodes) older cards")
    }

    /// **The board's reading does the same work when the history grows by cards** (readers A and B of R24, their Must 1
    /// and 2 on c13a335c96): the same statements, the same SQLite steps and the same decodes with 1,000 and with 20,000
    /// older tasks of a real history's shape (`cardHeavy`), and the board that every row gives. On one fleet's cache, 81 %
    /// of the older tasks were cards, and each reading read and decoded again the routine tasks that their links name
    /// (32 to 49 ms), looked for each of those keys among the open tasks (43 ms), and read the messages of each one's ask,
    /// on the main actor at each reading of the hub. The bugs that this catches: a reading that reads those older rows
    /// at each reading, where this cache keeps them for each write of the older blocks (`olderTasks`, `olderMessages`);
    /// a lane that leaves out every named key, where it needs only the window's; an older row kept after a write of the
    /// older blocks replaced it; and an older row of a key that the window holds (its row wins). Steps and decodes are
    /// SQLite's and this cache's own counts, exact at each size where a time is not; the time beside them only shows
    /// that the reading still costs a part of what every row costs. Each count is of a reading after a first one, as
    /// each reading after a write of the older blocks is. What still grows with the cards is the Swift work over them.
    @Test func theReadsDoTheSameWorkWhenTheHistoryGrowsByCards() throws {
        let window = 100_001...100_300
        let snapshot = Self.snapshot(seq: 9, tasks: window.map { Self.mixed($0) },
                                     messages: window.filter { $0 % 10 == 6 }.map { Self.message("m\($0)", created: $0) })
        func cache(history: Int, in place: URL) throws -> (ClientStateDB, HubState) {
            let cache = try ClientStateDB(file: place.appendingPathComponent("cards-\(history).sqlite"))
            try cache.applySnapshot(snapshot)
            for from in stride(from: 1, through: history, by: 500) {
                let ids = from..<min(from + 500, history + 1)
                try cache.putBlock(Self.block(from: from, rows: ids.map { Self.cardHeavy($0, aged: $0 + 200 <= history) }),
                                   db: "board", list: "tasks", from: from, mark: "m", mask: "a")
                // each ask's message, and the earlier ask that a message of 7 goes on with: a second hop
                let asked = ids.filter { $0 % 10 == 6 || $0 % 10 == 7 }
                let messages = asked.map { Self.message("a\($0)", created: $0, ask: $0 % 10 == 7 ? "b\($0)" : nil) }
                    + asked.filter { $0 % 10 == 7 }.map { Self.message("b\($0)", created: $0) }
                try cache.putBlock(Self.block(list: "messages", from: from, rows: messages), db: "board", list: "messages",
                                   from: from, mark: "m", mask: "a")
            }
            // older copies of 20 of the window's tasks, routine results, and of a message of an ask of the window: the
            // window's rows win, also where a link or an ask names one
            let copies = (100_001...100_020).map { Self.task($0, "completed", owner: "ops", #","accepted":1"#) }
            try cache.putBlock(Self.block(from: history + 1, rows: copies), db: "board", list: "tasks", from: history + 1,
                               mark: "m", mask: "a")
            try cache.putBlock(Self.block(list: "messages", from: history + 1, rows: [Self.message("m100006", created: 6)]),
                               db: "board", list: "messages", from: history + 1, mark: "m", mask: "a")
            return (cache, try HubState.decode(snapshot))
        }
        let place = Self.folder()
        defer { try? FileManager.default.removeItem(at: place) }
        let (small, smallState) = try cache(history: 1_000, in: place)
        let (large, largeState) = try cache(history: 20_000, in: place)
        let page: [ActivityColumn: Int] = [.waiting: 48, .inProgress: 48]
        for (period, agent, limits, folded) in [(.all, nil, [:], false), (.all, "ops", [:], false), (.all, nil, page, false),
                                                (.week, nil, page, false), (.week, "ops", [:], false), (.week, nil, [:], true)]
            as [(ActivityPeriod, String?, [ActivityColumn: Int], Bool)] {
            let name = "\(period), \(agent ?? "every owner")\(limits.isEmpty ? "" : ", a page")\(folded ? ", Done open" : "")"
            var work: [[Int]] = []
            for (db, state) in [(small, smallState), (large, largeState)] {
                let kept = try db.boardReading(state, period: period, agent: agent, includeFolded: folded, limits: limits)
                let full = try db.boardReading(state, period: period, agent: agent, includeFolded: folded, limits: limits,
                                               everyRow: true)
                #expect(kept.folded == full.folded && kept.deferred == full.deferred && Self.rows(kept.state) == Self.rows(full.state),
                        "\(name): the board differs from every row's")
                let read = try db.recordingReads {
                    try db.boardReading(state, period: period, agent: agent, includeFolded: folded, limits: limits)
                }
                #expect(read.steps > 0 && read.decodes > 0, "\(name): the reading's steps and decodes are counted")
                work.append([read.statements.count, read.steps, read.decodes])
            }
            print("BoardScaleTests: the work of a reading (\(name)), as statements, SQLite steps and decodes: \(work[0]) with 1,000 "
                  + "older tasks, \(work[1]) with 20,000")
            #expect(work[0] == work[1], "\(name): statements, SQLite steps and decodes with 1,000 older tasks \(work[0]), with 20,000 \(work[1])")
        }
        // the asks' messages and their second hop are in the reading, and the linked roots (`extra`)
        let all = try large.boardReading(largeState)
        #expect(all.state.messages.contains { $0.request_id == "b19997" } && all.state.tasks.contains { $0.id == 19_990 })
        /// The median of 10 reads.
        func time(_ read: () throws -> Void) rethrows -> Duration {
            var times: [Duration] = []
            for _ in 0..<10 {
                let start = ContinuousClock.now
                try read()
                times.append(ContinuousClock.now - start)
            }
            return times.sorted()[5]
        }
        let kept = try time {
            _ = try large.boardReading(largeState)
            _ = try large.boardReading(largeState, period: .week, limits: page)
        }
        let every = try time {
            _ = try large.boardReading(largeState, everyRow: true)
            _ = try large.boardReading(largeState, period: .week, limits: page, everyRow: true)
        }
        print("BoardScaleTests: the reads with 20,000 older tasks, 80 % of them cards: \(kept), from every row \(every)")
        #expect(kept < every / 3, "with 20,000 older tasks, 80 % of them cards, the reads took \(kept), from every row \(every)")
    }
}
