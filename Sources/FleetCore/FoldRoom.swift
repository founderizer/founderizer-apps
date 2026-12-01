import Foundation

/// **A request's card that folds in a chat keeps its top edge where it stands** (the owner, 1 December 2026, of a card
/// whose Done he pressed in his chat with the Fleet Manager: "the UI did not respond at all, it took a good 10 seconds
/// before the card showed as done ... ALL cards need to be super responsive and smooth").
///
/// A press folds the card at once, to its title and his answer. A chat stands at its end, so the height that the card
/// gave up pulled every row over it down by that height in the same frame: the folded card stood about 130 points
/// under the pointer, and an older folded card with the same "Done" took its place there (measured in a copy of the
/// app with his chat, 1 December 2026). A scroll view keeps the rows over a card where they stand only while the chat
/// has as much under the view as the card gave up.
///
/// So the chat's end takes that height as room of its own (`room(folded:)`): the rows under the card come up, and
/// nothing over it moves. **Only for a card whose top stands in the view**: the eye is on that card. A card whose top
/// stands over the view (he presses an option at the foot of a long card) folds as before, toward the rows under it,
/// which stay where they stand, and so does a card that folds over the view (an answer from another place). The room
/// goes at the chat's next move to its newest row (`clear(folded:)`), and when it stands wholly under the view, where
/// its going moves nothing that shows. A card that opens again gives its room back in the frame that it opens.
///
/// The room counts in the frame of the fold, before the folded card has a height of its own: it is the card's whole
/// open height then, and the fold's own height more stands under the view for that frame (where nothing shows), until
/// the folded height comes (`measured`, which then says that the chat must draw its room again).
public struct FoldRoom: Equatable, Sendable {
    /// The height of each card in its last layout while it stood open in this chat.
    private var open: [Int: Double] = [:]
    /// The height of each card that folded after it stood open here, in its last layout since.
    private var folded: [Int: Double] = [:]
    /// Each card's top stands in the view now (`seen`).
    private var inView: [Int: Bool] = [:]
    /// Whether each card that folded had its top in the view when its folded height came: its room stays as that
    /// moment said, also when he scrolls after it.
    private var anchored: [Int: Bool] = [:]

    public init() {}

    /// The card of request `id` had `height` points in its last layout, standing `isFolded` or open. True when the
    /// room changed with it: the chat draws its room again.
    @discardableResult
    public mutating func measured(_ id: Int, height: Double, folded isFolded: Bool) -> Bool {
        if isFolded {
            // a card that never stood open here (folded at the chat's first frame) has no room
            guard open[id] != nil, folded[id] != height else { return false }
            folded[id] = height
            if anchored[id] == nil { anchored[id] = inView[id] ?? false }
            return true
        }
        let had = folded[id] != nil
        open[id] = height
        folded[id] = nil
        anchored[id] = nil
        return had
    }

    /// The top of the card of request `id` came into the view, or left it.
    public mutating func seen(_ id: Int, topInView: Bool) {
        inView[id] = topInView
    }

    /// The room at the chat's end for the cards that stand folded now (`foldedNow`), stood open here before, and had
    /// their top in the view: the height that each gave up.
    public func room(folded foldedNow: Set<Int>) -> Double {
        foldedNow.reduce(0) { sum, id in
            guard let tall = open[id], anchored[id] ?? inView[id] ?? false else { return sum }
            return sum + max(0, tall - (folded[id] ?? 0))
        }
    }

    /// The chat goes to its newest row: the cards that stand folded now (`foldedNow`) give up their room, and count as
    /// cards that never stood open here. A card that stands open keeps its height, for its own fold later.
    public mutating func clear(folded foldedNow: Set<Int>) {
        for id in foldedNow {
            open[id] = nil
            folded[id] = nil
            anchored[id] = nil
        }
    }
}
