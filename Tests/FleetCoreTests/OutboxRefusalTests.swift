import Foundation
import Testing
@testable import FleetCore

/// **A refused request keeps the hub's refusal as fields** (`PendingRequest.hubRefusal`, `refuse(_:)`, `refusedByHub`): its
/// status, its English line, its code and its names, with the English text beside them that the mark `refusal` and the
/// older readers stand on. A file that an older version wrote has its words only as that text, and is read as it was.
struct OutboxRefusalTests {
    private let hub = URL(string: "http://100.64.0.1:8765")!
    private let base = String(repeating: "a", count: 64)
    private let silent = HubRefusal(status: 409, hubWords: "vps-2 sent no reading in the last 10 minutes: check that it is on",
                                    code: "server_silent", names: ["server": "vps-2"])

    private func request(_ command: OwnerCommand? = nil) -> PendingRequest {
        PendingRequest(hub: hub, database: "db", client: "local", command: command, text: "hello")
    }

    private func file() -> Outbox {
        Outbox(file: FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString)/pending.json"))
    }

    // MARK: what a refusal writes

    @Test func aRefusedRequestKeepsItsFieldsAndTheEnglishTextTogether() throws {
        var refused = request()
        #expect(refused.refusal == nil && refused.hubRefusal == nil && refused.refusedByHub == nil)
        refused.refuse(silent)
        // The mark that every reader of `refusal` stands on, in the English that `refusalStatus(in:)` reads back, whatever
        // the language of the device.
        #expect(refused.refusal == "Hub refused the request (409): vps-2 sent no reading in the last 10 minutes: check that it is on")
        #expect(HubError.refusalStatus(in: refused.refusal ?? "") == 409)
        #expect(refused.hubRefusal == silent && refused.refusedByHub == silent)
    }

    @Test func theFieldsSurviveTheDiskAndTheRequestKeepsItsIdentity() throws {
        let outbox = file()
        defer { try? FileManager.default.removeItem(at: outbox.file.deletingLastPathComponent()) }
        let sent = request()
        try outbox.save(sent)
        #expect(try outbox.load()?.refusedByHub == nil)
        var refused = sent
        refused.refuse(silent)
        try outbox.save(refused)
        let loaded = try #require(try outbox.load())
        #expect(loaded == refused && loaded.requestID == sent.requestID)
        #expect(loaded.refusedByHub?.code == "server_silent" && loaded.refusedByHub?.names == ["server": "vps-2"])
    }

    // MARK: what an older version wrote

    @Test func aFileThatAnOlderVersionWroteIsReadAsItWas() throws {
        var older = request()
        older.refusal = "Hub refused the request (409): team.json changed meanwhile; reload it"
        let data = try JSONEncoder().encode(older)
        #expect(!String(decoding: data, as: UTF8.self).contains("hubRefusal"))
        let loaded = try JSONDecoder().decode(PendingRequest.self, from: data)
        #expect(loaded.hubRefusal == nil)
        #expect(loaded.refusedByHub == HubRefusal(status: 409, hubWords: "team.json changed meanwhile; reload it"))
        #expect(loaded.refusedByHub?.code == nil && loaded.refusedByHub?.names.isEmpty == true)
        // And a refusal of an older file that said nothing: the hub's fallback line.
        older.refusal = "Hub refused the request (503): Unexpected HTTP response."
        #expect(older.refusedByHub == HubRefusal(status: 503, hubWords: HubError.unexplained))
    }

    @Test func wordsThatNoStatusStandsInFrontOfAreTheAppsOwnAndStayAsTheyAre() throws {
        var own = request()
        own.refusal = "The hub refused registered login text (422). Saved text and drafts were removed."
        #expect(own.refusedByHub == nil)
        #expect(own.refusalLine == "The hub refused registered login text (422). Saved text and drafts were removed.")
        let none = request()
        #expect(none.refusalLine == nil && none.delivery == .waiting)
        // **A 422's scrub over a request that the hub refused before**: the app's words end the fields of that refusal,
        // which stood in front of them (the Discard line said the 409).
        var refused = request()
        refused.refuse(HubRefusal(status: 409, hubWords: "team.json changed meanwhile; reload it"))
        #expect(refused.delivery == .refusedByHub(HubRefusal(status: 409, hubWords: "team.json changed meanwhile; reload it")))
        let scrubbed = try #require(Outbox.scrubbing([refused], rejecting: refused.requestID)).rejected
        #expect(scrubbed.hubRefusal == nil && scrubbed.refusedByHub == nil)
        #expect(scrubbed.refusalLine == "The hub refused registered login text (422). Saved text and drafts were removed.")
    }

    // MARK: the words, in the language of the day they are read

    @Test func theLineIsMadeFromTheFieldsInTheLanguageOfTheDay() throws {
        var refused = request()
        refused.refuse(silent)
        #expect(refused.refusalLine == "Hub refused the request (409): vps-2 sent no reading in the last 10 minutes: check that it is on")
        let spanish = try LocalizedTests.table(["Hub refused the request (%lld): %@": "El hub rechazó la solicitud (%lld): %@"])
        Localized.$bundle.withValue(spanish) {
            #expect(refused.refusalLine == "El hub rechazó la solicitud (409): vps-2 sent no reading in the last 10 minutes: check that it is on")
            // What is kept on disk stays English: the words are made when they are read, never kept in a language.
            #expect(refused.refusal == "Hub refused the request (409): vps-2 sent no reading in the last 10 minutes: check that it is on")
            #expect(HubError.refusalStatus(in: refused.refusal ?? "") == 409)
        }
        // A request that an older version refused is said in the language of the day too, with its words as the hub's.
        var older = request()
        older.refusal = "Hub refused the request (409): team.json changed meanwhile; reload it"
        Localized.$bundle.withValue(spanish) {
            #expect(older.refusalLine == "El hub rechazó la solicitud (409): team.json changed meanwhile; reload it")
        }
    }

    // MARK: the outcome of a profile save

    @Test func aProfileSaveReadsTheFieldsAndTheOldText() {
        let command = OwnerCommand.profile(agent: "studio", sha256: base)
        var pending = request(command)
        #expect(ProfileSaveOutcome(pending: pending, command: command) == .waiting)
        #expect(ProfileSaveOutcome(pending: pending, command: .profile(agent: "vps", sha256: base)) == nil)
        #expect(ProfileSaveOutcome(pending: nil, command: command) == nil)

        pending.refuse(HubRefusal(status: 409, hubWords: "the profile changed meanwhile; reload it"))
        #expect(ProfileSaveOutcome(pending: pending, command: command) == .changedMeanwhile("the profile changed meanwhile; reload it"))
        pending.refuse(HubRefusal(status: 400, hubWords: "a line in Responsible for starts like a section title"))
        #expect(ProfileSaveOutcome(pending: pending, command: command) == .refused("a line in Responsible for starts like a section title"))

        // The text of an older version, and words that no status stands in front of.
        var older = request(command)
        older.refusal = "Hub refused the request (409): the profile changed meanwhile; reload it"
        #expect(ProfileSaveOutcome(pending: older, command: command) == .changedMeanwhile("the profile changed meanwhile; reload it"))
        older.refusal = "The hub refused registered login text (422). Saved text and drafts were removed."
        #expect(ProfileSaveOutcome(pending: older, command: command)
                == .refused("The hub refused registered login text (422). Saved text and drafts were removed."))
    }

    // MARK: entity-partitioned scopes, FIFO lanes, legacy upgrade, and cross-scope 422 scrub (R23)

    /// **Each write goes in the lane of what it is about** (`PendingRequest.scope`): a chat, a Needs-you item, a task or
    /// the fleet's settings. A finding on a task's result names the result alone, and goes in its task's lane all the
    /// same (`orderingTask`), across a launch and a 409's new request: the hub reads the task's open results when its
    /// Resume comes, so a finding in the fleet's lane could arrive after that Resume.
    @Test func causalScopePartitionsChatsNeedsTasksAndFleetSettings() throws {
        let novaChat = PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova", text: "Ship the fix")
        let managerChat = PendingRequest(hub: hub, database: "db", client: "local", text: "Weekly plan")
        let needAnswer = PendingRequest(hub: hub, database: "db", client: "local", needID: 42, choice: 1, text: "Approve")
        let needClarify = PendingRequest(hub: hub, database: "db", client: "local", command: .needTalk(need: 42), text: "Which region?")
        let taskPause = PendingRequest(hub: hub, database: "db", client: "local", command: .control(task: 7, action: .pause), text: "")
        let taskSteer = PendingRequest(hub: hub, database: "db", client: "local", command: .steer(task: 7, attempt: 2), text: "Check tests")
        let fleetLines = PendingRequest(hub: hub, database: "db", client: "local", command: .teamLines(sha256: base), text: "{}")
        let fleetSettings = PendingRequest(hub: hub, database: "db", client: "local",
                                           command: .agentSettings(agent: "nova", sha256: base), text: "{}")
        let finding = PendingRequest(hub: hub, database: "db", client: "local",
                                     command: .outcome(id: 31, finding: .done), orderingTask: 7, text: "Checked the bill")

        #expect(novaChat.scope == .chat("nova"))
        #expect(managerChat.scope == .chat("manager"))
        #expect(needAnswer.scope == .need(42))
        #expect(needClarify.scope == .need(42))
        #expect(taskPause.scope == .task(7))
        #expect(taskSteer.scope == .task(7))
        #expect(fleetLines.scope == .fleet)
        #expect(fleetSettings.scope == .fleet && OutboxScope.settings == .fleet, "the plan's settings lane is the fleet's")
        #expect(finding.scope == .task(7), "a finding goes in front of its task's later Resume")
        // never sent, and kept across a launch
        let sent = try finding.body()
        #expect(!String(decoding: sent, as: UTF8.self).contains("orderingTask"))
        let reloaded = try JSONDecoder().decode(PendingRequest.self, from: JSONEncoder().encode(finding))
        #expect(reloaded == finding && reloaded.scope == .task(7))
        // only a command takes it
        #expect(PendingRequest(hub: hub, database: "db", client: "local", orderingTask: 7, text: "Hi").scope == .chat("manager"))
    }

    /// **The R23 case, at the lanes**: `.chat("nova")` goes and gets no receipt; `.need(42)` and `.chat("atlas")` go
    /// meanwhile; at most four lanes send at once. The stores' own sends are `FleetStore`'s and `MobileStore`'s tests.
    @Test func stalledChatScopeNeverBlocksIndependentNeedsOrChatsUpToFourConcurrentLanes() throws {
        let outbox = file()
        defer { try? FileManager.default.removeItem(at: outbox.file.deletingLastPathComponent()) }

        let nova = PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova", text: "Check deploy")
        try outbox.enqueue(nova)
        var queue = OutboxQueue(loaded: try outbox.loadAll())
        let novaStarted = queue.beginSending(.chat("nova"))
        let novaSend = try #require(novaStarted)
        #expect(queue.sending && queue.isSending(in: .chat("nova")))
        #expect(queue.canWrite(in: .need(42)) && queue.canWrite(in: .chat("atlas")))

        // no receipt: the send of `.chat("nova")` ends, and only its own lane waits
        let novaEnded = queue.endSending(.chat("nova"), claim: novaSend)
        #expect(novaEnded)
        #expect(!queue.sending && queue.pending == nova && queue.stalledRequests == [nova])
        #expect(!queue.canWrite(in: .chat("nova")))
        #expect(queue.canWrite(in: .need(42)) && queue.canWrite(in: .chat("atlas")))

        let need42 = PendingRequest(hub: hub, database: "db", client: "local", needID: 42, choice: 0, text: "Yes")
        let atlas = PendingRequest(hub: hub, database: "db", client: "local", recipient: "atlas", text: "Run benchmarks")
        for item in [need42, atlas] { try outbox.enqueue(item); queue.append(item) }
        let needStarted = queue.beginSending(.need(42))
        let needSend = try #require(needStarted)
        let atlasStarted = queue.beginSending(.chat("atlas"))
        let atlasSend = try #require(atlasStarted)
        #expect(queue.pending == nova, "the request that waits with no send stays the request line's")
        for (item, scope, claim) in [(need42, OutboxScope.need(42), needSend), (atlas, .chat("atlas"), atlasSend)] {
            try outbox.clear(matching: item.requestID)
            queue.remove(matching: item.requestID)
            let ended = queue.endSending(scope, claim: claim)
            #expect(ended)
        }
        #expect(try outbox.loadAll() == [nova] && queue.allRequests == [nova])

        // up to four lanes at once; a fifth waits for a slot
        let againStarted = queue.beginSending(.chat("nova"))
        let again = try #require(againStarted)
        var claims: [OutboxScope: UUID] = [.chat("nova"): again]
        for index in 1...3 {
            let item = PendingRequest(hub: hub, database: "db", client: "local", needID: index, choice: 0, text: "Go")
            try outbox.enqueue(item)
            queue.append(item)
            let started = queue.beginSending(.need(index))
            claims[.need(index)] = try #require(started)
        }
        #expect(queue.sendingScopes.count == Outbox.maxConcurrentScopes && !queue.hasAvailableSlot)
        let firstNeed = try #require(claims[.need(1)])
        let firstEnded = queue.endSending(.need(1), claim: firstNeed)
        #expect(firstEnded)
        #expect(queue.hasAvailableSlot)
    }

    @Test func rapidWritesWithinOneScopePersistAndDrainInStrictFIFOOrder() throws {
        let outbox = file()
        defer { try? FileManager.default.removeItem(at: outbox.file.deletingLastPathComponent()) }

        let first = PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova", text: "First step")
        let second = PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova", text: "Second step")
        try outbox.enqueue(first)
        var queue = OutboxQueue()
        queue.append(first)
        let started = queue.beginSending(.chat("nova"))
        let send = try #require(started)
        // while `first` is on its way, `second` is accepted and kept strictly behind it
        #expect(queue.canWrite(in: .chat("nova")))
        try outbox.enqueue(second)
        queue.append(second)
        #expect(try outbox.load(in: .chat("nova")) == [first, second])
        #expect(queue.head(in: .chat("nova")) == first)
        // `first` gets no receipt: `second` never overtakes it
        let sendEnded = queue.endSending(.chat("nova"), claim: send)
        #expect(sendEnded)
        #expect(queue.head(in: .chat("nova")) == first && !queue.canWrite(in: .chat("nova")))
        // Try again confirms `first`; the same send carries `second`, then the lane is empty
        let retryStarted = queue.beginSending(.chat("nova"))
        let retry = try #require(retryStarted)
        try outbox.clear(matching: first.requestID)
        queue.remove(matching: first.requestID)
        #expect(queue.isSending(in: .chat("nova")) && queue.head(in: .chat("nova")) == second)
        try outbox.clear(matching: second.requestID)
        queue.remove(matching: second.requestID)
        #expect(queue.isEmpty && queue.isSending(in: .chat("nova")), "its send still holds the lane until it ends")
        let retryEnded = queue.endSending(.chat("nova"), claim: retry)
        #expect(retryEnded && !queue.sending)
        #expect(try outbox.load() == nil)
    }

    /// **A full Outbox refuses the new request alone** (R23, both readers of round 2): the requests that wait fill the
    /// file to `Outbox.maxQueuedBytes`, and a new one throws `queueFull`, which the stores take as no fault of the
    /// Outbox: the file keeps each request that waits, and each still leaves with its receipt. Before, the same write
    /// threw `invalidRecord`, and each store took it as a broken Outbox and stopped every lane until the app started
    /// again.
    @Test func aFullOutboxRefusesOnlyTheNewRequest() throws {
        let outbox = file()
        defer { try? FileManager.default.removeItem(at: outbox.file.deletingLastPathComponent()) }
        let words = String(repeating: "x", count: 15_000)
        var kept: [PendingRequest] = []
        while true {
            let next = PendingRequest(hub: hub, database: "db", client: "local", recipient: "agent-\(kept.count)", text: words)
            do { try outbox.enqueue(next) } catch OutboxError.queueFull { break }
            kept.append(next)
            try #require(kept.count < 64, "the Outbox never fills")
        }
        #expect(kept.count > 1)
        #expect(try outbox.loadAll() == kept, "a refused request changed the requests that wait")
        // each one that waits still leaves, and then a new request has room again
        try outbox.clear(matching: kept[0].requestID)
        try outbox.enqueue(PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova", text: words))
    }

    @Test func aConfirmedHeadsSuccessorGetsTheNextFreeSlot() throws {
        func message(_ to: String, _ words: String) -> PendingRequest {
            PendingRequest(hub: hub, database: "db", client: "local", recipient: to, text: words)
        }
        let first = message("nova", "first"), second = message("nova", "second")
        let others = (1...4).map { message("worker-\($0)", "one") }
        var queue = OutboxQueue(loaded: [first, second] + others)
        var claims: [UUID] = []
        for other in others {
            let claim = queue.beginSending(other.scope)
            claims.append(try #require(claim))
        }
        queue.remove(matching: first.requestID)
        queue.markSuccessorReady(in: first.scope)
        let full = queue.claimReadyLanes()
        #expect(full.isEmpty)
        queue.remove(matching: others[0].requestID)
        queue.endSending(others[0].scope, claim: claims[0])
        let started = queue.claimReadyLanes()
        try #require(started.count == 1 && started[0].0 == second.scope)
        // its send stops before its head went (the phone's key locked meanwhile): the lane keeps its place in line, on
        // its way, and the next free slot takes it again (the readers of round 4)
        queue.endSending(second.scope, claim: started[0].1)
        #expect(queue.isSending(in: second.scope) && !queue.stalledRequests.contains(second))
        let again = queue.claimReadyLanes()
        try #require(again.count == 1 && again[0].0 == second.scope)
        queue.willTransmit(second.requestID)
        queue.remove(matching: second.requestID)
        queue.endSending(second.scope, claim: again[0].1)
        for (request, claim) in zip(others.dropFirst(), claims.dropFirst()) {
            queue.remove(matching: request.requestID)
            queue.endSending(request.scope, claim: claim)
        }
        #expect(queue.isEmpty && !queue.sending)
    }

    /// **Four lanes that never empty never keep a fifth waiting** (R23's readers of round 4 and the first reader of round
    /// 5): each send gives its slot up after a request that went while a lane waits in line, and the lanes take the slots
    /// in line. Here the four busy lanes get a new request after each one that went, and his new message to Nova, whose
    /// chat holds nothing, comes while each of them has one on its way: it is saved at once and waits in line, as a store
    /// sends it (`beginSendingOrWait`), and goes after at most one request of each busy lane. Before, Nova's chat took no
    /// write while every slot was taken, and the four never gave one up.
    @Test func fourLanesThatNeverEmptyGiveAFifthItsTurn() throws {
        var count = 0
        func message(_ to: String) -> PendingRequest {
            count += 1
            return PendingRequest(hub: hub, database: "db", client: "local", recipient: to, text: "message \(count)")
        }
        let busy = ["atlas", "orla", "sage", "remy"], nova = OutboxScope.chat("nova")
        var queue = OutboxQueue(loaded: busy.flatMap { [message($0), message($0)] })
        var held: [OutboxScope: UUID] = [:]
        for agent in busy { held[.chat(agent)] = queue.beginSending(.chat(agent)) }
        var order = busy.map { OutboxScope.chat($0) }, went: [OutboxScope] = [], pressed: Int?
        for round in 0..<20 {
            if round == 1 {
                #expect(queue.canWrite(in: nova), "a chat that no send holds took no write while every slot was taken")
                queue.append(message("nova"))
                let started = queue.beginSendingOrWait(nova)
                #expect(started == nil && queue.isSending(in: nova) && queue.stalledRequests.isEmpty)
                pressed = went.count
            }
            let scope = order.removeFirst()
            let claim = try #require(held[scope]), head = try #require(queue.head(in: scope))
            queue.willTransmit(head.requestID)
            queue.remove(matching: head.requestID)
            went.append(scope)
            if case .chat(let agent) = scope, busy.contains(agent) { queue.append(message(agent)) }
            let gaveUp = queue.yieldSlot(scope, claim: claim)
            if gaveUp || queue.head(in: scope) == nil {
                if !gaveUp { queue.endSending(scope, claim: claim) }
                held[scope] = nil
                for (next, nextClaim) in queue.claimReadyLanes() { held[next] = nextClaim; order.append(next) }
            } else {
                order.append(scope)
            }
        }
        let from = try #require(pressed), to = try #require(went.firstIndex(of: nova), "the fifth lane never had a turn")
        #expect(busy.allSatisfy { agent in went[from..<to].filter { $0 == .chat(agent) }.count <= 1 },
                "a busy lane sent more than one request after his Send to Nova and before it: \(went[from..<to])")
        #expect(went.filter { $0 == nova }.count == 1)
        #expect(busy.allSatisfy { agent in went.filter { $0 == .chat(agent) }.count >= 3 }, "a busy lane lost its turns")
    }

    /// **A send that ends late never ends a later send's claim** (the readers of R23, A3 and B4): its last request left
    /// the lane while it waited for its read, and a new send of the same lane began meanwhile. Before, the request that
    /// left gave the lane back, and the old send's end took the new one's away, so a third could start the same head.
    @Test func aLateSendNeverEndsTheClaimOfALaterOne() throws {
        let one = PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova", text: "One")
        let two = PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova", text: "Two")
        var queue = OutboxQueue(loaded: [one])
        let oldStarted = queue.beginSending(.chat("nova"))
        let old = try #require(oldStarted)
        queue.remove(matching: one.requestID)
        #expect(queue.isSending(in: .chat("nova")), "a request that leaves gives no claim back")
        queue.append(two)
        let second = queue.beginSending(.chat("nova"))
        #expect(second == nil, "the old send still holds the lane, and carries `two`")
        let oldEnded = queue.endSending(.chat("nova"), claim: old)
        #expect(oldEnded)
        let newStarted = queue.beginSending(.chat("nova"))
        let new = try #require(newStarted)
        let oldAgain = queue.endSending(.chat("nova"), claim: old)
        #expect(!oldAgain, "a second end of the old claim gives nothing back")
        #expect(queue.owns(.chat("nova"), claim: new) && !queue.owns(.chat("nova"), claim: old))
        queue.endAllSending()
        let afterAll = queue.beginSending(.chat("nova"))
        #expect(!queue.owns(.chat("nova"), claim: new) && afterAll != nil)
    }

    /// **A refused answer holds no answer of its item** (B10): a new press on a card that is still open is a new answer,
    /// and takes its place; one that waits unrefused is the press already.
    @Test func aRefusedAnswerIsNoPendingAnswer() {
        var answer = PendingRequest(hub: hub, database: "db", client: "local", needID: 7, choice: 0, text: "Yes")
        #expect(OutboxQueue(loaded: [answer]).hasPendingAnswer(for: 7))
        answer.refuse(HubRefusal(status: 409, hubWords: "the request changed"))
        #expect(!OutboxQueue(loaded: [answer]).hasPendingAnswer(for: 7))
        let talk = PendingRequest(hub: hub, database: "db", client: "local", command: .needTalk(need: 7), text: "Which one?")
        #expect(!OutboxQueue(loaded: [talk]).hasPendingAnswer(for: 7), "his words under a card are no answer")
    }

    /// **One request is written as a version before the lanes wrote it** (the second reader's rollback note): an app
    /// taken back to that version reads it, sends it and clears it. Two or more take the record of lanes; one again is
    /// the single request again, the same bytes of its body as the file of that version held.
    @Test func legacySingleItemPendingJsonLoadsAndUpgradesWithoutDataLoss() throws {
        let outbox = file()
        defer { try? FileManager.default.removeItem(at: outbox.file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: outbox.file.deletingLastPathComponent(), withIntermediateDirectories: true)

        let legacy = PendingRequest(hub: hub, database: "db", client: "local", needID: 7,
                                    choices: [0, 2], attachments: [11], text: "Alpha; Gamma")
        let rawLegacy = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: rawLegacy, as: UTF8.self).contains("\"lanes\""))
        try rawLegacy.write(to: outbox.file, options: [.atomic])
        #expect(try outbox.loadAll() == [legacy])
        #expect(try outbox.loadAll()[0].body() == legacy.body())

        let atlas = PendingRequest(hub: hub, database: "db", client: "local", recipient: "atlas", text: "Follow up")
        try outbox.enqueue(atlas)
        #expect(try outbox.loadAll() == [legacy, atlas])
        #expect(String(decoding: try Data(contentsOf: outbox.file), as: UTF8.self).contains("\"lanes\""))
        try outbox.clear(matching: legacy.requestID)
        // one request left: the file is that request alone, as the version before the lanes reads it
        let single = try Data(contentsOf: outbox.file)
        #expect(!String(decoding: single, as: UTF8.self).contains("\"lanes\""))
        let read = try JSONDecoder().decode(PendingRequest.self, from: single)
        #expect(read == atlas)
        #expect(try read.body() == atlas.body())
        // and a single request written now is what that version reads whole
        try outbox.clear(matching: atlas.requestID)
        try outbox.save(legacy)
        #expect(try JSONDecoder().decode(PendingRequest.self, from: Data(contentsOf: outbox.file)).body() == legacy.body())
    }

    /// **A full disk never costs the other lanes their requests, nor leaves a refused word on it** (R23's readers of
    /// round 4: a scrub whose new files all failed removed the only file, and a restart found an empty Outbox). No new
    /// file can be written here; after a restart every request of another lane is there with its number and its body,
    /// the refused lane's words are gone from the disk, and its follow-up that never went stays gone. A refused request
    /// whose refusal does not fit in the bytes that its lane had leaves the file, and memory with it.
    @Test func aScrubOnAFullDiskKeepsTheOtherLanesAcrossARestart() throws {
        let secret = "secret-token-value"
        func message(_ to: String, _ words: String) -> PendingRequest {
            PendingRequest(hub: hub, database: "db", client: "local", recipient: to, text: words)
        }
        let full: (Data, URL) throws -> Void = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        let refused = message("nova", "use \(secret) now"), behind = message("nova", "and again \(secret)")
        let answer = PendingRequest(hub: hub, database: "db", client: "local", needID: 42, text: "stalled answer")
        let atlas = message("atlas", "safe status ping")
        for (lane, others, keepsRow) in [([refused, behind], [answer, atlas], true), ([message("orla", "pw \(secret)")], [atlas], false)] {
            let outbox = file()
            defer { try? FileManager.default.removeItem(at: outbox.file.deletingLastPathComponent()) }
            for item in lane + others { try outbox.enqueue(item) }
            let result = try outbox.rejectSecret(matching: lane[0].requestID, drafts: TestDefaults("full-disk-scrub"), write: full)
            let kept = try Outbox(file: outbox.file).loadAll()
            #expect(result.persisted && result.remaining == kept)
            #expect(kept.filter { $0.refusal == nil } == others, "a request of another lane was lost")
            #expect(try kept.filter { $0.refusal == nil }.map { try $0.body() } == others.map { try $0.body() })
            #expect(kept.map(\.requestID).contains(lane[0].requestID) == keepsRow && !kept.contains { $0.text.contains(secret) })
            #expect(!String(decoding: try Data(contentsOf: outbox.file), as: UTF8.self).contains(secret))
        }
    }

    /// **A scrubbed queue that an earlier R23 build left beside the file joins it, and never takes its place** (the second
    /// reader of round 4): after a rollback, a version before the lanes read no file and saved a new request; the upgrade
    /// keeps it with the scrubbed queue. When the file beside it is the queue of before the scrub, the refused lane's
    /// follow-up and its words never come back.
    @Test func aScrubbedQueueBesideTheFileJoinsItAfterARollback() throws {
        let outbox = file()
        defer { try? FileManager.default.removeItem(at: outbox.file.deletingLastPathComponent()) }
        let recovery = Outbox(file: outbox.file.appendingPathExtension("scrubbed"))
        let refused = PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova", text: "private secret-token-value")
        let behind = PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova", text: "behind secret-token-value")
        let atlas = PendingRequest(hub: hub, database: "db", client: "local", recipient: "atlas", text: "still waiting")
        let scrubbed = try #require(Outbox.scrubbing([refused, behind, atlas], rejecting: refused.requestID)).remaining
        for item in scrubbed { try recovery.enqueue(item) }
        // the version of before the lanes saved its own request alone, after the scrub
        let later = PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova", text: "after the rollback")
        try JSONEncoder().encode(later).write(to: outbox.file)
        let joined = try outbox.loadAll()
        #expect(Set(joined.map(\.requestID)) == Set((scrubbed + [later]).map(\.requestID)), "the later request was lost")
        #expect(try Outbox(file: outbox.file).loadAll() == joined)
        #expect(!FileManager.default.fileExists(atPath: recovery.file.path))

        // a stop before the scrub's rename: the file of before it is beside the scrubbed queue
        try FileManager.default.removeItem(at: outbox.file)
        for item in [refused, behind, atlas] { try outbox.enqueue(item) }
        for item in scrubbed { try recovery.enqueue(item) }
        let rejoined = try outbox.loadAll()
        #expect(rejoined == scrubbed)
        #expect(!String(decoding: try Data(contentsOf: outbox.file), as: UTF8.self).contains("secret-token-value"))
    }

    /// **A 409's rebase keeps its place, and a 422 takes only what it refused** (the readers of R23, A4, B5, B6): the
    /// refused request stays with no words for its Discard; the requests that waited behind it in its own lane, which
    /// never went, leave, and their callers learn that they were not sent (`dropped`); every request of another lane
    /// stays as it was, with its words and its number, also one that waits with no receipt: it may be at the hub. No
    /// word of the refused lane is left on the disk, and memory takes what was written (`remaining`).
    @Test func staleBaseRebaseReplacesHeadInPlaceAndSecretRejectionScrubsItsOwnLane() throws {
        let outbox = file()
        defer { try? FileManager.default.removeItem(at: outbox.file.deletingLastPathComponent()) }

        let freshBase = String(repeating: "b", count: 64)
        let cmd1 = PendingRequest(hub: hub, database: "db", client: "local",
                                  command: .agentActivation(agent: "nova", sha256: base, active: true), text: "")
        let team = try TeamLinesInput(lines: [ReportingLine(agent: "manager", role: "manager", reports_to: nil)]).payload()
        let cmd2 = PendingRequest(hub: hub, database: "db", client: "local", command: .teamLines(sha256: base), text: team)
        try outbox.enqueue(cmd1)
        try outbox.enqueue(cmd2)
        let rebasedCmd1 = PendingRequest(hub: hub, database: "db", client: "local",
                                         command: try #require(cmd1.command?.rebased(to: .file(sha256: freshBase))), text: "")
        try outbox.replace(matching: cmd1.requestID, with: rebasedCmd1)
        #expect(try outbox.load(in: .fleet) == [rebasedCmd1, cmd2])
        try outbox.clear(matching: rebasedCmd1.requestID)
        try outbox.clear(matching: cmd2.requestID)

        let defaults = TestDefaults("outbox-r23")
        defaults.set("secret-token-value", forKey: "managerDraft")
        defaults.set(["42": "secret-token-value"], forKey: "answerDrafts")
        defaults.set(["nova": "secret-token-value"], forKey: "agentDrafts")
        let nova1 = PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova",
                                   mentions: [AgentTags.Mention(agent: "atlas", start: 0, length: 6)],
                                   text: "@atlas secret-token-value")
        let nova2 = PendingRequest(hub: hub, database: "db", client: "local", recipient: "nova",
                                   text: "queued follow-up secret-token-value")
        let stalledNeed = PendingRequest(hub: hub, database: "db", client: "local", needID: 42, text: "stalled answer")
        let activeAtlas = PendingRequest(hub: hub, database: "db", client: "local", recipient: "atlas",
                                         text: "safe status ping")
        for item in [nova1, nova2, stalledNeed, activeAtlas] { try outbox.enqueue(item) }

        let inMemory = try #require(Outbox.scrubbing(try outbox.loadAll(), rejecting: nova1.requestID))
        let refusal = try outbox.rejectSecret(matching: nova1.requestID, drafts: defaults)
        #expect(refusal.persisted && !inMemory.persisted)
        #expect(refusal.rejected.text.isEmpty && refusal.rejected.mentions == nil && refusal.rejected.refusal != nil)
        #expect(refusal.rejected.requestID == nova1.requestID)
        #expect(refusal.dropped == [nova2], "the follow-up behind it never went, and leaves unsent")
        #expect(refusal.remaining == [refusal.rejected, stalledNeed, activeAtlas], "the other lanes stay as they were")
        #expect(inMemory.remaining == refusal.remaining && inMemory.dropped == refusal.dropped)
        #expect(defaults.object(forKey: "managerDraft") == nil && defaults.object(forKey: "answerDrafts") == nil
            && defaults.object(forKey: "agentDrafts") == nil)
        #expect(!(try String(contentsOf: outbox.file, encoding: .utf8)).contains("secret-token-value"))
        #expect(try outbox.loadAll() == refusal.remaining)
        #expect(Outbox.scrubbing([stalledNeed], rejecting: nova1.requestID) == nil)
    }

    /// CLI-03: proposalText participates in immutable identity checks and is scrubbed on 422 secret refusal.
    @Test func proposalTextIsImmutableAndScrubbedOnSecretRejection() throws {
        let outbox = file()
        defer { try? FileManager.default.removeItem(at: outbox.file.deletingLastPathComponent()) }
        let secret = "Example-Proposal-Secret-9981"
        let original = PendingRequest(hub: hub, database: "db", client: "local", needID: 7, choice: 0,
                                      proposalText: "Body with \(secret)", text: "Send")
        try outbox.enqueue(original)
        var raw = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        raw["proposalText"] = "Mutated body"
        let mutated = try JSONDecoder().decode(PendingRequest.self, from: JSONSerialization.data(withJSONObject: raw))
        #expect(throws: Error.self) { try outbox.save(mutated) }
        let defaults = TestDefaults("outbox-cli03-\(UUID().uuidString)")
        let refusal = try outbox.rejectSecret(matching: original.requestID, drafts: defaults)
        #expect(refusal.rejected.proposalText == nil && refusal.rejected.text.isEmpty)
        #expect(!(try String(contentsOf: outbox.file, encoding: .utf8)).contains(secret))
    }

    /// CLI-05: Stale readyHeads never lock out a scope when refused, replaced, cleared on early drain exit, or cleared on storage error.
    @Test func readyHeadsNeverPoisonScopeOnRefusalReplaceOrEarlyDrainExit() throws {
        func msg(_ to: String, _ text: String) -> PendingRequest {
            PendingRequest(hub: hub, database: "db", client: "local", recipient: to, text: text)
        }
        let first = msg("nova", "first"), second = msg("nova", "second")
        let others = (1...4).map { msg("worker-\($0)", "busy") }
        var queue = OutboxQueue(loaded: [first, second] + others)
        var claims: [UUID] = []
        for other in others {
            let claim = queue.beginSending(other.scope)
            claims.append(try #require(claim))
        }
        queue.remove(matching: first.requestID)
        queue.markSuccessorReady(in: first.scope)
        #expect(queue.isSending(in: first.scope))

        // Refusing a ready head via update removes it from readyHeads so it appears stalled and can be discarded.
        var refused = second
        refused.refusal = "Hub refused the request (400): bad"
        queue.update(refused)
        #expect(!queue.isSending(in: first.scope) && queue.stalledRequests.contains(refused))

        // Replacing a ready head removes the old requestID from readyHeads.
        var queue2 = OutboxQueue(loaded: [second] + others)
        queue2.markSuccessorReady(in: second.scope)
        let replacement = msg("nova", "rebased")
        queue2.replace(matching: second.requestID, with: replacement)
        #expect(!queue2.isSending(in: second.scope))

        // Clearing ready head on early drain exit (before willTransmit) prevents permanent lockout.
        var queue3 = OutboxQueue(loaded: [second])
        queue3.markSuccessorReady(in: second.scope)
        let claimed = queue3.claimReadyLanes()
        try #require(claimed.count == 1)
        queue3.endSending(second.scope, claim: claimed[0].1)
        queue3.clearReadyHead(in: second.scope)
        #expect(!queue3.isSending(in: second.scope) && queue3.stalledRequests == [second])

        // Clearing all ready heads on storage error releases every waiting lane.
        queue3.markSuccessorReady(in: second.scope)
        #expect(queue3.isSending(in: second.scope))
        queue3.clearReadyHeads()
        #expect(!queue3.isSending(in: second.scope))
    }
}
