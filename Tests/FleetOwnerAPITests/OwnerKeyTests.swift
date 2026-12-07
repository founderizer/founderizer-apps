import FleetCore
import Foundation
import Testing
@testable import FleetOwnerAPI

/// The program inside the app sends this Mac's own key for the hub (`OwnerComputerKey`), which the app or a claim
/// wrote: the hub knows the owner's Mac by its address and that key, both.
final class OwnerKeyTests {
    let home = Fixture.home()
    deinit { try? FileManager.default.removeItem(at: home) }
    static let key = "k" + String(repeating: "d", count: 42)

    /// A hub at an address of its own that is written as a number, as a fleet's hub is: the key's file of a hub that
    /// is called by a name is found by a lookup, and no test asks a resolver.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last = 0
    private static func hub() -> StandInHub {
        let number = lock.withLock { last += 1; return last }
        return StandInHub(features: Fixture.everyFeature, host: "100.67.\(number / 250 % 250).\(number % 250 + 2)")
    }

    private func keep(_ key: String, for hub: StandInHub) throws {
        try OwnerMacKey.keep(key, hub: try #require(URL(string: hub.base)), home: home)       // as the app writes it
    }

    /// A hub that holds the SHA-256 of `key`, or none: the three answers of `hub.py` `owner_allowed`.
    private func asking(_ hub: StandInHub, for key: String?) {
        hub.answer = { seen in
            let sent = seen.header("Authorization")
            func refusal(_ auth: String) -> (Int, JSONValue) {
                (403, .object(["error": .string("the hub's own words"), "auth": .string(auth)]))
            }
            guard let key else { return sent == nil ? nil : refusal("key_not_expected") }
            guard let sent else { return refusal("owner_key_required") }
            return sent == "Bearer " + key ? nil : refusal("owner_key_mismatch")
        }
    }

    @Test func theFileHasTheNameThatTheAppGivesIt() throws {
        for base in ["http://100.64.0.9:8765", "http://Hub.Example.COM:9000", "http://hub.example", "https://hub.example",
                     "http://[fd7a:115c:a1e0::1]:8765", "100.64.0.9:8765"] {
            let url = try #require(URL(string: base.contains("://") ? base : "http://" + base))
            #expect(OwnerComputerKey.name(base: base) == OwnerMacKey.name(hub: url), "\(base)")
        }
        #expect(OwnerComputerKey.name(base: "http://100.64.0.9:8765") == "100.64.0.9_8765")
    }

    @Test func aCallCarriesTheKeyThatTheAppKept() throws {
        let hub = Self.hub()
        asking(hub, for: Self.key)
        try keep(Self.key, for: hub)
        let tools = Fixture.tools(hub, home: home)
        #expect(tools.refused("fleet_overview") == nil)
        #expect(tools.refused("take_release") == nil)
        #expect(!hub.seen.isEmpty)
        #expect(hub.seen.allSatisfy { $0.header("Authorization") == "Bearer " + Self.key })
    }

    @Test func aMacWithNoKeySendsNoneAndAHubFromBeforeTheKeyTakesIt() {
        let hub = Self.hub()
        asking(hub, for: nil)
        #expect(Fixture.tools(hub, home: home).refused("fleet_overview") == nil)
        #expect(hub.seen.allSatisfy { $0.header("Authorization") == nil })
    }

    @Test func aHubFromBeforeTheKeyGetsTheCallAgainWithNoKey() throws {
        let hub = Self.hub()
        asking(hub, for: nil)
        try keep(Self.key, for: hub)
        let tools = Fixture.tools(hub, home: home)
        #expect(tools.refused("fleet_overview") == nil)
        let sent = hub.seen.map { $0.header("Authorization") }
        #expect(sent.first == "Bearer " + Self.key)
        #expect(sent.contains(nil))
        // Each request that carried the key was refused before the hub did anything, and went again without.
        #expect(sent.filter { $0 != nil }.count == sent.filter { $0 == nil }.count)
    }

    @Test func theRefusalForWantOfTheKeySaysWhereTheKeyIsAndWhoMakesIt() throws {
        let hub = Self.hub()
        asking(hub, for: Self.key)
        let none = try #require(Fixture.tools(hub, home: home).refused("fleet_overview"))
        #expect(none.contains("the hub's own words"))
        #expect(none.contains("this program has none for this hub in ~/.founderizer/owner-keys"))
        #expect(none.contains("Open Founderizer on this computer once"))
        #expect(none.contains("A program in a VM or a container on this computer is not the owner."))
        let held = "k" + String(repeating: "e", count: 42)
        try keep(held, for: hub)
        let other = try #require(Fixture.tools(hub, home: home).refused("fleet_overview"))
        #expect(other.contains("this program has another one for this hub"))
        #expect(!other.contains(held))                  // the key that this program holds is in no words of its own
        #expect(!other.contains(Self.key))
    }

    /// As the app finds it (`OwnerMacKey.found`): one hub address has one key file, named by its number. The claim's
    /// line writes it, and a program that calls the hub by its name reads it through the lookup of that name.
    @Test func oneHubAddressHasOneKeyFileNamedByItsNumber() throws {
        let lookup: (String) -> String? = { ["hub-1.tail1234.ts.net": "100.64.0.9", "other.tail1234.ts.net": "100.64.0.10"][$0] }
        let byName = "http://hub-1.tail1234.ts.net:8765", byNumber = "http://100.64.0.9:8765"
        let nameURL = try #require(URL(string: byName)), numberURL = try #require(URL(string: byNumber))
        #expect(OwnerComputerKey.read(base: byName, home: home, lookup: { _ in Issue.record("it looked a name up"); return nil }) == nil)
        try OwnerMacKey.keep(Self.key, hub: numberURL, home: home)
        #expect(OwnerComputerKey.read(base: byName, home: home, lookup: lookup) == Self.key)
        #expect(OwnerComputerKey.read(base: "http://other.tail1234.ts.net:8765", home: home, lookup: lookup) == nil)
        #expect(OwnerComputerKey.read(base: "http://hub-1.tail1234.ts.net:9000", home: home, lookup: lookup) == nil)
        #expect(OwnerComputerKey.read(base: byName, home: home, lookup: lookup) == OwnerMacKey.read(hub: nameURL, home: home, lookup: lookup))
        #expect(OwnerComputerKey.read(base: byNumber, home: home, lookup: lookup) == Self.key)
        // A file with the name as it is written is never the key, as in the app: with a number the file of the
        // number is, and a name that has no number now has no key.
        let old = "k" + String(repeating: "e", count: 42)
        let folder = home.appendingPathComponent(".founderizer/owner-keys", isDirectory: true)
        try Data((old + "\n").utf8).write(to: folder.appendingPathComponent("hub-1.tail1234.ts.net_8765"))
        #expect(OwnerComputerKey.read(base: byName, home: home, lookup: lookup) == Self.key)
        #expect(OwnerComputerKey.read(base: byName, home: home, lookup: { _ in nil }) == nil)
        #expect(OwnerMacKey.read(hub: nameURL, home: home, lookup: { _ in nil }) == nil)
        #expect(OwnerComputerKey.read(base: byName, home: home, lookup: { _ in "not an address" }) == nil)
        // A key that the app keeps for the hub by its name is the key of the number.
        try OwnerMacKey.keep(old, hub: nameURL, home: home, lookup: lookup)
        #expect(OwnerComputerKey.read(base: byNumber, home: home, lookup: lookup) == old)
        // With no key, the key that waits for its hub's answer goes, as the owner's MCP server sends it.
        let waits = "k" + String(repeating: "f", count: 42)
        try OwnerMacKey.keepWaiting(waits, hub: URL(string: "http://100.64.0.20:8765")!, home: home)
        #expect(OwnerComputerKey.read(base: "http://100.64.0.20:8765", home: home, lookup: lookup) == waits)
    }

    /// **A key of before that the hub takes is the key again**, in this program as in the owner's MCP server
    /// (`OwnerComputerKey.others`, `OwnerComputerKey.promote`; the Door area's read of bind-tools round 11, MUST 1):
    /// a program at the hub's port made a second claim's key the key, and when the hub refuses that key the call goes
    /// again with the keys of before, and the one that the hub takes is the key, by the rule of the app's tests'
    /// `Fixtures/previous-keys.json`, whose read cases, cases and sequences this program follows too. Bug: this program
    /// sends the other key for good, and the owner tools of the app are locked out of their own hub; or it reads or
    /// writes `.previous` by another rule than the app, and a key or the mark of the proven key that one keeps the
    /// other drops.
    @Test func aKeyOfBeforeThatTheHubTakesIsTheKeyAgain() throws {
        let hub = Self.hub(), fake = "k" + String(repeating: "e", count: 42)
        let file = try #require(OwnerComputerKey.file(base: hub.base, number: hub.host, home: home))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((fake + "\n").utf8).write(to: file)
        try Data((Self.key + "\n").utf8).write(to: Self.previous(file))
        asking(hub, for: Self.key)
        let tools = Fixture.tools(hub, home: home)
        #expect(tools.refused("fleet_overview") == nil)
        #expect(OwnerComputerKey.read(base: hub.base, home: home, lookup: { _ in nil }) == Self.key)
        #expect(OwnerComputerKey.previous(file) == [fake])
        #expect(Array(hub.seen.prefix(2).map { $0.header("Authorization") })
                == ["Bearer " + fake, "Bearer " + Self.key])
        #expect(hub.seen.dropFirst(2).allSatisfy { $0.header("Authorization") == "Bearer " + Self.key })
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("FleetCoreTests/Fixtures/previous-keys.json")
        let all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let reads = try #require(all["reads"] as? [[String: Any]])
        #expect(reads.count > 10)
        for one in reads {
            let text = try #require(one["text"] as? String)
            try Data(text.utf8).write(to: Self.previous(file))
            #expect(OwnerComputerKey.previousLines(file) == one["lines"] as? [String], "\(one["name"] ?? "")")
        }
        let cases = try #require(all["cases"] as? [[String: Any]])
        #expect(cases.count > 10)
        for one in cases {
            let earlier = try #require(one["earlier"] as? [String]), new = try #require(one["new"] as? String)
            #expect(OwnerComputerKey.shifted(old: one["old"] as? String, new: new, earlier: earlier)
                    == one["after"] as? [String], "\(one["name"] ?? "")")
        }
        let sequences = try #require(all["sequences"] as? [[String: Any]])
        #expect(sequences.count > 5)
        for sequence in sequences {
            var key = try #require(sequence["key"] as? String)
            var lines = try #require(sequence["earlier"] as? [String])
            for step in try #require(sequence["steps"] as? [[String: Any]]) {
                if let to = step["to"] as? String {
                    lines = OwnerComputerKey.shifted(old: key, new: to, earlier: lines)
                    key = to
                } else {
                    // the rule of the app's proof itself (`OwnerMacKey.provenLines`): this program proves no key
                    let proven = try #require(step["proven"] as? String)
                    lines = OwnerMacKey.provenLines(proven: proven, key: key, waits: nil, earlier: lines) ?? lines
                }
                #expect(key == step["key"] as? String, "\(sequence["name"] ?? "")")
                #expect(lines == step["earlier"] as? [String], "\(sequence["name"] ?? "")")
            }
        }
    }

    /// The `.previous` file beside a key file.
    private static func previous(_ file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + ".previous")
    }

    /// The answers of a lookup, one after the other, and how many were asked.
    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var left: [String]
        private(set) var count = 0
        init(_ answers: [String]) { left = answers }
        func next(_ host: String) -> String? {
            lock.withLock {
                count += 1
                return left.count > 1 ? left.removeFirst() : left.first
            }
        }
    }

    /// **A call keeps to the number of its first lookup** (the Door area's read of bind-tools round 13, A1): a hub that
    /// is called by a name is looked up once, and the keys of before that the call goes again with, and the files
    /// where the key that the hub took is kept, are those of that number, also when the name's answer changes during
    /// the call. Bug: a second lookup names another number, and this program sends that number's keys of before to the
    /// hub, or writes the key that the hub took into the files of a hub that never took it.
    @Test func aCallKeepsToTheNumberOfItsFirstLookup() throws {
        let numbered = Self.hub(), other = Self.hub(), home = home, fake = "k" + String(repeating: "e", count: 42)
        let others = "k" + String(repeating: "g", count: 42), older = "k" + String(repeating: "h", count: 42)
        let named = "http://hub-\(UUID().uuidString.lowercased().prefix(8)).tail1234.ts.net:8765"
        let first = try #require(OwnerComputerKey.file(base: numbered.base, number: numbered.host, home: home))
        let second = try #require(OwnerComputerKey.file(base: other.base, number: other.host, home: home))
        try FileManager.default.createDirectory(at: first.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        for (file, key, before) in [(first, fake, Self.key), (second, others, older)] {
            try Data((key + "\n").utf8).write(to: file)
            try Data((before + "\n").utf8).write(to: Self.previous(file))
        }
        asking(numbered, for: Self.key)
        asking(other, for: older)
        let answers = Answers([numbered.host, other.host])
        let client = OwnerHub(base: named, transport: Fixture.transport(), userAgent: "founderizer-cli/test",
                              clientLabel: { "founderizer-cli/1/test" }, lockFile: nil,
                              ownerKey: { OwnerComputerKey.find(base: $0, home: home, lookup: answers.next) },
                              otherKeys: { OwnerComputerKey.others(base: $0, number: $1, home: home) },
                              keepKey: { OwnerComputerKey.promote(base: $0, number: $1, key: $2, home: home) })
        #expect(try client.call("GET", "/ui/state").status == 200)
        #expect(answers.count == 1)
        #expect(numbered.seen.map { $0.header("Authorization") } == ["Bearer " + fake, "Bearer " + Self.key])
        #expect(other.seen.isEmpty)
        #expect(OwnerComputerKey.read(base: numbered.base, home: home, lookup: { _ in nil }) == Self.key)
        #expect(OwnerComputerKey.previous(first) == [fake])
        #expect(OwnerComputerKey.read(base: other.base, home: home, lookup: { _ in nil }) == others)
        #expect(OwnerComputerKey.previous(second) == [older])
    }

    /// **With no key, the key that waits goes, and the hub's yes makes it the key** (`OwnerComputerKey.find`, as
    /// `owner_mcp.py` `owner_key_sent` and `call` do; the Door area's read of bind-tools rounds 12 and 13). Bug: a
    /// claim whose answer was lost leaves this program with no key for its hub until the app runs.
    @Test func aKeyThatWaitsGoesWhenThereIsNoKeyAndTheHubsYesMakesItTheKey() throws {
        let hub = Self.hub(), waits = "k" + String(repeating: "w", count: 42)
        try OwnerMacKey.keepWaiting(waits, hub: try #require(URL(string: hub.base)), home: home)
        asking(hub, for: waits)
        #expect(Fixture.tools(hub, home: home).refused("fleet_overview") == nil)
        #expect(hub.seen.first?.header("Authorization") == "Bearer " + waits)
        let file = try #require(OwnerComputerKey.file(base: hub.base, number: hub.host, home: home))
        #expect(OwnerComputerKey.key(in: file) == waits)
        #expect(!FileManager.default.fileExists(atPath: file.path + ".pending"))
    }

    /// **A promotion waits while another program holds the lock of the writers** (`OwnerComputerKey.promote`, the file
    /// `owner-keys.write.lock`, as the app and `owner_mcp.py` take it; the Door area's read of bind-tools rounds 12
    /// and 13, SHOULD 3). Bug: this program stops taking the lock, and its write of `.previous` meets another
    /// program's at one time, so one of them drops a key of before.
    @Test func aPromotionWaitsForTheLockOfTheWriters() throws {
        let hub = Self.hub(), new = "k" + String(repeating: "n", count: 42), home = home
        let file = try #require(OwnerComputerKey.file(base: hub.base, number: hub.host, home: home))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((Self.key + "\n").utf8).write(to: file)
        let lock = open(home.appendingPathComponent(".founderizer/owner-keys.write.lock").path,
                        O_WRONLY | O_CREAT, 0o600)
        try #require(lock >= 0)
        defer { close(lock) }
        try #require(flock(lock, LOCK_EX) == 0)
        let done = DispatchSemaphore(value: 0), base = hub.base, number = hub.host
        DispatchQueue.global().async {
            OwnerComputerKey.promote(base: base, number: number, key: new, home: home)
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 0.3) == .timedOut)          // it waits for the lock
        #expect(OwnerComputerKey.key(in: file) == Self.key)
        _ = flock(lock, LOCK_UN)
        #expect(done.wait(timeout: .now() + 10) == .success)
        #expect(OwnerComputerKey.key(in: file) == new)
        #expect(OwnerComputerKey.previous(file) == [Self.key])
    }

    /// **The key goes to the number that named its file, and never to the name again**, as in the app
    /// (`OwnerMacKey.signing`): a hub that is called by a name is looked up once, the call with the key goes to that
    /// number, and the same call with no key goes as its address is written.
    @Test func aCallWithTheKeyGoesToTheHubsNumberAndNeverToItsName() throws {
        let numbered = Self.hub(), home = home
        let named = StandInHub(features: Fixture.everyFeature, host: "hub-\(UUID().uuidString.lowercased().prefix(8)).tail1234.ts.net")
        asking(numbered, for: Self.key)
        try keep(Self.key, for: numbered)
        let number = numbered.host
        #expect(OwnerComputerKey.find(base: named.base, home: home, lookup: { _ in number })?.address == number)
        #expect(OwnerComputerKey.find(base: named.base, home: home, lookup: { _ in "100.64.0.99" }) == nil)
        func client() -> OwnerHub {
            OwnerHub(base: named.base, transport: Fixture.transport(), userAgent: "founderizer-cli/test",
                     clientLabel: { "founderizer-cli/1/test" }, lockFile: nil,
                     ownerKey: { OwnerComputerKey.find(base: $0, home: home, lookup: { _ in number }) })
        }
        #expect(try client().call("GET", "/ui/state?db=g1").status == 200)
        #expect(numbered.seen.map { $0.header("Authorization") } == ["Bearer " + Self.key])
        #expect(numbered.seen.first?.path == "/ui/state")
        #expect(numbered.seen.first?.query == "db=g1")
        #expect(named.seen.isEmpty)
        // A hub from before the key refuses the bearer: the call with no key goes as its address is written.
        asking(numbered, for: nil)
        #expect(try client().call("GET", "/ui/state").status == 200)
        #expect(numbered.seen.count == 2)
        #expect(named.seen.map { $0.header("Authorization") } == [nil])
        #expect(OwnerComputerKey.numbered(URL(string: "http://hub.example:8765/ui/x?a=1")!, address: "fd7a:115c:a1e0::1")?.absoluteString
                == "http://[fd7a:115c:a1e0::1]:8765/ui/x?a=1")
    }

    /// **A cloud hub's key is found by its name, and the call keeps that name** (C4-M3), as in the app
    /// (`OwnerMacKey.cloudName`): the hub's TLS is pinned to its fleet's Hub CA under that name, so nothing is looked up
    /// and no number takes its place. A name that ends in two dots has no key. **The call goes only on a transport that
    /// pins the hub** (N1): on any other, neither the key nor a byte leaves this Mac; the program's own transport pins.
    @Test func aCloudHubsKeyIsFoundByItsNameAndTheCallKeepsIt() throws {
        let host = "0123456789abcdef.cloud.example.com", base = "https://\(host)"
        let noLookup: (String) -> String? = { name in
            Issue.record("a cloud hub's name was looked up: \(name)")
            return "203.0.113.7"
        }
        try OwnerMacKey.keep(Self.key, hub: try #require(URL(string: base)), home: home, lookup: noLookup)
        let found = try #require(OwnerComputerKey.find(base: base, home: home, lookup: noLookup))
        #expect(found.key == Self.key && found.address == host)
        let url = try #require(URL(string: base + "/ui/state?db=g1"))
        #expect(OwnerComputerKey.numbered(url, address: found.address) == url)
        #expect(OwnerComputerKey.find(base: "https://\(host)..", home: home, lookup: noLookup) == nil)
        final class Seen: HubTransport, @unchecked Sendable {
            let pinsCloudHubs: Bool
            let lock = NSLock()
            var requests: [URLRequest] = []
            init(pins: Bool) { pinsCloudHubs = pins }
            func send(_ request: URLRequest, transfer: Transfer) throws(TransportFailure)
                -> (status: Int, headers: [String: String], body: Data) {
                lock.withLock { requests.append(request) }
                return (200, ["content-type": "application/json"], Data(#"{"db": "g1"}"#.utf8))
            }
        }
        for pins in [false, true] {
            let transport = Seen(pins: pins)
            let owner = OwnerHub(base: base, transport: transport, userAgent: "test", clientLabel: { "test" }, lockFile: nil,
                                 ownerKey: { [home] in OwnerComputerKey.find(base: $0, home: home, lookup: noLookup) })
            if pins {
                _ = try owner.call("GET", "/ui/state")
                #expect(transport.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer " + Self.key])
                #expect(transport.requests.map { $0.url?.host } == [host])
            } else {
                #expect(throws: OwnerRefusal.self) { _ = try owner.call("GET", "/ui/state") }
                #expect(transport.requests.isEmpty, "no key and no byte on a transport that does not pin a cloud hub")
            }
        }
        #expect(SessionTransport().pinsCloudHubs)
    }

    /// As in the app (`OwnerMacKey.canonical`, `OwnerMacKey.chosen`): one spelling for an address, and one number for
    /// a name with two addresses, in whatever order a resolver gives them.
    @Test func oneAddressHasOneSpellingAndANameWithTwoAddressesHasOneNumber() throws {
        #expect(OwnerComputerKey.canonical("100.64.0.9") == "100.64.0.9")
        #expect(OwnerComputerKey.canonical("FD7A:115C:A1E0:0:0:0:0:1") == "fd7a:115c:a1e0::1")
        #expect(OwnerComputerKey.canonical("hub.example") == nil && OwnerComputerKey.canonical("") == nil)
        #expect(OwnerComputerKey.chosen(["192.0.2.28", "100.64.0.9", "fd7a:115c:a1e0::1"]) == "100.64.0.9")
        #expect(OwnerComputerKey.chosen(["fd7a:115c:a1e0::1", "100.64.0.9", "192.0.2.28"]) == "100.64.0.9")
        #expect(OwnerComputerKey.chosen(["192.0.2.28", "192.0.2.5"]) == "192.0.2.5")
        #expect(OwnerComputerKey.chosen(["192.0.2.5", "192.0.2.28"]) == "192.0.2.5")
        #expect(OwnerComputerKey.chosen(["100.64.0.10", "100.64.0.9"]) == "100.64.0.9")
        #expect(OwnerComputerKey.chosen(["10.0.0.9", "100.64.0.9"]) == "100.64.0.9")       // also where it is not the lowest
        #expect(OwnerComputerKey.chosen(["100.64.0.9", "10.0.0.9"]) == "100.64.0.9")
        #expect(OwnerComputerKey.chosen(["fd7a:115c:a1e0::2", "FD7A:115C:A1E0::1"]) == "fd7a:115c:a1e0::1")
        #expect(OwnerComputerKey.chosen([]) == nil && OwnerComputerKey.chosen(["not an address"]) == nil)
        // The long spelling of an address reads the file of the short one, and its keyed call goes to the short one.
        try OwnerMacKey.keep(Self.key, hub: try #require(URL(string: "http://[fd7a:115c:a1e0::1]:8765")), home: home)
        let found = try #require(OwnerComputerKey.find(base: "http://[fd7a:115c:a1e0:0:0:0:0:1]:8765", home: home))
        #expect(found.key == Self.key && found.address == "fd7a:115c:a1e0::1")
        #expect(OwnerComputerKey.numbered(URL(string: "http://[fd7a:115c:a1e0:0:0:0:0:1]:8765/ui/x")!, address: found.address)?.absoluteString
                == "http://[fd7a:115c:a1e0::1]:8765/ui/x")
    }

    @Test func aFileThatHoldsNoKeyIsNoKey() throws {
        let hub = Self.hub()
        let folder = home.appendingPathComponent(".founderizer/owner-keys", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = try #require(OwnerComputerKey.name(base: hub.base))
        for text in ["", "short", "words that are no key", String(repeating: "a", count: 300)] {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
            #expect(OwnerComputerKey.read(base: hub.base, home: home) == nil)
        }
        try Data((Self.key + "\n").utf8).write(to: folder.appendingPathComponent(name))
        #expect(OwnerComputerKey.read(base: hub.base, home: home) == Self.key)
        #expect(OwnerComputerKey.read(base: "http://other.example.com:8765", home: home, lookup: { _ in nil }) == nil)
    }
}
