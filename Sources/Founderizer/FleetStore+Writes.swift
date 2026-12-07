import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog
import Synchronization

// The owner's writes: his messages, answers, commands, saves and their retries.
extension FleetStore {
    /// **His feedback from a card** (`FeedbackBox`): the chat's own send (`sendText`), to the agent that the card's rule
    /// names, with what it is about, from the card's own draft, staged quotes and files.
    func sendFeedback(_ feedback: Feedback) async {
        guard let state else { return }
        let composer = Self.stageKey(about: feedback.about, database: state.db)
        guard let files = await freshFiles(for: composer) else { return }
        let text = ChatQuote.compose(quotes(for: composer), message: feedbackDrafts[composer] ?? "")
        await sendText(text, recipient: feedback.recipient, files: files, about: feedback.about)
    }

    /// **His message from an ask's card** (`AskComposer`; owner feature `ask_follow_ups`): the chat's own send
    /// (`sendText`), to `agent`, from the card's own words, staged quotes and files, with the ask, so it goes on with it for sure.
    func sendAsk(_ ask: String, to agent: String) async {
        let composer = Self.stageKey(ask: ask)
        guard let ready = await freshFiles(for: composer) else { return }
        let (files, gifts) = outgoing(ready, of: composer)
        let text = ChatQuote.compose(quotes(for: composer), message: askDrafts[composer] ?? "")
        await sendText(text, recipient: agent, files: files, gifts: gifts, ask: ask)
    }

    /// His words to the chat's agent, or his answer to a request in words: the box's words, or `words` where the app
    /// gives them (a reply that he pressed, `NeedAnswerBox.sendQuickReply`), with the box's files either way. Words
    /// given here leave his box's own words as they are. `steps`: on a card with steps, the indexes that he pressed
    /// before the question that his words answer (owner feature `need_steps`).
    /// nil when nothing was saved, else whether the hub confirmed its own request (`sendTextRequest`).
    @discardableResult
    func send(needID: Int? = nil, words: String? = nil, steps: [Int]? = nil) async -> Bool? {
        let agent = chatAgent
        let composer = needID.map { Self.stageKey(need: $0) } ?? Self.stageKey(agent: agent)
        // A file that went up an hour ago may be another file under its number by now: it goes up again first. A new
        // database meanwhile stops the send (`freshFiles`); his words are read after it, with what he typed meanwhile.
        guard let ready = await freshFiles(for: composer) else { return nil }
        let text = words ?? needID.map { answers[String($0)] ?? "" }
            ?? ChatQuote.compose(quotes(for: composer), message: draft(for: agent))
        let recipient = needID.flatMap { id in state?.needs.first { $0.id == id }?.by } ?? agent
        let (files, gifts) = outgoing(ready, of: composer)
        return await sendTextRequest(text, needID: needID, recipient: recipient, files: files, gifts: gifts,
                                     steps: steps)?.confirmed
    }

    /// **The files of a composer as a message carries them**: a skill that he gives, in a box that takes skills, goes
    /// in `skills` (`MessageSkill.give`) and never also in `attachments`; every other file is a file.
    func outgoing(_ ready: [Int], of composer: String) -> (files: [Int], gifts: [Int]) {
        let gifts = Set(stagedFiles(for: composer).filter { skillName(of: $0, in: composer) != nil }.compactMap(\.attachmentID))
        return (ready.filter { !gifts.contains($0) }, ready.filter(gifts.contains))
    }

    /// A message of the owner's that the app writes for him: the line that names a secret he saved from this chat, its
    /// reference and who holds it, never its value. It goes the way of every message — the outbox, its receipt and its
    /// retry — and the chat's draft stays as it is. `sent` true once the hub confirmed it; else `words` says what came
    /// of its own request (`waitingWords`), or nil where nothing of it waits.
    func say(_ text: String, to agent: String) async -> (sent: Bool, words: String?) {
        let scope = chatScope(for: agent)
        guard canWrite(in: scope), canChat(with: agent) else { return (false, nil) }
        guard let outcome = await sendTextRequest(text, recipient: agent, keepsBox: true) else { return (false, nil) }
        return (outcome.confirmed, outcome.confirmed ? nil : waitingWords(of: outcome.id))
    }

    /// **The words of a request that its caller sent and that the hub did not confirm** (R23), from that request alone,
    /// never from `sendError`, which another lane's send sets too: its refusal as the request line says it, or the line
    /// of a request that waits for its receipt; nil where it left the Outbox with no word of its own.
    func waitingWords(of id: UUID) -> String? {
        guard let request = outboxQueue.request(id: id) else { return nil }
        return request.refusalLine
            ?? String(l10n: "Receipt not confirmed. The saved request is kept; refresh to check it or retry the same request.")
    }

    /// The owner pressed one of a Needs-you item's own options (API 1.18): the hub takes the index and writes that
    /// option's own words as the answer. Nothing else of the path changes — the same outbox, receipt and replay.
    func answer(_ need: OwnerNeed, choice: Int, proposalText: String? = nil) async {
        let scope = OutboxScope.need(need.id)
        guard canWrite(in: scope), !outboxQueue.hasPendingAnswer(for: need.id),
              let state, openNeeds.contains(where: { $0.id == need.id }) else { return }
        let options = need.choices
        guard options.indices.contains(choice) else { return }
        // owner feature need_steps: on a card with steps only an option of the first question that ends the card (No)
        // goes as one press; an option that goes on sends nothing (`NeedAnswerBox`), and the hub refuses it
        if need.questions != nil, need.pressing(choice, after: []) != .ends(choice) { return }
        let signingHub = hub
        var approval: (statement: String, signature: String)?
        var refusal: String?
        switch await DoorCallSigning.approval(for: need, choice: choice, store: self, hub: signingHub, database: state.db) {
        case .none: break
        case .signed(let statement, let signature): approval = (statement, signature)
        case .refused(let line): refusal = line
        }
        // The key that a card's Give gives: the owner key signs its grant first, as the Secrets page signs, and a
        // signature that fails sends no press (`GrantSigning.cardGive`). Only a press of a key's Give calls it: the
        // call leaves the main actor, and every other press goes on as before with no hop.
        if refusal == nil, GrantSigning.cardKey(need, choice: choice) != nil {
            refusal = await GrantSigning.cardGive(need, choice: choice, store: self, hub: signingHub, database: state.db)
        }
        guard hub == signingHub, self.state?.db == state.db else { return }
        if let line = refusal {
            // Review point 5.6: this Mac signs Run it once only for the script that its card shows; and a key's Give
            // goes only with its signed grant. Nothing is sent: the line stands where a write that the hub refused
            // stands, with Discard.
            var refused = PendingRequest(hub: hub, database: state.db, client: installation, needID: need.id,
                                         choice: choice, approval: nil, text: options[choice])
            refused.refusal = line
            // (the signing above waited: the item's lane takes it only while it still may)
            guard canWrite(in: scope), !outboxQueue.hasPendingAnswer(for: need.id) else { return }
            do { try outbox.enqueue(refused); outboxQueue.append(refused); sendError = line }
            catch OutboxError.queueFull { sendError = OutboxError.queueFull.localizedDescription; return }
            catch { storageFailed(String(l10n: "Cannot save this answer. Nothing was sent."), cause: error) }
            return
        }
        // API 1.94: the first option of an item that names an account makes a GitHub App there (GitHubManifestFlow)
        if choice == 0, let owner = need.github_app {
            Task { await GitHubManifestFlow.start(owner: owner, store: self) }
        }
        // API 1.95: the first option of an item for his phone opens the Add device picture (`DevicesSection`)
        if choice == 0, need.add_device == 1 {
            addDeviceAsked = true
            destination = .settings(.servers)
        }
        let request = PendingRequest(hub: hub, database: state.db, client: installation, needID: need.id,
                                     choice: choice, approval: approval, proposalText: proposalText,
                                     text: options[choice])
        _ = await submit(request, failureWords: String(l10n: "Cannot save this answer. Nothing was sent."))
    }

    /// The options he ticked on a Needs-you item whose options combine (owner feature `need_talk`, API 1.106): the hub
    /// joins their own words as the answer. The same outbox, receipt and replay as a press.
    func answer(_ need: OwnerNeed, choices: [Int]) async {
        let scope = OutboxScope.need(need.id)
        guard await writable(in: scope), !outboxQueue.hasPendingAnswer(for: need.id),
              let state, openNeeds.contains(where: { $0.id == need.id }), need.combines else { return }
        let ticked = Array(Set(choices)).sorted()
        guard !ticked.isEmpty, ticked.allSatisfy(need.choices.indices.contains) else { return }
        let request = PendingRequest(hub: hub, database: state.db, client: installation, needID: need.id,
                                     choices: ticked, text: ticked.map { need.choices[$0] }.joined(separator: "; "))
        _ = await submit(request, failureWords: String(l10n: "Cannot save this answer. Nothing was sent."))
    }

    /// **His whole press on a card with steps** (owner feature `need_steps`, owner API 1.404): the index of the option
    /// that he pressed at each question, and the hub writes a line for each. The same outbox, receipt and replay as a
    /// press. Only on the card that he pressed: the reading's open item with the same questions.
    func answer(_ need: OwnerNeed, steps pressed: [Int]) async {
        let scope = OutboxScope.need(need.id)
        guard await writable(in: scope), !outboxQueue.hasPendingAnswer(for: need.id),
              let state, let open = openNeeds.first(where: { $0.id == need.id }),
              open.questions != nil, open.questions == need.questions, open.wholePress(pressed) else { return }
        let request = PendingRequest(hub: hub, database: state.db, client: installation, needID: need.id,
                                     steps: pressed, text: open.questionsAnswer(pressed))
        _ = await submit(request, failureWords: String(l10n: "Cannot save this answer. Nothing was sent."))
    }

    /// What this Mac read of a run of `need`'s command, as his answer: the hub writes the words of the answer itself
    /// (owner feature `need_run`), so `text` holds them only for this app. It waits while another request is on its
    /// way, as a press waits. An item that closed meanwhile (withdrawn, replaced, answered on the phone) takes
    /// nothing: the hub refuses an answer to a closed item, and nothing waits for this one any more.
    /// Owner feature `need_later` (API 1.428): sets an open card aside until `until`, or brings it back when `until`
    /// is nil, then refreshes the state.
    func setNeedLater(_ need: OwnerNeed, until: Double?) async {
        guard let state else { return }
        _ = try? await client.setNeedLater(hub: hub, database: state.db, client: installation, needID: need.id, until: until)
        await refresh()
    }

    func answer(_ need: OwnerNeed, ran: NeedRunResult) async {
        let scope = OutboxScope.need(need.id)
        guard await writable(in: scope), !outboxQueue.hasPendingAnswer(for: need.id),
              let state, let on = need.run_on,
              let open = openNeeds.first(where: { $0.id == need.id }), open.signsTheSame(as: need) else { return }
        let request = PendingRequest(hub: hub, database: state.db, client: installation, needID: need.id, ran: ran,
                                     text: NeedRun.answerWords(on: on, status: ran.status))
        _ = await submit(request, failureWords: String(l10n: "Cannot save this answer. Nothing was sent."))
    }

    func sendText(_ value: String, needID: Int? = nil, recipient: String, replaces: String? = nil,
                          files: [Int] = [], gifts: [Int] = [], about: MessagePlace? = nil, ask: String? = nil,
                          steps: [Int]? = nil) async {
        _ = await sendTextRequest(value, needID: needID, recipient: recipient, replaces: replaces, files: files,
                                  gifts: gifts, about: about, ask: ask, steps: steps)
    }

    /// The send of words, a message's or an answer's: nil when nothing was saved, else whether the hub confirmed it,
    /// and the number of its request (after a 409, the one that went last). `keepsBox`: words that the app writes for
    /// him (`say`), which stood in no box.
    @discardableResult
    func sendTextRequest(_ value: String, needID: Int? = nil, recipient: String, replaces: String? = nil,
                                 files: [Int] = [], gifts: [Int] = [], about: MessagePlace? = nil, ask: String? = nil,
                                 steps: [Int]? = nil, keepsBox: Bool = false) async -> (id: UUID, confirmed: Bool)? {
        let scope: OutboxScope = needID.map(OutboxScope.need) ?? chatScope(for: recipient)
        guard canWrite(in: scope), let state else { return nil }
        guard needID != nil || canChat(with: recipient) else { return nil }
        guard files.isEmpty || supportsAttachments else { return nil }
        // A skill goes only in a message, to a hub that takes it (`outgoing`).
        guard gifts.isEmpty || needID == nil && replaces == nil && state.ui_features?.contains(SkillPackage.feature) == true
        else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // A message carries text, or files, or both. Without a file it must carry text, as the hub asks.
        guard !text.isEmpty || !files.isEmpty || !gifts.isEmpty, text.count <= 16_000 else { return nil }
        if let needID {
            guard !outboxQueue.hasPendingAnswer(for: needID), openNeeds.contains(where: { $0.id == needID }) else { return nil }
        }
        // owner feature need_steps: his words at a later question of a card with steps go with the indexes that he
        // pressed before it, on that card only, and always with words (files go with words there)
        let steps = steps.flatMap { $0.isEmpty ? nil : $0 }
        if let steps {
            guard let needID, let open = openNeeds.first(where: { $0.id == needID }), open.pressedSoFar(steps),
                  !text.isEmpty else { return nil }
        }
        // `about` only on a hub that takes it: an older hub refuses a field that it does not know.
        let about = state.ui_features?.contains("message_about") == true ? about : nil
        // `ask` only on a hub that takes it, as `about`
        let ask = state.ui_features?.contains(AskedByMe.feature) == true ? ask : nil
        // The @ tags of the words that go, read from them now (`AgentTags.mentions`), a correction's too: the final
        // words decide, so a tag typed in full counts and a broken one is words. [] stops the hub's own reading.
        let mentions = needID == nil ? agentTags(except: recipient)?.mentions(in: text) : nil
        let request = PendingRequest(hub: hub, database: state.db, client: installation, needID: needID,
                                     steps: steps, stepsThenWords: true,
                                     recipient: needID == nil && supportsDirectChat ? recipient : nil,
                                     replacesRequestID: replaces, attachments: files, about: about, mentions: mentions,
                                     skills: gifts.isEmpty ? nil : gifts.map { .give($0) }, ask: ask, text: text)
        let outcome = await dispatch(request, takesWords: !keepsBox,
                                     failureWords: String(l10n: "Cannot save this request. Nothing was sent."))
        guard let id = outcome.id else { return nil }
        return (id, outcome.confirmed)
    }

    /// `task`: the task whose lane the command goes in when it does not name one itself (`PendingRequest.orderingTask`):
    /// a finding on one of its results, which its Resume must follow.
    @discardableResult
    func command(_ command: OwnerCommand, note: String = "", attachments: [Int] = [], task: Int? = nil) async -> Bool {
        await submitCommand(command, note: note, attachments: attachments, task: task).confirmed
    }

    /// **A command, and the words of what came of its own request** (R23): nil words once the hub confirmed it; else
    /// its refusal or the line of a request that waits for its receipt (`waitingWords`); nil words where nothing of it
    /// waits (its caller's own words stand). Never another lane's `sendError`.
    func commandOutcome(_ command: OwnerCommand, note: String = "") async -> (confirmed: Bool, words: String?) {
        let outcome = await submitCommand(command, note: note)
        if outcome.confirmed { return (true, nil) }
        return (false, outcome.failure ?? outcome.id.flatMap { waitingWords(of: $0) })
    }

    /// **A command whose receipt its caller reads** (an enrollment code, the new sum of a setting): whether the hub
    /// confirmed it, and the receipt of the request that this call saved, or of the one that a 409 made in its place,
    /// never another call's (nil where a read confirmed it). The receipt is the caller's alone: nothing else keeps it.
    /// `turnTaken`: the caller waited for its turn in the command's lane itself (`writable(in:)`), just before.
    func commandWithReceipt(_ command: OwnerCommand, note: String = "",
                            turnTaken: Bool = false) async -> (confirmed: Bool, receipt: ControlReceipt?) {
        let outcome = await submitCommand(command, note: note, turnTaken: turnTaken)
        return (outcome.confirmed, outcome.confirmed ? outcome.receipt : nil)
    }

    struct Submission {
        var id: UUID?
        var confirmed = false
        var receipt: ControlReceipt?
        var failure: String?
    }

    /// **One line for the writers of a lane** (R23): a command that comes while a writer waits for its turn in its lane
    /// (a save behind a request with no receipt, `turn(in:)`) goes behind that writer, in the same line, and never in
    /// front of it; with no writer waiting it goes at once, or not at all, as before.
    func submitCommand(_ command: OwnerCommand, note: String = "", attachments: [Int] = [], task: Int? = nil,
                       turnTaken: Bool = false) async -> Submission {
        guard let state, state.ui_features?.contains(command.requiredFeature) == true else { return Submission() }
        // `attachments`: a guidance's files, which the hub already holds (owner API 1.223).
        let request = PendingRequest(hub: hub, database: state.db, client: installation, command: command,
                                     attachments: attachments, orderingTask: task, text: note)
        if !turnTaken, admission[request.scope] != nil {
            guard await turn(in: request.scope) == .go else { return Submission() }
        }
        guard canWrite(in: request.scope) else { return Submission() }
        do {
            guard try request.body().count <= Outbox.maxBodyBytes else {
                let words = String(l10n: "This request is too large. Shorten it before saving.")
                sendError = words
                return Submission(failure: words)
            }
        } catch {
            let words = String(l10n: "The command fields are invalid. Nothing was sent.")
            sendError = words
            return Submission(failure: words)
        }
        let takes: Bool
        if case .steer = command { takes = true } else { takes = false }
        return await dispatch(request, takesWords: takes, failureWords: String(l10n: "Cannot save this command. Nothing was sent."))
    }

    func retry() async {
        guard let pending else { return }
        await retry(pending)
    }

    /// **The Try again of a row whose own request waits for its answer** (R23): its lane goes again from its head,
    /// which carries the row's request in its order, also after a 409 gave it another number; a request of another lane
    /// that waits meanwhile changes nothing of it.
    func retry(request id: UUID) async {
        guard let request = outboxQueue.request(id: resolvedID(for: id)) else { return }
        await retry(pending(in: request.scope) ?? request)
    }

    /// The request of a lane that waits with no send, sent again with its own number, and its lane after it.
    func canRetry(_ request: PendingRequest) -> Bool {
        answersWrites && !isSending(in: request.scope) && outboxQueue.hasAvailableSlot &&
            outboxQueue.head(in: request.scope)?.requestID == request.requestID &&
            storageError == nil && request.refusal == nil &&
            request.hub == hub && request.database == state?.db
    }

    func retry(_ pending: PendingRequest) async {
        guard canRetry(pending) else { return }
        // A request with files that waited longer than that is not sent again as it is: a read first finishes it if
        // the hub took it after all; else it stands refused with Discard, and a new Send takes its files up again.
        if !(pending.attachments + pending.givenFiles).isEmpty,
           Date().timeIntervalSince(pending.createdAt) > Self.retryKeepsFilesFor {
            await refresh()
            guard var late = outboxQueue.request(id: pending.requestID), late.refusal == nil,
                  !isSending(in: late.scope) else { return }
            let line = String(l10n: "Its files waited too long. Discard it and send it again: its files go up again first.")
            late.refusal = line
            do { try outbox.save(late); outboxQueue.update(late); sendError = line }
            catch { storageFailed(String(l10n: "Cannot save the refusal. The original request is retained."), cause: error) }
            return
        }
        guard let claim = outboxQueue.beginSending(pending.scope) else { return }
        await drain(pending.scope, claim: claim)
    }

    /// Sends one save of a control that saves itself, in its `OutboxScope`'s order, so unrelated chats and Needs-you
    /// cards never hold it back. A refusal of the hub leaves the outbox at once, so the next save can go; the control
    /// shows the hub's words. A refused login text stays in the window's request line until the owner discards it. A
    /// request without an answer stays in the outbox: Retry sends it again.
    ///
    /// **A save comes in its lane as a command comes** (R23): behind a request that is on its way, at once, so an earlier
    /// save keeps its place in front of a later command of the same lane; behind a request that waits with no send, in
    /// the order of the writers that wait there (`turn(in:)`). queue false: a control that saves itself does not wait
    /// behind a request that waits in its lane and is not on its way, which a refusal leaves there until the owner
    /// discards it; it comes back `.behind` at once.
    func save(_ command: OwnerCommand, note: String = "", queue: Bool = true) async -> SaveResult {
        switch await turn(in: command.outboxScope, queue: queue) {
        case .behind: return .behind
        case .changed: return .refused(String(l10n: "Not saved. The hub connection changed."))
        case .stopped: return .refused(String(l10n: "Not saved."))
        case .go: break
        }
        let outcome = await submitCommand(command, note: note, turnTaken: true)
        if outcome.confirmed { return .saved(sha256: outcome.receipt?.sha256) }
        guard let id = outcome.id, let request = outboxQueue.request(id: id) else {
            return .refused(outcome.failure ?? storageError ?? String(l10n: "Not saved. This hub does not offer this change."))
        }
        guard request.refusal == nil else { return refused(request) }
        // what comes of it later is its caller's (`answer(to:)`): a read or a Try again that confirms it says so
        awaited.insert(id)
        return .unconfirmed(id)
    }

    enum Turn { case go, behind, changed, stopped }

    /// **A writer's turn in a lane**: the writers that wait for one lane go in the order in which they came, each when
    /// the lane can take a write (`canWrite(in:)`): at once behind a request that is on its way, and behind one that
    /// waits with no send only once it went. `.changed`: the hub or its generation changed meanwhile, or this Mac cannot
    /// keep a request; `.behind`: queue false, and the lane holds a request that waits with no send.
    func turn(in scope: OutboxScope, queue: Bool = true) async -> Turn {
        let hub = hub, database = state?.db, ticket = UUID()
        admission[scope, default: []].append(ticket)
        defer {
            admission[scope]?.removeAll { $0 == ticket }
            if admission[scope]?.isEmpty == true { admission[scope] = nil }
        }
        while true {
            guard self.hub == hub, state?.db == database, storageError == nil else { return .changed }
            if admission[scope]?.first == ticket, canWrite(in: scope) { return .go }
            if !queue, outboxQueue.isStalled(scope) { return .behind }
            // the next change of what decides the turn: the hub, its generation, the line, the lane, an answer
            guard await nextChange(of: {
                _ = (self.hub, self.state?.db, self.storageError, self.admission[scope], self.canWrite(in: scope),
                     self.outboxQueue.isStalled(scope))
            }) else { return .stopped }
        }
    }

    /// Waits for its turn in `scope` (`turn(in:)`); false when the hub or its generation changed meanwhile, or this Mac
    /// cannot keep a request. A press that writes there goes in the same turn.
    func writable(in scope: OutboxScope) async -> Bool {
        await turn(in: scope) == .go
    }

    /// **Waits while this Mac cannot write**, as a save does, and says whether it can now: false when the hub or its
    /// generation changed meanwhile, or this Mac cannot keep a request. A control that writes stays as it is while
    /// all concurrent scope slots are busy, and its press goes when a slot opens. A press whose lane it knows waits
    /// for that lane (`writable(in:)`).
    func writable() async -> Bool {
        let hub = hub, database = state?.db
        while !canWrite {
            guard self.hub == hub, state?.db == database, storageError == nil else { return false }
            guard await nextChange(of: { _ = (self.hub, self.state?.db, self.storageError, self.canWrite) }) else { return false }
        }
        return true
    }

    /// Waits while the request `id` waits for its answer, then says what came of it: saved only on its own receipt or
    /// a read that holds it.
    func answer(to id: UUID) async -> SaveResult {
        let hub = hub
        awaited.insert(id)
        while let request = outboxQueue.request(id: resolvedID(for: id)), request.refusal == nil {
            guard self.hub == hub else {
                _ = outcome(of: id)
                return .refused(String(l10n: "Not saved. The hub connection changed."))
            }
            guard await nextChange(of: { _ = (self.hub, self.outboxQueue) }) else { return .unconfirmed(outcome(of: id).id) }
        }
        let result = outcome(of: id)
        if let request = outboxQueue.request(id: result.id) { return refused(request) }
        guard result.confirmed else {
            return .refused(storageError ?? String(l10n: "Not saved."))
        }
        return .saved(sha256: result.receipt?.sha256)
    }

    /// **Waits for the next change of anything of this store that `read` reads** (Observation), in place of a nap and a
    /// look: a writer that waits for its turn, for a slot or for its answer wakes in the turn in which what it waits for
    /// changes, and at no other time. Every input of `canWrite` that can turn it true is observed (an answer of the hub
    /// moves `freshness`, a lane's end writes `outboxQueue`, a writer that leaves the line writes `admission`); only
    /// time turns it false. False when the waiting task is cancelled, as a sleep threw.
    func nextChange(of read: () -> Void) async -> Bool {
        let gate = ChangeGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                guard gate.arm(continuation) else { return }
                withObservationTracking(read) { gate.open(true) }
            }
        } onCancel: { gate.open(false) }
    }

    /// Removes a save that the hub refused from the outbox, and gives the hub's words.
    func refused(_ request: PendingRequest) -> SaveResult {
        guard let refusal = request.refusedByHub else { return .refused(request.refusal ?? "") }
        discard(refused: request)
        return refusal.status == 409 ? .conflict(refusal.words) : .refused(refusal.words)
    }
}

/// **One wait of `nextChange(of:)`**: the first of a change and a cancel resumes it, once; a cancel that came before the
/// wait began resumes it at once.
final class ChangeGate: Sendable {
    private let state = Mutex<(continuation: CheckedContinuation<Bool, Never>?, result: Bool?)>((nil, nil))

    @discardableResult
    func arm(_ continuation: CheckedContinuation<Bool, Never>) -> Bool {
        let early: Bool? = state.withLock { held in
            if let result = held.result { return result }
            held.continuation = continuation
            return nil
        }
        guard let early else { return true }
        continuation.resume(returning: early)
        return false
    }

    func open(_ result: Bool) {
        let waiting: CheckedContinuation<Bool, Never>? = state.withLock { held in
            guard held.result == nil else { return nil }
            held.result = result
            defer { held.continuation = nil }
            return held.continuation
        }
        waiting?.resume(returning: result)
    }
}
