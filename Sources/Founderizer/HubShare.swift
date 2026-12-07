import FleetCore
import Foundation
import Observation

/// **This Mac's step on the hub's own server for "1 server"** (`OneServerRemote`), which the slider's Continue in the
/// manager's setup starts (`AgentSetupWizard.keep`), and the wait for the hub's reading after it.
///
/// **Its state lives here, in the store, one for each hub generation** (`FleetStore.hubShare`), as the connected apps' turn does
/// (`ConnectSwitchModel`): the step takes a minute or more and goes on whatever page shows, so a setup that is closed
/// with × while it runs and opened again shows the moving title of a step that runs, and then how it ended. A view
/// that kept this state lost it with ×, showed the slider's Continue over a step that still ran, and never showed why
/// that step stopped. No second step starts beside the first. A fleet that is made again at the same address has
/// another generation, and so a model of its own with no words of the fleet before it.
///
/// **Nothing here starts the step by itself.** `run` has two callers, both a press of the owner on this Mac: the Continue
/// of the slider's page, and a move onto the hub's own server from the Server menu of an agent's Runs on (`move`; F1 of
/// the owner's feedback, 22 November 2026, his "Yes, with that one confirmation").
@MainActor @Observable final class HubShareModel {
    private let hub: URL
    private let database: String
    /// **The step's one state** (the review of 3 December 2026: three flags and a count let the step be running and
    /// stopped at once, and a read counted while it ran). `idle`: no step of this run of the app ran, or the hub took a
    /// Continue after it (`taken`); the page may count reads of the hub's server there. `running`: the step runs now.
    /// `done`: it ended well, and the page waits for the hub's reading of the server's service. `stopped`: the step,
    /// or the wait after it, stopped: the slider shows again until a Continue that the hub took, with the words of why
    /// over its Continue while no other step of the slider took them away (`words`). `reads`: the reads since the
    /// hub's server was to become ready, which end that wait by a count.
    enum Phase: Equatable {
        case idle(reads: Int)
        case running
        case done(reads: Int)
        case stopped(words: String?)
    }
    private(set) var phase = Phase.idle(reads: 0)
    /// The step runs now.
    var running: Bool { phase == .running }
    /// The step ended well on this run of the app: the page waits for the hub's reading of the server's service.
    var done: Bool { if case .done = phase { true } else { false } }
    /// The step, or the wait after it, stopped: the slider shows again, whatever words stand over its Continue, until
    /// a Continue that the hub took (`taken`).
    var stopped: Bool { if case .stopped = phase { true } else { false } }
    /// What stopped it: the words of this Mac's step on the hub's server, or of the wait for the hub's reading of it.
    /// The slider's page shows them over Continue, and another step of the slider takes them away (nil): the step
    /// stays stopped. Words exist only for a step that stopped, so no other state takes any.
    var words: String? {
        get { if case .stopped(let words) = phase { words } else { nil } }
        set { if case .stopped = phase { phase = .stopped(words: newValue) } }
    }
    /// The reads that the wait for the hub's reading of its own server takes at most: 45 reads, 2 seconds apart.
    static let readsMost = 45
    /// **A move onto the hub's own server runs now** (`move`): the command, this Mac's step, the wait for the hub's
    /// reading, or the move again.
    private(set) var moving = false
    /// The agent of the newest such move on this run of the app, and what stopped it: its Server row says it in orange
    /// once the confirmation's card is closed. nil while it runs and once the agent moved.
    private(set) var mover: String?
    private(set) var moveWords: String?
    /// The server of that move: its stop goes once the hub's read says that the server takes the agent now, or that it
    /// runs there (`MoveMenu.refusalEnded`), on any later visit of the page.
    private(set) var moveServer: String?
    /// The reads of the hub's read of where the agent can go after root's step, at most: `readsMost`, 2 seconds apart.
    var moveReads = HubShareModel.readsMost
    /// **A root run, in place of the run over the owner's own SSH** (`CentralVaultModel.rootRun`), for a test of this
    /// model: for the program given, whether it ended well and what it printed. nil in the app.
    var rootStep: (@MainActor (FleetStore, String) async throws -> (ok: Bool, output: String))?

    init(hub: URL, database: String) { self.hub = hub; self.database = database }

    /// **A move onto the hub's own server from the Server menu of Runs on** (F1 P8; the owner's picture 3, "Yes, as
    /// drawn"). With his confirmation (`share`), once a root run of no weight shows that this Mac reaches that server as
    /// root (`OneServerProbe`), the hub writes that its own server takes agents, and moves the agent at
    /// once when that server has its server service. Else this Mac's step there makes that service (`run`, as the
    /// slider's Continue does), the hub's read of where the agent can go says that the server takes it, and the same
    /// move again runs, as onto every server. Without `share` the hub's server takes agents already and has no
    /// service yet: the step and the move are left. The same confirmation again after a step that stopped gets the
    /// hub's same answer, and the step runs again. `step`: the hub's read says that the server has no service yet
    /// (its `service` wait): only then do the root route and root's step run, so a Mac with no root SSH there does a
    /// move that the hub can do alone. It waits for the hub's read by a count of reads (`MoveMenu.sendsAfterRootStep`:
    /// the new service's first reading), and after the count it sends the move anyway, whose refusal says why in the
    /// hub's words. nil once the agent moved, else the hub's words or the step's.
    func move(agent: String, server: String, share: Bool, step: Bool = true, store: FleetStore) async -> String? {
        let elsewhere = String(l10n: "Founderizer has no current status of the hub.")
        guard store.hub == hub, store.state?.db == database else { return elsewhere }
        guard !running, !moving else { return String(l10n: "A step on the hub's server runs already. Try again when it has ended.") }
        moving = true; mover = agent; moveWords = nil; moveServer = server
        defer { moving = false }
        if share {
            // the root route first, where root's step comes: a Mac that cannot run it on that server writes no word
            if step, let words = await probe(store: store, server: server) { return keepStop(words) }
            switch await send(agent: agent, server: server, share: true, store: store) {
            case .refused(let words): return keepStop(words)
            case .moved: await store.refresh(); return nil
            case .rootStep:
                if !step, let words = await probe(store: store, server: server) { return keepStop(words) }
            }
        }
        await run(store: store, server: server)
        if stopped { return keepStop(words ?? String(l10n: "The hub has not answered. Try again.")) }
        for _ in 0..<moveReads {
            guard store.hub == hub, store.state?.db == database else { return keepStop(elsewhere) }
            if let read = try? await HubClient().moveTargets(hub: hub, database: database, agent: agent),
               MoveMenu.sendsAfterRootStep(read.servers.first(where: { $0.name == server })) { break }
            guard (try? await store.nap(2)) != nil else { return keepStop(elsewhere) }
        }
        switch await send(agent: agent, server: server, share: false, store: store) {
        case .refused(let words): return keepStop(words)
        case .moved, .rootStep: await store.refresh(); return nil
        }
    }

    /// **The root route to the hub's server** (`OneServerProbe`): nil when it ended well, else the words of its stop.
    private func probe(store: FleetStore, server: String) async -> String? {
        do {
            let run = try await root(OneServerProbe.program(), store: store)
            if run.ok { return nil }
            let last = run.output.split(whereSeparator: \.isNewline).last.map { String($0.prefix(300)) }
            return String(l10n: "The install on \(server) stopped: \(last ?? String(l10n: "It gave no reason."))")
        } catch {
            return HubError.said(error) ?? (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// One run as root on the hub's machine: the test's own (`rootStep`), or over the owner's own SSH.
    private func root(_ program: String, store: FleetStore) async throws -> (ok: Bool, output: String) {
        if let rootStep { return try await rootStep(store, program) }
        let answer = try await store.vaultModel().rootRun(program, store: store)
        return (answer.ok, answer.output)
    }

    /// The move's words of a stop, kept for the agent's Server row.
    private func keepStop(_ words: String) -> String {
        moveWords = words
        return words
    }

    /// The Server row of `agent` has shown its words, and a new press is on its way, or the hub's read says that its
    /// cause has passed: they go.
    func forgetMove(of agent: String) {
        if mover == agent, !moving { mover = nil; moveWords = nil; moveServer = nil }
    }

    private enum Sent { case moved, rootStep, refused(String) }

    /// One move command against the team.json that the app reads now, once more after another write changed it.
    private func send(agent: String, server: String, share: Bool, store: FleetStore) async -> Sent {
        for attempt in 0..<2 {
            do {
                let team = try await HubClient().team(hub: hub, database: database)
                guard store.hub == hub, store.state?.db == database else { return .refused(String(l10n: "The hub has not answered. Try again.")) }
                switch try await HubClient().moveAgent(hub: hub, database: database, client: store.installation,
                                                       agent: agent, sha256: team.sha256, server: server, shareHub: share) {
                case .moved: return .moved
                case .rootStep: return .rootStep
                }
            } catch let HubError.refusal(refused) {
                if refused.status == 409, attempt == 0, refused.means(.teamChanged) { continue }
                return .refused(refused.words)
            } catch {
                return .refused(String(l10n: "The hub has not answered. Try again."))
            }
        }
        return .refused(String(l10n: "The hub has not answered. Try again."))
    }

    /// **The step, as root on the hub's own server over the owner's connection**, as the central vault's install runs
    /// (`CentralVaultModel.rootRun`): the server gets its vault and its server service. `server`: the hub's server by
    /// its name, for the words of a stop.
    ///
    /// **It runs only while the store shows this model's own hub and generation.** The caller takes the model at the
    /// press on Continue, so a store that went to another hub before this line runs nothing there: the press was for
    /// this hub.
    func run(store: FleetStore, server: String) async {
        guard !running, store.hub == hub, store.state?.db == database else { return }
        phase = .running
        // A step whose end set nothing (no case below can) never stands as running for good.
        defer { if running { phase = .idle(reads: 0) } }
        do {
            let output = try await root(OneServerRemote.program(), store: store).output
            switch OneServerRemote.outcome(output) {
            case .done: phase = .done(reads: 0)
            case .stopped(let says): stop(String(l10n: "The install on \(server) stopped: \(says)"))
            }
        } catch {
            stop(HubError.said(error) ?? (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// The step, or the wait after it, stopped: the slider shows again with these words, and its Continue starts the
    /// step again.
    func stop(_ words: String) {
        phase = .stopped(words: words)
    }

    /// The hub took a Continue of the slider: what stopped before it is over, and so is the wait of a step that ended
    /// well before it (the step that the Continue starts, if any, waits anew). A step that runs is left to its end.
    func taken() {
        if !running { phase = .idle(reads: 0) }
    }

    /// **One more read came while the page waits for the hub's reading of its own server's service**: after
    /// `readsMost` of them the wait stops with its words. It is a count of reads and no clock. A step that runs, and
    /// one that stopped already, count none.
    func countRead() {
        switch phase {
        case .idle(let reads):
            if reads + 1 > Self.readsMost { stop(String(l10n: "The hub has not answered. Try again.")) } else { phase = .idle(reads: reads + 1) }
        case .done(let reads):
            if reads + 1 > Self.readsMost { stop(String(l10n: "The hub has not answered. Try again.")) } else { phase = .done(reads: reads + 1) }
        case .running, .stopped:
            break
        }
    }
}
