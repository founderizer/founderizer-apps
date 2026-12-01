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
/// its going moves nothing that shows. A card that Undo opens again gives its room back in the frame that it opens; one
/// that a press opens takes its room back as it grows (`opens`).
///
/// The room counts in the frame of the fold, before the folded card has a height of its own: it is the card's whole
/// open height then, and the fold's own height more stands under the view for that frame (where nothing shows), until
/// the folded height comes (`measured`, which then says that the chat must draw its room again).
///
/// **A press inside a card that makes it shorter keeps the rows over it the same way** (`shrinks`; the reviews of 1
/// December 2026): Details or Show less closed, an answered card that he opened and folds again, a key's form that
/// closes over his save, his Needs clarification field that goes once his words went. No answer folds such a card, so
/// the chat cannot see the change in the reading: the card says it in the update of the press.
///
/// **While a card holds a room, the room takes up each change of the card's height** (the reviews' second round): it is
/// the height that the card had when its room began, less its height now, so a line that he types in its answer, a reply
/// in its talk, Details opened again or an answered card that he opens move nothing over the card, and a card that grows
/// past that height has no room left. A fold at his answer after a shrink adds its own part, from the card's height just
/// before the fold and by the fold's rule (its top in the view when its folded height comes); Undo takes that part away
/// in its own frame.
public struct FoldRoom: Equatable, Sendable {
    /// The height that each card's room keeps the place of: its height in its last layout while it stood open here
    /// with no room, or its height when a shrink began its room (the more of the two).
    private var open: [Int: Double] = [:]
    /// Each card's height in its last layout since its room began (none in the frame of a fold or a shrink, until its
    /// new height comes).
    private var now: [Int: Double] = [:]
    /// The cards whose height `now` came while they stood folded.
    private var nowFolded: Set<Int> = []
    /// For a card that folded, its height just before the fold: where the fold's part of its room begins.
    private var before: [Int: Double] = [:]
    /// Each card's top stands in the view now (`seen`).
    private var inView: [Int: Bool] = [:]
    /// The room of a shrink: whether the card's top stood in the view when its first height after the shrink came, or
    /// true for a press that stood over all that goes. Its room stays as that moment said, also when he scrolls after it.
    private var anchored: [Int: Bool] = [:]
    /// The room of a fold, by the same rule: whether the card's top stood in the view when its folded height came.
    private var foldAnchored: [Int: Bool] = [:]
    /// Each card's height in its last layout, open or folded: the height that a press inside it gives up (`shrinks`),
    /// also for a card that never stood open here (an answered card that he opened).
    private var last: [Int: Double] = [:]
    /// The cards that a press inside them made shorter (`shrinks`) since the chat's last move to its newest row.
    private var shrunk: Set<Int> = []
    /// The cards that hold a room and that a press inside them makes taller (`opens`), until their new height comes.
    private var growing: Set<Int> = []

    public init() {}

    /// The card of request `id` had `height` points in its last layout, standing `isFolded` or open. True when the
    /// chat must draw its room again: the first height after a fold, a shrink or a press that makes it taller, and a
    /// change between folded and open. **A later height of a card that holds a room draws nothing** (a line that he
    /// types, each frame of a window that he resizes): the chat's whole body takes tens of milliseconds, and a room that
    /// followed such a height one update later kept nothing in place (a card that got shorter had moved the rows already;
    /// one that got taller moves nothing). The room takes it up at the chat's next draw, and the next press counts from it.
    @discardableResult
    public mutating func measured(_ id: Int, height: Double, folded isFolded: Bool) -> Bool {
        last[id] = height
        let grew = growing.remove(id) != nil
        guard shrunk.contains(id) || (isFolded && open[id] != nil) else {
            // a card that never stood open here (folded at the chat's first frame) has no room
            if isFolded { return false }
            let had = now[id] != nil
            open[id] = height
            forget(id)
            return had
        }
        let wasFolded = nowFolded.contains(id)
        var changed = now[id] == nil || wasFolded != isFolded || (grew && now[id] != height)
        if isFolded {
            // the fold's first height: its part begins at the card's height just before it
            if before[id] == nil {
                before[id] = wasFolded ? open[id] : (now[id] ?? open[id])
                changed = true
            }
            if foldAnchored[id] == nil { foldAnchored[id] = inView[id] ?? false }
            nowFolded.insert(id)
        } else {
            // it stands unfolded (a shrink's height, or Undo): no fold's part
            before[id] = nil
            foldAnchored[id] = nil
            nowFolded.remove(id)
            if anchored[id] == nil { anchored[id] = inView[id] ?? false }
        }
        now[id] = height
        return changed
    }

    /// The top of the card of request `id` came into the view, or left it.
    public mutating func seen(_ id: Int, topInView: Bool) {
        inView[id] = topInView
    }

    /// **A press inside the card of request `id` makes it shorter in this update** (Details or Show less closed, an
    /// answered card that he opened and folds again, a key's form that closes over his save, his clarification field
    /// that goes): its room is the height that it had in its last layout, or the height that its room keeps already where
    /// that is more, less its new height once that comes (`measured`), or none if its layout brings none (`stood`).
    /// `pressedOver`: all that goes stands under the place that he pressed (the card's title; Details on an open card
    /// whose reason stands whole), which stands in the view, so the card keeps its room also with its top over the view;
    /// else its top in the view decides, as for a fold (Save at the foot of a key's form). A card that kept its room
    /// keeps it at a second shrink, as a fold's room does; one whose room was not kept begins again from its height now.
    /// A card with no layout yet has no room.
    public mutating func shrinks(_ id: Int, pressedOver: Bool) {
        let holds = holdsRoom(id)
        // the anchor of the room that it holds: a shrink's, or a fold's for a card that only folded
        let held = shrunk.contains(id) ? anchored[id] : foldAnchored[id]
        let start = holds && held == false ? 0 : open[id] ?? 0
        let tall = max(start, last[id] ?? 0)
        guard tall > 0 else { return }
        let kept = holds && held == true
        // an answered card that he opened and folds again: the press's own part begins at its height before the press
        let foldedBefore = nowFolded.contains(id)
        open[id] = tall
        forget(id)
        if foldedBefore { before[id] = last[id] }
        anchored[id] = pressedOver || kept ? true : nil
        shrunk.insert(id)
    }

    /// The card of request `id` shrank, or folded (`isFolded`), and no new height came: its layout stands as tall as it
    /// stood (a press that changed nothing that shows; a key's card whose check gives its place to the folded card with
    /// no change on the screen). Its last height is its height since. True when the room changed: the chat draws its
    /// room again.
    @discardableResult
    public mutating func stood(_ id: Int, folded isFolded: Bool) -> Bool {
        growing.remove(id)
        guard open[id] != nil, let height = last[id] else { return false }
        if isFolded {
            guard shrunk.contains(id), !nowFolded.contains(id) else { return false }
            before[id] = before[id] ?? now[id] ?? open[id]
            if foldAnchored[id] == nil { foldAnchored[id] = inView[id] ?? false }
            nowFolded.insert(id)
        } else {
            guard shrunk.contains(id), now[id] == nil else { return false }
            if anchored[id] == nil { anchored[id] = inView[id] ?? false }
        }
        now[id] = height
        return true
    }

    /// The card of request `id` holds a room now: it shrank, or folded after it stood open here.
    public func holdsRoom(_ id: Int) -> Bool { shrunk.contains(id) || now[id] != nil }

    /// **A press inside the card of request `id` makes it taller in this update** (Details opened, the folded card
    /// opened, a key's form open again over a failed step): its room takes up the growth once its new height comes
    /// (`measured`). In the frame of the growth the card has grown into its room, which then stands wholly under the
    /// view: the chat takes no room away until that height comes (`waitsForHeight`; in a copy of the app it did, and
    /// every row over the card went down by the growth).
    public mutating func opens(_ id: Int) {
        if holdsRoom(id) { growing.insert(id) }
    }

    /// **The room counts a card's whole height for now**: a card of it folded or shrank, and its height since has not
    /// come; or a card of it grows into it (`opens`). The room then stands under the view for a frame, more than it keeps, and is no room that he scrolled away
    /// from.
    public func waitsForHeight(folded foldedNow: Set<Int>) -> Bool {
        !growing.isEmpty || foldedNow.union(shrunk).contains { id in
            guard open[id] != nil else { return false }
            let unknown = foldedNow.contains(id) ? !nowFolded.contains(id) : now[id] == nil
            return unknown && ((anchored[id] ?? inView[id] ?? false) || (foldAnchored[id] ?? inView[id] ?? false))
        }
    }

    /// The room at the chat's end for the cards that stand folded now (`foldedNow`) or shrank by a press inside them
    /// (`shrinks`), stood open here before, and had their top in the view: the height that each gave up. `cards`: the
    /// requests that the chat shows, or nil for all; a card that left the chat takes its room with it.
    public func room(folded foldedNow: Set<Int>, in cards: Set<Int>? = nil) -> Double {
        foldedNow.union(shrunk).reduce(0) { sum, id in
            guard cards?.contains(id) ?? true, let tall = open[id] else { return sum }
            let shrinkKept = shrunk.contains(id) && (anchored[id] ?? inView[id] ?? false)
            guard foldedNow.contains(id) else {
                // unfolded: in the frame of Undo, its height before the fold, which it takes again
                let height = nowFolded.contains(id) ? before[id] : now[id]
                return shrinkKept ? sum + max(0, tall - (height ?? 0)) : sum
            }
            let isFolded = nowFolded.contains(id)
            // the fold's part, from the height just before the fold, and a shrink's part over it
            let from = before[id] ?? (isFolded ? tall : now[id] ?? tall)
            let height = isFolded ? now[id] ?? 0 : 0
            var part = foldAnchored[id] ?? inView[id] ?? false ? max(0, from - height) : 0
            if shrinkKept { part += max(0, tall - from) }
            return sum + part
        }
    }

    /// The chat goes to its newest row: the cards that stand folded now (`foldedNow`) give up their room, and count as
    /// cards that never stood open here. A card that stands open keeps its height, for its own fold later; one that a
    /// press inside it made shorter stands open at the height that it has now.
    public mutating func clear(folded foldedNow: Set<Int>) {
        for id in foldedNow.union(shrunk) {
            open[id] = foldedNow.contains(id) ? nil : last[id]
            forget(id)
        }
        shrunk = []
        growing = []
    }

    /// The room of the card of request `id` is no more: its heights since, its fold's place and both anchors.
    private mutating func forget(_ id: Int) {
        now[id] = nil
        nowFolded.remove(id)
        before[id] = nil
        anchored[id] = nil
        foldAnchored[id] = nil
    }
}
