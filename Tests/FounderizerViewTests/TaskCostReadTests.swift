import AppKit
import FleetCore
import Testing
@testable import Founderizer

/// **A task's cost shows as the hub has it now, and an agent's list price is its own**, on the task's card, in the cost
/// table and in the Tasks tab's strip (`TaskPanel`, `AgentTaskCostsReader.panelReadsAgain`, `seriesFingerprint`,
/// `Entry.ownTotals`). Since Founderizer 0.1.545 one fleet-wide reading of the task costs serves the card, Agent › Tasks
/// and the agent's modal. Example names only.
@Suite(.serialized, .timeLimit(.minutes(10)))
struct TaskCostReadTests {
    /// A reading with one task in work, of a hub that gives the costs by task.
    private static func reading() throws -> Data {
        let now = Date().timeIntervalSince1970
        let task: [String: Any] = [
            "id": 41, "title": "Move the CI of repo one", "details": "", "done_when": "Checked", "needs": "none",
            "goal": "", "owner": "studio", "requester": "owner", "state": "working", "created": now - 900,
            "attempt": 1, "restarts": 0, "nudge_level": 0, "stop_sent": 0, "started": now - 890,
            "last_activity": now - 60]
        let state: [String: Any] = [
            "schema_version": 1, "db": "view-test-\(UUID().uuidString)", "time": Int(now),
            "agents": [["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true],
                       ["name": "studio", "role": "worker", "runtime": "claude", "can": [], "placed": true]],
            "tasks": [task], "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [],
            "reports": [], "ui_features": [TaskTokenSeries.feature]]
        return try JSONSerialization.data(withJSONObject: state)
    }

    /// The bug that this catches: a task's card that reads the costs only when the store holds none (Founderizer
    /// 0.1.545): the launch's reading stayed, so a running task showed its cost of the launch, and a task that began
    /// later had no Cost row. With the card's age set to zero, the reading that the store holds is old, and opening the
    /// card reads the costs again.
    @Test func aTasksCardReadsTheCostsAgainOnceTheirReadingIsOld() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (kept: Bool, readAgain: Bool) in
            let state = try Self.reading()
            let reading = try HubState.decode(state)
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            hub.give(Data(#"{"db":"\#(reading.db)","by":["day","agent","task","model"],"zone":"UTC","rows":[]}"#.utf8),
                     at: "/ui/costs")
            _ = ViewHost.store(reading)                            // the test's own defaults and folder
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            let store = FleetStore()
            Task { await store.refresh() }
            guard ViewHost.turn(10, until: { store.isFresh }) else { return (false, false) }
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            func costReads() -> Int { hub.requests.filter { $0.path == "/ui/costs" && $0.query.contains("by=day") }.count }
            // the launch's own reading (`PagePrefetch.fleet`) is in the store: its request is over, so the card's read is
            // a request of its own
            let kept = ViewHost.turn(10) { store.readingKept(AgentTaskCostsReader.fleetName) != nil }
            let before = costReads()
            let saved = AgentTaskCostsReader.panelAge
            AgentTaskCostsReader.panelAge = .zero
            defer { AgentTaskCostsReader.panelAge = saved }
            store.show(.task(41))
            let readAgain = ViewHost.turn(10) { costReads() > before }
            return (kept, readAgain)
        }
        #expect(seen.kept, "the store holds the launch's reading: a card with none reads in each version")
        #expect(seen.readAgain, "the task's card read the costs again: the store's reading was old")
        #expect(screen.stayedHis)
    }

    /// The bug that this catches: a key of the table of the row count and the last row alone (Founderizer 0.1.545).
    /// The hub sorts the rows by day, agent, task and model, so a running task's own row is seldom the last: its tokens
    /// grew, the key stayed, and the table and the modal kept a lower cost than Stats and the task's card.
    @Test func theTablesKeyFollowsARowThatGrowsInTheMiddle() {
        func row(_ agent: String, task: Int?, input: Int, cost: Double?) -> TaskTokenSeries.Row {
            .init(day: "2026-12-04", agent: agent, task: task, model: "sonnet", input: input, cache_read: 0,
                  cache_write: 0, output: 10, calls: 1, cost: cost)
        }
        func series(_ running: Int, cost: Double? = 0.5) -> TaskTokenSeries {
            TaskTokenSeries(db: "one", by: TaskTokenSeries.fleetParts, zone: "UTC",
                            rows: [row("lead", task: 41, input: running, cost: cost), row("studio", task: nil, input: 5, cost: 0.1)])
        }
        let before = seriesFingerprint(series(100), nil)
        #expect(seriesFingerprint(series(900), nil) != before, "a running task's tokens grew in a row that is not the last")
        #expect(seriesFingerprint(series(100, cost: 0.9), nil) != before, "its list dollars changed")
        #expect(seriesFingerprint(series(100), nil) == before, "the same rows give the same key: no build for nothing")
    }

    /// The bug that this catches: a strip of the Tasks tab that sums its job rows (Founderizer 0.1.545). A lead's job
    /// row also shows its worker's spend, so the lead's list price held the worker's, and the worker's spend counted on
    /// both pages. The job row keeps the whole job; the strip, the lead's own task spend.
    @Test func aLeadsStripSumsItsOwnSpendWhileItsJobRowShowsTheWholeJob() throws {
        let now = 1_796_200_000.0
        func row(_ agent: String, task: Int, cost: Double) -> TaskTokenSeries.Row {
            .init(day: "2026-12-02", agent: agent, task: task, model: "sonnet", input: 100, cache_read: 0,
                  cache_write: 0, output: 10, calls: 1, cost: cost)
        }
        let series = TaskTokenSeries(db: "one", by: TaskTokenSeries.fleetParts, zone: "UTC",
                                     rows: [row("lead", task: 1, cost: 2.00), row("worker", task: 2, cost: 1.25)])
        // the worker's task ended first, so the job that ended is the lead's: a job goes to the agent of its task with
        // the latest activity (`Jobs`)
        func task(_ id: Int, owner: String, requester: String, parent: Int?, ended: Double) -> [String: Any] {
            var task: [String: Any] = [
                "id": id, "title": "Task \(id)", "details": "", "done_when": "Done", "needs": "none", "goal": "",
                "owner": owner, "requester": requester, "state": "completed", "accepted": 1, "created": now - 9_000,
                "started": now - 9_000, "last_activity": ended, "delivered": ended, "attempt": 1,
                "restarts": 0, "nudge_level": 0, "stop_sent": 0]
            if let parent { task["parent"] = parent; task["job"] = parent }
            return task
        }
        let state = try HubState.decode(try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": "one", "time": now,
            "agents": [["name": "lead", "role": "lead", "runtime": "claude", "can": []],
                       ["name": "worker", "role": "worker", "runtime": "claude", "can": []]],
            "tasks": [task(1, owner: "lead", requester: "owner", parent: nil, ended: now - 5_000),
                      task(2, owner: "worker", requester: "lead", parent: 1, ended: now - 6_000)],
            "notes": [], "permissions": [], "needs": [], "messages": [], "reports": []] as [String: Any]))
        let table = PreparedTable.build(agent: "lead", state: state, cache: nil, dailySeries: series, hourlySeries: nil,
                                        period: 7, includeOrphanSpend: false, includeJobSubtaskSpend: true, now: now)
        let shown = table.visible(status: .all, sort: .when, ascending: false, expanded: [], includeStanding: false)
        #expect(table.entries.count == 1, "one job: the lead's task and its worker's")
        #expect(abs((table.entries.first?.entry.totals.cost ?? 0) - 3.25) < 0.0001, "the job row shows the whole job")
        #expect(abs((shown.filteredTotals.cost ?? 0) - 2.00) < 0.0001, "the strip shows the lead's own task spend")
    }
}
