import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **A move onto the hub's own server, from the Server menu of Runs on** (F1 of the owner's feedback, piece P8): the
/// confirmation, this Mac's root step on that server and the move again (`HubShareModel.move`), on a stand-in hub, with
/// a root step that prints what the test gives in place of the run over the owner's own SSH. Example data only.
struct HubShareMoveTests {
    struct Seen: Sendable {
        var unreached: String?
        var movesAfterUnreached = 0
        var first: String?
        var keptAfterOtherForget: String?
        var second: String?
        var runs: [String] = []         // each root run in its order: "probe" or "step"
        var moves: [Bool] = []          // each move command, true when it carried the confirmation
        var mover: String?
        var moverAfterForget: String?
        var reads = 0
    }

    /// The root runs' answers, one after the other for each kind (the root route's probe, and root's step), and the
    /// order of the runs.
    @MainActor final class Runs {
        var probes: [Bool]
        var steps: [String]
        var order: [String] = []
        var words: String??
        init(probes: [Bool], steps: [String]) { self.probes = probes; self.steps = steps }

        func run(_ program: String) -> (ok: Bool, output: String) {
            if program == OneServerProbe.program() {
                order.append("probe")
                let ok = probes.isEmpty ? true : probes.removeFirst()
                return (ok, ok ? "" : "ssh: connect to host main-box port 22: Connection refused")
            }
            order.append("step")
            let output = steps.isEmpty ? #"{"ok":true}"# : steps.removeFirst()
            return (true, output)
        }
    }

    private static let database = "share-\(UUID().uuidString)"

    /// What the stand-in hub knows: from which read on its read of where nova can go says that main-box takes it (the
    /// new service's first reading came), whether main-box has its service (a confirmation then moves nova at once),
    /// and how many reads came.
    final class StandIn: @unchecked Sendable {
        private let lock = NSLock()
        private let readyAt: Int
        private var reads = 0
        let serviced: Bool
        init(readyAt: Int, serviced: Bool = false) { self.readyAt = readyAt; self.serviced = serviced }
        var count: Int { lock.withLock { reads } }
        func read() -> Bool { lock.withLock { reads += 1; return reads >= readyAt } }
    }

    private static func reading() throws -> Data {
        let agents: [[String: Any]] = [
            ["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true],
            ["name": "nova", "role": "worker", "title": "Customer Support", "runtime": "claude", "can": [],
             "placed": true]]
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": database, "time": Int(Date().timeIntervalSince1970), "agents": agents,
            "tasks": [], "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [],
            "reports": [], "ui_features": [MoveTargets.feature, MoveTargets.shareFeature]] as [String: Any])
    }

    /// The hub's answers: team.json, the read of where nova can move (main-box waits for its new service's first
    /// reading, until `standIn` says that it came), and the move command, which gives the answer of the word to each
    /// command with the confirmation onto a server with no service (the hub's own answer after a root step that
    /// stopped) and the receipt of a move to each other one.
    private static func answers(_ request: LoopbackHub.Request, _ standIn: StandIn) -> (String, Data)? {
        func json(_ object: [String: Any]) -> (String, Data)? {
            (try? JSONSerialization.data(withJSONObject: object)).map { ("200 OK", $0) }
        }
        switch (request.method, request.path) {
        case ("GET", "/ui/team"):
            return json(["db": database, "revision": String(repeating: "b", count: 40),
                         "sha256": String(repeating: "a", count: 64), "open_tasks": [:] as [String: Int],
                         "lines": [["agent": "manager", "role": "manager", "reports_to": NSNull(), "machine": "hub",
                                    "runtime": "claude"]]])
        case ("GET", "/ui/team/agents/nova/move"):
            let ready = standIn.read()
            return json(["db": database, "time": 1, "agent": "nova", "server": "nova-box", "servers": [
                ["name": "main-box", "kind": "linux", "hub": true, "agents": 1, "to": ready,
                 "why": ready ? [] : ["no_reading"], "waits": [] as [String], "share_hub": false]]])
        case ("POST", "/ui/team/agents/nova/move"):
            let body = (try? JSONSerialization.jsonObject(with: Data(request.body.utf8))) as? [String: Any] ?? [:]
            var receipt: [String: Any] = ["ok": true, "request_id": body["request_id"] ?? "", "agent": "nova",
                                          "server": "main-box", "was": "nova-box", "runtime": "claude",
                                          "revision": String(repeating: "c", count: 40),
                                          "sha256": String(repeating: "d", count: 64)]
            if body["share_hub"] as? Bool == true, !standIn.serviced {
                receipt.merge(["hub_shared": true, "root_step": true]) { $1 }
            }
            else { receipt["job"] = 9 }
            return json(receipt)
        default:
            return nil
        }
    }

    /// The stand-in hub answers the three routes of a move from `answers`, through `LoopbackHub.answer`.
    private static func serve(_ hub: LoopbackHub, _ standIn: StandIn) {
        for (method, path) in [("GET", "/ui/team"), ("GET", "/ui/team/agents/nova/move"),
                               ("POST", "/ui/team/agents/nova/move")] {
            hub.answer(method, path) { (status: 200, body: answers($0, standIn)?.1 ?? Data()) }
        }
    }

    /// **The card's Move in its order, and again after a stop** (the readers of 23 November 2026: the card's Move was a
    /// dead end, as the hub answered "did not join with a join code"). A Mac that does not reach the server as root
    /// sends no word. Then the hub's word, and root's step stops: its words are the move's stop, kept for the agent's
    /// Server row until a press of that agent ends them. Move again: the root route, the confirmation again gets the
    /// word's answer again, the step runs again and ends well, the read says that the server takes nova once the new
    /// service's first reading came (the first read after the step does not yet), and the move goes with no
    /// confirmation.
    @Test func aMoveAgainAfterARootStepThatStoppedRunsTheStepAgainAndThenTheMove() async throws {
        let (seen, _) = try await ViewHost.onMainLoop(limit: 60) { () -> Seen in
            var seen = Seen()
            let state = try Self.reading()
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            let standIn = StandIn(readyAt: 2)
            Self.serve(hub, standIn)
            _ = ViewHost.store(try HubState.decode(state))         // the test's own defaults and folder
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            let store = FleetStore()
            Task { await store.refresh() }
            ViewHost.turn(10) { store.state?.db == Self.database }
            let share = HubShareModel(hub: store.hub, database: Self.database)
            let runs = Runs(probes: [false], steps: [#"{"ok":false,"error":"Permission denied (publickey)."}"#])
            share.rootStep = { _, program in runs.run(program) }
            @MainActor func press() -> String? {
                runs.words = nil
                Task { runs.words = .some(await share.move(agent: "nova", server: "main-box", share: true, store: store)) }
                ViewHost.turn(20) { runs.words != nil }
                return runs.words ?? "no answer"
            }
            @MainActor func moves() -> [LoopbackHub.Request] {
                hub.requests.filter { $0.method == "POST" && $0.path == "/ui/team/agents/nova/move" }
            }
            seen.unreached = press()
            seen.movesAfterUnreached = moves().count
            seen.first = press()
            share.forgetMove(of: "manager")             // another agent's press ends nothing of nova's
            seen.keptAfterOtherForget = share.moveWords
            seen.second = press()
            seen.reads = standIn.count
            seen.runs = runs.order
            seen.moves = moves().map { $0.body.contains("\"share_hub\"") }
            seen.mover = share.mover
            share.forgetMove(of: "nova")
            seen.moverAfterForget = share.mover
            return seen
        }
        #expect(seen.unreached == "The install on main-box stopped: ssh: connect to host main-box port 22: Connection refused")
        #expect(seen.movesAfterUnreached == 0)
        #expect(seen.first == "The install on main-box stopped: Permission denied (publickey).")
        #expect(seen.keptAfterOtherForget == seen.first)
        #expect(seen.second == nil)
        #expect(seen.runs == ["probe", "probe", "step", "probe", "step"])
        #expect(seen.moves == [true, true, false])
        #expect(seen.reads == 2)
        #expect(seen.mover == "nova")
        #expect(seen.moverAfterForget == nil)
    }

    /// **No root run where the hub can move the agent alone, and the move after the count of reads** (the readers of
    /// round 2). The hub's own server has its service (the word was given and taken away): the confirmation moves nova in
    /// one command, with no root route and no root step, so a Mac with no root SSH there can do it. A press on the row
    /// with the `service` wait and no card: root's step, then the reads; when no read says that the server takes nova
    /// within the count, the move goes anyway, and the hub's answer says what is true.
    @Test func noRootRunWhereTheHubMovesAloneAndTheMoveAfterTheCount() async throws {
        struct Seen: Sendable { var alone: String?; var aloneRuns: [String] = []; var counted: String?
                                var countedRuns: [String] = []; var reads = 0; var moves: [Bool] = [] }
        let (seen, _) = try await ViewHost.onMainLoop(limit: 60) { () -> Seen in
            var seen = Seen()
            let state = try Self.reading()
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            let serviced = StandIn(readyAt: .max, serviced: true)
            Self.serve(hub, serviced)
            _ = ViewHost.store(try HubState.decode(state))
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            let store = FleetStore()
            Task { await store.refresh() }
            ViewHost.turn(10) { store.state?.db == Self.database }
            let share = HubShareModel(hub: store.hub, database: Self.database)
            let runs = Runs(probes: [], steps: [])
            share.rootStep = { _, program in runs.run(program) }
            share.moveReads = 2
            @MainActor func press(share confirm: Bool, step: Bool) -> String? {
                runs.words = nil
                Task {
                    runs.words = .some(await share.move(agent: "nova", server: "main-box", share: confirm, step: step,
                                                        store: store))
                }
                ViewHost.turn(20) { runs.words != nil }
                return runs.words ?? "no answer"
            }
            seen.alone = press(share: true, step: false)
            seen.aloneRuns = runs.order
            seen.counted = press(share: false, step: true)
            seen.countedRuns = runs.order
            seen.reads = serviced.count
            seen.moves = hub.requests.filter { $0.method == "POST" && $0.path == "/ui/team/agents/nova/move" }
                .map { $0.body.contains("\"share_hub\"") }
            return seen
        }
        #expect(seen.alone == nil)
        #expect(seen.aloneRuns.isEmpty)
        #expect(seen.counted == nil)
        #expect(seen.countedRuns == ["step"])
        #expect(seen.reads == 2)
        #expect(seen.moves == [true, false])
    }

    /// **The words of the Server row after a move from the menu** (`AgentSetupView.moveStop`): the refusal of the page's
    /// own move first; else the stop of a move onto the hub's own server, of this agent only, once it runs no more.
    @Test func theServerRowSaysTheStopOfItsOwnAgentsMoveOnly() {
        #expect(AgentSetupView.moveStop(error: "Refused.", agent: "nova", mover: "nova", moving: false, words: "Stopped.")
                == "Refused.")
        #expect(AgentSetupView.moveStop(error: nil, agent: "nova", mover: "nova", moving: false, words: "Stopped.")
                == "Stopped.")
        #expect(AgentSetupView.moveStop(error: nil, agent: "nova", mover: "nova", moving: true, words: "Stopped.") == nil)
        #expect(AgentSetupView.moveStop(error: nil, agent: "nova", mover: "juno", moving: false, words: "Stopped.") == nil)
    }

    /// The root step of a test, held until the test lets it end.
    @MainActor final class Gate { var open = false }

    /// **The step's one state** (`HubShareModel.Phase`): no read of the page's wait stops a step that runs, a Continue
    /// that the hub took ends the wait of a step that ended well, the slider's own move takes the words of a stop and
    /// leaves the step stopped, and words stand only over a stop. Flags that let a read stop a running step (the slider
    /// showed over a step that went on), a `taken` that kept the wait before it, or words with no stop fail here.
    @Test func noReadStopsAStepThatRunsAndWordsStandOnlyOverAStop() async throws {
        struct Seen: Sendable {
            var runsAfterReads = false; var done = false; var doneAfterTaken = true; var idleWords: String?
            var stoppedWithoutWords = false; var stoppedByCount = false
        }
        let (seen, _) = try await ViewHost.onMainLoop(limit: 30) { () -> Seen in
            var seen = Seen()
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []))
            let share = HubShareModel(hub: store.hub, database: store.state?.db ?? "")
            let gate = Gate()
            share.rootStep = { _, _ in
                while !gate.open { try await Task.sleep(for: .milliseconds(10)) }
                return (true, #"{"ok":true}"#)
            }
            Task { await share.run(store: store, server: "main-box") }
            ViewHost.turn(5) { share.running }
            for _ in 0...HubShareModel.readsMost { share.countRead() }
            seen.runsAfterReads = share.running && !share.stopped
            gate.open = true
            ViewHost.turn(5) { !share.running }
            seen.done = share.done
            share.taken()
            seen.doneAfterTaken = share.done
            share.words = "Not a stop."
            seen.idleWords = share.words
            share.stop("The install on main-box stopped.")
            share.words = nil
            seen.stoppedWithoutWords = share.stopped && share.words == nil
            share.taken()
            for _ in 0...HubShareModel.readsMost { share.countRead() }
            seen.stoppedByCount = share.stopped && share.words != nil
            return seen
        }
        #expect(seen.runsAfterReads, "a read stopped a step that runs")
        #expect(seen.done && !seen.doneAfterTaken, "the hub's Continue kept the wait of the step before it")
        #expect(seen.idleWords == nil && seen.stoppedWithoutWords)
        #expect(seen.stoppedByCount)
    }
}
