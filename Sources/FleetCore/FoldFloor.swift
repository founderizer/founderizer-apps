import Foundation

/// **A request's card that folds in the iPhone's chat keeps its top edge where it stands** (the owner, 1 December 2026,
/// of a card whose Done he pressed in his chat: "the UI did not respond at all ... ALL cards need to be super
/// responsive and smooth"; he answers many cards from his iPhone). The Mac's chat keeps it with `FoldRoom`; Windows'
/// thread with the same rule as this one (Founderizer.Core's FoldFloor).
///
/// His press folds the card over 250 ms, frame by frame. A chat stands at its end, and the scroll view keeps its end on
/// the composer, so the height that the card gave up pulled every row over it down by that height in those 250 ms: an
/// older card stood where he had pressed. `FoldRoom` counts the room from each card's measured heights, a layout behind
/// the card: in a fold that moves in each frame, that room came a frame late in each frame, and the rows moved by the
/// fold's largest step. **So the chat keeps its own height as a least height** (`least`): set in the frame that a card
/// begins to fold, and drawn in the same layout as the card, so the chat's height does not change, nothing over the
/// card moves, and the rows under it come up into a room at the chat's end.
///
/// **Only for a card whose top stands in the view**, as the Mac's: a card whose top stands over the view or under a bar
/// (he pressed an option at the foot of a long card) folds as before, toward the rows under it, so that the folded card
/// comes into the view. The room goes when the chat's rows fill it (`laidOut`), and at the chat's next move to its end
/// (`moved`, `answersEnd`), in a motion (`closing`) that a new fold stops where it stands. **A card that stays open and
/// gets smaller keeps its top in the same way** (`shrinks`).
public struct FoldFloor: Equatable, Sendable {
    /// The chat's least height now, 0 for none.
    public internal(set) var least: Double = 0
    /// One more for each look that found a card folding with its top in the view, also one that left `least` as it was:
    /// a close of the room that such a fold meets stops where it stands, and does not clear the room at its end.
    public private(set) var folds = 0
    /// The cards that stood open at the last look; nil before the first look of this chat.
    private var open: Set<Int>?
    /// **The room that a page keeps under its rows while a fold over its view runs** (`look(page:)`, the iPhone's
    /// Needs you), with no least height then; the chat keeps none.
    public internal(set) var kept: Double = 0

    public init() {}

    /// A look at the chat's cards in the frame that it draws: `nowOpen` stand open, `folded` stand folded or fold now.
    /// `natural` is the height of the chat's rows that shows now: their own height in their last layout, or, while the
    /// room closes in a motion, the height that the close has reached. A card that stood open at the last look and
    /// stands folded now folds in this frame: when each such card's top stands in the view (`topInView`), the chat
    /// keeps the height that it shows; when one stands out of the view, the room goes and the cards fold as before. A
    /// card that comes folded (answered before, an older page) folds nothing. True when `least` changed.
    @discardableResult
    public mutating func look(open nowOpen: Set<Int>, folded: Set<Int>, natural: Double,
                              topInView: (Int) -> Bool) -> Bool {
        defer { open = nowOpen }
        guard let before = open else { return false }
        let foldsNow = before.intersection(folded)
        guard !foldsNow.isEmpty else { return false }
        guard foldsNow.allSatisfy(topInView) else { return clear() }
        folds += 1
        let kept = max(least, natural)
        guard kept != least else { return false }
        least = kept
        return true
    }

    /// **A card that stays open gets smaller** (the owner's "ALL cards need to be super responsive and smooth", 1
    /// December 2026): Details closed, the field of Needs clarification back to its link, a line under the card that
    /// goes ("Not sent", a refusal, "Sending…"), a line that he deletes in its box. The chat at its end pulled every row
    /// over the card down by the height that it gave up, in the frame of his tap (measured in the simulator with the
    /// sample fleet: about 30 points for Details, about 21 for "Not sent" with Discard). The chat sees it in the layout
    /// that draws it (`CardShrinks` in the iPhone's chat): when the card's top stands in the view, the chat keeps
    /// `shown`, the height that it showed, as for a fold, and the rows under the card come up into the room; when it
    /// stands out of the view (he closed Details at the foot of a long card), the room goes, and the card gets smaller
    /// as before, toward the rows under it, so that with no room its foot stays under his finger (a room that stood goes
    /// with it, as at a fold over the view). **A press that stands over all that goes keeps the room also with the
    /// card's top over the view** (`pressedOver`; the Mac's rule, 1 December 2026): Details closed on a card whose reason
    /// stands whole takes away only what stands under the link, so with the room nothing over the link moves and the link
    /// stays under his finger; with no room the chat at its end moved the link down by all that went. True when `least`
    /// changed.
    @discardableResult
    public mutating func shrinks(topInView: Bool, shown: Double, pressedOver: Bool = false) -> Bool {
        guard topInView || pressedOver else { return clear() }
        let held = max(least, shown)
        guard held != least else { return false }
        least = held
        return true
    }

    /// The chat's own height in its last layout: rows that fill the room leave none (half a point less is full: the
    /// heights of an Undo's card come back in fractions). True when `least` changed.
    @discardableResult
    public mutating func laidOut(_ natural: Double) -> Bool {
        guard least > 0, natural >= least - 0.5 else { return false }
        least = 0
        return true
    }

    /// The empty room under the chat's last row now.
    public func room(natural: Double) -> Double { least > 0 ? max(0, least - natural) : kept }

    /// **The chat moves to its newest row by itself** (a reply, his answer in words going out): true when the room
    /// closes now. **Not while an answer of his in the chat waits its 5 seconds with Undo** (the Mac's rule of 1
    /// December 2026): the close moved the card that he had just pressed, and its Undo, from under his finger. The end
    /// of that wait closes it (`answersEnd`).
    public func moved(answerWaits: Bool) -> Bool { least > 0 && !answerWaits }

    /// **The last answer of the chat that waited with Undo leaves the wait**: when it went out (`went`), that is the
    /// chat's move to its end, and the room closes; when Undo took it back, its card opens again into the room, which
    /// its rows fill (`laidOut`), and nothing closes: a close then went down while the card came up, and the rows over
    /// it dipped. True when the room closes now.
    public func answersEnd(went: Bool) -> Bool { went && least > 0 }

    /// The chat's move to its end in a motion: the least height goes to the rows' own height, `natural`, in that
    /// motion, and then to none (`clear`). True when there is a room to close; with none, the least height goes now.
    @discardableResult
    public mutating func closing(to natural: Double) -> Bool {
        guard room(natural: natural) > 0 else {
            clear()
            return false
        }
        least = natural
        return true
    }

    /// The room goes at once. True when `least` changed.
    @discardableResult
    public mutating func clear() -> Bool {
        guard least != 0 || kept != 0 else { return false }
        least = 0
        kept = 0
        return true
    }

    /// A new view of the chat (it left the screen, or its scroll view is new): no room, and its cards' next look
    /// primes.
    public mutating func reset() {
        least = 0
        kept = 0
        open = nil
    }
}

/// **Each card's own height in the chat's layouts** (`FoldFloor.shrinks`): a card that measures smaller than in its
/// last layout at the same width got smaller in this one, in the layout that draws it, so the chat keeps its height in
/// that layout (a least height set at a measure of the card after its layout came a frame late, and the rows over it
/// moved by that frame's step). Half a point less is the same height. **One record for each card**: a new width starts
/// the card again, so a height at another width never counts against it (a record kept for each width compared, after
/// the width came back, with a height from before a change seen at the other width). The chat measures its cards at
/// one width (`LeastHeight`); where a container measured them at two widths in turn, no shrink counts, and the chat moves
/// as before. **Not in a card's first moment** (`settles`): a new card settles its own measures in its first layouts (a
/// reason longer than four and a half lines is cut to three after the first one), and a room kept for that stood at the
/// chat's end under a card that had just come.
public struct CardHeights: Equatable, Sendable {
    /// A card's first measures settle in this time from its first layout here, or its first at a new width: in seconds.
    public static let settles: Double = 0.25

    private struct Card: Equatable, Sendable {
        var width: Double
        var height: Double
        var since: Double
    }

    private var cards: [Int: Card] = [:]

    public init() {}

    /// The card `id` measured `height` at `width` in the layout that runs now, at `now` (seconds of a steady clock).
    /// True when it got smaller than in its last layout at that width, and its first moment at that width has passed.
    /// A new width starts the card again.
    public mutating func measured(_ id: Int, width: Double, height: Double, at now: Double) -> Bool {
        guard let last = cards[id], abs(last.width - width) < 0.5 else {
            cards[id] = Card(width: width, height: height, since: now)
            return false
        }
        cards[id] = Card(width: width, height: height, since: last.since)
        return height < last.height - 0.5 && now - last.since >= Self.settles
    }

    /// A new view of the chat: its cards start again.
    public mutating func reset() { cards = [:] }
}

/// **A card that a press makes taller keeps the chat's top** (the owner, 1 December 2026: "ALL cards need to be super
/// responsive and smooth"; the Mac's chat, which keeps its top on a size change). The iPhone's chat at its end keeps its
/// end on the composer when its content changes (`defaultScrollAnchor(.bottom, for: .sizeChanges)`): Details opened on
/// a card there moved the card's title and the link up by all that it opened, under his finger, over the link's 0.2 s
/// (measured in the simulator with the sample fleet: about 30 points).
///
/// **From the press on, the chat keeps its top** (`keeps`): the card grows under the link, toward the composer, in each
/// frame of the press's motion, and nothing over it moves; the chat does not go to its end for a later change of its
/// content alone, which took the opened card up a moment after. **A touch that ends with no drag leaves the chat's
/// following as it was at the touch** (`touched`): counted from where the view stands, the growth under it ended the
/// following of a reply at his next tap (the second reading of 1 December 2026). **The chat's following stays as it
/// was for the rest**: a change of its room for rows (the keyboard, the composer, a bar) brings its end over the composer
/// again, and its move to its newest row (a reply, his message, his answer in words or one that went, a row that comes
/// at its end) goes there as before; each of those, and his own drag, ends the keep. A growth into the room of a card
/// that folded or got smaller (`FoldFloor`) changes no height: the room takes it.
///
/// **Known limit** (measured in the simulator): while the keep stands, a change of height over the pressed card (a
/// picture that takes its place, a card answered on another device that folds) moves the rows that show by that change.
/// Once the chat's end stands under the view, its bottom anchor holds nothing either (a field that came in a card over
/// the pressed one moved it down 92 px with the bottom anchor in place); at the chat's end it held them.
public struct TopKeep: Equatable, Sendable {
    /// The chat keeps its top now: its anchor for a change of its size is its top, and it does not go to its end for a
    /// change of its content alone.
    public private(set) var keeps = false

    public init() {}

    /// A press inside a card makes it taller in this update: Details opened, the field of Needs clarification opened.
    public mutating func grows() { keeps = true }

    /// The chat's geometry changed: its room for rows (`room`: the keyboard, the composer, a bar), or its content alone.
    /// True when the chat, if it follows its end, goes there now: at a change of its room always, which ends the keep; at
    /// a change of its content alone only while nothing keeps its top.
    public mutating func changed(room: Bool) -> Bool {
        if room { keeps = false }
        return !keeps
    }

    /// A touch of his on the chat ended with no drag (a drag ends the keep): it follows its end when it stands there now
    /// (`atEnd`), or, while a press keeps its top, when it followed its end as the touch began (`followed`).
    public func touched(atEnd: Bool, followed: Bool) -> Bool { atEnd || (keeps && followed) }

    /// The chat moves to its newest row by itself, or his drag takes it: the keep ends. True when it kept.
    @discardableResult
    public mutating func end() -> Bool {
        defer { keeps = false }
        return keeps
    }
}
