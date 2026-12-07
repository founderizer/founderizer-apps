import AppKit
import FleetCore
import SwiftUI

/// **Needs you: the requests as one lane of cards at the left, and the request at hand beside it** (the owner's yes of
/// 11 November 2026 to its picture, with the lane at the left). He asked for "one request at a time, but the list on a
/// side, so I can easily move between them or go to a specific one, but I really like the big layout for the decision
/// at hand", and of a list of flat rows at the page's left: "that looks like another sidebar, I prefer something that's
/// similar to the Tasks page". So the list is a lane of the Tasks board (`ActivityBoard`): its heading with its count,
/// and a card for each request with its title and its agent. The request at hand stands beside the lane as a setup
/// step does (`SetupMetrics`): the agent's glyph, the title, the reason, and its answers.
///
/// - A click on a card puts that request at hand; so do the Up and Down keys.
/// - A request that he answers leaves the lane in the frame he answers, and the one that stood under it comes to hand
///   (`NeedsLane.successor`).
/// - A card says at its top right when its request was raised.
/// - A request that an agent's work waits for has an orange raised hand on its card and beside its agent's name.
/// - A task that only he can move is in the lane as its card of the Tasks board, which opens the task.
/// - The requests that ended stand behind one row, "53 answered", by day, as Ended's "110 more" does on Tasks. The page
///   drew each of them as a card under the open ones: 53 cards under 9 on his fleet that day.
///
/// The page stands in the column of every page (`FleetStyle.pageWidth`): the lane takes a third of it, as a lane of
/// the Tasks board takes a third of that board.
struct NeedsBoard: View {
    @Bindable var store: FleetStore
    /// The lane shows the requests that ended, under its row that counts them.
    @State private var showsEnded = false
    /// The lane shows open requests the owner set aside for later (`need_later`).
    @State private var showsLater = false
    @State private var endedLimit = 48
    /// A request that ended, which stands in the place of the request at hand, with its answer: one that he opened from
    /// the list, or the request at hand itself when it ended and not by his answer here (`settle`).
    @State private var endedAtHand: Int?
    /// A snoozed request picked from `"N later"` to inspect or answer at hand.
    @State private var laterAtHand: Int?
    /// Keyboard `L` opens the Later popover on this request ID.
    @State private var laterMenuFor: Int?
    /// His answers as the outbox saved them, by request, kept from the frame each went until the reading says the
    /// request is answered (`WordsOnTheirWay`): the store lets a request go with its receipt, a round trip before that
    /// reading, and the card would come back into the lane for that round trip.
    @State private var sent: [Int: PendingRequest] = [:]
    /// The answers that the hub confirmed, by request, until the reading says the request is answered. The store keeps
    /// one receipt, its last: when he answers the next request at once, as the keys let him, that request's receipt
    /// takes its place, and the card of the request before it would come back into the lane until its reading.
    @State private var confirmed: [Int: PendingRequest] = [:]
    /// The lane as it stood at its last change: the request that takes the place of one that left is the one that stood
    /// under it there (`NeedsLane.atHand`).
    @State private var order: [Int] = []
    /// The choice that the page itself wrote to the store (`choose`): a change of the store's choice to another value
    /// came from outside the page, from a task's orange line on the Tasks board or from a notification.
    @State private var settled: Int?
    /// What he left open in each request, kept while the page shows (`StepMemory`).
    @State private var memory: [Int: StepMemory] = [:]
    /// **His last answer went from the field of Your answer, so he writes**: the field of the request that comes to
    /// hand takes the cursor, and what he types next is words in that field. With no cursor, a number that began his
    /// next words marked an option, and Return sent it (review of 11 November 2026).
    @State private var writes = false
    /// The keys of the request at hand, which its answer box gives the page's one watch.
    @State private var stepKeys = StepKeys()
    /// **The requests that he answered here a moment ago, which stay in the lane and at hand while the answer settles**
    /// (`hold`; the owner's yes of 11 November 2026 to its moving picture: "Yes, build it"): his answer stands with a
    /// check that draws itself, the glyph of the agent that asked makes its one jump and the orange hand goes
    /// out, and then the request leaves. Not under Reduce Motion: there the request leaves in the frame he answers.
    /// One closed value for each request's moment, the agent's take, his own leave and the rise (`SettlingAnswers`):
    /// each clock acts only on the moment that started it.
    @State private var settling = SettlingAnswers()
    /// **The clocks of the page's moments** (`hold`, `tookKey`): another hub and the page's leave cancel them, so no
    /// clock of a request acts on a request of another hub that has its number.
    @State private var clocks = PageClocks()
    /// The requests whose agent took the answer, 0.3 s after he gave it: its glyph jumps and its hand is out.
    private var took: Set<Int> { settling.took }
    /// A request leaves by his answer: the one that comes to hand rises 8 points into its place, and the mark of
    /// "Nothing needs you" draws itself when it was the last one.
    private var leaves: Bool { settling.rises }
    /// **Each key request's save on this page** (`KeySaveCard`; the owner, 20 November 2026: "Yes, both" to Needs you
    /// without words after a saved key): while it runs and while its check draws, its request stays in the lane and at
    /// hand (`held`), as an answer that settles does; a step that failed keeps it there with the form's rows.
    @State private var keySaves: [Int: KeySaveCard] = [:]
    /// **The heights that place the badge of his held answer** (`NeedStageLayout`), which only the badge reads
    /// (`NeedsAnswerBadge`): a resize of the window and the growth of an answer box draw the badge, never the page.
    @State private var stageLayout = NeedStageLayout()
    /// The lane's rows and the tasks of the page, once for each reading (`NeedsBoardRows`).
    @State private var rowsCache = NeedsBoardRows()
    /// The task's card that has the keyboard's focus: Return is that card's, and opens its task.
    @FocusState private var focusedTask: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Between the lane and the request at hand, as between two lanes of the Tasks board.
    private static let spacing: CGFloat = 24
    /// The narrowest lane, and the least room of the request at hand: in a column under their sum the page scrolls
    /// sideways, as the Tasks board does.
    private static let laneWidth: CGFloat = 200, stageWidth: CGFloat = 320
    /// Where the glyph of the request at hand stands under the page's title: 28 points under the top of the lane's
    /// first card.
    fileprivate static let stepTop: CGFloat = FormMetrics.headingRow + FleetSpace.inside + 28

    var body: some View {
        let state = store.state
        let held = settling.union(keySaves.filter(\.value.holds).keys)
        let now = state?.time ?? Date().timeIntervalSince1970
        let needs = rowsCache.rows(store: store, state: state, endedLimit: showsEnded ? endedLimit + held.count : 0, now: now)
        let candidates = AnswerHolds.shared.pendingNeedIDs(in: store).union(sent.keys).union(confirmed.keys)
            .union(store.outboxRequests.compactMap(\.needID))      // each lane's answer (R23)
        let onWay = Dictionary(uniqueKeysWithValues: candidates.compactMap { id in
            needs.row(id).flatMap { onItsWay($0) }.map { (id, $0) }
        })
        let laterPending = AnswerHolds.shared.laterPending(in: store)
        let lane = BoardNeedLane(rows: needs, sent: Set(onWay.keys), held: held, laterPending: laterPending, now: now)
        let open = lane.open
        let hand = store.selectedNeed.flatMap { needs.replacement(of: $0, open: open) }
            ?? NeedsLane.atHand(chosen: store.selectedNeed, order: order, open: open)
        let atHand = hand.flatMap(needs.row)
        let ended = endedAtHand.flatMap { id in open.contains(id) ? nil : needs.row(id) }
        let snoozed = laterAtHand.flatMap { id in lane.later.contains(id) ? needs.row(id) : nil }
        let shown = ended ?? snoozed ?? atHand
        let facts = state.map { rowsCache.facts(of: needs, state: $0) }
        let taskReading = facts?.reading
        let tasks = facts?.tasks ?? []
        let waits = facts?.waits ?? [:]
        let activeAtHand = ended == nil && snoozed == nil ? atHand?.id : nil
        let stageOnWay = shown.flatMap { onWay[$0.id] }
        let stageWaits = shown.flatMap { waits[$0.id] } ?? []
        let outboxIDs = store.outboxRequests.map(\.requestID)
        let refusedNeeds = Set(store.outboxRequests.filter { $0.refusal != nil }.compactMap(\.needID))
        let hubKey = "\(store.hub.absoluteString) \(state?.db ?? "")"
        let page = FleetPage("Needs you", fills: true) {
            GeometryReader { proxy in
                columns(size: proxy.size, lane: lane, needs: needs, tasks: tasks,
                        atHand: activeAtHand, taskReading: taskReading, waits: waits, owner: facts?.owner ?? [:],
                        shown: shown, onItsWay: stageOnWay, stageWaits: stageWaits, now: now)
            }
        }
        .onChange(of: open, initial: true) { _, lane in settle(lane, needs: needs) }
        // (every answer of the Outbox, each in its item's own lane, and each lane's own receipt: R23)
        .onChange(of: outboxIDs, initial: true) { _, _ in syncSent() }
        .onChange(of: store.lastReceipt?.request_id, initial: true) { _, _ in syncConfirmed() }
        // The hub refused his answer: the request is his again, and it comes back to hand, where the line of the
        // write that did not go names it. Its card came back into the lane, and the next request stayed at hand.
        .onChange(of: refusedNeeds) { before, now in handleRefused(now.subtracting(before), open: open, needs: needs) }
        // **His Undo** (the badge's, or Edit › Undo): the request is his again, and it comes to hand (the Undo chose it)
        // with none of the marks of its leave (`AnswerHolds.undone`). The request that ended at hand gives its place
        // only to an answer held here: an Undo in a card's own window or a chat leaves the page as it is.
        .onChange(of: AnswerHolds.shared.undone) { _, undone in handleUndone(undone) }
        return page
            // Another hub, or another generation of this one: its requests have their own numbers, and nothing that the
            // page kept by a number is theirs.
            .onChange(of: hubKey) { _, _ in resetForHub() }
            // The choice is the page's while it shows. The next visit starts at the lane's first request, unless
            // something chose one for it; a choice of an earlier visit would count as such a choice. The page's clocks end
            // with it, and what they would have ended ends now.
            .onDisappear { endVisit() }
            // An answer that the reading has is on its way no more, and what he left open in that request goes with it.
            .onChange(of: needs.index.open) { _, waiting in pruneOpen(waiting) }
            // A request that something else chose (a task's orange line on the Tasks board, a notification) comes to hand;
            // one that a new item replaced gives its place to that item, as in `settle`; one that ended shows with its
            // answer, as the end of its chain when it was replaced (`NeedsLane.chainEnd`).
            .onChange(of: store.selectedNeed) { _, asked in handleSelected(asked, open: open, needs: needs, lane: lane) }
            .background {
                PageKeys { keys($0, open: open, hand: atHand?.id, step: (snoozed ?? atHand)?.id, shows: ended == nil) }
            }
            .accessibilityIdentifier("needs-board")
    }

    private func syncSent() {
        for pending in store.outboxRequests where pending.refusal == nil {
            if let need = pending.needID { sent[need] = pending }
        }
    }

    private func syncConfirmed() {
        for (need, request) in sent where store.lastReceipt(in: .need(need))?.matches(request) == true {
            confirmed[need] = request
        }
    }

    private func handleRefused(_ refused: Set<Int>, open: [Int], needs: BoardNeedRows) {
        for need in refused {
            sent[need] = nil
            confirmed[need] = nil
            settling.drop(need)
            // The request waits again: it comes to hand. It ended meanwhile (he answered it on his phone too): it
            // shows with its answer, and the request at hand keeps its place in the lane.
            if open.contains(need) {
                endedAtHand = nil
                laterAtHand = nil
                choose(need)
            } else if needs.row(need) != nil {
                endedAtHand = need
                laterAtHand = nil
            }
        }
    }

    private func handleUndone(_ undone: AnswerHolds.Undone?) {
        guard let undone else { return }
        settling.drop(undone.need)
        if undone.place == .page(Destination.needs.page) {
            endedAtHand = nil
            if laterAtHand != undone.need { laterAtHand = nil }
        }
    }

    private func resetForHub() {
        sent = [:]; confirmed = [:]; memory = [:]; order = []; endedAtHand = nil; laterAtHand = nil
        laterMenuFor = nil; showsLater = false; showsEnded = false; writes = false
        clocks.cancelAll(); settling.reset(); keySaves = [:]; stageLayout.reset()
    }

    private func endVisit() {
        store.selectedNeed = nil
        clocks.cancelAll()
        settling.reset()
        for need in keySaves.keys { keySaves[need]?.settle() }
    }

    private func pruneOpen(_ waiting: [Int]) {
        let openSet = Set(waiting)
        sent = sent.filter { openSet.contains($0.key) }
        confirmed = confirmed.filter { openSet.contains($0.key) }
        memory = memory.filter { openSet.contains($0.key) }
        settling.keepTook(open: openSet)
    }

    private func handleSelected(_ asked: Int?, open: [Int], needs: BoardNeedRows, lane: BoardNeedLane) {
        guard asked != settled else { return }
        writes = false
        // A request set aside that is chosen from outside the page (the Undo of his answer to it, a task's line
        // that names it) stands in view as one set aside, with its keys; the lane keeps its request at hand. Any
        // other choice takes the stage from a request set aside (review of 3 December 2026).
        if let asked, lane.later.contains(asked) {
            endedAtHand = nil
            laterAtHand = asked
            choose(settled)
            return
        }
        laterAtHand = nil
        let renewed = asked.flatMap { needs.replacement(of: $0, open: open) }
        endedAtHand = renewed != nil ? nil : asked.flatMap { id in
            !open.contains(id) && needs.row(id) != nil ? needs.chainEnd(of: id) ?? id : nil
        }
        choose(renewed ?? NeedsLane.atHand(chosen: asked, order: order, open: open))
    }

    private func columns(size: CGSize, lane: BoardNeedLane, needs: BoardNeedRows, tasks: [FleetTask],
                         atHand: Int?, taskReading: HubState?, waits: [Int: [String]], owner: [Int: OwnerWait],
                         shown: OwnerNeed?, onItsWay: PendingRequest?, stageWaits: [String],
                         now: Double) -> some View {
        // The lane takes a third of the column, less the room between three lanes: the width of a lane of the
        // Tasks board in a window of this column's width.
        let fits = size.width >= Self.laneWidth + Self.spacing + Self.stageWidth
        let width = fits ? max(Self.laneWidth, ((size.width - 2 * Self.spacing) / 3).rounded(.down)) : Self.laneWidth
        let stageWidth = fits ? size.width - width - Self.spacing : Self.stageWidth
        // **One structure at every width**: a column too narrow for both scrolls sideways, and a wider one
        // only stops that scroll. With a branch for each, a drag of the window's edge across the line made the
        // page again, and a key that he was typing went with it.
        return ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: Self.spacing) {
                cards(lane, needs: needs, tasks: tasks, atHand: atHand,
                      state: taskReading, waits: waits, owner: owner, now: now)
                    .frame(width: width)
                stage(shown, onItsWay: onItsWay, waits: stageWaits,
                      now: now, empty: tasks.isEmpty)
                    .frame(width: stageWidth)
            }
            .frame(height: size.height)
            // The stop of the sideways scroll is the outer scroll's alone, said outright: where the system hands
            // it down to the scrolls under it, the lane and the request at hand, which scroll by themselves,
            // would stand still with it (review of 11 November 2026). On macOS 27 a scroll gives its content
            // its own value, measured that day; the app also runs on macOS 15.
            .scrollDisabled(false)
        }.scrollDisabled(fits)
    }

    /// His answer to `need` on its way: an answer that waits with Undo (`AnswerHolds`), as the store says it
    /// (`WordsOnTheirWay`), else the one that the hub confirmed, on this hub and generation, while the reading still has
    /// the request open. A held answer leaves the page as one on its way does, and its Undo is the badge's.
    private func onItsWay(_ need: OwnerNeed) -> PendingRequest? {
        if let held = AnswerHolds.shared.held(need, in: store) { return held.shown }
        if let request = store.answerOnItsWay(to: need, kept: sent[need.id]) { return request }
        // the wait ended and its press runs: on its way already (`AnswerHolds.leaving`)
        if let leaving = AnswerHolds.shared.leaving(need, in: store) { return leaving.shown }
        guard need.isOpen, let request = confirmed[need.id], request.hub == store.hub,
              request.database == store.state?.db else { return nil }
        return request
    }

    /// Writes the page's choice to the store, and keeps it, so that the store's change is known as the page's own.
    private func choose(_ need: Int?) {
        settled = need
        if store.selectedNeed != need { store.selectedNeed = need }
    }

    /// **The lane changed: the request at hand is one that waits** (`NeedsLane.atHand`).
    /// - His answer took the request at hand out of the lane: the one that stood under it comes to hand.
    /// - **A new item replaced the request at hand** (the manager raised it again): the new item comes to hand
    ///   (`NeedsLane.replacement`); when it ended too, it is the request that ended (`NeedsLane.chainEnd`). The hub's
    ///   words on the old one ("Replaced by ...") show nowhere.
    /// - **The request at hand ended in another way** (the manager took it back, or he answered it on his phone): **it
    ///   stays at hand, with its answer**, and nothing comes into its place under his pointer and his keys. He goes on
    ///   with a click on a card or with Down. A request for a key is the one exception: its own form answers it here,
    ///   with no saved request to tell it by, so the next request comes. Its save here holds it at hand while the ring
    ///   turns and its check draws (`keySaves`), and then it leaves as an answer that settles does.
    private func settle(_ lane: [Int], needs: BoardNeedRows) {
        let chosen = store.selectedNeed
        let renewed = chosen.flatMap { needs.replacement(of: $0, open: lane) }
        // the request that ended: the one he chose, or the end of its chain when a new item replaced it
        let end = chosen.flatMap { needs.chainEnd(of: $0) ?? $0 }
        let next = renewed ?? NeedsLane.atHand(chosen: chosen, order: order, open: lane)
        if renewed != nil {
            // The new item is the request at hand now: the old one is no request that ended in another way.
        } else if let chosen, order.isEmpty, !lane.contains(chosen), needs.row(chosen) != nil {
            // The page opens on a request that something chose for it and that ended: a notification that he
            // clicks after he answered on his phone. (The page's own choice goes when the page goes.)
            endedAtHand = end
            laterAtHand = nil
        } else if let chosen, order.contains(chosen), !lane.contains(chosen) {
            // His answer here sent it away, and the reading can have that answer already: it is no request that
            // ended in another way.
            if !settling.sentHere(chosen), let left = end.flatMap({ needs.row($0) }), !left.isOpen, !left.asksForSecret {
                endedAtHand = end
                laterAtHand = nil
            } else {
                // VoiceOver's focus was on what he pressed, which left: it hears his answer that the app holds (the
                // badge says it) and what stands there now, in one announcement.
                let heard = [heldAnswer(chosen, in: needs), next.flatMap { id in needs.row(id)?.shownTitle }]
                    .compactMap { $0 }
                if !heard.isEmpty { AccessibilityNotification.Announcement(heard.joined(separator: "\n")).post() }
            }
        }
        order = lane
        choose(next)
        // what his answer here sent away has left the lane, and this change read it (`settle`'s one use of it)
        settling.forgetSent(outside: Set(lane))
    }

    /// "Answered: <words>" of his answer to `id` that the app holds (`AnswerHolds`), as the badge says it
    /// (`AnswerBadge.Look`); nil for none.
    private func heldAnswer(_ id: Int, in needs: BoardNeedRows) -> String? {
        guard let need = needs.row(id), let held = AnswerHolds.shared.held(need, in: store) else {
            return nil
        }
        return held.look.announced
    }

    /// A click on a request's card puts it at hand.
    private func pick(_ need: Int) {
        endedAtHand = nil
        laterAtHand = nil
        writes = false
        choose(need)
    }

    /// **His answer to `need` goes: the request stays at hand for a moment, and then leaves** (`settling`).
    /// - At once: the answer stands where he gave it (`NeedAnswered`): an option that he pressed with a check that
    ///   draws itself, and words that he wrote with no check.
    /// - After 0.3 s: the agent took it (`took`).
    /// - After 0.78 s: the request leaves the lane, as it did in the frame of the answer before, and the next one comes.
    /// **An answer that waits for the hub shows no answer yet, so nothing settles** (review of 11 November 2026): a
    /// press while the hub cannot take a write starts no moment, and its request leaves when the answer goes. An
    /// answer that is not on its way after 0.3 s (a door call waits for its signature) gets no jump, and one that is
    /// not on its way when the moment ends is not his answer yet: the request is as it was.
    /// Each step asks for its own moment (`SettlingAnswers`): an Undo, a refusal, a key or a newer answer of the same
    /// request meanwhile leaves it nothing to change, and a cancelled clock (another hub, the page's leave) ends there.
    private func hold(_ need: Int) {
        guard !reduceMotion, store.canWrite else { return }
        let mark = settling.begin(need)
        clocks.run(.moment(need)) {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            if went(need) { settling.took(need, mark: mark) }
            do { try await Task.sleep(for: .milliseconds(480)) } catch { return }
            settling.endMoment(need, mark: mark, went: went(need))
            // The rise and the drawn mark are for the request that comes now, not for a click on a card after it.
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            settling.rested(mark)
        }
    }

    /// **The form of a key request at hand told its look** (`KeySaveLook`): the place of its answers goes to the ring and
    /// opens again in one short motion. Once every step is done the check draws itself, the request settles as an answer
    /// does (`hold`: the agent's glyph jumps and the hand goes out), and it leaves once the check is at rest.
    private func tookKey(_ look: KeySaveLook?, need: Int) {
        var card = keySaves[need] ?? KeySaveCard()
        guard card.take(look) else { return }
        withAnimation(reduceMotion ? nil : FleetMotion.keySave) { keySaves[need] = card }
        guard look == .saved else { return }
        // VoiceOver's focus was on Save, which went with the form: it hears the check's word
        AccessibilityNotification.Announcement(String(l10n: "Saved")).post()
        hold(need)
        clocks.run(.keyAtRest(need)) {
            do { try await Task.sleep(for: Self.keyAtRest) } catch { return }
            keySaves[need]?.settle()
        }
    }

    /// **The key save rests once its check is at rest** (`KeySaveMark.settles`, 0.67 s) **and the moment of an answer
    /// that settles has ended** (`hold`, 0.78 s): the request leaves with the check that drew itself, and never shows
    /// the same check a second time in that moment.
    private static let keyAtRest: Duration = .milliseconds(800)

    /// The form's end: Done after a step that failed or left words for him (the request is as it was, and leaves once
    /// it has its answer); a decline and his words end no save.
    private func endKey(_ need: Int) {
        withAnimation(reduceMotion ? nil : FleetMotion.keySave) { keySaves[need]?.end() }
    }

    /// His answer to `need` is on its way, or the reading has it, or his key save here has it: a save is `.saved` only
    /// once the hub took the request's answer, also while the reading that brings it is still on its way.
    private func went(_ need: Int) -> Bool {
        sent[need] != nil || confirmed[need] != nil || store.state?.needs.first { $0.id == need }?.isOpen == false
            || keySaves[need]?.look == .saved
    }

    /// **The page's keys** (`PageKeys`: while no field has the cursor and no menu is open): Up and Down move through
    /// the lane, and every other key is the answer box's of the request that the stage shows (`step`: one picked from
    /// "N later", else the request at hand; `StepKeys`). Return on a task's card that has the keyboard's focus is that
    /// card's.
    private func keys(_ event: NSEvent, open: [Int], hand: Int?, step: Int?, shows: Bool) -> Bool {
        if move(event, open: open, hand: hand, setAside: step != nil && step != hand) { return true }
        if focusedTask != nil, event.keyCode == 36 || event.keyCode == 76 { return false }
        // A request that ended stands in view: the request at hand, which does not show, takes no key. A request set
        // aside that stands in view takes the keys, and the request at hand, which does not show, none: `L` opens the
        // clock's menu of the card that he sees (review of 3 December 2026).
        guard shows, let step else { return false }
        if !event.modifierFlags.contains(.shift),
           event.charactersIgnoringModifiers?.lowercased() == "l",
           store.state?.ui_features?.contains(NeedLater.feature) == true {
            laterMenuFor = step
            return true
        }
        // **A key while his answer settles ends that moment** (review of 11 November 2026): the next request comes
        // at once, and the key is not one of the request that he answered, whose box still fades.
        if settling.remove(step) != nil { return true }
        return stepKeys.take(event, for: step)
    }

    /// Up and Down move through the lane. From a request that ended, the first press goes back to the request at hand.
    /// `setAside`: a request picked from "N later" stands in view.
    private func move(_ event: NSEvent, open: [Int], hand: Int?, setAside: Bool) -> Bool {
        guard !event.modifierFlags.contains(.shift) else { return false }
        let by: Int
        switch event.specialKey {
        case .downArrow?: by = 1
        case .upArrow?: by = -1
        default: return false
        }
        guard !open.isEmpty else { return false }
        writes = false
        if endedAtHand != nil { endedAtHand = nil; return true }
        // A request set aside stands in view: Up or Down gives the stage back to the request at hand, as from one that
        // ended. One picked from "N later" that left it (his answer, its time) keeps the value, which brings it back
        // with the Undo of his answer: the value goes, and the same press moves the lane (review of 3 December 2026).
        if laterAtHand != nil {
            laterAtHand = nil
            if setAside { return true }
        }
        // From the request at hand in the lane: the store's choice can be a request that the lane has no more.
        let at = hand.flatMap(open.firstIndex(of:)) ?? 0
        choose(open[min(max(at + by, 0), open.count - 1)])
        return true
    }

    // MARK: the lane

    /// The lane: its heading with its count, the cards of the requests that wait, the cards of the tasks that only he
    /// can move, and the row that opens the requests that ended. It scrolls by itself, as a lane of the Tasks board.
    private func cards(_ lane: BoardNeedLane, needs: BoardNeedRows, tasks: [FleetTask], atHand: Int?,
                       state: HubState?, waits: [Int: [String]], owner: [Int: OwnerWait], now: Double) -> some View {
        VStack(alignment: .leading, spacing: FleetSpace.inside) {
            // The heading of a lane of the Tasks board (`ActivityBoard.lane`): 2 points in, in the 28-point heading row.
            HStack(spacing: 6) {
                Text(String(localized: "Open (a lane)", defaultValue: "Open", bundle: Localized.bundle, locale: Localized.digits)).font(FormMetrics.heading).foregroundStyle(FleetStyle.text)
                Text("\(lane.open.count + tasks.count)").font(FormMetrics.detail).monospacedDigit().foregroundStyle(FleetStyle.muted)
                    .rolls(lane.open.count + tasks.count)
            }.frame(minHeight: FormMetrics.headingRow).padding(.leading, 2)
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        // **Each row of the lane has a key of its own kind** (`LaneKey`): a request's card, a task's card
                        // and a request's row all have a number as their id, and the lane keeps a row's view by its
                        // key. With the numbers alone, a request that he answered while its list was open kept its
                        // card where its row came to stand.
                        ForEach(lane.open, id: \.needCardKey) { id in
                            VisibleNeed(rows: needs, id: id) { need in
                                NeedCard(need: need, selected: need.id == atHand, waits: waits[need.id] ?? [],
                                         took: took.contains(need.id), now: now) { pick(need.id) }
                                    .transition(.opacity)
                            }
                        }
                        // A task that only he can move, as its card of the Tasks board: its orange words say what it
                        // waits for, and a click opens the task.
                        ForEach(tasks, id: \.cardKey) { task in
                            let words = owner[task.id]?.words
                            ActivityCard(title: task.title, identifier: "activity-task-\(task.id)",
                                         requestIdentifier: "activity-request-\(task.id)", owner: task.owner, ownerLine: words,
                                         why: nil, words: words ?? task.stateWord(in: state), openRequest: nil) {
                                store.show(.task(task.id))
                            }.opensTask(task.id, store: store).focused($focusedTask, equals: task.id)
                        }
                        if !lane.later.isEmpty { laterRows(lane, needs: needs, waits: waits, now: now) }
                        if lane.endedCount > 0 { endedRows(lane, needs: needs, now: now) }
                    }
                    .padding(.bottom, FleetSpace.bottom)
                    // A card that leaves fades, and the cards under it move up to its place.
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: lane.open)
                }
                // The card of the request at hand is in view: when the page opens on a request that something chose, and
                // when a key moves it.
                .onChange(of: atHand, initial: true) { _, id in if let id { reader.scrollTo(LaneKey.card(id)) } }
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("needs-lane")
    }

    /// **Open requests set aside for later, behind one row** (`need_later`, API 1.428): shows wake time and orange hand
    /// when a task waits on the card; clicking a row opens it at hand to answer it or to choose a new time.
    @ViewBuilder private func laterRows(_ lane: BoardNeedLane, needs: BoardNeedRows, waits: [Int: [String]],
                                        now: Double) -> some View {
        Button {
            showsLater.toggle()
            if !showsLater { laterAtHand = nil }
        } label: {
            HStack(spacing: 6) {
                Text("\(lane.later.count) later").rolls(lane.later.count)
                Image(systemName: "chevron.right").font(IconMetrics.symbol(9, weight: .semibold))
                    .rotationEffect(.degrees(showsLater ? 90 : 0))
                Spacer(minLength: 0)
            }
            .font(FormMetrics.text).foregroundStyle(FleetStyle.muted)
            .padding(.horizontal, EndedRow.inset).frame(minHeight: EndedRow.height).contentShape(Rectangle())
        }
        .buttonStyle(FleetRowButtonStyle())
        .accessibilityValue(showsLater ? String(localized: "Open (a state)", defaultValue: "Open", bundle: Localized.bundle, locale: Localized.digits) : String(l10n: "Closed"))
        .accessibilityIdentifier("needs-later-more")
        if showsLater {
            let pending = AnswerHolds.shared.laterPending(in: store)
            ForEach(lane.later, id: \.needLaterKey) { id in
                VisibleNeed(rows: needs, id: id) { need in
                    let until = pending[id] ?? need.later_until
                    let waiting = waits[id] ?? []
                    Button {
                        endedAtHand = nil
                        laterAtHand = id
                    } label: {
                        HStack(spacing: 8) {
                            AgentGlyph(name: need.by, size: GlyphSize.inline).environment(\.glyphDots, false)
                            Text(need.shownTitle).font(FormMetrics.text).foregroundStyle(FleetStyle.text)
                                .lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 6)
                            if !waiting.isEmpty {
                                Image(systemName: stopsWork).font(IconMetrics.symbol(10, weight: .medium))
                                    .foregroundStyle(.orange).help(NeedsLane.waitWords(waiting))
                            }
                            if let until {
                                Text(NeedLater.shortTime(until, now: now)).font(FormMetrics.detail)
                                    .foregroundStyle(FleetStyle.muted).fixedSize()
                            }
                        }
                        .padding(.horizontal, EndedRow.inset).frame(minHeight: EndedRow.height)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(FleetRowButtonStyle())
                    .background {
                        if laterAtHand == id {
                            RoundedRectangle(cornerRadius: FormMetrics.inner).fill(Color.white.opacity(0.06))
                                .padding(.horizontal, 6).padding(.vertical, 3)
                        }
                    }
                    .accessibilityIdentifier("needs-later-\(id)")
                }
            }
        }
    }

    /// **The requests that ended, behind one row** that counts them, by day, as the tasks behind "110 more" on the
    /// Tasks board: a row is the request's title with its agent's glyph, and a click shows the request with its answer.
    @ViewBuilder private func endedRows(_ lane: BoardNeedLane, needs: BoardNeedRows, now: Double) -> some View {
        Button {
            showsEnded.toggle()
            if !showsEnded { endedAtHand = nil; endedLimit = 48 }
        } label: {
            HStack(spacing: 6) {
                Text("\(lane.endedCount) answered").rolls(lane.endedCount)
                Image(systemName: "chevron.right").font(IconMetrics.symbol(9, weight: .semibold))
                    .rotationEffect(.degrees(showsEnded ? 90 : 0))
                Spacer(minLength: 0)
            }
            .font(FormMetrics.text).foregroundStyle(FleetStyle.muted)
            .padding(.horizontal, EndedRow.inset).frame(minHeight: EndedRow.height).contentShape(Rectangle())
        }
        .buttonStyle(FleetRowButtonStyle())
        .accessibilityValue(showsEnded ? String(localized: "Open (a state)", defaultValue: "Open", bundle: Localized.bundle, locale: Localized.digits) : String(l10n: "Closed")).accessibilityIdentifier("needs-ended-more")
        if showsEnded {
            ForEach(lane.days, id: \.key) { day in
                Text(ActivityBoard.dayWords(day.start, now: now)).font(FormMetrics.detailTitle).foregroundStyle(FleetStyle.muted)
                    .padding(.leading, EndedRow.inset).frame(minHeight: FormMetrics.headingRow, alignment: .bottomLeading)
                    .accessibilityAddTraits(.isHeader)
                ForEach(day.ids, id: \.needEndedKey) { id in
                    VisibleNeed(rows: needs, id: id) { need in
                        EndedRow(title: need.shownTitle, owner: need.by, selected: endedAtHand == id) {
                            endedAtHand = id
                            laterAtHand = nil
                        }
                            .accessibilityIdentifier("needs-ended-\(id)")
                            .onAppear { if id == lane.loadAfter { endedLimit += 48 } }
                    }
                }
            }
        }
    }

    // MARK: the request at hand

    private static let rise = AnyTransition.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)),
                                                       removal: .opacity.combined(with: .offset(y: -8)))

    /// The request at hand, beside the lane: it scrolls by itself when it is higher than the window, and a request
    /// that takes its place fades in where it stood. `empty`: the lane has no card at all, so the page says so.
    private func stage(_ need: OwnerNeed?, onItsWay: PendingRequest?, waits: [String], now: Double, empty: Bool) -> some View {
        ZStack(alignment: .top) {
            if let need {
                ScrollView {
                    NeedStep(store: store, need: need, onItsWay: onItsWay, waits: waits, now: now,
                             memory: Binding(get: { memory[need.id] ?? StepMemory() }, set: { memory[need.id] = $0 }),
                             keys: stepKeys, takesCursor: writes,
                             settles: settling.contains(need.id) && (onItsWay != nil || !need.isOpen),
                             took: took.contains(need.id), keySave: keySaves[need.id] ?? KeySaveCard(),
                             laterMenuOpen: NeedLaterButton.opens($laterMenuFor, need: need.id),
                             keyLook: { tookKey($0, need: need.id) }, keyDone: { endKey(need.id) }) { typed in
                        writes = typed
                        hold(need.id)
                    }
                        // the badge of his held answer stays where it came while his answer settles here (`hold`), and
                        // then goes to the end of the next request (`answerBadge`)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if !settling.contains(need.id) { stageLayout.step(need.id, height) }
                        }
                        .padding(.top, Self.stepTop).padding(.bottom, 56).frame(maxWidth: .infinity)
                }
                // A request that his answer sent away goes 8 points up as it fades, and the next one comes from 8
                // points under its place. A click on a card and the arrows only fade, as before.
                .id(need.id).transition(leaves ? Self.rise : .opacity)
            } else if empty {
                // The page's own words for a day with no request, where a request stands; not beside a task's card,
                // which needs him too. **Its mark draws itself when his answer sent the last request away.**
                FormEmpty("Nothing needs you", symbol: "checkmark.circle", draws: leaves)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stageLayout.empty($0) }
                    .padding(.top, Self.stepTop)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .top) { NeedsAnswerBadge(store: store, layout: stageLayout, need: need, empty: empty) }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stageLayout.stage($0) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: need?.id)
    }

    /// From the end of the request at hand to the badge of his held answer, and the least room under the badge.
    fileprivate static let badgeGap: CGFloat = 20, badgeFoot: CGFloat = 24
    /// The badge's own height: one line of the detail's words in the hover tag's room (`AnswerBadgeCapsule`).
    fileprivate static let badgeHeight: CGFloat = 28
}

/// **The heights that place the badge of his held answer under the request at hand** (`NeedsAnswerBadge`): the height
/// of each request at hand, of the page's words for a day with no request, and of the request at hand's whole room, and
/// the last height that the page measured of what stands at hand, with which the badge keeps its place for the frame in
/// which the next request is at hand and not measured yet, and then moves (two reviews: it went out and came in). The
/// page measures them and only the badge reads them: they were the page's own state, so each step of a resize of the
/// window and each line that an answer box grew drew the whole page again, its lane and its reads with it.
@MainActor @Observable private final class NeedStageLayout {
    private(set) var stepHeights: [Int: CGFloat] = [:]
    private(set) var emptyHeight: CGFloat?
    private(set) var stageHeight: CGFloat = 0
    private(set) var lastHeight: CGFloat?

    func step(_ need: Int, _ height: CGFloat) {
        if stepHeights[need] != height { stepHeights[need] = height }
        if lastHeight != height { lastHeight = height }
    }

    func empty(_ height: CGFloat) {
        if emptyHeight != height { emptyHeight = height }
        if lastHeight != height { lastHeight = height }
    }

    func stage(_ height: CGFloat) { if stageHeight != height { stageHeight = height } }

    /// Another hub, or another generation of this one: no request's height is theirs.
    func reset() { stepHeights = [:]; lastHeight = nil }
}

/// The badge of his held answer under the request at hand, in a view of its own that reads the heights that place it
/// (`NeedStageLayout`), so a change of one draws the badge alone.
private struct NeedsAnswerBadge: View {
    let store: FleetStore
    let layout: NeedStageLayout
    let need: OwnerNeed?
    let empty: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// **The badge of his held answer stands under the request at hand** (the owner, 26 November 2026, of the badge at
    /// the foot of the sidebar: "it is very far from where I clicked, it should be somewhere in the same area where I
    /// just clicked the card"): 20 points under the end of the request that stands where he answered, in the middle of
    /// its column, as wide as its words and at most as wide as the request (`AnswerBadgeCapsule`, its look, words, motion
    /// and VoiceOver as `AnswerBadge`). It comes in the frame of his press, under the place of the options that he
    /// pressed, stays there while his answer settles, and goes with the next request to that request's end, over 0.2 s;
    /// under the words of a day with no request when it was the last one, and at the top of the column when nothing
    /// stands there. **A request higher than the column keeps it at the column's foot**, over the room under its last
    /// row. Only an answer given on this page: one given in a chat stands at its
    /// card, and on this page at the foot of the sidebar (`AnswerBadge.inSidebar`). Its Undo brings the request back at
    /// hand (`AnswerBadge.undo`).
    var body: some View {
        let holds = AnswerHolds.shared
        // what stands at hand, else the last height measured: the next request has its height only after its first
        // layout, and the badge stays in the view meanwhile, so that it moves and does not go out and come in again
        let measured: CGFloat? = if let need { layout.stepHeights[need.id] } else if empty { layout.emptyHeight } else { 0 }
        if let shown = holds.onAnyPage(in: store), holds.pageOf(shown.need) == Destination.needs.page,
           let content = measured ?? layout.lastHeight {
            let end = NeedsBoard.stepTop + content + NeedsBoard.badgeGap
            let top = max(min(end, layout.stageHeight - NeedsBoard.badgeHeight - NeedsBoard.badgeFoot), NeedsBoard.stepTop)
            AnswerBadgeCapsule(look: shown.held.look, title: shown.need.shownTitle) {
                AnswerBadge.undo(shown.need, store: store)
            }
            .animation(reduceMotion ? nil : FleetMotion.badgeWords, value: shown.held.look)
            .frame(maxWidth: SetupMetrics.cardsWidth)
            .padding(.horizontal, 16)
            .padding(.top, top)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: top)
            .transition(reduceMotion ? .identity : .answerBadge)
        }
    }
}

/// **What he left open in one request, while the page shows**: Details. It was the step's own, so a look at another
/// request and back closed Details.
struct StepMemory: Equatable {
    /// Details, or the whole of a long reason, shows.
    var expanded = false
}

/// **The answers that settle on Needs you, as one closed value** (`NeedsBoard.hold`): for each request that he answered
/// here a moment ago, where its moment stands, and the one rise of the request that comes to hand. It took four values
/// that each clock changed in step (the moments, the agent's take, his own leaves and a count of the clocks), and a
/// clock of an earlier answer could end the moment of a newer one of the same request, after an Undo.
///
/// - nothing → `settling(took: false)` by `begin`, which gives the moment its mark; the rise is that moment's.
/// - `settling(took: false)` → `settling(took: true)` at 0.3 s, when his answer went (`took`).
/// - `settling` → `sent` when the moment ends with his answer gone (`endMoment`), or at once by a key (`remove`); →
///   nothing when it ends with no answer of his on its way, by Undo and by a refusal (`drop`).
/// - `sent` → nothing once the lane no longer has it (`forgetSent`): only the lane's change that it left reads it.
/// - every moment → nothing by `reset` (another hub, the page's leave); its clock's later steps find no moment of theirs.
///
/// A clock's step names its moment's mark, so it changes only that moment.
struct SettlingAnswers: Equatable {
    /// One request's place after his answer here.
    enum Leave: Equatable {
        /// His answer stands at hand with its check drawing; `took`: the agent took it, so its glyph jumped and its
        /// hand is out.
        case settling(took: Bool)
        /// The moment ended and his answer here sent the request away: it is no request that ended in another way
        /// (`NeedsBoard.settle`), also when the reading has its answer before its moment ends.
        case sent(took: Bool)

        var took: Bool {
            switch self {
            case .settling(let took), .sent(let took): took
            }
        }
    }

    private struct Moment: Equatable {
        var leave: Leave
        let mark: Int
    }

    private var moments: [Int: Moment] = [:]
    /// The mark of the moment whose rise runs: the request that comes to hand rises into its place, and the mark of
    /// "Nothing needs you" draws itself. Nil: no rise.
    private var rising: Int?
    /// The last mark given: it only grows, also through a reset, so no older clock names a newer moment.
    private var marks = 0

    /// Its answer settles now: the request stays in the lane and at hand.
    func contains(_ need: Int) -> Bool {
        if case .settling? = moments[need]?.leave { true } else { false }
    }

    /// The requests whose answer settles now, with `others`.
    func union<S: Sequence>(_ others: S) -> Set<Int> where S.Element == Int {
        Set(moments.keys.filter { contains($0) }).union(others)
    }

    /// The requests whose agent took his answer, while they are open or settle.
    var took: Set<Int> { Set(moments.filter(\.value.leave.took).keys) }

    /// His answer here sent `need` away (or settles now).
    func sentHere(_ need: Int) -> Bool { moments[need] != nil }

    /// A rise runs.
    var rises: Bool { rising != nil }

    /// His answer to `need` begins to settle: its moment's mark, which each step of its clock names.
    mutating func begin(_ need: Int) -> Int {
        marks += 1
        moments[need] = Moment(leave: .settling(took: false), mark: marks)
        rising = marks
        return marks
    }

    /// The agent took the answer of the moment `mark`, while that moment settles.
    mutating func took(_ need: Int, mark: Int) {
        guard let moment = moments[need], moment.mark == mark, case .settling = moment.leave else { return }
        moments[need]?.leave = .settling(took: true)
    }

    /// The moment `mark` ends: the request was sent away by his answer, or it is as it was (`went`: his answer is on its
    /// way, or the reading has it).
    mutating func endMoment(_ need: Int, mark: Int, went: Bool) {
        guard let moment = moments[need], moment.mark == mark else { return }
        moments[need] = went ? Moment(leave: .sent(took: moment.leave.took), mark: mark) : nil
    }

    /// **A key ends the moment of `need` at once**; its clock still ends it as `endMoment` says. The request, when
    /// it settled, as `Set.remove` gives it.
    @discardableResult
    mutating func remove(_ need: Int) -> Int? {
        guard case .settling(let took)? = moments[need]?.leave else { return nil }
        moments[need]?.leave = .sent(took: took)
        return need
    }

    /// Undo or a refusal: the request is his again, with none of the marks of its leave.
    mutating func drop(_ need: Int) { moments[need] = nil }

    /// The rise of the moment `mark` ended, when it is still the last one.
    mutating func rested(_ mark: Int) {
        if rising == mark { rising = nil }
    }

    /// The agent's take shows only on a request that is open or settles.
    mutating func keepTook(open: Set<Int>) {
        for (need, moment) in moments where moment.leave == .sent(took: true) && !open.contains(need) {
            moments[need]?.leave = .sent(took: false)
        }
    }

    /// The requests that his answer sent away and that the lane no longer has.
    mutating func forgetSent(outside lane: Set<Int>) {
        moments = moments.filter { need, moment in
            if case .sent = moment.leave { lane.contains(need) } else { true }
        }
    }

    /// Every moment ends now, and the rise with it.
    mutating func reset() {
        moments = [:]
        rising = nil
    }
}

/// **The clocks of the page's moments** (`NeedsBoard.hold`, `tookKey`): one task for each, by its kind and its request.
/// A new clock of the same kind and request takes the place of the one before it, a clock that ended leaves, and
/// `cancelAll` ends each one: at another hub and at the page's leave.
@MainActor final class PageClocks {
    enum Kind: Hashable {
        /// The moment of an answer that settles.
        case moment(Int)
        /// A key save's check comes to rest.
        case keyAtRest(Int)
    }

    private var tasks: [Kind: (id: UUID, task: Task<Void, Never>)] = [:]

    /// The clocks that run now (a test reads it).
    var running: Int { tasks.count }

    func run(_ kind: Kind, _ body: @escaping @MainActor () async -> Void) {
        tasks[kind]?.task.cancel()
        let id = UUID()
        tasks[kind] = (id, Task { @MainActor [weak self] in
            await body()
            if self?.tasks[kind]?.id == id { self?.tasks[kind] = nil }
        })
    }

    func cancelAll() {
        for (_, clock) in tasks { clock.task.cancel() }
        tasks = [:]
    }
}

/// **The keys of the request at hand, which its answer box gives the page.** The page has one watch on the window's
/// keys (`PageKeys`), and it passes a number, Return or Escape to the box of the request that is at hand, by the
/// request's number. During the fade from one request to the next both boxes stand in the window: with a watch each,
/// the box of the request that he had just answered could take his next keys (review of 11 November 2026).
@MainActor final class StepKeys {
    private var boxes: [Int: (owner: ObjectIdentifier, take: (NSEvent) -> Bool)] = [:]

    func set(_ need: Int, owner: AnyObject, take: @escaping (NSEvent) -> Bool) { boxes[need] = (ObjectIdentifier(owner), take) }

    /// The box of `need` went: its keys go with it, unless a newer box of the same request has them.
    func clear(_ need: Int, owner: AnyObject) {
        if boxes[need]?.owner == ObjectIdentifier(owner) { boxes[need] = nil }
    }

    func take(_ event: NSEvent, for need: Int) -> Bool { boxes[need]?.take(event) ?? false }
}

/// The place where an answer box gives its keys to the page (`StepKeys`): with each change of what the box shows, so
/// that the keys act on the request and the marks as they are now. It draws nothing and takes no click.
struct StepKeysBox: NSViewRepresentable {
    let keys: StepKeys
    let need: Int
    let take: (NSEvent) -> Bool

    /// What the box registered, to take it away when the box goes.
    final class Coordinator {
        var keys: StepKeys?
        var need: Int?
    }

    private final class Quiet: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }
        override var canBecomeKeyView: Bool { false }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { Quiet() }

    func updateNSView(_ view: NSView, context: Context) {
        if let old = context.coordinator.need, old != need { context.coordinator.keys?.clear(old, owner: context.coordinator) }
        context.coordinator.keys = keys
        context.coordinator.need = need
        keys.set(need, owner: context.coordinator, take: take)
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let need = coordinator.need { coordinator.keys?.clear(need, owner: coordinator) }
    }
}

/// The key of one row of the lane: its kind and its number. A request's card, a task's card, a day's heading and a
/// request's row each have a number of their own, and two of them can be the same number.
private enum LaneKey: Hashable {
    case card(Int), task(Int), later(Int), day(Double), ended(Int)
}

private extension Int {
    var needCardKey: LaneKey { .card(self) }
    var needLaterKey: LaneKey { .later(self) }
    var needEndedKey: LaneKey { .ended(self) }
}

private extension FleetTask {
    var cardKey: LaneKey { .task(id) }
}

private extension BoardNeedLane.Day {
    var key: LaneKey { .day(start) }
}

/// **The mark of a request that an agent's work waits for**: an orange raised hand (the owner, 15 November 2026: "use a
/// different icon/image for the stopped agent!", and his pick of the raised hand from three pictures). It was the
/// hourglass, which the Tasks board also gives a usage limit. Orange is what needs him (D-8): here, the answer that
/// stops work. A permission request in a task's thread has the same hand, outline and muted.
private let stopsWork = "hand.raised.fill"

/// **One request that waits, in the lane of Needs you**: its title, and under it the agent that asks, as a task's card
/// on the Tasks board is its title and its agent (the owner, 11 November 2026: "I like simple things! not too much
/// information!"). **When it was raised stands at the top right, clearly visible** (the owner, 15 November 2026: "time
/// should be at the right top, clearly visible", in the words of the request at hand: "18 min ago", from seven days the
/// date). **An orange raised hand at the end of the agent's line where an agent's work waits for the answer**
/// (`HubState.needWaits`, `stopsWork`): a mark only where there is something to tell, with the agent's name behind it
/// on hover. The card of the request at hand is a little lighter.
private struct NeedCard: View {
    let need: OwnerNeed
    /// The request at hand.
    let selected: Bool
    /// The agents whose work waits for its answer.
    let waits: [String]
    /// The agent took his answer a moment ago: the hand is out (`NeedsBoard.took`).
    var took = false
    /// The hub's time, for the words of when it was raised.
    let now: Double
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        let waiting = NeedsLane.waitWords(waits)
        let age = activityAge(need.raised, now: now)
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(need.shownTitle).font(FormMetrics.title).foregroundStyle(FleetStyle.text).lineLimit(2).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // Whole, never cut: the title gives way.
                    Text(age).monospacedDigit().foregroundStyle(FleetStyle.text).lineLimit(1).fixedSize()
                }
                HStack(spacing: 6) {
                    // The glyph with its dot, as everywhere it stands for the agent (D-8 item 2).
                    AgentGlyph(name: need.by, size: GlyphSize.inline,
                               ground: selected ? FleetStyle.bubble : hovered ? FleetStyle.lifted : FleetStyle.surface)
                    Text(need.by.agentLabel).lineLimit(1)
                    Spacer(minLength: 4)
                    if !waits.isEmpty && !took {
                        Image(systemName: stopsWork).font(IconMetrics.symbol(11, weight: .medium)).foregroundStyle(.orange)
                            .help(waiting).accessibilityHidden(true).transition(.goesOut)
                    }
                }
                .animation(.easeOut(duration: 0.25), value: took)
            }
            .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
            .modifier(BoardCardLook(selected: selected, hovered: hovered))
        }
        // Plain, and 98% of its size while it is pressed, as a card of Tasks (`BoardCardButtonStyle`).
        .buttonStyle(BoardCardButtonStyle())
        .onHover { hovered = $0 }
        .help(waits.isEmpty ? need.shownTitle : "\(need.shownTitle)\n\(waiting)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([need.shownTitle, age, need.by.agentLabel, waits.isEmpty ? nil : waiting].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        // The element stands for the button, so it has the button's press (`ActivityCard`).
        .accessibilityAction(.default, open)
        .accessibilityIdentifier("need-card-\(need.id)")
    }
}

/// **The request at hand, in the big layout of a setup step** (the owner, 11 November 2026: "I really like the big
/// layout for the decision at hand"): the glyph of the agent that asks, its name and when it asked, the request's title
/// at the step's 22 points, the reason at its 15, and under them what he answers with — the agent's options, Your
/// answer, or the secure form of a key or a login. Details opens the long part. Your answer is also his reply when he
/// asks something back (the owner, 13 November 2026: "lets use the free-type text input as the general reply too, so
/// we can remove the discuss option completely"): the manager answers it with a new request.
///
/// **Its words are drawn as a message's are** (`MessageText`): a link is a link and code is code. They were plain
/// text, so a request showed its backticks and an address that he could not press.
///
/// A request that ended shows the same head, and his answer in the place of the answers.
private struct NeedStep: View {
    @Bindable var store: FleetStore
    let need: OwnerNeed
    /// His answer on its way, for a request that the reading still has open: it shows as answered, with his words.
    let onItsWay: PendingRequest?
    /// The agents whose work waits for the answer.
    let waits: [String]
    /// The hub's time, for the words of when it asked.
    let now: Double
    /// What he left open in this request (`StepMemory`): the page keeps it while he looks at another request.
    @Binding var memory: StepMemory
    /// The page's keys for the answer box (`StepKeys`).
    let keys: StepKeys
    /// He writes: the field of Your answer takes the cursor as the request comes to hand (`NeedsBoard.writes`).
    let takesCursor: Bool
    /// His answer went from here a moment ago and settles: it stands with a check that draws itself (`NeedsBoard.hold`).
    var settles = false
    /// The agent took that answer: its glyph makes its one jump, and the hand is out.
    var took = false
    /// **His key save at hand** (`KeySaveCard`, which the page keeps): the place of the answers is the ring, then the check
    /// that draws itself, and the page keeps the request at hand while the save holds it (`NeedsBoard.keySaves`).
    var keySave = KeySaveCard()
    /// Opens the Later popover when the user presses `L` on Needs you.
    var laterMenuOpen: Binding<Bool>? = nil
    /// The form's look of that save, for the page.
    var keyLook: ((KeySaveLook?) -> Void)? = nil
    /// The form's end: Done after a step that failed or left words for him; a decline and his words end no save.
    var keyDone: () -> Void = {}
    /// An answer went: true when it went from the field.
    let answered: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the answer that he gave stood under the top of the answers: his answer moves from there to the top, as
    /// the other answers go.
    @State private var answerTop: CGFloat = 0
    /// The width that a key's form draws (`SecretFormWidth`), which his talk over it takes; nil until it said so.
    @State private var formWidth: CGFloat?

    private var expanded: Bool { memory.expanded }

    private var ended: Bool { !need.isOpen || onItsWay != nil }
    /// What it needs from him. A secret request's is the hub's one sentence about its form, which is right below it, and
    /// an item that carries its grant has none: Give is its step (`OwnerNeed.give`).
    private var todo: String { need.asksForSecret || need.give != nil ? "" : need.todo }
    private var hasDetailsBehind: Bool { need.details != nil || !need.askedQuestions.isEmpty }
    /// A reason of one or two sentences, shown whole (`NeedTalk.why`); a longer one, of a request for a key or of an
    /// item from before the rule, shows its first three lines until Show all.
    private var short: Bool { hasDetailsBehind || need.why.count <= NeedTalk.why }
    /// **His task stands on the step, under the reason** (the owner, 15 November 2026: "the task itself need to be
    /// very clear"; `OwnerNeed.taskInFront`): it stood behind Details, under "What it needs from you". An item with a
    /// door call keeps its words there, and so does a conversation's item.
    private var task: String { need.taskInFront ? todo : "" }
    private var hasMore: Bool { hasDetailsBehind || !short || (!todo.isEmpty && task.isEmpty) }
    /// One paragraph, or nothing: a text that can stand in the middle, as a step's line does.
    private static func oneParagraph(_ text: String) -> Bool {
        let blocks = MessageBlock.parse(text)
        return blocks.isEmpty || (blocks.count == 1 && blocks[0].kind == .paragraph)
    }
    /// A reason of one paragraph stands in the middle, as a step's line does; a list or several paragraphs read from
    /// their leading edge. **The reason and the task under it read from one edge**: a task of steps, of a command or
    /// of several paragraphs takes the reason to the leading edge with it, also the start of a long reason, which
    /// stands in the middle with a task of one paragraph or with none.
    private var centred: Bool {
        guard Self.oneParagraph(task) else { return false }
        if !short && !expanded { return true }
        return need.why.count <= NeedTalk.why && Self.oneParagraph(need.why)
    }

    /// **Owner feature `need_steps`: the card's questions and where he stands** (`CardQuestions`), while the request is
    /// open here; nil for a card with none.
    private var questions: QuestionsAt? { ended ? nil : CardQuestions.shared.at(need, in: store) }

    var body: some View {
        let names = store.cardNames(for: need)
        // owner feature need_steps (the owner's "B: steps", picture B): the marks under the line of who asks; a later
        // question has its question in the title's place, and its answers only
        let asked = questions
        let first = asked?.first ?? true
        VStack(spacing: 0) {
            // The step's mark is its subject, not a status: the glyph draws no dot here (`SetupStep`).
            AgentGlyph(name: need.by, size: SetupMetrics.mark, jumps: took).environment(\.glyphDots, false)
            fromLine.padding(.top, 14)
            if let asked {
                QuestionMarks(need: need.id, at: asked, onStep: true) { back in
                    CardQuestions.shared.set(Array(asked.pressed.prefix(back)), on: need, in: store)
                }.padding(.top, 16)
            }
            Text(asked?.later ?? need.shownTitle).font(SetupMetrics.titleFont).foregroundStyle(FleetStyle.text)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .accessibilityAddTraits(.isHeader).padding(.top, 14)
            // owner feature need_takeover: Take over under the title, where a take-over has no reason (its title is its
            // step); its press opens the take-over card, which says itself what goes wrong (`TakeOverCard`)
            if first, let way = takeOverWay {
                NeedTakeOverButton(need: need.id, connection: way) {
                    Task { await store.takeOver(need) }
                }.padding(.top, 14)
            }
            if first, !need.why.isEmpty { why(names: names).padding(.top, 12) }
            if first, !task.isEmpty {
                taskWords(names: names).padding(.top, 12)
                // the owner's "Open the page" (19 November 2026): a step on one page of the app opens it
                CardPageButton(store: store, need: need, names: names, task: task, top: 12, centred: centred)
            }
            if first, hasMore { moreLink.padding(.top, 10) }
            if first, expanded, hasDetailsBehind || (!todo.isEmpty && task.isEmpty) { more(names: names).padding(.top, 14) }
            answers(names: names, first: first).padding(.top, 24)
        }
        .frame(maxWidth: SetupMetrics.cardsWidth)
        // a name in its words opens its page in this window (`FleetStore.openCardLink`)
        .environment(\.openURL, OpenURLAction { store.openCardLink($0) })
        .environment(\.cardServerSymbols, store.cardServerSymbols)
        // What stands under the title takes the step's one size (`stepText`): the options, the form, the buttons.
        .environment(\.stepText, SetupMetrics.text)
        .environment(\.fleetButtonText, SetupMetrics.text)
        .accessibilityElement(children: .contain).accessibilityIdentifier("need-step-\(need.id)")
        // owner feature need_run: Run and its line read the store, and a command for a Mac of the fleet needs the
        // machines' readings for its Run to stand
        .environment(store)
        .task(id: need.isOpen ? need.run_on : nil) {
            if need.isOpen, let on = need.run_on, on != NeedRun.ownMac { await store.readRunMachines() }
        }
        // owner feature need_takeover: Take over stands once the machines' readings name the asking agent's way in
        .task(id: need.isOpen && need.asksForTakeover ? need.by : nil) {
            if need.isOpen, need.asksForTakeover { await store.readTakeOverMachines() }
        }
    }

    /// owner feature need_takeover: the Screen Sharing way to the asking agent's machine, on an open take-over that
    /// has not ended here (no answer of his on its way).
    private var takeOverWay: ScreenSharingConnection? { ended ? nil : need.takeOverWay(in: store) }

    /// Who asks, by the name the sidebar gives it, and when; and the raised hand of a request that stops work
    /// (`stopsWork`).
    private var from: some View {
        HStack(spacing: 6) {
            Text("\(need.by.agentLabel) · \(activityAge(need.raised, now: now))")
            if !waits.isEmpty && !took {
                let waiting = NeedsLane.waitWords(waits)
                Image(systemName: stopsWork).font(IconMetrics.symbol(11, weight: .medium)).foregroundStyle(.orange)
                    .help(waiting).accessibilityLabel(waiting).transition(.goesOut)
            }
        }.font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
            .animation(.easeOut(duration: 0.25), value: took)
    }

    /// **The copy icon, the Do it icons and Open in its own window, as on the request's card** (`NeedRequestCard`,
    /// `PromptIcons`, `NeedWindows`; the owner's "Yes, ship it" of 22 November 2026 to the picture of this page with
    /// Copy prompt and the window's icon, and his "Yes, build it" of 28 November 2026 to the Do it icons before the
    /// window's icon): at the right end of the line of who asks and when, while the request is open and no answer of his
    /// is on its way; the prompt's icons only on a request with steps for him outside the app (`NeedPrompt.offers`).
    /// `shown`: false for a copy that only keeps the room of the tools, which reads nothing when it appears.
    private func tools(shown: Bool = true) -> some View {
        HStack(spacing: 12) {
            if NeedPrompt.offers(need) {
                PromptIcons(identifier: "need-prompt-\(need.id)", reads: shown) {
                    NeedPrompt.text(need: need, from: need.by.agentLabel)
                }
            }
            if store.state?.ui_features?.contains(NeedLater.feature) == true {
                NeedLaterButton(store: store, need: need, now: now, place: .page(Destination.needs.page),
                                trigger: shown ? laterMenuOpen : nil)
            }
            IconButton(symbol: "rectangle.inset.topright.filled", words: String(l10n: "Open in its own window"),
                       size: 12, side: IconMetrics.small) { NeedWindows.open(store: store, need: need) }
                .accessibilityIdentifier("need-window-\(need.id)")
        }
    }

    /// The line of who asks, in the middle as it stood, with the request's tools at its right end. The tools take no
    /// room over or under the line, so the title and the words stand where they stood. The room of the tools stands
    /// at both ends of the line: it keeps its middle, and a long name wraps before it reaches the tools.
    private var fromLine: some View {
        HStack(spacing: 8) {
            if !ended { tools(shown: false).hidden().frame(height: 0) }
            from.frame(maxWidth: .infinity)
            if !ended { tools(shown: false).hidden().frame(height: 0) }
        }
        .overlay(alignment: .trailing) { if !ended { tools() } }
    }

    @ViewBuilder private func why(names: CardNames) -> some View {
        if short || expanded {
            MessageText(text: need.why, step: true, names: names, values: true).foregroundStyle(FleetStyle.text)
                .multilineTextAlignment(centred ? .center : .leading)
                .frame(maxWidth: .infinity, alignment: centred ? .center : .leading)
        } else {
            // The start of a long reason, on three lines, until Show all.
            CardBadgeText.reason(need.why, names: names, size: SetupMetrics.text)
                .font(SetupMetrics.textFont).foregroundStyle(FleetStyle.text).lineSpacing(5).tint(FleetStyle.link)
                .lineLimit(3).multilineTextAlignment(centred ? .center : .leading).fixedSize(horizontal: false, vertical: true)
                .cardBadges()
                .frame(maxWidth: .infinity, alignment: centred ? .center : .leading)
        }
    }

    /// What he does, as a message draws it: a command in its code block, with its copy icon, a page as its link, and
    /// steps as a list.
    private func taskWords(names: CardNames) -> some View {
        // owner feature need_run: the block of its command has Run (the owner's "Yes, as drawn")
        MessageText(text: task, step: true, run: NeedRunTarget.of(need, store: store), names: names, values: true)
            .foregroundStyle(FleetStyle.text)
            .multilineTextAlignment(centred ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: centred ? .center : .leading)
    }

    /// Details, with its chevron, where the reason shows whole and the link opens what stands under it; Show all and
    /// Show less on a long reason, which the link itself opens.
    private var moreLink: some View {
        Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.12)) { memory.expanded.toggle() } } label: {
            HStack(spacing: 3) {
                // the door's card shows its script there, as the owner approved it ("Yes, as shown")
                Text(short ? (need.door_host != nil && need.details != nil ? "Script" : "Details")
                     : expanded ? "Show less" : "Show all")
                if short {
                    // down while a press opens in place, up while it folds: a right chevron would say another page (the
                    // owner, 20 November 2026: "taht chevron looks like gooing to a different page, not Expand")
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(IconMetrics.symbol(10, weight: .semibold))
                }
            }.padding(.vertical, IconMetrics.reach).contentShape(Rectangle())
        }.buttonStyle(.plain)
            // the hand under the pointer, as a link shows it (the owner, 20 November 2026: "links should show like the
            // hand cursor, like in Needs You"), over all that a click reaches: before the padding that gives the reach
            // back to the layout
            .pointerStyle(.link)
            .padding(.vertical, -IconMetrics.reach).font(SetupMetrics.textFont).foregroundStyle(FleetStyle.link)
            .accessibilityValue(expanded ? String(localized: "Open (a state)", defaultValue: "Open", bundle: Localized.bundle, locale: Localized.digits) : String(l10n: "Closed")).accessibilityIdentifier("need-more-\(need.id)")
    }

    /// The long part of the request and what it needs from him: read from their leading edge at the form's 13-point
    /// body size, so Details stay scannable beside the 15-point reason and options.
    private func more(names: CardNames) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // The door's card wraps its script (API 1.125): no end of a line is off the screen when Script is open.
            if let details = need.details {
                MessageText(text: details, script: need.door_script != nil,
                            names: need.door_script != nil ? nil : names, values: need.door_script == nil)
                    .foregroundStyle(FleetStyle.text)
            }
            if !todo.isEmpty, task.isEmpty {
                Text("What it needs from you").font(FormMetrics.detailTitle).foregroundStyle(FleetStyle.muted)
                MessageText(text: todo, names: names, values: true).foregroundStyle(FleetStyle.text)
            }
            if !need.askedQuestions.isEmpty {
                NeedQuestionFolds(needID: need.id, questions: need.askedQuestions, card: false, names: names)
            }
        }
        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What he answers with; for a request that ended, what he answered.
    private func answers(names: CardNames, first: Bool) -> some View {
        VStack(spacing: 10) {
            // owner feature need_clarify: **his talk with the manager stands over the answers, and over his answer once
            // the request ended**, read only (the area of Needs-you, 20 November 2026: "the talk stands in the card"
            // holds after his answer too): it is outside the answers' switch, so it keeps its place when he answers,
            // and his answer moves up from where he gave it to just under the talk (`answerTop` is the box's own)
            // (owner feature need_steps: at the first question only)
            let talk = first ? need.shownTalk(features: store.state?.ui_features) : []
            if !talk.isEmpty {
                // **Over a key's form, his talk is as wide as the form**, in the middle as the form is, so his bubble
                // ends where the form ends (`SecretFormWidth`); it keeps that width once the request ended, so it does
                // not jump when the form goes
                NeedTalkLines(talk: talk, font: SetupMetrics.textFont, features: store.state?.ui_features)
                    .frame(maxWidth: need.asksForSecret
                           ? formWidth ?? SecretEntryView.width(of: need, onStep: true) : .infinity)
            }
            choices(names: names)
        }
        .onPreferenceChange(SecretFormWidth.self) { width in if let width { formWidth = width } }
    }

    /// The answers, or what he answered once the request ended.
    private func choices(names: CardNames) -> some View {
        VStack(spacing: 18) {
            // the form, also once the request ended, while his key save holds it (`KeySaveCard.showsForm`)
            if !keySave.showsForm(open: !ended) {
                NeedAnswered(store: store, need: need, names: names,
                             words: NeedRunAnswer.of(need, onItsWay: onItsWay)?.words ?? onItsWay?.text,
                             inWords: onItsWay?.answersInWords ?? need.answeredInWords, draws: settles,
                             symbol: NeedRunAnswer.of(need, onItsWay: onItsWay)?.symbol ?? "checkmark")
                    // His answer moves up from where he gave it, as the other answers go.
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: answerTop)), removal: .opacity))
            } else {
                Group {
                    if need.asksForSecret {
                        // **A key's save is a ring in the place of the answers, then a check that draws itself**, with
                        // no words, as on its card in a chat (`KeySaveMark`); the form stays under it for its work.
                        VStack(spacing: 0) {
                            if keyCollapsed {
                                KeySaveMark(saved: keySave.look == .saved, draws: true, point: KeySaveMark.step, weight: .light)
                            }
                            SecretRequestForm(store: store, need: need, onLook: keyLook) { keyDone() }
                                // the request's note shows only with Details open (`requestNoteShows`)
                                .environment(\.requestNoteShows, expanded)
                                .modifier(KeptAway(away: keyCollapsed))
                        }
                    } else {
                        NeedAnswerBox(store: store, need: need, keys: keys, takesCursor: takesCursor) { typed, top in
                            answerTop = top
                            answered(typed)
                        }
                    }
                }
                .transition(.opacity)
                // Owner feature attachments: a file dropped on an open request is staged in its answer.
                .stageDroppedFiles(store: store, composer: need.takesFiles ? FleetStore.stageKey(need: need.id) : nil, mark: true)
            }
        }
        // Only the answer that settles moves: a request that ended in another way changes in one step, as before.
        .animation(settles ? .easeOut(duration: 0.22) : nil, value: ended)
    }

    /// The place of the answers is the ring or the check of his key save (`KeySaveCard.collapsed`).
    private var keyCollapsed: Bool { keySave.collapsed(expanded: false) }
}

/// What he answered, under a request that ended: the option he pressed with a check, or his words, whole, as the folded
/// card of an answered request says it on one line (`NeedRequestCard`); and the files that went with them. **Words that
/// he wrote have no check** (the owner, 14 November 2026: "when I typed a custom answer instead of choosign one of the
/// suggested ones, do not show the CHECK animation because it is misleading"): they can ask something back or say no,
/// and a check said yes to the request. **A request that a saved key answered shows its check alone** (the owner, 20
/// November 2026: "Yes, both" to Needs you without words after a saved key): the check of the save at rest, where its
/// ring and its drawn check stood (`KeySaveMark`); the hub's words of that answer are the agent's.
private struct NeedAnswered: View {
    @Bindable var store: FleetStore
    let need: OwnerNeed
    let names: CardNames
    /// His words on their way, before the reading has them.
    let words: String?
    /// He answered in his own words: no check stands before them, and none draws itself.
    var inWords = false
    /// He answered a moment ago, here: the check draws itself, white, and then goes quiet (`NeedsBoard.hold`). An answer
    /// that the app holds draws it too: its Undo is the badge's under the request at hand (`NeedsBoard.answerBadge`; the
    /// owner's F12, 22 November 2026).
    var draws = false
    /// The mark before his answer: a check, or a cross for a command that he ran and that ended with another exit
    /// status than 0 (owner feature `need_run`).
    var symbol = "checkmark"
    @Environment(\.colorSchemeContrast) private var contrast
    /// **Where the check stands, as one value** (`Check`): it can be quiet only once it is drawn.
    @State private var checkPhase = Check.hidden

    /// The check of an answer that draws: `hidden` → `drawn` 0.11 s after the answer began to move → `quiet` 0.42 s after
    /// his answer; an answer that does not draw, or that was drawn before, is `quiet` at once.
    enum Check: Equatable {
        case hidden, drawn, quiet
    }

    /// The check shows.
    private var drawn: Bool { checkPhase != .hidden }
    /// The check went quiet.
    private var quiet: Bool { checkPhase == .quiet }

    private var files: [MessageAttachment] {
        store.answerFiles(of: need)
    }

    var body: some View {
        if need.answeredWithKey {
            KeySaveMark(saved: true, point: KeySaveMark.step, weight: .light).frame(maxWidth: .infinity)
                .accessibilityIdentifier("need-answered-\(need.id)")
        } else {
            answerRow
        }
    }

    /// His answer on its row: the check before an option that he pressed, and his words.
    @ViewBuilder private var answerRow: some View {
        let answer = (words ?? need.answer)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // words that he typed keep a role as he wrote it (`HisAnswer.typed`)
        let typed = HisAnswer.typed(need, answer, inWords: inWords)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if !inWords { check }
                if answer.isEmpty {
                    Text("Answered").font(SetupMetrics.textFont).foregroundStyle(FleetStyle.text)
                } else {
                    // **His answer's names as their badges** (the owner, 20 November 2026: "ok but use always the
                    // agent badges and icons!!"), as on the card of his answer in a chat (`NeedAnswerGiven`); words
                    // that he typed keep a role as he wrote it (`HisAnswer`)
                    CardBadgeText.text(HisAnswer.words(answer, inWords: typed), names: names,
                                       size: SetupMetrics.text)
                        .font(SetupMetrics.textFont).foregroundStyle(FleetStyle.text).tint(FleetStyle.link)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .cardBadges()
                }
            }
            // the table's words, also for an answer of files alone, which says "Answered" once; his answer as the
            // row shows it (`HisAnswer.spoken`)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(answer.isEmpty ? Text("Answered")
                : Text("Answered: \(HisAnswer.spoken(answer, inWords: typed, names: names))"))
            // what came of it, as the mark's tag says it (owner feature need_marks)
            .accessibilityValue(inWords ? "" : answerMark?.words ?? "")
            if !files.isEmpty { MessageFilesView(store: store, files: files, alignment: .leading) }
        }
        .padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, minHeight: FormMetrics.row, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: FormMetrics.inner)
            .strokeBorder(FleetStyle.hairline(0.10), lineWidth: FleetStyle.edgeWidth(contrast)))
        .accessibilityElement(children: .contain).accessibilityIdentifier("need-answered-\(need.id)")
        // A row that goes before its check is drawn stops here: its cancelled clock draws nothing at once.
        .task {
            guard draws, checkPhase == .hidden else { checkPhase = .quiet; return }
            do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
            withAnimation(.easeOut(duration: 0.26)) { checkPhase = .drawn }
            // Muted before the request leaves, 0.78 s after his answer.
            do { try await Task.sleep(for: .milliseconds(310)) } catch { return }
            withAnimation(.easeOut(duration: 0.3)) { checkPhase = .quiet }
        }
    }

    /// **What came of his answer, in the check's place, as on its card in a chat** (owner feature `need_marks`; the
    /// owner's "Yes, same marks there", 21 November 2026: `AnsweredMarkView`), once the reading has his answer and a
    /// check that he drew here went quiet; nil while his answer is on its way, and for a press of Run, which keeps its
    /// own mark.
    private var answerMark: AnsweredMark? {
        guard symbol == "checkmark", words == nil, !draws || quiet else { return nil }
        return store.answered(need).mark
    }

    /// The check before his answer. It keeps its place while it is not drawn yet, so the words do not move.
    @ViewBuilder private var check: some View {
        let mark = Image(systemName: symbol).font(IconMetrics.symbol(12, weight: .semibold))
            .foregroundStyle(draws && !quiet ? Color.white : FleetStyle.muted).accessibilityHidden(true)
        if let answerMark {
            AnsweredMarkView(mark: answerMark, moves: store.marksMove, size: 12, names: names)
                .foregroundStyle(FleetStyle.muted).accessibilityHidden(true)
        } else if !draws {
            mark
        } else {
            mark.hidden().overlay { if drawn { mark.transition(.drawsOn) } }
        }
    }
}

extension AnyTransition {
    /// A symbol draws itself, stroke by stroke, where the system can (macOS 26); before that it fades in.
    static var drawsOn: AnyTransition {
        if #available(macOS 26, *) { AnyTransition(.symbolEffect(.drawOn)) } else { .opacity }
    }

    /// The raised hand of a request that he answered: it goes out, a little smaller.
    static var goesOut: AnyTransition { .asymmetric(insertion: .identity, removal: .opacity.combined(with: .scale(scale: 0.6))) }
}

extension View {
    /// A count that changes rolls to its new number, as the system's counters do; not under Reduce Motion.
    func rolls(_ count: Int) -> some View { modifier(Rolls(count: count)) }
}

private struct Rolls: ViewModifier {
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.contentTransition(.numericText(value: Double(count)))
            .animation(reduceMotion ? nil : FleetMotion.number, value: count)
    }
}

/// **A page's own keys**: a watch on its window's keys while the page shows, with no view he can reach and no menu
/// item, as the agents' keys are (`AgentKeys`). It gives the page a key only when the key is the page's to take: with
/// no Command, Option or Control, in this window while it is the key window, with no sheet over it and none of the
/// app's own menus open (a `FleetMenu` reads its arrows and its Return while this window stays the key window), **and
/// while no field has the cursor**, so a number or an arrow that he types into a field stays that field's.
/// **Escape in a field gives the keys back to the page**: the cursor leaves the field, and nothing else did that — a
/// click on a card does not take the cursor, so after one Return into Your answer the arrows moved nothing.
struct PageKeys: NSViewRepresentable {
    /// Takes a key that is the page's: true when it did, and the key then goes no further.
    let take: (NSEvent) -> Bool

    func makeNSView(context: Context) -> Watch { Watch() }

    func updateNSView(_ view: Watch, context: Context) { view.take = take }

    static func dismantleNSView(_ view: Watch, coordinator: ()) { view.stop() }

    final class Watch: NSView {
        var take: (NSEvent) -> Bool = { _ in false }
        private var monitor: Any?

        // Nothing here takes a click, the keyboard's focus or a Tab stop.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }
        override var canBecomeKeyView: Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let watch = self else { return event }
                // The monitor runs on the main thread, before the window's own key equivalents.
                let taken = MainActor.assumeIsolated { watch.leavesField(event) || (watch.mine(event) && watch.take(event)) }
                return taken ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// Escape in a field of this window, with no text of an input method in the making: the cursor leaves the field.
        private func leavesField(_ event: NSEvent) -> Bool {
            guard !AppFront.holdsKeys else { return false }     // no key after a front from outside, as `mine`
            guard event.keyCode == 53, let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil,
                  !FleetMenu.isOpen, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let field = window.firstResponder as? NSTextView, !field.hasMarkedText() else { return false }
            window.makeFirstResponder(nil)
            return true
        }

        /// The key is one that a page may take.
        private func mine(_ event: NSEvent) -> Bool {
            // After a front from outside the app takes no key until the owner's click (`AppFront`): this watch and
            // that one have no fixed order, so this one asks.
            guard !AppFront.holdsKeys else { return false }
            guard let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil, !FleetMenu.isOpen,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
            // A field has the cursor (its editor is the first responder): the key is its.
            return !(window.firstResponder is NSText)
        }
    }
}

/// The selected item and each visible card read by key. Keyboard navigation uses only the ordered IDs.
private final class BoardNeedRows {
    let index: NeedListIndex
    private let model: ClientStateDB?
    private let cursor: ClientStateDB.Cursor?
    private let fallback: [OwnerNeed]
    private var loaded: [Int: OwnerNeed] = [:]

    init(state: HubState?, model: ClientStateDB?, endedLimit: Int, now: Double) {
        fallback = state?.needs ?? []
        if let model, let state, !state.leavesNeedsOut, let seq = state.seq {
            let at = ClientStateDB.Cursor(db: state.db, seq: seq)
            if let index = try? model.needListIndex(endedLimit: endedLimit, now: now, at: at) {
                self.model = model
                self.cursor = at
                self.index = index
                return
            }
        }
        self.model = nil
        cursor = nil
        index = NeedListIndex(needs: fallback, endedLimit: endedLimit, now: now)
        loaded = Dictionary(fallback.map { ($0.id, $0) }) { first, _ in first }
    }

    func row(_ id: Int) -> OwnerNeed? {
        if let known = loaded[id] { return known }
        guard let model, let cursor else { return nil }
        // A new snapshot can land between the outline read and the lazy card read.
        let need = (try? model.needForCard(id, at: cursor)) ?? fallback.first { $0.id == id }
        loaded[id] = need
        return need
    }

    func taskReading(_ state: HubState) -> HubState {
        guard let model, let cursor, let reading = try? model.needsTaskReading(state, at: cursor) else { return state }
        return reading
    }

    /// The rows come from this Mac's cache of the reading, and not from the reading's own list.
    var readsCache: Bool { model != nil }

    func chainEnd(of id: Int) -> Int? {
        NeedsLane.chainEnd(of: id, row: row)
    }

    func replacement(of id: Int, open: [Int]) -> Int? {
        guard !open.contains(id), let end = chainEnd(of: id), open.contains(end) else { return nil }
        return end
    }
}

/// **The lane's rows and the tasks of Needs you, made once for each reading and each length of the list that ended**
/// (`BoardNeedRows`, `needsTaskReading`): the page is drawn again at each key, each click and each hover of a card, and
/// each draw made the rows again, with their reads of this Mac's cache, so that the cards read their requests again, and
/// read the page's tasks again. Rows of a reading that this Mac's cache did not have yet ask again at each draw whether
/// it has it now (`readsCache`), as each draw did.
@MainActor private final class NeedsBoardRows {
    /// The tasks that only he can move, what each request's agents wait for, and what each task waits for from him.
    struct Facts {
        let reading: HubState
        let tasks: [FleetTask]
        let waits: [Int: [String]]
        let owner: [Int: OwnerWait]
    }
    private var made: (reading: Int, endedLimit: Int, now: Double, rows: BoardNeedRows)?
    private var kept: (rows: BoardNeedRows, facts: Facts)?

    func rows(store: FleetStore, state: HubState?, endedLimit: Int, now: Double) -> BoardNeedRows {
        let reading = store.readingCount
        if let made, made.reading == reading, made.endedLimit == endedLimit, made.now == now {
            if made.rows.readsCache { return made.rows }
            guard let model = store.clientStateDB else { return made.rows }
            return make(reading: reading, state: state, model: model, endedLimit: endedLimit, now: now)
        }
        return make(reading: reading, state: state, model: store.clientStateDB, endedLimit: endedLimit, now: now)
    }

    private func make(reading: Int, state: HubState?, model: ClientStateDB?, endedLimit: Int, now: Double) -> BoardNeedRows {
        let rows = BoardNeedRows(state: state, model: model, endedLimit: endedLimit, now: now)
        made = (reading, endedLimit, now, rows)
        return rows
    }

    /// The facts of the rows' reading, read once for those rows.
    func facts(of rows: BoardNeedRows, state: HubState) -> Facts {
        if let kept, kept.rows === rows { return kept.facts }
        let reading = rows.taskReading(state)
        let facts = Facts(reading: reading, tasks: reading.ownerTasks, waits: reading.needWaits, owner: reading.ownerWaits)
        kept = (rows, facts)
        return facts
    }
}

/// Each lazy stack entry has one identity. Its row is decoded when the entry builds its body.
private struct VisibleNeed<Content: View>: View {
    let rows: BoardNeedRows
    let id: Int
    @ViewBuilder let content: (OwnerNeed) -> Content

    var body: some View {
        if let need = rows.row(id) { content(need) }
    }
}

private struct BoardNeedLane {
    struct Day {
        let start: Double
        var ids: [Int]
    }
    let open: [Int]
    let later: [Int]
    let endedCount: Int
    let days: [Day]
    let loadAfter: Int?

    init(rows: BoardNeedRows, sent: Set<Int>, held: Set<Int>, laterPending: [Int: Double] = [:], now: Double) {
        let index = rows.index
        let heldRows = held.compactMap(rows.row)
        let heldIDs = Set(heldRows.map(\.id))
        let snoozing = Set(laterPending.keys)
        let waiting = Set(index.open)
        open = waiting.subtracting(sent).subtracting(snoozing).union(heldIDs).sorted(by: >)
        let snoozedIDs = Set(index.later).union(snoozing.intersection(waiting)).subtracting(sent).subtracting(heldIDs)
        later = snoozedIDs.sorted { a, b in
            let ua = laterPending[a] ?? rows.row(a)?.later_until ?? 0
            let ub = laterPending[b] ?? rows.row(b)?.later_until ?? 0
            return (ua, -a) < (ub, -b)
        }
        let leaving = sent.intersection(waiting.union(index.later)).subtracting(heldIDs)
        endedCount = index.endedCount + leaving.count - heldRows.filter { !$0.isOpen && $0.replaced_by == nil }.count
        var ends = index.ended.filter { !heldIDs.contains($0.id) }
        ends += leaving.map { NeedListIndex.End(id: $0, at: now) }
        ends.sort { ($0.at, $0.id) > ($1.at, $1.id) }
        var grouped: [Day] = []
        let calendar = Calendar.current
        for item in ends {
            let start = calendar.startOfDay(for: Date(timeIntervalSince1970: item.at)).timeIntervalSince1970
            if grouped.last?.start != start { grouped.append(Day(start: start, ids: [])) }
            grouped[grouped.count - 1].ids.append(item.id)
        }
        days = grouped
        loadAfter = index.ended.count < index.endedCount ? ends.last?.id : nil
    }
}
