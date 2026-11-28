import AppKit
import Foundation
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
}
