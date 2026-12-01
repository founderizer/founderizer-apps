import Foundation

/// **An item that folds on the iPhone's Needs you keeps the rows over it where they stand** (the owner, 1 December
/// 2026, of his press of Done on a card: "the UI did not respond at all ... ALL cards need to be super responsive and
/// smooth"; he answers most cards on that page of his iPhone). His press folds the item's card to its two lines over
/// 250 ms, and the hub's reading later folds the whole item away over 250 ms more. A page that stands at its end cannot
/// stand past it, so each fold pulled every row over the item down by the height that it gave up (measured in the
/// simulator with the sample fleet: the card over it went down 152 points in four frames), and his next tap could land
/// on another card. The page keeps its height as the chat does (`FoldFloor`), from the frame that an item whose top
/// shows begins either fold, and the rows under it come up into a room at the page's end.
///
/// **The page has no move to its end** (a chat has a reply, or his own message), so its room goes only where nothing
/// that shows moves (`goesUnseen`), and the page shows its last row again by itself only where no row shows
/// (`showsNoRow`).
extension FoldFloor {
    /// One item of the page, as it stands in the frame that the page draws.
    public struct PageItem: Equatable, Sendable {
        public let id: Int
        /// Its card stands folded by its own rule: from his press while his answer waits or goes, or answered.
        public let cardFolded: Bool
        /// The item folds away now, or has folded.
        public let goes: Bool

        public init(id: Int, cardFolded: Bool, goes: Bool) {
            self.id = id
            self.cardFolded = cardFolded
            self.goes = goes
        }
    }

    /// **The page's look at its items** (`look`): each item folds twice, its card at his press and the whole item at
    /// the hub's reading, and each is a fold of its own. So the item's fold keeps the page's height also when the room
    /// of its card's fold went in between (rows filled it, or he scrolled it away): counted as one fold, the item went
    /// as a fold seen before, and the rows over it dropped by its folded height. `topInView` takes an item's id.
    ///
    /// **A fold whose card's top shows keeps the page's height** (`least`): nothing over it moves, and the rows under
    /// it come up into a room at the end. **A fold over the view keeps the room's size** (`kept`, with no least height
    /// while it runs): the page shrinks with that fold in each of its frames, so at the page's end the scroll view's
    /// clamp keeps the rows that show where they stand, and a card folded there comes down into the view, as before
    /// this change. The chat's rule took the room away at such a fold, and every row in view dropped by it in one
    /// frame; a kept height lifted the rows under the card into his finger's place and left his folded card and its
    /// Undo over the screen (both readers of 1 December 2026, two rounds). With no room, a fold over the view is as
    /// before. In a frame with both, the page keeps its height: the card that shows is his. `foldsEnded` makes the
    /// kept room a least height again once the folds over the view have run.
    @discardableResult
    public mutating func look(page items: [PageItem], natural: Double, topInView: (Int) -> Bool) -> Bool {
        var open = Set<Int>(), folded = Set<Int>()
        for item in items {
            let card = item.id &* 2, whole = card &+ 1
            if item.cardFolded || item.goes { folded.insert(card) } else { open.insert(card) }
            if item.goes { folded.insert(whole) } else { open.insert(whole) }
        }
        let was = (least, kept), roomNow = room(natural: natural), counted = folds
        var shows = false
        // every fold that begins is counted, and the base rule keeps the height; the page then picks its own
        look(open: open, folded: folded, natural: natural) { key in
            if topInView(key >> 1) { shows = true }
            return true
        }
        guard folds != counted else { return false }
        if shows {
            least = max(was.0, natural + was.1)
            kept = 0
        } else {
            least = 0
            kept = max(was.1, roomNow)
        }
        return (least, kept) != was
    }

    /// **The folds over the view have run** (the page's 300 ms after a fold): a kept room becomes a least height
    /// again, the rows' height now and the room, so that a later fold that shows keeps the page where it stands. True
    /// when the room changed its form; the page's height stays as it is.
    @discardableResult
    public mutating func foldsEnded(natural: Double) -> Bool {
        guard kept > 0 else { return false }
        least = natural + kept
        kept = 0
        return true
    }

    /// **The room can go with nothing that shows moving**: the part of the page between its bars (`top`, `bottom`, in
    /// the page's content) stands wholly over a room that is there (`natural` is the rows' own height), or the page
    /// stands at its top, where a page shorter than the view keeps its rows. Not while any of the room shows under the
    /// rows: its going pulled every row over it down by the part that showed, which is the fault again. **Not for a
    /// room of nothing** (the frame of the look, or a card whose fold has not begun yet): the view stands over it, and
    /// a fold that began after it went pulled the rows over the card down.
    public func goesUnseen(top: Double, bottom: Double, natural: Double) -> Bool {
        (least > 0 || kept > 0) && ((room(natural: natural) > 0.5 && bottom <= natural + 0.5) || top <= 0.5)
    }

    /// **No row of the page shows over its room**: the part that shows starts at most `foot` over the rows' end, the
    /// blank under the last row and a touch's height of it. His answers folded away every item that showed while items
    /// stood over the view, and the page stood empty until he scrolled: so the page shows its last row again (a scroll
    /// of its own, which moves nothing that he could touch), and its room then goes unseen.
    public func showsNoRow(top: Double, natural: Double, foot: Double) -> Bool {
        room(natural: natural) > 0 && top >= natural - foot - 0.5
    }
}
