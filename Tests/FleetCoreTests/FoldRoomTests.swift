import Testing
@testable import FleetCore

/// The owner, 1 December 2026: his press of Done on a card in his chat "did not respond at all". The card folded at
/// once, and the rows over it slid down under his pointer. `FoldRoom` is the room that the chat's end takes so that
/// nothing over a folding card moves.
struct FoldRoomTests {
    /// A card open in the view, at its full height.
    private func shown(_ id: Int, height: Double) -> FoldRoom {
        var room = FoldRoom()
        room.seen(id, topInView: true)
        room.measured(id, height: height, folded: false)
        return room
    }

    /// The card folds: in its first frame the room is its whole open height, then the height that it gave up, and the
    /// folded height says that the chat draws its room again. A room that came only with the folded height came a
    /// frame late, after the rows over the card had moved.
    @Test func aCardThatFoldsGivesItsHeightToTheChatsEnd() {
        var room = shown(368, height: 440)
        #expect(room.room(folded: []) == 0)
        #expect(room.room(folded: [368]) == 440)
        let changed1 = room.measured(368, height: 75, folded: true)
        #expect(changed1)
        #expect(room.room(folded: [368]) == 365)
        // the same folded height again changes nothing, and draws nothing again
        let changed2 = room.measured(368, height: 75, folded: true)
        #expect(!changed2)
    }

    /// A card whose top stands over the view (he pressed an option at the foot of a long card) has no room: it folds
    /// toward the rows under it, which stay where they stand. With room, the folded card stood over the view.
    @Test func aCardWhoseTopIsOutOfTheViewHasNoRoom() {
        var room = FoldRoom()
        room.seen(368, topInView: false)
        room.measured(368, height: 440, folded: false)
        #expect(room.room(folded: [368]) == 0)
    }

    /// He scrolls after the fold, and the folded card's top leaves the view: its room stays, else the rows over it
    /// moved under the view as he scrolled.
    @Test func theRoomStaysAsTheFoldFoundIt() {
        var room = shown(368, height: 440)
        room.measured(368, height: 75, folded: true)
        room.seen(368, topInView: false)
        #expect(room.room(folded: [368]) == 365)
    }

    /// The chat goes to its newest row (his answer going out, a reply): the room goes, and comes back for no later
    /// layout of the folded card. A card that still stands open keeps its height for its own fold.
    @Test func theChatsMoveToItsEndTakesTheRoomAway() {
        var room = shown(368, height: 440)
        room.seen(369, topInView: true)
        room.measured(369, height: 300, folded: false)
        room.measured(368, height: 75, folded: true)
        room.clear(folded: [368])
        let changed3 = room.measured(368, height: 75, folded: true)
        #expect(!changed3)
        #expect(room.room(folded: [368]) == 0)
        #expect(room.room(folded: [368, 369]) == 300)
    }

    /// Undo opens the card again: its open height says that the chat draws its room again, and the next fold counts
    /// from that height.
    @Test func undoGivesTheRoomBack() {
        var room = shown(368, height: 440)
        room.measured(368, height: 75, folded: true)
        let changed4 = room.measured(368, height: 440, folded: false)
        #expect(changed4)
        #expect(room.room(folded: [368]) == 440)
    }

    /// A card whose top stood out of the view when it folded keeps no room when he scrolls it into the view: a room
    /// that came then would pull the rows under the view's end up while he looks.
    @Test func aCardThatFoldedOutOfTheViewHasNoRoomWhenItComesIntoIt() {
        var room = FoldRoom()
        room.seen(368, topInView: false)
        room.measured(368, height: 440, folded: false)
        room.measured(368, height: 75, folded: true)
        room.seen(368, topInView: true)
        #expect(room.room(folded: [368]) == 0)
    }

    /// A card that stood folded when the chat came (answered before) has no room: the chat's end does not grow under
    /// cards that never folded here.
    @Test func aCardFoldedFromTheStartHasNoRoom() {
        var room = FoldRoom()
        room.seen(12, topInView: true)
        let changed5 = room.measured(12, height: 75, folded: true)
        #expect(!changed5)
        #expect(room.room(folded: [12]) == 0)
    }
}
