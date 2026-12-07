import Darwin
import Foundation
import Testing
@testable import FleetCore

struct StateScaleTests {
    private func heap() -> UInt64 {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return UInt64(statistics.size_in_use)
    }

    /// The hub's state of a fleet with `tasks` tasks and `reports` reports of ten agents, one agent and one open
    /// question, at the cursor `fixture` 10.
    private func fixture(tasks: Int, reports: Int) -> Data {
        var data = Data(#"{"db":"fixture","seq":10,"tasks":["#.utf8)
        for id in 1...tasks {
            if id > 1 { data.append(44) }
            data.append(contentsOf: #"{"id":\#(id),"state":"completed","title":"Task \#(id)"}"#.utf8)
        }
        data.append(contentsOf: #"],"messages":[],"reports":["#.utf8)
        for id in 1...reports {
            if id > 1 { data.append(44) }
            data.append(contentsOf: #"{"id":\#(id),"agent":"agent-\#(id % 10)","created":\#(id),"text":"Report \#(id)"}"#.utf8)
        }
        data.append(contentsOf: #"],"agents":[{"name":"agent-1"}],"needs":[{"id":1,"answer":null}]}"#.utf8)
        return data
    }

    /// The stream's frame from `10 + run` to `11 + run`: a new latest report of agent-1, and task `42 + run` working.
    private func delta(_ run: Int) -> Data {
        let id = 100_001 + run, task = 42 + run
        return Data(#"{"db":"fixture","since":\#(10 + run),"seq":\#(11 + run),"reset":false,"changes":[{"kind":"reports","key":"\#(id)","value":{"id":\#(id),"agent":"agent-1","created":\#(id),"text":"Latest \#(run)"}},{"kind":"tasks","key":"\#(task)","value":{"id":\#(task),"state":"working","title":"Open"}}],"tombstones":[]}"#.utf8)
    }

    /// The time that `body` takes, and its value.
    private func timed<T>(_ body: () throws -> T) rethrows -> (T, Duration) {
        let start = ContinuousClock.now
        let value = try body()
        return (value, ContinuousClock.now - start)
    }

    /// **One change and a page at fleet scale take about the time that they take in a small fleet**: a frame of two
    /// rows, and the first pages of a chat, of the board and of the open questions, at 100,000 reports and 25,000 tasks
    /// take at most three times their time at 1,000 reports and 250 tasks, and 1 ms more. A step that reads or writes
    /// each row (a page with no index for its order, a check of each row, a pass over a whole table at each frame)
    /// takes some hundred times longer at fleet scale. Each time is the fastest of 7 runs, and the two sizes run in
    /// turn, so that the speed and the other work of the Mac that runs the test count on both sides: the queue's Mac
    /// runs other builds and tests beside this one, which only add time to a run. Each run's frame adds a report and
    /// starts one more task, and the pages read the new state after it, so each run writes and reads a new state. A
    /// loose bound for the fastest run (10 ms for the frame, 20 ms for the pages) catches a cost that both sizes pay at
    /// each frame. A fixed bound for one run (2 ms for the frame, 5 ms for the pages) failed three batches of the queue
    /// on 6 December 2026 (the frame at 3.16 ms and 4.14 ms) with no slower code.
    @Test func oneChangeAndAPageAtFleetScale() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let small = try ClientStateDB(file: folder.appendingPathComponent("small.sqlite"))
        try small.applySnapshot(fixture(tasks: 250, reports: 1_000))
        let file = folder.appendingPathComponent("state.sqlite")
        let cache = try ClientStateDB(file: file)
        let before = heap()
        try autoreleasepool { try cache.applySnapshot(fixture(tasks: 25_000, reports: 100_000)) }
        let summary = try cache.summary()
        #expect(summary.tasks == 25_000 && summary.rows == 100_000 && summary.openNeeds == 1 && summary.agents == 1)
        func pages(_ db: ClientStateDB) throws -> (chat: [Data], board: [Data], needs: [Data]) {
            try (db.chatPage(agent: "agent-1", limit: 60), db.boardPage(state: "working", limit: 20),
                 db.needsPage(limit: 20))
        }
        let runs = 7
        var applied = (large: Duration.seconds(60), small: Duration.seconds(60)), queried = applied
        for run in 0..<runs {
            let frame = delta(run)
            #expect(frame.count < 4096)
            let (changed, large) = try timed { try cache.applyDelta(frame) }
            let (changedSmall, short) = try timed { try small.applyDelta(frame) }
            #expect(changed && changedSmall)
            applied = (min(applied.large, large), min(applied.small, short))
            let read = try timed({ try pages(cache) }).1, readSmall = try timed({ try pages(small) }).1
            queried = (min(queried.large, read), min(queried.small, readSmall))
        }
        #expect(applied.large < applied.small * 3 + .milliseconds(1) && applied.large < .milliseconds(10),
                "a frame of two rows: \(applied.large) at fleet scale, \(applied.small) in a small fleet")
        #expect(queried.large < queried.small * 3 + .milliseconds(1) && queried.large < .milliseconds(20),
                "the first pages: \(queried.large) at fleet scale, \(queried.small) in a small fleet")
        let (chat, board, needs) = try pages(cache)
        #expect(chat.count == 60 && String(decoding: chat[0], as: UTF8.self).contains("Latest \(runs - 1)"))
        #expect(board.count == runs && needs.count == 1)
        #expect(heap() < before + 65 * 1024 * 1024)
        #expect(try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        #expect(try ClientStateDB(file: file).cursor() == .init(db: "fixture", seq: Int64(10 + runs)))
    }

    @Test func gapsAndInvalidRowsLeaveTheCursorAndTheRowsTogether() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = try ClientStateDB(file: folder.appendingPathComponent("state.sqlite"))
        try cache.applySnapshot(Data(#"{"db":"one","seq":3,"tasks":[{"id":4,"state":"working"}],"older_tasks":{"before":20}}"#.utf8))
        for frame in [
            #"{"db":"two","since":3,"seq":4,"reset":false,"changes":[],"tombstones":[]}"#,
            #"{"db":"one","since":4,"seq":5,"reset":false,"changes":[],"tombstones":[]}"#,
            #"{"db":"one","since":3,"seq":4,"reset":false,"changes":[{"kind":"tasks","key":"2","value":{"id":3}}],"tombstones":[{"kind":"tasks","key":"4"}]}"#,
            #"{"db":"one","since":3,"seq":4,"reset":false,"changes":[{"kind":"header","key":"older_tasks","value":{"before":40}}],"tombstones":[]}"#
        ] {
            #expect(throws: ClientStateDB.Failure.self) { try cache.applyDelta(Data(frame.utf8)) }
        }
        #expect(try cache.cursor() == .init(db: "one", seq: 3))
        #expect(try cache.boardPage(state: "working", limit: 10).count == 1)
        let deletion = Data(#"{"db":"one","since":3,"seq":4,"reset":false,"changes":[],"tombstones":[{"kind":"tasks","key":"4"}]}"#.utf8)
        let first = try cache.applyDelta(deletion), again = try cache.applyDelta(deletion)
        #expect(first && !again)
        #expect(try cache.summary().tasks == 0)
        // A stream frame that a poll overtook: it starts before the held cursor, and its rows are current at its end.
        let overlap = Data(#"{"db":"one","since":3,"seq":6,"reset":false,"changes":[{"kind":"tasks","key":"7","value":{"id":7,"state":"working"}}],"tombstones":[{"kind":"tasks","key":"4"}]}"#.utf8)
        #expect(try cache.applyDelta(overlap))
        #expect(try cache.cursor() == .init(db: "one", seq: 6) && cache.boardPage(state: "working", limit: 10).count == 1)
        try cache.applySnapshot(Data(#"{"db":"two","seq":1,"tasks":[{"id":9,"state":"new"}]}"#.utf8))
        #expect(try cache.cursor() == .init(db: "two", seq: 1))
        #expect(try cache.boardPage(state: "new", limit: 10).count == 1)
    }

    private struct Shown: Decodable { let id: Int }

    private func logBytes(_ folder: URL) -> Int {
        let log = folder.appendingPathComponent("state.sqlite-wal").path
        return ((try? FileManager.default.attributesOfItem(atPath: log))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// The hub resets a cursor for a full journal or its own restart: the older blocks stay while the database and the
    /// logins (`mask`) do, and a new login takes them out, with every byte of their text, from the file and its log,
    /// also while a view still holds the reading of before (its `Version`).
    @Test func olderBlocksStayUntilTheLoginsChangeAndThenLeaveNoByteOnTheDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("state.sqlite")
        let cache = try ClientStateDB(file: file)
        let login = "Example-Login-Value-7731"
        func snapshot(_ seq: Int, mask: String, title: String) -> Data {
            Data(#"{"db":"one","seq":\#(seq),"mask":"\#(mask)","reset":true,"tasks":[{"id":30,"state":"working","title":"\#(title)"}]}"#.utf8)
        }
        let block = Data(#"{"db":"one","from":0,"mark":"m","tasks":[{"id":2,"state":"completed","title":"Use \#(login)"}]}"#.utf8)
        try cache.applySnapshot(snapshot(3, mask: "a", title: "Sign in with \(login)"))
        try cache.putBlock(block, db: "one", list: "tasks", from: 0, mark: "m", mask: "a")
        try cache.applySnapshot(snapshot(9, mask: "a", title: "Sign in with \(login)"))
        #expect(try cache.blockMarks(list: "tasks") == [0: "m"] && cache.boardPage(state: "completed", limit: 9).count == 1)
        let reading = try cache.version(.init(db: "one", seq: 9))
        #expect(try reading.complete(Shown.self, kind: "tasks").map(\.id) == [2, 30])
        try cache.applySnapshot(snapshot(12, mask: "b", title: "Sign in with [login]"))
        #expect(try cache.blockMarks(list: "tasks").isEmpty && cache.boardPage(state: "completed", limit: 9).isEmpty)
        #expect(throws: ClientStateDB.Failure.self) {
            try cache.putBlock(block, db: "one", list: "tasks", from: 0, mark: "m", mask: "a")
        }
        // The reading of before reads no row of the new snapshot: its caller keeps its own window (CursorList).
        #expect(throws: ClientStateDB.Failure.self) { try reading.complete(Shown.self, kind: "tasks") }
        #expect(cache.settle())
        #expect(logBytes(folder) == 0)
        let bytes = Data(login.utf8)
        for name in ["state.sqlite", "state.sqlite-wal"] {
            let held = (try? Data(contentsOf: folder.appendingPathComponent(name))) ?? Data()
            #expect(held.range(of: bytes) == nil, "\(name) keeps the text that the new login masks")
        }
    }

    /// A view holds its reading while the stream's frames go in, for as long as the app runs: the log of the cache is
    /// copied and starts again as it fills, so it stays a few megabytes and never grows with each commit.
    @Test func aHeldReadingKeepsTheLogBounded() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = try ClientStateDB(file: folder.appendingPathComponent("state.sqlite"))
        try cache.applySnapshot(Data(#"{"db":"one","seq":1,"mask":"a","tasks":[{"id":1,"state":"working"}],"reports":[]}"#.utf8))
        let reading = try cache.version(.init(db: "one", seq: 1))
        #expect(try reading.complete(Shown.self, kind: "tasks").map(\.id) == [1])
        let text = String(repeating: "A line of a report. ", count: 30)
        var largest = 0
        for seq in 2...1_501 {
            let frame = #"{"db":"one","since":\#(seq - 1),"seq":\#(seq),"reset":false,"changes":[{"kind":"reports","key":"\#(seq)","value":{"id":\#(seq),"agent":"agent-1","created":\#(seq),"text":"\#(text)"}}],"tombstones":[]}"#
            guard try cache.applyDelta(Data(frame.utf8)) else { Issue.record("frame \(seq) changed nothing"); return }
            largest = max(largest, logBytes(folder))
        }
        cache.settle()
        #expect(largest < 8 << 20, "the log grew to \(largest) bytes behind a held reading")
        #expect(logBytes(folder) < 8 << 20)
        #expect(throws: ClientStateDB.Failure.self) { try reading.complete(Shown.self, kind: "tasks") }
    }
}
