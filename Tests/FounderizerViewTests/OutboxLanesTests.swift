import Foundation
import FleetCore
import Testing
@testable import Founderizer

/// **A write that waits for its receipt holds only its own lane** (R23; `FleetStore`'s own sends on a stand-in hub,
/// `LoopbackHub`, which holds the answers that a test names). The bugs that they catch: a message with no receipt holds
/// every other chat, card and task, as the one global request of before did; a second message to the same chat
/// overtakes the first; a second press of Send sends the same words twice, because they stayed in the box; a 409's new
/// request loses its place in its lane, the store stops rebasing, or one caller gets another command's receipt.
/// Example names only.
@Suite(.serialized, .timeLimit(.minutes(10))) struct OutboxLanesTests {
    private static let now = Int(Date().timeIntervalSince1970)

    /// A reading with the manager, Nova and Atlas, each with its chat, and the open card 7 with two options.
    private static func reading(features: [String]) throws -> Data {
        let agents: [[String: Any]] = [("manager", "Fleet Manager"), ("nova", "Nova"), ("atlas", "Atlas")].map {
            ["name": $0.0, "role": $0.0 == "manager" ? "manager" : "worker", "title": $0.1, "runtime": "claude",
             "can": [String](), "placed": true]
        }
        let need: [String: Any] = ["id": 7, "title": "Choose the day of the move", "why": "", "todo": "",
                                   "raised": now - 300, "by": "manager", "answered": NSNull(),
                                   "options": ["Friday", "Monday"]]
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": "lanes-\(UUID().uuidString)", "time": now, "agents": agents, "tasks": [],
            "holds": [], "outcomes": [], "notes": [], "needs": [need], "permissions": [], "messages": [], "reports": [],
            "ui_features": features] as [String: Any])
    }

    /// The outbox of the test's folder: no request of another test is in it, and none of this one stays.
    @MainActor private static func clearOutbox() {
        try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer/pending.json"))
    }

    /// A store of the app that reads `hub`, after the hub's first answer: it can write.
    @MainActor private static func store(on hub: LoopbackHub, _ reading: Data) throws -> FleetStore {
        _ = ViewHost.store(try HubState.decode(reading))         // the test's own defaults and folder
        AppDefaults.store.set(hub.address, forKey: "hubAddress")
        clearOutbox()
        let store = FleetStore()
        Task { await store.refresh() }
        guard ViewHost.turn(10, until: { store.canWrite }) else {
            throw ViewHost.Missing(description: "the stand-in hub's reading did not reach the store")
        }
        return store
    }

    private static func fields(_ request: LoopbackHub.Request) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(request.body.utf8)) as? [String: Any]) ?? [:]
    }

    private static func posts(_ hub: LoopbackHub, _ path: String) -> [LoopbackHub.Request] {
        hub.requests.filter { $0.method == "POST" && $0.path == path }
    }

    /// The hub's receipt of a message or an answer, for the request that it names.
    private static func receipt(_ sent: [String: Any], client: String) -> Data {
        let receipt: [String: Any] = [
            "ok": true, "request_id": sent["request_id"] ?? "", "event_id": 2, "created": Double(now), "read_at": NSNull(),
            "replayed": false, "client": client, "recipient": sent["recipient"] ?? NSNull(),
            "replaces_request_id": NSNull(), "attachments": [Int]()]
        return (try? JSONSerialization.data(withJSONObject: receipt)) ?? Data()
    }

    /// The hub's receipt of an agent's activation, with the new version of the team file, `sha` 64 times.
    private static func activation(_ sent: [String: Any], agent: String, sha: String, client: String) -> Data {
        let receipt: [String: Any] = [
            "ok": true, "request_id": sent["request_id"] ?? "", "client": client, "replayed": false, "agent": agent,
            "sha256": String(repeating: sha, count: 64), "revision": String(repeating: "2", count: 40),
            "changed": [Any](), "updates_requested": [String](), "settings_pending": false]
        return (try? JSONSerialization.data(withJSONObject: receipt)) ?? Data()
    }

    struct Lanes: Sendable {
        var firstWent = false, boxEmptied = false, pressedAgainSentNothing = false
        var needWent = false, atlasWent = false, othersLeft = false
        var queuedBehind = false, secondWaited = false, drained = false
        var order: [String] = []
        var newDraftStayed = false
    }

    /// **The case of R23**: Nova's first message goes and the hub holds its receipt. Meanwhile his answer to card 7 and
    /// his message to Atlas go, each with its receipt, and his second message to Nova waits strictly behind the first:
    /// it goes only after the first one's receipt. Send again with the box that his first message emptied sends nothing.
    @Test func aMessageThatWaitsForItsReceiptHoldsOnlyItsOwnChat() async throws {
        let (seen, _) = try await ViewHost.onMainLoop(limit: 90) { () -> Lanes in
            var seen = Lanes()
            let reading = try Self.reading(features: ["direct_chat"])
            let hub = try LoopbackHub(state: reading)
            defer { hub.stop() }
            hub.answerApart()
            let release = DispatchSemaphore(value: 0)
            defer { release.signal() }          // a test that stops halfway leaves no answer held
            let store = try Self.store(on: hub, reading)
            defer { Self.clearOutbox() }
            let client = store.installation
            hub.answer("POST", "/ui/messages") { request in
                let sent = Self.fields(request)
                if sent["text"] as? String == "First to Nova" { _ = release.wait(timeout: .now() + 30) }
                return (200, Self.receipt(sent, client: client))
            }
            hub.answer("POST", "/ui/needs/7") { request in (200, Self.receipt(Self.fields(request), client: client)) }

            store.destination = .agent("nova")
            store.setDraft("First to Nova", for: "nova")
            Task { await store.send() }
            seen.firstWent = ViewHost.turn(10) { Self.posts(hub, "/ui/messages").count == 1 }
            seen.boxEmptied = store.draft(for: "nova").isEmpty
            Task { await store.send() }
            ViewHost.turn(1)
            seen.pressedAgainSentNothing = store.outboxRequests.count == 1 && Self.posts(hub, "/ui/messages").count == 1

            guard let need = store.openNeeds.first(where: { $0.id == 7 }) else {
                throw ViewHost.Missing(description: "card 7 is not open")
            }
            Task { await store.answer(need, choice: 0) }
            store.destination = .agent("atlas")
            store.setDraft("Status of Atlas", for: "atlas")
            Task { await store.send() }
            seen.needWent = ViewHost.turn(10) { !Self.posts(hub, "/ui/needs/7").isEmpty }
            seen.atlasWent = ViewHost.turn(10) { Self.posts(hub, "/ui/messages").count == 2 }
            seen.othersLeft = ViewHost.turn(10) { store.outboxRequests.map(\.text) == ["First to Nova"] }

            store.destination = .agent("nova")
            store.setDraft("Second to Nova", for: "nova")
            Task { await store.send() }
            ViewHost.turn(10) { store.outboxRequests.count == 2 }
            seen.queuedBehind = store.outboxQueue.requests(in: .chat("nova")).map(\.text) == ["First to Nova", "Second to Nova"]
            ViewHost.turn(1)
            seen.secondWaited = Self.posts(hub, "/ui/messages").count == 2

            store.setDraft("Second to Nova", for: "nova")
            release.signal()
            seen.drained = ViewHost.turn(10) { store.outboxRequests.isEmpty && !store.sending }
            seen.newDraftStayed = store.draft(for: "nova") == "Second to Nova"
            seen.order = Self.posts(hub, "/ui/messages").compactMap { Self.fields($0)["text"] as? String }
            return seen
        }
        #expect(seen.firstWent, "Nova's first message went")
        #expect(seen.boxEmptied, "its words left the box when the outbox kept them")
        #expect(seen.pressedAgainSentNothing, "Send again sent the same words a second time")
        #expect(seen.needWent && seen.atlasWent, "card 7 and Atlas's chat waited behind Nova's message")
        #expect(seen.othersLeft, "card 7's answer and Atlas's message have their receipts")
        #expect(seen.queuedBehind, "the second message to Nova waits behind the first in its lane")
        #expect(seen.secondWaited, "the second message to Nova went before the first one's receipt")
        #expect(seen.newDraftStayed, "a receipt cleared identical words typed after enqueue")
        #expect(seen.drained, "the lane did not go on after the first one's receipt")
        #expect(seen.order == ["First to Nova", "Status of Atlas", "Second to Nova"])
    }

    @Test func aRestartRetriesOldDatabaseCleanupAndALateReceiptCannotReviveItsLane() async throws {
        let (passed, _) = try await ViewHost.onMainLoop(limit: 90) { () -> Bool in
            let reading = try Self.reading(features: ["direct_chat"])
            let state = try HubState.decode(reading)
            let hub = try LoopbackHub(state: reading)
            defer { hub.stop() }
            hub.answerApart()
            _ = ViewHost.store(state)
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            Self.clearOutbox()
            defer { Self.clearOutbox() }
            let outbox = Outbox(file: AppFolders.support.appendingPathComponent("Founderizer/pending.json"))
            let address = try HubClient.address(hub.address)
            let old = PendingRequest(hub: address, database: "before", client: "local", recipient: "nova", text: "Old")
            let current = PendingRequest(hub: address, database: state.db, client: "local", recipient: "atlas", text: "Current")
            try outbox.enqueue(old)
            try outbox.enqueue(current)
            let store = FleetStore()
            guard store.state == nil, store.outboxRequests == [old, current] else {
                throw ViewHost.Missing(description: "the restart did not restore both requests without a cached reading")
            }
            let saved = try Data(contentsOf: outbox.file)
            try Data("unreadable".utf8).write(to: outbox.file, options: .atomic)
            Task { await store.refresh() }
            guard ViewHost.turn(10, until: { store.firstReadEnded && store.state?.db == state.db }),
                  store.outboxRequests == [old, current] else {
                throw ViewHost.Missing(description: "the failed cleanup lost a request in memory")
            }
            try saved.write(to: outbox.file, options: .atomic)
            Task { await store.refresh() }
            guard ViewHost.turn(10, until: { store.outboxRequests == [current] }),
                  try outbox.loadAll() == [current] else {
                throw ViewHost.Missing(description: "the next read did not remove only the old database request on disk")
            }

            let release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            let client = store.installation
            hub.answer("POST", "/ui/messages") { request in
                _ = release.wait(timeout: .now() + 30)
                return (200, Self.receipt(Self.fields(request), client: client))
            }
            store.destination = .agent("nova")
            store.setDraft("Sent to the previous database", for: "nova")
            var finished = false
            Task { await store.send(); finished = true }
            guard ViewHost.turn(10, until: { Self.posts(hub, "/ui/messages").count == 1 }) else {
                throw ViewHost.Missing(description: "the first write did not reach the hub")
            }
            store.setDraft("Queued in the previous database", for: "nova")
            Task { await store.send() }
            guard ViewHost.turn(10, until: { store.outboxQueue.requests(in: .chat("nova")).count == 2 }) else {
                throw ViewHost.Missing(description: "the second write did not enter the same lane")
            }
            hub.give(try Self.reading(features: ["direct_chat"]))
            Task { await store.refresh() }
            guard ViewHost.turn(10, until: { store.state?.db != state.db && store.outboxRequests.isEmpty }) else {
                throw ViewHost.Missing(description: "the new database retained a request of the old one")
            }
            release.signal()
            guard ViewHost.turn(10, until: { finished }) else {
                throw ViewHost.Missing(description: "the send did not finish after its late receipt")
            }
            return try outbox.loadAll().isEmpty && store.lastReceipt == nil && Self.posts(hub, "/ui/messages").count == 1
        }
        #expect(passed, "a late receipt restored a request or sent the queued successor to a new database")
    }

    @MainActor final class Results {
        var nova: SaveResult?
        var atlas: (confirmed: Bool, receipt: ControlReceipt?)?
    }

    struct Rebased: Sendable {
        var heldFirst = false, atlasBehind = false, ended = false
        var novaSaved = false, novaSha: String?, atlasSha: String?
        var bases: [String] = [], ids: [String] = [], agents: [String] = []
        var teamRead = false
    }

    /// **A 409 of a stale base goes again in its own place** (`FleetStore.rebase`, on the hub's answer): Nova's
    /// activation against a team file that changed meanwhile gets the hub's 409, the store reads the new version, and
    /// the same change goes against it with a new number, in front of Atlas's activation, which waited behind it in the
    /// same lane. Each caller gets its own request's receipt: Nova's save the new version that its receipt names, and
    /// Atlas's command its own.
    @Test func aStaleBaseGoesAgainInItsPlaceAndEachCallerGetsItsOwnReceipt() async throws {
        let (seen, _) = try await ViewHost.onMainLoop(limit: 90) { () -> Rebased in
            var seen = Rebased()
            let reading = try Self.reading(features: ["agent_setup"])
            let database = try HubState.decode(reading).db
            let old = String(repeating: "a", count: 64), fresh = String(repeating: "c", count: 64)
            let hub = try LoopbackHub(state: reading)
            defer { hub.stop() }
            hub.answerApart()
            hub.give(try JSONSerialization.data(withJSONObject: [
                "db": database, "revision": String(repeating: "1", count: 40), "sha256": fresh,
                "lines": [["agent": "manager", "role": "manager", "reports_to": NSNull()]], "open_tasks": [String: Int]()
            ] as [String: Any]), at: "/ui/team")
            let release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            let store = try Self.store(on: hub, reading)
            defer { Self.clearOutbox() }
            let client = store.installation
            hub.answer("POST", "/ui/team/agents/nova") { request in
                let sent = Self.fields(request)
                guard sent["base_sha256"] as? String == fresh else {
                    _ = release.wait(timeout: .now() + 30)
                    return (409, Data(#"{"error":"team.json changed meanwhile; reload it"}"#.utf8))
                }
                return (200, Self.activation(sent, agent: "nova", sha: "d", client: client))
            }
            hub.answer("POST", "/ui/team/agents/atlas") { request in
                (200, Self.activation(Self.fields(request), agent: "atlas", sha: "e", client: client))
            }
            let results = Results()
            Task { results.nova = await store.save(.agentActivation(agent: "nova", sha256: old, active: true)) }
            seen.heldFirst = ViewHost.turn(10) { Self.posts(hub, "/ui/team/agents/nova").count == 1 }
            Task {
                results.atlas = await store.commandWithReceipt(.agentActivation(agent: "atlas", sha256: fresh, active: true))
            }
            ViewHost.turn(10) { store.outboxQueue.requests(in: .fleet).count == 2 }
            seen.atlasBehind = Self.posts(hub, "/ui/team/agents/atlas").isEmpty
                && store.outboxQueue.requests(in: .fleet).compactMap(\.command)
                    == [.agentActivation(agent: "nova", sha256: old, active: true),
                        .agentActivation(agent: "atlas", sha256: fresh, active: true)]
            release.signal()
            seen.ended = ViewHost.turn(15) { results.nova != nil && results.atlas != nil && !store.sending }
            if case .saved(let sha)? = results.nova { seen.novaSaved = true; seen.novaSha = sha }
            seen.atlasSha = results.atlas?.receipt?.sha256
            seen.teamRead = hub.requests.contains { $0.method == "GET" && $0.path == "/ui/team" }
            let writes = hub.requests.filter { $0.method == "POST" && $0.path.hasPrefix("/ui/team/agents/") }
            seen.agents = writes.map { String($0.path.dropFirst("/ui/team/agents/".count)) }
            seen.bases = writes.compactMap { Self.fields($0)["base_sha256"] as? String }
            seen.ids = writes.compactMap { Self.fields($0)["request_id"] as? String }
            return seen
        }
        let fresh = String(repeating: "c", count: 64)
        #expect(seen.heldFirst && seen.atlasBehind, "Atlas's activation waits behind Nova's in the fleet's lane")
        #expect(seen.ended, "the lane did not end")
        #expect(seen.teamRead, "the store read the team file's new version")
        #expect(seen.agents == ["nova", "nova", "atlas"], "the new request went in its place, in front of Atlas's")
        #expect(seen.bases == [String(repeating: "a", count: 64), fresh, fresh])
        #expect(seen.ids.count == 3 && seen.ids[0] != seen.ids[1], "the rebased change goes with a new number")
        #expect(seen.novaSaved && seen.novaSha == String(repeating: "d", count: 64), "Nova's save has its receipt")
        #expect(seen.atlasSha == String(repeating: "e", count: 64), "Atlas's command has its own receipt")
    }
}
