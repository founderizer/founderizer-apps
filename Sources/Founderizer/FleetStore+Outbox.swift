import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

// The Outbox's lanes (R23): the request that waits, its send, its receipt, a 409's rebase and a 422's scrub.
extension FleetStore {
    var pending: PendingRequest? { outboxQueue.pending }
    func pending(in scope: OutboxScope) -> PendingRequest? { outboxQueue.head(in: scope) }
    func isSending(in scope: OutboxScope) -> Bool { outboxQueue.isSending(in: scope) }
    /// At least one scope of this Mac is actively transmitting to the hub (`OutboxQueue.sendingScopes`).
    ///
    /// **A lane's claim is taken in the same turn as its request enters `outboxQueue`, before any `await`**
    /// (`submit`). No frame can ever observe a newly queued head without its scope marked as sending, keeping
    /// `PendingBar` from blinking during a send.
    var sending: Bool { outboxQueue.sending }
    /// Every request of the Outbox, in the order of its lanes.
    var outboxRequests: [PendingRequest] { outboxQueue.allRequests }
    /// **The request that the window's request line stands for** (`PendingBar`): the oldest head of a lane that no send
    /// holds, refused or with no receipt, whatever another lane sends meanwhile; nil while every request is on its way.
    var stalledRequest: PendingRequest? { outboxQueue.stalledRequests.first }
    /// The receipt of the last message or answer of one lane: another lane's later receipt never takes its place. (It
    /// reads `lastReceipt`, which every receipt sets, so a view that asks draws again with each one.)
    func lastReceipt(in scope: OutboxScope) -> SendReceipt? { lastReceipt.flatMap { _ in sendReceiptsByScope[scope] } }
    enum TakenWords {
        case chat(String, String, [ChatQuote])
        case ask(String, String, [ChatQuote])
        case about(String, String, [ChatQuote])
        case guidance(String, String, [ChatQuote])
    }
    func discardRefused() {
        guard let target = pending else { return }
        discard(target)
    }

    /// **The Discard of one refused request**, from the line that shows it (R23): it leaves the Outbox, and the request
    /// after it in its lane waits for its own Try again. Nothing on its way leaves this way.
    func discard(_ target: PendingRequest) {
        guard let current = outboxQueue.request(id: target.requestID) else { return }
        discard(refused: current)
    }

    func discard(refused target: PendingRequest) {
        guard !isSending(in: target.scope), target.refusal != nil else { return }
        do {
            try outbox.clear(matching: target.requestID)
            outboxQueue.remove(matching: target.requestID)
            takenWords[target.requestID] = nil
            sendError = pending?.refusalLine
        } catch { storageFailed(error.localizedDescription, cause: nil) }
    }

    func resolvedID(for id: UUID) -> UUID {
        var current = id
        var visited = Set<UUID>()
        while let next = rebasedIDs[current], visited.insert(current).inserted {
            current = next
        }
        return current
    }

    /// The caller of this request, or of the one that a 409 replaced with it, waits for what comes of it.
    func isAwaited(_ id: UUID) -> Bool {
        awaited.contains(id) || awaited.contains { resolvedID(for: $0) == id }
    }

    /// **What came of a request that its caller waited for**, taken once (`awaited`): the number that went last, whether
    /// its own receipt or a read that holds it confirmed it, and a command's receipt. Its marks go with it.
    func outcome(of id: UUID) -> (id: UUID, confirmed: Bool, receipt: ControlReceipt?) {
        let final = resolvedID(for: id)
        awaited.remove(id)
        var link = id
        while let next = rebasedIDs.removeValue(forKey: link) { link = next }
        return (final, confirmedIDs.remove(final) != nil, controlReceipts.removeValue(forKey: final))
    }

    /// **The one way a request goes** (R23): saved at the tail of its lane; the lane's claim taken in the same turn when
    /// no send holds the lane, else the send that holds it carries it in its order; **with every slot taken, the lane
    /// waits in line for one** (`OutboxQueue.beginSendingOrWait`, R23's first reader of round 5), and the next send that
    /// gives its slot up gives it there, ahead of that send's next request; and its caller waits until its own
    /// request has its outcome (`outcome(of:)`). No ID when nothing was saved: the lane could take it no more after a wait
    /// before this turn (a door call's signing), or the Outbox could not keep it. `takesWords`: its words
    /// leave their box now, so a second press of Send cannot send them twice (`takeWords`).
    func dispatch(_ request: PendingRequest, takesWords: Bool = false,
                          failureWords: String) async -> Submission {
        let scope = request.scope
        guard canWrite(in: scope) else { return Submission() }
        if let need = request.needID, !request.clarifies, outboxQueue.hasPendingAnswer(for: need) { return Submission() }
        do {
            try outbox.enqueue(request)
            outboxQueue.append(request)
        } catch OutboxError.queueFull {
            // the requests that wait fill the Outbox: only this one is not saved, and they go on as they were
            let words = OutboxError.queueFull.localizedDescription
            sendError = words
            return Submission(failure: words)
        } catch {
            storageFailed(failureWords, cause: error)
            return Submission(failure: failureWords)
        }
        if takesWords { takeWords(of: request) }
        awaited.insert(request.requestID)
        if let claim = outboxQueue.beginSendingOrWait(scope) {
            await drain(scope, claim: claim)
        } else {
            await waitUntilSettled(request.requestID, in: scope)
        }
        let result = outcome(of: request.requestID)
        return Submission(id: result.id, confirmed: result.confirmed, receipt: result.receipt)
    }

    /// A message's or an answer's send (`dispatch`): nil when nothing was saved, else whether the hub confirmed it.
    func submit(_ request: PendingRequest, failureWords: String, takesWords: Bool = false) async -> Bool? {
        let result = await dispatch(request, takesWords: takesWords, failureWords: failureWords)
        return result.id == nil ? nil : result.confirmed
    }

    func waitUntilSettled(_ id: UUID, in scope: OutboxScope) async {
        let target = resolvedID(for: id)
        guard outboxQueue.isSending(in: scope), outboxQueue.request(id: target) != nil else { return }
        await withCheckedContinuation { continuation in laneWaiters.add(id, in: scope, continuation) }
    }

    /// The callers whose request, or the one that a 409 replaced it with, left the lane.
    func wakeSettledWaiters(in scope: OutboxScope) {
        laneWaiters.wakeSettled(in: scope) { outboxQueue.request(id: resolvedID(for: $0)) == nil }
    }

    func wakeAllWaiters(in scope: OutboxScope) { laneWaiters.wakeAll(in: scope) }

    /// Every caller that waits in a lane, when the lanes' claims end with their hub (`forgetFleet`).
    func wakeEveryWaiter() { laneWaiters.wakeEvery() }

    /// A request of an old database cannot go. Remove it only after the disk write succeeds.
    func pruneOtherGenerations(for database: String) {
        let gone = Set(outboxQueue.allRequests.filter { $0.hub == hub && $0.database != database }.map(\.requestID))
        guard !gone.isEmpty, (try? outbox.clear(matching: gone)) != nil else { return }
        for id in gone { outboxQueue.remove(matching: id); takenWords[id] = nil }
        if outboxQueue.stalledRequests.isEmpty { sendError = nil }
    }

    /// **R23's receipt check, at each read that the hub answered**: a lane's head that waits with no receipt (its send
    /// failed after the hub may have taken it) is done when this state holds its message or its steer, and the next one
    /// of its lane may go; then the lanes that wait for a slot go. Also at an empty cursor poll (B6 of R24's round-8
    /// second reader): a frame of the stream can bring the message while its lane still sends, which this check skips,
    /// and the poll after the send's end then has no change, nor has any read until the hub changes again.
    func confirmReceipts(in reading: HubState) throws {
        for waiting in outboxQueue.stalledRequests where waiting.hub == hub && waiting.database == reading.db {
            if reading.receipt(for: waiting) != nil || reading.hasSteeringReceipt(for: waiting) {
                try finish(waiting)
                outboxQueue.markSuccessorReady(in: waiting.scope)
            }
        }
        drainAllReadyLanes()
    }

    /// The lanes whose heads wait for a slot go, in line (`OutboxQueue.claimReadyLanes`), each only to the hub and
    /// generation that this Mac reads. While this Mac cannot keep a request none goes, and each caller that waits in a
    /// lane that no send holds hears it, as at a send's end.
    func drainAllReadyLanes() {
        guard storageError == nil else {
            outboxQueue.clearReadyHeads()
            for scope in laneWaiters.scopes where outboxQueue.claims[scope] == nil { wakeAllWaiters(in: scope) }
            return
        }
        let hub = hub, database = state?.db
        for (scope, claim) in outboxQueue.claimReadyLanes(where: { $0.hub == hub && $0.database == database }) {
            Task { await self.drain(scope, claim: claim) }
        }
    }

    /// **The send of one lane, under its own claim** (`OutboxQueue.beginSending`): its requests go one after the other,
    /// each while this send still holds the lane and the request is of this hub and of the generation that this Mac
    /// reads now, and it stops at the first that gets no receipt or is refused. It gives its claim back once, before
    /// its last read, and wakes only the callers of its own lane then: a send that began after it holds a claim of its
    /// own, which this one never ends. **After each request that went it gives its slot up to a lane that waits for
    /// one** (`OutboxQueue.yieldSlot`): its next request goes behind that lane, and its callers keep waiting for it.
    func drain(_ scope: OutboxScope, claim: UUID) async {
        var yielded = false
        while outboxQueue.owns(scope, claim: claim), storageError == nil,
              let head = outboxQueue.head(in: scope), head.refusal == nil, head.hub == hub, head.database == state?.db {
            outboxQueue.willTransmit(head.requestID)
            let advanced = await transmitHead(head, claim: claim)
            if outboxQueue.owns(scope, claim: claim) { wakeSettledWaiters(in: scope) }
            if !advanced { break }
            let hub = hub, database = state?.db
            yielded = outboxQueue.yieldSlot(scope, claim: claim) { $0.hub == hub && $0.database == database }
            if yielded { break }
        }
        if yielded {
            drainAllReadyLanes()
        } else if outboxQueue.endSending(scope, claim: claim) {
            // CLI-05: if drain exited without transmitting head (e.g. storageError, hub/db drift, refusal), clear its
            // readyHeads mark so waitsForSlot / isSending never stay permanently wedged.
            outboxQueue.clearReadyHead(in: scope)
            wakeAllWaiters(in: scope)
            drainAllReadyLanes()
        }
        await refresh()
    }

    /// **His words leave their box when their request is saved** (R23): the box is free for his next message at once,
    /// and a second press of Send while the first is on its way sends nothing twice. Only words that the box still
    /// holds as the request carries them: a chat's, an ask's card's, a card's feedback's and a guidance's. They come
    /// back when the hub refuses the request and the box is still empty (`giveBackWords`); a refusal of login text
    /// gives nothing back.
    func takeWords(of request: PendingRequest) {
        let text = request.text
        guard !text.isEmpty, request.replacesRequestID == nil, request.needID == nil else { return }
        func matches(_ words: String, _ quotes: [ChatQuote]) -> Bool {
            ChatQuote.compose(quotes, message: words) == text
        }
        if case .steer? = request.command {
            let box = Self.stageKey(of: request)
            let words = guidanceDrafts[box] ?? "", quotes = stagedQuotes[box] ?? []
            guard (!words.isEmpty || !quotes.isEmpty), matches(words, quotes) || (quotes.isEmpty && words == text) else { return }
            guidanceDrafts[box] = nil
            stagedQuotes[box] = nil
            takenWords[request.requestID] = .guidance(box, words, quotes)
        } else if request.command != nil {
            return
        } else if let ask = request.ask {
            let box = Self.stageKey(ask: ask)
            let words = askDrafts[box] ?? "", quotes = stagedQuotes[box] ?? []
            guard (!words.isEmpty || !quotes.isEmpty), matches(words, quotes) else { return }
            askDrafts[box] = nil
            stagedQuotes[box] = nil
            takenWords[request.requestID] = .ask(box, words, quotes)
        } else if let about = request.about {
            let box = Self.stageKey(about: about, database: request.database)
            let words = feedbackDrafts[box] ?? "", quotes = stagedQuotes[box] ?? []
            guard (!words.isEmpty || !quotes.isEmpty), matches(words, quotes) else { return }
            feedbackDrafts[box] = nil
            stagedQuotes[box] = nil
            takenWords[request.requestID] = .about(box, words, quotes)
        } else {
            let agent = request.recipient ?? "manager", box = Self.stageKey(agent: agent)
            let words = draft(for: agent), quotes = stagedQuotes[box] ?? []
            guard (!words.isEmpty || !quotes.isEmpty), matches(words, quotes) else { return }
            setDraft("", for: agent)
            stagedQuotes[box] = nil
            takenWords[request.requestID] = .chat(agent, words, quotes)
            // the box is empty on the disk too, in the turn that saved its request (`noteDraft`)
            flushDrafts()
        }
    }

    /// The words that a refused request took out of its box go back to it, while the box is empty.
    func giveBackWords(of request: PendingRequest) {
        guard let taken = takenWords.removeValue(forKey: request.requestID) else { return }
        switch taken {
        case .chat(let agent, let words, let quotes):
            let box = Self.stageKey(agent: agent)
            if draft(for: agent).isEmpty && (stagedQuotes[box] ?? []).isEmpty {
                setDraft(words, for: agent)
                if !quotes.isEmpty { stagedQuotes[box] = quotes }
                flushDrafts()
            }
        case .ask(let box, let words, let quotes):
            if (askDrafts[box] ?? "").isEmpty && (stagedQuotes[box] ?? []).isEmpty {
                if !words.isEmpty { askDrafts[box] = words }
                if !quotes.isEmpty { stagedQuotes[box] = quotes }
            }
        case .about(let box, let words, let quotes):
            if (feedbackDrafts[box] ?? "").isEmpty && (stagedQuotes[box] ?? []).isEmpty {
                if !words.isEmpty { feedbackDrafts[box] = words }
                if !quotes.isEmpty { stagedQuotes[box] = quotes }
            }
        case .guidance(let box, let words, let quotes):
            if (guidanceDrafts[box] ?? "").isEmpty && (stagedQuotes[box] ?? []).isEmpty {
                if !words.isEmpty { guidanceDrafts[box] = words }
                if !quotes.isEmpty { stagedQuotes[box] = quotes }
            }
        }
    }

    /// Transmits the FIFO head of `request.scope` under the send's `claim`. Returns `true` when `request` (or its
    /// 409-rebased replacement) was confirmed and cleared from `outboxQueue`, allowing the next queued item in
    /// `request.scope` to transmit. **An answer that comes after its send lost the lane** (its hub was forgotten
    /// meanwhile, `forgetFleet`) changes nothing: no box, no card and no request of the next fleet.
    func transmitHead(_ request: PendingRequest, claim: UUID, rebased: Bool = false, giftTry: Int = 0) async -> Bool {
        let scope = request.scope
        if outboxQueue.stalledRequests.isEmpty { sendError = nil }
        do {
            if request.command != nil {
                let receipt = try await client.command(request)
                guard outboxQueue.owns(scope, claim: claim) else { return false }
                // only a caller that waits for this request reads its receipt, and takes it (`outcome(of:)`)
                if isAwaited(request.requestID) { controlReceipts[request.requestID] = receipt }
            } else {
                let receipt = try await client.send(request)
                guard outboxQueue.owns(scope, claim: claim) else { return false }
                lastReceipt = receipt
                sendReceiptsByScope[scope] = receipt
            }
            try finish(request)
            return true
        } catch {
            guard outboxQueue.owns(scope, claim: claim) else { return false }
            // A concurrent read may already have reconciled this exact request.
            guard outboxQueue.head(in: scope)?.requestID == request.requestID else {
                return outboxQueue.request(id: request.requestID) == nil
            }
            if let error = error as? HubError, error.conflict, !rebased {
                if let next = await rebase(request, claim: claim) {
                    if isAwaited(request.requestID) { rebasedIDs[request.requestID] = next.requestID }
                    return await transmitHead(next, claim: claim, rebased: true)
                }
                // (its read of the base waited: a send that lost its lane meanwhile, to `forgetFleet` or a new
                // generation, writes nothing back, and a request that left its lane comes back to no file)
                guard outboxQueue.owns(scope, claim: claim) else { return false }
                guard outboxQueue.head(in: scope)?.requestID == request.requestID else {
                    return outboxQueue.request(id: request.requestID) == nil
                }
            }
            if case HubError.refusal(let refused) = error, let gift = refused.refusedGift,
               request.givenFiles.contains(gift), [409, 500, 502, 503].contains(refused.status), giftTry + 1 < Self.giftTries {
                try? await Task.sleep(for: Self.giftPause * (giftTry + 1))
                guard outboxQueue.owns(scope, claim: claim), let current = outboxQueue.head(in: scope),
                      current.requestID == request.requestID, current.refusal == nil else {
                    return outboxQueue.request(id: request.requestID) == nil
                }
                return await transmitHead(request, claim: claim, rebased: rebased, giftTry: giftTry + 1)
            }
            // A gift that the hub refused (`refused_gift`, owner API 1.304) is about the skill, never about login text in
            // his words: it is refused as any message is, and its chip says so too (`skillRefused`).
            if case HubError.refusal(let refused) = error, refused.refusedGift != nil { skillRefused(request, refused) }
            if case HubError.refusal(let refused) = error, refused.status == 422, refused.refusedGift == nil {
                secretRefusals += 1
                draft = ""
                answers = [:]
                agentDrafts = [:]
                // no draft write that waits (`noteDraft`) puts words back after the refusal takes them off the disk
                dropDraftSaves()
                guidanceDrafts = [:]
                feedbackDrafts = [:]
                askDrafts = [:]
                stagedQuotes = [:]
                clarifying = nil
                cancelEdit()
                // CLI-03: cancel any 5-second Undo holds and step-2+ typed drafts for this store so secrets do not
                // survive HTTP 422 in memory or transmit 5 seconds later.
                AnswerHolds.shared.cancelAll(in: self)
                CardQuestions.shared.clearWords(in: self)
                // no box gets words back that a request took from it before this refusal (`takeWords`)
                takenWords = [:]
                // The refused request stays with no words, and the requests behind it in its lane leave unsent: their
                // callers learn it (`outcome(of:)`). The other lanes stay as they are (`OutboxQueue.rejectSecret`).
                if !outboxQueue.rejectSecret(request.requestID, in: outbox, drafts: AppDefaults.store).persisted {
                    storageFailed(String(l10n: "Cannot remove rejected text from local storage. Sending is blocked."), cause: nil)
                }
                sendError = String(l10n: "The hub refused registered login text.")
            } else if let error = error as? HubError, case .refusal(let refusal) = error, error.definitiveRefusal || error.conflict {
                var refused = request
                refused.refuse(refusal)
                // (in its own place only: a request that is no longer in the file is never written back)
                do { try outbox.replace(matching: request.requestID, with: refused); outboxQueue.update(refused) }
                catch { storageFailed(String(l10n: "Cannot save the refusal. The original request is retained."), cause: error) }
                giveBackWords(of: request)
                sendError = error.localizedDescription
            } else {
                sendError = String(l10n: "Receipt not confirmed. The saved request is kept; refresh to check it or retry the same request.")
            }
            return false
        }
    }

    /// The one retry a 409 deserves, and only when the base really moved.
    ///
    /// The hub refuses a write whose `base_revision` or `base_sha256` is not the current one and keeps the current
    /// one, so the owner's own command against that base is exactly what he meant; it used to be dropped here as a
    /// final refusal, and his press was lost to an agent's commit he never saw. So this reads the base again and,
    /// when it has moved and the command still means the same against it, saves the same command against the fresh
    /// base with a new request UUID — the hub refuses the old UUID with another body — and that one is sent once.
    /// A base that did not move means the 409 was one of the final kinds, and nothing is retried.
    func rebase(_ request: PendingRequest, claim: UUID) async -> PendingRequest? {
        guard let command = request.command, let base = command.base, command.rebasesSafely,
              let fresh = try? await client.currentBase(for: command, hub: request.hub, database: request.database),
              fresh != base, let rebuilt = command.rebased(to: fresh), outboxQueue.owns(request.scope, claim: claim),
              outboxQueue.head(in: request.scope)?.requestID == request.requestID else { return nil }
        // (in the same lane, in the same place: a finding keeps the task of its lane)
        let next = PendingRequest(hub: request.hub, database: request.database, client: request.client,
                                  command: rebuilt, attachments: request.attachments, orderingTask: request.orderingTask,
                                  text: request.text)
        do {
            try outbox.replace(matching: request.requestID, with: next)
            outboxQueue.replace(matching: request.requestID, with: next)
            return next
        } catch {
            return nil
        }
    }

    func finish(_ request: PendingRequest) throws {
        try outbox.clear(matching: request.requestID)
        if let command = request.command {
            // Commands have no chat draft and are acknowledged by their own receipt. A guidance's files that the hub
            // took leave its box.
            if case .steer = command {
                clearStaged(Self.stageKey(of: request), sent: request.attachments)
            }
        } else if request.replacesRequestID != nil {
            if editingMessage?.id == request.replacesRequestID { cancelEdit() }
        } else if request.needID == nil, let ask = request.ask {
            // An ask's card's files leave its own field, and the chat's stay as they are. **Its words left the field
            // when the request was saved** (`takeWords`, R23): words that he typed there since, the same ones too,
            // stay.
            clearStaged(Self.stageKey(ask: ask), sent: request.attachments + request.givenFiles)
        } else if request.needID == nil, let about = request.about {
            // A card's feedback's files leave its own box (its words left at the save), and the chat's stay as they
            // are.
            clearStaged(Self.stageKey(about: about, database: request.database), sent: request.attachments)
        } else if request.needID == nil {
            // (its words left the box at the save: the box holds only what he typed since)
            clearStaged(Self.stageKey(agent: request.recipient ?? "manager"),
                        sent: request.attachments + request.givenFiles)
        } else if let id = request.needID {
            if answers[String(id)]?.trimmingCharacters(in: .whitespacesAndNewlines) == request.text {
                answers[String(id)] = nil
                flushDrafts()
            }
            clearStaged(Self.stageKey(need: id), sent: request.attachments)
        }
        outboxQueue.remove(matching: request.requestID)
        takenWords[request.requestID] = nil
        // its own receipt, or a read that holds it: the one way its caller hears that it went
        if isAwaited(request.requestID) { confirmedIDs.insert(request.requestID) }
        sendError = outboxQueue.stalledRequests.isEmpty ? nil : pending?.refusalLine
    }
}
