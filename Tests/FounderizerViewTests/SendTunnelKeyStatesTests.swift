import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// The closed states under Report a problem, Screen Sharing, the take-over card's keys, the live desktop view and the
/// switch of error reports. Each test names the bug that it catches: a state that an old flag let stand beside another.
@MainActor struct SendTunnelKeyStatesTests {
    /// **A send's reference stands until the next send or a new text of an agent or the app** (`ReportSend`). The bug:
    /// the reference of the send before stood under "Sending…" or over a failure of the next send; or an end landed on
    /// an attempt that was not its own. His own typing calls nothing here, so the line and Done stay his to read.
    @Test func aReferenceNeverStandsBesideTheNextSendOrAnotherText() throws {
        var send = ReportSend.idle
        let firstRaw = send.begin()
        let first = try #require(firstRaw)
        let concurrent = send.begin()
        #expect(concurrent == nil)                                       // one send at a time
        send.sent(first, reference: "R-1", text: "It froze")
        #expect(send.reference == "R-1" && send.sentText == "It froze")

        let secondRaw = send.begin()
        let second = try #require(secondRaw)
        #expect(send.reference == nil && send.isSending)
        send.failed(second, words: "No answer.", cause: "offline")
        #expect(send.reference == nil && send.failure == "No answer." && send.cause == "offline")

        let thirdRaw = send.begin()
        let third = try #require(thirdRaw)
        send.sent(first, reference: "R-old", text: "old")                // an older attempt's end lands nowhere
        #expect(send.isSending)
        send.sent(third, reference: "R-3", text: "It froze twice")
        #expect(send.reference == "R-3")
        send.newDraft()
        #expect(send == .idle)                                           // a new text of an agent ends that report's line
    }

    /// **One step at a time for each tunnel, and what the helper's end closes** (`ScreenTunnelStates`). The bug: an open
    /// began beside the close of the same tunnel (the app that did not open, `ScreenSharingSession.open`); a tunnel
    /// stayed open after the helper that held it went away during the open; a close that did not confirm took the tunnel
    /// off; the app's quit left a tunnel and its words.
    @Test func anOpenNeverRunsBesideACloseAndALostHelperLeavesNothingOpen() {
        let way = ScreenSharingConnection(address: "100.64.0.3", user: "owner-example", port: 22)
        var tunnels = ScreenTunnelStates()
        let startedOpen = tunnels.beginOpen(way)
        #expect(startedOpen)
        let secondOpen = tunnels.beginOpen(way), closeDuringOpen = tunnels.beginClose(way)
        #expect(!secondOpen && !closeDuringOpen)
        tunnels.opened(way)
        #expect(tunnels.opened == [way] && tunnels.busy.isEmpty)

        let startedClose = tunnels.beginClose(way)
        #expect(startedClose)
        let openDuringClose = tunnels.beginOpen(way)
        #expect(!openDuringClose && tunnels.opened == [way])             // open until the helper says closed
        tunnels.endClose(way, closed: false, said: nil, unconfirmed: "Not confirmed.")
        #expect(tunnels.opened == [way] && tunnels.errors[way] == "Not confirmed.")

        let reopen = tunnels.beginOpen(way)                              // an open again of an open tunnel
        #expect(reopen)
        tunnels.helperLost(said: "Closed.")
        tunnels.openFailed(way, said: "Closed.", tunnelGone: true)
        #expect(tunnels.opened.isEmpty && tunnels.busy.isEmpty && tunnels.errors[way] == "Closed.")

        let freshOpen = tunnels.beginOpen(way)
        #expect(freshOpen)
        tunnels.opened(way)
        tunnels.reset()
        #expect(tunnels.opened.isEmpty && tunnels.errors.isEmpty)
    }

    /// **Shift and Control go up only when the last holder lets go** (`RemoteKeysHeld`). The bug: a Shift-click's
    /// release let go of the Shift that a held arrow key still needed (Shift-arrow became a bare arrow on the agent's
    /// screen), a Control letter let go of a held Control, and a release of everything sent Shift up twice.
    @Test func aModifierStaysDownWhileAnyHolderStillHoldsIt() {
        let shift = RFBKeys.shift, control = RFBKeys.control, left: UInt32 = 0xff51
        var held = RemoteKeysHeld()
        let down = held.keyDown(123, special: left, modifiers: [shift])
        #expect(down == [.key(shift, down: true), .key(left, down: true)])
        let clickShift = held.click([shift])
        #expect(clickShift == [])                                        // already down for the arrow
        let clickRelease = held.click([])
        #expect(clickRelease == [])                                      // the click's release: the arrow still holds it
        let repeatDown = held.keyDown(123, special: left, modifiers: [shift])
        #expect(repeatDown == [.key(left, down: true)])                  // a repeat
        let keyRelease = held.keyUp(123)
        #expect(keyRelease == [.key(left, down: false), .key(shift, down: false)])

        let clickControl = held.click([control])
        #expect(clickControl == [.key(control, down: true)])
        #expect(held.typed([0x61], under: control) == [.key(0x61, down: true), .key(0x61, down: false)])
        let bothDown = held.keyDown(123, special: left, modifiers: [shift, control])
        #expect(bothDown == [.key(shift, down: true), .key(left, down: true)])
        let up = held.releaseAll()
        #expect(up.keys == [.key(left, down: false)])
        #expect(up.modifiers == [.key(shift, down: false), .key(control, down: false)])
        #expect(held == RemoteKeysHeld())
    }

    /// **A closed live desktop stays closed, and its poll is of one attempt** (`DesktopFeed`). The bug: a frame or an
    /// error that came after Close view opened the view again; a new attempt of the task kept the poll of the one
    /// before.
    @Test func aFrameAfterCloseNeverOpensTheViewAndANewAttemptIsANewPoll() {
        var feed = DesktopFeed.closed
        feed.show(nil, captured: 1, status: "Live")
        feed.say("No answer")
        #expect(!feed.isOpen)
        feed.toggle()
        feed.show(nil, captured: 5, status: "Live")
        guard case .open(_, let captured, "Live") = feed else { Issue.record("no frame"); return }
        #expect(captured == 5)
        feed.say("No answer")                                            // a failure takes the frame away
        guard case .open(nil, nil, "No answer") = feed else { Issue.record("a frame stayed"); return }

        let hub = URL(string: "http://127.0.0.1:1")!
        let first = DesktopContext(hub: hub, database: "db", task: 7, attempt: 1)
        let second = DesktopContext(hub: hub, database: "db", task: 7, attempt: 2)
        #expect(DesktopFeed.Poll(context: first, running: true) != DesktopFeed.Poll(context: second, running: true))
    }

    /// **One press of the switch at a time, and leaving Help never ends one** (`ErrorReportsPress`). The bug: a second
    /// press while one was on its way, or a visit's end that cleared the wait and let the switch be pressed again.
    @Test func onePressAtATimeAndLeavingHelpKeepsItsWait() {
        var press = ErrorReportsPress.idle
        let first = press.begin()
        #expect(first)
        let second = press.begin()
        #expect(!second)
        press.left()
        #expect(press == .pressing)
        press.end(said: "Refused.")
        #expect(press.words == "Refused.")
        press.left()
        #expect(press == .idle)
        let again = press.begin()
        #expect(again)
        press.end(said: nil)                                             // a change of hub: nothing said
        #expect(press == .idle)
    }
}
