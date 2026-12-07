import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **The explicit states of the people and channel pages**, whose old flags let a late answer change a newer state. The
/// bugs that these catch: the 2-second end of an older save's "Saved" that clears the mark of a newer save of the same
/// field, or a late answer that sets a mark after the page was made again; a WhatsApp step that fails on a brand-new
/// bridge's initial `logged_out` during its 30-second grace, or that moves on to the linked steps after Back; a bot
/// page whose second Save failed and that shows the end of a connected bot with no line; and a group of an agent's
/// People that closes another group's sub-page when it closes its own. On the main actor: the states are the views'.
@MainActor struct PageStateMachineTests {
    @Test func anOlderSaveNeverChangesTheMarkOfANewerOne() {
        var marks = SaveMarks()
        let first = marks.begin("name")
        marks.end("name", first, .saved)
        let second = marks.begin("name")
        // the first save's "Saved" ends 2 seconds later, and a late answer of it comes
        marks.fade("name", first)
        let staleFirst = marks.end("name", first, .failed("late"))
        #expect(!staleFirst)
        #expect(marks["name"] == .saving)
        marks.end("name", second, .saved)
        marks.fade("name", second)
        #expect(marks["name"] == nil)
        // another person or hub: no save on its way sets a mark any more
        let third = marks.begin("note")
        marks.reset()
        let staleThird = marks.end("note", third, .saved)
        #expect(!staleThird)
        #expect(marks["note"] == nil)
    }

    @Test func theWhatsAppStepWaitsItsGraceBeforeFirstAnswerAndMovesNoMoreAfterBack() {
        let start = ContinuousClock.now
        let asked = WhatsAppPhase.linking(account: "whatsapp-mia", asked: start, answered: false, drew: false)
        #expect(asked.read(nil, qr: nil, now: start + .seconds(1)) == asked)
        #expect(asked.read("connecting", qr: nil, now: start + .seconds(1)) == asked)
        // Before the first answer, `logged_out` and `error` are ignored for 30 s so a new wa-link start does not fail.
        #expect(asked.read("logged_out", qr: nil, now: start + .seconds(5)) == asked)
        #expect(asked.read("error", qr: nil, now: start + .seconds(29)) == asked)
        #expect(asked.read("error", qr: nil, now: start + .seconds(30)) == .failed(String(l10n: "The hub gave no code.")))
        let drawn = asked.read("waiting", qr: "2@example", now: start + .seconds(2))
        #expect(drawn == .linking(account: "whatsapp-mia", asked: start, answered: true, drew: true))
        // Once the bridge answered, a later `logged_out` fails immediately even within 30 s of the ask.
        #expect(drawn.read("logged_out", qr: nil, now: start + .seconds(3)) == .failed(String(l10n: "The code was not scanned.")))
        #expect(drawn.read("linked", qr: nil, now: start + .seconds(4)) == .linked)
        // Back: a reading of the link that ends after it moves nothing, and no new ask starts
        let back = WhatsAppPhase.leaving(problem: nil)
        #expect(back.read("linked", qr: nil, now: start + .seconds(5)) == back)
        #expect(!back.begins && !asked.begins && WhatsAppPhase.failed("No code").begins)
        // Try again asks once, from a failed ask's line only: a second press before the ask begins does nothing
        // (#expect takes no mutating call: each press first, then the checks)
        var again = WhatsAppPhase.failed("No code"), still = back
        let first = again.tryAgain(), afterFirst = again, second = again.tryAgain(), onBack = still.tryAgain()
        #expect(first && afterFirst == .idle && afterFirst.begins && !second)
        #expect(!onBack && still == back)
    }

    /// **After Back the step says nothing that is not true**: while the number goes, the
    /// step keeps its own title, still and with no code, and the orange line that showed, with no Try again. Bug: Back
    /// showed "Getting the code for <agent>" with its moving title for the one to three hub calls of the leave.
    @Test func afterBackTheWhatsAppStepGetsNoCodeAndKeepsItsLine() {
        let drawn = WhatsAppPhase.linking(account: "whatsapp-mia", asked: .now, answered: true, drew: true)
        #expect(drawn.step(code: "2@example") == .code("2@example"))
        #expect(WhatsAppPhase.starting.step(code: nil) == .waiting)
        #expect(WhatsAppPhase.failed("No code").step(code: nil) == .problem("No code", again: true))
        #expect(WhatsAppPhase.leaving(problem: nil).step(code: nil) == .still)
        #expect(WhatsAppPhase.leaving(problem: nil).step(code: "2@example") == .still)
        #expect(WhatsAppPhase.leaving(problem: "No code").step(code: nil) == .problem("No code", again: false))
    }

    @Test func aFailedSaveShowsTheTokenFieldWithItsLineAlsoOnAConnectedBot() {
        #expect(BotTokenStep.idle(changing: false).page(.paste, adding: false, connected: true) == .done)
        #expect(BotTokenStep.idle(changing: true).page(.paste, adding: false, connected: true) == .token)
        // a second Save that failed keeps no time of the first one, whose bot reported connected
        let failed = BotTokenStep.failed("No answer from the hub")
        #expect(failed.sentAt == nil && failed.problem != nil)
        #expect(failed.page(.paste, adding: false, connected: true) == .token)
        let sent = BotTokenStep.sent(at: 10, invited: false)
        #expect(sent.page(.connected("mia-bot"), adding: true, connected: true, invites: true) == .invite)
        #expect(sent.afterInvite().page(.connected("mia-bot"), adding: true, connected: true, invites: true) == .done)
        #expect(BotTokenStep.sending.changeToken() == .sending)
    }

    @Test func closingOneSubPageOfAnAgentsPeopleNeverClosesAnother() {
        typealias Sub = AgentPeoplePart.SubPage
        let chat = Sub.conversation(7)
        #expect(chat.setting(nil as ChannelSetup?, Sub.channel) { $0.channel != nil } == chat)
        #expect(chat.setting(nil as String?, Sub.agentChat) { $0.agentChat != nil } == chat)
        #expect(chat.setting(ChannelSetup.whatsApp, Sub.channel) { $0.channel != nil } == .channel(.whatsApp))
        #expect(chat.setting(nil as Int?, Sub.conversation) { $0.conversation != nil } == .none)
    }
}
