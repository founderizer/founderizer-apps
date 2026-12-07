import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **The state machines of Settings' sections, with no window and no hub**: each test drives one machine through the
/// path where its flags used to disagree, and names the bug that it catches. Example values only. A mutating call is made
/// before its `#expect`, which takes none.
@MainActor struct SettingsStateMachinesTests {
    // MARK: Default models (`DefaultModelSaves`)

    /// A saved value that no page read after its answer holds shows "Changed elsewhere" by the rows' clock alone, and a
    /// page read before the answer decides nothing. The bugs: the 10-second check ran only when a page with other defaults
    /// came, so an unchanged page left the row on his value for ever; and when the read after a save failed, the clock
    /// marked a save that went "Changed elsewhere", against the page from before the save.
    @Test func aSavedDefaultThatNoPageHoldsEndsByTheClock() {
        var saves = DefaultModelSaves()
        let opus = ModelDefault(model: "opus"), at = Date(timeIntervalSince1970: 1000)
        let before = at.addingTimeInterval(-5), after = at.addingTimeInterval(1)
        let drains = saves.choose("claude", opus)
        let newer = saves.answered("claude", opus, at: at)
        #expect(drains && !newer)
        #expect(saves.mark("claude") == .saved && saves.shown("claude", page: nil) == opus)
        #expect(saves.deadline == at.addingTimeInterval(DefaultModelSaves.markSeconds))
        saves.tick(now: at.addingTimeInterval(3), defaults: [:], read: before)
        #expect(saves.mark("claude") == nil, "Saved goes after its 3 seconds")
        #expect(saves.shown("claude", page: nil) == opus, "the row keeps his value while it waits for a page")
        var unread = saves
        saves.tick(now: saves.deadline ?? .distantFuture, defaults: [:], read: after)
        #expect(saves.mark("claude") == .changedElsewhere, "an unchanged page read after the answer ends the row")
        #expect(saves.shown("claude", page: ModelDefault(model: "sonnet")) == ModelDefault(model: "sonnet"))
        #expect(saves.deadline == nil, "no clock runs on for a row that has ended")
        unread.tick(now: unread.deadline ?? .distantFuture, defaults: [:], read: before)
        #expect(unread.mark("claude") == nil && unread.shown("claude", page: nil) == opus,
                "a page read before the answer decides nothing: the row keeps his value")
        #expect(unread.deadline == nil, "and waits for a newer page with no clock")
        unread.settle([:], now: at.addingTimeInterval(12))
        #expect(unread.mark("claude") == .changedElsewhere, "a page that comes after the answer decides")
    }

    /// A pick while a save is on its way goes after it, and only the newest answer marks the row; a save with no answer
    /// goes again as the same request. The bug: two drains or a lost pick sent values out of order.
    @Test func aPickDuringASaveGoesNextAndTryAgainSendsTheSameRequest() {
        var saves = DefaultModelSaves()
        var ids = ["first", "second", "third"].makeIterator()
        saves.newID = { ids.next() ?? "more" }
        let opus = ModelDefault(model: "opus"), sonnet = ModelDefault(model: "sonnet")
        let first = saves.choose("claude", opus)
        let second = saves.choose("claude", sonnet)
        #expect(first && !second, "no second drain while one sends")
        let next = saves.answered("claude", opus, at: .now)
        #expect(next, "the newer pick goes next")
        #expect(saves.rows["claude"] == .sending(sent: sonnet, requestID: "second", next: nil))
        let more = saves.failed("claude", sonnet, .unanswered("second"))
        #expect(!more && saves.mark("claude")?.failure != nil && saves.shown("claude", page: opus) == opus)
        let retried = saves.retry("claude")
        #expect(retried && saves.rows["claude"] == .sending(sent: sonnet, requestID: "second", next: nil))
        let twice = saves.retry("claude")
        #expect(!twice, "no Try again while it sends")
        saves.settle(["claude": opus])
        #expect(saves.rows["claude"] != nil, "a page never ends a save on its way")
    }

    // MARK: General's first readings (`GeneralReadGate`)

    /// The answer on one hub opens General on that hub only. The bug: `answered` stayed true after a switch of hub, so
    /// the new hub's sections came one by one instead of in one frame.
    @Test func generalWaitsAgainOnAnotherHub() {
        var gate = GeneralReadGate.idle
        let one = "http://127.0.0.1:1/general/x", two = "http://127.0.0.1:2/general/x"
        gate.ask(one)
        gate.answer(one)
        #expect(gate.answered(one) && !gate.answered(two) && gate.since(two) == nil)
        gate.ask(two)
        gate.answer(one)
        #expect(!gate.answered(two) && gate.since(two) != nil, "a round of the hub before opens nothing")
        let since = gate.since(two)
        gate.ask(two)
        #expect(gate.since(two) == since, "a new generation of the same hub is no new visit")
    }

    // MARK: Your profile (`SavedTextEdit`)

    /// The 3 seconds of a save's Saved end that save's mark only. The bug: the timer of an earlier save cleared the
    /// Saved of a later one, and an older save's end changed the row.
    @Test func anEarlierSaveNeitherEndsNorChangesALaterOne() {
        var edit = SavedTextEdit()
        edit.begin("Ada")
        let first = edit.send("Ada L")
        let firstTaken = edit.succeeded(first, focused: false)
        let second = edit.send("Ada Lovelace")
        let lateFailure = edit.failed(first, "late", kept: "Ada", focused: false)
        let secondTaken = edit.succeeded(second, focused: false)
        #expect(firstTaken && !lateFailure && secondTaken, "an older save says nothing")
        edit.fade(first)
        #expect(edit.mark == .saved, "the earlier timer leaves the later Saved")
        edit.fade(second)
        #expect(edit.mark == nil && edit.base == nil)
    }

    /// A check that refuses a newer value while a save is on its way keeps that save: its failure shows, and his value
    /// goes again; its success ends the save and leaves his refused value and the check's words, with the cursor in
    /// the field or not; after he typed back a value with nothing new, its success shows Saved, as for any save. The
    /// bugs: the check's mark took the save's place, so the save's failure said nothing, the field kept the edit that
    /// began from his value, and the same value typed again counted as no change and never went; a save that ended well
    /// wrote its value over his refused value, or showed Saved beside it (also only while the cursor was in the field);
    /// a save that ended well stayed on its way, so `pending` stayed true and its edit never ended; after he typed back,
    /// a save that ended well showed no Saved and kept its edit, so a value that the fleet got later did not show.
    @Test func aRefusedEditKeepsTheSaveOnItsWay() {
        var edit = SavedTextEdit()
        edit.begin("Alex")
        let first = edit.send("Ada")
        edit.refuse("Use letters and spaces only.")
        #expect(edit.mark == .failed("Use letters and spaces only.") && edit.pending, "the check's words, and the save goes on")
        let shows = edit.failed(first, "The hub has not answered.", kept: "Alex", focused: true)
        #expect(!shows && edit.mark == .failed("The hub has not answered."), "that save's failure shows")
        #expect(edit.base == "Alex", "the edit begins again from the hub's value, so his value is new and goes again")
        let words = "Use letters and spaces only."
        for focused in [false, true] {
            var taken = SavedTextEdit()
            taken.begin("Alex")
            let sent = taken.send("Ada")
            taken.refuse(words)
            let writes = taken.succeeded(sent, focused: focused)
            #expect(!writes && taken.mark == .failed(words) && taken.base == "Ada",
                    "a save that ends well leaves his refused value and the check's words, with no Saved (cursor: \(focused))")
            #expect(taken.save == .failed(words) && !taken.pending, "and that save has ended (cursor: \(focused))")
            var back = SavedTextEdit()
            back.begin("Alex")
            let backSent = back.send("Ada")
            back.refuse(words)
            let shown = back.unchanged(focused: focused)        // he typed back "Ada": nothing new of his
            let showsSaved = back.succeeded(backSent, focused: focused)
            #expect(!shown && back.save == .saved(backSent) && showsSaved == !focused,
                    "after he typed back, a save that ends well shows Saved (cursor: \(focused))")
            #expect((back.base == nil) == !focused, "and with no cursor its edit ends (cursor: \(focused))")
        }
    }

    // MARK: Your devices (`DevicesFlow`)

    /// No second write starts while one is on its way, also after a Cancel that closed its form or its confirmation, and
    /// a write's end keeps what he chose meanwhile. The bugs: Add device checked only that the hub took writes, so a second
    /// press made a second code; Cancel under "Removing…" did nothing; Cancel of the form during its save let a second
    /// write start beside the first, whose end then closed or unlocked the newer form.
    @Test func devicesStartNoSecondWrite() {
        var flow = DevicesFlow.idle
        let began = flow.beginNewCode()
        #expect(began && flow.busy)
        let again = flow.beginNewCode(), form = flow.openForm(), code = flow.beginCode("phone"), ask = flow.askRemove("phone")
        #expect(!again && !form && !code && !ask, "nothing else starts while a code is on its way")
        let made = DevicesFlow.Code(code: "ABCD-EFGH", expires: 2000)
        flow.endNewCode(made)
        #expect(flow.newPhone == made && !flow.busy)
        let asked = flow.askRemove("phone")
        #expect(asked && flow.newPhone == nil, "one thing open at a time")
        let removing = flow.beginRemove("phone")
        flow.cancelRemove()
        let codeWhileRemoving = flow.beginCode("phone")
        #expect(removing && flow.confirming == nil, "Cancel closes the confirmation of a removal on its way")
        #expect(flow.removingDevice == "phone" && flow.busy && !codeWhileRemoving, "the removal goes on, and its row waits")
        flow.endRemove("phone", removed: false)
        #expect(flow == .idle, "the end of a removal does not open a confirmation that he closed")
        let opened = flow.openForm(), saving = flow.beginSave()
        flow.cancelForm()
        let reopened = flow.openForm(), codeWhileSaving = flow.beginCode("phone")
        #expect(opened && saving && flow.draft == nil, "Cancel closes the form of a device on its way")
        #expect(flow.busy && !reopened && !codeWhileSaving, "no second write starts while the first one goes on")
        flow.endSave(saved: false)
        #expect(flow == .idle, "the end of a save does not open a form that he closed")
        flow.endCode("phone", made)
        #expect(flow == .idle, "the end of a write that did not start opens nothing")
    }

    // MARK: Apps (`AppsFirstRead`)

    /// A failed first read of one hub generation says nothing of the next one. The bug: `unread` and `unreadSince` lived
    /// across hubs, so another hub's page said at once that it could not read the resources.
    @Test func aFailedFirstReadSaysNothingOfAnotherHub() {
        var first = AppsFirstRead()
        let one = "http://127.0.0.1:1\na", two = "http://127.0.0.1:2\nb", at = ContinuousClock.now
        first.begin(one)
        first.answered(one, listsWait: true, now: at)
        first.answered(one, listsWait: true, now: at.advanced(by: .seconds(3)))
        #expect(first.failingSince(one) == at, "the retries keep the first failure's moment")
        first.begin(two)
        #expect(first.failingSince(two) == nil && !first.appRead(two))
        first.answered(one, listsWait: false)
        #expect(!first.appRead(two), "an answer of the hub before reads nothing here")
        first.answered(two, listsWait: false)
        #expect(first.appRead(two) && first.failingSince(two) == nil)
    }

    // MARK: Google Connect (`GoogleConnecting.Phase`)

    /// Only the notice's Continue starts a Connect, once; the step that saves cannot stop; a Connect that is not the one
    /// that runs changes nothing. The bug: the task was cleared before the save to hide Cancel, and `start` checked only
    /// that task, so a second Connect could start beside the first.
    @Test func oneConnectAtATimeFromTheNoticeOnly() {
        var phase = GoogleConnecting.Phase.idle
        let unasked = phase.proceed()
        #expect(unasked == nil, "no Connect without the notice")
        phase.ask()
        let consent = phase.proceed(), second = phase.proceed()
        #expect(consent != nil && second == nil, "one Continue, one consent")
        let running = Task<Void, Never> {}, other = Task<Void, Never> {}
        phase.started(running)
        phase.ask()
        let beside = phase.proceed()
        #expect(beside == nil, "no notice, so no second Connect, while one runs")
        phase.advance(.browser(hint: nil), of: running)
        #expect(phase.cancellable == running)
        phase.advance(.saving, of: running)
        #expect(phase.cancellable == nil, "the save to the hub cannot stop")
        phase.end(.init(text: "other", warning: true), of: other)
        #expect(phase == .connecting(.saving, task: running))
        phase.end(.init(text: "done", warning: false), of: running)
        #expect(phase == .ended(.init(text: "done", warning: false)))
    }

    // MARK: Turn on (`ConnectSwitchModel.Phase`)

    /// The answer of a token pasted on an earlier opening of the key page writes nothing on the page that is open now.
    /// The bug: Back left `preparing` set, and the new page's title moved for a paste it never got.
    @Test func anEarlierKeyPageWritesNothingOnTheOpenOne() {
        var phase = ConnectSwitchModel.Phase.keyPage(.init(opening: 1, preparing: true))
        phase = .idle                                     // Back
        phase = .keyPage(.init(opening: 2))               // Turn on again
        phase.onKeyPage(1) { $0.failure = "late"; $0.preparing = true }
        #expect(phase.keyPage == .init(opening: 2))
        #expect(phase.run == .keyPage)
    }

    // MARK: Connected apps (`ConnectVisit`)

    private func state(on: Bool = true, connections: [Int] = []) throws -> ConnectState {
        let list = connections.map { ["id": $0, "name": "App", "level": "read", "created": 1] as [String: Any] }
        let fields: [String: Any] = ["db": "example", "on": on, "address": "https://hub.example.com/mcp", "connections": list]
        return try JSONDecoder().decode(ConnectState.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    /// Every start again clears the whole visit. The bug: four reset paths cleared four different subsets, so a code,
    /// a level or a confirmation of the visit before stood on the next one.
    @Test func aRestartLeavesNothingOfTheVisitBefore() throws {
        var visit = ConnectVisit()
        visit.answered(try state(connections: [7]), at: 100)
        visit.choose("act")
        visit.received(.init(code: "ABCD", level: "act", expires: 200, known: [7]))
        visit.confirm(.turnOff)
        visit.unanswered(keepsReading: true)
        #expect(visit.isOld && visit.made != nil)
        let number = visit.number
        visit.restart()
        #expect(visit.number == number + 1)
        #expect(visit.state == nil && visit.code == .unasked && visit.level == "read")
        #expect(visit.confirmingRevoke == nil && !visit.confirmingOff)
        #expect(visit.request == nil && visit.shortRounds == 0)
    }

    /// Revoke's confirmation and Turn off's stay open side by side, each in its own group, and a read that the hub
    /// refused closes both. The bugs: a Revoke closed Turn off's confirmation, and the reverse; the error path cleared
    /// Revoke's only, so Turn off's confirmation came back with the next reading.
    @Test func aRefusedReadClosesEveryConfirmation() throws {
        var visit = ConnectVisit()
        visit.answered(try state(connections: [7]), at: 100)
        visit.confirm(.turnOff)
        visit.confirm(.revoke(7))
        #expect(visit.confirmingRevoke == 7 && visit.confirmingOff, "Revoke leaves Turn off's confirmation open")
        visit.closeRevoke()
        visit.confirm(.revoke(7))
        visit.closeTurnOff()
        visit.confirm(.turnOff)
        #expect(visit.confirmingRevoke == 7 && visit.confirmingOff, "Turn off leaves Revoke's confirmation open")
        visit.unanswered(keepsReading: false)
        #expect(visit.confirmingRevoke == nil && !visit.confirmingOff && visit.state == nil)
    }

    /// A code request of the visit before holds no new visit back. The bug: `reset` kept `making`, so the new hub's
    /// first code waited for the old hub's answer, however long that took.
    @Test func aRequestOfTheVisitBeforeHoldsNothingBack() {
        var visit = ConnectVisit()
        let old = visit.beginRequest(), beside = visit.beginRequest()
        #expect(old != nil && beside == nil, "one request at a time in a visit")
        visit.askFirst()
        visit.restart()
        let new = visit.beginRequest()
        #expect(new != nil && new != old)
        visit.endRequest(old ?? -1)
        let again = visit.again(old ?? -1)
        #expect(visit.request?.visit == new && !again, "the old request's end leaves the new one")
    }
}
