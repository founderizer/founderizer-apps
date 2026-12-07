import AppKit
import FleetCore
import Testing
@testable import Founderizer

/// **The request cards' own machines keep each step to its own moment** (the closed values of Needs you, a card, its
/// clarification field and its own window). Each test names the bug that it catches.
@Suite(.serialized, .timeLimit(.minutes(10))) struct NeedStatesTests {
    /// **A clock of an earlier answer changes nothing of a newer answer to the same request** (`SettlingAnswers`):
    /// he answers, takes it back, and answers again inside the first answer's 0.78 s. Bug: the first clock's end took
    /// the second answer out of its moment, and its 0.3 s gave the agent's jump to an answer that had not gone yet.
    @Test func anEarlierClockLeavesANewerMomentAlone() {
        var settling = SettlingAnswers()
        let first = settling.begin(7)
        settling.drop(7)                                    // his Undo
        let second = settling.begin(7)
        settling.took(7, mark: first)
        settling.endMoment(7, mark: first, went: false)
        #expect(settling.contains(7) && settling.took.isEmpty, "the newer moment still settles, with no jump")
        settling.rested(first)
        #expect(settling.rises, "the newer moment's rise runs")
        settling.took(7, mark: second)
        settling.endMoment(7, mark: second, went: true)
        #expect(!settling.contains(7) && settling.sentHere(7) && settling.took == [7], "his answer here sent it away")
        settling.forgetSent(outside: [8])
        #expect(!settling.sentHere(7), "a request that left the lane is not kept for ever")
    }

    /// **Another hub ends every moment** (`SettlingAnswers.reset`), and the clocks of the old hub find nothing of
    /// theirs: a request of the new hub with the same number is another request. Bug: the old hub's clock gave its jump
    /// and its leave to the new hub's request, and the rise never ended.
    @Test func anotherHubEndsEveryMoment() {
        var settling = SettlingAnswers()
        let old = settling.begin(4)
        settling.reset()
        #expect(!settling.contains(4) && !settling.rises)
        _ = settling.begin(9)
        settling.took(4, mark: old)
        settling.endMoment(4, mark: old, went: true)
        settling.rested(old)
        #expect(settling.took.isEmpty && !settling.sentHere(4) && settling.rises)
        // a key ends the moment at once, and the request counts as sent away by his answer until its clock says more
        let cut = settling.remove(9), again = settling.remove(9)
        #expect(cut == 9 && !settling.contains(9) && settling.sentHere(9))
        #expect(again == nil, "a moment ends once")
    }

    /// **A card forgets his answer that the hub refused** (`NeedCardFold`), so the request's close on his phone folds
    /// the card that he had opened. Bug: the refused answer stayed, and the card stood opened after the request closed.
    @Test func aRefusedAnswerLetsTheCloseFoldTheCard() {
        let request = PendingRequest(hub: URL(string: "http://127.0.0.1:9")!, database: "db", client: "mac", needID: 3,
                                     text: "Friday")
        var fold = NeedCardFold()
        fold.answerWaits(true, onItsWay: true)
        #expect(fold.foldedByWait)
        fold.answerGoes(request)
        fold.answerWaits(false, onItsWay: true)
        #expect(fold.sent == request && !fold.foldedByWait && fold.opened == false)
        fold.open(true)                                     // he opens it after his answer went
        fold.requestClosed()
        #expect(fold.opened == true, "a close with his own answer on its way leaves the card as he has it")
        fold.answerDropped()                                // the hub refused it, the request is open again
        fold.open(true)
        fold.requestClosed()                                // he answers on his phone
        #expect(fold.sent == nil && fold.opened == false, "the close folds the card")
    }

    /// **The field's choice to keep a key goes with the field** (`ClarifyFlow`), and the keys that came before its
    /// editor go to it in their order, only while they wait. Bug: Send closed the field before its change of words could
    /// reset the choice, so his next message with a key went with no question.
    @Test func aSentMessageTakesTheFieldsChoiceWithIt() throws {
        func key(_ letter: String) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                          context: nil, characters: letter, charactersIgnoringModifiers: letter,
                                          isARepeat: false, keyCode: 0))
        }
        var flow = ClarifyFlow()
        let early = flow.hold(try key("a"))
        #expect(!early, "no field, no key waits")
        flow.open(keysWait: true)
        let o = flow.hold(try key("o")), k = flow.hold(try key("k"))
        let came = flow.cursorCame().compactMap(\.characters)
        #expect(o && k && came == ["o", "k"] && flow.isOpen && !flow.keysWait)
        let late = flow.hold(try key("x"))
        #expect(!late, "the field has the keys: no key waits any more")
        flow.keyAllowed = true
        let first = flow.send(), second = flow.send()
        #expect(first && !second, "one message at a time")
        flow.sent(gone: false)
        #expect(flow.isOpen && flow.keyAllowed, "a message that did not go keeps the field and its choice")
        let resend = flow.send()
        #expect(resend)
        flow.sent(gone: true)
        #expect(!flow.isOpen && !flow.keyAllowed)
        flow.open(keysWait: false)
        flow.cursorAsked()
        #expect(flow.isOpen && !flow.keyAllowed && !flow.keysWait, "the next message asks again")
    }

    struct Presses: Sendable {
        let waitsOnly: Bool
        let olderAgain: Bool
        let newerKept: Bool
        let ended: Bool
    }

    /// **A request's answer stands in one place of the hold, and a press shows until its own end** (`AnswerHolds`): a
    /// new answer of a request whose press still runs waits alone, its Undo shows that press as on its way again, and
    /// the end of the older press leaves a newer press of the same request on its way. Bug: the older press's end took
    /// the newer one off the card, which opened for a moment between the end of the wait and the outbox.
    @Test func anOlderPressLeavesTheNewerOneItsPlace() async throws {
        @MainActor final class Ends { var first = false, second = false }
        let (seen, _) = try await ViewHost.onMainLoop { () -> Presses in
            let store = ViewHost.store(try ViewHost.reading(needs: [
                ["id": 93, "title": "Choose the day of the move", "why": "", "todo": "", "raised": 0, "by": "manager",
                 "options": ["Friday", "Monday"], "answered": NSNull()]], features: []))
            let need = try #require(store.state?.needs.first)
            let holds = AnswerHolds()
            holds.wait = .seconds(60)
            let ends = Ends()
            let shown = PendingRequest(hub: store.hub, database: store.state?.db ?? "", client: store.installation,
                                       needID: 93, choice: 1, text: "Monday")
            let first: @MainActor () async -> Void = { while !ends.first { try? await Task.sleep(for: .milliseconds(10)) } }
            let second: @MainActor () async -> Void = { while !ends.second { try? await Task.sleep(for: .milliseconds(10)) } }
            holds.hold(need, store: store, shown: shown, go: first)
            holds.release(93)
            holds.hold(need, store: store, shown: shown, go: second)
            let waitsOnly = holds.held(need, in: store) != nil && holds.leaving(need, in: store) == nil
            holds.undo(need, store: store)
            let olderAgain = holds.held(need, in: store) == nil && holds.leaving(need, in: store) != nil
            holds.hold(need, store: store, shown: shown, go: second)
            holds.release(93)
            ends.first = true
            ViewHost.turn(0.5)
            let newerKept = holds.leaving(need, in: store) != nil && holds.busy
            ends.second = true
            let ended = ViewHost.turn(5) { holds.leaving(need, in: store) == nil && !holds.busy }
            return Presses(waitsOnly: waitsOnly, olderAgain: olderAgain, newerKept: newerKept, ended: ended)
        }
        #expect(seen.waitsOnly, "the new answer waits, and is not also on its way")
        #expect(seen.olderAgain, "its Undo shows the press that still runs")
        #expect(seen.newerKept, "the older press's end leaves the newer one on its way")
        #expect(seen.ended, "and the newer press's own end takes it off")
    }

    struct WindowSeen: Sendable {
        let asideStaysOut: Bool
        let comesBack: Bool
        let badge: Bool
        let cardOut: Bool
    }

    /// **What comes before a card's window is on the screen waits for it** (`NeedWindows.Shown`): the take-over card's
    /// step aside keeps the window off the screen until it comes back, and his answer held in the window makes it its
    /// badge. Bugs: the window's first turn put the card over the take-over card, and dropped the badge, so the card
    /// stood whole while his answer waited.
    @Test func whatComesBeforeTheWindowShowsWaitsForIt() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> WindowSeen in
            let store = ViewHost.store(try ViewHost.reading(needs: [
                ["id": 91, "title": "Choose the day of the move", "why": "", "todo": "", "raised": 0, "by": "manager",
                 "options": ["Friday", "Monday"], "answered": NSNull()],
                ["id": 92, "title": "Choose the colour", "why": "", "todo": "", "raised": 0, "by": "manager",
                 "options": ["Dark", "Orange"], "answered": NSNull()]], features: []))
            // the card's window opens in a room off every screen, never on his screen
            NeedWindows.room = NSRect(x: -40000, y: -40000, width: 1440, height: 900)
            defer { NeedWindows.room = nil }
            let needs = try #require(store.state?.needs)
            defer {
                for id in [91, 92] { NSApp.windows.first { $0.identifier?.rawValue == "need-window-\(id)" }?.close() }
            }
            NeedWindows.open(store: store, need: needs[0])
            let key = NeedWindows.Key(hub: store.hub, database: store.state?.db, id: 91)
            NeedWindows.stepAside(key)
            ViewHost.turn(1)
            let aside = NeedWindows.window(of: 91).map { !$0.isVisible } ?? false
            NeedWindows.comeBack(key)
            let back = ViewHost.turn(5) { NeedWindows.window(of: 91)?.isVisible == true }

            let holds = AnswerHolds.shared
            holds.wait = .seconds(60)
            defer {
                holds.undo(needs[1], store: store)
                holds.wait = .seconds(5)
            }
            holds.hold(needs[1], store: store, place: .window,
                       shown: PendingRequest(hub: store.hub, database: store.state?.db ?? "", client: store.installation,
                                             needID: 92, choice: 1, text: "Orange")) {}
            NeedWindows.open(store: store, need: needs[1])
            let badge = ViewHost.turn(5) {
                NeedWindows.window(of: 92)?.identifier?.rawValue == "need-window-badge-92"
                    && NeedWindows.window(of: 92)?.isVisible == true
            }
            let card = NSApp.windows.first { $0.identifier?.rawValue == "need-window-92" }
            return WindowSeen(asideStaysOut: aside, comesBack: back, badge: badge, cardOut: card?.isVisible == false)
        }
        #expect(seen.asideStaysOut, "the window stepped aside before its first turn stays off the screen")
        #expect(seen.comesBack, "and comes back when the take-over card closes")
        #expect(seen.badge && seen.cardOut, "an answer held in it makes its first turn the badge, with the card out")
        #expect(screen.stayedHis)
    }

    struct HoldsHardening: Sendable {
        let scopedOut: Bool
        let cancelledUnsent: Bool
        let olderRestored: Bool
        let ended: Bool
    }

    /// CLI-03 & CLI-08: AnswerHolds scopes pendingNeedIDs/laterPending by (hub, db), cancels all on 422, and restores
    /// an older still-running press when a newer press ends first.
    @Test func answerHoldsScopesPendingCancelsAllAndRestoresOlderPressOnReverseFinish() async throws {
        @MainActor final class Flags { var firstDone = false, secondDone = false, cancelledRan = false }
        let (seen, _) = try await ViewHost.onMainLoop { () -> HoldsHardening in
            let store1 = ViewHost.store(try ViewHost.reading(needs: [
                ["id": 93, "title": "Choose", "why": "", "todo": "", "raised": 0, "by": "manager",
                 "options": ["Friday", "Monday"], "answered": NSNull()]], features: []))
            let store2 = ViewHost.store(try ViewHost.reading(needs: [
                ["id": 93, "title": "Other hub", "why": "", "todo": "", "raised": 0, "by": "manager",
                 "options": ["Yes", "No"], "answered": NSNull()]], features: []))
            let need1 = try #require(store1.state?.needs.first)
            let holds = AnswerHolds()
            holds.wait = .seconds(60)
            let flags = Flags()
            let shown1 = PendingRequest(hub: store1.hub, database: store1.state?.db ?? "", client: store1.installation,
                                        needID: 93, choice: 1, text: "Monday")
            holds.hold(need1, store: store1, shown: shown1) { flags.cancelledRan = true }
            let scopedOut = holds.pendingNeedIDs(in: store1) == [93] && holds.pendingNeedIDs(in: store2).isEmpty
            holds.cancelAll(in: store1)
            ViewHost.turn(0.1)
            let cancelledUnsent = holds.held(need1, in: store1) == nil && !flags.cancelledRan

            // Reverse finish order: press 2 finishes before press 1; press 1 must remain visible in `leaving`.
            let first: @MainActor () async -> Void = { while !flags.firstDone { try? await Task.sleep(for: .milliseconds(10)) } }
            let second: @MainActor () async -> Void = { while !flags.secondDone { try? await Task.sleep(for: .milliseconds(10)) } }
            holds.hold(need1, store: store1, shown: shown1, go: first)
            holds.release(93)
            holds.hold(need1, store: store1, shown: shown1, go: second)
            holds.release(93)
            flags.secondDone = true
            ViewHost.turn(0.3)
            let olderRestored = holds.leaving(need1, in: store1) != nil && holds.busy
            flags.firstDone = true
            let ended = ViewHost.turn(5) { holds.leaving(need1, in: store1) == nil && !holds.busy }
            return HoldsHardening(scopedOut: scopedOut, cancelledUnsent: cancelledUnsent,
                                  olderRestored: olderRestored, ended: ended)
        }
        #expect(seen.scopedOut, "pendingNeedIDs(in:) isolates holds by hub and database")
        #expect(seen.cancelledUnsent, "cancelAll(in:) drops waiting holds without running go")
        #expect(seen.olderRestored, "when a newer press ends first, the older still-running press is restored")
        #expect(seen.ended, "and clears once the older press also finishes")
    }

    /// CLI-09: NeedWindows preserves `.aside` across `.preparing(.badge)` -> Undo (`becomeCard`) and `.aside` -> `.badge` -> Undo.
    @Test func needWindowStaysAsideAcrossBadgeAndUndoUntilComeBack() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (hiddenAfterPrepUndo: Bool, hiddenAfterAsideBadgeUndo: Bool, visibleAfterComeBack: Bool) in
            let store = ViewHost.store(try ViewHost.reading(needs: [
                ["id": 94, "title": "Take-over test", "why": "", "todo": "", "raised": 0, "by": "manager",
                 "options": ["Friday", "Monday"], "answered": NSNull()]], features: []))
            NeedWindows.room = NSRect(x: -40000, y: -40000, width: 1440, height: 900)
            defer { NeedWindows.room = nil }
            let need = try #require(store.state?.needs.first)
            defer { NSApp.windows.first { $0.identifier?.rawValue == "need-window-94" }?.close() }
            let holds = AnswerHolds.shared
            holds.wait = .seconds(60)
            defer { holds.undo(need, store: store); holds.wait = .seconds(5) }
            let shown = PendingRequest(hub: store.hub, database: store.state?.db ?? "", client: store.installation,
                                       needID: 94, choice: 1, text: "Monday")
            // 1. Open while held -> .preparing(.badge), then stepAside, then Undo -> must stay hidden.
            holds.hold(need, store: store, place: .window, shown: shown) {}
            NeedWindows.open(store: store, need: need)
            let key = NeedWindows.Key(hub: store.hub, database: store.state?.db, id: 94)
            NeedWindows.stepAside(key)
            holds.undo(need, store: store)
            ViewHost.turn(0.6)
            let hiddenAfterPrepUndo = NeedWindows.window(of: 94)?.isVisible != true

            // 2. While still aside, hold again (.badge(aside: true)) and Undo -> must STILL stay hidden.
            holds.hold(need, store: store, place: .window, shown: shown) {}
            ViewHost.turn(0.2)
            holds.undo(need, store: store)
            ViewHost.turn(0.4)
            let hiddenAfterAsideBadgeUndo = NeedWindows.window(of: 94)?.isVisible != true

            // 3. Only comeBack reveals the card.
            NeedWindows.comeBack(key)
            let visibleAfterComeBack = ViewHost.turn(5) { NeedWindows.window(of: 94)?.isVisible == true }
            return (hiddenAfterPrepUndo, hiddenAfterAsideBadgeUndo, visibleAfterComeBack)
        }
        #expect(seen.hiddenAfterPrepUndo, "stepAside on .preparing(.badge) followed by Undo stays off screen")
        #expect(seen.hiddenAfterAsideBadgeUndo, "becomeBadge + Undo while aside stays off screen")
        #expect(seen.visibleAfterComeBack, "comeBack restores the window")
        #expect(screen.stayedHis)
    }
}
