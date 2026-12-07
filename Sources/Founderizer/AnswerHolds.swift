import AppKit
import FleetCore
import Foundation
import SwiftUI

/// **His answer waits 5 seconds on its card, with Undo, before it goes** (the owner, 21 November 2026: "Sometimes I can
/// make a mistake replying to a card... we need a way to be able to UNDO very easily", and his "Yes, 5 seconds
/// (Recommended)" to its picture: "Nothing goes to the hub until the 5 seconds end. A click on Undo opens the card again
/// as it was."). Each answer that a card sends waits here first, whole, and then goes on the path that it took before:
/// an option's press (`AnswerWaits`, with a door call's signature and a Give), the ticked options, a reply that he
/// pressed (its words, which never stand in his box), and his words with their files. Nothing of it reaches the hub
/// during the hold, so the hub has no part in it. The card of a key or a login keeps its own form (a held secret would
/// stay in memory and in a view), and a message under a card (Needs clarification) is no answer.
///
/// **One held answer for the whole app** (the owner's F12 of 22 November 2026: "complete it immediately ... and include
/// a button link to undo"): his next answer, on any card, sends the one before it at once (`hold`), so Undo is for his
/// last answer only, and a quit has at most one held answer to send. An answer whose press still waits behind another
/// request of the outbox at a quit is not sent, as a press that waits for the hub is not (`settle`): its request stays
/// open on the hub. The card in a chat, on Needs you and in its own window read the same hold. Meanwhile the card
/// stands folded with his answer, as an answer on its way does (`shown`). A hold of another hub or generation, or of a
/// request that closed meanwhile, shows nowhere, and its press finds that when it goes, as a press that waited does.
///
/// **A hold knows its place** (`Place`): the page of the main window where he gave it, the card's own window, which
/// becomes its badge, or a card that is on neither (the job's detail card). **A hold whose place is a page keeps its 5 seconds on every page of
/// the main window**, where its badge stands at its card on that page (under the request at hand on Needs you, at the end
/// of the folded card's line in a chat; the owner, 26 November 2026) and at the foot of the sidebar on the others, and its
/// Undo brings the card back (`AnswerBadge`; the owner's F22-1 (a), 23 November 2026), **and goes at once when the main
/// window closes** (`watchMainWindow`). **A
/// quit, an update's restart and the close of the card's own window send what waits at once** (`releaseAll`,
/// `release`): his answer is not lost by an act that is not Undo.
@MainActor @Observable final class AnswerHolds {
    static let shared: AnswerHolds = {
        let holds = AnswerHolds()
        holds.watchMainWindow()
        return holds
    }()

    /// **Where a held answer stands**: a page of the main window (`Destination.page` at his press), the card's own
    /// window (`NeedWindows`, which becomes the badge of it: the owner's F22-2 (a), 23 November 2026), or a card that is
    /// on no page and in no window of its own (the job's detail card).
    enum Place: Equatable, Sendable {
        case page(String)
        case window
        case card
    }

    /// How long an answer waits: 5 seconds (his "Yes, 5 seconds"). A test shortens it.
    var wait: Duration = .seconds(5)

    /// One answer that waits.
    struct Held {
        let hub: URL
        let database: String
        /// Where he gave it (`Place`).
        let place: Place
        /// What the card shows meanwhile: the answer, as an answer on its way shows (never saved, never sent).
        let shown: PendingRequest
        /// What its badge says (`AnswerBadge.Look`): the answer as the card reads it, made once, at his press, with the
        /// names that the card had then.
        let look: AnswerBadge.Look
        /// The options that he had ticked, which Undo ticks again (`restored`).
        let ticked: Set<Int>
        /// Non-nil when this hold is a Later snooze (not an answer), holding the wake timestamp.
        let laterUntil: Double?
        fileprivate let mark: UUID
        fileprivate weak var store: FleetStore?
        fileprivate let go: @MainActor () async -> Void
    }

    /// **Where the answer of one request stands, as one value** (one closed machine for the whole hold, in place of the
    /// four maps that had to change in step: what waits, its clock, what went and the presses):
    ///
    /// - nothing (no entry) → `waiting` by `hold` or `holdLater`; a new hold of the same request takes the place of the
    ///   one before it, whose clock ends with it.
    /// - `waiting` → `leaving` by `release` (its clock ended, his next answer, a quit, the close of its window): its press
    ///   runs, and the card shows it as on its way until the press has ended.
    /// - `waiting` → nothing by `undo`, or → `leaving` again when a press of the same request that went before still runs:
    ///   the card shows that press as on its way, as it did before the new hold.
    /// - `leaving` → nothing when its own press ends; a press that a newer hold or press replaced ends no other one.
    ///
    /// A request is in one place only: it cannot wait and leave at once, and a clock never outlives its hold.
    private enum Phase {
        /// It waits `wait`; `clock` ends the wait (`release`) and is cancelled with it.
        case waiting(Held, clock: Task<Void, Never>)
        /// Its wait ended and the press `press` runs now.
        case leaving(Held, press: UUID)

        var held: Held {
            switch self {
            case .waiting(let held, _), .leaving(let held, _): held
            }
        }
    }

    /// A press that the end of a hold started, until it ends (`pressEnded`).
    private struct Going {
        let id: UUID
        let need: Int
        let held: Held
        weak var store: FleetStore?
    }

    /// Each request's place in the hold (`Phase`).
    private var phases: [Int: Phase] = [:]
    /// **The answers that wait now**, by request: the waiting phases, for the cards and the tests.
    var held: [Int: Held] {
        phases.compactMapValues { phase -> Held? in
            if case .waiting(let held, _) = phase { return held }
            return nil
        }
    }
    /// Needs currently held or sending an answer for `store`'s active hub and generation (CLI-08).
    func pendingNeedIDs(in store: FleetStore) -> Set<Int> {
        guard let db = store.state?.db else { return [] }
        return Set(phases.filter {
            let h = $0.value.held
            return h.laterUntil == nil && h.hub == store.hub && h.database == db
        }.keys)
    }
    /// Needs currently held or sending a Later snooze for `store`'s active hub and generation (CLI-08).
    func laterPending(in store: FleetStore) -> [Int: Double] {
        guard let db = store.state?.db else { return [:] }
        return phases.compactMapValues { phase in
            let h = phase.held
            return h.hub == store.hub && h.database == db ? h.laterUntil : nil
        }
    }

    /// The presses that the end of a hold started and that have not ended, oldest first: a quit waits for them
    /// (`settle`), and Undo of a newer hold of the same request shows the last of them again.
    private var going: [Going] = []
    /// The options to tick again on a card whose answer he took back, until its box has taken them (`restoredTicks`).
    private var restored: [Int: Set<Int>] = [:]
    /// **His last Undo**: the request whose answer he took back, and a mark of that press, so that Needs you puts that
    /// request at hand again with none of the marks of its leave (`NeedsBoard`).
    private(set) var undone: Undone?

    struct Undone: Equatable {
        let need: Int
        /// Where the answer that he took back waited: Needs you puts its request at hand only for its own.
        let place: Place
        let mark: UUID
    }

    /// An answer of his waits, or a press is on its way out of a hold.
    var busy: Bool { !held.isEmpty || !going.isEmpty }

    /// **His press waits** `wait`, and then `go` does it. **The answer that waited on another request goes at once**:
    /// one held answer for the whole app. A second press on the same request while one waits takes its place: the card
    /// is folded meanwhile, so only a key can make one. `place`: where he gave it (`Place`).
    func hold(_ need: OwnerNeed, store: FleetStore, place: Place = .card, shown: PendingRequest, ticked: Set<Int> = [],
              names: CardNames? = nil, go: @escaping @MainActor () async -> Void) {
        guard let database = store.state?.db else { return }
        begin(need.id, Held(hub: store.hub, database: database, place: place, shown: shown,
                            look: AnswerBadge.Look(shown, need: need, names: names), ticked: ticked, laterUntil: nil,
                            mark: UUID(), store: store, go: go))
    }

    /// **Hold a Later snooze for 5 seconds with Undo**, matching the answer hold lifecycle: the card leaves the active
    /// lane immediately into `"N later"` and the badge shows `"Back at HH:MM · Undo"`.
    func holdLater(_ need: OwnerNeed, until: Double, now: Double, store: FleetStore, place: Place = .card,
                   go: @escaping @MainActor () async -> Void) {
        guard let database = store.state?.db else { return }
        let words = NeedLater.backLabel(until, now: now)
        let placeholder = PendingRequest(hub: store.hub, database: database, client: "later", needID: need.id, text: words)
        begin(need.id, Held(hub: store.hub, database: database, place: place, shown: placeholder,
                            look: AnswerBadge.Look(laterWords: words), ticked: [], laterUntil: until, mark: UUID(),
                            store: store, go: go))
    }

    /// **The one way into `waiting`**: the answer that waits on another request goes first (one held answer for the
    /// whole app), the hold before it on this request ends with its clock, and this one's clock starts. The clock asks
    /// for its own hold's mark, so a clock that a cancel came too late for releases nothing of a newer hold.
    private func begin(_ need: Int, _ held: Held) {
        for other in self.held.keys.sorted() where other != need { release(other) }
        if case .waiting(_, let clock)? = phases[need] { clock.cancel() }
        let wait = wait, mark = held.mark
        let clock = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, case .waiting(let now, _)? = self.phases[need], now.mark == mark else { return }
            self.release(need)
        }
        phases[need] = .waiting(held, clock: clock)
    }

    /// **The main window closed: an answer held on one of its pages goes at once.** The card's own window and a quit have
    /// their own sends (`release`, `releaseAll`).
    private func watchMainWindow() {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            // the window that closes, read on the main queue that this watch runs on
            nonisolated(unsafe) let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard window?.identifier?.rawValue == SetupChannel.fleetWindow else { return }
                for (need, taken) in AnswerHolds.shared.held {
                    if case .page = taken.place { AnswerHolds.shared.release(need) }
                }
            }
        }
    }

    /// The answer that waits on `need`, on the hub and generation that the store reads and while the request is open
    /// there; nil where none does.
    func held(_ need: OwnerNeed, in store: FleetStore) -> Held? {
        guard case .waiting(let held, _)? = phases[need.id], held.hub == store.hub, held.database == store.state?.db,
              store.openNeeds.contains(where: { $0.id == need.id }) else { return nil }
        return held
    }

    /// **The held answer of a page of the main window** (`AnswerBadge`: at its card on its own page, at the foot of the
    /// sidebar on the others; Edit › Undo on every page): the
    /// one whose place is a page, with its request, on the hub and generation that the store reads, while that request
    /// is open there; nil where none is.
    func onAnyPage(in store: FleetStore) -> (need: OwnerNeed, held: Held)? {
        for (id, taken) in held.sorted(by: { $0.key < $1.key }) {
            guard case .page = taken.place else { continue }
            if let need = store.openNeeds.first(where: { $0.id == id }), held(need, in: store) != nil { return (need, taken) }
        }
        return nil
    }

    /// The page where he gave the answer that waits on `need`, for the badge's Undo, which brings the card back there.
    func pageOf(_ need: OwnerNeed) -> String? {
        if case .page(let page)? = held[need.id]?.place { return page }
        return nil
    }

    /// The answer of `need` whose press runs now, after its wait, as `held` says it: the card shows it as on its way.
    func leaving(_ need: OwnerNeed, in store: FleetStore) -> Held? {
        guard case .leaving(let held, _)? = phases[need.id], held.hub == store.hub, held.database == store.state?.db,
              store.openNeeds.contains(where: { $0.id == need.id }) else { return nil }
        return held
    }

    /// **Undo**: the answer goes nowhere, and the card opens as it was, with the options that he had ticked
    /// (`restoredTicks`). His own words and his files stayed in the box: no answer writes there. A press of the same
    /// request that went before this hold and still runs shows as on its way again (`Phase`).
    func undo(_ need: OwnerNeed, store: FleetStore) {
        guard let taken = held(need, in: store), case .waiting(_, let clock)? = phases[need.id] else { return }
        clock.cancel()
        if let before = going.last(where: { $0.need == need.id }) {
            phases[need.id] = .leaving(before.held, press: before.id)
        } else {
            phases[need.id] = nil
        }
        if !taken.ticked.isEmpty { restored[need.id] = taken.ticked }
        undone = Undone(need: need.id, place: taken.place, mark: UUID())
    }

    /// The options that a box ticks again as it comes, once: those of an answer that he took back.
    func restoredTicks(of need: Int) -> Set<Int> { restored.removeValue(forKey: need) ?? [] }

    /// The answer that waits on this request goes now: `waiting` → `leaving`, and its press runs. Nothing for a request
    /// whose answer does not wait.
    func release(_ need: Int) {
        guard case .waiting(let taken, let clock)? = phases[need] else { return }
        clock.cancel()
        let id = UUID()
        phases[need] = .leaving(taken, press: id)
        going.append(Going(id: id, need: need, held: taken, store: taken.store))
        Task { @MainActor [weak self] in
            await taken.go()
            self?.pressEnded(id, need: need)
        }
    }

    /// **A press ended**: it leaves the presses that a quit waits for, and its request leaves `leaving` when this press
    /// is still the one that it shows (a newer hold or press of the same request keeps its own place). If an older
    /// press of the same request is still running in `going`, restore it rather than dropping the phase (CLI-08).
    private func pressEnded(_ id: UUID, need: Int) {
        going.removeAll { $0.id == id }
        if case .leaving(_, let press)? = phases[need], press == id {
            if let before = going.last(where: { $0.need == need }) {
                phases[need] = .leaving(before.held, press: before.id)
            } else {
                phases[need] = nil
            }
        }
    }

    /// Cancels all waiting 5-second Undo holds belonging to `store` without sending them (CLI-03: HTTP 422 scrubbing).
    func cancelAll(in store: FleetStore) {
        var cancelled = false
        for (need, phase) in Array(phases) {
            guard case .waiting(let held, let clock) = phase, held.store === store else { continue }
            cancelled = true
            clock.cancel()
            if let before = going.last(where: { $0.need == need }) {
                phases[need] = .leaving(before.held, press: before.id)
            } else {
                phases[need] = nil
            }
            restored[need] = nil
        }
        if cancelled { undone = nil }
    }

    /// Every answer that waits goes now: at a quit, and before an update's restart.
    func releaseAll() {
        for need in held.keys.sorted() { release(need) }
    }

    /// **A quit waits until each press that a hold let go has gone into the outbox** (`FleetAppDelegate`), or can go no
    /// further in this run: its store cannot write now (no answer of the hub, or another request on its way), and the
    /// press would wait for a moment that a quit never gives, as a press that waits for the hub is forgotten at a quit
    /// (`AnswerWaits`). The request then stays open on the hub, and he answers it again. A press waits for his own
    /// signature where it asks one (a door's Run it once), and for a file of his answer that goes up again: that is his
    /// step and its upload, not a clock's.
    func settle() async {
        while going.contains(where: { $0.store?.canWrite == true }) {
            // a quit that no longer waits (its task cancelled) ends the wait, and does not turn here without a pause
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
    }
}

extension EnvironmentValues {
    /// **A request's card stands on a page of the main window** (an agent's chat sets it): the place of a held answer is
    /// that page (`AnswerHolds.Place`). False in the card's own window and in the job's detail card, which are no page.
    @Entry var cardOnPage = false
}
