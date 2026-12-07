import FleetClientPaths
import Darwin
import Foundation
import FleetCore

/// Something the agent must be told instead of a result. Its text is the whole answer and holds no secret.
public struct OwnerRefusal: Error, Sendable, Equatable {
    public let text: String
    public init(_ text: String) { self.text = text }
}

/// A tool that could not be sent at all, as Python's `KeyError` or `ValueError` in `call_tool`: "<tool> could not be
/// sent: 'agent'".
struct NotSent: Error {
    let reason: String
}

/// One answer of the owner API: its status, the JSON it gave (or nil), its raw bytes and its headers.
public struct HubAnswer: Sendable {
    public let status: Int
    public let data: JSONValue?
    public let raw: Data
    /// The headers, by their names in lower case.
    public let headers: [String: String]

    public init(status: Int, data: JSONValue?, raw: Data, headers: [String: String]) {
        self.status = status
        self.data = data
        self.raw = raw
        self.headers = headers
    }

    /// The hub's `error`, as Python's f-string writes it, or nil.
    public var error: String? {
        guard let said = data?["error"], !said.isNull else { return nil }
        return said.pythonText
    }

    /// The hub's `auth`, the code of a 403 that is about a credential, or nil.
    public var auth: String? { data?["auth"]?.string }
}

/// **This Mac's own key for a hub** (`hub.py`, owner feature `owner_key`): the hub knows the owner's Mac by its
/// address and this key, both, so that a VM or a container on the Mac, which leaves through the Mac's address, is not
/// the owner. One file for each hub address, `<address>_<port>` in `~/.founderizer/owner-keys` by the hub's numeric
/// address, which the Founderizer app or a claim wrote and only this user reads (`OwnerMacKey` in FleetCore,
/// `owner_key_place` in `owner_mcp.py`: the same name). This program reads it at each call and gives it to no tool; it
/// writes it only when the hub took another key of this Mac (`promote`). A call that carries it goes to that number
/// (`find`, `numbered`).
public enum OwnerComputerKey {
    /// `<host>_<port>` of a hub's address, or nil for an address with no host.
    public static func name(base: String) -> String? {
        guard let (host, port) = parts(base) else { return nil }
        return name(host: host, port: port)
    }

    static func parts(_ base: String) -> (host: String, port: Int)? {
        guard let url = URL(string: base.contains("://") ? base : "http://" + base),
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return (host, url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80))
    }

    static func name(host: String, port: Int) -> String {
        let letters = host.unicodeScalars.map { scalar -> Character in
            let plain = (scalar.value >= 0x61 && scalar.value <= 0x7A) || (scalar.value >= 0x30 && scalar.value <= 0x39)
                || scalar == "." || scalar == "-"
            return plain ? Character(scalar) : "-"
        }
        return String(letters) + "_\(port)"
    }

    static func key(in file: URL) -> String? {
        guard let data = bytes(of: file, atMost: 256, followsLinks: true),
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              text.range(of: #"\A[A-Za-z0-9_-]{32,128}\z"#, options: .regularExpression) != nil else { return nil }
        return text
    }

    /// **The bytes of a regular file, at most `limit`**, or nil: a file that is larger, no regular file, or (with
    /// `followsLinks` false) a link. The file is opened with no wait (`O_NONBLOCK`), so a named pipe gives nil and
    /// nothing waits for a writer, as the app reads (`KeptFile`).
    static func bytes(of file: URL, atMost limit: Int, followsLinks: Bool) -> Data? {
        let handle = open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (followsLinks ? 0 : O_NOFOLLOW))
        guard handle >= 0 else { return nil }
        defer { close(handle) }
        var info = stat()
        guard fstat(handle, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4097)
        while data.count <= limit {
            let count = Darwin.read(handle, &buffer, min(buffer.count, limit + 1 - data.count))
            if count < 0 { return nil }             // a read that failed gives nothing, not the part before it
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data.count <= limit ? data : nil
    }

    /// The numeric address of a host name through the system's own lookup, or nil (`chosen`).
    public static let systemLookup: @Sendable (String) -> String? = { host in
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &found) == 0, let found else { return nil }
        defer { freeaddrinfo(found) }
        var all: [String] = [], next: UnsafeMutablePointer<addrinfo>? = found
        while let one = next {
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(one.pointee.ai_addr, one.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0,
                           NI_NUMERICHOST) == 0 {
                all.append(String(cString: text).lowercased())
            }
            next = one.pointee.ai_next
        }
        return chosen(all)
    }

    /// The one address of a name's addresses that names its key's file, the same one for the same set in any order:
    /// an address of the fleet's private network first (100.64.0.0/10), else the lowest IPv4 address, else the lowest
    /// of the others (`OwnerMacKey.chosen` in the app: the same rule).
    static func chosen(_ addresses: [String]) -> String? {
        func four(_ text: String) -> [UInt8]? {
            var address = in_addr()
            guard inet_pton(AF_INET, text, &address) == 1 else { return nil }
            return withUnsafeBytes(of: &address) { Array($0) }
        }
        let fours = addresses.compactMap { text in four(text).map { (text, $0) } }.sorted { $0.1.lexicographicallyPrecedes($1.1) }
        if let fleet = fours.first(where: { $0.1[0] == 100 && (64...127).contains($0.1[1]) }) { return fleet.0 }
        return fours.first?.0 ?? addresses.compactMap(canonical).sorted().first
    }

    static func isAddress(_ host: String) -> Bool { canonical(host) != nil }

    /// An address in the one spelling that names a key's file, or nil for what is no address (`OwnerMacKey.canonical`).
    static func canonical(_ host: String) -> String? {
        var four = in_addr(), six = in6_addr()
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if inet_pton(AF_INET, host, &four) == 1, inet_ntop(AF_INET, &four, &text, socklen_t(text.count)) != nil {
            return String(cString: text)
        }
        if inet_pton(AF_INET6, host, &six) == 1, inet_ntop(AF_INET6, &six, &text, socklen_t(text.count)) != nil {
            return String(cString: text).lowercased()
        }
        return nil
    }

    /// The key for the hub at `base`, or nil while this Mac has none, as the app finds it (`OwnerMacKey.signing`),
    /// and the number that a call with that key goes to. One hub address has one key file, named by its number. For
    /// a hub that is called by a name, the name is looked up once: the key is the one of that number's file, and a
    /// name that has no number now has no key. While the folder holds no file of that port nothing is looked up.
    ///
    /// **A cloud hub is the one exception** (`https` to `<fleet>.<domain>`, C4-M3), as in the app (`OwnerMacKey.cloudName`):
    /// its key's file has its name, nothing is looked up, and the call goes to that name, whose TLS the fleet's pinned
    /// Hub CA proves (`HubSessions.handleChallenge`).
    public static func find(base: String, home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
                            lookup: (String) -> String? = systemLookup) -> (key: String, address: String)? {
        guard let (host, port) = parts(base) else { return nil }
        let folder = FleetClientBuild.current.clientDirectory(in: home)
            .appendingPathComponent("owner-keys", isDirectory: true)
        if let url = URL(string: base.contains("://") ? base : "http://" + base), OwnerMacKey.isCloud(url) {
            guard let name = OwnerMacKey.cloudName(url) else { return nil }
            return key(in: folder.appendingPathComponent(self.name(host: name, port: port))).map { ($0, host) }
        }
        var address = canonical(host) ?? ""
        if address.isEmpty {
            let tail = "_\(port)"
            guard ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                .contains(where: { ($0.hasSuffix(tail) || $0.hasSuffix(tail + ".pending")) && !$0.hasPrefix(".") }),
                  let found = lookup(host).flatMap(canonical) else { return nil }
            address = found
        }
        // With no key, the key that waits for the hub's answer goes, as `owner_mcp.py` `owner_key_sent` sends it, and
        // the hub's 2xx makes it the key (`OwnerHub.call`; the Door area's read of bind-tools rounds 12 and 13).
        let file = folder.appendingPathComponent(name(host: address, port: port))
        return (key(in: file) ?? key(in: file.deletingLastPathComponent()
            .appendingPathComponent(file.lastPathComponent + ".pending"))).map { ($0, address) }
    }

    public static func read(base: String, home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
                            lookup: (String) -> String? = systemLookup) -> String? {
        find(base: base, home: home, lookup: lookup)?.key
    }

    // ------------------------------------------------------------ the key that waits and the keys of before

    /// The most keys that are not proven that a key file's `.previous` holds, besides its proven line (`owner_mcp.py`
    /// PREVIOUS_KEYS, `OwnerMacKey.previousKeys`).
    public static let previousKeys = 4

    /// The key file of the hub at `base` whose number is `number` (the number that `find` gave the call): no lookup
    /// again, so a name whose answer changes since then names no other number's files.
    static func file(base: String, number: String, home: URL) -> URL? {
        guard let (_, port) = parts(base), let address = canonical(number) else { return nil }
        return FleetClientBuild.current.clientDirectory(in: home)
            .appendingPathComponent("owner-keys", isDirectory: true)
            .appendingPathComponent(name(host: address, port: port))
    }

    /// The mark of the key that this Mac proved, at the start of its line of `.previous` (`owner_mcp.py` PROVEN, the
    /// app's `OwnerMacKey.proven`). This program proves no key: it keeps the mark as the app wrote it.
    static let proven = "proven"

    /// **The lines of the key file's `.previous`**, the newest first, at most `previousKeys` that are not proven and
    /// the proven one: each `<key>`, or `proven <key>` for the one key that this Mac proved, read as `owner_mcp.py`
    /// `previous_lines` and the app read them (words split at spaces and tabs, lines at "\n" with a "\r" before it
    /// gone; a file of more than 4,096 bytes, a link and anything that is no regular file hold none).
    static func previousLines(_ file: URL) -> [String] {
        let place = file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + ".previous")
        guard let data = bytes(of: place, atMost: 4096, followsLinks: false) else { return [] }
        var lines: [String] = [], seen: Set<String> = [], marked = false
        for line in String(decoding: data, as: UTF8.self).unicodeScalars.split(separator: "\n",
                                                                                omittingEmptySubsequences: false) {
            var scalars = Array(line)
            if scalars.last == "\r" { scalars.removeLast() }
            let words = scalars.split(whereSeparator: { $0 == " " || $0 == "\t" })
                .map { String(String.UnicodeScalarView($0)) }
            guard let last = words.last,
                  last.range(of: #"\A[A-Za-z0-9_-]{32,128}\z"#, options: .regularExpression) != nil,
                  words.count == 1 || (words.count == 2 && words[0] == proven), !seen.contains(last) else { continue }
            seen.insert(last)
            if words.count == 2, !marked {
                lines.append("\(proven) \(last)")
                marked = true
            } else {
                lines.append(last)
            }
        }
        // At most `previousKeys` keys that are not proven, and the proven line besides.
        let plain = Set(lines.filter { !$0.hasPrefix(proven + " ") }.prefix(previousKeys))
        return lines.filter { $0.hasPrefix(proven + " ") || plain.contains($0) }
    }

    /// The keys that the key file at `file` held before, in the order of their lines, the proven one among them.
    static func previous(_ file: URL) -> [String] {
        previousLines(file).map { String($0.split(separator: " ").last ?? "") }
    }

    /// The lines of `.previous` after `new` takes the place of `old`: the rule of `owner_mcp.py`'s `previous_after` and
    /// the app's `OwnerMacKey.shifted`, with the same cases (a key of before changes place with `old`, and the proven
    /// key keeps its line; a new key puts `old` into a new slot at the front; past `previousKeys` slots that are not
    /// proven, the oldest of them goes, and the proven line is one more).
    static func shifted(old: String?, new: String, earlier: [String]) -> [String] {
        guard let old, old != new else { return earlier }
        let keys = earlier.map { String($0.split(separator: " ").last ?? "") }
        var lines: [String]
        if let at = keys.firstIndex(of: new) {
            if earlier[at].hasPrefix(proven + " ") {
                lines = keys.contains(old) ? earlier : [old] + earlier
            } else if keys.contains(old) {
                lines = earlier
                lines.remove(at: at)
            } else {
                lines = earlier
                lines[at] = old
            }
        } else {
            lines = keys.contains(old) ? earlier : [old] + earlier
        }
        while lines.filter({ !$0.hasPrefix(proven + " ") }).count > previousKeys,
              let at = lines.lastIndex(where: { !$0.hasPrefix(proven + " ") }) {
            lines.remove(at: at)
        }
        return lines
    }

    /// **The keys that a call goes again with when the hub refuses this Mac's key as another one than it holds**:
    /// the key that waits beside it, then the keys of before, none of them the key (`owner_mcp.py`'s `call`), of the
    /// file of `number`.
    public static func others(base: String, number: String,
                              home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) -> [String] {
        guard let file = file(base: base, number: number, home: home) else { return [] }
        let held = key(in: file)
        let waits = key(in: file.deletingLastPathComponent()
            .appendingPathComponent(file.lastPathComponent + ".pending"))
        var all: [String] = []
        for one in [waits].compactMap({ $0 }) + previous(file) where one != held && !all.contains(one) {
            all.append(one)
        }
        return all
    }

    /// **The hub took `key`: it is this Mac's key for the hub at `base` whose number is `number`**, and the key that it
    /// replaces stays in `.previous` by the rule (`shifted`), as the app keeps it (`OwnerMacKey.promote`), under the
    /// lock of the writers (`owner-keys.write.lock`, as `owner_mcp.py` `keys_lock` and the app take it). A file that
    /// cannot be written, or a lock that cannot be taken, changes nothing.
    public static func promote(base: String, number: String, key: String,
                               home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) {
        guard let file = file(base: base, number: number, home: home) else { return }
        let lock = file.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("owner-keys.write.lock").path
        let handle = open(lock, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard handle >= 0 else { return }       // no write without the lock of the writers
        defer { close(handle) }
        guard fchmod(handle, 0o600) == 0, flock(handle, LOCK_EX) == 0 else { return }
        let old = self.key(in: file)
        if old != key {
            if old != nil {
                let place = file.deletingLastPathComponent()
                    .appendingPathComponent(file.lastPathComponent + ".previous")
                guard write(shifted(old: old, new: key, earlier: previousLines(file)).joined(separator: "\n"),
                            to: place) else { return }
            }
            guard write(key, to: file) else { return }
        }
        let waits = file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + ".pending")
        if self.key(in: waits) == key { unlink(waits.path) }
    }

    /// One file holds `text` and a line end, in one step: a new file beside it, mode 600 from its creation, with
    /// `O_EXCL` and no link followed, then moved to its place (as `OwnerMacKey` writes a key file).
    private static func write(_ text: String, to file: URL) -> Bool {
        let part = file.deletingLastPathComponent()
            .appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString)")
        let handle = open(part.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard handle >= 0 else { return false }
        defer { unlink(part.path) }
        let bytes = Array((text + "\n").utf8)
        let written = bytes.withUnsafeBytes { Darwin.write(handle, $0.baseAddress, $0.count) }
        guard close(handle) == 0, written == bytes.count else { return false }
        return rename(part.path, file.path) == 0
    }

    /// `url` with `address`, a number, as its host: where a call that carries the key goes. **The key goes to the
    /// number that named its file, and never to the name again**: a connection looks a name up by itself, and that
    /// second answer can be another host than the first (`OwnerMacKey.signing` in the app).
    static func numbered(_ url: URL, address: String) -> URL? {
        guard url.host?.lowercased() != address else { return url }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.host = address.contains(":") ? "[\(address)]" : address
        guard let numbered = parts.url, numbered.host.flatMap(canonical) == address else { return nil }
        return numbered
    }
}

/// How a request to the hub failed before it had an answer.
public enum TransportFailure: Error, Sendable {
    /// The hub did not answer: no connection.
    case unreachable(String)
    /// The connection went while the request was out: the request can have arrived.
    case lost(String)
    /// The answer is larger than this program reads.
    case tooLarge
}

/// **How much one request reads, and how long it waits.** An owner call reads at most 8 MiB (`owner_mcp.py`
/// READ_MAX; the whole snapshot 64 MiB, `state`) and waits 30 seconds for each part and 60 for the whole. A file
/// (`attach_file`, `read_attachment`) reads up to the hub's own limit of that file and waits 60 seconds for each part and
/// 900 for the whole, as `owner_mcp.py` does since 14 November 2026 (FILE_WAIT, FILE_TOTAL). A copy of the fleet
/// (`take_backup`) goes into a file as it arrives, with no limit of size, and waits 600 seconds for a part and 1,500 for
/// the whole (COPY_WAIT, COPY_TOTAL, since 22 November 2026).
public struct Transfer: Sendable, Equatable {
    public let limit: Int
    public let file: Bool
    /// The seconds of a request that is no file when they are not the transport's own (a table tool's `wait`, or what
    /// is left of a call that goes again with another key), or nil.
    public var wait: TimeInterval?
    /// The path of the file that the body of a success goes into as it arrives (`copy(into:)`), or nil: then the body
    /// is the answer's. A body that is no success is words, and the answer's, as for every request.
    public var into: String?

    public init(limit: Int, file: Bool, wait: TimeInterval? = nil, into: String? = nil) {
        self.limit = limit
        self.file = file
        self.wait = wait
        self.into = into
    }

    public static let call = Transfer(limit: 8 * 1024 * 1024, file: false)
    /// The whole snapshot (`/ui/state`), `owner_mcp.py` STATE_MAX: an answer that holds a fleet's whole history,
    /// which a process reads before its first call, for the hub's generation. On 19 November 2026 a fleet with about
    /// 1,400 tasks answered 57 KB more than a call reads, and from that minute each tool refused. Every other answer
    /// that is no file keeps `call`.
    public static let state = Transfer(limit: 64 * 1024 * 1024, file: false)
    static var stateRoute: String { HubWireRoutes.head.path }
    /// The read of the state that the program makes for itself where it reads the state's lists (`fleet_overview`,
    /// and the item before an answer with a choice: `state()`), `owner_mcp.py` STATE_READ: with the window of the
    /// tasks (owner API 1.254), so that it does not grow with the
    /// fleet's history. A hub from before 1.254 reads no such word and gives the whole answer. `fleet_read` with the
    /// page `state` stays the whole snapshot.
    static var stateRead: String { statePath(HubWireRoutes.state_window) }
    /// The read for the hub's generation and its features alone, `owner_mcp.py` STATE_HEAD (owner API 1.256): the head
    /// of the state, which holds `db`, `ui_features` and no list, so a process of one call reads no task before that
    /// call. A hub from before 1.256 does not know `head` and answers the state: with the window of `stateRead` from
    /// 1.254 on, and whole before. Each of those answers holds both values too.
    static var stateHead: String { statePath(HubWireRoutes.head) }

    private static func statePath(_ op: HubWireOperation) -> String {
        op.path + "?" + OwnerHub.urlencode(op.fixedQuery.map { ($0.name, $0.value!) })
    }
    /// `hub.py` ATTACH_MAX: the largest file that the owner attaches.
    public static let attachment = Transfer(limit: 25 * 1024 * 1024, file: true)
    /// A copy of the fleet into the file at `path` (`take_backup`), with no limit of size: the hub's copy has none
    /// (the owner, 22 November 2026: "why is there a backup limit? it shouldn't?").
    public static func copy(into path: String) -> Transfer { Transfer(limit: .max, file: true, into: path) }

    public static let fileWait: TimeInterval = 60
    public static let fileTotal: TimeInterval = 900
    /// The times of a copy (`owner_mcp.py` COPY_WAIT, COPY_TOTAL): the hub makes the copy before its first byte, and
    /// the whole stays under the 30 minutes of one tool call.
    public static let copyWait: TimeInterval = 600
    public static let copyTotal: TimeInterval = 1500
}

/// The way to the hub: `URLSession` for the program, a stand-in for a test.
public protocol HubTransport: Sendable {
    func send(_ request: URLRequest, transfer: Transfer) throws(TransportFailure)
        -> (status: Int, headers: [String: String], body: Data)
    /// Whether this transport answers a cloud hub's TLS with its fleet's pin and this Mac's certificate
    /// (`HubSessions.handleChallenge`): `OwnerHub` calls a cloud hub on no other (N1).
    var pinsCloudHubs: Bool { get }
}

extension HubTransport {
    public var pinsCloudHubs: Bool { false }

    public func send(_ request: URLRequest) throws(TransportFailure) -> (status: Int, headers: [String: String], body: Data) {
        try send(request, transfer: .call)
    }
}

/// **One request at a time, from a command-line program.** No proxy (`owner_mcp.py`'s `ProxyHandler({})`): the hub is on
/// the fleet's own private network. No redirect is followed, no cookie is kept and nothing is cached.
public final class SessionTransport: NSObject, HubTransport, @unchecked Sendable {
    public static let readMax = Transfer.call.limit
    /// Each session of this transport has a `Loader`, which answers a cloud hub's challenges.
    public var pinsCloudHubs: Bool { true }
    /// **The sessions of a wait of their own that the transport keeps**, a count: a table tool's `wait` is one of a few
    /// fixed numbers, so this is room for all of them. A call that goes again with another key of this Mac has what is
    /// left of its wait, in whole seconds (`OwnerHub.call`), so each such key can drop one kept session. One
    /// more drops the session that was used last the longest ago, and its tasks end as they were
    /// (`finishTasksAndInvalidate`). Before 3 December 2026 the map had no bound, and each new number of seconds kept
    /// one more session for the life of the process.
    static let waitedMax = 4
    private let session: URLSession
    /// The session of the file tools: the same rules, with the times of a file (`Transfer`).
    private let fileSession: URLSession
    /// The session of a copy of the fleet, with the times of a copy (`Transfer.copy(into:)`).
    private let copySession: URLSession
    /// A copy of the configuration, for the session of a request with a wait of its own (`Transfer.wait`), which is made
    /// at its first request and kept: the same rules, with that wait and twice it in all.
    private let template: URLSessionConfiguration
    /// The lock of `waited`, held also while a task is made and started on a session: so a session that is dropped
    /// never gets a new task after its invalidation (a task of an invalidated session is an exception of `URLSession`).
    private let waitedLock = NSLock()
    /// The sessions of a wait of their own, the one used last at the end. At most `waitedMax`.
    private var waited: [(seconds: TimeInterval, session: URLSession)] = []

    private static func made(_ configuration: URLSessionConfiguration, wait: TimeInterval,
                             total: TimeInterval) -> URLSession {
        configuration.connectionProxyDictionary = ["HTTPEnable": false, "HTTPSEnable": false]
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = wait
        configuration.timeoutIntervalForResource = total
        HubSessions.harden(configuration)
        return URLSession(configuration: configuration, delegate: Loader(), delegateQueue: nil)
    }

    /// `configuration`: a test gives one whose `protocolClasses` hold its stand-in hub, so that no port is opened.
    public init(configuration: URLSessionConfiguration = .ephemeral, timeout: TimeInterval = 30) {
        let files = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        let copies = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        template = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        session = Self.made(configuration, wait: timeout, total: timeout * 2)
        fileSession = Self.made(files, wait: Transfer.fileWait, total: Transfer.fileTotal)
        copySession = Self.made(copies, wait: Transfer.copyWait, total: Transfer.copyTotal)
        super.init()
    }

    deinit {
        session.finishTasksAndInvalidate()
        fileSession.finishTasksAndInvalidate()
        copySession.finishTasksAndInvalidate()
        for one in waited { one.session.finishTasksAndInvalidate() }
    }

    /// The session of one request: a copy's, the file tools', one with the request's own wait, or the transport's own.
    /// The caller holds `waitedLock`.
    private func chosenSession(_ transfer: Transfer) -> URLSession {
        transfer.into != nil ? copySession
            : transfer.file ? fileSession : transfer.wait.map { session(waiting: $0) } ?? session
    }

    /// The limit of the session that a request of `transfer` takes, without data (a test reads it).
    func requestWait(_ transfer: Transfer) -> TimeInterval {
        waitedLock.lock(); defer { waitedLock.unlock() }
        return chosenSession(transfer).configuration.timeoutIntervalForRequest
    }

    /// The sessions of a wait of their own that the transport keeps now: for a test.
    var waitedCount: Int {
        waitedLock.lock(); defer { waitedLock.unlock() }
        return waited.count
    }

    /// The session of a request with the wait `seconds`: the kept one, which moves to the end, or a new one, which
    /// drops the one used last the longest ago when `waitedMax` are kept. The caller holds `waitedLock`.
    private func session(waiting seconds: TimeInterval) -> URLSession {
        if let place = waited.firstIndex(where: { $0.seconds == seconds }) {
            let kept = waited.remove(at: place)
            waited.append(kept)
            return kept.session
        }
        if waited.count >= Self.waitedMax {
            waited.removeFirst().session.finishTasksAndInvalidate()
        }
        let made = Self.made((template.copy() as? URLSessionConfiguration) ?? .ephemeral, wait: seconds,
                             total: seconds * 2)
        waited.append((seconds, made))
        return made
    }

    /// **One request's answer while it arrives: one closed state, and one transition for each event of its task.**
    /// The session's delegate moves it on (`headers`, `body`, `complete`), and `send` reads its end (`outcome`) after
    /// `done`. Before 3 December 2026 it was seven fields (a response, the data, an error, a flag of too large, a file,
    /// the words of a write that failed, a limit), and the order of the checks in `send` was the only rule of which one
    /// won.
    final class Arriving: @unchecked Sendable {
        /// Where the answer is.
        enum Phase {
            /// No headers yet.
            case waiting
            /// The headers came: the body arrives into memory, up to `limit` bytes.
            case collecting(HTTPURLResponse?, Data, limit: Int)
            /// The headers of a success came for `Transfer.into`: the body goes into the file, open while it arrives.
            case writing(HTTPURLResponse?, FileHandle)
            /// This side stopped the request: its end can only be this outcome, whatever the session says after it.
            case stopped(Outcome)
            /// The task ended: the outcome that `send` gives.
            case ended(Outcome)
        }

        /// **How one request ended**: one of five, never two.
        enum Outcome {
            /// An HTTP answer, with its body (empty when the body went into a file).
            case answer(HTTPURLResponse, Data)
            /// The answer is larger than its limit.
            case tooLarge
            /// The file on this Mac could not be written, with the system's words.
            case unwritten(String)
            /// The session's error: no connection, or a connection that went.
            case failed(Error)
            /// The task ended with no error and no HTTP answer.
            case noAnswer
        }

        private let lock = NSLock()
        private var phase = Phase.waiting
        private let limit: Int
        /// `Transfer.into`: the file that a success's body goes into.
        private let into: String?
        let done = DispatchSemaphore(value: 0)
        init(limit: Int, into: String? = nil) { self.limit = limit; self.into = into }

        /// **The headers came**: what the session does with the body. An answer that is no success is words, never a
        /// file, with at most the limit of a call. A success for `into` opens its file: the system's words of an open
        /// that fails are read from `errno` at once, before another call can change it.
        func headers(_ response: URLResponse) -> URLSession.ResponseDisposition {
            lock.lock(); defer { lock.unlock() }
            guard case .waiting = phase else { return .cancel }
            let http = response as? HTTPURLResponse
            var limit = self.limit
            if let status = http?.statusCode, !(200..<300).contains(status) {
                limit = min(limit, Transfer.call.limit)
            } else if let into {
                // A success's body goes into the file as it arrives, with no limit of size (a copy of the fleet).
                let handle = open(into, O_WRONLY | O_CLOEXEC)
                guard handle >= 0 else {
                    let code = errno
                    phase = .stopped(.unwritten(String(cString: strerror(code))))
                    return .cancel
                }
                phase = .writing(http, FileHandle(fileDescriptor: handle, closeOnDealloc: true))
                return .allow
            }
            if response.expectedContentLength > Int64(limit) {
                phase = .stopped(.tooLarge)
                return .cancel
            }
            phase = .collecting(http, Data(), limit: limit)
            return .allow
        }

        /// **A part of the body came**: true when the task must stop here (its limit passed, or its file could not
        /// be written).
        func body(_ data: Data) -> Bool {
            lock.lock(); defer { lock.unlock() }
            switch phase {
            case .writing(_, let file):
                do { try file.write(contentsOf: data) } catch {
                    try? file.close()
                    phase = .stopped(.unwritten((error as NSError).localizedDescription))
                    return true
                }
                return false
            case .collecting(let http, var body, let limit):
                // The phase lets its copy go first, so the body grows in place and is never copied whole.
                phase = .waiting
                body.append(data)
                if body.count > limit {
                    phase = .stopped(.tooLarge)
                    return true
                }
                phase = .collecting(http, body, limit: limit)
                return false
            case .waiting, .stopped, .ended:
                return false
            }
        }

        /// **The task ended**: the one outcome, and then `done`. A stop of this side wins over the session's error,
        /// which is only the cancel of that stop.
        func complete(_ error: Error?) {
            lock.lock()
            let outcome: Outcome
            switch phase {
            case .ended:
                lock.unlock()
                return
            case .stopped(let stop):
                outcome = stop
            case .writing(let http, let file):
                try? file.close()
                outcome = error.map(Outcome.failed) ?? http.map { .answer($0, Data()) } ?? .noAnswer
            case .collecting(let http, let body, let limit):
                if let error {
                    outcome = .failed(error)
                } else if let http {
                    outcome = body.count > limit ? .tooLarge : .answer(http, body)
                } else {
                    outcome = .noAnswer
                }
            case .waiting:
                outcome = error.map(Outcome.failed) ?? .noAnswer
            }
            phase = .ended(outcome)
            lock.unlock()
            done.signal()
        }

        /// The end of the request, after `done`: `noAnswer` before it.
        var outcome: Outcome {
            lock.lock(); defer { lock.unlock() }
            if case .ended(let outcome) = phase { return outcome }
            return .noAnswer
        }
    }

    /// **The answer stops at its limit while it arrives**: a `Content-Length` above the limit ends the request at its
    /// headers, and a body that passes the limit by one byte ends it there, so a hub that sends a body with no end
    /// cannot fill this Mac's memory (before 14 November 2026 the whole body was read first). An answer that is not a
    /// success (an HTTP error) is words, never a file: its limit is the 8 MiB of a call, as `owner_mcp.py` reads it.
    /// No redirect is followed. Each rule is a transition of `Arriving`.
    final class Loader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var arriving: [Int: Arriving] = [:]

        func add(_ task: URLSessionTask, _ state: Arriving) {
            lock.lock(); defer { lock.unlock() }
            arriving[task.taskIdentifier] = state
        }

        private func state(_ task: URLSessionTask, taking: Bool = false) -> Arriving? {
            lock.lock(); defer { lock.unlock() }
            return taking ? arriving.removeValue(forKey: task.taskIdentifier) : arriving[task.taskIdentifier]
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        /// A cloud hub's two TLS challenges, as every hub session answers them (`HubSessions`).
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let (disposition, credential) = HubSessions.handleChallenge(challenge)
            completionHandler(disposition, credential)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            completionHandler(state(dataTask)?.headers(response) ?? .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if state(dataTask)?.body(data) == true { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            state(task, taking: true)?.complete(error)
        }
    }

    /// **Only an error that means no connection was made is "did not answer".** Every other error, a time-out
    /// included, can come after the request went out, so it is "lost": the request can have arrived, as
    /// `owner_mcp.py` says for an `OSError` after the send. A lost answer must never read as one that was not sent.
    /// A cloud hub's TLS that this program refused (a server that is not its pin's, no certificate of this device)
    /// ended before any byte of the request went.
    public static let noConnection: Set<URLError.Code> = [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                                                          .notConnectedToInternet, .badURL, .unsupportedURL,
                                                          .secureConnectionFailed, .serverCertificateUntrusted,
                                                          .clientCertificateRequired]

    static func failure(_ error: Error) -> TransportFailure {
        if let code = (error as? URLError)?.code, noConnection.contains(code) {
            return .unreachable(error.localizedDescription)
        }
        return .lost(error.localizedDescription)
    }

    public func send(_ request: URLRequest, transfer: Transfer) throws(TransportFailure)
        -> (status: Int, headers: [String: String], body: Data) {
        let state = Arriving(limit: transfer.limit, into: transfer.into)
        do {
            // The task is made and started under the lock of the kept sessions: no drop comes between the two.
            waitedLock.lock(); defer { waitedLock.unlock() }
            let chosen = chosenSession(transfer)
            let task = chosen.dataTask(with: request)
            (chosen.delegate as? Loader)?.add(task, state)
            task.resume()
        }
        state.done.wait()
        switch state.outcome {
        case .unwritten(let words): throw .lost("the file on this Mac could not be written: \(words)")
        case .tooLarge: throw .tooLarge
        // A cloud hub's TLS that this program refused is that TLS failure, never a cancel (C4-S1).
        case .failed(let error): throw Self.failure(HubSessions.surfaced(error, url: request.url))
        case .noAnswer: throw .lost("no HTTP answer")
        case .answer(let http, let body):
            // An answer of a cloud hub starts the look at its fleet's certificate, as in the app (`hubData`): a Mac that
            // runs only this program renews too, one process at a time (`CloudCertRenewer`).
            CloudCertRenewer.shared.renewIfDue(for: request.url)
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let key = key as? String { headers[key.lowercased()] = "\(value)" }
            }
            return (http.statusCode, headers, body)
        }
    }
}

/// **The one lock for commands on this Mac**: an exclusive `flock` on `~/.founderizer/lock`, held for the length of
/// one request to the hub, as `owner_mcp.py`'s `command_lock` takes it. So two clients, and this program beside
/// `owner_mcp.py`, never send two commands to one hub at the same time. A read never takes it. A Mac that cannot open
/// the file sends the request with no lock: the hub's own command rules still hold.
public enum CommandLock {
    public static func holding<T>(_ file: URL?, _ work: () throws -> T) rethrows -> T {
        guard let file else { return try work() }
        let folder = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        let handle = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard handle >= 0 else { return try work() }
        defer { close(handle) }
        while flock(handle, LOCK_EX) != 0 && errno == EINTR {}
        defer { flock(handle, LOCK_UN) }
        return try work()
    }
}

/// **A client of the hub's owner API**, as `owner_mcp.py`'s `call`, `get` and `command` are: no `Origin`, which the
/// hub refuses on an owner route, and this Mac's key for that hub as the bearer when it has one (`OwnerComputerKey`),
/// because the hub knows this Mac by its address and that key; the hub's generation
/// (`db`) on every read and command, read again once when the hub says that it moved; a request id of its own for
/// each command; and the hub's refusal given back whole. It validates nothing that the hub validates.
///
/// One instance serves one process, one call at a time: it holds the generation and the hub's features between
/// calls, as the Python server does.
public final class OwnerHub: @unchecked Sendable {
    /// `owner_mcp.py`'s MOVED: the words after a 409 whose base moved, in the same words.
    static let moved = "Another change came after the read that this command was made from: read it again, make the "
        + "change again from what is there now, and send that."

    /// **What this client knows of one hub**: its base, and what a read of that base gave. One value behind one lock,
    /// so a move to another hub forgets the old one's generation and features in the same step, and a read of the old
    /// hub that ends after the move keeps nothing (`note`). Before 3 December 2026 these were three fields of a class
    /// that says it is `Sendable`, with no lock, and `generation` read its field with `!` after the read that set it.
    struct Known: Equatable, Sendable {
        var base: String
        /// The hub's `db`, nil before a read of this base.
        var generation: String?
        /// The hub's `ui_features`, nil before a read of this base that held them.
        var features: [String]?
    }

    private let knownLock = NSLock()
    private var known: Known

    private func withKnown<T>(_ change: (inout Known) -> T) -> T {
        knownLock.lock(); defer { knownLock.unlock() }
        return change(&known)
    }

    /// Where the hub is, as `http://<address>:<port>` with no "/" at the end.
    public var base: String { withKnown { $0.base } }
    /// The hub's generation from the last read of this base, or nil.
    var generationValue: String? { withKnown { $0.generation } }
    /// The hub's `ui_features`, from the last read of `/ui/state`.
    var features: [String]? { withKnown { $0.features } }
    let transport: HubTransport
    let userAgent: String
    /// `X-Fleet-Client` of each command: the label of this installation (`ClientLabel`).
    let clientLabel: () -> String
    /// The file of the lock for commands, or nil for none.
    let lockFile: URL?
    /// This Mac's key for the hub at a base and the number that a call with it goes to, read at each call
    /// (`OwnerComputerKey.find`). A test gives its own.
    let ownerKey: (String) -> (key: String, address: String)?
    /// The keys that a call goes again with when the hub refuses the key as another one than it holds, and what keeps
    /// the one that the hub took (`OwnerComputerKey.others`, `OwnerComputerKey.promote`): each by the base and the
    /// number that `ownerKey` gave the call, never by a second lookup.
    let otherKeys: (String, String) -> [String]
    let keepKey: (String, String, String) -> Void

    public init(base: String, transport: HubTransport, userAgent: String, clientLabel: @escaping () -> String,
                lockFile: URL?,
                ownerKey: @escaping (String) -> (key: String, address: String)? = { OwnerComputerKey.find(base: $0) },
                otherKeys: @escaping (String, String) -> [String] = { _, _ in [] },
                keepKey: @escaping (String, String, String) -> Void = { _, _, _ in }) {
        known = Known(base: base)
        self.transport = transport
        self.userAgent = userAgent
        self.clientLabel = clientLabel
        self.lockFile = lockFile
        self.ownerKey = ownerKey
        self.otherKeys = otherKeys
        self.keepKey = keepKey
    }

    /// Another hub: what was read of the old one is forgotten, in the same step.
    func move(to base: String) {
        withKnown { if $0.base != base { $0 = Known(base: base) } }
    }

    /// **What a read of `base` gave**, kept only while `base` is still the hub: a read that ends after a move to
    /// another hub never puts the old hub's generation or features on the new one. Features are kept only when the
    /// answer holds them.
    private func note(generation: String?, features state: JSONValue?, from base: String) {
        let list = state?["ui_features"]?.array.map { $0.compactMap(\.string) }
        withKnown {
            guard $0.base == base else { return }
            if let generation { $0.generation = generation }
            if let list { $0.features = list }
        }
    }

    // ------------------------------------------------------------ one call

    /// One call to the owner API from this Mac. `body`: a JSON body, with `X-Fleet-Client`. `file`: instead, a body of
    /// these bytes under this media type, with its own headers, which carry what a JSON body would carry as fields
    /// (`POST /ui/attachments`, `owner_mcp.py`'s `mime` and `extra`). `transfer`: what the answer may be.
    public func call(_ method: String, _ path: String, body: JSONValue? = nil,
                     file: (data: Data, mime: String, headers: [(String, String)])? = nil,
                     transfer: Transfer = .call) throws -> HubAnswer {
        try call(at: base, method, path, body: body, file: file, transfer: transfer)
    }

    /// One call to the hub at `base`, read once by the caller: the address, the key and the words of a refusal are all
    /// of that one hub, also when another thread moves this client meanwhile.
    private func call(at base: String, _ method: String, _ path: String, body: JSONValue? = nil,
                      file: (data: Data, mime: String, headers: [(String, String)])? = nil,
                      transfer: Transfer = .call) throws -> HubAnswer {
        guard let url = URL(string: base + path) else {
            throw OwnerRefusal("The hub's address \(base) and the route \(path) make no address.")
        }
        // the snapshot's own limit; an answer that is no success keeps the limit of a call (Loader)
        let transfer = transfer == .call && path.split(separator: "?").first.map(String.init) == Transfer.stateRoute
            ? Transfer.state : transfer
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let file {
            request.httpBody = file.data
            request.setValue(file.mime, forHTTPHeaderField: "Content-Type")
            request.setValue(clientLabel(), forHTTPHeaderField: "X-Fleet-Client")
            if let session = SessionLabel.current() { request.setValue(session, forHTTPHeaderField: "X-Fleet-Session") }
            for (name, value) in file.headers { request.setValue(value, forHTTPHeaderField: name) }
        } else if let body {
            request.httpBody = Data(body.dumps().utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(clientLabel(), forHTTPHeaderField: "X-Fleet-Client")
            if let session = SessionLabel.current() { request.setValue(session, forHTTPHeaderField: "X-Fleet-Session") }
        }
        func refused(_ failure: TransportFailure) -> OwnerRefusal {
            switch failure {
            case .unreachable(let reason):
                return OwnerRefusal("The hub at \(base) did not answer (\(reason)). Check that it runs and that this Mac "
                                    + "is on the fleet's private network.")
            case .lost(let reason):
                return OwnerRefusal("The call to the hub at \(base) was lost: \(reason). The request can have arrived: "
                                    + "read the fleet before you send it again.")
            case .tooLarge:
                return OwnerRefusal(["GET", "HEAD"].contains(method) ? Self.larger : Self.largerSent)
            }
        }
        // A cloud hub is called only on a transport that pins it (N1): on any other, neither the key nor a byte goes.
        guard !CloudHubName.isCloudForm(url.host) || transport.pinsCloudHubs else {
            throw refused(.unreachable(URLError(.serverCertificateUntrusted).localizedDescription))
        }
        // This Mac's key for this hub, when it has one. A hub from before the key, and a hub whose owner's Mac
        // registered none, refuses a bearer on an owner route before it does anything (403, `key_not_expected`): the
        // same call then goes again with none, as `owner_mcp.py`'s `call` sends it.
        // A call that carries the key goes to the hub's number, which named the key's file (`numbered`).
        var key: String?, number: String?
        if let found = ownerKey(base), let numbered = OwnerComputerKey.numbered(url, address: found.address) {
            key = found.key
            number = found.address
            request.url = numbered
            request.setValue("Bearer " + found.key, forHTTPHeaderField: "Authorization")
        }
        var sent: (status: Int, headers: [String: String], body: Data)
        do {
            sent = try transport.send(request, transfer: transfer)
            if key != nil, sent.status == 403,
               JSONValue.parse(sent.body)?["auth"]?.string == "key_not_expected" {
                request.setValue(nil, forHTTPHeaderField: "Authorization")
                request.url = url                       // with no key, the call goes as its address is written
                sent = try transport.send(request, transfer: transfer)
            } else if let key, let number, sent.status == 403,
                      JSONValue.parse(sent.body)?["auth"]?.string == "owner_key_mismatch" {
                // The hub holds another key than this one: it can hold the key that waits, or a key of before, which a
                // program other than the hub put out of its place at the hub's number and port. The hub refused the
                // call before it did anything, so it goes again with each, until the hub takes one, which is then the
                // key (`owner_mcp.py`'s `call`), all within one deadline: the call's own wait.
                let ruled = path.hasPrefix("/ui/") && !path.hasPrefix("/ui/owner/")
                let ended = Date().addingTimeInterval(transfer.wait ?? (transfer.file ? 900 : 60))
                for other in otherKeys(base, number) where other != key {
                    let left = ended.timeIntervalSinceNow
                    guard left > 0 else { break }
                    var once = transfer
                    // In whole seconds: the transport keeps one session for each number of seconds, so two keys in
                    // one second share one (the Door area's read of rounds 12 and 13). It keeps `waitedMax` of them.
                    if !once.file { once.wait = left.rounded(.up) }
                    request.setValue("Bearer " + other, forHTTPHeaderField: "Authorization")
                    let again = try transport.send(request, transfer: once)
                    let auth = again.status == 403 ? JSONValue.parse(again.body)?["auth"]?.string : nil
                    if let auth, ["owner_key_mismatch", "owner_key_required", "key_not_expected"].contains(auth) {
                        continue
                    }
                    sent = again
                    if ruled, (200..<300).contains(again.status) { keepKey(base, number, other) }
                    break
                }
            } else if let key, let number, (200..<300).contains(sent.status), path.hasPrefix("/ui/"),
                      !path.hasPrefix("/ui/owner/"), otherKeys(base, number).first == key {
                // The key that waited went with no key in its place (`OwnerComputerKey.find`), and the hub took it:
                // it is the key now, as `owner_mcp.py` `call` keeps it.
                keepKey(base, number, key)
            }
        } catch {
            throw refused(error)
        }
        let kind = (sent.headers["content-type"] ?? "").split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        let blank = sent.body.allSatisfy { [9, 10, 13, 32].contains($0) }
        let parsed = kind == "application/json" && !blank ? JSONValue.parse(sent.body) : nil
        return HubAnswer(status: sent.status, data: parsed, raw: sent.body, headers: sent.headers)
    }

    // ------------------------------------------------------------ the hub's own refusal

    /// The hub's own refusal, as the agent must read it, with everything else the hub said beside the reason
    /// (`owner_mcp.py`'s `refusal`, in its words). 403 is the one refusal that is about this program itself. A route or
    /// a field that the hub does not know gets one sentence more: the hub updates by itself, and it can be older than
    /// the app.
    public func refusal(_ answer: HubAnswer, _ what: String) -> OwnerRefusal {
        if answer.status == 403, let auth = answer.auth, auth == "owner_key_required" || auth == "owner_key_mismatch" {
            return OwnerRefusal("The hub refused \(what): \(answer.error ?? auth). The hub asks each call from the "
                                + "owner's computer for that computer's key, and this program has "
                                + (auth == "owner_key_required" ? "none" : "another one") + " for this hub in "
                                + "~/.founderizer/owner-keys. Open Founderizer on this computer once: it registers "
                                + "the key by itself. A program in a VM or a container on this computer is not the "
                                + "owner.")
        }
        if answer.status == 403 {
            return OwnerRefusal("The hub refused \(what): \(answer.error ?? "this is not the owner machine"). This "
                                + "server is the owner only while it runs on the Mac whose address is \"owner\" in "
                                + "team.json. Read the hub's own words above; the install's claim is what sets that "
                                + "address.")
        }
        var rest = answer.data?.object ?? [:]
        rest["error"] = nil
        let said = answer.error ?? String(decoding: answer.raw.prefix(200), as: UTF8.self)
        var text = "The hub refused \(what) (\(answer.status)): \(said)"
        if !rest.isEmpty { text += "\n" + JSONValue.object(rest).dumps(indent: 1) }
        if Self.unknownToTheHub(answer) { text += "\n" + Self.olderHub }
        return OwnerRefusal(text)
    }

    /// The sentence that a refusal of a route or a field that the hub does not know gets.
    public static let olderHub = "This hub can be older than the Founderizer app on this Mac: a route or a field "
        + "that it does not know yet comes with its next update."

    /// The hub's answer to a route that it does not serve (404 `"not found"`), or to a field that the route does not
    /// take (`hub.py` `only`: 400 "unknown field <name>"), and no other: `test_owner_mcp.Parity` reads the same rule
    /// from `hub.py`, and the parity fixture says for each case where the sentence must stand.
    static func unknownToTheHub(_ answer: HubAnswer) -> Bool {
        let error = answer.error ?? ""
        return (answer.status == 404 && PyText.same(error, "not found"))
            || (answer.status == 400 && error.unicodeScalars.starts(with: "unknown field ".unicodeScalars))
    }

    // ------------------------------------------------------------ reads and commands

    /// The hub's generation (`db`), which every read and every command is bound to. A hub that restarted with a new
    /// database answers 409 to the old one, and this reads it again once, as the app does on that refusal.
    @discardableResult
    public func generation(fresh: Bool = false) throws -> String {
        if !fresh, let kept = generationValue { return kept }
        return try read(HubWireRoutes.head.method, Transfer.stateHead).generation
    }

    /// **One read of the hub's state, with its lists** (the window of its tasks, `Transfer.stateRead`): it keeps the
    /// generation and the features of its answer, as the read of `generation` does, and gives that answer too.
    /// `answer_needs_you` reads an item of it before a choice of 0 or 1 (`AnswerDoor.press`), so that the command
    /// after it, if one goes, makes no second read.
    func state() throws -> JSONValue {
        try read(HubWireRoutes.state_window.method, Transfer.stateRead).state
    }

    /// One read of the state by `path` (`stateHead` for the generation, `stateRead` for the lists): the generation and
    /// the features of its answer are kept, whichever of the two it is, and the generation is given back from the
    /// answer itself, never read again from what is kept.
    private func read(_ method: String, _ path: String) throws -> (state: JSONValue, generation: String) {
        let base = self.base
        let answer = try call(at: base, method, path)
        guard answer.status == 200, let db = answer.data?["db"], db.truthy else {
            throw refusal(answer, "a read of the fleet")
        }
        let generation = db.pythonText
        note(generation: generation, features: answer.data, from: base)
        return (answer.data ?? .null, generation)
    }

    /// The hub's `ui_features`, from a read of `/ui/state`, kept only while `from` is still the hub.
    func noteFeatures(_ state: JSONValue?, from callBase: String? = nil) {
        note(generation: nil, features: state, from: callBase ?? base)
    }

    /// The hub's features, read fresh when `fresh` or when none were read yet.
    func hubFeatures(fresh: Bool) throws -> [String] {
        if !fresh, let kept = features { return kept }
        let state = try read(HubWireRoutes.head.method, Transfer.stateHead).state  // the state's head gives both
        return state["ui_features"]?.array?.compactMap(\.string) ?? features ?? []
    }

    /// True when this answer is the hub saying that the generation moved: then one read again is the whole fix.
    func stale(_ answer: HubAnswer) -> Bool {
        answer.status == 409 && (answer.error ?? "").contains("generation")
    }

    /// One owner read route, with the generation that it asks for, and its answer whatever its status
    /// (`owner_mcp.py`'s `answered`): a hub with a new generation is read again once. `/ui/state` takes none. `query`:
    /// the route's own words, in their order; a null is left out.
    func answered(_ route: String, query: [(String, JSONValue)] = [], transfer: Transfer = .call,
                  noteStateFeatures: Bool = false) throws -> HubAnswer {
        func once() throws -> (HubAnswer, String) {
            let callBase = self.base
            var words: [(String, String)] = route == Transfer.stateRoute ? [] : [("db", try generation())]
            words += query.filter { !$0.1.isNull }.map { ($0.0, $0.1.pythonText) }
            let path = route + (words.isEmpty ? "" : "?" + Self.urlencode(words))
            return (try call(at: callBase, "GET", path, transfer: transfer), callBase)
        }
        var (answer, callBase) = try once()
        if stale(answer) {
            try generation(fresh: true)
            (answer, callBase) = try once()
        }
        if noteStateFeatures, answer.status == 200, route == Transfer.stateRoute {
            noteFeatures(answer.data, from: callBase)
        }
        return answer
    }

    /// One owner read route (`answered`), and the hub's own refusal for every answer that is not a 200.
    public func get(_ route: String, _ what: String, query: [(String, JSONValue)] = [],
                    transfer: Transfer = .call) throws -> HubAnswer {
        let answer = try answered(route, query: query, transfer: transfer, noteStateFeatures: true)
        guard answer.status == 200 else { throw refusal(answer, what) }
        return answer
    }

    func answered(_ op: HubWireOperation) throws -> HubAnswer {
        guard op.method == "GET" else { throw OwnerRefusal("Invalid owner read contract for " + op.path) }
        return try answered(op.path)
    }

    func get(_ op: HubWireOperation, _ what: String, query: [(String, JSONValue)] = [],
             transfer: Transfer = .call) throws -> HubAnswer {
        guard op.method == "GET", query.allSatisfy({ op.query.contains($0.0) }) else {
            throw OwnerRefusal("Invalid owner read contract for " + op.path)
        }
        return try get(op.path, what, query: query, transfer: transfer)
    }

    func command(_ op: HubWireOperation, _ body: [String: JSONValue], _ what: String,
                 requestID: JSONValue?) throws -> JSONValue? {
        guard op.method == "POST", Set(body.keys).isSubset(of: op.body) else {
            throw OwnerRefusal("Invalid owner command contract for " + op.path)
        }
        return try command(op.path, body, what, requestID: requestID)
    }

    /// The agent's own `request_id` of a command, checked as `owner_mcp.py`'s `command` checks it before any request:
    /// nil when it gives none (Python's truth), else the id, or the refusal of one that is not a UUID.
    static func requestID(_ given: JSONValue?) throws -> String? {
        guard let given, given.truthy else { return nil }
        let rid = given.pythonText
        guard let parsed = UUID(uuidString: rid), parsed.uuidString.lowercased() == rid.lowercased() else {
            throw OwnerRefusal("request_id must be a UUID, or absent so that this server makes one.")
        }
        return rid
    }

    /// One owner command route: the envelope of `hub.py` `ui_command` (`request_id`, `db`), and its answer as the hub
    /// gave it. `requestID`: the agent's own, when it sends the same command again after a lost answer; else this
    /// makes one. The lock is held for the one request, never for the read of the generation.
    public func command(_ route: String, _ body: [String: JSONValue], _ what: String,
                        requestID: JSONValue? = nil, wait: TimeInterval? = nil) throws -> JSONValue? {
        let rid = try Self.requestID(requestID) ?? UUID().uuidString.lowercased()
        func once() throws -> HubAnswer {
            let db = try generation()
            var envelope = body
            envelope["request_id"] = .string(rid.lowercased())
            envelope["db"] = .string(db)
            let transfer = wait.map { Transfer(limit: Transfer.call.limit, file: false, wait: $0) } ?? .call
            return try CommandLock.holding(lockFile) {
                try call("POST", route, body: .object(envelope), transfer: transfer)
            }
        }
        var answer = try once()
        if stale(answer) {
            try generation(fresh: true)
            answer = try once()
        }
        guard answer.status == 200 else {
            if answer.status == 409, let sha = answer.data?["sha256"], sha.truthy {
                // The base moved: what the command replaces is made again from a new read (`owner_mcp.py`'s MOVED).
                throw OwnerRefusal("The hub refused \(what): \(answer.error ?? "None"). \(Self.moved)")
            }
            throw refusal(answer, what)
        }
        return answer.data
    }

    /// An answer larger than this program reads, with what to do (`owner_mcp.py` LARGER, LARGER_SENT, LARGER_PAGE): a
    /// command can have done its work, and a page can be read in smaller parts.
    static let larger = "The hub's answer is larger than this server reads, so it was not read."
    static let largerSent = larger + " The request can have arrived: read the fleet before you send it again."
    static let largerPage = larger + " Read less at a time: one item by its id, or a page with a word that narrows it."

    /// `GET /ui/team`'s SHA-256 of `team.json`, which every command that moves it carries.
    func teamSHA256() throws -> JSONValue {
        try Self.teamSHA256(of: get(HubWireRoutes.page_team, "a read of the team").data)
    }

    /// The same of a read of the team that the caller made already (`share_resource`, whose one read also serves its
    /// rule for a secret): `page["sha256"]` as `owner_mcp.py` reads it.
    static func teamSHA256(of team: JSONValue?) throws -> JSONValue {
        guard let team, team.object != nil else { throw NotSent(reason: "'NoneType' object is not subscriptable") }
        guard let sha = team["sha256"] else { throw NotSent(reason: "'sha256'") }
        return sha
    }

    // ------------------------------------------------------------ Python's urlencode

    /// `urllib.parse.urlencode` of these words: each name and value as `quote_plus` writes them.
    public static func urlencode(_ words: [(String, String)]) -> String {
        words.map { quotePlus($0.0) + "=" + quotePlus($0.1) }.joined(separator: "&")
    }

    static func quotePlus(_ text: String) -> String {
        quote(text, safe: "").replacingOccurrences(of: "%20", with: "+")
    }

    /// `urllib.parse.quote(text, safe=safe)`: letters, digits and "_.-~" stay, and every other byte is %XX.
    public static func quote(_ text: String, safe: String = "") -> String {
        var out = ""
        for byte in Array(text.utf8) {
            let scalar = Unicode.Scalar(byte)
            let character = Character(scalar)
            if (byte < 0x80 && (character.isLetter || character.isNumber)) || "_.-~".contains(character)
                || (byte < 0x80 && safe.contains(character)) {
                out.append(character)
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }
}

/// **The AI session that sends a command**, for `X-Fleet-Session`, as `owner_mcp.py`'s `session_label`: the first of
/// `variables` that the environment gives names it, with that session's own id (Claude Code and Grok Build 1.0.77 give
/// their variables to this program's MCP form and its shell form alike; Codex 0.171.0 and OpenCode 2.2.5 give theirs to
/// a shell command only); else, in the MCP form, the client of its initialize (`noteClient`; Codex names itself
/// `codex-mcp-client` there and OpenCode `opencode`, and neither gives a variable; Grok's client is named for the
/// server, so it has no fixed name). Claude Code's and Codex's signs were proven on 26 November 2026, Grok's and
/// OpenCode's at their pins on 30 November 2026; never a guessed sign. A known limit: a program that another program's
/// session starts has both variables, and the first of `variables` names the command. The MCP form's session is one for
/// its process, not one for each Codex or OpenCode session, and a job that an AI session's shell left running keeps
/// that session's id.
/// The hub keeps it with the request and marks the request as an AI session's (`request_hand`; the review of 20
/// November 2026, issue 4: the hub could not tell an AI session's answer to the owner's card from the owner's own).
/// Nil outside such a session, or for an id that is no name.
public enum SessionLabel {
    /// `owner_mcp.py`'s SESSION_VARIABLES and SESSION_CLIENTS: the runtimes' own names of hub.MESSAGE_RUNTIMES.
    static let variables = [("CLAUDE_CODE_SESSION_ID", "claude-code"), ("CODEX_THREAD_ID", "codex"),
                            ("GROK_SESSION_ID", "grok"), ("OPENCODE_SESSION_ID", "opencode")]
    static let clients = ["codex-mcp-client": "codex", "opencode": "opencode"]
    private static let kept = KeptSession()

    public static func current(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        current(environment, client: kept.label)
    }

    /// True for the name of a session as the hub takes it (`hub.OWNER_SESSION`): 1 to 128 letters, digits and . _ : / -.
    public static func isName(_ label: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:/-")
        return !label.isEmpty && label.count <= 128 && label.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// The label from these variables, else `client`: the session that this process's MCP client named.
    static func current(_ environment: [String: String], client: String?) -> String? {
        for (variable, runtime) in variables {
            guard let id = environment[variable]?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                continue
            }
            let label = runtime + "/" + id
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:/-")
            guard label.count <= 128, label.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
            return label
        }
        return client
    }

    /// The session of this program's MCP form from its client's initialize (`clientInfo.name`), for a runtime that
    /// gives its MCP servers no session variable: the runtime, and an id of this process's own. Nil for a client of no
    /// known name.
    static func clientSession(_ name: String?) -> String? {
        name.flatMap { clients[$0] }.map {
            $0 + "/mcp-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")   // as uuid4().hex
        }
    }

    /// The session that this process's MCP client named, if any.
    static var keptSession: String? { kept.label }

    /// Forgets it: for a test that reads it.
    static func forget() { kept.reset() }

    /// Keeps the session that the client's initialize names, once for this process (`owner_mcp.py`'s
    /// `client_session`).
    static func noteClient(_ name: String?) {
        if let session = clientSession(name) { kept.keepFirst(session) }
    }
}

/// The one session of this program's MCP form, from its client's first initialize that names a known runtime.
final class KeptSession: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    var label: String? { lock.withLock { value } }
    func keepFirst(_ session: String) { lock.withLock { if value == nil { value = session } } }
    func reset() { lock.withLock { value = nil } }
}

/// **This installation's own public label** for `X-Fleet-Client`, kept across runs as the app keeps its installation
/// UUID and `owner_mcp.py` keeps its own (`client_label`): `founderizer-cli/1/<uuid>` in `~/.founderizer/cli-client`. It
/// is a record of the source, not authentication. A Mac that cannot keep the file gets a new label for this run.
public enum ClientLabel {
    /// **The label that the app sends with a write that it relays for this program** (`save_bot_token`, owner API
    /// 1.395): fixed, and of the owner tools' own prefix, so that the hub reads it as an AI session's hand, whatever
    /// a file of this Mac holds. The app reads no file for it.
    public static let relay = "founderizer-cli/1/relay"

    /// **Whether a saved label is this program's own**: its prefix and the letters of a header's value, at most 128.
    /// Another (the app's own label, which the hub reads as the owner's hand, or a line end) is no label of this
    /// program's, and `read` makes a new one in its place (owner API 1.395).
    public static func isOwn(_ label: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:/-")
        return label.hasPrefix("founderizer-cli/") && label.count <= 128
            && label.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    public static func read(home: URL) -> String {
        let folder = FleetClientBuild.current.clientDirectory(in: home)
        let file = folder.appendingPathComponent("cli-client")
        if let saved = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           isOwn(saved) {
            return saved
        }
        let label = "founderizer-cli/1/\(UUID().uuidString.lowercased())"
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        try? Data((label + "\n").utf8).write(to: file, options: .atomic)
        return label
    }
}
