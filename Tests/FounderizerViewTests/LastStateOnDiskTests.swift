import AppKit
import Foundation
import Testing
@testable import FleetCore
@testable import Founderizer

/// **The last state that the app took stays on its disk at a quit** (owner API 1.370; Codex's read of 26 November
/// 2026). A whole window, then changes that rename a task, then a quit within the minute in which the reading is not
/// written again: the next launch, with no hub, must draw the renamed task, as it did when every read was whole. A
/// launch that drew the window from before the changes would show the owner a fleet older than the one he saw last.
/// Synthetic data only.
struct LastStateOnDiskTests {
    private static let now = Date().timeIntervalSince1970

    private static func task(_ title: String) -> [String: Any] {
        ["id": 1, "title": title, "details": "Words of the task", "done_when": "Checked", "needs": "none", "goal": "",
         "owner": "manager", "requester": "manager", "state": "working", "created": now - 60, "attempt": 1,
         "restarts": 0, "nudge_level": 0, "stop_sent": 0]
    }

    @Test func aQuitAfterChangesKeepsTheStateThatTheyMade() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String?] in
            let db = "changes-\(UUID().uuidString)", none: [Any] = []
            let agents: [[String: Any]] = [["name": "manager", "role": "manager", "runtime": "claude", "can": none,
                                            "placed": true]]
            let whole: [String: Any] = [
                "schema_version": 1, "db": db, "time": Self.now, "token": "b.1.1", "agents": agents,
                "tasks": [Self.task("The first title")], "holds": none, "outcomes": none, "notes": none, "needs": none,
                "permissions": none, "messages": none, "reports": none, "ui_features": [StateChanges.feature],
                "window": "w1"]
            let state = try JSONSerialization.data(withJSONObject: whole)
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            _ = ViewHost.store(try HubState.decode(state))      // the test's own defaults and folder
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            let file = AppFolders.support.appendingPathComponent("Founderizer/state-127.0.0.1-\(hub.port).json")
            let store = FleetStore()
            Task { await store.refresh() }
            ViewHost.turn(10) { store.canWrite && FileManager.default.fileExists(atPath: file.path) }
            // The first read had no reading to see the feature in, so it read as before; the next one asks with
            // changes=1 and takes the window w1, which the hub gives whole.
            Task { await store.refresh() }
            ViewHost.turn(10) { hub.requests.contains { $0.path == "/ui/state" && $0.query.contains("changes=1") } }
            ViewHost.turn(1) { false }
            // The next read takes only the changes from the window w1: the task's new title.
            let rows: [String: Any] = ["key": "id", "order": [1], "set": [Self.task("The second title")]]
            let tasks: [String: Any] = ["tasks": rows]
            let parts: [String: Any] = ["set": [String: Any](), "rows": tasks, "remove": [String]()]
            let changes: [String: Any] = ["schema_version": 1, "db": db, "time": Self.now + 3, "token": "b.2.2",
                                          "window": "w2", "base": "w1", "changes": parts]
            hub.give(try JSONSerialization.data(withJSONObject: changes))
            Task { await store.refresh() }
            ViewHost.turn(10) { store.state?.tasks.first?.title == "The second title" }
            let asked = hub.requests.filter { $0.path == "/ui/state" }.last?.query
            // The quit, then the next launch: before any read, it draws the reading on the disk, as with no hub.
            NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
            // The launch reads the hub's address from the defaults, as the app does: so it is set again here, with no
            // turn of the main loop between the set and the launch. While this body waited in a turn, a test of another
            // suite outside the bodies could run, and its `ViewHost.store` set the address of no hub: the launch then
            // read no kept file, and drew nothing (ship batches of 29 November 2026).
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            let launched = FleetStore()
            return [store.state?.tasks.first?.title, launched.state?.tasks.first?.title, asked]
        }
        #expect(seen[0] == "The second title")
        #expect(seen[2]?.contains("base=w1") == true)       // the read took changes, not a whole window
        #expect(seen[1] == "The second title")
    }
}
