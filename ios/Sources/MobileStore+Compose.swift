import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// Whether the owner can write now, the sends that go again, the drafts and his message under a card.
extension MobileStore {
    // MARK: Can the owner write now?

    var supportsDirectChat: Bool { Self.supportsDirectChat(features) }
    /// The rule of `supportsDirectChat` for the features of any reading (`SiriHub`).
    nonisolated static func supportsDirectChat(_ features: Set<String>) -> Bool { features.contains("direct_chat") }
    /// This hub takes files with a message (owner feature `attachments`).
    var supportsAttachments: Bool { features.contains("attachments") }
    /// This hub takes Word, Excel and PowerPoint files from the owner too (owner feature `office_files`, UI-API.md 1.251).
    var supportsOfficeFiles: Bool { features.contains("office_files") }
    /// **This hub takes his words about a key request from a phone** (owner feature `secret_clarify_phone`, API 1.252;
    /// the owner's "Yes, build it" of 20 November 2026 to the picture of the phone's card): the card of a request for a
    /// key or a login draws its link Needs clarification only then. A hub before it refuses those words from a phone.
    var supportsClarify: Bool { features.contains("secret_clarify_phone") }
    /// **This hub takes his message under a card** (Needs clarification on every card, owner feature `need_clarify`,
    /// API 1.272; the owner's "Keep Your answer too" of 20 November 2026 to the picture of the card): a card shows its
    /// talk with the agent, and the link Needs clarification stands under his answer where the hub says that the card
    /// takes a message (`OwnerNeed.clarifies`). The phone's key card has its own Needs clarification
    /// (`supportsClarify`), whose words answer the request.
    var supportsTalk: Bool { features.contains(FleetCore.NeedClarify.feature) }
    var supportsCorrections: Bool { features.contains("corrections") }
    /// **His correction on its way changes his message where it stands** (owner feature `edit_in_place`; review A2):
    /// the hub will change that message itself, so its bubble shows the new words, and no second bubble comes. Only
    /// while it waits for its receipt: a confirmed one is in the chat itself.
    func editsInPlace(_ request: PendingRequest) -> String? {
        guard features.contains("edit_in_place"), request.needID == nil,
              outboxQueue.request(id: request.requestID) != nil,
              let original = request.replacesRequestID, !request.text.isEmpty,
              Self.editsInPlace(original, in: items(for: request.recipient ?? "manager")) else { return nil }
        return original
    }

    func chatScope(for name: String) -> OutboxScope {
        .chat(supportsDirectChat ? name : "manager")
    }

    /// This hub takes a message to this agent: the route is there and the agent is active.
    func canChat(with name: String) -> Bool { snapshot?.canChat(with: name, features: features) ?? false }

    /// Why this chat takes no message, in the owner's words, or nil when it takes one. The connection line says it
    /// when nothing was read.
    func chatUnavailableWords(_ name: String) -> String? { snapshot?.chatUnavailableWords(name, features: features) }

    /// Whether a write in `scope` may proceed now without waiting behind unrelated scopes.
    func canWrite(in scope: OutboxScope) -> Bool {
        answersWrites && storageError == nil && !keyIsHeldBack &&
            outboxQueue.canWrite(in: scope, allowRefusedReplacement: true)
    }

    /// A write may go: the hub answered the last read (`answersWrites`), at least one concurrency slot is open, the
    /// Outbox can be used, and **this phone's key is in hand** (`keyIsHeldBack`).
    /// **A request that the hub refused for good holds no write**: it leaves the Outbox when the next write is saved
    /// (`clearRefused`).
    var canWrite: Bool {
        answersWrites && storageError == nil && !keyIsHeldBack && outboxQueue.hasAvailableSlot
    }

    /// This item's own request, of this hub and generation, waits in the Outbox and no send carries it, and none will
    /// by itself (`onItsWay`): an error stopped its send, or the app started with it. Its item says "Not sent", and only
    /// his Try again moves it. **Not a
    /// refused one**: it holds nothing (`canWrite`), and a new press on its item is a new answer, which takes its place.
    func waitsUnsent(for need: Int) -> Bool {
        guard let itemPending = pending(in: .need(need)),
              itemPending.refusal == nil, !onItsWay(itemPending) else { return false }
        // his message under the card is its own request too (Needs clarification): a press behind it waited with no
        // end, and the card said "Sending…" in place of its "Not sent"
        return (itemPending.needID == need || itemPending.talkNeed == need) && itemPending.hub == hub
            && itemPending.database == snapshot?.db
    }

    /// **His words about a key request that wait in the Outbox**, of this hub and generation, with no refusal: the
    /// card's field shows them and takes no change, because Try again sends those words and no others. The words that
    /// stand in the field are kept in memory only (`clarifyDrafts`), so after a start of the app the kept request is
    /// the one place that has them, and a field that showed the link alone let him write other words that never went.
    /// **His message under any other card waits there the same way** (`talk(needID:words:)`), while it goes too.
    func clarifyKept(for need: Int) -> String? {
        guard let itemPending = pending(in: .need(need)),
              (itemPending.clarifies && itemPending.needID == need) || itemPending.talkNeed == need,
              itemPending.refusal == nil, itemPending.hub == hub, itemPending.database == snapshot?.db else { return nil }
        return itemPending.text
    }

    /// **The request in the Outbox is on its way**: a send of its lane carries it, or it goes again by itself after the
    /// next read that worked (`resendsLeft`). Its card says so, and not "Not sent".
    func onItsWay(_ request: PendingRequest) -> Bool {
        isSending(in: request.scope) || resendsLeft[request.requestID] != nil
    }

    /// The request is an answer to a request of Needs you, the one kind that goes again by itself.
    nonisolated static func goesAgain(_ request: PendingRequest) -> Bool {
        request.needID != nil && request.command == nil && !request.clarifies
    }

    /// A leave of the front ends every send that would go again by itself: a wait that runs finds no count, and sends
    /// nothing.
    func forgetResends() {
        resendsLeft = [:]
    }

    /// Each send that got no answer goes again, after the read that worked and after the send of its lane that is on its
    /// way. A read that does not run (this phone's key is not in hand) or that fails leaves it for the next one.
    func resendUnanswered() {
        for id in Array(resendsLeft.keys) where resendWaits[id] == nil {
            guard let target = outboxQueue.request(id: id) else { resendsLeft[id] = nil; continue }
            let scope = target.scope
            resendWaits[id] = Task { [weak self] in
                while let self, self.isSending(in: scope) || !self.outboxQueue.hasAvailableSlot {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard let self else { return }
                self.resendWaits[id] = nil
                guard self.inFront, self.resendsLeft[id] != nil,
                      let request = self.outboxQueue.head(in: scope), request.requestID == id,
                      request.refusal == nil, Self.goesAgain(request),
                      self.answersWrites, self.storageError == nil, !self.keyIsHeldBack,
                      request.hub == self.hub, request.database == self.snapshot?.db,
                      request.needID.map({ item in self.openNeeds.contains { $0.id == item } }) ?? true,
                      let claim = self.outboxQueue.beginSending(scope)
                else { return }
                await self.drain(scope, claim: claim, again: true)
            }
        }
    }

    /// The waiting request may be sent again, with its own number. A refused one may not: its refusal is definitive.
    var canRetry: Bool { pending.map { canRetry($0) } ?? false }

    /// **This request may be sent again now**, with its own number, and its lane after it: the head of a lane that no
    /// send holds, of this hub and generation, with no refusal (R23: each row's Try again is its own request's).
    func canRetry(_ request: PendingRequest) -> Bool {
        answersWrites && !isSending(in: request.scope) && outboxQueue.hasAvailableSlot &&
            outboxQueue.head(in: request.scope)?.requestID == request.requestID &&
            storageError == nil && request.refusal == nil && !keyIsHeldBack &&
            request.hub == hub && request.database == snapshot?.db
    }

    // MARK: The drafts

    func draft(for name: String) -> String { drafts[name] ?? "" }
    func quotes(for name: String) -> [ChatQuote] { stagedQuotes[name] ?? [] }
    func addQuote(_ quote: ChatQuote, to name: String) {
        var list = stagedQuotes[name] ?? []
        list.append(quote)
        stagedQuotes[name] = list
    }
    func updateQuote(_ id: UUID, reply: String, in name: String) {
        guard var list = stagedQuotes[name], let index = list.firstIndex(where: { $0.id == id }) else { return }
        list[index].reply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        stagedQuotes[name] = list
    }
    func removeQuote(_ id: UUID, in name: String) {
        guard var list = stagedQuotes[name] else { return }
        list.removeAll { $0.id == id }
        stagedQuotes[name] = list.isEmpty ? nil : list
    }
    func clearQuotes(for name: String) { stagedQuotes[name] = nil }
    /// A draft is kept across a force quit, except one written in the sample fleet, which ends with the sample, and one
    /// whose words look like a key (`keepChatDrafts`).
    func setDraft(_ text: String, for name: String) {
        guard drafts[name] ?? "" != text else { return }
        if text.isEmpty { drafts[name] = nil } else { drafts[name] = text }
        if text.isEmpty, !sample { VoiceMarks.clear(Self.stageKey(agent: name)) }     // its next words are typed ones
        keepChatDrafts()
    }

    /// **The chats' drafts are kept across a start of the app, but words that look like a key are not** (`KeyInText`):
    /// they stay in memory only, as the words of Needs clarification do (`clarifyDrafts`), because a key pasted into
    /// the chat's box must not stay on the phone's disk while it waits there. A force quit loses such a draft, the
    /// price of no key on the disk. The sample's drafts are never kept.
    func keepChatDrafts() {
        guard !sample else { return }
        Self.writeChatDrafts(drafts)
    }

    static func writeChatDrafts(_ drafts: [String: String]) {
        UserDefaults.standard.set(drafts.filter { !KeyInText.contains($0.value) }, forKey: "agentDrafts")
    }

    func clarifyDraft(for need: Int) -> String { clarifyDrafts[need] ?? "" }
    func setClarifyDraft(_ text: String, for need: Int) {
        let kept = text.isEmpty ? nil : text
        if clarifyDrafts[need] != kept { clarifyDrafts[need] = kept }
    }

    /// **Needs clarification**: his words about a request for a key or a login go to the agent that asked, saved and
    /// sent as an answer is. The hub closes the request with them. **Words that look like a key never go from here**,
    /// as on the Mac, whose form refuses them there (the area's call of 22 November 2026, "as on the Mac"): it gives
    /// back the hold that the field's line shows, and that line has no Keep it; the secure form on the Mac takes a key.
    /// It refuses words over the hub's most.
    @discardableResult func clarify(needID: Int, words: String) async -> NeedKeyHold? {
        if KeyInText.contains(words) { return keyHold(needID, .message, words) }
        guard let request = clarify(needID: needID, words: words, savingOnly: true) else { return nil }
        await dispatch(request)
        return nil
    }

    func clarify(needID: Int, words: String, savingOnly: Bool) -> PendingRequest? {
        guard savingOnly, let need = snapshot?.needs.first(where: { $0.id == needID }), need.asksForSecret, supportsClarify,
              NeedSecret.length(words.trimmingCharacters(in: .whitespacesAndNewlines)) <= NeedSecret.clarifyMost
        else { return nil }
        return save(words, needID: needID, recipient: need.by, clarifies: true)
    }

    /// His lines with these words in the talk of the card `need`, as the reading has it.
    func ownLines(_ words: String, under need: Int) -> Int {
        let item = ((snapshot?.needs ?? []) + (snapshot?.answered_needs ?? [])).first { $0.id == need }
        return (item?.talk ?? []).filter { $0.fromOwner && $0.text == words }.count
    }

    /// **His message under a card whose receipt never came, while the card's talk has it already** (review A of 20
    /// November 2026): the hub took it and its answer was lost, so the card showed his message in its talk, the same
    /// words in the field and "Not sent" under it, and every write of the phone waited behind it. The hub's talk names
    /// no request, so the read cannot finish it as it finishes a chat's message by its number (`confirmPending`):
    /// the same request goes again, once, as his Try again would send it, and the hub answers with its first result
    /// (`command_run`), which confirms it. Only a talk with more of his lines with those words than it had at his
    /// send has it: an older message of his with the same words is no sign (review A, round 2), and after a start of
    /// the app, which forgets that number, only his Try again sends it. The read that a failed send makes at its end
    /// is the first to see it, so the request goes once that send has ended.
    func replayTakenTalk() {
        guard let request = outboxQueue.stalledRequests.first(where: { candidate in
            guard let needID = candidate.talkNeed, candidate.refusal == nil,
                  candidate.hub == hub, candidate.database == snapshot?.db, talkReplayed != candidate.requestID,
                  let before = talkLinesAtSend[candidate.requestID] else { return false }
            return ownLines(candidate.text, under: needID) > before
        }) else { return }
        talkReplayed = request.requestID
        Task { [weak self] in
            while let self, self.isSending(in: request.scope) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, self.outboxQueue.head(in: request.scope)?.requestID == request.requestID else { return }
            // never without this phone's key, which the move to the back locks (review B, round 2): the hub would
            // refuse the phone itself, for good; a read after the key comes back sends it
            guard !self.keyIsHeldBack else { self.talkReplayed = nil; return }
            await self.drainScope(request.scope)
        }
    }

    /// The request is his message under the card `need` of this hub and generation: a request kept from another one
    /// names another item by that number (review B of 20 November 2026).
    func talks(_ request: PendingRequest, under need: Int) -> Bool {
        request.talkNeed == need && request.hub == hub && request.database == snapshot?.db
    }

    /// **The talk under a card, as the card shows it** (`OwnerNeed.shownTalk`): his messages and the agent's replies,
    /// oldest first, open or answered, on a hub that names the feature; the receipt's while the reading does not have
    /// his last message yet (`talkTaken`).
    func talk(of need: OwnerNeed) -> [NeedMessage] {
        let read = need.shownTalk(features: Array(features))
        guard supportsTalk, let taken = talkTaken[need.id], taken.count > read.count else { return read }
        return taken
    }

    /// **His message under a card** (Needs clarification, owner feature `need_clarify`; the owner, 20 November 2026: "a
    /// button link, that then shows the extra text input", and "Keep Your answer too"): it goes to the agent of the
    /// card, and the item stays open for his answer. It is saved and sent as every write is, through the Outbox and
    /// once, on its own route (`OwnerCommand.needTalk`), so a failure sends the same request again and never a second
    /// one. Its words are the field's (`clarifyDrafts`, in memory only). **Words that look like a key wait for his
    /// choice** (`NeedKeyHold`, as the chat's): only his Keep it of those exact words sends them. It refuses words over
    /// the hub's most and a card that takes no message (`OwnerNeed.clarifies`).
    @discardableResult func talk(needID: Int, words: String, keeping kept: NeedKeyHold? = nil) async -> NeedKeyHold? {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if let waits = Self.waits(keyHold(needID, .message, words), kept: kept) { return waits }
        let scope = OutboxScope.need(needID)
        guard canWrite(in: scope), let snapshot, answersTaken[needID] == nil,
              let need = snapshot.needs.first(where: { $0.id == needID }), need.clarifies(features: Array(features)),
              !text.isEmpty, NeedSecret.length(text) <= NeedTalk.most, clearRefused(in: scope)
        else { return kept }
        let request = PendingRequest(hub: hub, database: snapshot.db, client: installation,
                                     command: .needTalk(need: needID), text: text)
        // (of the talk that the card shows: a reading behind the last receipt has fewer of them; review A, round 3)
        talkLinesAtSend[request.requestID] = talk(of: need).filter { $0.fromOwner && $0.text == text }.count
        do {
            try outbox.enqueue(request)
            outboxQueue.append(request)
        } catch {
            enqueueFailed(error)
            return nil
        }
        await dispatch(request)
        return nil
    }

    func answerDraft(for need: Int) -> String { answers[String(need)] ?? "" }
    func setAnswerDraft(_ text: String, for need: Int) {
        let key = String(need)
        guard answers[key] ?? "" != text else { return }
        if text.isEmpty { answers[key] = nil } else { answers[key] = text }
        if text.isEmpty, !sample { VoiceMarks.clear(Self.stageKey(need: need)) }      // its next words are typed ones
        keepAnswerDrafts()
    }

    /// **The answers' drafts are kept across a start of the app, but words that look like a key are not** (`KeyInText`):
    /// they stay in memory only, as the words of Needs clarification do (`clarifyDrafts`), because a key pasted into
    /// an answer by mistake must not stay on the phone's disk. The sample's drafts are never kept.
    func keepAnswerDrafts() {
        guard !sample else { return }
        Self.writeAnswerDrafts(answers)
    }

    static func writeAnswerDrafts(_ answers: [String: String]) {
        UserDefaults.standard.set(answers.filter { !KeyInText.contains($0.value) }, forKey: "answerDrafts")
    }
}
