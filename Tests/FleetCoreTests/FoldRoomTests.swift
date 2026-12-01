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

    /// Details or Show less closed, or a key's form that closes over its save: no answer folds the card, and the card
    /// says its shrink in the update of the press. Its whole height is room in that update, and the height that it
    /// gave up once its new height comes. A room that came only with the new height came after the scroll view had
    /// moved the rows over the card down. A line that he types in it then is taken up by the room too, with no draw of
    /// the whole chat of its own.
    @Test func aPressThatMakesACardShorterGivesItsHeightToTheChatsEnd() {
        var room = shown(368, height: 500)
        room.shrinks(368, pressedOver: true)
        #expect(room.room(folded: []) == 500)
        let changed = room.measured(368, height: 300, folded: false)
        #expect(changed)
        #expect(room.room(folded: []) == 200)
        let typed = room.measured(368, height: 318, folded: false)
        #expect(!typed)
        #expect(room.room(folded: []) == 182)
    }

    /// A shrink whose Save stood at the card's foot keeps the room that its first height found, with the card's top
    /// in the view, also when he scrolls after it: lost, the rows over the card went down as he scrolled back.
    @Test func aShrinksRoomStaysAsItsFirstHeightFoundIt() {
        var room = shown(368, height: 400)
        room.shrinks(368, pressedOver: false)
        room.measured(368, height: 60, folded: false)
        room.seen(368, topInView: false)
        #expect(room.room(folded: []) == 340)
    }

    /// An answer from his phone folded the card; he opens it here and folds it again: a fold that kept its room (top in
    /// the view) keeps it through his press, whose own part follows the rule of a fold (here its top stands over the
    /// view), and a fold that kept none (top over the view) gives the press only the height that the card has now. Read
    /// from the shrink's anchor alone, the first dropped its room (the rows went down 700 points) and the second gave
    /// its whole height to a blank room.
    @Test func aShrinkAfterAFoldReadsTheFoldsAnchor() {
        var kept = shown(368, height: 800)
        kept.measured(368, height: 100, folded: true)
        kept.measured(368, height: 400, folded: true)
        kept.seen(368, topInView: false)
        kept.shrinks(368, pressedOver: false)
        #expect(kept.room(folded: [368]) == 400)
        kept.measured(368, height: 100, folded: true)
        #expect(kept.room(folded: [368]) == 400)
        var none = FoldRoom()
        none.seen(369, topInView: false)
        none.measured(369, height: 800, folded: false)
        none.measured(369, height: 100, folded: true)
        none.seen(369, topInView: true)
        none.measured(369, height: 400, folded: true)
        none.shrinks(369, pressedOver: true)
        none.measured(369, height: 100, folded: true)
        #expect(none.room(folded: [369]) == 300)
    }

    /// In the frame of a shrink or a fold the room is the card's whole height, and stands under the view: the chat
    /// takes no room away then (measured in a copy of the app: it did, and every row over the card went down). Once the
    /// new height came, a room under the view is one that he scrolled away from again.
    @Test func theRoomWaitsForTheNewHeightOfACardThatShrank() {
        var room = shown(368, height: 500)
        #expect(!room.waitsForHeight(folded: []))
        room.shrinks(368, pressedOver: true)
        #expect(room.waitsForHeight(folded: []))
        room.measured(368, height: 300, folded: false)
        #expect(!room.waitsForHeight(folded: []))
        #expect(room.waitsForHeight(folded: [368]))
        var fold = shown(369, height: 440)
        #expect(fold.waitsForHeight(folded: [369]))
        fold.measured(369, height: 75, folded: true)
        #expect(!fold.waitsForHeight(folded: [369]))
    }

    /// He closes Details, types a line, then presses Done (the reviews of 1 December 2026): the fold's frame counts the
    /// card's whole height, and the fold's part begins at the height just before it. Counted from the height of the
    /// shrink, the rows over the card went down by what the fold gave up: the fault that he reported. Undo takes the
    /// fold's part away in its own frame.
    @Test func aCardThatShrankThenFoldsCountsTheFoldInItsFrame() {
        var room = shown(368, height: 800)
        room.shrinks(368, pressedOver: true)
        room.measured(368, height: 300, folded: false)
        room.measured(368, height: 318, folded: false)
        #expect(room.room(folded: []) == 482)
        #expect(room.room(folded: [368]) == 800)
        room.measured(368, height: 100, folded: true)
        #expect(room.room(folded: [368]) == 700)
        // Undo: the card stands at its height before the fold again, in this frame
        #expect(room.room(folded: []) == 482)
        room.measured(368, height: 318, folded: false)
        #expect(room.room(folded: []) == 482)
        #expect(room.room(folded: [368]) == 800)
    }

    /// A fold after a shrink, with the card's top over the view: the fold's own part follows the rule of a fold (the
    /// folded card comes toward the rows under it), and the shrink's part stays.
    @Test func aFoldAfterAShrinkFollowsTheRuleOfAFold() {
        var room = shown(368, height: 800)
        room.shrinks(368, pressedOver: true)
        room.measured(368, height: 300, folded: false)
        room.seen(368, topInView: false)
        #expect(room.room(folded: [368]) == 500)
        room.measured(368, height: 100, folded: true)
        #expect(room.room(folded: [368]) == 500)
    }

    /// An answered card that he opened, and folds again with its chevron: the chat never saw it open, and the height
    /// that it gives up is the one that it had in its last layout.
    @Test func anAnsweredCardThatHeOpenedFoldsAgainWithItsRoom() {
        var room = FoldRoom()
        room.seen(12, topInView: true)
        room.measured(12, height: 75, folded: true)
        room.measured(12, height: 400, folded: true)
        room.shrinks(12, pressedOver: true)
        #expect(room.room(folded: [12]) == 400)
        room.measured(12, height: 75, folded: true)
        #expect(room.room(folded: [12]) == 325)
    }

    /// He opens Details again, or an answered card whose room still stands: the room gives back only what the card
    /// takes. Given back whole, an answered card that opens with no options grew less than its room, and the rows over
    /// it went down by the rest. Until its new height comes, the chat takes no room away: the card has grown into it,
    /// and it stands wholly under the view. His next close counts from the taller height.
    @Test func aCardThatGrowsTakesBackOnlyWhatItGrows() {
        var room = shown(368, height: 500)
        room.shrinks(368, pressedOver: true)
        room.measured(368, height: 300, folded: false)
        room.opens(368)
        #expect(room.waitsForHeight(folded: []))
        // the growth's height draws the chat, in the card's motion: drawn later, outside it, it moved the view
        let grew = room.measured(368, height: 560, folded: false)
        #expect(grew)
        #expect(!room.waitsForHeight(folded: []))
        #expect(room.room(folded: []) == 0)
        room.shrinks(368, pressedOver: true)
        room.measured(368, height: 300, folded: false)
        #expect(room.room(folded: []) == 260)
        var fold = shown(369, height: 440)
        fold.measured(369, height: 75, folded: true)
        #expect(fold.holdsRoom(369))
        fold.opens(369)
        let opened = fold.measured(369, height: 300, folded: true)
        #expect(opened)
        #expect(fold.room(folded: [369]) == 140)
        var open = shown(370, height: 300)
        #expect(!open.holdsRoom(370))
        open.opens(370)
        #expect(!open.waitsForHeight(folded: []))
    }

    /// Details closed, then his clarification field opened and sent, with the card's top over the view: the first
    /// shrink's room stays, and the field's growth between the two is taken up too. Lost, the rows over the card went
    /// down by it. A first shrink that kept no room (its top over the view) gives none to the second.
    @Test func aSecondShrinkKeepsTheFirstOnesRoom() {
        var room = shown(368, height: 800)
        room.shrinks(368, pressedOver: true)
        room.measured(368, height: 500, folded: false)
        room.measured(368, height: 620, folded: false)
        room.seen(368, topInView: false)
        room.shrinks(368, pressedOver: false)
        room.measured(368, height: 500, folded: false)
        #expect(room.room(folded: []) == 300)
        var out = FoldRoom()
        out.seen(369, topInView: false)
        out.measured(369, height: 500, folded: false)
        out.shrinks(369, pressedOver: false)
        out.measured(369, height: 300, folded: false)
        #expect(out.room(folded: []) == 0)
        out.seen(369, topInView: true)
        out.shrinks(369, pressedOver: true)
        out.measured(369, height: 200, folded: false)
        #expect(out.room(folded: []) == 100)
    }

    /// A press that changed nothing that shows brings no new height: after the frame the card stands at the height
    /// that it had, with no room, where a room as high as the card stood blank under the chat's end. A key's card whose
    /// check gives its place to the folded card with no change on the screen: its fold has no part, and the chat may
    /// take away a room under the view again. A card whose new height came keeps its room.
    @Test func aShrinkOrAFoldWithNoNewHeightStandsAtItsHeight() {
        var room = shown(368, height: 300)
        room.shrinks(368, pressedOver: true)
        let changed = room.stood(368, folded: false)
        #expect(changed)
        #expect(room.room(folded: []) == 0)
        var other = shown(369, height: 500)
        other.shrinks(369, pressedOver: true)
        other.measured(369, height: 300, folded: false)
        let changed2 = other.stood(369, folded: false)
        #expect(!changed2)
        #expect(other.room(folded: []) == 200)
        var key = shown(370, height: 800)
        key.shrinks(370, pressedOver: false)
        key.measured(370, height: 60, folded: false)
        #expect(key.room(folded: [370]) == 800)
        #expect(key.waitsForHeight(folded: [370]))
        key.stood(370, folded: true)
        #expect(key.room(folded: [370]) == 740)
        #expect(!key.waitsForHeight(folded: [370]))
    }

    /// The chat goes to its newest row after a card shrank: its room goes, and the card stands open at the height that
    /// it has, which its later fold gives up (its layout brings no new height then). Forgotten, the fold had no room. A
    /// card that shrank and folded counts as one that never stood open here; and a card that left the chat takes its
    /// room with it.
    @Test func aShrunkCardStandsOpenAtItsHeightAfterTheMoveToTheEnd() {
        var room = shown(368, height: 500)
        room.shrinks(368, pressedOver: true)
        room.measured(368, height: 300, folded: false)
        #expect(room.room(folded: [], in: []) == 0)
        room.clear(folded: [])
        #expect(room.room(folded: []) == 0)
        #expect(room.room(folded: [368]) == 300)
        var both = shown(369, height: 800)
        both.shrinks(369, pressedOver: true)
        both.measured(369, height: 300, folded: false)
        both.measured(369, height: 100, folded: true)
        both.clear(folded: [369])
        #expect(both.room(folded: [369]) == 0)
        let after = both.measured(369, height: 100, folded: true)
        #expect(!after)
        var grows = shown(370, height: 500)
        grows.shrinks(370, pressedOver: true)
        grows.measured(370, height: 300, folded: false)
        grows.opens(370)
        grows.clear(folded: [])
        #expect(!grows.waitsForHeight(folded: []))
    }

    /// He scrolled down to read Details, and the card's top stands over the view: his press on Details stands over all
    /// that goes, and the card keeps its room. A key's form that closes over his Save, at its foot, shrinks toward the
    /// rows under it, as a fold does.
    @Test func aPressOverWhatGoesKeepsItsRoomWithTheTopOutOfTheView() {
        var room = FoldRoom()
        room.seen(368, topInView: false)
        room.measured(368, height: 500, folded: false)
        room.shrinks(368, pressedOver: true)
        room.measured(368, height: 300, folded: false)
        #expect(room.room(folded: []) == 200)
        var key = FoldRoom()
        key.seen(369, topInView: false)
        key.measured(369, height: 400, folded: false)
        key.shrinks(369, pressedOver: false)
        key.measured(369, height: 60, folded: false)
        #expect(key.room(folded: []) == 0)
    }
}
