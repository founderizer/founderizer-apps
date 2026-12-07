import AppKit
import FleetCore
import Foundation
import SwiftUI
import Testing
@testable import Founderizer

/// **The explicit states of the window, a chat, a task's card and their parts keep what he depends on** (`MarkCard`,
/// `NotifySwitch`, `ArtifactShown`, `FailingReads`, `ConversationShows`, `PauseWrite`, `ConversationsPage.Shown`,
/// `MachinesRead`, `OutcomeForm`, `BadgePlaces`, `FilePresses`, `PictureRead`, `ChatRows`, `ChatSends`, `ShellMode`,
/// `ChatPlace`, `CaretWait`, `ResentKeys`, and the card that waits for its window, `FleetModalAnchor.ModalHolder`).
/// Each test names the bug that it catches. Example names only; no test reads a hub.
@Suite(.serialized, .timeLimit(.minutes(10))) struct ShellStateMachinesTests {
    private static func output(_ path: String) throws -> CheckedArtifact {
        try JSONDecoder().decode(CheckedArtifact.self, from: Data("""
            {"path": "outputs/\(path)", "commit": "\(String(repeating: "a", count: 40))",
             "sha256": "\(String(repeating: "b", count: 64))", "bytes": 3, "mime": "text/plain"}
            """.utf8))
    }

    /// The bug: a card that he closed with a click came back 350 ms after the pointer came, and the wait of a first
    /// visit of the pointer opened the card of a second visit early.
    @Test func aMarksCardOpensOnlyForTheWaitThatRunsNow() {
        var card = MarkCard()
        card.pointer(inside: true)
        let first = card.wait
        card.pressed(); card.pressed()                     // a click keeps it, a second click closes it
        if let first { card.rested(first) }
        #expect(!card.shown && card.wait == nil, "the wait of the pointer that is still on the mark opens nothing")
        card.pointer(inside: false); card.pointer(inside: true)
        if let first { card.rested(first) }
        #expect(!card.shown, "the first visit's wait is not the second visit's")
        if let second = card.wait { card.rested(second) }
        #expect(card.shown)
        card.pressed(); card.pointer(inside: false)
        #expect(card.shown, "a click keeps it when the pointer leaves")
    }

    /// The bug: the system's words of a failure that was over stayed behind the next line of the switch, and a second
    /// press while macOS was asked began a second question.
    @Test func theNotifySwitchKeepsNoCauseOfAnEarlierFailure() {
        var phase = NotifySwitch.off(nil)
        let began = phase.pressed(), again = phase.pressed()
        #expect(began && !again && phase.asking && !phase.enabled)
        phase.settled(on: false, problem: .init(words: "Notifications are unavailable.", cause: "The daemon did not answer."))
        #expect(phase.problem?.cause == "The daemon did not answer.")
        _ = phase.pressed()
        phase.settled(on: true)
        phase.undelivered("A notification could not be delivered.")
        #expect(phase == .on(.init(words: "A notification could not be delivered.", cause: nil)))
        _ = phase.pressed()
        #expect(phase.enabled, "the switch draws as it was while the press is on its way")
        phase.settled(on: false)
        #expect(phase == .off(nil))
    }

    /// The bugs: Close of a file, or Cancel of one on its way, kept the list, and the button said "Reload outputs"
    /// where he had "View outputs"; the answer of a read that he cancelled still showed; a file of another task's list
    /// opened under this task.
    @Test func theCheckedOutputsGoAtCloseAndDropWhatHeLeft() throws {
        let file = try Self.output("a.txt"), other = try Self.output("b.txt")
        let task = ArtifactContext(hub: URL(string: "http://127.0.0.1:9")!, database: "d", taskID: 1)
        let next = ArtifactContext(hub: URL(string: "http://127.0.0.1:9")!, database: "d", taskID: 2)
        var shown = ArtifactShown<Int>()
        let listing = shown.list(task)
        shown.listed([file, other], read: listing)
        let first = shown.view(file, in: task)
        let cancelled = try #require(first)
        shown.close()                                       // Cancel of the file on its way
        #expect(!shown.listed && shown.files.isEmpty && shown.text == nil && !shown.busy && shown.error == nil,
                "Cancel takes the list away, and the button says View outputs again")
        let again = shown.list(task)
        shown.listed([file, other], read: again)
        let second = shown.view(other, in: task)
        let read = try #require(second)
        shown.opened(.text(file, "late"), read: cancelled)  // the cancelled read answers while another is on its way
        #expect(shown.busy && shown.text == nil, "the answer of a read that he cancelled never shows")
        shown.opened(.picture(other, 7), read: read)
        #expect(shown.picture == 7 && shown.text == nil && shown.selected == other && shown.files.count == 2)
        shown.close()
        #expect(!shown.listed && shown.files.isEmpty && shown.selected == nil && shown.picture == nil, "Close takes the list away")
        let last = shown.list(task)
        shown.listed([file, other], read: last)
        let foreign = shown.view(file, in: next)
        #expect(foreign == nil && shown.listed, "another task's section has no list of this one")
        let third = shown.view(file, in: task)
        let stale = try #require(third)
        shown.openFailed("Reload checked outputs.", listGone: true, read: stale)
        #expect(!shown.listed && shown.error == "Reload checked outputs.")
    }

    /// The bugs: a page's failed reads lost the moment of the first of them; the record's place showed the empty card
    /// before its first read; the answer of a Pause that outlived its page was kept under another conversation.
    @Test func aConversationsReadsAndItsPauseAreItsOwn() {
        var reads = FailingReads.none
        let first = ContinuousClock.now
        reads.failed("The hub did not answer.", at: first)
        reads.failed("The hub refused.", at: first + .seconds(9))
        #expect(reads == .since(first, words: "The hub refused."))
        #expect(ConversationShows.of(read: false, items: false, said: nil, hubAnswers: true) == .loading)
        #expect(ConversationShows.of(read: false, items: false, said: nil, hubAnswers: false) == .unavailable(nil))
        #expect(ConversationShows.of(read: true, items: false, said: "x", hubAnswers: true) == .empty)
        #expect(ConversationShows.of(read: true, items: true, said: "x", hubAnswers: false) == .chat)
        var write = PauseWrite.idle
        let began = write.begin(1), second = write.begin(2)
        #expect(began && !second)
        write = .idle                                       // the page went to another conversation
        let kept = write.ended(1, refused: "Not allowed.")
        #expect(!kept && write == .idle, "the answer of the page before changes nothing")
        var list = ConversationsPage.Shown.everybody
        list.choose(4); list.choose(5)
        list.read(.current([], at: 1), of: 4)
        guard case .one(5, .loading) = list else { Issue.record("the reading of the person chosen before was kept"); return }
    }

    /// The bug: the words of one hub's failed read of the machines, and its "Reading…", stood on the next fleet's row.
    @Test func thePanelsMachineReadStartsOverWithItsFleet() {
        var read = MachinesRead()
        read.begins(in: "hub/a"); read.wentOn(); read.failed("Server access is unavailable.")
        read.begins(in: "hub/a")
        #expect(read.error != nil, "a reading that comes back keeps the visit's last answer")
        read.begins(in: "hub/b")
        #expect(read.error == nil && !read.ended && !read.slow)
        read.answered(); read.wentOn()
        #expect(read.ended && !read.slow, "a second that ends after the answer says nothing")
    }

    /// The bug: the receipt of a save that he left with Cancel closed the check of another result, opened meanwhile.
    @Test func aSavedFindingClosesOnlyItsOwnCheck() throws {
        let outcome = try JSONDecoder().decode(TaskOutcome.self, from: Data("""
            {"id": 3, "task": 9, "attempt": 1, "title": "Send the invoice", "kind": "tool", "state": "unknown"}
            """.utf8))
        var form: OutcomeForm? = OutcomeForm(outcome: outcome, number: 2, saving: true)
        form.saved(1, went: true)
        #expect(form?.number == 2 && form?.saving == true)
        form.saved(2, went: false)
        #expect(form?.saving == false)
        form.saved(2, went: true)
        #expect(form == nil)
    }

    /// The bug: after one change of width a live row measured a hidden copy of its words at each update until the
    /// pointer left it, also when the width was the renderer's again.
    @Test func aLiveRowsBadgesTakeTheRenderersPlacesBackAtItsWidth() {
        var places = BadgePlaces()
        places.stands(from: 600, to: 600, redraws: false)
        places.stands(from: 600, to: 640, redraws: false)
        #expect(places.moved)
        places.stands(from: 640, to: 600, redraws: false)
        #expect(!places.moved)
        places.stands(from: 600, to: 640, redraws: true); places.stands(from: 640, to: 600, redraws: true)
        #expect(places.moved, "a renderer that draws on may have drawn at another width: the copy stays")
        places.left()
        #expect(places == BadgePlaces())
    }

    /// The bugs: a new fleet's file said "Saved to Downloads" for the other fleet's file of the same number; the two
    /// presses of a double click opened one file twice, side by side; a tile kept "Not loaded" for the next picture,
    /// and the first of two reads to end said that none was on its way.
    @Test func aFilesPressesAndAPicturesReadAreOfOneFleetAndOnePicture() {
        var presses = FilePresses()
        let opens = presses.opens(7, in: 1), twice = presses.opens(7, in: 1)
        let saves = presses.saves(7, in: 1), again = presses.saves(7, in: 1)
        #expect(opens && !twice && saves && !again)
        presses.saved(7, went: true, in: 1)
        #expect(presses.saved(7, in: 1) && !presses.saved(7, in: 2))
        let next = presses.saves(7, in: 2)
        presses.saved(7, went: true, in: 1)                 // the other fleet's save ends late
        #expect(next && !presses.saved(7, in: 2))
        var read = PictureRead()
        read.mark(tiled: true, "1 a"); read.wentOn("1 a")
        let start = ContinuousClock.now
        let own = read.begins("1 a", at: start), pressed = read.begins("1 a", at: start + .seconds(1))
        read.ended(own, "1 a")
        #expect(read.rereadSince == start, "the read that ↻ began is still on its way")
        read.ended(pressed, "1 a")
        #expect(read.rereadSince == nil && read.tiled)
        #expect(read.of("2 a") == PictureRead().of("2 a"), "another picture starts over")
        read.ended(own, "2 a")
        #expect(read.key == "1 a", "the end of another picture's read changes nothing")
    }

    /// The bugs: a chat whose first rows did not fill its room let its bottom go a step early; the words that the hub
    /// refused, another fleet's words and the answers of answered requests stayed for as long as the chat's view.
    @Test func aChatsRowsAndItsWordsOnTheirWayGoInTheirOrder() throws {
        var rows = ChatRows.first(15)
        rows.grow(fill: 20, by: 15, of: 60)
        #expect(rows == .first(35) && rows.keepsBottom)
        rows.grow(fill: 20, by: 15, of: 40)
        #expect(rows == .last && rows.growing == nil && rows.keepsBottom)
        rows.settled()
        #expect(rows == .whole && !rows.keepsBottom)
        var short = ChatRows.first(15)
        short.fits(); short.grow(fill: 0, by: 15, of: 60)
        #expect(short == .last)
        let hub = try #require(URL(string: "http://127.0.0.1:9"))
        let message = PendingRequest(hub: hub, database: "d", client: "c", text: "Hello")
        let answer = PendingRequest(hub: hub, database: "d", client: "c", needID: 4, text: "Yes")
        let old = PendingRequest(hub: hub, database: "d", client: "c", needID: 5, text: "No")
        var sends = ChatSends()
        sends.went(message)
        let new = sends.answered(4, with: answer), seen = sends.answered(4, with: answer)
        _ = sends.answered(5, with: old)
        #expect(new && !seen)
        sends.keep(hub: hub, database: "d", refused: [message.requestID], answered: [5])
        #expect(sends.message == nil && Array(sends.answers.keys) == [4])
        sends.keep(hub: hub, database: "e", refused: [], answered: [])
        #expect(sends == ChatSends())
    }

    /// The bugs: the window asked whether a chat's box shows in another order than it drew, so a key typed under a
    /// wizard went into a box that did not show; a hub's first answer closed the search card as another fleet.
    @Test func theWindowDrawsAndAsksInOneOrder() throws {
        #expect(ShellMode.of(launched: false, hasState: false, firstRun: true, welcome: true, fills: true) == .launching)
        #expect(ShellMode.of(launched: true, hasState: false, firstRun: true, welcome: true, fills: true) == .firstRun)
        #expect(ShellMode.of(launched: true, hasState: true, firstRun: false, welcome: true, fills: true) == .welcome)
        #expect(ShellMode.of(launched: true, hasState: true, firstRun: false, welcome: false, fills: true) == .wizard)
        #expect(ShellMode.of(launched: false, hasState: true, firstRun: false, welcome: false, fills: false) == .main)
        #expect(ChatPlace.of(setup: true, account: true, starting: true) == .setup)
        #expect(ChatPlace.of(setup: false, account: true, starting: true) == .account)
        #expect(ChatPlace.of(setup: false, account: false, starting: true) == .starting)
        #expect(ChatPlace.of(setup: false, account: false, starting: false) == .chat)
        #expect(WizardEsc(back: false, first: true).closes && !WizardEsc(back: true, first: true).closes && !WizardEsc().closes)
        let hub = try #require(URL(string: "http://127.0.0.1:9")), other = try #require(URL(string: "http://[::1]:9"))
        let first = FleetKey(hub: hub, database: nil), fleet = FleetKey(hub: hub, database: "a")
        #expect(!fleet.isAnotherFleet(than: first) && FleetKey(hub: hub, database: "b").isAnotherFleet(than: fleet))
        #expect(FleetKey(hub: other, database: "a").isAnotherFleet(than: fleet))
    }

    /// The bugs: a key held with no wait stayed for the next wait of any field; the Return of words typed for one chat
    /// sent them in the chat that opened meanwhile; a wait that another one ended sent its keys a second time; and the
    /// times of keys that never came back stayed for good.
    @Test func typedKeysWaitForOneFieldAndGoOnce() {
        var wait = CaretWait<String>()
        let alone = wait.join("x")
        #expect(!alone && wait.keys.isEmpty, "no key waits with no wait")
        let none = wait.begin(.box("nova"), draft: "", isReturn: { $0 == "\r" })
        #expect(none == nil, "nothing to wait for")
        let first = wait.begin(.clarify(7), draft: "", with: "h", isReturn: { $0 == "\r" })
        let joined = wait.join("i"), sent = wait.join("\r")
        #expect(first != nil && joined && sent)
        let same = wait.begin(.clarify(7), draft: "", with: "!", isReturn: { $0 == "\r" })
        #expect(same == nil && wait.keys == ["h", "i", "\r", "!"])
        let second = wait.begin(.box("nova"), draft: "Hello", with: "y", isReturn: { $0 == "\r" })
        #expect(wait.field == .box("nova") && wait.keys == ["h", "i", "!", "y"])
        let late = wait.end(first ?? 0)
        #expect(late.isEmpty, "the wait that another one ended has no keys to send")
        let keys = wait.end(second ?? 0)
        #expect(keys == ["h", "i", "!", "y"] && wait.field == nil && wait.keys.isEmpty)
        var resent = ResentKeys()
        resent.sent([1.0, 1.5], now: 2)
        let once = resent.take(1.0), twice = resent.take(1.0)
        resent.sent([40], now: 41)
        #expect(once && !twice && resent.times == [40], "a key that never came back goes with the next keys")
    }

    /// The bug: a card that was dismissed while its anchor stood in no window still came over the window a turn after
    /// the anchor had one, with nothing left that could close it.
    @Test func aCardDismissedBeforeItsAnchorHasAWindowNeverShows() async throws {
        struct Seen: Sendable { let waited: Bool, dropped: Bool, cards: Int, shown: Int }
        let (seen, screen) = try await ViewHost.onMainLoop { () -> Seen in
            let holder = FleetModalAnchor.ModalHolder(), kept = FleetModalAnchor.ModalHolder()
            holder.show(AnyView(Color.clear), dismiss: {})
            kept.show(AnyView(Color.clear), dismiss: {})
            let waited = holder.holdsCard
            holder.show(nil, dismiss: {})
            let room = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            room.addSubview(holder)
            let window = ViewHost.window(showing: room, size: NSSize(width: 300, height: 200))
            defer { ViewHost.close(window) }
            ViewHost.turn(1)
            let cards = window.childWindows?.count ?? 0
            // the same steps without the dismiss: the card that waited shows once its anchor has a window
            room.addSubview(kept)
            ViewHost.turn(5) { window.childWindows?.isEmpty == false }
            let shown = window.childWindows?.count ?? 0
            kept.show(nil, dismiss: {})
            ViewHost.turn(5) { window.childWindows?.isEmpty != false }
            return Seen(waited: waited, dropped: !holder.holdsCard, cards: cards, shown: shown)
        }
        #expect(seen.waited && seen.dropped && seen.cards == 0, "the dismissed card came over the window")
        #expect(seen.shown == 1, "a card that still waits shows once its anchor has a window")
        #expect(screen.stayedHis)
    }
}
