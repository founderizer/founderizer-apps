#if os(macOS)
import Foundation
import Network

/// One page on this Mac's loopback, for the sitting's real browser task (the owner's test of 31 October 2026).
///
/// The extension's link is account-wide, and Claude Code outside the desktop app cannot tell where a lone browser
/// stands: a Chrome on another Mac with the same account answered this Mac's task, and the sitting went on. Only a
/// Chrome on this Mac can reach this address, so the page's script is the proof, whatever the task's words say.
public final class LocalProofPage: @unchecked Sendable {
    private static let page = "<!doctype html><html><head><meta charset='utf-8'><title>Mac setup</title></head>"
        + "<body style='font:16px sans-serif;margin:40px'><h1 id='w'>Wait</h1><script>"
        + "fetch(location.pathname,{method:'POST'}).then(r=>{document.getElementById('w').textContent=r.ok?'Done':'Try again'})"
        + "</script></body></html>"

    private let token: String
    private let queue = DispatchQueue(label: "founderizer.installer.proof")
    private let lock = NSLock()
    /// The page's one life, under `lock`: it listens one time, and a stop is for good.
    private var life: Life = .ready
    private var opened = false

    private enum Life {
        case ready
        /// `start` waits for the listener's first state, outside the lock; a `stop` meanwhile cancels the listener
        /// that it holds, and the start ends at once.
        case starting(NWListener?)
        case listening(NWListener, URL)
        case stopped
    }

    public init(token: String = UUID().uuidString.lowercased()) { self.token = token }

    deinit {
        if case .listening(let listener, _) = life { listener.cancel() }
    }

    /// Starts listening on the loopback alone, and answers the page's address. A second start answers the same address;
    /// a page that stopped does not start again.
    public func start() throws -> URL {
        let started: URL? = try lock.withLock {
            switch life {
            case .ready: life = .starting(nil); return nil
            case .listening(_, let address): return address
            case .starting, .stopped: throw URLError(.cannotConnectToHost)
            }
        }
        if let started { return started }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let listener = try? NWListener(using: parameters) else {
            lock.withLock { life = .stopped }
            throw URLError(.cannotConnectToHost)
        }
        listener.newConnectionHandler = { [weak self] connection in self?.take(connection) }
        let going: Bool = lock.withLock {
            guard case .starting = life else { return false }
            life = .starting(listener)
            return true
        }
        guard going else { throw URLError(.cannotConnectToHost) }
        let port = try? ListenerReady.start(listener, on: queue)
        let address = port.flatMap { $0 }.flatMap { $0 == 0 ? nil : URL(string: "http://127.0.0.1:\($0)/\(token)") }
        let kept: Bool = lock.withLock {
            guard case .starting = life, let address else { life = .stopped; return false }
            life = .listening(listener, address)
            return true
        }
        guard kept, let address else {
            listener.cancel()
            throw URLError(.cannotConnectToHost)
        }
        return address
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

    /// The page's script ran: a browser on this Mac opened it.
    public var seen: Bool {
        lock.lock(); defer { lock.unlock() }
        return opened
    }

    private func take(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, bytes: Data())
    }

    private func read(_ connection: NWConnection, bytes: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] piece, _, done, error in
            guard let self, error == nil else { return connection.cancel() }
            let all = bytes + (piece ?? Data())
            if all.count > 65_536 { return connection.cancel() }
            if all.range(of: Data("\r\n\r\n".utf8)) != nil { return self.answer(connection, head: all) }
            if done { return connection.cancel() }
            self.read(connection, bytes: all)
        }
    }

    private func answer(_ connection: NWConnection, head: Data) {
        let parts = String(decoding: head.prefix(512), as: UTF8.self).split(separator: "\r\n").first?.split(separator: " ") ?? []
        let right = parts.count >= 2 && parts[1] == "/\(token)"
        if right, parts[0] == "POST" { lock.lock(); opened = true; lock.unlock() }
        let page = right && parts[0] == "GET", status = right ? "200 OK" : "404 No"
        let body = Data((page ? LocalProofPage.page : right ? "{}" : "No such page.\n").utf8)
        let kind = page ? "text/html; charset=utf-8" : "text/plain; charset=utf-8"
        let reply = "HTTP/1.1 \(status)\r\nContent-Type: \(kind)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(reply.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// **The start of a listener, waited for by its own states**, in place of a loop that slept until a port showed: a
/// listener that failed (its port taken, no network) is said at once, and one that is ready gives its port.
enum ListenerReady {
    /// Starts `listener` on `queue` and waits for its first state that ends the start, `within` seconds at most. The
    /// port once it is ready; an error once it failed or was cancelled; nil when no such state came in time. Never
    /// called on `queue` itself, whose handler it waits for.
    static func start(_ listener: NWListener, on queue: DispatchQueue, within: Double = 3) throws -> UInt16? {
        let first = FirstState()
        // The handler holds the listener weakly, and goes once the start is decided: a listener that held its own
        // handler, which held it, never went.
        defer { queue.async { [weak listener] in listener?.stateUpdateHandler = nil } }
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: first.set(.success(listener?.port?.rawValue ?? 0))
            case .failed(let error): first.set(.failure(error))
            case .cancelled: first.set(.failure(NWError.posix(.ECANCELED)))
            // Waiting for a network is no end of the start: it can still become ready.
            case .setup, .waiting: break
            @unknown default: break
            }
        }
        listener.start(queue: queue)
        guard first.signal.wait(timeout: .now() + within) == .success, let result = first.result else {
            return nil
        }
        return try result.get()
    }

    private final class FirstState: @unchecked Sendable {
        let signal = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var kept: Result<UInt16, NWError>?

        var result: Result<UInt16, NWError>? { lock.withLock { kept } }

        /// Keeps the first state that ends the start, and wakes the start once.
        func set(_ result: Result<UInt16, NWError>) {
            let first: Bool = lock.withLock {
                guard kept == nil else { return false }
                kept = result
                return true
            }
            if first { signal.signal() }
        }
    }
}
#endif
