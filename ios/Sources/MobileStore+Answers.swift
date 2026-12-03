import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// The writes of a chat and of a card: a press, its wait with Undo, and a correction.
extension MobileStore {
    // MARK: The writes

    /// **Words of a chat's Send that look like a key, which wait for his choice** (`KeyInText`): the chat, the message
    /// that a correction replaces (nil for a message), and the words, exactly as the box held them. His Keep it gives
    /// it back to the send of that chat and that mode, and then those words go.
    struct ChatKeyHold: Equatable, Sendable {
        let agent: String
        let replaces: String?
        let words: String
    }

    /// A message to one agent. The manager's chat is where the owner writes a goal, as on the Mac.
    ///
    /// **Words that look like a key wait for his choice** (`KeyInText`), as on the Mac (the owner, 22 November 2026:
    /// "Keep it, as on the Mac"): a key typed or pasted into the chat would go out as words, into the agent's
    /// conversation and the hub's records, but a normal link can look like one too. The send reads the box's words
    /// once and decides on them before anything is saved (`sendChat`), and it gives back the hold that the composer
    /// shows, or nil. `kept` is his Keep it of a hold: those exact words of this chat go, once.
    @discardableResult func send(to name: String, keeping kept: ChatKeyHold? = nil) async -> ChatKeyHold? {
        // a file that went up long ago goes up again first (`freshFiles`); one that did not go up, or a new hub or
        // generation meanwhile, stops the send. His words are read after it: what he typed meanwhile goes too.
        guard let files = await freshFiles(for: Self.stageKey(agent: name)) else { return nil }
        let quotes = quotes(for: name)
        let draftText = draft(for: name)
        let typed = ChatQuote.ownerTypedText(quotes, message: draftText)
        let composed = ChatQuote.compose(quotes, message: draftText)
        let hold = ChatKeyHold(agent: name, replaces: nil, words: typed)
        return await sendChat(hold, kept: kept) {
            save(composed, recipient: name, files: files)
        }
    }

    /// **The one decision of a chat's Send** (`send(to:keeping:)`, `sendCorrection(in:keeping:)`), on the words that it
    /// would send (`hold`): words that look like a key wait, with nothing saved and the words in the box, unless his
    /// Keep it names this hold. A Keep it of other words (he changed the box since, or it is the other mode's) sends
    /// nothing, and a key in these words waits again. No later read of the box, which a send empties and he can
    /// change while another write is on its way, decides it again. Kept words that nothing can save now still wait.
    func sendChat(_ hold: ChatKeyHold, kept: ChatKeyHold?, saving: () -> PendingRequest?) async -> ChatKeyHold? {
        let looksLikeKey = KeyInText.contains(hold.words)
        if let kept, kept != hold { return looksLikeKey ? hold : nil }
        if kept == nil, looksLikeKey { return hold }
        guard let request = saving() else { return kept }
        await dispatch(request)
        return nil
    }

    /// One answer to one open item of Needs you. It goes to the agent that raised the item. **Words that look like a
    /// key never go** (`KeyInText`), as his message under a card does not: the answer's box holds them back first.
    func send(needID: Int) async {
        guard snapshot?.needs.contains(where: { $0.id == needID }) == true,
              let files = await freshFiles(for: Self.stageKey(need: needID)),
              let need = snapshot?.needs.first(where: { $0.id == needID }), !KeyInText.contains(answerDraft(for: needID))
        else { return }
        await write(answerDraft(for: needID), needID: needID, recipient: need.by, files: files)
    }

    /// A press that waits: one of the item's own options, by its index, or the words that its agent recommends (owner
    /// feature `need_recommended`), which go as his answer in words, with the files of his answer that were up when he
    /// pressed: a file that he adds while the press waits stops it. Or Send on the options that he ticked, on a card
    /// of pictures whose options combine (`NeedPictures`).
    enum WaitingPress: Equatable, Sendable {
        case option(Int)
        case words(String, files: [Int])
        case ticked([Int])
    }

    /// An answer that the hub took, with the records of the files it carried: the files leave the composer at the
    /// receipt, and their row under the field draws these until the item folds (polish pass). That row went at the
    /// receipt, one read before the fold.
    struct TakenAnswer: Sendable {
        let request: PendingRequest
        let files: [StagedFile]
    }
    /// **A press on one of an item's options is never refused for a moment**, and its rows are never drawn grey for a wait
    /// (fix round 2, item 51; the one grey row, the first option of a GitHub App's or an Add device card, takes no press on
    /// any route, `startsOnTheMac`): it goes at once when the hub can take a write; otherwise it waits — for this launch's
    /// first answer, for the hub to answer again, for the write before it — and goes then, while its item says "Sending…".
    /// Nothing goes on a reading the hub has not confirmed: the press goes only through `send`, which asks `canWrite`,
    /// and only while the item is still open on the same hub and generation; else it is dropped, and nothing went.
    /// **One exception: a press on an item whose own request waits unsent is dropped** (`waitsUnsent`), at the press
    /// or when that request's send stops. The item says "Not sent" with Try again, and only that moves its request: the
    /// press waited behind it with no end, and the item said "Sending…" in place of that line (two reviews of 20
    /// November 2026). A press on any other item waits as before, also behind a request that waits unsent: it goes
    /// when he sends that one again, or when a read finds that the hub has it. **A refused request holds no press**
    /// (`canWrite`): the press goes, and that request leaves the Outbox first.
    func press(needID: Int, choice: Int) {
        guard let need = openNeeds.first(where: { $0.id == needID }), !Self.startsOnTheMac(need, choice) else { return }
        press(needID: needID, .option(choice))
    }

    /// **The first option of a GitHub App's or an Add device card starts its step only on the Mac**
    /// (`OwnerNeed.firstOptionStartsOnTheMac`): no route of the phone sends it, a press, a wait with Undo or a send.
    nonisolated static func startsOnTheMac(_ need: OwnerNeed, _ choice: Int) -> Bool {
        choice == 0 && need.firstOptionStartsOnTheMac
    }

    /// **Send on the options that he ticked**, on a card of pictures whose options combine (`NeedPictures`; owner
    /// feature `need_pictures`): it waits and goes as a press on one option does, and the hub joins their words.
    func press(needID: Int, choices: [Int]) {
        press(needID: needID, .ticked(choices))
    }

    /// **A press on the words that an item's agent recommends** (owner feature `need_recommended`: the phone's row of
    /// them on an item with no options): his answer in those words, as if he had typed them. The words go into the
    /// item's field at once and then as his words go (`send(needID:)`), with the files that are up, and they wait as a
    /// press on an option waits, with its drop behind the item's own unsent request. While a file of the answer still
    /// uploads they only stand in the field, and his Send sends them with it; a file that starts, or other words in
    /// the field, while the press waits, drop the press.
    func press(needID: Int, words: String) {
        // behind this item's own answer that waits unsent a press changes nothing, as a press on an option does: only
        // his Try again moves that answer, and the words in the field are his to send with it
        guard canWrite(in: .need(needID)) || !waitsUnsent(for: needID) else {
            waitingPresses[needID] = nil
            return
        }
        setAnswerDraft(words, for: needID)
        guard !filesAreWaiting(for: Self.stageKey(need: needID)) else {
            // the newest press wins: an older press of this item that still waits goes with it
            waitingPresses[needID] = nil
            return
        }
        press(needID: needID, .words(words, files: readyFiles(for: Self.stageKey(need: needID))))
    }

    func press(needID: Int, _ press: WaitingPress) {
        guard canWrite(in: .need(needID)) else {
            guard !waitsUnsent(for: needID) else {
                // the newest press wins: an older press of this item that still waits goes with it
                waitingPresses[needID] = nil
                return
            }
            wait(needID: needID, press)
            return
        }
        waitingPresses[needID] = nil
        Task { await send(needID: needID, press) }
    }

    /// **The press waits until the store can write in its scope, and goes then**, while its item is open on the hub and
    /// generation of the press and it still means what he pressed.
    func wait(needID: Int, _ press: WaitingPress) {
        waitingPresses[needID] = press
        waitingDrafts[needID] = nil
        guard pressWaits[needID] == nil else { return }
        let hub = hub, database = snapshot?.db
        pressWaits[needID] = Task { [weak self] in
            while let store = self, !Task.isCancelled {
                guard store.hub == hub, store.snapshot?.db == database, store.storageError == nil,
                      !store.waitsUnsent(for: needID),
                      store.openNeeds.contains(where: { $0.id == needID }), let press = store.waitingPresses[needID],
                      store.stillMeant(press, for: needID)
                else { break }
                if store.canWrite(in: .need(needID)) {
                    store.waitingPresses[needID] = nil
                    store.waitingDrafts[needID] = nil
                    store.pressWaits[needID] = nil
                    await store.send(needID: needID, press)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            self?.waitingPresses[needID] = nil
            self?.waitingDrafts[needID] = nil
            self?.pressWaits[needID] = nil
        }
    }

    // MARK: His answer waits 5 seconds, with Undo

    /// **His answer waits 5 seconds on its card, with Undo, before it goes** (the owner, 21 November 2026: "Sometimes I
    /// can make a mistake replying to a card... we need a way to be able to UNDO very easily", his "Yes, 5 seconds
    /// (Recommended)" and his "Yes, Undo there too"; the Mac's `AnswerHolds`). Each answer that a card sends waits here
    /// first, whole: an option, the words that its agent recommends, the ticked options, and his words with their
    /// files. Nothing of it reaches the Outbox or the hub meanwhile, and then it goes on the path that it took before
    /// (`press(needID:_:)`), with its wait for the hub and its refusals. **One for each request, in the store**, so the
    /// card in a chat and on Needs you show the same Undo. A ping's buttons answer at once: they have no card. The key
    /// card keeps its form, and a message under a card (Needs clarification) is no answer. **The app's leave of the front
    /// sends what waits at once** (`releaseHeldAnswers`): his answer is not lost by an act that is not Undo.
    struct HeldAnswer: Sendable {
        let hub: URL
        let database: String
        let press: WaitingPress
        /// The words of his field before the agent's words took their place (`hold(needID:words:)`), which Undo puts
        /// back; nil where the field holds his own words, which stay.
        let draft: String?
        let mark: UUID

        /// What the card shows meanwhile, as an answer on its way shows.
        var shown: GivenAnswer { GivenAnswer(press) }
    }

    /// **A press on one of the card's options waits 5 seconds, with Undo**, and then goes as a press went before.
    func hold(needID: Int, choice: Int) {
        guard let need = openNeeds.first(where: { $0.id == needID }), need.choices.indices.contains(choice),
              !Self.startsOnTheMac(need, choice) else { return }
        hold(needID, .option(choice))
    }

    /// **Send on the options that he ticked waits 5 seconds, with Undo**, which ticks them again.
    func hold(needID: Int, choices: [Int]) {
        let ticked = Array(Set(choices)).sorted()
        guard let need = openNeeds.first(where: { $0.id == needID }), need.combines, !ticked.isEmpty,
              ticked.allSatisfy(need.choices.indices.contains) else { return }
        hold(needID, .ticked(ticked))
    }

    /// **A press on the words that the agent recommends waits 5 seconds, with Undo**: they stand in his field at once,
    /// as `press(needID:words:)` puts them there, and Undo gives the field back the words that it held before. While a
    /// file of the answer still goes up they only stand in the field, as before, and nothing waits.
    func hold(needID: Int, words: String) {
        guard !waitsUnsent(for: needID) else { return press(needID: needID, words: words) }
        let before = answerDraft(for: needID)
        setAnswerDraft(words, for: needID)
        let composer = Self.stageKey(need: needID)
        guard !filesAreWaiting(for: composer) else { waitingPresses[needID] = nil; return }
        hold(needID, .words(words, files: readyFiles(for: composer)), draft: before)
    }

    /// **Words of a card's box that look like a key, which wait for his choice** (`KeyInText`; the owner, 22 November
    /// 2026: "Yes, the same in both", the answer's box and the field of Needs clarification, as the chat's
    /// `ChatKeyHold`): the item, the box, and the words, exactly as the box held them. His Keep it gives it back to that
    /// box's send, and then those words go, once.
    struct NeedKeyHold: Equatable, Sendable {
        /// The answer's box (`holdSend`), or the field of his message under the card (`talk`, `clarify`).
        enum Box: Sendable { case answer, message }
        /// The hub and generation that the item's number belongs to: the item of that number elsewhere is another.
        let hub: URL
        let database: String
        let need: Int
        let box: Box
        /// The words as the box held them, spaces at their ends too: an edit of only those is an edit.
        let words: String
    }

    /// The hold of these words of a card's box, on the hub and generation that the store reads now.
    func keyHold(_ need: Int, _ box: NeedKeyHold.Box, _ words: String) -> NeedKeyHold {
        NeedKeyHold(hub: hub, database: snapshot?.db ?? "", need: need, box: box, words: words)
    }

    /// The hold belongs to the hub and generation that the store reads now: a box shows its line only then.
    func isCurrent(_ hold: NeedKeyHold) -> Bool { hold.hub == hub && hold.database == snapshot?.db }

    /// **The one decision of a card's box** on the words that it would send (`hold`): nil, they go; or the hold that the
    /// box's line shows, and nothing is saved. Words that look like a key wait, unless his Keep it names this hold; a
    /// Keep it of other words (he changed them since) sends nothing, and a key in these words waits again.
    static func waits(_ hold: NeedKeyHold, kept: NeedKeyHold?) -> NeedKeyHold?? {
        let looksLikeKey = KeyInText.contains(hold.words)
        if let kept, kept != hold { return .some(looksLikeKey ? hold : nil) }
        if kept == nil, looksLikeKey { return .some(hold) }
        return .none
    }

    /// **Send under his words waits 5 seconds, with Undo**: his words and his files stay in the field, and go then as
    /// his Send sent them (`send(needID:)`), unless he changed them. **Words that look like a key wait for his choice**
    /// (`NeedKeyHold`): no wait starts and nothing is saved, decided here, at his press, and it gives back the hold that
    /// the box's line shows, or nil; `kept` is his Keep it, and then those exact words wait their 5 seconds and go.
    @discardableResult func holdSend(needID: Int, keeping kept: NeedKeyHold? = nil) -> NeedKeyHold? {
        let composer = Self.stageKey(need: needID)
        let words = answerDraft(for: needID), files = readyFiles(for: composer)
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if let waits = Self.waits(keyHold(needID, .answer, words), kept: kept) { return waits }
        guard !filesAreWaiting(for: composer), trimmed.count <= Self.textLimit, !trimmed.isEmpty || !files.isEmpty
        else { return kept }
        hold(needID, .words(words, files: files))
        return nil
    }

    /// His press waits `answerWait`, and then goes (`releaseHeld`). Behind this item's own answer that waits unsent it
    /// changes nothing, as a press does. A second press on the same request while one waits takes its place: the card
    /// stands folded meanwhile, so none can come from it.
    func hold(_ needID: Int, _ press: WaitingPress, draft: String? = nil) {
        guard let database = snapshot?.db, openNeeds.contains(where: { $0.id == needID }) else { return }
        guard !waitsUnsent(for: needID) else { waitingPresses[needID] = nil; return }
        holdWaits[needID]?.cancel()
        let mark = UUID()
        heldAnswers[needID] = HeldAnswer(hub: hub, database: database, press: press, draft: draft, mark: mark)
        let wait = answerWait
        holdWaits[needID] = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, self.heldAnswers[needID]?.mark == mark else { return }
            self.releaseHeld(needID)
        }
    }

    /// The answer that waits with Undo on `need`, on the hub and generation that the store reads and while the request
    /// is open there; nil where none does.
    func heldAnswer(to need: Int) -> HeldAnswer? { current(heldAnswers[need], need) }

    func current(_ held: HeldAnswer?, _ need: Int) -> HeldAnswer? {
        guard let held, held.hub == hub, held.database == snapshot?.db,
              openNeeds.contains(where: { $0.id == need }) else { return nil }
        return held
    }

    /// **Undo**: the answer goes nowhere, and the card opens as it was: the field's words that the agent's words took
    /// the place of, and the options that he had ticked (`restoredTicks`). His own words and his files stayed in the
    /// field. **While nothing left the phone**: during its wait with Undo, and while it waits for the hub or for this
    /// phone's key after that (`waitingPresses`), whose wait ends at its next look. Once its request is saved it does
    /// nothing: the answer went.
    func undo(needID: Int) {
        guard let held = heldAnswer(to: needID) else {
            guard let press = waitingPresses.removeValue(forKey: needID) else { return }
            if let draft = waitingDrafts.removeValue(forKey: needID) { setAnswerDraft(draft, for: needID) }
            if case .ticked(let indexes) = press { ticksBack[needID] = indexes }
            return
        }
        holdWaits.removeValue(forKey: needID)?.cancel()
        heldAnswers[needID] = nil
        if let draft = held.draft { setAnswerDraft(draft, for: needID) }
        if case .ticked(let indexes) = held.press { ticksBack[needID] = indexes }
    }

    /// The options that a card ticks again as it comes, once: those of an answer that he took back.
    func restoredTicks(of need: Int) -> [Int] { ticksBack.removeValue(forKey: need) ?? [] }

    /// **The answer that waits on this request goes now**, once: on the hub and generation of his press, while the
    /// request is open there, what he pressed still means it (`stillMeant`), and the request's own answer does not wait
    /// unsent (its card says "Not sent", as for a press). **It goes as a press that waits goes** (`wait`), never by a
    /// send of its own: answers that several holds let go in one moment (the leave of the front) each go in turn, and
    /// one that cannot go now waits for the hub and for this phone's key, with "Sending…" under its folded card. A send
    /// of its own saw the store free for each of them, and the second one found the first in the Outbox and ended with
    /// nothing sent and no sign (the review of 21 November 2026).
    func releaseHeld(_ needID: Int) {
        holdWaits.removeValue(forKey: needID)?.cancel()
        guard let held = heldAnswers.removeValue(forKey: needID), current(held, needID) != nil,
              stillMeant(held.press, for: needID), !waitsUnsent(for: needID) else { return }
        wait(needID: needID, held.press)
        // the field's words of before, which Undo gives back while the press waits
        if waitingPresses[needID] == held.press, let draft = held.draft { waitingDrafts[needID] = draft }
    }

    /// Every answer that waits goes now: when the app leaves the front, and before it can end there.
    func releaseHeldAnswers() {
        for need in Array(heldAnswers.keys).sorted() { releaseHeld(need) }
    }

    /// A press on the agent's words still means them while the field holds those words and the answer has the files
    /// that it had at the press, all of them up; a press on an option always does.
    func stillMeant(_ press: WaitingPress, for needID: Int) -> Bool {
        guard case .words(let words, let files) = press else { return true }
        let composer = Self.stageKey(need: needID)
        return answerDraft(for: needID) == words && !filesAreWaiting(for: composer) && readyFiles(for: composer) == files
    }

    func send(needID: Int, _ press: WaitingPress) async {
        // his words go with their files, each one still the file that the hub holds (`freshFiles`)
        if case .words(let words, _) = press {
            let composer = Self.stageKey(need: needID)
            guard await freshFiles(for: composer) != nil else { return }
            // another write began while a file went up again: the press waits for it, with the files of now (`wait`)
            guard canWrite(in: .need(needID)) else { return wait(needID: needID, .words(words, files: readyFiles(for: composer))) }
        }
        guard let request = saved(needID: needID, press) else { return }
        await dispatch(request)
    }

    /// **The request of a press, saved in the Outbox and not sent yet** (`save`), or nil where nothing can go: an
    /// option with its words and a door call's signed yes, his words in the field with the files that are up, or the
    /// options that he ticked.
    func saved(needID: Int, _ press: WaitingPress) -> PendingRequest? {
        guard let need = snapshot?.needs.first(where: { $0.id == needID }) else { return nil }
        switch press {
        case .option(let choice):
            // (the one gate of every option's route: a press, a wait with Undo, a send)
            guard need.choices.indices.contains(choice), !Self.startsOnTheMac(need, choice) else { return nil }
            return save(need.choices[choice], needID: needID, recipient: need.by, choice: choice,
                        approval: signingKey.approval(for: need, choice: choice))
        case .words:
            // (words that look like a key were decided at his press, `holdSend`: they go only by his Keep it)
            return save(answerDraft(for: needID), needID: needID, recipient: need.by,
                        files: readyFiles(for: Self.stageKey(need: needID)))
        case .ticked(let choices):
            let ticked = Array(Set(choices)).sorted()
            guard need.combines, !ticked.isEmpty, ticked.allSatisfy(need.choices.indices.contains),
                  !ticked.contains(where: { Self.startsOnTheMac(need, $0) }) else { return nil }
            return save(ticked.map { need.choices[$0] }.joined(separator: "; "), needID: needID, recipient: need.by,
                        choices: ticked)
        }
    }

    /// One answer to one open item by one of the options its agent offered (owner feature `need_options`): the hub
    /// writes that option's own words as the answer, as a press on the ping's button does. It goes as every write
    /// goes, through the Outbox and once.
    func send(needID: Int, choice: Int) async { await send(needID: needID, .option(choice)) }

    /// One answer by the options that he ticked, on an item whose options combine (`OwnerNeed.combines`), as the Mac
    /// sends it: their indexes, each once, and their words joined with "; ", which the hub writes as the answer.
    func send(needID: Int, choices: [Int]) async { await send(needID: needID, .ticked(choices)) }

    /// The last message that this phone sent in this chat: the one message that the phone offers to correct
    /// (MOBILE-APP.md 10). The hub refuses a correction of another client's message or of another chat. An answer to a
    /// request is not one, as on the Mac: its card shows it, and it is no bubble to press (item 103).
    func correctable(in name: String) -> MobileChatItem? {
        guard supportsCorrections, canChat(with: name) else { return nil }
        return items(for: name).last { $0.kind == .message && $0.answer_to == nil && $0.client == installation }
    }

    func canCorrect(_ item: MobileChatItem, in name: String) -> Bool { correctable(in: name)?.key == item.key }

    func beginCorrection(_ item: MobileChatItem, in name: String) {
        guard canCorrect(item, in: name) else { return }
        correcting = item
        correctionText = item.text
    }

    func cancelCorrection() {
        correcting = nil
        correctionText = ""
    }

    /// Sends the correction of the message that the owner opened. The original message and the work that followed it
    /// stay in the history: the hub keeps both events. Words that look like a key wait for his choice, as in a message
    /// (`send(to:keeping:)`): decided once, on the words that it would send. A correction has its own hold: the Keep
    /// it of a message, or of another correction, sends nothing here.
    @discardableResult func sendCorrection(in name: String, keeping kept: ChatKeyHold? = nil) async -> ChatKeyHold? {
        guard let item = correcting, canCorrect(item, in: name) else { return nil }
        let hold = ChatKeyHold(agent: name, replaces: item.key, words: correctionText)
        return await sendChat(hold, kept: kept) { save(hold.words, recipient: name, replaces: item.key) }
    }
}
