import CryptoKit
import Foundation

/// **This Mac's own key for one hub** (`hub.py`, owner feature `owner_key`; the owner, 14 November 2026: "it needs to
/// be tested and verified", then his answers "A file in ~/.founderizer" and "By itself, over SSH").
///
/// The hub knew the owner's Mac by its address alone. A VM or a container on that Mac leaves through the Mac's own
/// address, so the hub took such a guest for the owner. So the Mac proves itself with its address **and** a key: 32
/// random bytes that it makes itself, of which the hub keeps only the SHA-256, as it does for an agent and for an
/// owner device.
///
/// **One file for each hub**, `~/.founderizer/owner-keys/<address>_<port>`, mode 600 in a folder of mode 700: the
/// folder that this app, its program `founderizer-cli` and the owner's MCP server (`owner_mcp.py`) share already. Each
/// of them reads the file at each call, so a key that one of them registered counts for the others at once. It has the
/// protection of the app's own SSH key (`AppSSHKey`), which is a file of this user too. The file has the hub's numeric
/// address in its name, however a program writes the hub's address (`place`).
///
/// **A key waits beside its place** (`<address>_<port>.pending`) from before the call that tells a hub its SHA-256
/// until the hub's answer, so that an answer that is lost loses no key: the next call carries the key that waits, and
/// a hub that takes it makes it the key.
///
/// **The keys of before stay beside it** (`<address>_<port>.previous`, one per line, at most `previousKeys` that are
/// not proven and one proven line): a key that a promotion replaced. When the hub refuses the key as another one than
/// it holds, the next calls carry the key that waits and then these, and the one that the hub takes is the key again.
/// So a key that a program other than the hub made the key at the hub's number and port (where no firewall rule keeps
/// that port for the hub) gives way when the hub answers again. The rule of the file is `owner_mcp.py`'s
/// (`previous_after`, `shifted` here): its lines are slots, the newest first; a key of before that is the key again
/// changes place with the key; a new key puts the key into a new slot at the front; past `previousKeys` slots that are
/// not proven, the oldest of them goes. One line can mark the key that this Mac proved (`proven <key>`): the SHA-256
/// that the hub's own server holds, which the app reads as root over the owner's own install connection to the hub's
/// machine (`OwnerMacKeyRegistration.record`). No rule takes that line away, and a new proof moves it. Its keys open
/// nothing at the hub, which keeps the SHA-256 of one key and also needs this Mac's address.
///
/// **What it does not guard against:** a program that runs on this Mac as this user reads the file, as it reads the
/// SSH keys. The key guards against a guest behind the Mac, which has the Mac's address and none of its files.
public enum OwnerMacKey {
    /// The hub's feature name: a hub that lists it takes a key and has `POST /ui/owner/key`.
    public static let feature = "owner_key"
    /// The header of a claim that carries the key's SHA-256 beside the code (`hubsetup.py` `OWNER_KEY_HEADER`).
    public static let claimHeader = "X-Fleet-Owner-Key-Sha256"
    /// The header of the claim's answer, which says "kept" when the installer keeps the SHA-256 (`OWNER_KEY_KEPT`).
    public static let claimKept = "X-Fleet-Owner-Key"

    /// The hub's three refusals that are about this key (`auth` in a 403).
    public enum Refusal: String, Sendable {
        /// The hub holds a key of this Mac, and the call carried none.
        case required = "owner_key_required"
        /// The hub holds another key than the call carried.
        case mismatch = "owner_key_mismatch"
        /// The hub holds no key of this Mac (a fleet from before the key) and refuses a bearer, as every hub did.
        case notExpected = "key_not_expected"
    }

    // ------------------------------------------------------------ where the key is

    /// The home folder that holds `.founderizer`: this user's on a Mac. In the iPhone simulator it is the Mac user's
    /// (`SIMULATOR_HOST_HOME`), because a simulator is a program of that Mac and calls from the Mac's address. A real
    /// iPhone has none: it is an owner device with its own key (`DeviceKey`).
    ///
    /// **A test run has none either.** A test that is about this key gives a home of its own; every other test of the
    /// package sends its requests to made-up hubs, and must neither read this user's keys nor ask a resolver for a
    /// made-up name because this user's folder holds a key of the same port.
    public static var home: URL? {
        if inTestRun { return nil }
        #if os(macOS)
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        #elseif targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        return nil
        #endif
    }

    /// Whether this process is a test run: the test library is loaded, which no shipped program has.
    static let inTestRun = AppFolders.Build.inTestRun

    /// `<host>_<port>` of a hub's address as it is written, in the letters of a file name, or nil for an address with
    /// no host. For a hub that is written as a number it is the name of the key's file (`owner_mcp.py`
    /// `owner_key_file`, and the claim's own script in `hubsetup.py`, give the same name). What a hub said of this
    /// Mac's key is remembered under it (`Said`).
    public static func name(hub: URL) -> String? {
        guard let host = hub.host?.lowercased(), !host.isEmpty else { return nil }
        return name(host: host, port: port(hub))
    }

    static func port(_ hub: URL) -> Int { hub.port ?? (hub.scheme?.lowercased() == "https" ? 443 : 80) }

    static func name(host: String, port: Int) -> String {
        let letters = host.lowercased().unicodeScalars.map { scalar -> Character in
            let plain = (scalar.value >= 0x61 && scalar.value <= 0x7A) || (scalar.value >= 0x30 && scalar.value <= 0x39)
                || scalar == "." || scalar == "-"
            return plain ? Character(scalar) : "-"
        }
        return String(letters) + "_\(port)"
    }

    static func folder(home: URL, build: AppFolders.Build = AppFolders.build) -> URL {
        build.clientDirectory(in: home).appendingPathComponent("owner-keys", isDirectory: true)
    }

    /// A key as this Mac and the hub's other clients write one: 32 to 128 letters of base64url.
    static func isKey(_ text: String) -> Bool {
        text.range(of: #"\A[A-Za-z0-9_-]{32,128}\z"#, options: .regularExpression) != nil
    }

    /// The key in `file`, or nil: at most 256 bytes of a regular file, read with no wait (`KeptFile`). Before, the
    /// file was read whole, whatever it was, and its size was checked after that; this read runs for each request
    /// of the app to its hub. The limit is the one from before: a key's file has at most 128 letters and a line end.
    static func key(in file: URL) -> String? {
        guard let data = KeptFile.bytes(of: file, atMost: 256),
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              isKey(text) else { return nil }
        return text
    }

    /// What the system's lookup gave for a name, kept for a minute (ten seconds for a name that it does not know), so
    /// that an app which calls its hub by a name asks the resolver once a minute and not at each request.
    private static let lookups = NSCondition()
    /// One answer of the resolver for a name: its number (or the last one that stands in), until when it stands, and
    /// the time of the resolver's last answer with a number.
    private struct LookupAnswer {
        var address: String?
        var until: Date
        var answered: Date?
    }
    /// **Where the lookup of one name stands**: one caller asks the resolver now (with the answer from before, if
    /// any), or an answer stands. A name is never both, so no caller asks while another one does.
    private enum Lookup {
        case asking(before: LookupAnswer?)
        case answered(LookupAnswer)
    }
    nonisolated(unsafe) private static var lookedUp: [String: Lookup] = [:]
    /// How long the number of a name's last answer stands in for lookups that fail.
    static let lookupKept: TimeInterval = 600
    /// How long a caller waits for another caller's lookup of a name that has no answer yet.
    static let lookupWait: TimeInterval = 3

    /// The numeric address of a host name through the system's own lookup, or nil (`chosen`).
    ///
    /// **One thread at most asks the resolver for one name.** A lookup can take seconds on a network that is down,
    /// and every request of the app comes through here. While one caller asks, each other caller gets the number
    /// that was known before. For a name with no number yet (the first requests of a run, which start together),
    /// the other callers wait for that one answer, three seconds at most: with nil at once, each of them would send
    /// its request with no key, and the hub would refuse it.
    ///
    /// **One lookup that fails does not take a name's number away.** The resolver of this process can fail for a
    /// moment (after a wake) while the connection still finds the hub: with the number gone, each request would go
    /// with no key for ten seconds, and the hub would refuse it. So the number of the last answer stands in for ten
    /// minutes at most, and the resolver is asked again every ten seconds. The key's file has that same number in
    /// its name, so the key still goes only there.
    public static let systemLookup: @Sendable (String) -> String? = { host in
        lookedUp(host, ask: resolved)
    }

    /// `systemLookup` with the lookup itself given: `ask` gives every address of a name. For a test.
    static func lookedUp(_ host: String, ask: (String) -> [String], wait: TimeInterval = lookupWait,
                         clock: () -> Date = { Date() }) -> String? {
        let now = clock()
        lookups.lock()
        let before: LookupAnswer?
        switch lookedUp[host] {
        case .answered(let kept)? where kept.until > now:
            lookups.unlock()
            return kept.address
        case .asking(let earlier)?:
            if let address = earlier?.address {
                lookups.unlock()
                return address
            }
            let until = now.addingTimeInterval(wait)
            while case .asking? = lookedUp[host], lookups.wait(until: until) {}
            let answered: String? = if case .answered(let kept)? = lookedUp[host] { kept.address } else { nil }
            lookups.unlock()
            return answered
        case .answered(let kept)?:
            before = kept
        case nil:
            before = nil
        }
        lookedUp[host] = .asking(before: before)
        lookups.unlock()
        let found = chosen(ask(host))
        lookups.lock()
        defer { lookups.unlock() }
        let then = clock()
        var answer = LookupAnswer(address: found, until: then.addingTimeInterval(found == nil ? 10 : 60),
                                  answered: found == nil ? nil : then)
        if found == nil, let last = before?.address, let at = before?.answered, then.timeIntervalSince(at) < lookupKept {
            answer.address = last
            answer.answered = at
        }
        lookedUp[host] = .answered(answer)
        lookups.broadcast()
        return answer.address
    }

    /// **Runs `body` off the cooperative threads of Swift's own pool when it can wait on the resolver**: a hub that is
    /// called by a name is looked up (`lookedUp`), which can take seconds on a network that is down, and a caller of
    /// that lookup can wait three seconds more for another caller's. A hub written as a number needs no lookup, and its
    /// body runs where it is.
    static func offPool<T: Sendable>(for url: URL?, _ body: @escaping @Sendable () -> T) async -> T {
        guard let host = url?.host?.lowercased(), !host.isEmpty, !isAddress(host) else { return body() }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: body()) }
        }
    }

    /// Every address of a host name, from the system's own lookup.
    private static func resolved(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var found: UnsafeMutablePointer<addrinfo>?
        var all: [String] = []
        if getaddrinfo(host, nil, &hints, &found) == 0, let found {
            defer { freeaddrinfo(found) }
            var next: UnsafeMutablePointer<addrinfo>? = found
            while let one = next {
                var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(one.pointee.ai_addr, one.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0,
                               NI_NUMERICHOST) == 0 {
                    all.append(String(cString: text).lowercased())
                }
                next = one.pointee.ai_next
            }
        }
        return all
    }

    /// Whether an address is one of the fleet's private network: 100.64.0.0/10, or Tailscale's own IPv6 range
    /// fd7a:115c:a1e0::/48. Such an address is one machine's, and the way to it proves the machine. A loopback
    /// address, a link-local one and an address of a bridge are on every machine.
    static func isOfFleetNetwork(_ address: String) -> Bool {
        var four = in_addr(), six = in6_addr()
        if inet_pton(AF_INET, address, &four) == 1 {
            return withUnsafeBytes(of: &four) { $0[0] == 100 && (64...127).contains($0[1]) }
        }
        if inet_pton(AF_INET6, address, &six) == 1 {
            return withUnsafeBytes(of: &six) { Array($0.prefix(6)) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0] }
        }
        return false
    }

    /// The one address of a name's addresses that names its key's file, the same one for the same set in any order:
    /// an address of the fleet's private network first (100.64.0.0/10, as a hub's own address in `team.json` is
    /// one), else the lowest IPv4 address, else the lowest of the others. So a name with two addresses has one key
    /// file, and not one that comes and goes with the resolver's order.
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

    /// Whether a host is written as an address, which needs no lookup.
    static func isAddress(_ host: String) -> Bool { canonical(host) != nil }

    /// An address in the one spelling that names a key's file, or nil for what is no address: IPv4 as it is written,
    /// IPv6 as the system writes it. So `fd7a:115c:a1e0:0:0:0:0:1` and `fd7a:115c:a1e0::1` are one file
    /// (`canonical_address` in `owner_mcp.py`).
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

    /// **A cloud hub is filed and called by its name** (C4-M3): the name of `hub` when it is `https` to a host of a
    /// cloud hub's form (`<fleet>.<domain>`, `CloudHubName.normalized`), else nil. Such a hub's address is a name in
    /// public DNS, whose number changes with its server, and its TLS is pinned to its fleet's Hub CA under that name
    /// (`HubSessions`): a request to the number would carry no name for the pin, the certificate or the gate. A name
    /// that ends in two dots is no name, and gets no key.
    public static func cloudName(_ hub: URL) -> String? {
        guard hub.scheme?.lowercased() == "https", let host = hub.host, CloudHubName.isCloudForm(host) else { return nil }
        return CloudHubName.normalized(host).flatMap { CloudHubName.fleet(ofHost: $0) != nil ? $0 : nil }
    }

    /// Whether `hub` is a cloud hub's address, which `cloudName` files by its name (a malformed one by none).
    public static func isCloud(_ hub: URL) -> Bool { hub.scheme?.lowercased() == "https" && CloudHubName.isCloudForm(hub.host) }

    /// **One hub address has one key file, named by its number.** A hub's address is written in two ways: as a number
    /// (the claim's own line, `100.64.0.9`) and as a name of the private network. The key's file has the number in
    /// its name, whichever way a program writes the address: a name is looked up first. So a claim that wrote the
    /// file under the number and an app that calls the hub by its name read one file, and there is no second file of
    /// another spelling that could hold an older key. The key goes only to a host whose own address named the file.
    /// **A cloud hub's file has its name** (`cloudName`), with no lookup: its pinned TLS proves the name.
    ///
    /// The file's name for `hub`, or nil: for a number, its own; for a name, the number that the lookup gives. **A
    /// name that has no number now has no key**: nothing is read and nothing is written for it, and this Mac registers
    /// no key until the lookup answers (`holding`, `OwnerKeyPlan.step`).
    static func place(hub: URL, lookup: (String) -> String?) -> String? {
        guard let host = hub.host?.lowercased(), !host.isEmpty else { return nil }
        if isCloud(hub) { return cloudName(hub).map { name(host: $0, port: port(hub)) } }
        if let address = canonical(host) { return name(host: address, port: port(hub)) }
        guard let address = lookup(host).flatMap(canonical) else { return nil }
        return name(host: address, port: port(hub))
    }

    /// The file of this Mac's key for `hub`: where a key is written and read.
    public static func file(hub: URL, home: URL? = OwnerMacKey.home, lookup: (String) -> String? = systemLookup) -> URL? {
        guard let home, let name = place(hub: hub, lookup: lookup) else { return nil }
        return folder(home: home).appendingPathComponent(name)
    }

    /// The file that holds a key for `hub` now (with `pending`, the key that waits), or nil. For a hub that is called
    /// by a name, nothing is looked up while the folder holds no file of that port: there is nothing to find.
    static func found(hub: URL, home: URL?, pending: Bool = false, lookup: (String) -> String? = systemLookup) -> URL? {
        guard let home, let host = hub.host?.lowercased(), !host.isEmpty else { return nil }
        let folder = folder(home: home), ending = pending ? ".pending" : ""
        if !isAddress(host), !isCloud(hub) {
            let tail = "_\(port(hub))" + ending
            let any = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                .contains { $0.hasSuffix(tail) && !$0.hasPrefix(".") }
            guard any else { return nil }
        }
        guard let name = place(hub: hub, lookup: lookup) else { return nil }
        let file = folder.appendingPathComponent(name + ending)
        return key(in: file) != nil ? file : nil
    }

    /// This Mac's key for `hub`, or nil while it has none. Read at each call.
    public static func read(hub: URL, home: URL? = OwnerMacKey.home, lookup: (String) -> String? = systemLookup) -> String? {
        found(hub: hub, home: home, lookup: lookup).flatMap(key(in:))
    }

    /// The key that waits for the answer of the hub at `hub`, or nil.
    static func waiting(hub: URL, home: URL? = OwnerMacKey.home, lookup: (String) -> String? = systemLookup) -> String? {
        found(hub: hub, home: home, pending: true, lookup: lookup).flatMap(key(in:))
    }

    /// A new key: 32 bytes of the system's random source as base64url with no padding, 43 letters.
    public static func make(random: (Int) throws -> Data = AgeSeal.secureRandom) throws -> String {
        try random(32).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// The SHA-256 of a key's text in lower-case hex: all that a hub ever gets of it.
    public static func digest(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public struct NotKept: LocalizedError, Equatable {
        public let reason: String
        /// A folder stands where the keys of before go (`keepWaiting`): then nothing may be sent with a new key.
        public var folder = false
        public var errorDescription: String? { String(l10n: "This Mac could not keep its key for the hub: \(reason)") }
    }

    /// One key file, in place of anything at `file`: made beside its place with mode 600 at its creation (`open` with
    /// that mode and `O_EXCL`, so it is at no moment readable by another user, and it follows no link), then moved
    /// there, so no reader meets half a key.
    private static func write(_ key: String, to file: URL) throws {
        let manager = FileManager.default, folder = file.deletingLastPathComponent()
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        } catch {
            throw NotKept(reason: error.localizedDescription)
        }
        let part = folder.appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString)")
        let handle = open(part.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard handle >= 0 else { throw NotKept(reason: String(cString: strerror(errno))) }
        defer { unlink(part.path) }
        let bytes = Array((key + "\n").utf8)
        let written = bytes.withUnsafeBytes { Darwin.write(handle, $0.baseAddress, $0.count) }
        let closed = close(handle)
        guard written == bytes.count, closed == 0 else { throw NotKept(reason: String(cString: strerror(errno))) }
        guard rename(part.path, file.path) == 0 else { throw NotKept(reason: String(cString: strerror(errno))) }
    }

    private static func forgetSaid(_ names: String?...) {
        lock.withLock { for case let name? in names { said.forget(name) } }
    }

    /// The moves of this program's key files, one at a time: a check of what a file holds and the step that follows
    /// it are one move, so that two answers of the hub at one time never undo each other.
    private static let files = NSLock()

    /// Removes `file` when it holds `key`, and never a file that another program wrote there meanwhile. A file that
    /// holds another key is not touched; one that held `key` a moment ago is moved aside in one step, read again there,
    /// and put back, if it holds another key by then, only where nothing new stands.
    private static func remove(_ file: URL, ifItHolds key: String) {
        guard self.key(in: file) == key else { return }
        let aside = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString)")
        guard rename(file.path, aside.path) == 0 else { return }
        defer { unlink(aside.path) }
        if self.key(in: aside) == key { return }
        _ = renamex_np(aside.path, file.path, UInt32(RENAME_EXCL))
    }

    /// The place of a key of `hub`: its file, and the file of the key that waits.
    private static func places(hub: URL, home: URL?, lookup: (String) -> String?) -> (key: URL, waits: URL)? {
        guard let home, let name = place(hub: hub, lookup: lookup) else { return nil }
        return (folder(home: home).appendingPathComponent(name), folder(home: home).appendingPathComponent(name + ".pending"))
    }

    /// Keeps `key` as this Mac's key for `hub`, in place of any earlier one, which stays in `.previous` (`shifted`).
    /// The key that waited goes.
    public static func keep(_ key: String, hub: URL, home: URL? = OwnerMacKey.home,
                            lookup: (String) -> String? = systemLookup) throws {
        guard isKey(key), let place = places(hub: hub, home: home, lookup: lookup) else { throw NotKept(reason: "no place") }
        // The first key too is written under the lock of the writers (the Door area's read of bind-tools rounds 12 and
        // 13): two programs that keep a first key at one time do not meet. Inside this program, the moves of its key
        // files go one at a time besides (`files`, always taken before the lock of the writers).
        var failed: String?
        let kept = files.withLock { () -> Bool? in
            let kept = withWriteLock(place.key.deletingLastPathComponent()) { () -> Bool in
                guard self.key(in: place.key) != nil else {
                    do { try write(key, to: place.key) } catch { failed = (error as? NotKept)?.reason ?? "\(error)" }
                    return failed == nil
                }
                return replaceHeld(place.key, with: key)
            }
            if kept == true { unlink(place.waits.path) }
            return kept
        }
        guard kept == true else {
            throw NotKept(reason: failed ?? (kept == nil ? "the lock of this Mac's key files cannot be taken"
                                                      : "a file of this Mac's keys cannot be written"))
        }
        // What a hub said of the key from before says nothing of this one.
        forgetSaid(name(hub: hub), place.key.lastPathComponent)
    }

    /// Keeps `key` as the key that waits for the answer of the hub at `hub`: written **before** the call that tells the
    /// hub its SHA-256, so that the hub never holds the SHA-256 of a key that this Mac does not have.
    public static func keepWaiting(_ key: String, hub: URL, home: URL? = OwnerMacKey.home,
                                   lookup: (String) -> String? = systemLookup) throws {
        guard isKey(key), let place = places(hub: hub, home: home, lookup: lookup) else { throw NotKept(reason: "no place") }
        // A folder where the keys of before go makes the later promotion fail: then nothing is sent, as `owner_mcp.py`
        // `claim_hub` refuses it (a link or a pipe there is replaced: `write`; the Door and Vault areas' reads of
        // bind-tools round 14, D2 = V2).
        try files.withLock {
            if self.key(in: place.key) != nil, aFolder(at: previousFile(place.key)) {
                throw NotKept(reason: "\(previousFile(place.key).path) is a folder", folder: true)
            }
            try write(key, to: place.waits)
        }
    }

    /// A folder is at `file` (no link followed), or it cannot be looked at (`owner_mcp.py` `a_folder_at`).
    static func aFolder(at file: URL) -> Bool {
        var info = stat()
        if lstat(file.path, &info) == 0 { return (info.st_mode & S_IFMT) == S_IFDIR }
        return errno != ENOENT
    }

    /// **The hub took `key`: it is this Mac's key now.** The hub holds its SHA-256, so it is the key whatever waits in
    /// the file: two programs of this Mac can register at one time, and the one whose key the hub took must keep it
    /// also when the other one's key waits there by then. The key that it replaces stays in `.previous` (`shifted`).
    /// A key that cannot be written stays as it is.
    static func promote(_ key: String, hub: URL, home: URL? = OwnerMacKey.home, lookup: (String) -> String? = systemLookup) {
        guard let place = places(hub: hub, home: home, lookup: lookup) else { return }
        guard files.withLock({ promote(key, at: place) }) else { return }
        forgetSaid(name(hub: hub), place.key.lastPathComponent)
    }

    /// The move of `promote`, under `files`: false when the key could not be written. The key that it replaces goes
    /// into `.previous` (`replace`, under the lock of the writers).
    private static func promote(_ key: String, at place: (key: URL, waits: URL)) -> Bool {
        guard replace(place.key, with: key) else { return false }
        remove(place.waits, ifItHolds: key)
        return true
    }

    /// The key that waited for the hub at `hub` goes, when it is `key`: the hub answered, and it keeps no such key.
    /// A key of another program that waits there by then stays.
    static func forgetWaiting(_ key: String, hub: URL, home: URL? = OwnerMacKey.home,
                              lookup: (String) -> String? = systemLookup) {
        guard let place = places(hub: hub, home: home, lookup: lookup) else { return }
        files.withLock { remove(place.waits, ifItHolds: key) }
    }

    // ------------------------------------------------------------ the keys of before

    /// The most keys that are not proven that a key file's `.previous` holds, besides its proven line (`owner_mcp.py`
    /// PREVIOUS_KEYS; the Door area's read of bind-tools rounds 12 and 13, MUST 2).
    public static let previousKeys = 4

    /// The file of the keys that the key file at `key` held before.
    static func previousFile(_ key: URL) -> URL {
        key.deletingLastPathComponent().appendingPathComponent(key.lastPathComponent + ".previous")
    }

    /// The mark of the key that this Mac proved, at the start of its line of `.previous` (`owner_mcp.py` PROVEN).
    static let proven = "proven"

    /// **The lines of the key file's `.previous`**, the newest first, at most `previousKeys` that are not proven and
    /// the proven one: each `<key>`, or `proven <key>` for the one key that this Mac proved (the first such line; a
    /// later one counts as a key). Words
    /// are split at spaces and tabs alone, and lines end at "\n" (a "\r" before it goes), as `owner_mcp.py`
    /// `previous_lines` reads them; a line that holds anything else, and a key that a line before names, count not. A
    /// file of more than 4,096 bytes, a link and anything that is no regular file hold none, and nothing waits for a
    /// writer (`KeptFile`).
    static func previousLines(_ key: URL) -> [String] {
        guard let data = KeptFile.bytes(of: previousFile(key), atMost: 4096, followsLinks: false) else { return [] }
        var lines: [String] = [], seen: Set<String> = [], marked = false
        for line in String(decoding: data, as: UTF8.self).unicodeScalars.split(separator: "\n",
                                                                                omittingEmptySubsequences: false) {
            var scalars = Array(line)
            if scalars.last == "\r" { scalars.removeLast() }
            let words = scalars.split(whereSeparator: { $0 == " " || $0 == "\t" })
                .map { String(String.UnicodeScalarView($0)) }
            guard let last = words.last, isKey(last), words.count == 1 || (words.count == 2 && words[0] == proven),
                  !seen.contains(last) else { continue }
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

    /// **The keys that the key file at `key` held before**, in the order of their lines (`previousLines`), the proven
    /// one among them: what a request carries in turn when the hub refuses the key.
    static func previous(_ key: URL) -> [String] {
        previousLines(key).map { String($0.split(separator: " ").last ?? "") }
    }

    /// **The lines of `.previous` after `new` takes the place of `old`** (`owner_mcp.py` `previous_after`, the same
    /// cases in `Fixtures/previous-keys.json`): a key of before that is the key again changes place with `old`, so no
    /// slot gets younger (the proven key keeps its line, and `old` takes a new slot; a proven `old` keeps its own
    /// line); a new key puts `old` into a new slot at the front (a proven `old` has its line already); past
    /// `previousKeys` slots that are not proven, the oldest of them goes, and the proven line is one more. A proof
    /// protects only the key that it proved.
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

    /// **One writer of the key files at a time**, with the owner's MCP server (`owner_mcp.py` `keys_lock`) and the
    /// app's owner program: a lock on `owner-keys.write.lock` beside the folder of the keys, this user's own (mode 600,
    /// no link at its place), which waits. nil when it cannot be taken: then nothing is written (the Door area's read
    /// of bind-tools rounds 12 and 13).
    static func withWriteLock<T>(_ folder: URL, _ work: () -> T) -> T? {
        let parent = folder.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let handle = open(parent.appendingPathComponent("owner-keys.write.lock").path,
                          O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard handle >= 0 else { return nil }
        defer { close(handle) }
        guard fchmod(handle, 0o600) == 0, flock(handle, LOCK_EX) == 0 else { return nil }
        return work()
    }

    /// `key` in the file at `file`, the key that it replaces kept beside it by the rule (`shifted`), under the lock of
    /// the writers (`withWriteLock`). False when a file cannot be written, or the lock cannot be taken: then the key
    /// file is as it was.
    private static func replace(_ file: URL, with key: String) -> Bool {
        withWriteLock(file.deletingLastPathComponent()) { () -> Bool in replaceHeld(file, with: key) } ?? false
    }

    /// `replace`, while the caller holds the lock of the writers.
    private static func replaceHeld(_ file: URL, with key: String) -> Bool {
        let old = self.key(in: file)
        guard old != key else { return true }
        if old != nil {
            let lines = shifted(old: old, new: key, earlier: previousLines(file))
            guard (try? write(lines.joined(separator: "\n"), to: previousFile(file))) != nil else { return false }
        }
        return (try? write(key, to: file)) != nil
    }

    /// **The hub's own server holds `sha256`** (`OwnerMacKeyRegistration.record`, read as root over the owner's own
    /// install connection to its machine): the key of this Mac for `hub` with that SHA-256, the key, the key that waits
    /// or a key of before, is the proven key of `hub` from now on, and `.previous` holds its line alone, because this
    /// Mac knows the hub's key now (the Door and Vault areas' rule of bind-tools round 13; the validator's BT13-S1 of
    /// round 14, which marks the key that waits and a key of before too). A proof of a key that this Mac does not hold
    /// marks nothing and changes nothing. True when the mark is written.
    @discardableResult
    static func prove(sha256: String, hub: URL, home: URL? = OwnerMacKey.home,
                      lookup: (String) -> String? = systemLookup) -> Bool {
        guard let place = places(hub: hub, home: home, lookup: lookup) else { return false }
        return withWriteLock(place.key.deletingLastPathComponent()) { () -> Bool in
            guard let key = held(place).first(where: { digest($0) == sha256 }),
                  let lines = provenLines(proven: key, key: self.key(in: place.key), waits: self.key(in: place.waits),
                                          earlier: previousLines(place.key)) else { return false }
            return (try? write(lines.joined(separator: "\n"), to: previousFile(place.key))) != nil
        } ?? false
    }

    /// **The lines of `.previous` after a proof of `proven`**, or nil when it marks nothing: the proven key alone, when
    /// it is one of this Mac's keys for the hub (`key`, the key that waits `waits`, or a key of `earlier`). The rule of
    /// `prove`, which `owner_mcp.py` `previous_proven` and the fixture's steps "proven" follow too.
    public static func provenLines(proven: String, key: String?, waits: String?, earlier: [String]) -> [String]? {
        let held = [key, waits].compactMap { $0 } + earlier.map { String($0.split(separator: " ").last ?? "") }
        return held.contains(proven) ? ["\(OwnerMacKey.proven) \(proven)"] : nil
    }

    /// `prove(sha256:)` for `key`.
    @discardableResult
    static func prove(_ key: String, hub: URL, home: URL? = OwnerMacKey.home,
                      lookup: (String) -> String? = systemLookup) -> Bool {
        prove(sha256: digest(key), hub: hub, home: home, lookup: lookup)
    }

    /// The keys that this Mac holds for a hub, at their place: the key, the key that waits, the keys of before.
    private static func held(_ place: (key: URL, waits: URL)) -> [String] {
        [key(in: place.key), key(in: place.waits)].compactMap { $0 } + previous(place.key)
    }

    /// Whether this Mac holds any key for `hub` (`held`).
    static func holdsAny(hub: URL, home: URL? = OwnerMacKey.home, lookup: (String) -> String? = systemLookup) -> Bool {
        places(hub: hub, home: home, lookup: lookup).map { !held($0).isEmpty } ?? false
    }

    // ------------------------------------------------------------ the key on a call

    /// **What the hubs said of this key since this program started**, under each name of the hub: the name of its
    /// address as a request writes it (`name(hub:)`) and the name of its key's file (the number, `place`). A hub that
    /// one program calls by its name and another by its number is one hub with one key file, so what it said under
    /// the one counts under the other. `places` remembers the file of each name that a call found.
    private struct Said {
        /// The key that a hub refused as not expected: it is sent to that hub no more while it is this Mac's key.
        var noKey: [String: String] = [:]
        /// The hub's last refusal of a call for want of the right key, until a call passes.
        var refused: [String: Refusal] = [:]
        /// The keys that waited beside this Mac's key, or that it held before (`.previous`), and that the hub refused
        /// too, with the time of the last of those refusals: they are not sent again for `waitsRetry`.
        var tried: [String: (keys: Set<String>, at: Date)] = [:]
        /// The file's name of a hub's address by name, as a call found it.
        var places: [String: String] = [:]

        /// Each name of one hub: its address's own, and its file's when another.
        func names(_ name: String, file: String?) -> [String] {
            let file = file ?? places[name]
            return file.map { $0 == name ? [name] : [name, $0] } ?? [name]
        }

        mutating func found(_ name: String, file: String?) {
            if let file, file != name { places[name] = file }
        }

        func refusal(_ names: [String]) -> Refusal? { names.lazy.compactMap { refused[$0] }.first }

        func triedKeys(_ names: [String]) -> (keys: Set<String>, at: Date)? {
            names.lazy.compactMap { tried[$0] }.first
        }

        func notExpected(_ key: String, _ names: [String]) -> Bool { names.contains { noKey[$0] == key } }

        mutating func forget(_ name: String) {
            for one in names(name, file: nil) { refused[one] = nil; noKey[one] = nil; tried[one] = nil }
            places[name] = nil
        }
    }
    /// After this time a key that waits and that the hub refused goes once more, while the hub still refuses the
    /// key: a hub can take a registration after it answered the first call with that key.
    static let waitsRetry: TimeInterval = 30
    private static let lock = NSLock()
    nonisolated(unsafe) private static var said = Said()

    /// `request` with this Mac's key for its hub as the bearer, when the Mac has one and the request carries no
    /// credential of its own (a phone's read carries the phone's key). With no key, the key that waits for that hub's
    /// answer goes. A request to anything that is no hub of this Mac has no key file, and so no key. A hub that
    /// answered that it expects none gets none (`took`). A request that carries the key goes to the hub's number
    /// (`signing`), so its address can be another one than `request`'s. **A request to a cloud hub is signed only for
    /// a `session` that pins it** (`HubSessions.requirePinned`, N1): for any other, this throws before a key is read.
    public static func authorized(_ request: URLRequest, for session: URLSession, home: URL? = OwnerMacKey.home,
                                  lookup: (String) -> String? = systemLookup) throws -> URLRequest {
        try HubSessions.requirePinned(session, for: request.url)
        return signing(request, home: home, lookup: lookup).wire
    }

    /// Whether `folder` holds any key or pending key file for `port`. Nothing is looked up while it holds none.
    private static func hasKeyFile(port: Int, in folder: URL) -> Bool {
        let tail = "_\(port)"
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .contains(where: { ($0.hasSuffix(tail) || $0.hasSuffix(tail + ".pending")) && !$0.hasPrefix(".") })
    }

    /// The hub's number-based file name for `took`, without asking a resolver when `home` is nil (iPhone, isolated
    /// test) or when the key folder holds no file for the hub's port.
    private static func fileForAnswer(hub: URL, home: URL?, lookup: (String) -> String?) -> String? {
        guard let host = hub.host?.lowercased() else { return nil }
        if isCloud(hub) { return place(hub: hub, lookup: lookup) }
        if let address = canonical(host) { return name(host: address, port: port(hub)) }
        guard let home, hasKeyFile(port: port(hub), in: folder(home: home)) else { return nil }
        return place(hub: hub, lookup: lookup)
    }

    /// What one request to a hub carries: the request as it goes, this Mac's key in it (or nil), and the hub's
    /// number-based file name when one was resolved.
    ///
    /// **One lookup decides the key and where it goes.** For a hub that is called by a name, the name is looked up
    /// once: the key is the one in the file of that number, and the request goes to that number, never to the name
    /// again. A connection looks a name up by itself, and that second answer can be another host than the first: a
    /// name that somebody else controls could answer the hub's number to the one and its own host to the other, and
    /// get the key. So the key only ever goes to the number that named its file. A request with no key goes as it is.
    ///
    /// **A cloud hub is the one exception** (C4-M3): its request keeps its name on the wire, and its key is the one of
    /// its name's file (`cloudName`). There a second lookup cannot take the key elsewhere, because the request goes
    /// only over a TLS that the fleet's pinned Hub CA proved for that very name (`HubSessions.handleChallenge` fails
    /// closed for every other answer); the number would lose the name that the pin, the certificate's name and the
    /// gate need.
    static func signing(_ request: URLRequest, home: URL? = OwnerMacKey.home, lookup: (String) -> String? = systemLookup,
                        now: Date = Date()) -> (wire: URLRequest, key: String?, file: String?) {
        guard request.value(forHTTPHeaderField: "Authorization") == nil, let url = request.url, let name = name(hub: url),
              let host = url.host?.lowercased(), let home else { return (request, nil, nil) }
        let folder = folder(home: home), port = port(url)
        let cloud = isCloud(url)
        if cloud, cloudName(url) == nil { return (request, nil, nil) }
        var address = cloudName(url) ?? canonical(host) ?? ""
        if address.isEmpty {
            // Nothing is looked up while the folder holds no file of that port: there is nothing to find.
            guard hasKeyFile(port: port, in: folder),
                  let found = lookup(host).flatMap(canonical) else { return (request, nil, nil) }
            address = found
        }
        let file = self.name(host: address, port: port)
        let keyFile = folder.appendingPathComponent(file)
        let held = key(in: keyFile), waits = key(in: folder.appendingPathComponent(file + ".pending"))
        // The hub refused this Mac's key, and a key waits for that hub's answer: the hub can hold the key that waits
        // (a registration whose answer was lost, beside the key from before). So that one goes, and a 2xx makes it
        // the key (`took`). When the hub refused the key as another one than it holds, the keys that the file held
        // before go next, one for each request (`.previous`): a program other than the hub can have made a key the
        // key at the hub's number and port, and the hub gives way to its own key when it answers again. When the hub
        // refuses each of them too, the key is the key again: another program of this Mac can have put the right one
        // in the file since. While the hub still refuses that key, they go once more after half a minute: the hub can
        // have taken the registration since. Else the key, and the key that waits only when there is no key.
        let (names, refused, tried) = lock.withLock {
            said.found(name, file: file)
            let names = said.names(name, file: file)
            return (names, said.refusal(names), said.triedKeys(names))
        }
        let fresh = tried.map { now.timeIntervalSince($0.at) >= waitsRetry } ?? true
        let others = ([waits].compactMap { $0 } + (refused == .mismatch ? previous(keyFile) : []))
            .filter { $0 != held && (fresh || !(tried?.keys.contains($0) ?? false)) }
        guard let key = (refused != nil ? others.first : nil) ?? held ?? waits,
              !lock.withLock({ said.notExpected(key, names) }) else { return (request, nil, file) }
        guard let numbered = cloud ? Optional(url) : numbered(url, address: address) else { return (request, nil, file) }
        var wire = request
        wire.url = numbered
        wire.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        return (wire, key, file)
    }

    /// The answer to a request that went to the hub's number, under the address that the request was written with:
    /// a caller that compares the answer's address with its own request's (a read that refuses an answer from
    /// anywhere else) sees the name that it asked. Any other answer (a redirect, no HTTP) is as it came.
    static func asAsked(_ response: URLResponse, wire: URLRequest, request: URLRequest) -> URLResponse {
        guard let http = response as? HTTPURLResponse, let asked = request.url, wire.url != asked, http.url == wire.url,
              let headers = http.allHeaderFields as? [String: String],
              let renamed = HTTPURLResponse(url: asked, statusCode: http.statusCode, httpVersion: nil, headerFields: headers)
        else { return response }
        return renamed
    }

    /// `url` with `address`, a number, as its host: where a request that carries the key goes.
    static func numbered(_ url: URL, address: String) -> URL? {
        guard url.host?.lowercased() != address else { return url }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.host = address.contains(":") ? "[\(address)]" : address
        guard let numbered = parts.url, numbered.host.flatMap(canonical) == address else { return nil }
        return numbered
    }

    /// The hub's refusal of this key in an answer, or nil: a 403 whose JSON names one of the three in `auth`.
    public static func refusal(_ response: URLResponse, _ data: Data) -> Refusal? {
        guard (response as? HTTPURLResponse)?.statusCode == 403, data.count <= 4096,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let auth = object["auth"] as? String else { return nil }
        return Refusal(rawValue: auth)
    }

    /// Records what a hub answered to `sent`, the request as it went. `ours`: its bearer is this Mac's key, which
    /// `signing` put there. True when the same request must go again with no key: the hub holds no key of this Mac
    /// and refused the bearer before it did anything.
    ///
    /// **A refusal of a request that left before this Mac's key changed says nothing of the key that it has now.** In
    /// the moment of a registration, reads that left with no key come back refused after the key is kept: they are
    /// not recorded, or the app would take them for a lost key and register a second time.
    ///
    /// **Only an answer that the hub gave after its owner's rule clears a refusal**: a 2xx of a route of the owner
    /// API (`/ui/*`, and not the routes under `/ui/owner/`, which ask for no key). A 404 of a path that no route has, a
    /// 503 of a hub with no owner, and a 2xx of a route that asks nobody for a key never reached that rule. Such a
    /// 2xx to the key that waited makes it this Mac's key.
    @discardableResult
    static func took(_ sent: URLRequest, ours: Bool, answer: URLResponse, _ data: Data,
                     home: URL? = OwnerMacKey.home, lookup: (String) -> String? = systemLookup,
                     file resolvedFile: String? = nil) -> Bool {
        guard let url = sent.url, let name = name(hub: url) else { return false }
        // Each name of the hub: what it said goes under its number's too (`Said`), reusing the file that `signing`
        // already resolved and never asking a resolver when `home` is nil or no key file exists for this port.
        let file = resolvedFile ?? fileForAnswer(hub: url, home: home, lookup: lookup)
        let names = lock.withLock {
            said.found(name, file: file)
            return said.names(name, file: file)
        }
        let bearer = sent.value(forHTTPHeaderField: "Authorization")
        let carried = bearer.flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil }
        let found = refusal(answer, data)
        // The routes under /ui/owner/ are how a computer or a device gets its key: they ask nobody for this one.
        let passed = ((answer as? HTTPURLResponse)?.statusCode).map { (200..<300).contains($0) } ?? false
            && url.path.hasPrefix("/ui/") && !url.path.hasPrefix("/ui/owner/")
        if found == .required || found == .mismatch {
            let held = read(hub: url, home: home, lookup: lookup), waits = waiting(hub: url, home: home, lookup: lookup)
            // The key that waited beside this Mac's key, or a key of before, and the hub refused it: it goes no more
            // for a while (`signing`), and the refusal of the key itself stands as it was.
            // (the keys of before are read only for a key that is not the key; `found` asks no resolver while the
            // folder holds no file of that port)
            if let carried, held != nil, carried != held, carried == waits
                || (Self.found(hub: url, home: home, lookup: lookup).map(previous) ?? []).contains(carried) {
                lock.withLock {
                    let now = Date()
                    let kept = said.triedKeys(names)
                        .flatMap { now.timeIntervalSince($0.at) < waitsRetry ? $0.keys : nil }
                    for one in names { said.tried[one] = ((kept ?? []).union([carried]), now) }
                }
                return false
            }
            let now = held ?? waits
            if now != carried {
                // The request went with no key because this hub once said that it expects none, and the hub asks
                // for one now: it holds a key since then, so the next request carries this Mac's key again.
                if found == .required, carried == nil, let now {
                    lock.withLock { for one in names where said.noKey[one] == now { said.noKey[one] = nil } }
                }
                return false
            }
        }
        // The key that waits now, or a key of before, and the hub took a call with it: it is this Mac's key. (Never a
        // key that a request carried and that waits no more: another program can have registered a newer key since
        // the request left.) The check of the files and the move are one step (`files`): a key that another program
        // put there meanwhile is never taken for the one that the hub took. A key of before counts only while the key
        // file holds another key.
        if passed, ours, let carried, let place = places(hub: url, home: home, lookup: lookup),
           files.withLock({
               (key(in: place.waits) == carried
                || ((key(in: place.key).map { $0 != carried } ?? false) && previous(place.key).contains(carried)))
                   && promote(carried, at: place)
           }) {
            forgetSaid(name, place.key.lastPathComponent)
        }
        return lock.withLock {
            switch found {
            case .notExpected?:
                guard ours, let carried else { return false }
                for one in names { said.noKey[one] = carried }
                return true
            case .required?, .mismatch?:
                for one in names { said.refused[one] = found }
                return false
            case nil:
                if passed { for one in names { said.refused[one] = nil } }
                return false
            }
        }
    }

    /// The hub at `hub` refused this Mac's last call for want of the right key, and no call passed since.
    public static func refused(hub: URL) -> Refusal? {
        guard let name = name(hub: hub) else { return nil }
        return lock.withLock { said.refusal(said.names(name, file: nil)) }
    }

    /// The hub at `hub` holds no key of this Mac: it refused the key that this Mac has now as not expected. Such a
    /// hub knows the Mac by its address alone until the Mac registers its key.
    public static func notExpected(hub: URL, home: URL? = OwnerMacKey.home, lookup: (String) -> String? = systemLookup) -> Bool {
        guard let name = name(hub: hub),
              let key = read(hub: hub, home: home, lookup: lookup) ?? waiting(hub: hub, home: home, lookup: lookup)
        else { return false }
        let file = place(hub: hub, lookup: lookup)
        return lock.withLock { said.notExpected(key, said.names(name, file: file)) }
    }

    /// What this Mac has for a hub now.
    public enum Holding: Sendable, Equatable {
        /// A key that the hub did not refuse as one that it does not expect.
        case key
        /// No such key.
        case none
        /// Nothing is known: the hub is called by a name, and the lookup gives that name no number now. The key's file
        /// has the number in its name, so nothing says whether this Mac has a key, and a new one would have no place.
        case unknown
    }

    /// What this Mac has for `hub`. It is `async` so that the app's poll never runs it on the main actor: for a hub
    /// that is called by a name, the key's file is found by a lookup of that name, which can take seconds on a
    /// network that is down.
    public static func holding(hub: URL, home: URL? = OwnerMacKey.home,
                               lookup: @Sendable (String) -> String? = systemLookup) async -> Holding {
        guard place(hub: hub, lookup: lookup) != nil else { return hub.host?.isEmpty == false ? .unknown : .none }
        return read(hub: hub, home: home, lookup: lookup) != nil && !notExpected(hub: hub, home: home, lookup: lookup) ? .key : .none
    }

    /// For a test: nothing of what this one hub said is kept. (Tests run at the same time, each with a hub of its own.)
    static func forget(hub: URL) { forgetSaid(name(hub: hub)) }
}

extension URLSession {
    /// **One call of the owner's Mac to its hub**: `data(for:)` with this Mac's key for that hub as the bearer
    /// (`OwnerMacKey.authorized`). A hub that holds no key of this Mac refuses a bearer on an owner route before it
    /// does anything (403, `key_not_expected`): the same request then goes once more with none, and that hub gets no
    /// key from then on. Every read and command of the hub's owner API goes through here. `home`, `lookup`: for a test.
    ///
    /// The sends that move a file (`hubBytes`, and `upload` and `download` with `OwnerMacKey.authorized`) only sign
    /// their request: they do not send again, because a file's body goes once. They follow reads that went through
    /// here in the same run, which is where the app learns that a hub expects no key.
    ///
    /// **A cloud hub's TLS that this app refused fails as that TLS failure** (`HubSessions.surfaced`, C4-S1), never as a
    /// cancel; and an answer of a cloud hub starts the look at its fleet's certificate (`CloudCertRenewer`, C4-S4),
    /// which waits for nothing. **A cloud hub is called only on a session that pins it** (`HubSessions.requirePinned`,
    /// N1): on any other, the three sends here throw before the key is read and before anything goes.
    public func hubData(for request: URLRequest, home: URL? = OwnerMacKey.home,
                        lookup: @escaping @Sendable (String) -> String? = OwnerMacKey.systemLookup) async throws -> (Data, URLResponse) {
        guard let url = request.url, AppFolders.build.permitsHub(url) else { throw URLError(.unsupportedURL) }
        try HubSessions.requirePinned(self, for: url)
        let (wire, key, file) = await OwnerMacKey.offPool(for: url) { OwnerMacKey.signing(request, home: home, lookup: lookup) }
        let redirect = AppFolders.build.isolated ? NoRedirects() : nil
        let (data, response) = try await HubSessions.surfacing(wire.url) { try await self.data(for: wire, delegate: redirect) }
        CloudCertRenewer.shared.renewIfDue(for: wire.url)
        // What the hub answered is kept by the request's own address: a hub's name stays that name here, also when
        // the request went to its number.
        var asked = request
        if let key { asked.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        let sendAgain = await OwnerMacKey.offPool(for: url) { [asked] in
            OwnerMacKey.took(asked, ours: key != nil, answer: response, data, home: home, lookup: lookup, file: file)
        }
        guard sendAgain else { return (data, OwnerMacKey.asAsked(response, wire: wire, request: request)) }
        let again = try await HubSessions.surfacing(url) { try await self.data(for: request, delegate: redirect) }
        _ = await OwnerMacKey.offPool(for: url) {
            OwnerMacKey.took(request, ours: false, answer: again.1, again.0, home: home, lookup: lookup, file: file)
        }
        return again
    }

    /// **A read of the hub that takes its answer as a stream** (`bytes(for:)`), with this Mac's key. The request goes
    /// to the hub's number when it carries the key (`OwnerMacKey.signing`), and the answer comes back under the
    /// address that the request was written with (`OwnerMacKey.asAsked`), so a caller's own check of the answer's
    /// address holds for a hub that is called by a name too.
    public func hubBytes(for request: URLRequest, home: URL? = OwnerMacKey.home,
                         lookup: @escaping @Sendable (String) -> String? = OwnerMacKey.systemLookup) async throws -> (URLSession.AsyncBytes, URLResponse) {
        guard let url = request.url, AppFolders.build.permitsHub(url) else { throw URLError(.unsupportedURL) }
        try HubSessions.requirePinned(self, for: url)
        let (wire, key, file) = await OwnerMacKey.offPool(for: url) { OwnerMacKey.signing(request, home: home, lookup: lookup) }
        let (bytes, response) = try await HubSessions.surfacing(wire.url) {
            try await self.bytes(for: wire, delegate: AppFolders.build.isolated ? NoRedirects() : nil)
        }
        // A 2xx of the hub is recorded as `hubData` records it: it ends a refusal, and makes the key that waited this
        // Mac's key. Another answer's body is the caller's stream, so it is not read here (`hubRead` reads it).
        if let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) {
            await OwnerMacKey.record(request, key: key, answer: response, Data(), home: home, lookup: lookup, file: file)
            CloudCertRenewer.shared.renewIfDue(for: wire.url)
        }
        return (bytes, OwnerMacKey.asAsked(response, wire: wire, request: request))
    }

    /// **What a streamed read of the hub gives**: a 2xx with its stream, or another answer with its body read already
    /// (at most `HubStreamed.bodyLimit` bytes).
    enum HubStreamed {
        static let bodyLimit = 8192
        case stream(URLSession.AsyncBytes, URLResponse)
        case answered(Data, URLResponse)
    }

    /// **`hubBytes` with the whole rule of `hubData`**: the body of an answer that is no 2xx is read, so that a refusal of
    /// this Mac's key is recorded (`OwnerMacKey.took`), and a read with no body that a hub with no key of this Mac
    /// refused goes once more with no key, as `hubData` sends it. The answer is under the request's own address.
    func hubRead(for request: URLRequest, home: URL? = OwnerMacKey.home,
                 lookup: @escaping @Sendable (String) -> String? = OwnerMacKey.systemLookup) async throws -> HubStreamed {
        guard let url = request.url, AppFolders.build.permitsHub(url) else { throw URLError(.unsupportedURL) }
        try HubSessions.requirePinned(self, for: url)
        let redirect = AppFolders.build.isolated ? NoRedirects() : nil
        let (wire, key, file) = await OwnerMacKey.offPool(for: url) { OwnerMacKey.signing(request, home: home, lookup: lookup) }
        let (bytes, response) = try await HubSessions.surfacing(wire.url) { try await self.bytes(for: wire, delegate: redirect) }
        let first = try await URLSession.streamed(bytes, response)
        let sendAgain: Bool
        switch first {
        case .stream:
            await OwnerMacKey.record(request, key: key, answer: response, Data(), home: home, lookup: lookup, file: file)
            CloudCertRenewer.shared.renewIfDue(for: wire.url)
            sendAgain = false
        case .answered(let body, _):
            sendAgain = await OwnerMacKey.record(request, key: key, answer: response, body, home: home, lookup: lookup, file: file)
        }
        guard sendAgain, request.httpBody == nil, request.httpBodyStream == nil else {
            switch first {
            case .stream(let bytes, _): return .stream(bytes, OwnerMacKey.asAsked(response, wire: wire, request: request))
            case .answered(let body, _): return .answered(body, OwnerMacKey.asAsked(response, wire: wire, request: request))
            }
        }
        let (again, answer) = try await HubSessions.surfacing(url) { try await self.bytes(for: request, delegate: redirect) }
        let second = try await URLSession.streamed(again, answer)
        let body: Data = if case .answered(let body, _) = second { body } else { Data() }
        await OwnerMacKey.record(request, key: nil, answer: answer, body, home: home, lookup: lookup, file: file)
        return second
    }

    /// The stream of a 2xx, or the body of another answer.
    private static func streamed(_ bytes: URLSession.AsyncBytes, _ response: URLResponse) async throws -> HubStreamed {
        if let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) {
            return .stream(bytes, response)
        }
        try Task.checkCancellation()
        var body = Data()
        do {
            for try await byte in bytes {
                body.append(byte)
                if body.count >= HubStreamed.bodyLimit { break }
            }
        } catch {
            // A cancelled caller gets its cancellation, never a cut body read as the hub's answer.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
        }
        try Task.checkCancellation()
        return .answered(body, response)
    }
}

extension OwnerMacKey {
    /// `took` for an answer to `request` that went with `key` (nil: none), off Swift's own pool when it can look a
    /// name up (`offPool`).
    @discardableResult
    static func record(_ request: URLRequest, key: String?, answer: URLResponse, _ data: Data, home: URL?,
                       lookup: @escaping @Sendable (String) -> String?, file: String? = nil) async -> Bool {
        var asked = request
        if let key { asked.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        return await offPool(for: request.url) { [asked] in
            took(asked, ours: key != nil, answer: answer, data, home: home, lookup: lookup, file: file)
        }
    }
}

/// **How this Mac registers its key on a hub that runs** (`POST /ui/owner/key`), with no first-caller gap: the hub
/// writes a one-time value into a file of its own server, this Mac reads that file over the SSH connection that it has
/// to that server, and sends the value back with the SHA-256 of its new key. A guest behind this Mac has the Mac's
/// address and no SSH key, so it cannot read the file.
///
/// **The path comes from the hub, and this Mac can be root on the hub's server while the hub's own user is not.** So
/// nothing here reads the path with more rights than its owner has: the program on the server reads the file **as the
/// user that owns it**, and never as root. Whatever the hub's user names, links or swaps under that path, the read
/// gets what that user can read already. The path must also be a plain absolute path whose last part is the hub's own
/// name for the file, and only a value of the right shape, after the program's own mark, is ever sent back.
public enum OwnerMacKeyRegistration {
    /// The name that the hub gives the file (`hub.py` `OWNER_PROOF_FILE`).
    public static let proofFile = "owner-key.proof"
    /// What the program prints before the file's bytes, so that a line of `sudo`, of a login shell or of SSH itself
    /// in the output is not taken for the value and does not hide it.
    static let mark = "founderizer-proof:"

    /// The hub's answer to a call with no proof.
    public struct Asked: Decodable, Sendable {
        public let registered: Bool
        public let proof_file: String?
    }

    /// The hub's answer to a call with the proof.
    public struct Registered: Decodable, Sendable {
        public let registered: Bool
    }

    /// The path as this Mac may read it, or nil: absolute, of plain letters, with no `..` and no empty part, at most
    /// 512 letters, and its last part the hub's own name for the file.
    public static func path(_ said: String?) -> String? {
        guard let said, said.count <= 512,
              said.range(of: "^(/[A-Za-z0-9._-]+)+$", options: .regularExpression) != nil else { return nil }
        let parts = said.split(separator: "/").map(String.init)
        guard parts.last == proofFile, !parts.contains(".."), !parts.contains(".") else { return nil }
        return said
    }

    /// **The program that reads the file on the hub's server, as the file's own user.** It asks who owns the path
    /// (the link itself when the path is a link), by the user's number, and refuses root's, which is 0 whatever its
    /// name. It reads at most 64 bytes as that user: by itself when it runs as that user, else through `sudo -n -u`,
    /// which root may always do. So a path that changes between the question and the read gives nothing that its
    /// owner could not read. Then it prints its mark and what it read in one piece, so that a line which `sudo`
    /// writes while it reads stands before the mark and never between the mark and the value. Its last line is the
    /// server's own addresses (`addresses`), as `ip` or `ifconfig` gives them.
    public static func program(path: String) -> String {
        let file = InstallPlan.quote(path)
        return "f=\(file); u=$(stat -c %u -- \"$f\" 2>/dev/null || stat -f %u -- \"$f\" 2>/dev/null); "
            + "[ -n \"$u\" ] && [ \"$u\" != 0 ] || exit 1; "
            + "v=$(if [ \"$(id -u)\" = \"$u\" ]; then head -c 64 -- \"$f\"; else sudo -n -u \"#$u\" -- head -c 64 -- \"$f\"; fi 2>/dev/null); "
            + "printf '\(mark)%s\\n' \"$v\"; " + addressLine
    }

    /// What the program prints before the server's own addresses.
    static let addressMark = "founderizer-addresses:"
    /// The last line of the programs that run on the hub's server (`program`, `record`): its own addresses, as `ip`
    /// or `ifconfig` gives them (`addresses`).
    static let addressLine = "a=$(PATH=\"$PATH:/usr/sbin:/sbin\"; { ip -o addr 2>/dev/null || ifconfig 2>/dev/null; } "
        + "| tr '\\n' ' '); printf '\(addressMark)%s\\n' \"$a\""

    /// **The addresses of the server that the program ran on**, out of what it printed: each address that `ip -o addr`
    /// or `ifconfig` names after `inet` or `inet6`, in the line of the program's last address mark.
    ///
    /// The SSH connection is to a server whose host key this Mac knows, so these are the addresses of the hub's own
    /// server. A hub's **name** is something else: whoever answers its lookup chooses the number. So for a hub that is
    /// called by a name, the number must be one of these before this Mac sends the one-time value, or keeps a key,
    /// for it (`run`).
    static func addresses(_ output: String) -> [String] {
        guard let from = output.range(of: addressMark, options: .backwards) else { return [] }
        let line = String(output[from.upperBound...].prefix { !$0.isNewline })
        guard let pattern = try? NSRegularExpression(pattern: #"\binet6?\s+(?:addr:\s*)?([0-9A-Fa-f:.]+)"#) else { return [] }
        return pattern.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap { match in
            Range(match.range(at: 1), in: line).map { String(line[$0]).lowercased() }
        }.filter { OwnerMacKey.isAddress($0) }
    }

    /// Whether two addresses are one, however each is written.
    static func same(_ one: String, _ other: String) -> Bool {
        func bytes(_ text: String) -> [UInt8]? {
            var four = in_addr(), six = in6_addr()
            if inet_pton(AF_INET, text, &four) == 1 { return withUnsafeBytes(of: &four) { Array($0) } }
            if inet_pton(AF_INET6, text, &six) == 1 { return withUnsafeBytes(of: &six) { Array($0) } }
            return nil
        }
        guard let a = bytes(one), let b = bytes(other) else { return false }
        return a == b
    }

    /// The one-time value out of what the program printed, or nil: what follows the program's last mark, to the end
    /// of that line, when it is 43 letters of base64url and nothing else.
    public static func value(_ output: String) -> String? {
        guard let from = output.range(of: mark, options: .backwards) else { return nil }
        // To the end of its line: a line can end in "\r\n", which is one character of a Swift string.
        let text = String(output[from.upperBound...].prefix { !$0.isNewline })
        return text.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil ? text : nil
    }

    #if os(macOS)
    /// The arguments of `ssh` for the program on the hub's server, with the installer's strict host key and no
    /// forwarding (`CentralVaultRemote.arguments`). `asRoot` false: as the user that this Mac logs in as, which is
    /// enough when that user owns the file, and all that a login with no `sudo` can do. True: as root, through
    /// `sudo -n` for a user that is not root.
    public static func arguments(target: InstallTarget, program: String, asRoot: Bool,
                                 ledger: SSHKeyLedger = .shared) -> [String] {
        CentralVaultRemote.call(target: target, program: program, runs: asRoot ? .root : .login)
            .arguments(SSHCall.key(for: target, ledger: ledger))
    }
    #endif

    /// One body to `POST /ui/owner/key` of `hub`: the answer's status and bytes. It carries no key, because the Mac
    /// that asks has none that the hub takes; the route knows the Mac by its address and by the file's value.
    public static func post(hub: URL, body: [String: String], session: URLSession? = nil) async throws -> (status: Int, data: Data) {
        guard AppFolders.build.permitsHub(hub) else { throw HubError.invalidAddress }
        var request = URLRequest(url: hub.appendingPathComponent("ui/owner/key"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        let transport = session ?? HubSessions.session(configuration: configuration, redirects: .follow)
        defer { if session == nil { transport.finishTasksAndInvalidate() } }
        try HubSessions.requirePinned(transport, for: request.url)
        let (data, response) = try await transport.data(for: request, delegate: AppFolders.build.isolated ? NoRedirects() : nil)
        guard let http = response as? HTTPURLResponse else { throw HubError.invalidResponse }
        return (http.statusCode, data)
    }

    public enum Failure: Error, Equatable, Sendable {
        /// The hub did not take the first call, or named no path that this Mac may read.
        case noPath
        /// The SSH connection gave no value: no connection, no right to read, or another file.
        case noValue
        /// The hub refused the value.
        case refused
        /// No answer came to the call with the value. The hub can have registered the key: it waits, and the next
        /// read of the hub carries it.
        case noAnswer
        /// This Mac could not write its key. Before the call that tells the hub: nothing was sent. After the hub's
        /// yes: the key still waits in its file, and the next read of the hub carries it.
        case notKept
        /// The hub is called by a name, and the number that the name gives is no address of the fleet's private
        /// network that the server has which this Mac read the value from. The value is sent to nobody, and no key
        /// is made.
        case notThisServer
    }

    /// **The whole registration.** `post`: one JSON body to `POST /ui/owner/key` of the hub at the address that it
    /// is given, which gives the answer's status and bytes. `read`: the program run on the hub's server, which gives
    /// what it printed.
    ///
    /// The key is made here and kept as the key that waits **before** the call that tells the hub its SHA-256. So a
    /// write that fails sends nothing, and an answer that is lost loses nothing: the next call of this Mac carries the
    /// key that waits, and the hub's 2xx makes it the key (`OwnerMacKey.took`).
    ///
    /// **The key's place is found once, before anything is sent**: a hub that is called by a name is looked up one
    /// time, and the key that waits and the key that is kept go to the file of that one number. A name that has no
    /// number now registers nothing (`notKept`). The registration's own calls go to that number too, as each later
    /// call with the key does (`OwnerMacKey.signing`): so this Mac has a key only for a number at which its hub
    /// answers.
    ///
    /// **The number of a name must be an address of the server that the value was read from** (`addresses`), and one
    /// of the fleet's private network (`OwnerMacKey.isOfFleetNetwork`), or nothing more is sent (`notThisServer`).
    /// Whoever answers a name's lookup chooses its number: with that number taken on trust, another machine could
    /// get the one-time value, register a key of its own with it, and then get this Mac's key on each call. And a
    /// loopback address or the address of a bridge is on the hub's server and on this Mac too, where it is another
    /// machine's door. A hub that is written as a number is the owner's own word for where the hub is.
    ///
    /// **A registration that the hub refused keeps its key waiting.** The hub can hold that key all the same (the
    /// same call can have arrived a first time), and then the next read with it makes it the key; else it waits
    /// until the next registration writes over it.
    @discardableResult
    public static func run(hub: URL, home: URL? = OwnerMacKey.home,
                           lookup found: @Sendable (String) -> String? = OwnerMacKey.systemLookup,
                           post: @Sendable (URL, [String: String]) async throws -> (status: Int, data: Data),
                           read: @Sendable (String) async throws -> String,
                           routes: [Route] = [], pins: [Pin],
                           asRoot: (@Sendable (InstallTarget, String) async throws -> String)? = nil)
        async throws -> Proof {
        guard AppFolders.build.permitsHub(hub), let host = hub.host?.lowercased(), !host.isEmpty else {
            throw Failure.notKept
        }
        var number: String?
        if !OwnerMacKey.isAddress(host) {
            guard let address = found(host).flatMap(OwnerMacKey.canonical) else { throw Failure.notKept }
            number = address
        }
        // A name: this one answer, to the end. A hub that is written as a number is never looked up.
        let lookup: @Sendable (String) -> String? = { [number] _ in number }
        guard let target = OwnerMacKey.numbered(hub, address: number ?? OwnerMacKey.canonical(host) ?? host) else {
            throw Failure.notKept
        }
        guard let first = try? await post(target, [:]), first.status == 200,
              let asked = try? JSONDecoder().decode(Asked.self, from: first.data), !asked.registered,
              let path = path(asked.proof_file) else { throw Failure.noPath }
        guard let output = try? await read(program(path: path)), let proof = value(output) else { throw Failure.noValue }
        if let number, !(OwnerMacKey.isOfFleetNetwork(number) && addresses(output).contains { same($0, number) }) {
            throw Failure.notThisServer
        }
        guard let key = try? OwnerMacKey.make(),
              (try? OwnerMacKey.keepWaiting(key, hub: hub, home: home, lookup: lookup)) != nil
        else { throw Failure.notKept }
        guard let second = try? await post(target, ["sha256": OwnerMacKey.digest(key), "proof": proof]) else { throw Failure.noAnswer }
        guard second.status == 200,
              (try? JSONDecoder().decode(Registered.self, from: second.data))?.registered == true else {
            throw Failure.refused
        }
        OwnerMacKey.promote(key, hub: hub, home: home, lookup: lookup)
        guard OwnerMacKey.read(hub: hub, home: home, lookup: lookup) == key else { throw Failure.notKept }
        // The proof: the SHA-256 that the hub's own server holds (`record`, `proven`), read by `asRoot` alone over the
        // route of a proof that this Mac's own records give (`proofTarget`), and never by `read`, whose target the
        // hub's pages name: whoever holds the hub's port serves those pages, and a login of another user there can
        // print any record (the Door area's reads of bind-tools rounds 12 to 14, MUST 1). A read that fails proves
        // nothing, and then nothing of `.previous` changes. The record names the key that the hub holds, which can
        // also be a key of before: a program at the hub's port can answer "registered" for a key that the hub never
        // took, and then the record marks the hub's own.
        guard let asRoot else { return .noRoute }
        return await readProof(over: routes, pins: pins, asRoot: asRoot, hub: hub, home: home,
                               number: number ?? OwnerMacKey.canonical(host) ?? host, lookup: lookup)
    }

    /// **Who wrote a connection that this Mac keeps to a machine of a hub** (`InstallTargets` in the app; the Door
    /// area's read of bind-tools round 14, MUST 1 (b)): the install (`install`), the hub's root route, which this Mac's
    /// own Tailscale names and whose root took this Mac's key (`rootRoute`), the owner in a server's fields (`owner`),
    /// or a closer look whose host or user the hub's record gave (`record`).
    public enum Writer: String, Codable, Sendable { case install, rootRoute = "root-route", owner, record }

    /// One connection that this Mac keeps, with who wrote it: nil for one kept before 29 November 2026.
    public struct Route: Equatable, Sendable {
        public var target: InstallTarget
        public var writer: Writer?
        public init(_ target: InstallTarget, writer: Writer?) { self.target = target; self.writer = writer }
    }

    /// What a read of the hub's own record did: it marked a key (`proven`), it marked none (`notProven`: the read
    /// failed, named a key that this Mac does not hold or came from another machine, or this Mac holds no key), or
    /// this Mac has no route for it (`noRoute`).
    public enum Proof: Equatable, Sendable { case proven, notProven, noRoute }

    /// **The one route of a proof for the hub at `number`, out of this Mac's own kept connections**, never chosen by a
    /// name that the hub's pages give (the Door area's read of bind-tools round 14, MUST 1 (a) and (b), and the Vault
    /// area's V1): the root route's connection, when its host is the hub's number or this Mac knows its host key under
    /// a name of its own (`hostKeyName`); else a connection of the install or of the owner whose host is the hub's
    /// number; else one kept before the writers were recorded, at the hub's number, as root. Never a connection whose
    /// host or user the hub's record gave (`record`). It runs as root (`becomeRoot` for another user). The record's
    /// addresses must hold the hub's number all the same (`proven`). nil: no such connection, and no proof.
    ///
    /// **An install's connection at the origin of this Mac's own pin of the hub's number** is one too, after the
    /// install's at the number (the Vault area's SHOULD of round 15): most installs go to the server's public address,
    /// and the owner's MCP server keeps the keys of the server at its private address under "<origin>@<number>"
    /// (`pins`). It goes to the hub's number, at the pin's port, and its host key is read strictly against that pinned
    /// line alone (`InstallTarget.OwnHostKeys.pinned`): no first key is ever kept there.
    public static func proofTarget(_ routes: [Route], number: String, pins: [Pin] = []) -> InstallTarget? {
        func atNumber(_ host: String) -> Bool {
            OwnerMacKey.canonical(host.lowercased()).map { same($0, number) } ?? false
        }
        func fits(_ route: Route) -> Bool {
            switch route.writer {
            case .record: return false
            case .rootRoute: return atNumber(route.target.host) || route.target.hostKeyName != nil
            case .install, .owner: return atNumber(route.target.host)
            case nil: return atNumber(route.target.host) && route.target.user == "root"
            }
        }
        func pinned(_ route: Route) -> InstallTarget? {
            guard route.writer == .install,
                  let pin = pins.first(where: { $0.origin == route.target.host && atNumber($0.address) }) else {
                return nil
            }
            return moved(route.target, by: pin)
        }
        func written(_ writer: Writer?) -> InstallTarget? {
            routes.first(where: { $0.writer == writer && fits($0) })?.target
        }
        var first = written(.rootRoute)
        if first == nil { first = written(.install) }
        if first == nil { first = routes.lazy.compactMap(pinned).first }
        if first == nil { first = written(.owner) }
        if first == nil { first = written(nil) }
        guard var chosen = first else { return nil }
        chosen.becomeRoot = chosen.user != "root"
        return chosen
    }

    /// **A kept connection at a public address, moved by this Mac's own pin of that origin**, or nil: to the pin's
    /// private address and port, its host key read strictly against that pinned line alone. The one way a kept public
    /// address moves for a root step (the coordinator's decision (c) of bind-tools round 17), never to an address that
    /// only the hub's list of servers gives.
    public static func pinnedMove(_ target: InstallTarget, pins: [Pin]) -> InstallTarget? {
        guard InstallTarget.isPublicAddress(target.host), let pin = pins.first(where: { $0.origin == target.host })
        else { return nil }
        return moved(target, by: pin)
    }

    /// `target` at the address of `pin`, its host key read under the pin's name in the pin's file alone.
    private static func moved(_ target: InstallTarget, by pin: Pin) -> InstallTarget {
        var target = target
        target.host = pin.address
        target.port = pin.port ?? 22
        target.hostKeyName = pin.name
        target.portGivenFor = nil
        target.ownHostKeys = .pinned(pin.file)
        return target
    }

    /// **One pin of the owner's MCP server**: the keys of a server's SSH at its private `address`, read over the
    /// owner's own SSH to `origin`, on the line "<origin>@<address>" of `file` (`owner_mcp.py` `pin`, in
    /// `~/.founderizer/known_hosts`), with the port that the network step read.
    public struct Pin: Equatable, Sendable {
        public let origin: String
        public let address: String
        public let port: Int?
        public let file: String
        /// The name of its lines, under which `ssh` reads the key (`HostKeyAlias`).
        public var name: String { "\(origin)@\(address)" }
        public init(origin: String, address: String, port: Int?, file: String) {
            self.origin = origin; self.address = address; self.port = port; self.file = file
        }
    }

    /// **The pins of this Mac's own `~/.founderizer/known_hosts`** (`Pin`): each line "<origin>@<address> <kind>
    /// <key>", with " port=<n>" at its end where the network step read one, at most 1 MiB, no link followed. The keys
    /// of the servers that this Mac made ("made@…") are no pin of an install. The file is in the client's folder of
    /// this build (`FleetClientBuild.clientDirectory`): an isolated build reads no pin of the live fleet.
    public static func pins(home: URL? = OwnerMacKey.home) -> [Pin] {
        guard let home else { return [] }
        let file = AppFolders.build.clientDirectory(in: home).appendingPathComponent("known_hosts")
        guard let data = KeptFile.bytes(of: file, atMost: 1 << 20, followsLinks: false) else { return [] }
        var found: [Pin] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard words.count >= 3, let at = words[0].lastIndex(of: "@") else { continue }
            let origin = String(words[0][..<at]), address = String(words[0][words[0].index(after: at)...])
            guard !origin.isEmpty, origin != "made", OwnerMacKey.isAddress(address) else { continue }
            let port = words.dropFirst(3).first { $0.hasPrefix("port=") }.flatMap { Int($0.dropFirst(5)) }
            let pin = Pin(origin: origin, address: address, port: port, file: file.path)
            if !found.contains(pin) { found.append(pin) }
        }
        return found
    }

    /// The record over the route of a proof (`proofTarget`), as root, and the mark of the key of this Mac that it
    /// names (`proven`, `OwnerMacKey.prove`).
    static func readProof(over routes: [Route], pins: [Pin],
                          asRoot: @Sendable (InstallTarget, String) async throws -> String,
                          hub: URL, home: URL?, number: String, lookup: (String) -> String?) async -> Proof {
        guard let target = proofTarget(routes, number: number, pins: pins) else { return .noRoute }
        guard OwnerMacKey.holdsAny(hub: hub, home: home, lookup: lookup),
              let said = try? await asRoot(target, record()), let sha = proven(said, number: number),
              OwnerMacKey.prove(sha256: sha, hub: hub, home: home, lookup: lookup) else { return .notProven }
        return .proven
    }

    /// **The record of the hub's own server marks the key of this Mac that it names** (`record`, `proven`,
    /// `OwnerMacKey.prove`): the key, the key that waits or a key of before. `asRoot` runs it as root over the route of
    /// a proof that this Mac's own kept connections give (`proofTarget`; the Door area's reads of bind-tools rounds 12
    /// to 14, MUST 1). The app reads it once in each run and then once a day while the hub takes
    /// this Mac's key (its sweep), besides after each registration (`run`): so a key that a claim made gets the mark,
    /// and a mark that a second claim left on a key that the hub holds no more moves (the Vault area's read of
    /// bind-tools rounds 12 and 13, SHOULD 2, and the validator's BT13-S1). A hub that is called by a name is looked up
    /// once. A Mac with no key for the hub reads nothing. A read that fails, or that names another SHA-256 or another
    /// machine, proves nothing and changes nothing.
    @discardableResult
    public static func proveRecorded(hub: URL, home: URL? = OwnerMacKey.home,
                                     lookup found: @Sendable (String) -> String? = OwnerMacKey.systemLookup,
                                     routes: [Route], pins: [Pin],
                                     asRoot: @Sendable (InstallTarget, String) async throws -> String) async -> Proof {
        guard let host = hub.host?.lowercased(), !host.isEmpty,
              let number = OwnerMacKey.isAddress(host) ? (OwnerMacKey.canonical(host) ?? host)
                : found(host).flatMap(OwnerMacKey.canonical) else { return .notProven }
        let lookup: @Sendable (String) -> String? = { _ in number }
        return await readProof(over: routes, pins: pins, asRoot: asRoot, hub: hub, home: home, number: number,
                               lookup: lookup)
    }

    /// **The SHA-256 that what the program of the record printed proves for the hub at `number`**, or nil: the
    /// record's SHA-256 (`recorded`), when the machine that printed it has that number among its own addresses, a
    /// number of the fleet's private network. The SSH connection goes to a server of the hub's list of servers, which
    /// a program at the hub's port serves while it holds the port: so the record of another machine whose host key
    /// this Mac knows (another hub of the owner's, where its user `fleet` can write one) proves nothing (the Vault
    /// area's read of bind-tools rounds 12 and 13, SHOULD 1). The limit: root on such a machine can print any
    /// addresses.
    static func proven(_ output: String, number: String) -> String? {
        guard OwnerMacKey.isOfFleetNetwork(number), addresses(output).contains(where: { same($0, number) }) else {
            return nil
        }
        return recorded(output)
    }

    /// The hub's own user, which `hub.sh` makes (HUB_USER) and which the hub's service runs as.
    public static let hubUser = "fleet"
    /// What the program of the record prints before the SHA-256 that it read.
    static let recordMark = "founderizer-record:"

    /// **The program that reads the SHA-256 of the owner's key that the hub's own server holds**: the file
    /// `owner-key.json` in `.fleet` of the hub's own user's home (`hub.py` OWNER_KEY_FILE, beside the hub's records),
    /// never a path that an answer of the hub names. Only a regular file that is no link and that the hub's own user
    /// owns (its uid on that server) counts, of at most 4,096 bytes (a larger one gives nothing, as `owner_mcp.py`
    /// `file_bytes` reads), read as that user; then the line of `recordMark` gives its `sha256`, and the last line the
    /// server's own addresses (`addressLine`, which `proven` reads). A file of another user, a link, or a read that
    /// fails prints no SHA-256. `root`: the program runs only as root, as a root step of the app does, and prints
    /// nothing as another user. `home`: for a test, the home folder in place of the user's own from the server's list
    /// of users.
    public static func record(user: String = hubUser, home: String? = nil, root: Bool = true) -> String {
        let folder = home.map { "h=\(InstallPlan.quote($0))" }
            ?? "h=$(getent passwd \(InstallPlan.quote(user)) 2>/dev/null | cut -d: -f6)"
        return [
            root ? "[ \"$(id -u)\" = 0 ] || exit 1; " : "",
            "u=$(id -u -- \(InstallPlan.quote(user)) 2>/dev/null) || exit 1; \(folder); [ -n \"$h\" ] || exit 1; ",
            "f=\"$h/.fleet/owner-key.json\"; [ -f \"$f\" ] && [ ! -L \"$f\" ] || exit 1; ",
            "o=$(stat -c %u -- \"$f\" 2>/dev/null || stat -f %u -- \"$f\" 2>/dev/null); ",
            "[ \"$o\" = \"$u\" ] || exit 1; ",
            "z=$(stat -c %s -- \"$f\" 2>/dev/null || stat -f %z -- \"$f\" 2>/dev/null); ",
            "[ -n \"$z\" ] && [ \"$z\" -le 4096 ] || exit 1; ",
            "v=$(if [ \"$(id -u)\" = \"$u\" ]; then head -c 4096 -- \"$f\"; ",
            "else sudo -n -u \"#$u\" -- head -c 4096 -- \"$f\"; fi 2>/dev/null | tr -d '\\n'); ",
            "printf '\(recordMark)%s\\n' \"$(printf '%s' \"$v\" | ",
            "sed -n 's/.*\"sha256\": *\"\\([0-9a-f]\\{64\\}\\)\".*/\\1/p')\"; ",
            addressLine,
        ].joined()
    }

    /// The SHA-256 that the program of the record printed (`record`), or nil.
    public static func recorded(_ output: String) -> String? {
        guard let from = output.range(of: recordMark, options: .backwards) else { return nil }
        let text = String(output[from.upperBound...].prefix { !$0.isNewline })
        return text.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil ? text : nil
    }
}

/// **When this Mac registers its key, with no reads of its own** (`OwnerKeyModel` in the app asks it at each poll).
public enum OwnerKeyPlan {
    public enum Step: Equatable, Sendable {
        case nothing
        /// The hub takes this Mac's key: keep the SSH connection to the hub's server for a day on which the key is lost.
        case remember
        case register
    }

    /// How this Mac can reach the hub's own server.
    public enum Reach: Equatable, Sendable {
        case target(InstallTarget)
        /// The fleet's record of the hub's server is known and is no connection (`Record.none`), and this Mac keeps
        /// none.
        case none
        /// The fleet's record of the hub's server is not known (`Record.unknown`: a page did not answer, and no page
        /// that answered names the server), and this Mac keeps no connection.
        case unknown
    }

    /// - `held`: this Mac has a key for the hub, and the hub did not refuse that key as one it does not expect.
    /// - `known`: the place of this Mac's key for the hub is known (`OwnerMacKey.Holding.unknown` is the other case:
    ///   a hub's name with no number now). While it is not, nothing says whether this Mac has a key, and a new key
    ///   would have no place: nothing is registered, however the hub answers.
    /// - `refused`: the hub refused this Mac's last call for want of the right key.
    /// - `takesKeys`: the hub lists the feature. `fresh`: this Mac reads the hub now.
    /// - `tries`: the failed tries in a row. `registered`: when a registration last went through, or nil.
    ///
    /// A registration that went through is not made again for ten minutes, whatever the hub answers: each one is an
    /// SSH command on the hub's server and a new key for every program of this Mac, so a hub that keeps refusing
    /// gets one in ten minutes and not one at each poll.
    public static func step(held: Bool, known: Bool = true, refused: Bool, takesKeys: Bool, fresh: Bool, remembered: Bool,
                            tries: VaultTries?, registered: Double?, now: Double) -> Step {
        if held && !refused { return fresh && !remembered ? .remember : .nothing }
        guard known, refused || (fresh && takesKeys) else { return .nothing }
        if let tries, !tries.isDue(at: now) { return .nothing }
        if let registered, now - registered < VaultTries.wait { return .nothing }
        return .register
    }

    /// **When the key job runs again** (`OwnerSigningCoordinator`, R22): when `step` gives `.nothing` now only because a
    /// failed try or a registration waits its ten minutes, the time at which it gives `.register`; else nil. A plan that
    /// takes no step for another reason (the hub takes this Mac's key, it does not answer, its tries gave up) sets no
    /// retry: a refusal, a Connect and the hourly pass start the job again.
    public static func retry(held: Bool, known: Bool = true, refused: Bool, takesKeys: Bool, fresh: Bool,
                             tries: VaultTries?, registered: Double?, now: Double) -> Double? {
        guard !(held && !refused), known, refused || (fresh && takesKeys), !(tries?.givenUp ?? false) else { return nil }
        let waits = [tries.map { $0.last + VaultTries.wait }, registered.map { $0 + VaultTries.wait }]
        return waits.compactMap { $0 }.filter { $0 > now }.max()
    }

    /// Whether System status says that this Mac could not register its key: at once when the fleet's record of the
    /// hub's server is known and is no connection (`Reach.none`), because another try changes nothing; else from the
    /// second failure in a row, so that one lost connection or one read that failed puts nothing on a page.
    public static func cannot(reach: Reach, failures: Int) -> Bool {
        reach == .none || failures >= 2
    }

    /// What the fleet has on record of how this Mac reaches the hub's own server.
    public enum Record: Equatable, Sendable {
        case reach(MachineReach)
        /// The pages that hold the record answered, and it is no whole connection.
        case none
        /// A page did not answer, and no page that answered names the server: nothing is known.
        case unknown
    }

    /// **The fleet's record of the connection to one server** (first written for the hub's own), out of the three
    /// pages that can hold it. All take it from the same entry of the fleet's file. `listed`: that server in the list
    /// of machines (`GET /ui/machines`), which names only a server that an agent runs on. `row`: that server's own
    /// row of the list of servers (`GET /ui/servers`, `ServerEntry.reach`; owner API 1.173), which needs no agent
    /// there, and which is nil when the row says nothing: from a hub before that version, and for a value that this
    /// app cannot use as a connection. `own`: the hub's record of its own server
    /// (`GET /ui/vault`, `HubClient.ownServer`), which needs no agent there either, names no other server, and which
    /// the vault's steps reach that server with.
    ///
    /// A hub from before the key was often installed by hand, on a server that runs no agent (15 November 2026: such
    /// a fleet got no key, because this Mac read the first page only). Then only the hub's own page had the
    /// connection. A server that joined and runs no agent was in none of the two pages of that day: only its row has
    /// its record.
    ///
    /// A page that names the server gives the fleet's record, whole or not, and no other page can say something else
    /// (`named`): the list first, then the server's row, then the hub's own page. A page that did not answer says
    /// nothing: when no page that answered names the server and one of them did not answer, nothing is known, and the
    /// block of System status waits for the second failure in a row (`cannot`). The row comes with the list of
    /// servers that named the server to its caller, so it is never a page that did not answer.
    public static func record(server: String, listed: MachineReach?, listRead: Bool, row: MachineReach? = nil,
                              own: VaultHub?, ownRead: Bool) -> Record {
        if let named = named(server: server, listed: listed, row: row, own: own) {
            return named.onRecord != nil ? .reach(named) : .none
        }
        return listRead && ownRead ? .none : .unknown
    }

    /// **What the first page that names the server says of it**, whole or not, in the order of `record`, which
    /// decides with it; nil when no page names the server. A page that shows the fleet's record of a server (the
    /// server's own page in Settings) reads this, so that it asks the owner for no connection that the fleet has.
    public static func named(server: String, listed: MachineReach?, row: MachineReach?, own: VaultHub?) -> MachineReach? {
        if let listed { return listed }
        if let row { return row }
        if let own, own.machine == server { return own.reach }
        return nil
    }

    /// **The reads, in their order, and what they give.** `row`: the server's row of the list of servers, which the
    /// caller has in hand. `machines`: the list of machines, or nil when it did not answer. `own`: the hub's record of
    /// its own server, nil when the hub names none; it throws when the page did not answer. The hub's own page is
    /// read only when neither the list nor the row names the server: a server that one of them names has its record
    /// there.
    public static func record(server: String, row: MachineReach? = nil, machines: @Sendable () async -> [MachineStatus]?,
                              own: @Sendable () async throws -> VaultHub?) async -> Record {
        let list = await machines()
        let listed = list.flatMap { MachineReach.of(server, in: $0) }
        var named: VaultHub?, ownRead = false
        if listed == nil, row == nil {
            do {
                named = try await own()
                ownRead = true
            } catch {}
        }
        return record(server: server, listed: listed, listRead: list != nil, row: row, own: named, ownRead: ownRead)
    }

    /// **What this Mac has when the fleet's record gives no connection**: the connection that it keeps from an earlier
    /// day, else `.none` when the record is known to have none, and `.unknown` when the record is not known.
    public static func reach(without record: Record, kept: InstallTarget?) -> Reach {
        if let kept { return .target(kept) }
        return record == .unknown ? .unknown : .none
    }
}
