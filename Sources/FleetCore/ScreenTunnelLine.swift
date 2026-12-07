import Foundation

/// **The order of the setup service's Screen Sharing tunnels** (`ScreenSharingTunnels`): which opens, closes and
/// `closeAll` count, apart from the slow steps, which the service gives (a test gives stand-ins). The state is on
/// `queue`, which does nothing slow, so a close never waits behind an open's SSH and greetings; the slow steps of an
/// open run on `opening`, one open at a time, with the stops of what an open drops or made itself, and the stops of a
/// close or `closeAll` run on `closing`.
///
/// Each open and close takes the next number of the line when its call comes, before any slow step. An open counts
/// (`wanted`) only while no `closeAll` came, and no close of its machine came after it: so `closeAll`, the end of the
/// service's connection, ends every open, also one that waits on `opening` or comes later, and a close of a machine
/// ends each open of that machine that came before it, while a later open may serve again. An ended open makes
/// nothing, ends its wait for SSH's master, or stops what it made, and keeps nothing. Only the side that takes a tunnel
/// out of the state stops it, so no tunnel is stopped twice. Only the setup service and its tests use it; it is
/// public because the setup service is another module.
public final class ScreenTunnelLine<Key: Hashable & Sendable, Tunnel>: @unchecked Sendable {
    /// What a tunnel of before is worth to a new open of its machine.
    public enum Reuse: Sendable {
        /// It serves at this port.
        case serves(Int)
        /// It met another program: it ends, and the open answers with this detail.
        case refused(String)
        /// It does not answer: it ends, and the open makes a new one.
        case stale
    }

    /// The service's slow steps. `wanted`: false once the open no longer counts, so that a wait in `make` (SSH's
    /// master) ends at once.
    public typealias Make = @Sendable (Key, _ wanted: () -> Bool) -> (tunnel: Tunnel?, port: Int, detail: String)

    public static var notOpened: String { "A local Screen Sharing connection could not be opened." }
    public static var invalid: String { "The machine connection is invalid." }

    private let queue = DispatchQueue(label: "fleet.screen-sharing")
    private let opening = DispatchQueue(label: "fleet.screen-sharing.open")
    private let closing = DispatchQueue(label: "fleet.screen-sharing.close")
    private let reuse: @Sendable (Key, Tunnel) -> Reuse
    private let make: Make
    private let stop: @Sendable (Tunnel) -> Void
    private let same: @Sendable (Tunnel, Tunnel) -> Bool

    /// Tunnels that a close took, on their way to `closing`, which alone has them then.
    private struct Taken: @unchecked Sendable { let tunnels: [Tunnel] }

    // On `queue`.
    private var tunnels: [Key: Tunnel] = [:]
    private var arrivals = 0
    /// For each machine, the number of its last close.
    private var closedAt: [Key: Int] = [:]
    private var closedAll = false

    /// `make` ends what it started when it fails, and gives a tunnel only with the port that serves.
    public init(reuse: @escaping @Sendable (Key, Tunnel) -> Reuse, make: @escaping Make,
                stop: @escaping @Sendable (Tunnel) -> Void, same: @escaping @Sendable (Tunnel, Tunnel) -> Bool) {
        self.reuse = reuse; self.make = make; self.stop = stop; self.same = same
    }

    /// An open of `key` (nil: a request that is not valid, which gets its answer at once, with no place in the line).
    /// `reply` comes once.
    public func open(_ key: Key?, reply: @escaping @Sendable (Int, String) -> Void) {
        queue.async {
            guard let key else { reply(0, Self.invalid); return }
            // The number and the place on `opening` come in one step, so the opens run in the order of their numbers.
            self.arrivals += 1
            let ticket = self.arrivals
            self.opening.async {
                let answer = self.open(key, ticket: ticket)
                reply(answer.port, answer.detail)
            }
        }
    }

    /// A close of `key` (nil: a request that is not valid). `reply` comes after the stop of the tunnel that it took; an
    /// open of `key` that this close ended stops what it made itself, later.
    public func close(_ key: Key?, reply: @escaping @Sendable () -> Void) {
        queue.async {
            let taken = Taken(tunnels: key.flatMap { key -> Tunnel? in
                self.arrivals += 1
                self.closedAt[key] = self.arrivals
                return self.tunnels.removeValue(forKey: key)
            }.map { [$0] } ?? [])
            self.closing.async {
                taken.tunnels.forEach(self.stop)
                reply()
            }
        }
    }

    /// The end of the service's connection: every open ends, also one that still waits or comes later. The service
    /// calls it from the connection's interruption handler too, so after an interruption this line refuses each open:
    /// it fails closed.
    public func closeAll() {
        queue.async {
            self.closedAll = true
            let taken = Taken(tunnels: Array(self.tunnels.values))
            self.tunnels.removeAll()
            self.closing.async {
                taken.tunnels.forEach(self.stop)
            }
        }
    }

    /// Whether the open with this number still counts. On `queue`.
    private func wanted(_ key: Key, _ ticket: Int) -> Bool {
        !closedAll && ticket > closedAt[key, default: 0]
    }

    /// One open, on `opening`.
    private func open(_ key: Key, ticket: Int) -> (port: Int, detail: String) {
        let refused = (port: 0, detail: Self.notOpened)
        // An ended open finds no tunnel here: the close that ended it took it, and the opens run one at a time, in
        // the order of their numbers, so no later open kept one before this one.
        if let existing = queue.sync(execute: { tunnels[key] }) {
            switch reuse(key, existing) {
            case .refused(let detail):
                drop(existing, for: key)
                return (0, detail)
            case .serves(let port):
                // The check ran off the state queue: the tunnel counts only if it is still the one there (a close
                // or closeAll that ended this open took it).
                if queue.sync(execute: { tunnels[key].map { same($0, existing) } == true }) {
                    return (port, "")
                }
                drop(existing, for: key)
            case .stale:
                drop(existing, for: key)
            }
        }
        guard queue.sync(execute: { wanted(key, ticket) }) else { return refused }
        let made = make(key) { [self] in queue.sync { wanted(key, ticket) } }
        guard let tunnel = made.tunnel else { return (made.port, made.detail) }
        let kept = queue.sync { () -> Bool in
            // A full slot cannot come while the opens run one at a time; if it ever does, the tunnel there stays.
            guard wanted(key, ticket), tunnels[key] == nil else { return false }
            tunnels[key] = tunnel
            return true
        }
        guard kept else {
            // A close or closeAll came while this open ran: what it made ends, and nothing stays.
            stop(tunnel)
            return refused
        }
        return (made.port, made.detail)
    }

    /// Takes `tunnel` out of the state and stops it, when it is still the tunnel of `key` there. A close that took it
    /// first stops it itself.
    private func drop(_ tunnel: Tunnel, for key: Key) {
        let taken = queue.sync { () -> Bool in
            guard let now = tunnels[key], same(now, tunnel) else { return false }
            tunnels.removeValue(forKey: key)
            return true
        }
        if taken { stop(tunnel) }
    }
}
