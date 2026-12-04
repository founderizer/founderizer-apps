import Darwin
import FleetCore
import Foundation

final class ScreenSharingTunnels: @unchecked Sendable {
    /// The tunnels' state, and nothing slow: a close never waits behind an open's 20 seconds of SSH and greetings.
    private let queue = DispatchQueue(label: "fleet.screen-sharing")
    /// The slow steps of an open, one open at a time as before: SSH's master, its forward and the greeting.
    private let opening = DispatchQueue(label: "fleet.screen-sharing.open")
    /// The slow steps of a close: the end of SSH and of the relay.
    private let closing = DispatchQueue(label: "fleet.screen-sharing.close")
    // `port` is what Screen Sharing opens: the relay's for an agent's screen on a Linux server, which checks the line
    // on each of Screen Sharing's own connections (ScreenRelay), and the tunnel's own `inner` port for a Mac.
    private struct Connection {
        let process: Process; let port: Int; let folder: URL; let inner: Int; let relay: ScreenRelay?
        func same(_ other: Connection) -> Bool { process === other.process }
    }

    /// **The line of the service's calls, on `queue`.** Each `open` and `close` takes the next number of the line as
    /// it arrives, before any slow step. An open counts (`wanted`) only while no `closeAll` came, and no `close` of its
    /// machine came after it: so `closeAll` (the app went away) ends every open, also one that waits on `opening` or
    /// comes later, and a `close` ends each open of its machine that came before it, while a later open may serve
    /// again. `tunnels` holds only tunnels that serve, and a tunnel ends only at the hand that took it out of `tunnels`
    /// (`close`, `closeAll` or `drop`), so no `Process` is ended twice. An open that is no longer wanted ends what it
    /// made itself, and keeps nothing.
    private var tunnels: [ScreenSharingConnection: Connection] = [:]
    private var arrivals = 0
    private var closedAt: [ScreenSharingConnection: Int] = [:]
    private var closedAll = false
    /// The app's ledger of its SSH accounts (`SSHKeyLedger`), which this service only reads: a record with the app's
    /// own key gets the master in app mode once the app's gate got in to that account.
    private static let ledger = SSHKeyLedger(folder: SSHKeyLedger.folder)

    // XPC reply blocks are delivered on these private queues only.
    private struct Reply: @unchecked Sendable { let call: (Int, String) -> Void }
    private struct Closed: @unchecked Sendable { let call: () -> Void }

    private static let notOpened = "A local Screen Sharing connection could not be opened."

    func open(_ data: Data, reply: @escaping (Int, String) -> Void) {
        let reply = Reply(call: reply)
        queue.async {
            guard let request = self.request(data) else { reply.call(0, "The machine connection is invalid."); return }
            self.arrivals += 1
            let ticket = self.arrivals
            self.opening.async {
                let answer = self.open(request, ticket: ticket)
                reply.call(answer.port, answer.detail)
            }
        }
    }

    /// Whether the open of `request` with this place in the line still counts. On `queue`.
    private func wanted(_ request: ScreenSharingConnection, _ ticket: Int) -> Bool {
        !closedAll && ticket > closedAt[request, default: 0]
    }

    /// One open, on `opening`.
    private func open(_ request: ScreenSharingConnection, ticket: Int) -> (port: Int, detail: String) {
        let existing: Connection?? = queue.sync { wanted(request, ticket) ? .some(tunnels[request]) : .none }
        guard let existing else { return (0, Self.notOpened) }
        if let existing {
            if existing.relay?.refused == true {       // a connection of Screen Sharing met another program
                drop(existing, for: request)
                return (0, ScreenGreeting.foreignDetail)
            }
            // The greeting reads the tunnel off the state queue; the tunnel counts only if it is still the one there.
            let greets = existing.process.isRunning && greeting(port: existing.inner, request) == .expected
            let serves: Bool? = queue.sync {
                guard wanted(request, ticket) else { return nil }
                return greets && tunnels[request]?.same(existing) == true
            }
            switch serves {
            case nil: return (0, Self.notOpened)       // a close came meanwhile, and ended that tunnel itself
            case true?: return (existing.port, "")
            case false?: drop(existing, for: request)
            }
        }
        var made: Connection?
        let answer = make(request, made: &made, wanted: { [self] in queue.sync { wanted(request, ticket) } })
        guard let connection = made else { return answer }
        let kept: Bool = queue.sync {
            guard wanted(request, ticket), tunnels[request] == nil else { return false }
            tunnels[request] = connection
            return true
        }
        guard kept else {
            // A close came while this open ran: what it made ends, and nothing stays.
            stop(connection)
            return (0, Self.notOpened)
        }
        return answer
    }

    /// Ends `connection` only when this call takes it out of `tunnels`: a close that took it first ends it itself.
    private func drop(_ connection: Connection, for request: ScreenSharingConnection) {
        let taken: Bool = queue.sync {
            guard tunnels[request]?.same(connection) == true else { return false }
            tunnels.removeValue(forKey: request)
            return true
        }
        if taken { stop(connection) }
    }

    /// The slow steps of a new tunnel, off the state queue. `made`: the connection that serves, for the caller to keep;
    /// nil after a failure, which ended what it started.
    /// `wanted`: false once a close came for this open, which then stops waiting for SSH's master.
    private func make(_ request: ScreenSharingConnection, made: inout Connection?,
                      wanted: () -> Bool) -> (port: Int, detail: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fleet-vnc-" + String(UUID().uuidString.prefix(8)))
        let control = folder.appendingPathComponent("c").path
        guard control.utf8.count < 104, let first = availablePort(),
              let arguments = request.masterArguments(controlPath: control, ledger: Self.ledger),
              let firstForward = request.forwardArguments(controlPath: control, localPort: first) else {
            return (0, Self.notOpened)
        }
        guard mkdir(folder.path, 0o700) == 0 else { return (0, "A private Screen Sharing connection could not be created.") }
        let child = ssh(arguments)
        var connection = Connection(process: child, port: 0, folder: folder, inner: 0, relay: nil)
        var keep = false
        defer { if !keep { stop(connection) } }
        do { try child.run() } catch { return (0, "SSH could not start.") }
        let deadline = Date().addingTimeInterval(15)
        while child.isRunning && Date() < deadline {
            if FileManager.default.fileExists(atPath: control) { break }
            guard wanted() else { return (0, Self.notOpened) }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard child.isRunning, FileManager.default.fileExists(atPath: control) else {
            return (0, "Screen Sharing did not answer through SSH. Open Terminal to check SSH sign-in, host trust and Screen Sharing on the Mac.")
        }
        // The free port is read, closed, and then given to SSH: another program can take it in between. A forward that
        // fails gets one more free port; a program that took it and answers there is found by the greeting.
        var port = first, forwarded = runControl(ssh(firstForward))
        if !forwarded, let again = availablePort(), let forward = request.forwardArguments(controlPath: control, localPort: again) {
            port = again
            forwarded = runControl(ssh(forward))
        }
        guard forwarded else {
            return (0, "Screen Sharing did not answer through SSH. Open Terminal to check SSH sign-in, host trust and Screen Sharing on the Mac.")
        }
        connection = Connection(process: child, port: port, folder: folder, inner: port, relay: nil)
        // Only the program that should answer there opens Screen Sharing (ScreenGreeting); on a Linux agent's screen,
        // Screen Sharing's own connections go through the relay, which checks each of them.
        switch greeting(port: port, request) {
        case .expected where child.isRunning:
            if request.agent != nil {
                guard let relay = ScreenRelay(inner: port, request: request) else {
                    return (0, Self.notOpened)
                }
                connection = Connection(process: child, port: relay.port, folder: folder, inner: port, relay: relay)
            }
            keep = true
            made = connection
            return (connection.port, "")
        case .foreign:
            return (0, ScreenGreeting.foreignDetail)
        default:
            return (0, "Screen Sharing did not answer through SSH. Open Terminal to check SSH sign-in, host trust and Screen Sharing on the Mac.")
        }
    }

    func close(_ data: Data, reply: @escaping () -> Void) {
        let reply = Closed(call: reply)
        queue.async {
            // Each open of this machine that came before this close no longer counts, and ends what it makes.
            var taken: Connection?
            if let request = self.request(data) {
                self.arrivals += 1
                self.closedAt[request] = self.arrivals
                taken = self.tunnels.removeValue(forKey: request)
            }
            self.closing.async {
                if let taken { self.stop(taken) }
                reply.call()
            }
        }
    }

    /// The app went away: every tunnel ends, and no open, also one that waits or comes later, keeps one.
    func closeAll() {
        queue.async {
            self.closedAll = true
            let all = Array(self.tunnels.values)
            self.tunnels.removeAll()
            self.closing.async {
                for connection in all { self.stop(connection) }
            }
        }
    }

    private func request(_ data: Data) -> ScreenSharingConnection? {
        guard data.count < 2048, let request = try? JSONDecoder().decode(ScreenSharingConnection.self, from: data),
              request.isValid else { return nil }
        return request
    }

    private func ssh(_ arguments: [String]) -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        child.arguments = arguments
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        return child
    }

    private func runControl(_ child: Process) -> Bool {
        do { try child.run() } catch { return false }
        let deadline = Date().addingTimeInterval(3)
        while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if child.isRunning { stop(child); return false }
        return child.terminationStatus == 0
    }

    private func stop(_ connection: Connection) {
        connection.relay?.close()
        stop(connection.process)
        try? FileManager.default.removeItem(at: connection.folder)
    }

    private func stop(_ child: Process) {
        guard child.isRunning else { return }
        child.terminate()
        let deadline = Date().addingTimeInterval(2)
        while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit() }
    }

    private func address(port: UInt16) -> sockaddr_in {
        var value = sockaddr_in()
        value.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        value.sin_family = sa_family_t(AF_INET)
        value.sin_port = port.bigEndian
        value.sin_addr.s_addr = inet_addr("127.0.0.1")
        return value
    }

    private func availablePort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var value = address(port: 0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &value) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                guard bind(fd, pointer, size) == 0, getsockname(fd, pointer, &size) == 0 else { return false }
                return true
            }
        }
        return result ? Int(UInt16(bigEndian: value.sin_port)) : nil
    }

    private func greeting(port: Int, _ request: ScreenSharingConnection) -> ScreenGreeting {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return .none }
        defer { Darwin.close(fd) }
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var value = address(port: UInt16(port))
        let connected = withUnsafePointer(to: &value) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { return .none }
        var banner = [UInt8](repeating: 0, count: 12)
        let count = recv(fd, &banner, banner.count, MSG_WAITALL)
        // Read only the public protocol greeting. Screen Sharing owns authentication.
        return request.greeting(Array(banner.prefix(max(count, 0))))
    }
}
