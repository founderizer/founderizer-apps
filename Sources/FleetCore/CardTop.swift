import Foundation

/// **A card over the window that gets shorter keeps its top edge where it stands** (the job's card, `fleetModal`; the
/// owner, 1 December 2026, of a press on a request's card: "ALL cards need to be super responsive and smooth").
///
/// The job's card is as high as its content, in the middle of the window. A job that waits on a request of his has that
/// request's card first, and his press folds it at once: the job's card got 475 points shorter and stood in the middle
/// again, so its top, and the folded card under the pointer, went down by half that, about 240 points; 5 seconds later
/// his answer went, the request's card gave its place to the job's own line, and the card moved again (measured in a
/// copy of the app with his fleet, 1 December 2026).
///
/// So the card stands in the middle when it comes, and a card that gets shorter keeps its top: its foot comes up. One
/// that gets taller keeps its top as long as it is no taller than when it took that top, and stands in the middle again
/// past that, as it did. A window of another height puts the card in the middle again. The places are counted in the
/// window's room, from its top.
public struct CardTop: Equatable, Sendable {
    /// The card's top in its last layout, and the room that it stood in then.
    private var top: Double?
    private var room: Double?

    public init() {}

    /// The top of a card `height` points high in a room `room` points high, which the next layout keeps. **A layout that
    /// only measures keeps nothing**: the card's window also lays the card out in a room of 0 points and in one of its own
    /// height, between two layouts in the window's room, and each of them put the card in the middle again (measured in a
    /// copy of the app, 1 December 2026). A room that cannot hold the card is such a layout; the one of its own height
    /// has no height of its own to give (`fleetModal`'s placement leaves it out).
    @discardableResult
    public mutating func place(height: Double, room: Double) -> Double {
        let middle = max(0, (room - height) / 2)
        guard room.isFinite, room >= height else { return middle }
        let placed = self.room == room ? min(top ?? middle, middle) : middle
        top = placed
        self.room = room
        return placed
    }
}
