import Testing
@testable import FleetCore

/// The owner, 1 December 2026: his press of Done on a card "did not respond at all"; he answers many cards from his
/// iPhone. In the iPhone's chat a card that folds pulled every row over it down by the height it gave up. `FoldFloor`
/// is the least height that the chat keeps so that nothing over a folding card moves.
struct FoldFloorTests {
    /// A chat whose cards 1 and 2 stand open, looked at once.
    private func chat(natural: Double = 900) -> FoldFloor {
        var floor = FoldFloor()
        floor.look(open: [1, 2], folded: [], natural: natural) { _ in true }
        return floor
    }

    /// His press folds card 2, whose top shows: the chat keeps its height from that frame on, so the rows over the card
    /// stay where they stand; the rows under it come up into the room. A second fold keeps the larger height. With no
    /// least height, the chat at its end pulled the rows over the card down by 300 points.
    @Test func aCardThatFoldsInTheViewKeepsTheChatsHeight() {
        var floor = chat()
        let changed = floor.look(open: [1], folded: [2], natural: 900) { _ in true }
        #expect(changed)
        #expect(floor.least == 900)
        #expect(floor.room(natural: 600) == 300)
        // the same look again (a second drawing of the frame) changes nothing
        let again = floor.look(open: [1], folded: [2], natural: 600) { _ in true }
        #expect(!again)
        // card 1 folds too, in the room of the first: the chat keeps 900, not the 600 of its rows
        floor.look(open: [], folded: [1, 2], natural: 600) { _ in true }
        #expect(floor.least == 900)
    }

    /// A card whose top stands over the view (he pressed an option at the foot of a long card) folds as before, toward
    /// the rows under it, and a room of an earlier fold goes with it: with the chat's height kept, the folded card
    /// stood over the view and he saw an empty room. So also when two cards fold in one frame and one of them stands
    /// out of it.
    @Test func aCardWhoseTopIsOutOfTheViewFoldsAsBefore() {
        var floor = chat()
        floor.look(open: [1], folded: [2], natural: 900) { _ in true }
        #expect(floor.least == 900)
        floor.look(open: [], folded: [1, 2], natural: 600) { $0 != 1 }
        #expect(floor.least == 0)
        var both = chat()
        both.look(open: [], folded: [1, 2], natural: 900) { $0 == 2 }
        #expect(both.least == 0)
    }

    /// **A card that stays open and gets smaller keeps its top as a fold does** (the owner, 1 December 2026: "ALL cards
    /// need to be super responsive and smooth"): Details closed at the chat's end pulled every row over the card down by
    /// 30 points in the frame of his tap. Its top in the view: the chat keeps the height that it showed, and a second
    /// shrink in that room keeps the larger height. Its top out of the view (Details closed at the foot of a long card):
    /// the room goes, so the card's foot stays under his finger, unless his press stands over all that goes (Details
    /// closed on a card whose reason stands whole): then the room stays, and the link with it (a chat that let that room
    /// go moved the link down by all that went). A shrink while the room closes keeps the height that the close shows,
    /// so the close stops where it stands.
    @Test func aCardThatGetsSmallerKeepsItsTopAsAFoldDoes() {
        var floor = chat()
        let changed = floor.shrinks(topInView: true, shown: 900)
        #expect(changed)
        #expect(floor.least == 900)
        #expect(floor.room(natural: 870) == 30)
        let again = floor.shrinks(topInView: true, shown: 870)
        #expect(!again)
        #expect(floor.least == 900)
        let out = floor.shrinks(topInView: false, shown: 900)
        #expect(out)
        #expect(floor.least == 0)
        var over = chat()
        let kept = over.shrinks(topInView: false, shown: 900, pressedOver: true)
        #expect(kept)
        #expect(over.least == 900)
        #expect(over.room(natural: 870) == 30)
        var closing = chat()
        closing.look(open: [1], folded: [2], natural: 900) { _ in true }
        closing.closing(to: 650)
        closing.shrinks(topInView: true, shown: 780)
        #expect(closing.least == 780)
        #expect(closing.room(natural: 620) == 160)
    }

    /// **A card that a press makes taller keeps the chat's top** (`TopKeep`; Details opened at the chat's end moved the
    /// card's title and the link up about 30 points under his finger). Bugs that this catches: the chat followed its
    /// end at the growth; the keep ended at the first change of the content, so the rest of Details' 0.2 s, or a later
    /// change (a line that came under a card), moved the opened card up; a tap after a kept growth counted that growth
    /// against the chat's end and ended its following of a reply; a touch that ended at the chat's end, or one with no
    /// keep that began away from it, gave the old following back wrongly; the keyboard or the composer no longer
    /// brought the chat's end over the composer, or a change of the content after them stayed under the view.
    @Test func aCardThatGrowsByAPressKeepsTheChatsTop() {
        var keep = TopKeep()
        let free = keep.changed(room: false)
        #expect(free)
        #expect(keep.touched(atEnd: true, followed: false))
        #expect(!keep.touched(atEnd: false, followed: true))
        keep.grows()
        let growth = keep.changed(room: false)
        let later = keep.changed(room: false)
        #expect(!growth && !later)
        #expect(keep.keeps)
        #expect(keep.touched(atEnd: false, followed: true))
        #expect(!keep.touched(atEnd: false, followed: false))
        let keyboard = keep.changed(room: true)
        #expect(keyboard)
        #expect(!keep.keeps)
        #expect(!keep.touched(atEnd: false, followed: true))
        let after = keep.changed(room: false)
        #expect(after)
        keep.grows()
        let ended = keep.end()
        let again = keep.end()
        #expect(ended && !again)
        let followed = keep.changed(room: false)
        #expect(followed)
    }

    /// **A card that got smaller is known in the layout that draws it, and not in its first moment** (`CardHeights`): the
    /// iPhone's chat keeps its height in that layout. Bugs that this catches: a new card whose reason is cut to three
    /// lines after its first layout left a room at the chat's end under the card that had just come; a layout of the
    /// card that restarted its first moment blocked the shrink that came 0.1 s after it; a measure at another width
    /// counted as a shrink, also after the width came back (a height from before a change seen at the other width);
    /// half a point of an Undo's fractions counted as one; a card that got smaller twice was seen once.
    @Test func aCardThatGotSmallerIsKnownOnceItSettled() {
        var heights = CardHeights()
        // (card, width, height, time, a shrink, why)
        let steps: [(Int, Double, Double, Double, Bool, String)] = [
            (2, 370, 400, 10, false, "its first layout"),
            (2, 370, 300, 10.01, false, "its first moment: the reason is cut"),
            (2, 370, 300, 11, false, "a layout at the same height"),
            (2, 370, 270, 11.1, true, "Details closed, 0.1 s after that layout"),
            (2, 370, 269.6, 12.5, false, "half a point"),
            (2, 370, 240, 13, true, "a line under it goes"),
            (2, 800, 150, 14, false, "another width"),
            (2, 800, 120, 14.1, false, "the new width's first moment"),
            (2, 800, 100, 15, true, "it got smaller at the new width"),
            (2, 370, 230, 16, false, "the first width came back: it starts again"),
            (3, 370, 100, 16, false, "another card"),
        ]
        for (card, width, height, time, shrinks, why) in steps {
            let seen = heights.measured(card, width: width, height: height, at: time)
            #expect(seen == shrinks, Comment(rawValue: why))
        }
        heights.reset()
        let fresh = heights.measured(2, width: 370, height: 50, at: 17)
        #expect(!fresh, "a new view of the chat")
    }

    /// Cards that come folded fold nothing: answered before he opened the chat (its first look), after a new view of
    /// the chat (`reset`), or a card that a reading brings already folded. The chat's end does not grow under them.
    @Test func cardsThatComeFoldedKeepNoHeight() {
        var floor = FoldFloor()
        floor.look(open: [], folded: [1, 2], natural: 900) { _ in true }
        #expect(floor.least == 0)
        var opened = chat()
        opened.reset()
        opened.look(open: [1], folded: [2], natural: 900) { _ in true }
        #expect(opened.least == 0)
        var brought = chat()
        brought.look(open: [1, 2], folded: [3], natural: 900) { _ in true }
        #expect(brought.least == 0)
    }

    /// Rows that fill the room leave none: a reply that came, or Undo, which opens the card again to its height (half a
    /// point short counts as full). A least height that stayed absorbed every later shrink and left a blank at the end;
    /// and the fold that made it, seen again in a later frame, makes no new one.
    @Test func rowsThatFillTheRoomLeaveNone() {
        var floor = chat()
        floor.look(open: [1], folded: [2], natural: 900) { _ in true }
        let short = floor.laidOut(700)
        #expect(!short)
        #expect(floor.least == 900)
        let undone = floor.laidOut(899.6)
        #expect(undone)
        #expect(floor.least == 0)
        floor.look(open: [1], folded: [2], natural: 700) { _ in true }
        #expect(floor.least == 0)
        var empty = FoldFloor()
        let nothing = empty.laidOut(10)
        #expect(!nothing)
    }

    /// The chat's next move to its end closes the room in a motion: to the rows' own height, then to none. With no room
    /// (the rows filled it meanwhile) there is nothing to move. **A card that he presses while the room closes keeps
    /// the height that shows** (both reviews of 1 December 2026): the close's end cleared the room, and that card's
    /// fold pulled every row over it down 250 ms after the first fault's fix.
    @Test func theMoveToTheEndClosesTheRoomAndANewFoldStopsIt() {
        var floor = chat()
        floor.look(open: [1], folded: [2], natural: 900) { _ in true }
        let moves = floor.closing(to: 650)
        #expect(moves)
        #expect(floor.least == 650)
        #expect(floor.room(natural: 650) == 0)
        // the fold is counted also where the height that shows is the close's own: it stops the close
        let folds = floor.folds
        floor.look(open: [], folded: [1, 2], natural: 650) { _ in true }
        #expect(floor.folds == folds + 1)
        #expect(floor.least == 650)
        var filled = chat()
        filled.look(open: [1], folded: [2], natural: 900) { _ in true }
        let none = filled.closing(to: 950)
        #expect(!none)
        #expect(filled.least == 0)
    }

    /// While an answer of his waits with Undo, no move of the chat closes the room: the close moved the card that he
    /// had just pressed, and its Undo. The end of that wait closes it when the answer went, and not after Undo, whose
    /// card opens into the room (a close then made the rows over it dip).
    @Test func noCloseWhileAnAnswerWaitsAndNoneAfterUndo() {
        var floor = chat()
        floor.look(open: [1], folded: [2], natural: 900) { _ in true }
        #expect(!floor.moved(answerWaits: true))
        #expect(floor.moved(answerWaits: false))
        #expect(!floor.answersEnd(went: false))
        #expect(floor.answersEnd(went: true))
        #expect(!chat().moved(answerWaits: false))
        #expect(!chat().answersEnd(went: true))
    }
}
