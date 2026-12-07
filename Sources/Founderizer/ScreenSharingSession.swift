import AppKit
import FleetCore
import FleetSetupIPC
import Observation

@MainActor @Observable
final class ScreenSharingSession {
    static let shared = ScreenSharingSession()
    /// **Each connection's tunnel, one state at a time** (`ScreenTunnelStates`): an open and a close of one connection
    /// never run together, and the words of its last failure go with the state they belong to.
    private(set) var tunnels = ScreenTunnelStates()
    /// The connections with an open or a close on its way.
    var busy: Set<ScreenSharingConnection> { tunnels.busy }
    /// The connections whose tunnel this Mac holds open (also while a close of it is on its way).
    var opened: Set<ScreenSharingConnection> { tunnels.opened }
    /// The words of each connection's last failure, as its line shows them.
    var errors: [ScreenSharingConnection: String] { tunnels.errors }
    private var connection: NSXPCConnection?
    private var connectionID: UUID?
    /// **The device of this Mac's Tailscale that a host is** (`MacNetwork.device(of:)`), and the call that opens a
    /// tunnel (nil: the setup helper's, over XPC): a test gives its own.
    @ObservationIgnored var device: @Sendable (String) async -> String? = { await MacNetwork.device(of: $0) }
    @ObservationIgnored var helper: (@MainActor (Data) async -> (Int, String))?

    private func service(onError: @escaping @Sendable (Error) -> Void) -> FleetSetupServiceProtocol? {
        if connection == nil {
            let id = UUID()
            let connection = NSXPCConnection(serviceName: SetupServiceID.name)
            connection.remoteObjectInterface = NSXPCInterface(with: FleetSetupServiceProtocol.self)
            connection.interruptionHandler = { [weak self] in Task { @MainActor in self?.disconnected(id) } }
            connection.invalidationHandler = { [weak self] in Task { @MainActor in self?.disconnected(id) } }
            connection.resume(); self.connection = connection; connectionID = id
        }
        return connection?.remoteObjectProxyWithErrorHandler(onError) as? FleetSetupServiceProtocol
    }

    private func disconnected(_ id: UUID) {
        guard id == connectionID else { return }
        tunnels.helperLost(said: Self.lostWords)
        connection = nil; connectionID = nil
    }

    private static var lostWords: String { String(l10n: "The Screen Sharing connection closed. Open it again to reconnect.") }

    /// `secret`: for an agent's screen on a Linux server (build plan 04, S6), the call that has the hub open that screen
    /// and gives its one-time password, which goes into Screen Sharing's address and nowhere else; the words of its
    /// refusal are this connection's error, as the card's line shows them. `machine`: the machine that the way must
    /// reach (`openTunnel`).
    func open(_ request: ScreenSharingConnection, machine: String,
              secret: (@MainActor () async throws -> String)? = nil) async {
        guard let tunnel = await openTunnel(request, machine: machine, secret: secret) else { return }
        // An agent's screen on a Linux server opens with its one-time password in the address (build plan 04, S6); a
        // Mac's own screen as that machine's own user (screenSharingAddress), so that no sign-in saved for 127.0.0.1
        // is tried.
        let address = tunnel.password.map { request.viewerAddress(localPort: tunnel.port, password: $0) }
            ?? request.screenSharingAddress(localPort: tunnel.port)
        guard let address, NSWorkspace.shared.open(address) else {
            // the tunnel that no app uses closes, as one close: no open of the same connection runs beside it
            let said = String(l10n: "The Screen Sharing app could not open.")
            guard tunnels.beginClose(request) else { return }
            tunnels.endClose(request, closed: await closeConnection(request), said: said, unconfirmed: said)
            return
        }
    }

    /// **The tunnel alone** (the take-over card, the owner's "Yes, build it" of 21 November 2026): the local port of
    /// the tunnel to the screen, and a Linux agent's one-time password, with no app opened; nil with this
    /// connection's error in `errors`. The card speaks to the screen itself (`RFBSession`), so neither the picture nor
    /// his input passes through the hub.
    ///
    /// **Only at an address that this Mac's own Tailscale names as `machine`** (`device`), for every way: a Mac's
    /// screen from its page or from a take-over (the machine of its reading), and a Linux agent's screen (its server).
    /// The address is the hub's word, and the tunnel logs in with the owner's own key there: a hub that is broken into
    /// could give, for a Mac agent's take-over, another Mac of the fleet whose key the owner's key opens, where a
    /// program of that Mac's agent holds 127.0.0.1:5900 and asks for his password (the Door area's D18-MUST of
    /// bind-tools round 18). The check binds the address to the machine that the hub names for the way, not to the
    /// agent: a hub that is broken into can name another Mac of the fleet as the agent's machine, where a program of
    /// that machine's agent can ask for the owner's password (the coordinator's validator, BT19-S3; a binding of an
    /// agent to its machine that the hub does not write is a piece of its own).
    func openTunnel(_ request: ScreenSharingConnection, machine: String,
                    secret: (@MainActor () async throws -> String)? = nil) async -> (port: Int, password: String?)? {
        guard request.isValid, let data = try? JSONEncoder().encode(request), tunnels.beginOpen(request) else { return nil }
        guard await device(request.address) == machine else {
            tunnels.openFailed(request, said: String(l10n: "Screen Sharing could not connect."), tunnelGone: false)
            return nil
        }
        var password: String?
        if let secret {
            do {
                password = try await secret()
            } catch HubError.refusal(let refusal) {
                tunnels.openFailed(request, said: refusal.words, tunnelGone: false); return nil
            } catch {
                tunnels.openFailed(request, said: String(l10n: "Screen Sharing could not connect."), tunnelGone: false)
                return nil
            }
        }
        let unavailable = String(l10n: "The local connection helper is unavailable.")
        let answer: (value: (Int, String), lost: Bool)
        if let helper {
            answer = (await helper(data), false)
        } else {
            answer = await call(failed: (0, unavailable)) { service, reply in
                service.openScreenSharing(configuration: data) { port, detail in reply.finish((port, detail)) }
            }
        }
        // the helper that answered is gone since (it closes every tunnel as it goes): the port leads nowhere
        guard !answer.lost else { tunnels.openFailed(request, said: Self.lostWords, tunnelGone: true); return nil }
        guard (1024...65535).contains(answer.value.0) else {
            tunnels.openFailed(request, said: request.failureWords(answer.value.1), tunnelGone: true)
            return nil
        }
        tunnels.opened(request)
        return (answer.value.0, password)
    }

    func close(_ request: ScreenSharingConnection) async {
        guard tunnels.beginClose(request) else { return }
        tunnels.endClose(request, closed: await closeConnection(request), said: nil,
                         unconfirmed: String(l10n: "The connection helper did not confirm disconnection. Quit Founderizer to close its connections."))
    }

    /// True when the helper closed the tunnel, or when the helper that held it is gone, which closes every tunnel.
    private func closeConnection(_ request: ScreenSharingConnection) async -> Bool {
        guard let data = try? JSONEncoder().encode(request) else { return false }
        let answer = await call(failed: false) { service, reply in
            service.closeScreenSharing(configuration: data) { reply.finish(true) }
        }
        return answer.value || answer.lost
    }

    /// One call to the helper, answered once (`ScreenSharingReply`). `lost`: the helper's connection that carried the
    /// call ended before its answer came back (a disconnection, or `shutdown`).
    private func call<Value: Sendable>(failed: Value,
                                       _ send: (FleetSetupServiceProtocol, ScreenSharingReply<Value>) -> Void)
        async -> (value: Value, lost: Bool) {
        var carrier: UUID?
        let value: Value = await withCheckedContinuation { continuation in
            let reply = ScreenSharingReply(continuation)
            guard let service = service(onError: { _ in reply.finish(failed) }) else { reply.finish(failed); return }
            carrier = connectionID
            send(service, reply)
        }
        return (value, carrier != nil && carrier != connectionID)
    }

    /// The app quits: the helper's connection ends, and with it every tunnel and every word about one.
    func shutdown() {
        connectionID = nil; connection?.invalidate(); connection = nil
        tunnels.reset()
    }
}

/// **The tunnels of Screen Sharing, one closed state for each connection** (`ScreenSharingSession`): an open on its way,
/// open, a close on its way, or closed with the words of why. A connection with no entry is closed with nothing to say.
/// An open or a close begins only while neither runs, so that an open never starts beside the close of the same
/// tunnel, and an end lands only on the step that it ends.
struct ScreenTunnelStates: Equatable, Sendable {
    enum State: Equatable, Sendable {
        /// `wasOpen`: the tunnel was open before (an open again gives its port), and stays so if the open fails before
        /// the helper is asked.
        case opening(wasOpen: Bool)
        /// `said`: a failure that left it open (a close that the helper did not confirm, a refused one-time password).
        case open(said: String?)
        case closing(wasOpen: Bool, said: String?)
        case closed(said: String)
    }

    private(set) var states: [ScreenSharingConnection: State] = [:]

    var busy: Set<ScreenSharingConnection> {
        Set(states.compactMap { request, state in
            switch state {
            case .opening, .closing: request
            case .open, .closed: nil
            }
        })
    }

    var opened: Set<ScreenSharingConnection> {
        Set(states.compactMap { request, state in
            switch state {
            case .open, .closing(wasOpen: true, _), .opening(wasOpen: true): request
            case .opening, .closing, .closed: nil
            }
        })
    }

    var errors: [ScreenSharingConnection: String] {
        states.compactMapValues { state in
            switch state {
            case .open(let said?), .closing(_, let said?), .closed(let said): said
            case .opening, .open, .closing: nil
            }
        }
    }

    private func isOpen(_ request: ScreenSharingConnection) -> Bool { opened.contains(request) }

    /// An open begins: false while an open or a close of it is on its way. The words of a failure before are gone.
    mutating func beginOpen(_ request: ScreenSharingConnection) -> Bool {
        guard !busy.contains(request) else { return false }
        states[request] = .opening(wasOpen: isOpen(request))
        return true
    }

    mutating func opened(_ request: ScreenSharingConnection) {
        guard case .opening = states[request] else { return }
        states[request] = .open(said: nil)
    }

    /// `tunnelGone`: the helper answered with no tunnel, or the helper is gone; otherwise a tunnel that was open stays.
    mutating func openFailed(_ request: ScreenSharingConnection, said: String, tunnelGone: Bool) {
        guard case .opening(let wasOpen) = states[request] else { return }
        states[request] = wasOpen && !tunnelGone ? .open(said: said) : .closed(said: said)
    }

    /// A close begins: false while an open or a close of it is on its way. What the tunnel said stays until it ends.
    mutating func beginClose(_ request: ScreenSharingConnection) -> Bool {
        guard !busy.contains(request) else { return false }
        states[request] = .closing(wasOpen: isOpen(request), said: errors[request])
        return true
    }

    /// `closed`: the helper closed it; then `said` is its words, if any. Otherwise a tunnel that was open stays open
    /// with `unconfirmed`.
    mutating func endClose(_ request: ScreenSharingConnection, closed: Bool, said: String?, unconfirmed: String) {
        guard case .closing(let wasOpen, _) = states[request] else { return }
        if closed { states[request] = said.map { State.closed(said: $0) } }
        else { states[request] = wasOpen ? .open(said: unconfirmed) : .closed(said: unconfirmed) }
    }

    /// The helper's connection ended, and every tunnel with it: each open one is closed with `said`. A step on its way
    /// ends by its own call, which learns that its helper is gone; an open on its way has no tunnel to keep.
    mutating func helperLost(said: String) {
        for (request, state) in states {
            switch state {
            case .open: states[request] = .closed(said: said)
            case .closing(_, let words): states[request] = .closing(wasOpen: false, said: words)
            case .opening: states[request] = .opening(wasOpen: false)
            case .closed: break
            }
        }
    }

    /// Nothing is open and nothing is said (the helper's connection ended with the app).
    mutating func reset() { states = [:] }
}

// An XPC interruption can race its reply. Resume each request once.
private final class ScreenSharingReply<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?
    init(_ continuation: CheckedContinuation<Value, Never>) { self.continuation = continuation }
    func finish(_ value: Value) {
        lock.lock(); let pending = continuation; continuation = nil; lock.unlock()
        pending?.resume(returning: value)
    }
}
