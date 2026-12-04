import Foundation
import Testing
@testable import FleetCore
@testable import Founderizer

/// Whether a read of a test has ended, read on the main actor where the test waits.
@MainActor private final class ReadEnded {
    var yes = false
}

/// **One board's reading for each reading of the hub** (R24, `FleetStore.boardState`), through a real store and a
/// loopback hub on the cursor. Synthetic data only.
struct BoardReadingOnceTests {
    private static let now = Date().timeIntervalSince1970

    /// The whole state of a hub on the cursor at `seq`, with one task of this title.
    private static func state(_ db: String, seq: Int, title: String) throws -> Data {
        let none: [Any] = []
        let agents: [[String: Any]] = [["name": "manager", "role": "manager", "runtime": "claude", "can": none,
                                        "placed": true]]
        let task: [String: Any] = ["id": 1, "title": title, "details": "Words of the task", "done_when": "Checked",
                                   "needs": "none", "goal": "", "owner": "manager", "requester": "manager",
                                   "state": "working", "created": now - 60, "attempt": 1, "restarts": 0, "nudge_level": 0,
                                   "stop_sent": 0]
        let state: [String: Any] = [
            "schema_version": 1, "db": db, "seq": seq, "time": now, "token": "b.1.\(seq)", "agents": agents,
            "tasks": [task], "holds": none, "outcomes": none, "notes": none, "needs": none, "permissions": none,
            "messages": none, "reports": none, "ui_features": [HubClient.streamFeature]]
        return try JSONSerialization.data(withJSONObject: state)
    }

    /// One more read of `store`, to its end.
    @MainActor private static func read(_ store: FleetStore) {
        let ended = ReadEnded()
        Task {
            await store.refresh()
            ended.yes = true
        }
        ViewHost.turn(10) { ended.yes }
    }

    /// **The four readers of the board share its one reading of each state** (`boardState`): the jobs' columns at each
    /// reading, what he asked for (`asks`, `askedByMe`) and the subtask waits (`subtaskWaits`). The bug that this
    /// catches: each of them made its own reading of the board, each over the whole history of the fleet, so each
    /// reading of the hub read the board up to four times (the Architecture 100x read of R24); and a Tasks page's board
    /// (`boardSlice`) that stays the one of an earlier reading.
    @Test func theFourReadersShareOneBoardReading() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [Int] in
            let db = "board-\(UUID().uuidString)"
            let first = try Self.state(db, seq: 1, title: "The first title")
            let hub = try LoopbackHub(state: first)
            defer { hub.stop() }
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            _ = ViewHost.store(try HubState.decode(first))      // the test's own defaults and folder
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            let store = FleetStore()
            let file = ClientStateDB.file(for: store.hub, in: AppFolders.app)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            Self.read(store)
            Self.read(store)
            guard let cache = store.clientStateDB else { return [-1] }
            // the Tasks page's board of the first reading, before the count of the next reading starts (reader A of R24)
            _ = store.boardSlice(period: .all, agent: nil, includeFolded: false, limits: [:])
            // the reading's own board, made at its arrival: the readers take it and make none
            let arrived = cache.boardReads, readings = store.readingCount
            _ = store.asks; _ = store.askedByMe; _ = store.subtaskWaits
            let readers = cache.boardReads - arrived
            // the next reading: one board's reading at most for each reading, whatever its readers ask
            hub.give(try Self.state(db, seq: 2, title: "The second title"))
            Self.read(store)
            _ = store.asks; _ = store.askedByMe; _ = store.subtaskWaits
            let next = store.clientStateDB === cache ? cache.boardReads - arrived : -2
            // the Tasks page's board of this reading (`boardSlice`): of the second state, not the first one
            let slice = store.boardSlice(period: .all, agent: nil, includeFolded: false, limits: [:])
            let titled = slice?.state.tasks.first?.title == "The second title" ? 1 : 0
            return [readers, next, store.readingCount - readings, titled]
        }
        #expect(seen.count == 4 && seen[0] == 0, "the readers made \(seen.first ?? -1) more readings of the board")
        #expect(seen.count == 4 && seen[3] == 1, "the Tasks page's board is not of the second reading")
        #expect(seen.count == 4 && seen[1] >= 1 && seen[1] <= seen[2],
                "\(seen.count == 4 ? seen[1] : -1) readings of the board for \(seen.count == 4 ? seen[2] : -1) readings of the hub")
    }
}
