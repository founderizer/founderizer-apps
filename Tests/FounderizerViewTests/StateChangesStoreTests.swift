import AppKit
import Foundation
import SQLite3
import Testing
@testable import FleetCore
@testable import Founderizer

/// Whether a task of a test has ended, read on the main actor where the test waits.
@MainActor private final class Ended {
    var yes = false
}

/// **How the store asks for the state's changes** (owner API 1.370; the readers of 27 November 2026), through a real
/// store and a loopback hub: the whole window at the minute's resync, no changes for ten minutes after changes that did
/// not apply, and none from the readers outside the store's loop. Synthetic data only.
struct StateChangesStoreTests {
    private static let now = Date().timeIntervalSince1970

    private static func task(_ title: String) -> [String: Any] {
        ["id": 1, "title": title, "details": "Words of the task", "done_when": "Checked", "needs": "none", "goal": "",
         "owner": "manager", "requester": "manager", "state": "working", "created": now - 60, "attempt": 1,
         "restarts": 0, "nudge_level": 0, "stop_sent": 0]
    }

    /// The whole window w1 of the hub of a test, with one task.
    private static func whole(_ db: String) throws -> Data {
        let none: [Any] = []
        let agents: [[String: Any]] = [["name": "manager", "role": "manager", "runtime": "claude", "can": none,
                                        "placed": true]]
        let state: [String: Any] = [
            "schema_version": 1, "db": db, "time": now, "token": "b.1.1", "agents": agents,
            "tasks": [task("The first title")], "holds": none, "outcomes": none, "notes": none, "needs": none,
            "permissions": none, "messages": none, "reports": none, "ui_features": [StateChanges.feature], "window": "w1"]
        return try JSONSerialization.data(withJSONObject: state)
    }

    /// A changes answer from w1: the task's new title, or `parts` as they are.
    private static func changes(_ db: String, parts: [String: Any]? = nil) throws -> Data {
        let rows: [String: Any] = ["key": "id", "order": [1], "set": [task("The second title")]]
        let tasks: [String: Any] = ["tasks": rows]
        let renamed: [String: Any] = ["set": [String: Any](), "rows": tasks, "remove": [String]()]
        let answer: [String: Any] = ["schema_version": 1, "db": db, "time": now + 3, "token": "b.2.2", "window": "w2",
                                     "base": "w1", "changes": parts ?? renamed]
        return try JSONSerialization.data(withJSONObject: answer)
    }

    /// The query of each read of the state that the hub has had.
    private static func reads(_ hub: LoopbackHub) -> [String] {
        hub.requests.filter { $0.path == "/ui/state" }.map(\.query)
    }

    /// A store on `hub` after two reads: the first, with no reading yet, as before; the next with changes=1, which
    /// takes the whole window w1.
    @MainActor private static func store(on hub: LoopbackHub, _ state: Data) throws -> FleetStore {
        _ = ViewHost.store(try HubState.decode(state))      // the test's own defaults and folder
        AppDefaults.store.set(hub.address, forKey: "hubAddress")
        let store = FleetStore()
        _ = read(store, on: hub)
        _ = read(store, on: hub)
        return store
    }

    /// One more read of `store`, to its end, and the first query that it sent. The test waits for the read itself:
    /// refresh() comes back only after a read that began after the call (RunAgain), its fall-back read included.
    @MainActor private static func read(_ store: FleetStore, on hub: LoopbackHub) -> String? {
        let before = reads(hub).count, ended = Ended()
        Task {
            await store.refresh()
            ended.yes = true
        }
        ViewHost.turn(10) { ended.yes }
        return reads(hub).dropFirst(before).first
    }

    /// **The read after the minute asks with no base** (the resync), and a changes read does not start the minute
    /// again: without either, a silent error of an apply or of the hub's changes would stand on the screen for as long
    /// as the hub keeps the base.
    @Test func theReadAfterTheMinuteAsksTheWholeWindow() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String?] in
            let db = "resync-\(UUID().uuidString)", state = try Self.whole(db)
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            let store = try Self.store(on: hub, state)
            hub.give(fromBase: try Self.changes(db))
            let minute = store.lastWholeRead
            let within = Self.read(store, on: hub)                  // inside the minute: the changes from w1
            let title = store.state?.tasks.first?.title
            let kept = minute != nil && store.lastWholeRead == minute ? "kept" : "moved"
            store.lastWholeRead = ProcessInfo.processInfo.systemUptime - StateChanges.resync - 1
            let after = Self.read(store, on: hub)                   // after it: the whole window
            return [within, title, kept, after]
        }
        #expect(seen[0]?.contains("base=w1") == true)
        #expect(seen[1] == "The second title")
        #expect(seen[2] == "kept")                                  // a changes read is no whole read
        #expect(seen[3]?.contains("changes=1") == true)
        #expect(seen[3]?.contains("base=") == false)
    }

    /// **Changes that do not apply pause the changes for ten minutes** (the second reader, 27 November 2026): a later hub
    /// with a part that this build does not know would cost two requests at each read, and the hub builds the state twice
    /// at each read.
    @Test func changesThatDoNotApplyPauseTheChangesForTenMinutes() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String?] in
            let db = "pause-\(UUID().uuidString)", state = try Self.whole(db)
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            let store = try Self.store(on: hub, state)
            let moved: [String: Any] = ["set": [String: Any](), "rows": [String: Any](), "remove": [String](),
                                        "moved": ["tasks"]]
            hub.give(fromBase: try Self.changes(db, parts: moved))
            let failed = Self.read(store, on: hub)                  // the changes do not apply: then the whole window
            let paused = Self.read(store, on: hub)                  // within the ten minutes: as before
            store.changesFailedAt = ProcessInfo.processInfo.systemUptime - StateChanges.pause - 1
            let again = Self.read(store, on: hub)                   // after them: changes=1 again
            return [failed, paused, again]
        }
        #expect(seen[0]?.contains("base=w1") == true)
        #expect(seen[1]?.contains("changes=1") == false)
        #expect(seen[2]?.contains("changes=1") == true)
    }

    /// **The readers outside the store's loop ask for no changes** (FirstRunView, LinkTools, MachineInstaller and
    /// `state(at:)` read through `stateReading(at:present:)`): each such read would keep a window in the hub's ring of
    /// four and push the store's base out of it.
    @Test func theReadsOutsideTheStoresLoopAskNoChanges() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String] in
            let state = try Self.whole("outside-\(UUID().uuidString)")
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            let address = try HubClient.address(hub.address), ended = Ended()
            Task {
                _ = try? await HubClient().stateReading(at: address, present: false)
                _ = try? await HubClient().state(at: address)
                ended.yes = true
            }
            ViewHost.turn(10) { ended.yes }
            return Self.reads(hub)
        }
        #expect(seen.count == 2)
        #expect(seen.allSatisfy { !$0.contains("changes") })
    }

    /// The whole state of a hub on the cursor (`ui_state_stream`) at `seq`, with one task of this title.
    private static func cursorState(_ db: String, seq: Int, title: String) throws -> Data {
        guard var state = try JSONSerialization.jsonObject(with: whole(db)) as? [String: Any] else {
            throw POSIXError(.EINVAL)
        }
        state["seq"] = seq
        state["ui_features"] = [HubClient.streamFeature]
        state["tasks"] = [task(title)]
        state.removeValue(forKey: "window")
        return try JSONSerialization.data(withJSONObject: state)
    }

    /// **A cache that cannot be written never stops the reading** (B2 of R24's second reader, round 5): a full disk or
    /// a damaged page made each read on the cursor fail, after three whole reads, and the Mac said that it could not
    /// read its hub, which answered. Here every write of the cache fails: the read takes the plain state, the cache goes
    /// with its file, the reads of the next ten minutes open none, and the read after them starts a new one.
    @Test func aCacheThatCannotBeWrittenFallsBackToThePlainState() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String] in
            let db = "cache-\(UUID().uuidString)"
            let first = try Self.cursorState(db, seq: 1, title: "The first title")
            let hub = try LoopbackHub(state: first)
            defer { hub.stop() }
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            let store = try Self.store(on: hub, first)
            let file = ClientStateDB.file(for: store.hub, in: AppFolders.app)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            @MainActor func cache() -> String {
                store.clientStateDB != nil && FileManager.default.fileExists(atPath: file.path) ? "cache"
                    : store.clientStateDB == nil && !FileManager.default.fileExists(atPath: file.path) ? "none" : "half"
            }
            // The reads of the state that one read of the store sent: on the cursor (`since=`) or plain.
            @MainActor func read() -> String {
                let before = Self.reads(hub).count
                _ = Self.read(store, on: hub)
                return Self.reads(hub).dropFirst(before).map { $0.contains("since=") ? "cursor" : "plain" }
                    .joined(separator: " ")
            }
            let held = cache()
            var other: OpaquePointer?
            guard sqlite3_open_v2(file.path, &other, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
                throw POSIXError(.EIO)
            }
            let broken = sqlite3_exec(other, "CREATE TRIGGER cannot_write BEFORE INSERT ON meta BEGIN " +
                                      "SELECT RAISE(FAIL, 'database or disk is full'); END", nil, nil, nil) == SQLITE_OK
            sqlite3_close(other)
            hub.give(try Self.cursorState(db, seq: 2, title: "The second title"))
            let failed = read()
            let shown = [store.state?.tasks.first?.title ?? "", store.lastReadError == nil ? "no error" : "error",
                         cache()]
            let resting = read()                            // within the ten minutes
            let rested = cache()
            store.cacheFailedAt = ProcessInfo.processInfo.systemUptime - StateChanges.pause - 1
            let again = read()                              // after them
            return [held, broken ? "broken" : "whole", failed] + shown + [resting, rested, again, cache()]
        }
        #expect(seen[0] == "cache")
        #expect(seen[1] == "broken")
        #expect(seen[2].hasPrefix("cursor") && seen[2].hasSuffix(" plain"))    // the cursor's reads, then the plain one
        #expect(seen[3] == "The second title")
        #expect(seen[4] == "no error")
        #expect(seen[5] == "none")                          // the cache went with its file
        #expect(seen[6] == "plain")
        #expect(seen[7] == "none")
        #expect(seen[8] == "cursor")
        #expect(seen[9] == "cache")
    }

    /// **A message that a read brought while its send still ran ends its request at the next read, an empty poll too**
    /// (B6 of R24's round-8 second reader: R23's lanes with R24's cursor). The hub saves his message and its answer is
    /// lost. Before that, a read on the cursor (a frame of the stream; here a poll) put the message in the state while
    /// its lane still sent it, so R23's receipt check skipped the lane. The read after the send's end found no change and
    /// returned before the check: the chat stood on "Receipt not confirmed", and took no new message until the hub
    /// changed again or the whole read of ten minutes came. Synthetic data only.
    @Test func aReceiptThatAReadBroughtDuringItsSendEndsTheRequestAtAnEmptyPoll() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String] in
            let db = "receipt-\(UUID().uuidString)"
            let first = try Self.cursorState(db, seq: 1, title: "The first title")
            let hub = try LoopbackHub(state: first)
            defer { hub.stop() }
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            hub.answerApart()
            let release = DispatchSemaphore(value: 0)
            defer { release.signal() }                      // a test that stops halfway leaves no answer held
            try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer/pending.json"))
            let store = try Self.store(on: hub, first)
            let file = ClientStateDB.file(for: store.hub, in: AppFolders.app)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            hub.answer("POST", "/ui/messages") { _ in
                _ = release.wait(timeout: .now() + 30)
                return (502, Data(#"{"error":"bad gateway"}"#.utf8))     // the hub took it; its answer is lost
            }
            guard ViewHost.turn(10, until: { store.canWrite }) else {
                throw ViewHost.Missing(description: "the stand-in hub's reading did not reach the store")
            }
            store.destination = .agent("manager")
            store.setDraft("Is the build green?", for: "manager")
            Task { await store.send() }
            func post() -> LoopbackHub.Request? { hub.requests.first { $0.method == "POST" && $0.path == "/ui/messages" } }
            ViewHost.turn(10) { post() != nil }
            guard let sent = post().flatMap({ try? JSONSerialization.jsonObject(with: Data($0.body.utf8)) as? [String: Any] }),
                  let id = sent["request_id"] as? String, let text = sent["text"] as? String else {
                throw ViewHost.Missing(description: "the message did not go")
            }
            // The hub saved it: the next read on the cursor puts it in the state, while the send waits for its answer.
            let message: [String: Any] = [
                "request_id": id, "recipient": "manager", "kind": "message", "text": text, "event_id": 2,
                "created": Self.now, "read_at": NSNull(), "client": store.installation, "replaces_request_id": NSNull(),
                "attachments": [Int]()]
            let change: [String: Any] = ["kind": "messages", "key": id, "value": message]
            let frame: [String: Any] = [
                "db": db, "since": 1, "seq": 2, "reset": false, "time": Self.now + 1, "token": "b.2.2",
                "changes": [change], "tombstones": [Any]()]
            hub.give(try JSONSerialization.data(withJSONObject: frame))
            _ = Self.read(store, on: hub)
            let during = [store.state?.messages.contains { $0.request_id == id } == true ? "in the state" : "missing",
                          store.outboxRequests.map(\.requestID.uuidString).contains { $0.caseInsensitiveCompare(id) == .orderedSame }
                              ? "kept" : "gone"]
            // From now on each poll finds no change.
            let none: [String: Any] = ["db": db, "since": 2, "seq": 2, "reset": false, "time": Self.now + 1,
                                       "token": "b.2.2", "changes": [Any](), "tombstones": [Any]()]
            hub.give(try JSONSerialization.data(withJSONObject: none))
            release.signal()                                // the lost answer: the send ends with no receipt
            let confirmed = ViewHost.turn(10) { store.outboxRequests.isEmpty }
            return during + [confirmed ? "confirmed" : "stalled", store.canWrite(in: .chat("manager")) ? "writes" : "held",
                             store.sendError ?? "no error"]
        }
        #expect(seen[0] == "in the state")
        #expect(seen[1] == "kept")                          // its lane still sent it, so the check of that read skipped it
        #expect(seen[2] == "confirmed")
        #expect(seen[3] == "writes")
        #expect(seen[4] == "no error")
    }
}
