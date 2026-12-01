import Testing
@testable import FleetCore

/// The owner, 1 December 2026: "ALL cards need to be super responsive and smooth". His press on the request's card in
/// a job's card folds it, and the job's card, in the middle of the window, stood in the middle again: the folded card
/// went down about 180 points from under the pointer. `CardTop` keeps a card's top as it gets shorter.
struct CardTopTests {
    /// The card comes in the middle of the window's room, and at its top when it is as high as the room.
    @Test func aCardStandsInTheMiddleWhenItComes() {
        var top = CardTop()
        #expect(top.place(height: 600, room: 1000) == 200)
        var tall = CardTop()
        #expect(tall.place(height: 1000, room: 1000) == 0)
    }

    /// His press folds the request's card in it, and his answer then takes the request's card away: the job's card
    /// keeps its top both times. In the middle, it went down by half the height that it gave up.
    @Test func aCardThatGetsShorterKeepsItsTop() {
        var top = CardTop()
        top.place(height: 600, room: 1000)
        #expect(top.place(height: 240, room: 1000) == 200)
        #expect(top.place(height: 200, room: 1000) == 200)
    }

    /// Undo opens the request's card again: the job's card keeps its top up to the height that it had, and past it
    /// stands in the middle as before, so that its foot stays in the window.
    @Test func aCardThatGrowsBackKeepsItsTopUntilItIsTallerThanItWas() {
        var top = CardTop()
        top.place(height: 600, room: 1000)
        top.place(height: 240, room: 1000)
        #expect(top.place(height: 600, room: 1000) == 200)
        #expect(top.place(height: 800, room: 1000) == 100)
    }

    /// The card's window also lays the card out in a room of 0 points, which only measures it: it leaves its top as it
    /// was. Taken as a new window, it put the card in the middle again, and the folded card went down as before.
    @Test func aLayoutThatOnlyMeasuresKeepsTheTop() {
        var top = CardTop()
        top.place(height: 600, room: 1000)
        #expect(top.place(height: 64, room: 0) == 0)
        #expect(top.place(height: 240, room: 1000) == 200)
    }

    /// He makes the window lower or higher: the card stands in the middle of the new room, as it did.
    @Test func aWindowOfAnotherHeightPutsTheCardInTheMiddleAgain() {
        var top = CardTop()
        top.place(height: 600, room: 1000)
        top.place(height: 240, room: 1000)
        #expect(top.place(height: 240, room: 900) == 330)
    }
}
