import FleetCore
import Foundation

/// **When one link gives its company this phone's sealed push token** (B9 10.7, "A delayed `device`" and "A cheap
/// check of the fleet's id"; D162's gate; piece m4). Pure: each input carries what it needs, and the host
/// (`CompanyLinks`) sends what it says and keeps it in the link's own folder.
///
/// - **Only an active link**: a link that waits, that waits for its 4-digit check (the join's phase `checking`), that
///   leaves or that ended sends no `device`, so no token goes before the check is right (D162). The first `device`
///   goes when the link becomes active, and its delay counts from then.
/// - **A pending `device`** at each start of the app, at a new token from Apple, when the link becomes active, and when
///   `list` gives a fleet's id other than the one of the last value that the hub took (a new key id comes with a new
///   build, so with a start; a `gone` of our side reaches no phone, and the next start gives a new value). It goes after
///   its own random delay of 0 to 60 seconds of time in front (`frontPassed`), and a delay that the background or the
///   app's end cut short goes on at the next time in front, so the companies' logs do not show one second for one
///   phone. A new reason while one is pending keeps its delay. Each one is sealed when it goes, with the token of then.
/// - **The tie-break**: while another active link of this phone shows the same fleet's id, the link that has not
///   sealed for that id gets no `device` (the hub's key is new for each ask, so it names no company: 10.24); the
///   other keeps its pings. It goes once that link ends or shows another id.
struct CompanyLinkDevice: Codable, Equatable, Sendable {
    /// The longest delay, in seconds of time in front.
    static let delayMost: TimeInterval = 60

    /// The fleet's id of the last value that the hub took, or nil.
    var sealedFleet: String?
    /// The count of the last `device` that went: the next one goes above it and above the link's own count.
    var count = 0
    /// Seconds of time in front before the pending `device` goes, or nil while none is pending.
    var pending: TimeInterval?
    /// The id of the `device` in flight in this run of the app, and the fleet's id that it sealed. Not kept: a start
    /// gives a new one.
    var request: String?
    var sentFleet: String?
    /// The fleet's id of the last `device` that got a final answer in this run, taken or refused: a refusal is not
    /// asked again for the same id until the next reason.
    var answeredFleet: String?
    /// True once the link was seen active.
    var wasActive = false

    enum CodingKeys: String, CodingKey { case sealedFleet, count, pending, wasActive }

    /// What one pass says to do.
    enum Act: Equatable, Sendable {
        case nothing
        /// Seal the token for this fleet's id and send `device` with this count.
        case send(fleet: String, count: Int)
    }

    /// A reason for a new `device` (a start, a new token): pending with a new delay, or with the one that it has.
    mutating func want(delay: TimeInterval) {
        if pending == nil { pending = min(max(delay, 0), Self.delayMost) }
    }

    /// **One pass** for `link`, with `others` (this phone's other links) and the seconds of time in front since the last
    /// pass. `delay` gives a new random delay.
    mutating func pass(_ link: SharedLink, others: [SharedLink], frontPassed: TimeInterval,
                       delay: () -> TimeInterval) -> Act {
        guard link.phase == .active else {
            pending = nil           // a later activation counts its delay from then
            request = nil
            sentFleet = nil
            answeredFleet = nil
            wasActive = false
            return .nothing
        }
        if let left = pending { pending = left - max(frontPassed, 0) }      // before a new reason: its delay counts from now
        if !wasActive {
            wasActive = true
            want(delay: delay())
        }
        if let fleet = link.fleet, fleet != sealedFleet, fleet != answeredFleet, fleet != sentFleet { want(delay: delay()) }
        guard let left = pending, left <= 0, request == nil, let fleet = link.fleet,
              !Self.blocked(link, fleet: fleet, sealed: sealedFleet, others: others) else { return .nothing }
        return .send(fleet: fleet, count: max(link.count, count) + 1)
    }

    /// The `device` of `id` went, sealed for `fleet`, with `count`.
    mutating func sent(_ id: String, fleet: String, count: Int) {
        pending = nil
        request = id
        sentFleet = fleet
        self.count = count
    }

    /// The hub's answer to the `device` in flight: `ok` keeps its fleet's id; `order` (a count at or under the hub's)
    /// sends a new one at once, above it; any other refusal sends none until the next reason.
    mutating func answered(ok: Bool, code: String?) {
        answeredFleet = sentFleet
        if ok {
            sealedFleet = sentFleet
        } else if code == "order" {
            count += 1
            pending = pending ?? 0
        }
        request = nil
        sentFleet = nil
    }

    /// No `device` for a link that has not sealed for `fleet` while another active link of this phone shows it.
    static func blocked(_ link: SharedLink, fleet: String, sealed: String?, others: [SharedLink]) -> Bool {
        sealed != fleet && others.contains { $0.id != link.id && $0.phase == .active && $0.fleet == fleet }
    }
}
