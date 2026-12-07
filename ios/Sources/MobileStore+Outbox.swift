import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// The Outbox's lanes (R23): the request that waits, its send, its receipt and a 422's scrub.
extension MobileStore {
    var pending: PendingRequest? { outboxQueue.pending }
    func pending(in scope: OutboxScope) -> PendingRequest? { outboxQueue.head(in: scope) }
    /// **A send of this lane is on its way**: a send holds the lane (`OutboxQueue.beginSending`), or the read that a
    /// send makes as it ends runs (`endingReads`). That read comes while the send still counts, as it did when the phone
    /// sent one request at a time: it confirms or clears nothing of the request that the send just carried, and the
    /// next read does (`confirmAnswer`). The lane's claim itself ended before that read, so a new send can take it.
    func isSending(in scope: OutboxScope) -> Bool { outboxQueue.isSending(in: scope) || endingReads[scope] != nil }
    /// Every request of the Outbox, in the order of its lanes.
    var outboxRequests: [PendingRequest] { outboxQueue.allRequests }
    /// **The request of this item that its lane holds**: his answer to it, or his message under it (`talkNeed`), the
    /// first of them; nil where none waits. Another item's request in another lane is never this item's.
    func cardRequest(_ need: Int) -> PendingRequest? {
        outboxQueue.requests(in: .need(need)).first { $0.needID == need || talks($0, under: need) }
    }
    /// His answer to this item that its lane holds, the first of them.
    func answerRequest(for need: Int) -> PendingRequest? {
        outboxQueue.requests(in: .need(need)).first { $0.needID == need }
    }
    /// His first message or correction of this chat that its lane holds (no answer and no command).
    func messageRequest(to name: String) -> PendingRequest? {
        outboxQueue.requests(in: chatScope(for: name)).first {
            $0.needID == nil && $0.command == nil && ($0.recipient ?? "manager") == name
        }
    }
    /// A send is on its way in some lane, or the read that one makes as it ends runs (`isSending(in:)`).
    var sending: Bool { outboxQueue.sending || !endingReads.isEmpty }
    /// Saves the request, then sends it. The order is the rule: the Outbox holds the number and the text before the
    /// hub hears anything, so a crash, a timeout or a force quit can never make a second message. The app makes no
    /// new number for a request that already exists (MOBILE-APP.md 5.4 and 10).
    func write(_ value: String, needID: Int? = nil, recipient: String, replaces: String? = nil,
                       files: [Int] = [], choice: Int? = nil, choices: [Int]? = nil,
                       approval: (statement: String, signature: String)? = nil, clarifies: Bool = false) async {
        guard let request = save(value, needID: needID, recipient: recipient, replaces: replaces, files: files,
                                 choice: choice, choices: choices, approval: approval, clarifies: clarifies)
        else { return }
        await dispatch(request)
    }

    /// **The request, saved in the Outbox, before any send** (`write`): its number and its words are on the phone
    /// first. nil where nothing can go now, or the Outbox cannot keep it.
    func save(_ value: String, needID: Int? = nil, recipient: String, replaces: String? = nil,
                      files: [Int] = [], choice: Int? = nil, choices: [Int]? = nil,
                      approval: (statement: String, signature: String)? = nil, clarifies: Bool = false) -> PendingRequest? {
        let scope: OutboxScope = needID.map(OutboxScope.need) ?? chatScope(for: recipient)
        guard canWrite(in: scope), let snapshot else { return nil }
        guard needID != nil || canChat(with: recipient) else { return nil }
        guard files.isEmpty || supportsAttachments else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // A message carries text, or files, or both. Without a file it must carry text, as the hub asks.
        guard !text.isEmpty || !files.isEmpty, text.count <= Self.textLimit else { return nil }
        if let needID {
            if !clarifies, outboxQueue.hasPendingAnswer(for: needID) { return nil }
            if !openNeeds.contains(where: { $0.id == needID }) { return nil }
        }
        // **A file that another request of the Outbox took since its caller read the files goes with that request only**
        // (R23's readers of round 4): `freshFiles` read them before an upload that it waited for. A message left with
        // no words and no file sends nothing.
        let away = filesOnTheirWay(in: needID.map(Self.stageKey(need:)) ?? Self.stageKey(agent: recipient))
        let files = files.filter { !away.contains($0) }
        guard !text.isEmpty || !files.isEmpty else { return nil }
        // (the words that the Discard of a refusal of this lane gives back to this chat's draft stay there: only this
        // message's own words leave the draft below, and words equal to them do not come back; readers of T11)
        let typed = needID == nil ? draft(for: recipient) : ""
        guard clearRefused(in: scope) else { return nil }
        let givenBack = needID == nil ? Self.wordsGivenBack(to: typed, now: draft(for: recipient)) : ""
        let editedProposal: String? = {
            guard let needID, choice == 0,
                  let need = snapshot.needs.first(where: { $0.id == needID }),
                  let proposal = need.proposal, proposal.hubExecSend,
                  let edited = proposalDrafts[needID], edited != (proposal.text ?? ""),
                  !edited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return edited
        }()
        let request = PendingRequest(hub: hub, database: snapshot.db, client: installation, needID: needID,
                                     choice: choice, choices: choices,
                                     recipient: needID == nil && supportsDirectChat ? recipient : nil,
                                     replacesRequestID: replaces, attachments: files, approval: approval,
                                     clarifies: clarifies, proposalText: editedProposal, text: text)
        // words from a voice note go marked as spoken, also after an edit (`VoiceMarks`), before the Outbox holds them
        // (the sample fleet has no marks: `put`)
        if !sample {
            VoiceMarks.take(for: request, composer: needID.map(Self.stageKey(need:)) ?? Self.stageKey(agent: recipient),
                            recommended: needID.flatMap { id in snapshot.needs.first { $0.id == id }?.recommended })
        }
        if let needID { answersTaken[needID] = nil; takenAtRead[needID] = nil }
        do {
            try outbox.enqueue(request)
            outboxQueue.append(request)
        } catch {
            enqueueFailed(error)
            return nil
        }
        // The bubble is the message now: its words leave the field in the frame the bubble comes in. They stood in
        // both while the message went. A message that is refused gives them back when the owner discards it.
        if needID == nil {
            if replaces == nil {
                let back = givenBack.trimmingCharacters(in: .whitespacesAndNewlines) == text ? "" : givenBack
                setDraft(back, for: recipient)
                stagedQuotes[recipient] = nil
            } else {
                correctionText = ""
            }
        }
        // In the sample fleet his voice note goes with the request that carries it, to a chat's bubble or a card's
        // answer: no receipt comes there that takes it out of its composer (`finish`), and the microphone stands in the
        // empty field again.
        if sample {
            let composer = needID.map(Self.stageKey(need:)) ?? Self.stageKey(agent: recipient)
            staged[composer] = stagedFiles(for: composer).filter { file in
                file.attachmentID.map { !files.contains($0) } ?? true
            }
            if staged[composer]?.isEmpty == true { staged[composer] = nil }
            dropLooseSampleSounds()
        }
        return request
    }

    /// Sends the waiting request again, with its own number. The hub answers the first event once more: one message,
    /// not two.
    func retry() async {
        guard let pending else { return }
        await retry(pending)
    }

    /// **The Try again of one row** (R23): that row's own request goes again, with its own number, and its lane after it;
    /// a request of another lane that waits meanwhile changes nothing of it.
    func retry(_ request: PendingRequest) async {
        guard canRetry(request), let claim = outboxQueue.beginSending(request.scope) else { return }
        await drain(request.scope, claim: claim)
    }

    /// Takes a refused request off the phone. Only a refusal that the hub called definitive leaves this way; nothing
    /// that may have arrived is dropped.
    func discardRefused() {
        guard let target = pending else { return }
        discard(target)
    }

    /// **The Discard of one row**: that row's own refused request, while nothing of its lane is on its way (R23).
    func discard(_ request: PendingRequest) {
        guard let target = outboxQueue.request(id: request.requestID), !isSending(in: target.scope),
              target.refusal != nil else { return }
        clear(refused: target)
    }

    /// **The Outbox could not keep a new request**: a full Outbox (`OutboxError.queueFull`) refuses that request alone,
    /// and the requests that wait go on as they were (R23); any other fault blocks sending (`storageError`).
    func enqueueFailed(_ error: Error) {
        if case OutboxError.queueFull = error {
            sendError = error.localizedDescription
            return
        }
        storageError = String(l10n: "Cannot save this request. Nothing was sent.")
        storageErrorDetail = error.localizedDescription
    }

    /// The steps of a Discard: the refused request leaves the Outbox, and a message's words go back to their field.
    func clear(refused request: PendingRequest) {
        do {
            try outbox.clear(matching: request.requestID)
            outboxQueue.remove(matching: request.requestID)
            if outboxQueue.stalledRequests.isEmpty { sendError = nil }
            giveBack(request)
        } catch {
            storageError = String(l10n: "Cannot clear the refused request. Sending is blocked.")
            storageErrorDetail = error.localizedDescription
        }
        dropLooseSampleSounds()
    }

    /// **A refused request leaves before the next write of its own lane is saved** (`canWrite(in:)`): by the steps of
    /// his Discard, so a message's words go back to its field when the field holds none. Each door that saves a request
    /// asks it first (`save`, `pause(task:)`, `talk(needID:words:)`, `talkWrite`). **Only the refusals of that lane**
    /// (R23): a message to Atlas leaves a refusal in Nova's chat as it is, for her own next message or his Discard.
    /// False when the Outbox could not clear it: then nothing is saved, and the line says why.
    func clearRefused(in scope: OutboxScope) -> Bool {
        // The last read of a finished send owns no claim. A new press can replace its refusal now.
        guard !outboxQueue.isSending(in: scope) else { return !outboxQueue.requests(in: scope).contains { $0.refusal != nil } }
        for item in outboxQueue.requests(in: scope) where item.refusal != nil {
            clear(refused: item)
            if storageError != nil { return false }
        }
        return !outboxQueue.requests(in: scope).contains { $0.refusal != nil }
    }

    /// **The requests that `leave` names leave the Outbox, from every lane**, in one write; their callers hear that they
    /// were not sent. An Outbox that cannot clear them keeps them, as before, and the next read tries again.
    func dropRequests(where leave: (PendingRequest) -> Bool) {
        let gone = outboxQueue.allRequests.filter(leave)
        guard !gone.isEmpty, (try? outbox.clear(matching: Set(gone.map(\.requestID)))) != nil else { return }
        for request in gone {
            outboxQueue.remove(matching: request.requestID)
            resendsLeft[request.requestID] = nil
        }
        if outboxQueue.stalledRequests.isEmpty { sendError = nil }
    }

    /// **A request of another hub or generation leaves, from every lane** (F10, A2; R23): every one that no send of a
    /// lane carries now. Not in the sample fleet, whose reading is no hub's.
    func dropOtherFleets(database: String) {
        guard !sample else { return }
        let carried = outboxQueue.inFlightRequestIDs
        dropRequests { ($0.hub != hub || $0.database != database) && !carried.contains($0.requestID) }
    }

    /// **A refusal of registered login text leaves no copy of words that could come back** (R23): the field's words that
    /// an Undo of a press would give back (`HeldAnswer.draft`, `AnswerStage.waiting`), and the presses of words that wait,
    /// with or without Undo. A press of an option or of ticked options carries no words of his, and still goes.
    func forgetHeldWords() {
        for (need, stage) in answerStages {
            switch stage {
            case .held(let held, let timer):
                let editedProposal: Bool
                if case .option(0) = held.press, proposalDrafts[need] != nil { editedProposal = true } else { editedProposal = false }
                if case .words = held.press {
                    endAnswerStage(need)
                } else if editedProposal {
                    // CLI-03: cancel held .option(0) sends whose edited proposalDraft is being wiped on 422 so they do not
                    // silently transmit the unedited original draft 5 seconds later.
                    endAnswerStage(need)
                } else if held.draft != nil {
                    answerStages[need] = .held(HeldAnswer(hub: held.hub, database: held.database, press: held.press,
                                                          draft: nil, mark: held.mark), timer: timer)
                }
            case .waiting(let press, _, let watch):
                let cancel: Bool
                switch press {
                case .words: cancel = true
                case .option(0) where proposalDrafts[need] != nil: cancel = true
                default: cancel = false
                }
                if cancel { endAnswerStage(need) }
                else { answerStages[need] = .waiting(press, draft: nil, watch: watch) }
            }
        }
    }

    /// A message that never went gives its words back to the field they came from, unless the owner has written
    /// there since; a correction whose field is gone, after the words of the chat's draft. A 422 has already taken the
    /// words off the phone, so nothing comes back from one.
    func giveBack(_ request: PendingRequest) {
        // His message under a card goes back to that card's field, never to a chat's: while the card is open on this
        // hub and generation, and the field holds no words of his since (after a start of the app it holds none, and
        // the words were gone with the Discard; review A of 20 November 2026).
        if let needID = request.talkNeed {
            // (only to a card that still takes a message, whose field shows them: review A, round 2)
            if !request.text.isEmpty, request.hub == hub, request.database == snapshot?.db,
               openNeeds.first(where: { $0.id == needID })?.clarifies(features: Array(features)) == true,
               clarifyDraft(for: needID).isEmpty {
                setClarifyDraft(request.text, for: needID)
            }
            return
        }
        // **The sample's voice note goes back to its chat with its words, and also with none** (`save` took it out of
        // the composer): only to a field that holds no words of his since, as his words, and no file.
        if request.needID == nil, request.command == nil, request.replacesRequestID == nil,
           let sound = sampleSound(of: request) {
            let name = request.recipient ?? "manager", composer = Self.stageKey(agent: name)
            guard draft(for: name).isEmpty else { return }
            if stagedFiles(for: composer).isEmpty { stand(sound, in: composer) }
            if !request.text.isEmpty { setDraft(request.text, for: name) }
            return
        }
        guard request.needID == nil, request.command == nil, !request.text.isEmpty else { return }
        if let replaced = request.replacesRequestID {
            // **A refused correction's words go back to its field, or to the chat's draft when its field is gone**
            // (readers of T11), as a message's words go: to an open correction of that message whose field holds no
            // words of the owner (empty while the request waited, or the message's own words after a Cancel and a new
            // Correct), and never over words that the owner wrote there since (a new correction of the message
            // replaces the refused one). With no open correction of that message (a Cancel, a newer message of this
            // phone or a Correct elsewhere ended it while its request waited), after the words of the chat's draft.
            if let open = correction, open.item.key == replaced {
                let typed = open.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if typed.isEmpty || typed == open.item.text.trimmingCharacters(in: .whitespacesAndNewlines) {
                    correctionText = request.text
                }
                return
            }
            keepInDraft(request.text, for: request.recipient ?? "manager")
        } else {
            let name = request.recipient ?? "manager"
            if draft(for: name).isEmpty { setDraft(request.text, for: name) }
        }
    }

    /// **The one way a saved request goes** (R23), in the turn that saved it: its lane's claim taken when no send holds
    /// the lane, else the send that holds it carries it in its order; **with every slot taken, the lane waits in line
    /// for one** (`OutboxQueue.beginSendingOrWait`, R23's first reader of round 5), and the next send that gives its slot
    /// up gives it there, ahead of that send's next request; and its caller waits until its own request has its outcome.
    /// True only on its own receipt or a read that holds it (`finish`); a request that left without one (refused, left
    /// behind a refusal of login text, gone with its hub or generation) or that waits was not sent.
    @discardableResult
    func dispatch(_ request: PendingRequest) async -> Bool {
        let scope = request.scope, id = request.requestID
        awaited.insert(id)
        if let claim = outboxQueue.beginSendingOrWait(scope) {
            await drain(scope, claim: claim)
        } else {
            await waitUntilSettled(id, in: scope)
        }
        awaited.remove(id)
        return confirmedIDs.remove(id) != nil
    }

    func waitUntilSettled(_ id: UUID, in scope: OutboxScope) async {
        guard outboxQueue.isSending(in: scope), outboxQueue.request(id: id) != nil else { return }
        await withCheckedContinuation { continuation in laneWaiters.add(id, in: scope, continuation) }
    }

    func wakeSettledWaiters(in scope: OutboxScope) {
        laneWaiters.wakeSettled(in: scope) { outboxQueue.request(id: $0) == nil }
    }

    func wakeAllWaiters(in scope: OutboxScope) { laneWaiters.wakeAll(in: scope) }

    /// Every caller that waits in a lane, when the lanes' claims end with their hub or generation (`forgetGeneration`).
    func wakeEveryWaiter() { laneWaiters.wakeEvery() }

    /// Sends a lane that no send holds (a Pause or a message under a card that a read found taken), or puts it in line
    /// for a slot while every slot is taken (`OutboxQueue.beginSendingOrWait`): a wait for a free slot outside the line
    /// never ends while four lanes stay busy.
    func drainScope(_ scope: OutboxScope) async {
        guard let claim = outboxQueue.beginSendingOrWait(scope) else { return }
        await drain(scope, claim: claim)
    }

    /// **The send of one lane, under its own claim** (`OutboxQueue.beginSending`; R23): its requests go one after the
    /// other, each only while this send still holds the lane and **only to the hub and generation that the phone reads
    /// now, with this phone's key in hand** (a request of another one never goes, and no key goes to a hub that it is
    /// not for); it stops at the first that gets no receipt or is refused. It gives its claim back once, before the read
    /// that it makes as it ends, and wakes only the callers of its own lane then: a send that began after it holds a
    /// claim of its own, which this one never ends.
    ///
    /// **After each request that went it gives its slot up to a lane that waits for one** (`OutboxQueue.yieldSlot`):
    /// its next request goes behind that lane, and its callers keep waiting for it. **A lock that stops it before its
    /// next request** leaves that request in line, and the unlock sends it (`unlock`).
    func drain(_ scope: OutboxScope, claim: UUID, again: Bool = false) async {
        var useAgain = again
        var stopped = false, yielded = false
        while outboxQueue.owns(scope, claim: claim), storageError == nil, !keyIsHeldBack,
              let head = outboxQueue.head(in: scope), head.refusal == nil,
              head.hub == hub, head.database == snapshot?.db {
            outboxQueue.willTransmit(head.requestID)
            let advanced = await transmitHead(head, claim: claim, again: useAgain)
            useAgain = false
            if outboxQueue.owns(scope, claim: claim) { wakeSettledWaiters(in: scope) }
            if !advanced { stopped = true; break }
            let hub = hub, database = snapshot?.db
            yielded = outboxQueue.yieldSlot(scope, claim: claim) { $0.hub == hub && $0.database == database }
            if yielded { break }
        }
        let canWaitBehindLock = keyIsHeldBack && storageError == nil
            && outboxQueue.head(in: scope).map { $0.refusal == nil && $0.hub == hub && $0.database == snapshot?.db } == true
        if !stopped, !yielded, canWaitBehindLock, outboxQueue.owns(scope, claim: claim) {
            outboxQueue.markSuccessorReady(in: scope)
        }
        if yielded {
            drainAllReadyLanes()
        } else if outboxQueue.endSending(scope, claim: claim) {
            // CLI-05: clear stale ready-head mark unless intentionally queued behind keyIsHeldBack for the active hub/db.
            if !canWaitBehindLock { outboxQueue.clearReadyHead(in: scope) }
            wakeAllWaiters(in: scope)
            drainAllReadyLanes()
        }
        lanesMoved()
        // (the read after a receipt decides whether the item folds, and whether a Pause's mark goes: `decideTaken`; the
        // lane counts as on its way for it, `isSending(in:)`)
        endingReads[scope, default: 0] += 1
        await refresh()
        if let count = endingReads[scope] { endingReads[scope] = count > 1 ? count - 1 : nil }
        lanesMoved()
    }

    /// **A lane's send ended or gave its slot up** (`drain`), or every send ended with its hub or generation
    /// (`forgetGeneration`): each call that waits for one looks again (`wait(on:while:)`).
    func lanesMoved() { laneSignal.fireAll() }

    /// **The request goes again once no send of its lane is on its way** (`replayTakenTalk`, `replayTakenPause`), as his
    /// Try again would send it, never without this phone's key: then `keyHeld` runs, and a later read sends it. One
    /// send again for each request, which the change of hub or generation ends (`ownTasks`, `TaskSlots.Slot.replay`).
    func goesAgainWhenFree(_ request: PendingRequest, keyHeld: @escaping @MainActor @Sendable (MobileStore) -> Void) {
        let id = request.requestID
        ownTasks.start(.replay(id)) { token in Task { @MainActor [weak self] in
            guard let self else { return }
            // (until no send of its lane is on its way: each end of a send looks again, `lanesMoved`)
            await self.wait(on: self.laneSignal) { self.isSending(in: request.scope) }
            guard !Task.isCancelled else { return }
            self.ownTasks.forget(.replay(id), token: token)
            guard self.outboxQueue.head(in: request.scope)?.requestID == id else { return }
            guard !self.keyIsHeldBack else { return keyHeld(self) }
            await self.drainScope(request.scope)
        } }
    }

    /// **The Outbox can be used again** (#182): after a read that worked, with no send on its way, the requests that
    /// its file holds are read again, and sending is no longer blocked. A save or a clear that failed left the file as it
    /// was, and each request in it keeps its number, so a request that goes again is never a second one. Not while the
    /// file still holds words that the hub refused as registered login text (`storageKeepsRefusedText`): they never come
    /// back into memory.
    /// `fault`: the fault that stood before the read began. **A fault that this same read set stays**, for the owner to
    /// see, until the next read that works: a clear of a confirmed request that failed in the read (`confirmPending`)
    /// was taken back by the end of the same read. The lanes of the requests that it read go on as at a start: each
    /// head waits for its Try again or for the read that confirms it, and the lanes that wait in line for a slot go
    /// (`drainAllReadyLanes`).
    func recoverStorage(blockedBy fault: String?) {
        guard let fault, storageError == fault, !storageKeepsRefusedText, !sending, laneWaiters.scopes.isEmpty,
              let loaded = try? outbox.loadAll() else { return }
        outboxQueue = OutboxQueue(loaded: loaded)
        storageError = nil
        storageErrorDetail = nil
        if outboxQueue.stalledRequests.isEmpty { sendError = nil }
        drainAllReadyLanes()
        lanesMoved()
    }

    /// `again`: the send goes again by itself (`resendUnanswered`), and keeps the count of what is left. **An answer
    /// that comes after its send lost the lane** (its hub or generation changed meanwhile, `forgetGeneration`) changes
    /// nothing: no draft, file or card of the new one.
    func transmitHead(_ request: PendingRequest, claim: UUID, again: Bool = false) async -> Bool {
        let scope = request.scope
        // this phone's key for the hub and generation that it reads now, taken in the turn that checked them (`drain`)
        guard request.hub == hub, request.database == snapshot?.db else { return false }
        let key = self.key
        if outboxQueue.stalledRequests.isEmpty { sendError = nil }
        // the sends that may still go by itself after this one, if it gets no answer: a send of his starts at two; only
        // this request's own count ends here
        let left = again ? max(0, (resendsLeft[request.requestID] ?? 1) - 1) : resends
        resendsLeft[request.requestID] = nil
        do {
            if request.command != nil {
                // his message under a card: a command, whose receipt carries the card's talk
                let receipt = try await client.command(request, key: key)
                guard outboxQueue.owns(scope, claim: claim) else { return false }
                try finish(request, talk: receipt.talk)
            } else {
                let receipt = try await client.send(request, key: key, spoken: VoiceMarks.flag(of: request),
                                                    talk: VoiceMarks.talks(request.requestID))
                guard outboxQueue.owns(scope, claim: claim) else { return false }
                try finish(request, editedInPlace: receipt.edited == true
                    ? receipt.message_request_id ?? request.replacesRequestID : nil)
            }
            return true
        } catch {
            guard outboxQueue.owns(scope, claim: claim) else { return false }
            // A read in between may have found the hub's own event for this request already.
            guard outboxQueue.head(in: scope)?.requestID == request.requestID else {
                return outboxQueue.request(id: request.requestID) == nil
            }
            if case MobileError.refusal(let refusal, _) = error, refusal.status == 422 {
                // The hub does not say which words are a login. Every draft of this phone goes, with the request.
                secretRefusals += 1
                // Cancel held words and edited-proposal .option(0) sends before clearing proposalDrafts (CLI-03).
                forgetHeldWords()
                drafts = [:]
                stagedQuotes = [:]
                answers = [:]
                proposalDrafts = [:]
                clarifyDrafts = [:]
                UserDefaults.standard.set(drafts, forKey: "agentDrafts")
                UserDefaults.standard.set(answers, forKey: "answerDrafts")
                cancelCorrection()
                // The refused request stays with no words; the requests behind it in its lane, which never went, leave
                // unsent, and their callers hear so (`dispatch`); the other lanes stay as they are. The phone keeps what
                // was written, never a new read of a file that may still hold the words.
                let scrub = outboxQueue.rejectSecret(request.requestID, in: outbox, drafts: .standard)
                for gone in scrub.dropped { resendsLeft[gone.requestID] = nil }
                if !scrub.persisted {
                    storageKeepsRefusedText = true
                    storageError = String(l10n: "Cannot remove the refused text from this phone. Sending is blocked.")
                }
                sendError = String(l10n: "The hub refused registered login text. The text and the drafts are gone from this phone.")
            } else if let error = error as? MobileError, error.isDefinitive, case .control? = request.command {
                // **A refused Pause ends by itself** (the review of 21 November 2026): the hub changed nothing (a task
                // that ended between two reads, one that a hold holds already), its card shows the task as the next
                // read has it, and nothing waits for a Discard that only Settings offered while every later write of
                // the phone waited behind it
                do {
                    try outbox.clear(matching: request.requestID)
                    outboxQueue.remove(matching: request.requestID)
                } catch {
                    storageError = String(l10n: "Cannot clear the refused request. Sending is blocked.")
                    storageErrorDetail = error.localizedDescription
                }
                learnAuth(from: error)
                // its card says why, in the phone's words of a refused write, until his Discard (`pauseState`)
                if case .control(let task, _)? = request.command {
                    var refused = request
                    refused.refuse(because: error)
                    pauseRefusals[task] = PauseRefusal(hub: request.hub, database: request.database,
                                                       words: refused.notSentLine ?? error.notSentWords)
                }
                return outboxQueue.request(id: request.requestID) == nil && storageError == nil
            } else if let error = error as? MobileError, error.isDefinitive {
                var refused = request
                // What the hub refused is kept as its fields, and the words are made when the owner reads them, in the
                // language of that day (`PendingRequest.notSentLine`).
                refused.refuse(because: error)
                do { try outbox.save(refused); outboxQueue.update(refused) }
                catch { storageError = String(l10n: "Cannot save the refusal. The request is kept as it was.") }
                sendError = error.notSentWords
                learnAuth(from: error)
            } else {
                // One failure, one way on (T-35): the row's Try again. The number it keeps is why a second press
                // is safe, so that is what the words say, and the number itself stays off the screen.
                sendError = String(l10n: "Your hub did not confirm it. Sending it again does not send it twice.")
                // ... and, while the app stays in front, an answer goes again by itself after the next read that
                // worked, at most two more times (F10, C1)
                if Self.goesAgain(request), inFront, left > 0 { resendsLeft[request.requestID] = left }
            }
            return false
        }
    }

    /// **The answer that the hub took stays taken until a read that began after its receipt worked** (the owner, 22
    /// November 2026: "cards on the phone are left with Sending... and never complete"): that read decides, and a read
    /// that failed, or that did not run (the app is not in front, this phone's key is not in hand), leaves it to the
    /// next one. Its item is no longer open: it folds away as answered. It is still open: it does not fold, and its
    /// answer is not on its way. The read that the send makes after its receipt decided alone, also when it failed or
    /// did not run, so the card that he answered stood open again with no sign, and a second press met the hub's
    /// "already answered".
    func decideTaken(before run: Int) {
        for (need, at) in takenAtRead where at < run {
            takenAtRead[need] = nil
            if openNeeds.contains(where: { $0.id == need }) { answersTaken[need] = nil }
        }
        // **A Pause's mark goes with the same read** (#182): the read that its send made after its receipt took it away
        // also when that read failed, and the card's Pause came back on a task that the hub had paused
        for (task, at) in pausesTakenAt where at < run { pausesTakenAt[task] = nil }
    }
    /// The hub confirmed this request: it leaves the Outbox, and its draft or its correction ends. `editedInPlace`: the
    /// hub changed that message itself and wrote no message of its own (review A2), so its words change where it
    /// stands, in the chat the phone keeps, and no bubble waits at the end for a message that never comes.
    func finish(_ request: PendingRequest, editedInPlace original: String? = nil,
                        talk: [NeedMessage]? = nil) throws {
        try outbox.clear(matching: request.requestID)
        // its own receipt, or a read that holds it: the one way its caller hears that it went (`dispatch`)
        if awaited.contains(request.requestID) { confirmedIDs.insert(request.requestID) }
        resendsLeft[request.requestID] = nil
        // **A task's Pause** (`pause(task:)`): no message and no answer. Its card's Pause stays away until the read
        // after it, which has the hold.
        if case .control(let task, _)? = request.command {
            if request.hub == hub, request.database == snapshot?.db { pausesTakenAt[task] = readsBegun }
            outboxQueue.remove(matching: request.requestID)
            if outboxQueue.stalledRequests.isEmpty { sendError = nil }
            return
        }
        if let needID = request.talkNeed {
            // **His message under a card**: it leaves its field, which goes back to its link (`talkReceipts`), and it
            // stands in the card's talk from the receipt (`talkTaken`). It is no answer and no message of a chat: the
            // card stays open, and no bubble waits for it anywhere. (A receipt that came after he moved to another hub
            // or generation changes none of its cards: their numbers are others' items.)
            if request.hub == hub, request.database == snapshot?.db {
                if clarifyDraft(for: needID).trimmingCharacters(in: .whitespacesAndNewlines) == request.text {
                    clarifyDrafts[needID] = nil
                }
                // (a late Try again gets the hub's first result, whose talk can be shorter than the reading's)
                let read = ((snapshot?.needs ?? []) + (snapshot?.answered_needs ?? [])).first { $0.id == needID }?.talk
                if let talk, talk.count > (read ?? []).count { talkTaken[needID] = talk }
                talkReceipts[needID, default: 0] += 1
            }
            outboxQueue.remove(matching: request.requestID)
            if outboxQueue.stalledRequests.isEmpty { sendError = nil }
            return
        }
        if let replaced = request.replacesRequestID {
            // (words that the owner typed in its field while it went stay, in the chat's draft: a reader of T11)
            if let open = correction, open.item.key == replaced {
                correction = nil
                keepChangedWords(of: open, besides: request.text)
            }
        } else if let needID = request.needID {
            if answerDraft(for: needID).trimmingCharacters(in: .whitespacesAndNewlines) == request.text {
                setAnswerDraft("", for: needID)
            }
            if request.clarifies { clarifyDrafts[needID] = nil }
            let sentFiles = stagedFiles(for: Self.stageKey(need: needID)).filter {
                $0.attachmentID.map(request.attachments.contains) == true
            }
            clearStaged(Self.stageKey(need: needID), sent: request.attachments)
            answersTaken[needID] = TakenAnswer(request: request, files: sentFiles)
            takenAtRead[needID] = readsBegun
            // **What he wrote to a request is his message in the chat of the agent that asked** (`deliveredAnswers`):
            // its bubble stands from the send until that chat's read brings the message itself, as a message's does.
            // An option that he pressed is no message: its card shows it.
            if request.answersInWords {
                writtenAnswers.insert(request.requestID.uuidString.lowercased())
                if !request.text.isEmpty, !chatItems.values.contains(where: { Self.holds(request, in: $0) }),
                   !deliveredAnswers.contains(where: { $0.requestID == request.requestID }) {
                    deliveredAnswers.append(request)
                }
            }
        } else {
            let name = request.recipient ?? "manager"
            clearStaged(Self.stageKey(agent: name), sent: request.attachments)
        }
        let name = request.recipient ?? "manager"
        if let original, request.needID == nil {
            if let held = chatItems[name] {
                chatItems[name] = Self.edit(held, message: original, to: request.text)
                keepChats()
            }
        } else if request.needID == nil, !Self.holds(request, in: items(for: name)) {
            // A message whose chat already holds it (the read that confirmed it brought it) needs no bubble of its own.
            delivered = request
        }
        outboxQueue.remove(matching: request.requestID)
        if outboxQueue.stalledRequests.isEmpty { sendError = nil }
    }

    /// The hub's own event of this request is in these items: a message is known by its request number.
    static func holds(_ request: PendingRequest, in items: [MobileChatItem]) -> Bool {
        items.contains { $0.kind == .message && $0.key.caseInsensitiveCompare(request.requestID.uuidString) == .orderedSame }
    }

    /// What the waiting request is, for Settings and for the chat.
    var pendingSummary: String {
        guard let pending else { return "" }
        if let need = pending.needID { return String(l10n: "Answer to item \(need)") }
        // a task's Pause from an answered card: the command's own name, "Pause the task"
        if let command = pending.command, case .control = command { return command.label }
        // his message under a card goes to the agent that raised it, which only a reading of its own hub and
        // generation names: another one's item of that number is another card
        if let need = pending.talkNeed {
            let by = pending.hub == hub && pending.database == snapshot?.db
                ? snapshot?.needs.first { $0.id == need }?.by : nil
            return String(l10n: "Message to \(agentName(by ?? "manager"))")
        }
        let name = agentName(pending.recipient ?? "manager")
        return pending.replacesRequestID == nil ? String(l10n: "Message to \(name)") : String(l10n: "Correction to \(name)")
    }
}
