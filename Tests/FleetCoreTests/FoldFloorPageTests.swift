import Testing
@testable import FleetCore

/// The owner, 1 December 2026: his press of Done on a card "did not respond at all"; he answers most cards on the
/// iPhone's Needs you. On that page an item folds twice, its card at his press and the whole item at the hub's reading,
/// and at the page's end each fold pulled every row over the item down by the height that it gave up. `FoldFloor`'s
/// page look keeps the page's height for both folds; its room goes only where nothing that shows moves.
struct FoldFloorPageTests {
    private typealias Item = FoldFloor.PageItem

    /// A page whose items 1 and 2 stand open, looked at once.
    private func page(natural: Double = 900) -> FoldFloor {
        var floor = FoldFloor()
        floor.look(page: [Item(id: 1, cardFolded: false, goes: false), Item(id: 2, cardFolded: false, goes: false)],
                   natural: natural) { _ in true }
        return floor
    }

    /// **The item's fold away is a fold of its own, after its card's fold**: his press folds card 2 (the page keeps
    /// 900), a new item fills that room (its least height goes), and then the hub's reading folds item 2 away: the page
    /// keeps its height again. Counted as one fold, the item went as a fold seen before, and every row over it dropped
    /// by its folded height. An item that goes with its card still open (answered on another device) keeps it too.
    @Test func anItemThatFoldsAwayAfterItsCardKeepsThePagesHeight() {
        var floor = page()
        floor.look(page: [Item(id: 1, cardFolded: false, goes: false), Item(id: 2, cardFolded: true, goes: false)],
                   natural: 900) { _ in true }
        #expect(floor.least == 900)
        // a new item 3 comes at the top and fills the room
        floor.look(page: [Item(id: 3, cardFolded: false, goes: false), Item(id: 1, cardFolded: false, goes: false),
                          Item(id: 2, cardFolded: true, goes: false)], natural: 980) { _ in true }
        floor.laidOut(980)
        #expect(floor.least == 0)
        let changed = floor.look(page: [Item(id: 3, cardFolded: false, goes: false),
                                        Item(id: 1, cardFolded: false, goes: false),
                                        Item(id: 2, cardFolded: true, goes: true)], natural: 980) { _ in true }
        #expect(changed)
        #expect(floor.least == 980)
        // answered elsewhere: both folds in one frame, and the page keeps its height
        var elsewhere = page()
        elsewhere.look(page: [Item(id: 1, cardFolded: false, goes: false), Item(id: 2, cardFolded: false, goes: true)],
                       natural: 900) { _ in true }
        #expect(elsewhere.least == 900)
    }

    /// **A fold over the view keeps the room's size, not the page's height** (`kept`): an item answered on the Mac
    /// over the view folds away, or he presses a card whose top stands over it, after his answer to the last item left a
    /// room at the page's end. The chat's rule took the room away (every row in view dropped by it in one frame); a kept
    /// height lifted the rows under the card into his finger's place and left his folded card over the screen (both
    /// readers of 1 December 2026, two rounds). With the room kept, the page shrinks with the fold and the scroll
    /// view's clamp keeps what shows. With no room, a fold over the view is as before; in a frame with a fold that
    /// shows, the page keeps its height; the look takes items by their own ids.
    @Test func aFoldOverTheViewKeepsTheRoomNotTheHeight() {
        let open = [Item(id: 1, cardFolded: false, goes: false), Item(id: 2, cardFolded: false, goes: false),
                    Item(id: 3, cardFolded: false, goes: false)]
        var floor = FoldFloor()
        floor.look(page: open, natural: 1900) { _ in true }
        floor.look(page: [open[0], open[1], Item(id: 3, cardFolded: true, goes: false)], natural: 1900) { _ in true }
        #expect(floor.least == 1900)
        // a room of 300 shows; item 1, over the view, goes
        floor.look(page: [Item(id: 1, cardFolded: false, goes: true), open[1],
                          Item(id: 3, cardFolded: true, goes: false)], natural: 1600) { $0 != 1 }
        #expect(floor.least == 0)
        #expect(floor.kept == 300)
        #expect(floor.room(natural: 1450) == 300)
        // a fold that shows while the kept room runs: the page keeps its height there, the rows' and the room's
        // (the room left out dropped the page by it in one frame)
        var shows = floor
        shows.look(page: [Item(id: 1, cardFolded: false, goes: true), Item(id: 2, cardFolded: true, goes: false),
                          Item(id: 3, cardFolded: true, goes: false)], natural: 1450) { $0 == 2 }
        #expect(shows.least == 1750)
        #expect(shows.kept == 0)
        // its fold has run: the room is a least height again, at the same page height
        let ended = floor.foldsEnded(natural: 1400)
        #expect(ended)
        #expect(floor.least == 1700)
        #expect(floor.kept == 0)
        let again = floor.foldsEnded(natural: 1400)
        #expect(!again)
        // his press on card 2, whose top stands over the view, while the room stands
        floor.look(page: [Item(id: 2, cardFolded: true, goes: false), Item(id: 3, cardFolded: true, goes: false)],
                   natural: 1400) { $0 != 2 }
        #expect(floor.least == 0)
        #expect(floor.kept == 300)
        // a fold that shows, in the same frame as one over the view: the page keeps its height
        var both = FoldFloor()
        both.look(page: open, natural: 1900) { _ in true }
        both.look(page: [Item(id: 1, cardFolded: false, goes: true), open[1],
                         Item(id: 3, cardFolded: true, goes: false)], natural: 1900) { $0 != 1 }
        #expect(both.least == 1900)
        #expect(both.kept == 0)
        // no room: a card's fold and an item's fold over the view are as before
        var none = page()
        none.look(page: [Item(id: 1, cardFolded: false, goes: true), Item(id: 2, cardFolded: true, goes: false)],
                  natural: 900) { _ in false }
        #expect(none.least == 0)
        #expect(none.kept == 0)
        var ids = page()
        ids.look(page: [Item(id: 1, cardFolded: false, goes: false), Item(id: 2, cardFolded: true, goes: false)],
                 natural: 900) { $0 == 2 }
        #expect(ids.least == 900)
    }

    /// **The room goes only where nothing that shows moves**: the view wholly over it, or the page at its top. A room
    /// of which a part shows under the rows stays: its going pulled every row over it down by that part, which is the
    /// fault again.
    @Test func theRoomGoesOnlyWhereNothingThatShowsMoves() {
        var floor = page(natural: 1900)
        floor.look(page: [Item(id: 1, cardFolded: false, goes: false), Item(id: 2, cardFolded: true, goes: false)],
                   natural: 1900) { _ in true }
        #expect(floor.least == 1900)
        // the rows' own height is 1600 now: the page at its end shows 300 points of room
        #expect(!floor.goesUnseen(top: 1100, bottom: 1900, natural: 1600))
        // 100 points of it still show
        #expect(!floor.goesUnseen(top: 900, bottom: 1700, natural: 1600))
        // he scrolled it under the view
        #expect(floor.goesUnseen(top: 800, bottom: 1600, natural: 1600))
        // a page shorter than the view, at its top
        #expect(floor.goesUnseen(top: 0, bottom: 800, natural: 600))
        #expect(!page().goesUnseen(top: 0, bottom: 800, natural: 600))
        // a room of nothing (the frame of the look, or a fold that has not begun) stays: its fold is still to come
        #expect(!floor.goesUnseen(top: 1100, bottom: 1900, natural: 1900))
    }

    /// **Where no row shows over the room, the page shows its last row again**: his answers folded away each item that
    /// showed, and the page stood empty while items stood over the view. Not while a row shows (that move pulled it
    /// down under his finger), and not with no room.
    @Test func aPageThatShowsNoRowShowsItsLastRowAgain() {
        var floor = page(natural: 1900)
        floor.look(page: [Item(id: 1, cardFolded: false, goes: false), Item(id: 2, cardFolded: false, goes: true)],
                   natural: 1900) { _ in true }
        // the rows' end is 1000 (the last 44 points blank): the view from 960 shows none of them
        #expect(floor.showsNoRow(top: 960, natural: 1000, foot: 44))
        #expect(!floor.showsNoRow(top: 900, natural: 1000, foot: 44))
        #expect(!page().showsNoRow(top: 960, natural: 1000, foot: 44))
    }
}
