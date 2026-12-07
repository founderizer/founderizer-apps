#if os(macOS)
import Foundation
import Network

/// The installer's half of the link, on the always-on Mac (PRODUCT.md P3).
///
/// The installer shows a link code and waits. The owner's own app sends the order — the hub's address, the one-time
/// join line, and the Tailscale key when that Mac needs one — and this listener gives it to the work that runs the
/// join. Two routes and nothing else:
///
///   - `POST /install` with the order. It must be sealed with the code on the screen (`MacLinkSeal`); three bad seals
///     and this listener stops, so a code cannot be guessed. An order is taken once.
///   - `POST /state` for where the install stands, until it ends.
///
/// It is HTTP on the local network, because this Mac is not on the fleet's private network until the install puts it
/// there, and every body is sealed. The code is the whole authorization, it is shown on this Mac's own screen, and the
/// listener holds nothing else: no credential of the owner's is kept here, and the Tailscale key goes to the join and
/// no further.
public final class MacInstallerListener: @unchecked Sendable {
    /// What runs the join, once an order with the right code arrives.
    public typealias Work = @Sendable (MacInstallOrder) -> Void
    /// Wrong codes from anywhere before the listener stops answering, as a join code on the hub has.
    public static let tries = 3

    private let code: String
    private let work: Work
    private let queue = DispatchQueue(label: "founderizer.installer.link")
    private let lock = NSLock()
    /// The listener's one life, under `lock`: it listens one time, and a stop is for good.
    private var life: Life = .ready
    /// Where the link stands for orders, under `lock`, read and changed with `current` in one hold.
    private var orders: Orders = .waiting(wrong: 0)
    private var current: MacInstallState

    private enum Life {
        case ready
        /// `start` waits for the listener's first state, outside the lock: the queue's handlers take it. A `stop`
        /// meanwhile cancels the listener that it holds, and the start ends at once.
        case starting(NWListener?)
        case listening(NWListener, port: UInt16)
        case stopped
    }

    /// **Where the link stands for orders**: it waits for one (`wrong`: the wrong seals so far), an order was taken or
    /// the root step runs, or too many wrong seals closed it for good.
    private enum Orders: Equatable {
        case waiting(wrong: Int)
        case taken(wrong: Int)
        case closed

        var wrong: Int {
            switch self {
            case .waiting(let wrong), .taken(let wrong): wrong
            case .closed: MacInstallerListener.tries
            }
        }

        /// One more wrong seal: the third closes the link.
        func refused() -> Orders {
            let wrong = self.wrong + 1
            if wrong >= MacInstallerListener.tries { return .closed }
            if case .taken = self { return .taken(wrong: wrong) }
            return .waiting(wrong: wrong)
        }
    }

    /// What one order that came with the right seal gets, decided in one hold of the lock.
    private enum Admission {
        case closed(MacInstallState)
        case busy(MacInstallState)
        case taken(MacInstallState)
    }

    public init(code: String, state: MacInstallState, work: @escaping Work) {
        self.code = ClaimCode.read(code) ?? code
        self.current = state
        self.work = work
    }

    deinit {
        if case .listening(let listener, _) = life { listener.cancel() }
    }

    /// Starts listening, and answers the port it listens on, once the listener is ready: that port is what the owner
    /// reads off this Mac's screen. **A port that it cannot take is an error, never the port**: another copy of the
    /// installer, or another program, holds it (`EADDRINUSE`), and the owner's app would send its order there. A listener
    /// that is not ready within `wait` seconds ends with that error too. A second start answers the same port; a
    /// listener that stopped does not start again. `host`: one local address alone, which only a test gives
    /// (loopback); else every address of this Mac.
    public func start(port: UInt16 = UInt16(MacInstallerClient.port), host: String? = nil,
                      wait: TimeInterval = 3) throws -> UInt16 {
        let started: UInt16? = try lock.withLock {
            switch life {
            case .ready: life = .starting(nil); return nil
            case .listening(_, let port): return port
            case .starting, .stopped: throw NWError.posix(.EALREADY)
            }
        }
        if let started { return started }
        return try begin(port, host: host, wait: wait)
    }

    private func begin(_ port: UInt16, host: String?, wait: TimeInterval) throws -> UInt16 {
        let listener: NWListener
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let local = port == 0 ? NWEndpoint.Port.any : (NWEndpoint.Port(rawValue: port) ?? .any)
            if let host {
                parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: local)
                listener = try NWListener(using: parameters)
            } else {
                listener = try NWListener(using: parameters, on: local)
            }
        } catch {
            lock.withLock { life = .stopped }
            throw error
        }
        let started = Started()
        listener.stateUpdateHandler = { started.note($0) }
        listener.newConnectionHandler = { [weak self] connection in self?.take(connection) }
        let going: Bool = lock.withLock {
            guard case .starting = life else { return false }       // a stop came first
            life = .starting(listener)
            return true
        }
        guard going else { throw NWError.posix(.ECANCELED) }
        listener.start(queue: queue)
        let failure: Error
        switch started.end(within: wait) {
        case .ready?:
            if let bound = listener.port?.rawValue, bound != 0 {
                let kept: Bool = lock.withLock {
                    guard case .starting = life else { return false }   // a stop came while it started
                    life = .listening(listener, port: bound)
                    return true
                }
                guard kept else {
                    listener.cancel()
                    throw NWError.posix(.ECANCELED)
                }
                return bound
            }
            failure = POSIXError(.EADDRINUSE)
        case .failed(let error)?: failure = error
        case nil: failure = POSIXError(.EADDRINUSE)
        }
        lock.withLock { if case .starting(let held) = life, held === listener { life = .stopped } }
        listener.cancel()
        throw failure
    }

    /// How a listener's start ended, from its state handler on the listener's queue to the caller that waits for it.
    private final class Started: @unchecked Sendable {
        enum End { case ready, failed(Error) }
        private let lock = NSLock()
        private let signal = DispatchSemaphore(value: 0)
        private var outcome: End?

        func note(_ state: NWListener.State) {
            let now: End
            switch state {
            case .ready: now = .ready
            case .failed(let error): now = .failed(error)
            // A port that another holds can leave the listener waiting for it instead of failing.
            case .waiting(let error) where error == .posix(.EADDRINUSE): now = .failed(error)
            case .cancelled: now = .failed(POSIXError(.ECANCELED))
            default: return
            }
            let first: Bool = lock.withLock {
                guard outcome == nil else { return false }
                outcome = now
                return true
            }
            if first { signal.signal() }
        }

        /// The end, or nil when none came within `seconds`.
        func end(within seconds: TimeInterval) -> End? {
            _ = signal.wait(timeout: .now() + seconds)
            return lock.withLock { outcome }
        }
    }

    public func stop() {
        let listener: NWListener? = lock.withLock {
            defer { life = .stopped }
            switch life {
            case .listening(let listener, _), .starting(let listener?): return listener
            case .ready, .starting(nil), .stopped: return nil
            }
        }
        listener?.cancel()
    }

    public var state: MacInstallState {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    /// An order that stopped before any work: the owner's app may send the next one.
    public func takeAgain(_ state: MacInstallState) {
        lock.withLock {
            if case .taken(let wrong) = orders { orders = .waiting(wrong: wrong) }
            current = state
        }
    }

    /// The root step starts, also from a Try again at this Mac: the link says so, and the app sends no other order.
    public func workAgain(_ state: MacInstallState) {
        lock.withLock {
            if case .waiting(let wrong) = orders { orders = .taken(wrong: wrong) }
            current = state
        }
    }

    /// What the next read of `/state` answers. The installer calls it at each step of its own work.
    public func update(_ state: MacInstallState) {
        lock.lock(); current = state; lock.unlock()
    }

    // MARK: One connection, one request

    private func take(_ connection: NWConnection) {
        let request = Request()
        connection.start(queue: queue)
        read(connection, request)
    }

    private func read(_ connection: NWConnection, _ request: Request) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] piece, _, done, error in
            guard let self else { return connection.cancel() }
            if let piece { request.bytes.append(piece) }
            if request.bytes.count > 262_144 || error != nil {
                return self.answer(connection, status: 413, state: MacInstallState(state: self.state.state,
                                                                                   says: "That request is too large."))
            }
            if let whole = request.whole() {
                return self.serve(connection, whole)
            }
            if done { return connection.cancel() }
            self.read(connection, request)
        }
    }

    private func serve(_ connection: NWConnection, _ request: Whole) {
        // The owner's own app reads on whatever a stranger on this network sent: wrong seals stop orders, and no read.
        if request.method == "POST", request.path == "/state", MacLinkSeal.open(request.body, code: code) != nil {
            return answer(connection, status: 200, state: state)
        }
        if let closed = closedState() {
            return answer(connection, status: 403, state: closed)
        }
        switch (request.method, request.path) {
        case ("POST", "/state"):
            refuse(connection)
        case ("POST", "/install"):
            guard let opened = MacLinkSeal.open(request.body, code: code),
                  let order = try? JSONDecoder().decode(MacInstallOrder.self, from: opened),
                  order.isValid, ClaimCode.read(order.code) == code else { return refuse(connection) }
            switch admit() {
            case .closed(let state): answer(connection, status: 403, state: state)
            case .busy(let state): answer(connection, status: 409, state: state)
            case .taken(let state):
                answer(connection, status: 200, state: state)
                work(order)
            }
        default:
            answer(connection, status: 404, state: MacInstallState(state: state.state, says: "This installer serves only its own link."))
        }
    }

    /// The answer of a link that takes no order any more (stopped, or closed by wrong seals), or nil.
    private func closedState() -> MacInstallState? {
        lock.withLock {
            switch (life, orders) {
            case (.listening, .waiting), (.listening, .taken): nil
            case (.ready, _), (.starting, _), (.stopped, _), (_, .closed): Self.stoppedTaking(current)
            }
        }
    }

    private static func stoppedTaking(_ current: MacInstallState) -> MacInstallState {
        MacInstallState(state: current.state, says: "This installer stopped taking orders. Start it again on that Mac.")
    }

    /// **An order with the right seal, in one hold of the lock**: the link still takes orders, no other order runs,
    /// and the state that `/state` answers becomes "running" in the same hold, so a `takeAgain` or an `update` between
    /// the check and the change cannot let a second order in, or turn the first one's state back.
    private func admit() -> Admission {
        lock.withLock {
            switch (life, orders) {
            case (.ready, _), (.starting, _), (.stopped, _), (_, .closed):
                return .closed(Self.stoppedTaking(current))
            case (.listening, .taken):
                return .busy(MacInstallState(state: current.state, says: "That Mac is working on an order."))
            case (.listening, .waiting(let wrong)):
                orders = .taken(wrong: wrong)
                current = MacInstallState(state: "running", says: "Setting up this Mac", steps: current.steps,
                                          missing: current.missing)
                return .taken(current)
            }
        }
    }

    private func refuse(_ connection: NWConnection) {
        let (orders, state) = lock.withLock {
            self.orders = self.orders.refused()
            return (self.orders, current)
        }
        answer(connection, status: 403, state: MacInstallState(state: state.state,
                                                               says: orders != .closed ? "That is not the link code this Mac shows."
                                                               : "Too many wrong link codes. Start the installer again on that Mac."))
    }

    /// A 200 goes sealed, because only the holder of the code gets one. A refusal says only why, in the clear: the
    /// caller may not hold the code at all.
    private func answer(_ connection: NWConnection, status: Int, state: MacInstallState) {
        let plain = (try? JSONEncoder().encode(state)) ?? Data("{}".utf8)
        let body = status == 200 ? ((try? MacLinkSeal.seal(plain, code: code)) ?? Data()) : plain
        var head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "No")\r\n"
        head += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// The bytes of one request, until its head and its whole body are in.
    private final class Request: @unchecked Sendable {
        var bytes = Data()

        func whole() -> Whole? {
            guard let split = bytes.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            let head = String(decoding: bytes[..<split.lowerBound], as: UTF8.self)
            let lines = head.split(separator: "\r\n", omittingEmptySubsequences: true)
            guard let first = lines.first else { return nil }
            let parts = first.split(separator: " ")
            guard parts.count >= 2 else { return nil }
            var length = 0
            for line in lines.dropFirst() where line.lowercased().hasPrefix("content-length:") {
                length = max(0, Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0)
            }
            let body = bytes[split.upperBound...]
            guard body.count >= length else { return nil }
            let path = parts[1].split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
            return Whole(method: String(parts[0]), path: path, body: Data(body.prefix(length)))
        }
    }

    private struct Whole {
        let method: String
        let path: String
        let body: Data
    }
}
#endif
