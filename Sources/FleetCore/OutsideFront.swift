import Foundation

/// **The keys of the app after it came to the front from outside.** The owner's own agent can bring the app to the
/// front (`setup_show`, and the sign of `founderizer-cli guide`), and any process of the owner's user can do the same
/// through the app's program. At that moment the owner may be typing in another window: the next keys of that typing
/// would land in the app, in the field that has the cursor, on a default button (the paid press "Make the server", the
/// Continue of "Name your manager") or on a page that takes plain keys (a number and Return answer a request on Needs
/// you). So after such a front the app takes no key press until the owner's first click in it, or until the owner
/// leaves it and comes back by themselves (the owner's "Yes, build it" of 15 November 2026 to the plan
/// `agent-install-app-map-plan.md`, section 4: that rule for the paid press, made here for every key because a review
/// found the same fault at the name's field).
///
/// **It holds unless the app is in front and the owner clicked in it since it came there**: an owner who works in
/// the app keeps their keys when their agent asks for the front. A key counts as no such sign, because the first
/// stray key would then end the hold that it is meant to meet. **No key passes, with Command too**: Command and
/// Return sends the message of a chat, and Command and W closes the window.
///
/// **A page that changed from outside holds the keys also for an owner who works in the app** (`setup_show` for a
/// place of the fleet's own pages): the keys that the owner types at that moment are for the page that went, a
/// message in a chat's box for one, and on the page that came they would do another thing (on Needs you a number and
/// Return answer a request). So that owner loses their keys until their next click, as an owner who comes from
/// another window does.
///
/// **After a page that changed from outside, the first click reaches no control** (`holdsClick`): that click was
/// aimed at the page that went, and on the page that came it would land on another control (an option of a request
/// on Needs you, the "−" that takes access away on Can use). So the first click only ends the hold: the app drops
/// its mouse-down, and with it its drags and its mouse-up. A front that changed no page drops no click. Leaving
/// the app ends this hold too: the owner who comes back sees the page that came, and clicks on what they see.
///
/// **The click that is dropped is a whole click that began after the change.** No page changes from outside while
/// a mouse button is down (`ShowRules`: `setup_show` refuses then), so a change never cuts a click in two. Until 15
/// November 2026 a click that was under way at the change counted as the dropped one, and the next click reached
/// the app: a review showed that this next click can come 100 ms later, on a page that the owner did not see yet.
///
/// **A double click is one click**: a mouse-down with a click count above 1 that follows a dropped mouse-down is
/// the same click series, aimed at the page that went, and is dropped too, with its mouse-up. macOS counts by time
/// and place, so a fast second click close to the first is dropped with it. The next single click reaches the app.
///
/// **Its state is three closed values**: the hold (`Hold`: none, the keys, or the keys and the next click), whether
/// the owner clicked since the app came to the front (`clicked`), and the click that it answered last (`LastClick`:
/// none, one that reached the app, or one that it dropped, with its button down or up). A held click without held
/// keys, or a dropped button of a click that reached the app, cannot be written.
///
/// A value type with no clock: the app's side wires it to its own events (`AppFront`).
public struct OutsideFront: Equatable, Sendable {
    private enum Hold: Equatable, Sendable {
        case none
        /// The app takes no key press.
        case keys
        /// The app takes no key press, and drops the next click: a page changed from outside.
        case keysAndClick
    }

    private enum LastClick: Equatable, Sendable {
        /// No click since the start or the last leave.
        case none
        /// The last mouse-down reached the app's controls.
        case reached(Event?)
        /// The last mouse-down was dropped: a later mouse-down of the same click series is dropped too, and while
        /// `buttonDown` its drags and its mouse-up go with it.
        case dropped(Event?, buttonDown: Bool)
    }

    private var hold = Hold.none
    /// The owner clicked in the app while it was the app in front, and it did not leave the front since.
    private var clicked = false
    private var lastClick = LastClick.none

    /// The app takes no key press now.
    public var holdsKeys: Bool { hold != .none }
    /// The app drops the next click: a page changed from outside, and the owner did not click since.
    public var holdsClick: Bool { hold == .keysAndClick }

    /// **One mouse-down, by what AppKit says of it**: its number (`NSEvent.eventNumber`), its time
    /// (`NSEvent.timestamp`) and its place in a click series (`NSEvent.clickCount`: 2 for the second mouse-down of a
    /// double click). The time is in it because an event that a program made can carry any number.
    public struct Event: Equatable, Sendable {
        public var number: Int
        public var time: Double
        public var count: Int

        public init(number: Int, time: Double, count: Int = 1) {
            self.number = number
            self.time = time
            self.count = count
        }
    }

    public init() {}

    /// The app was asked to the front from outside. `appInFront`: it is the app in front at that moment.
    /// `pageChanged`: the ask changed the page that the window shows, so the hold comes for every owner, and the
    /// next click only ends it. The caller changes no page while a mouse button is down (`ShowRules`).
    public mutating func came(appInFront: Bool, pageChanged: Bool = false) {
        if pageChanged {
            hold = .keysAndClick
        } else if !appInFront || !clicked, hold == .none {
            hold = .keys
        }
    }

    /// A click in the app (its mouse-down). Each click ends a hold: the owner is at the app's window. It counts for
    /// later only when the app is the app in front (`appInFront`): macOS can give a click to a window in the back
    /// without bringing its app forward, and the guide's sign can reach the app after its program brought it forward,
    /// so such a click must be worth nothing then. **True when the click reaches the app's controls**: false for the
    /// first click after a page changed from outside, which the app drops.
    ///
    /// **One event is one click, whichever watch asks first** (`event`): the app has more than one watch of its
    /// mouse-downs (the hold's own, and the one that opens the app's menu on a right click), and AppKit gives them no
    /// fixed order. Each asks this rule with the event, and the second one that asks for the same event gets the
    /// first one's answer: else the second ask would count as a second click, and a dropped click would pass.
    ///
    /// **A later mouse-down of a click series whose mouse-down before it was dropped is dropped too** (the event's
    /// `count` above 1): a double click is one click for the hold.
    @discardableResult
    public mutating func click(appInFront: Bool, event: Event? = nil) -> Bool {
        if let event, answered(event) { return lastReaches }
        let sameSeries: Bool
        if case .dropped = lastClick { sameSeries = (event?.count ?? 1) > 1 } else { sameSeries = false }
        let reaches = !holdsClick && !sameSeries
        hold = .none
        if appInFront { clicked = true }
        lastClick = reaches ? .reached(event) : .dropped(event, buttonDown: true)
        return reaches
    }

    /// Whether `event` is the mouse-down that `click` answered last: a watch that asks for it again counts nothing.
    public func answered(_ event: Event) -> Bool {
        switch lastClick {
        case .none: false
        case .reached(let last), .dropped(let last, _): last == event
        }
    }

    private var lastReaches: Bool {
        if case .dropped = lastClick { return false }
        return true
    }

    /// A drag with a button down, or a button's release (`up`). True when it reaches the app's controls: false while
    /// it belongs to a click whose mouse-down the app dropped.
    public mutating func pointer(up: Bool) -> Bool {
        guard case .dropped(let event, buttonDown: true) = lastClick else { return true }
        if up { lastClick = .dropped(event, buttonDown: false) }
        return false
    }

    /// The app is no longer the app in front: what comes next is a new arrival. A release that belongs to a dropped
    /// mouse-down is still dropped after it (`LastClick.dropped(..., buttonDown: true)`).
    public mutating func leftFront() {
        hold = .none
        clicked = false
        if case .dropped(_, buttonDown: false) = lastClick { lastClick = .none }
    }

    /// Whether a key press reaches the app.
    public var takesKeys: Bool { !holdsKeys }
}
