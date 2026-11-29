import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **The work of one reading is done once for it** (the owner, 26 November 2026, of typing and switching chats while
/// the fleet's readings come in): the chat, its panel and the sidebar read the same pieces at each of their draws, and
/// each piece walks every task, message or reply of the fleet (3,010 tasks on his). Each piece is worked out once for
/// each reading (`FleetStore.workedOut` counts them), says what the reading itself says, and the next reading gives
/// its own at once, never the piece of the reading before it.
@Suite(.serialized, .timeLimit(.minutes(10))) struct OncePerReadingWorkTests {
    static let now = Double(Int(Date().timeIntervalSince1970))

    static func task(_ id: Int, _ state: String, owner: String, parent: Int? = nil, follows: Int? = nil,
                     works: Bool? = nil, doing: String? = nil, accepted: Int? = nil, ago: Double = 600) -> [String: Any] {
        var row: [String: Any] = ["id": id, "title": "Task \(id)", "details": "", "done_when": "Checked", "needs": "none",
                                  "goal": "", "owner": owner, "requester": "manager", "state": state,
                                  "created": now - ago - 60, "attempt": 1, "restarts": 0, "nudge_level": 0, "stop_sent": 0,
                                  "started": now - ago, "last_activity": now - ago + Double(id)]
        row["parent"] = parent; row["follows"] = follows; row["works"] = works; row["doing"] = doing
        row["accepted"] = accepted
        if ["completed", "failed", "rejected", "canceled"].contains(state) { row["delivered"] = now - ago + Double(id) }
        return row
    }

    /// One reading of a fleet of four agents. Task 1 of lead waits for its subtask 2 of ops (`subtaskDone` ends it).
    /// Task 3 of dev delivered a result that its requester refused, and task 4 takes its work on (`laterDone` ends it,
    /// accepted). The manager has his message m1, which a reply answers when `replied`. The tasks come newest first.
    static func reading(db: String, subtaskDone: Bool = false, laterDone: Bool = false, replied: Bool = false,
                        features: [String] = []) throws -> HubState {
        try HubState.decode(readingData(db: db, subtaskDone: subtaskDone, laterDone: laterDone, replied: replied,
                                        features: features))
    }

    /// The same reading as JSON, as a hub sends it.
    static func readingData(db: String, subtaskDone: Bool = false, laterDone: Bool = false, replied: Bool = false,
                            features: [String] = []) throws -> Data {
        let agents: [[String: Any]] = ["manager", "lead", "dev", "ops"].map {
            ["name": $0, "role": $0 == "manager" ? "manager" : "worker", "runtime": "claude", "can": [], "placed": true]
        }
        let tasks: [[String: Any]] = [
            task(8, "working", owner: "dev", works: true, doing: "Runs the tests"),
            task(7, "failed", owner: "dev"),
            task(6, "input-required", owner: "lead"),
            task(5, "completed", owner: "dev", accepted: 1, ago: 3000),
            laterDone ? task(4, "completed", owner: "dev", follows: 3, accepted: 1)
                : task(4, "working", owner: "dev", follows: 3, works: true, doing: "Puts the review right"),
            task(3, "completed", owner: "dev", accepted: 0, ago: 1200),
            task(2, subtaskDone ? "completed" : "working", owner: "ops", parent: 1, works: true),
            task(1, "working", owner: "lead", works: false)]
        let message: [String: Any] = ["request_id": "m1", "recipient": "manager", "kind": "message", "text": "Move the shop",
                                      "event_id": 1, "created": now - 100, "client": "test", "asked": NSNull(),
                                      "need_id": NSNull(), "replaces_request_id": NSNull()]
        let reply: [String: Any] = ["id": 1, "agent": "manager", "text": "Done", "about": "", "created": now - 50,
                                    "in_reply_to": "m1", "pushed": false, "turn": NSNull()]
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": db, "time": now, "agents": agents, "tasks": tasks, "holds": [], "outcomes": [],
            "notes": [], "needs": [], "permissions": [], "messages": [message], "reports": replied ? [reply] : [],
            "ui_features": features] as [String: Any])
    }

    struct Seen: Sendable, Equatable {
        var first: [Int: [String]] = [:], firstIsTheReadings = false, readsInOneReading = 0
        var next: [Int: [String]] = [:], nextIsTheReadings = false, readsAfterTheNext = 0
    }

    /// The agents whose subtasks a task waits for, which each row of a thing that he asked for and that waits reads.
    @Test func theSubtaskWaitsOfEachReadingAreWorkedOutOnce() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            let db = "subtasks-\(UUID().uuidString)"
            let store = ViewHost.store(try Self.reading(db: db))
            var seen = Seen()
            let before = store.workedOut.subtaskWaits
            seen.first = store.subtaskWaits
            for _ in 0..<3 { _ = store.subtaskWaits }
            seen.firstIsTheReadings = seen.first == store.state?.subtaskWaits
            seen.readsInOneReading = store.workedOut.subtaskWaits - before
            store.state = try Self.reading(db: db, subtaskDone: true)
            seen.next = store.subtaskWaits
            seen.nextIsTheReadings = seen.next == store.state?.subtaskWaits
            seen.readsAfterTheNext = store.workedOut.subtaskWaits - before
            return seen
        }
        #expect(seen == Seen(first: [1: ["ops"]], firstIsTheReadings: true, readsInOneReading: 1,
                             next: [:], nextIsTheReadings: true, readsAfterTheNext: 2))
    }

    struct Waiting: Sendable, Equatable {
        var firstWaits = false, firstIsTheReadings = false, readsInOneReading = 0
        var nextWaits = true, readsAfterTheNext = 0
    }

    /// What a chat waits for, which its line, the rows of his asks and its agent's row of the sidebar read.
    @Test func whatAChatWaitsForIsWorkedOutOnceForEachReading() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> Waiting in
            let db = "waiting-\(UUID().uuidString)"
            let store = ViewHost.store(try Self.reading(db: db))
            var seen = Waiting()
            let before = store.workedOut.waiting
            let first = store.chatWaiting(for: "manager", onItsWay: false)
            for _ in 0..<3 { _ = store.chatWaiting(for: "manager", onItsWay: false); _ = store.thinks("manager") }
            seen.readsInOneReading = store.workedOut.waiting - before
            if let state = store.state, let manager = state.agents.first(where: { $0.name == "manager" }) {
                seen.firstWaits = first != nil
                seen.firstIsTheReadings = first == manager.chatWaiting(in: state, sending: false, fresh: store.isFresh,
                                                                       until: { fleetComingTime($0, now: state.time) })
            }
            // the reply comes in the next reading: the chat waits no more, at once
            store.state = try Self.reading(db: db, replied: true)
            seen.nextWaits = store.chatWaiting(for: "manager", onItsWay: false) != nil
            seen.readsAfterTheNext = store.workedOut.waiting - before
            return seen
        }
        #expect(seen == Waiting(firstWaits: true, firstIsTheReadings: true, readsInOneReading: 1,
                                nextWaits: false, readsAfterTheNext: 2))
    }

    struct SendWait: Sendable, Equatable {
        var before: String?, during: String?, duringIsTheReadings = false
    }

    /// **His message on its way gives the chat its own wait at once** (`FleetStore.WaitingKey` holds `sending`): the
    /// chat had nothing to wait for, he sends, and while the send is on its way the chat waits for it, as the rule
    /// says, and not with the answer that the reading gave before the send.
    @Test func aSendOnItsWayGivesTheChatItsOwnWait() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> SendWait in
            let reading = try Self.readingData(db: "send-wait-\(UUID().uuidString)", replied: true)
            let hub = try LoopbackHub(state: reading)
            defer { hub.stop() }
            hub.hold("POST", "/ui/messages")                  // the send stays on its way
            _ = ViewHost.store(try HubState.decode(reading))  // the test's own defaults and folder
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            // no outbox of an earlier test's store: this store starts with no send of its own
            try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer"))
            let store = FleetStore()
            Task { await store.refresh() }
            guard ViewHost.turn(20, until: { store.canWrite }) else {
                throw ViewHost.Missing(description: "the loopback hub's reading did not reach the store: state \(store.state != nil), "
                    + "error \(store.connectionError ?? "none"), sending \(store.sending), pending \(store.pending != nil)")
            }
            store.destination = .agent("manager")
            var seen = SendWait()
            seen.before = store.chatWaiting(for: "manager", onItsWay: true)?.says
            store.setDraft("Plan the week", for: "manager")
            Task { await store.send() }
            guard ViewHost.turn(5, until: { store.sending }) else {
                throw ViewHost.Missing(description: "the send did not start")
            }
            let during = store.chatWaiting(for: "manager", onItsWay: true)
            seen.during = during?.says
            if let state = store.state, let manager = state.agents.first(where: { $0.name == "manager" }) {
                seen.duringIsTheReadings = during == manager.chatWaiting(in: state, sending: true, fresh: store.isFresh,
                                                                         until: { fleetComingTime($0, now: state.time) })
            }
            // the held send ends with the hub, and its outbox goes, so no later test's store starts with it
            hub.stop()
            ViewHost.turn(10) { !store.sending }
            try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer"))
            return seen
        }
        #expect(seen.before == nil && seen.during != nil && seen.duringIsTheReadings, "\(seen)")
    }

    struct Work: Sendable, Equatable {
        var sameAsTheCard = false, refusedIsInWork = false, refusedNotEnded = false, failedEnded = false
        var readsInOneReading = 0
        var nextSameAsTheCard = false, nextChanged = false, readsAfterTheNext = 0
    }

    /// The card Work of an agent's panel: the same rows as the card made from the reading, a refused result that a later
    /// task takes on neither done nor failed (`AgentWork`'s rule), and the next reading's own rows.
    @Test func theCardWorkIsMadeOnceForEachReadingWithTheSameRows() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> Work in
            let db = "work-\(UUID().uuidString)"
            let store = ViewHost.store(try Self.reading(db: db))
            var seen = Work()
            let before = store.workedOut.workCards
            func same(_ kept: WorkCard?, _ state: HubState?) -> Bool {
                guard let kept, let state else { return false }
                let made = WorkCard(state, agent: "dev", asks: state.asks)
                return kept.waits == made.waits && kept.working == made.working && kept.ended == made.ended
            }
            let first = store.workCard(of: "dev")
            for _ in 0..<2 { _ = store.workCard(of: "dev") }
            seen.readsInOneReading = store.workedOut.workCards - before
            seen.sameAsTheCard = same(first, store.state)
            // the thing of tasks 3 and 4 is in work, and not ended (task 7 of its own failed, and ended so)
            let review = first?.working.first { $0.words == "Puts the review right" }
            seen.refusedIsInWork = review != nil
            seen.refusedNotEnded = review.map { review in first?.ended.contains { $0.id == review.id } == false } == true
            seen.failedEnded = first?.ended.contains { $0.end == .failed } == true
            store.state = try Self.reading(db: db, laterDone: true)
            let next = store.workCard(of: "dev")
            seen.nextSameAsTheCard = same(next, store.state)
            seen.nextChanged = next?.working != first?.working || next?.ended != first?.ended
            seen.readsAfterTheNext = store.workedOut.workCards - before
            return seen
        }
        #expect(seen == Work(sameAsTheCard: true, refusedIsInWork: true, refusedNotEnded: true, failedEnded: true,
                             readsInOneReading: 1,
                             nextSameAsTheCard: true, nextChanged: true, readsAfterTheNext: 2))
    }

    /// The open tasks of each agent, which its panel reads as its sidebar row does: every task of the agent that is
    /// not over, in the reading's order.
    @Test func eachAgentsOpenTasksAreItsTasksThatAreNotOverInTheReadingsOrder() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String: [Int]] in
            let store = ViewHost.store(try Self.reading(db: "open-\(UUID().uuidString)"))
            var seen: [String: [Int]] = [:]
            for agent in ["lead", "dev", "ops", "manager"] {
                let open = (store.openTasksByAgent[agent] ?? []).map(\.id)
                let filtered = (store.state?.tasks ?? []).filter { $0.owner == agent && !$0.isTerminal }.map(\.id)
                seen[agent] = open == filtered ? open : [-1] + open
            }
            return seen
        }
        #expect(seen == ["lead": [6, 1], "dev": [8, 4], "ops": [2], "manager": []])
    }
}
