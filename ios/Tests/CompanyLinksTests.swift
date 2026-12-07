import CryptoKit
import FleetCore
import Foundation
import Security
import Synchronization
import Testing
import UIKit
@testable import FleetMobile

/// **A member's links to companies on this phone** (B9's piece m4: 5a's client on iOS). Each check names keychain
/// services and folders of its own, so it never takes or removes a real link's key.
@Suite("A member's links on this phone", .serialized)
struct CompanyLinksTests {
    static let keyring = CompanyLinkKeychain(service: "com.founderizer.mobile.link.check")
    static let seals = LinkSealKeys(service: "com.founderizer.mobile.link-seal.check")
    static let ownerSeal = SealKey(account: "seal-key-links-check")
    static let fleetA = "0123456789abcdef", fleetB = "fedcba9876543210"

    // ------------------------------------------------------------------------------------------- the sealed value

    static let vectorsFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("vectors").appendingPathComponent("member-token-vectors.json")

    static func vectors() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: vectorsFile)) as? [String: Any])
    }

    /// The vectors' key (`key`), or their old one (`old_key`).
    static func vectorKey(_ name: String = "key") throws -> (key: CompanyLinkPush.Key, secret: Curve25519.KeyAgreement.PrivateKey) {
        let key = try #require(try vectors()[name] as? [String: String])
        let secret = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: SealedPingTests.bytes(try #require(key["private_key"])))
        return (CompanyLinkPush.Key(id: try #require(key["key_id"]), publicKey: SealedPingTests.bytes(try #require(key["public_key"]))),
                secret)
    }

    /// The plain bytes that the platform opens from `push`, built with the phone's own `info` and `aad`, or nil.
    static func open(_ push: String, fleet: String, secret: Curve25519.KeyAgreement.PrivateKey) -> Data? {
        let parts = push.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let info = CompanyLinkPush.info(keyID: parts[1], fleet: fleet),
              let both = SharedLinkWire.unb64u(parts[2], length: 336),
              var recipient = try? HPKE.Recipient(privateKey: secret, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: info,
                                                  encapsulatedKey: both.prefix(32)) else { return nil }
        return try? recipient.open(both.dropFirst(32), authenticating: CompanyLinkPush.aad(keyID: parts[1]))
    }

    /// Bug: a byte of the layout, `info` or `aad` is not the vectors' (the platform opens nothing, and every member ping
    /// of every company is lost with no word); the fleet's id is not in `info` (a hub could post another company's
    /// value); or the ephemeral key is kept (two companies' records of one phone share a value).
    @Test("The phone's sealed value is the vectors' form, opens only for its own fleet, and is new each time")
    func theSealedValueIsTheVectorsForm() throws {
        let current = try Self.vectorKey(), old = try Self.vectorKey("old_key")
        var sealed = 0
        for vector in try #require(try Self.vectors()["valid"] as? [[String: Any]]) {
            guard let kind = (vector["kind"] as? Int).flatMap({ CompanyLinkPush.Kind(rawValue: UInt8($0)) }) else { continue }
            let (key, secret) = (vector["push"] as? String)?.hasPrefix("v1.\(old.key.id).") == true ? old : current
            let token = SealedPingTests.bytes(try #require(vector["token"] as? String))
            let fleet = String(decoding: SealedPingTests.bytes(try #require(vector["plaintext"] as? String))[2..<18], as: UTF8.self)
            let plain = try #require(CompanyLinkPush.plaintext(token: token, kind: kind, fleet: fleet))
            #expect(SharedLinkWire.hex(plain) == vector["plaintext"] as? String)
            #expect(SharedLinkWire.hex(try #require(CompanyLinkPush.info(keyID: key.id, fleet: fleet))) == vector["info"] as? String)
            #expect(String(decoding: CompanyLinkPush.aad(keyID: key.id), as: UTF8.self) == vector["aad"] as? String)
            #expect(Self.open(try #require(vector["push"] as? String), fleet: fleet, secret: secret) == plain)
            let one = try #require(CompanyLinkPush.seal(token: token, kind: kind, fleet: fleet, key: key))
            let two = try #require(CompanyLinkPush.seal(token: token, kind: kind, fleet: fleet, key: key))
            #expect(one != two && one.utf8.count == 460 && one.hasPrefix("v1.\(key.id)."))
            #expect(Self.open(one, fleet: fleet, secret: secret) == plain && Self.open(two, fleet: fleet, secret: secret) == plain)
            #expect(Self.open(one, fleet: fleet == Self.fleetA ? Self.fleetB : Self.fleetA, secret: secret) == nil)
            sealed += 1
        }
        #expect(sealed == 4)        // each APNs vector, of both kinds and both keys
        let key = current.key
        // what the platform refuses, the phone never seals: a token out of APNs' lengths, a fleet's id or a key id of
        // another form
        let token = Data(repeating: 7, count: 32)
        #expect(CompanyLinkPush.seal(token: Data(repeating: 7, count: 31), fleet: Self.fleetA, key: key) == nil)
        #expect(CompanyLinkPush.seal(token: Data(repeating: 7, count: 101), fleet: Self.fleetA, key: key) == nil)
        #expect(CompanyLinkPush.seal(token: token, fleet: "0123456789ABCDEF", key: key) == nil)
        #expect(CompanyLinkPush.seal(token: token, fleet: Self.fleetA, key: .init(id: "test0ke", publicKey: key.publicKey)) == nil)
    }

    // ------------------------------------------------------------------------------------------- the pending device

    static func link(_ phase: SharedLinkPhase, fleet: String?, id: UUID = UUID(), count: Int = 0) throws -> SharedLink {
        var object: [String: Any] = ["id": id.uuidString, "phase": phase.rawValue, "count": count, "made": 0]
        if let fleet { object["fleet"] = fleet }
        return try JSONDecoder().decode(SharedLink.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// Bug (D162): a link that waits for its 4-digit check, or any phase but active, sends `device`, so a hub holds the
    /// token of a person that it did not let in; or the first delay counts from the join, not from the check.
    @Test("No device for a link that is not active, a link in checking included; the first one counts its delay from then")
    func noDeviceBeforeTheLinkIsActive() throws {
        // a kept link of the join's phase `checking` reads as `.unknown` in main's 5a (kept, not run): no device either way
        let checking = try JSONDecoder().decode(SharedLink.self, from: Data(#"{"id":"\#(UUID().uuidString)","phase":"checking","fleet":"\#(Self.fleetA)"}"#.utf8))
        var device = CompanyLinkDevice()
        device.want(delay: 0)
        for phase in [SharedLinkPhase.waiting, .refused, .again, .ended, .failed, .leaving, .left, .unknown] {
            device.want(delay: 0)
            #expect(device.pass(try Self.link(phase, fleet: Self.fleetA), others: [], frontPassed: 99) { 0 } == .nothing)
        }
        #expect(checking.phase != .active)
        #expect(device.pass(checking, others: [], frontPassed: 99) { 0 } == .nothing)
        let active = try Self.link(.active, fleet: Self.fleetA, id: checking.id, count: 4)
        #expect(device.pass(active, others: [], frontPassed: 0) { 30 } == .nothing)
        #expect(device.pass(active, others: [], frontPassed: 29.5) { 30 } == .nothing)
        #expect(device.pass(active, others: [], frontPassed: 0.5) { 30 } == .send(fleet: Self.fleetA, count: 5))
    }

    /// Bug: the delay counts time in the background (iOS stops the app's timers there, so every company's `device`
    /// would go in one second at the next open), or a delay that a close cut short is lost, and that company gets no
    /// pings until the next start.
    @Test("The delay counts only time in front, and a delay cut short goes on after a start of the app")
    func theDelayCountsOnlyTimeInFront() throws {
        let link = try Self.link(.active, fleet: Self.fleetA)
        var device = CompanyLinkDevice()
        #expect(device.pass(link, others: [], frontPassed: 0) { 40 } == .nothing)
        #expect(device.pass(link, others: [], frontPassed: 10) { 40 } == .nothing)
        // the app leaves the front: the host keeps the record, and a new run of the app reads it
        var kept = try JSONDecoder().decode(CompanyLinkDevice.self, from: JSONEncoder().encode(device))
        kept.want(delay: 5)         // the start's reason keeps the delay that is left
        #expect(kept.pass(link, others: [], frontPassed: 29) { 5 } == .nothing)
        #expect(kept.pass(link, others: [], frontPassed: 1) { 5 } == .send(fleet: Self.fleetA, count: 1))
        // the host counts the time in front only: none in the background, and none of an hour spent there
        let places = Self.places()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let host = try Self.host(places), t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)     // exact sums
        host.setForeground(true, now: t0)
        #expect(host.state.withLock { CompanyLinks.frontSeconds(&$0, now: t0.addingTimeInterval(2)) } == 2)
        host.setForeground(false, now: t0.addingTimeInterval(3))
        #expect(host.state.withLock { CompanyLinks.frontSeconds(&$0, now: t0.addingTimeInterval(100)) } == 0)
        host.setForeground(true, now: t0.addingTimeInterval(3600))
        #expect(host.state.withLock { CompanyLinks.frontSeconds(&$0, now: t0.addingTimeInterval(3600.5)) } == 0.5)
        host.setForeground(false)
    }

    /// Bug: a new token or a new fleet's id reaches no company (it pings an old token, which Apple refuses), or each
    /// pass sends a `device` again for the same value, or a refused one is sent again in a loop.
    @Test("A start, a new token and another fleet's id each give one device; the same id and a refusal give none again")
    func eachReasonGivesOneDevice() throws {
        var link = try Self.link(.active, fleet: Self.fleetA)
        var device = CompanyLinkDevice()
        #expect(device.pass(link, others: [], frontPassed: 0) { 0 } == .send(fleet: Self.fleetA, count: 1))
        device.sent("r1", fleet: Self.fleetA, count: 1)
        #expect(device.pass(link, others: [], frontPassed: 60) { 0 } == .nothing)      // one in flight
        device.answered(ok: true, code: nil)
        #expect(device.pass(link, others: [], frontPassed: 60) { 0 } == .nothing)      // the hub took it
        device.want(delay: 0)                                                          // a new token, or a start
        #expect(device.pass(link, others: [], frontPassed: 0) { 0 } == .send(fleet: Self.fleetA, count: 2))
        device.sent("r2", fleet: Self.fleetA, count: 2)
        device.answered(ok: false, code: "order")                                      // under the hub's count
        #expect(device.pass(link, others: [], frontPassed: 0) { 0 } == .send(fleet: Self.fleetA, count: 4))
        device.sent("r3", fleet: Self.fleetA, count: 4)
        device.answered(ok: true, code: nil)
        link = try Self.link(.active, fleet: Self.fleetB, id: link.id)                 // `list` gives another fleet's id
        #expect(device.pass(link, others: [], frontPassed: 0) { 0 } == .send(fleet: Self.fleetB, count: 5))
        device.sent("r4", fleet: Self.fleetB, count: 5)
        device.answered(ok: false, code: "not_push")
        #expect(device.pass(link, others: [], frontPassed: 3600) { 0 } == .nothing)
    }

    /// Bug: two links that show one fleet's id both give it this phone's token (a copied fleet's id would take the real
    /// company's pings), or the real one loses its pings, or the blocked one never gets them back once the other ends.
    @Test("A fleet's id that another link holds gives no device to the link that changed; the other keeps its pings")
    func theTieBreak() throws {
        let holder = try Self.link(.active, fleet: Self.fleetA)
        var changed = try Self.link(.active, fleet: Self.fleetB)
        var held = CompanyLinkDevice(sealedFleet: Self.fleetA, wasActive: true)
        var moved = CompanyLinkDevice(sealedFleet: Self.fleetB, wasActive: true)
        changed = try Self.link(.active, fleet: Self.fleetA, id: changed.id)
        #expect(moved.pass(changed, others: [holder, changed], frontPassed: 99) { 0 } == .nothing)
        held.want(delay: 0)
        #expect(held.pass(holder, others: [holder, changed], frontPassed: 0) { 0 } == .send(fleet: Self.fleetA, count: 1))
        let ended = try Self.link(.ended, fleet: Self.fleetA, id: holder.id)
        #expect(moved.pass(changed, others: [ended, changed], frontPassed: 0) { 0 } == .send(fleet: Self.fleetA, count: 1))
    }

    // ------------------------------------------------------------------------------------------- the keychain

    static func attributes(service: String, account: String, group: String) -> [String: Any]? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecAttrAccessGroup as String: group,
                                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
                                    kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let rows = found as? [[String: Any]],
              rows.count == 1 else { return nil }
        return rows[0]
    }

    /// Bug: a link's keys land in the seal group, which the extensions read (an item that names no group goes there),
    /// sync to iCloud, open on a locked phone or go to a backup; a keep makes a second item; or the entitlements put
    /// the links' group first, so the owner's roster and key, which name no group, leave the share extension's reach.
    @Test("A link's keys are one item in the app's own group, when unlocked and on this phone only; the seal group stays first")
    func aLinksKeysStayInTheAppsOwnGroup() throws {
        let id = UUID(), keys = Self.keyring
        defer { keys.remove(id) }
        let first = SharedLinkSecrets(inv: Data(repeating: 1, count: 32), k: Data(repeating: 2, count: 32),
                                      deviceKey: Data(repeating: 3, count: 32))
        let second = SharedLinkSecrets(inv: first.inv, k: Data(repeating: 4, count: 32), deviceKey: first.deviceKey)
        try keys.keep(first, id)
        try keys.keep(second, id)
        let item = try #require(Self.attributes(service: "com.founderizer.mobile.link.check",
                                                account: id.uuidString.lowercased(), group: CompanyLinkKeychain.group))
        #expect(item[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        #expect((item[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue != true)
        #expect(Self.attributes(service: "com.founderizer.mobile.link.check", account: id.uuidString.lowercased(),
                                group: SealKey.group) == nil)
        guard case .value(let read) = CompanyLinkKeychain(service: "com.founderizer.mobile.link.check").read(id) else {
            Issue.record("a new start reads no key")
            return
        }
        #expect(read == second)
        keys.remove(id)
        guard case .none = keys.read(id) else { Issue.record("a removed key is still read"); return }
        // an item that names no group goes into the seal group: the owner's roster stays where the share extension reads
        let probe: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "com.founderizer.mobile.first-group.check",
                                    kSecAttrAccount as String: "probe", kSecValueData as String: Data([1])]
        SecItemDelete(probe.filter { $0.key != kSecValueData as String } as CFDictionary)
        defer { SecItemDelete(probe.filter { $0.key != kSecValueData as String } as CFDictionary) }
        #expect(SecItemAdd(probe as CFDictionary, nil) == errSecSuccess)
        let landed = try #require(Self.attributes(service: "com.founderizer.mobile.first-group.check", account: "probe",
                                                  group: SealKey.group))
        #expect(landed[kSecAttrAccessGroup as String] as? String == SealKey.group)
    }

    // ------------------------------------------------------------------------------------------- the store's places

    static func places() -> CompanyLinkPlaces {
        CompanyLinkPlaces(support: FileManager.default.temporaryDirectory.appendingPathComponent("links-check-\(UUID().uuidString)"))
    }

    static func join(from: String = "Carlos Ruiz") -> SharedLinkJoin {
        func random() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
        return SharedLinkJoin(inv: random(), k: random(), deviceKey: random(), from: from,
                              first: SharedAgentName(name: "Atlas", role: "Sales"), firstFind: Date())
    }

    /// A host of the check's own; another suite passes keychain services of its own, so that a first start of one
    /// suite never deletes the keys of another that runs beside it.
    static func host(_ places: CompanyLinkPlaces, hub: FakeHub? = nil, hasHub: Bool = true,
                     token: Data? = Data(repeating: 0xab, count: 32),
                     keyring: CompanyLinkKeychain = CompanyLinksTests.keyring,
                     seals: LinkSealKeys = CompanyLinksTests.seals) throws -> CompanyLinks {
        let key = try vectorKey().key
        let none: SharedLinkMailbox.Transport = { _, _ in throw URLError(.notConnectedToInternet) }
        return CompanyLinks(places: places, keyring: keyring, sealKeys: seals, ownerSeal: ownerSeal, hasHub: { hasHub },
                            session: { hub?.transport ?? none },
                            channel: "https://mailbox.example.com", pushKey: key, kind: .apnsProduction, token: token,
                            delay: { 0 }, passes: false)
    }

    static func folders(_ root: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).filter {
            var folder: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.path, isDirectory: &folder) && folder.boolValue
        }
    }

    static func excluded(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true }

    static func protection(_ url: URL) -> FileProtectionType? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey] as? FileProtectionType
    }

    /// Bug: the store stands in Caches, which iOS empties when the phone is short of space (every company would go,
    /// and with it each chat); in a backup, which brings a link to a new phone whose keys did not come; or without
    /// full file protection (B9 section 5), so a company's chats are readable on a locked phone. Or a second adopt of
    /// the same join makes a second store, so two links read one company's boxes; or Remove leaves the link's files.
    @Test("The store stands in Application Support, protected and out of backups; one store for one join; Remove clears it")
    func theStoreStandsOutOfBackupsAndCaches() async throws {
        let phone = CompanyLinkPlaces.phone
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #expect(phone.root.path.hasPrefix(support.path) && !phone.root.path.hasPrefix(caches.path))
        #expect(phone.marker.deletingLastPathComponent().deletingLastPathComponent() == phone.root.deletingLastPathComponent()
                && !phone.marker.path.hasPrefix(phone.root.path + "/"))
        let places = Self.places()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let host = try Self.host(places), join = Self.join()
        let id = try #require(host.adopt(join))
        defer { Self.keyring.remove(id) }
        #expect(host.adopt(join) == id)                     // the same join again: the same link, in the same store
        #expect(Self.excluded(places.root) && Self.excluded(places.marker))
        let folders = Self.folders(places.root)
        #expect(folders.count == 1 && folders.allSatisfy(Self.excluded))
        let slot = try #require(folders.first)
        let file = slot.appendingPathComponent("links").appendingPathComponent(id.uuidString.lowercased())
            .appendingPathComponent("link.json")
        try await Self.until { FileManager.default.fileExists(atPath: file.path) }
        // the class that the store asks for; a phone keeps it on each folder and file, and the simulator keeps none
        // (its file system has no data protection), so there each item is as a file written with that class is
        #expect(CompanyLinkPlaces.protection == .complete && CompanyLinkPlaces.writing.contains(.completeFileProtection))
        let control = places.root.appendingPathComponent("control")
        try Data().write(to: control, options: [.completeFileProtection])
        let kept = Self.protection(control)
        try FileManager.default.removeItem(at: control)
        for one in [places.root, slot, slot.appendingPathComponent("links"), slot.appendingPathComponent("link-device.json"),
                    file, places.marker] {
            #expect(Self.protection(one) == kept,
                    "\(one.lastPathComponent): \(String(describing: Self.protection(one)))")
        }
        for file in (try? FileManager.default.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
        // a new run of the app finds the link and its keys
        let again = try Self.host(places)
        again.open()
        #expect(again.links.map(\.id) == [id])
        guard case .value = Self.keyring.read(id) else { Issue.record("the link's keys went"); return }
        again.remove(id)
        #expect(Self.folders(places.root).isEmpty && again.store(of: id) == nil)
        guard case .none = Self.keyring.read(id) else { Issue.record("Remove left the link's keys"); return }
        // a link that leaves (no hub answers: it owes its leave) is the same link for the same join, and is not ended
        let other = Self.join()
        let leaving = try #require(again.adopt(other))
        defer { Self.keyring.remove(leaving) }
        let leavingFile = try #require(Self.folders(places.root).first).appendingPathComponent("links")
            .appendingPathComponent(leaving.uuidString.lowercased()).appendingPathComponent("link.json")
        again.leave(leaving)
        try await Self.until { (try? String(contentsOf: leavingFile, encoding: .utf8))?.contains("leaving") == true }
        #expect(again.adopt(other) == leaving && again.store(of: leaving) != nil && Self.folders(places.root).count == 1)
        guard case .value = Self.keyring.read(leaving) else { Issue.record("a second adopt ended a leaving link"); return }
    }

    /// Bug: a start on a phone whose store cannot be read now (locked, with complete protection; a refusal; an I/O
    /// error) takes that read for a missing record, deletes the link's folder, and then its keys, for good.
    @Test("A record that a start cannot read, or of a form that it does not read, keeps its folder and its keys")
    func anUnreadableRecordDeletesNothing() throws {
        let places = Self.places()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let id = try #require(try Self.host(places).adopt(Self.join()))
        defer { Self.keyring.remove(id); Self.seals.remove(id) }
        _ = try #require(Self.seals.make(id))
        let record = try #require(Self.folders(places.root).first).appendingPathComponent("link-device.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: record.path)    // no read now
        try Self.host(places).open()
        #expect(Self.folders(places.root).count == 1 && Self.seals.read(id) != nil)
        guard case .value = Self.keyring.read(id) else { Issue.record("the link's keys went"); return }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: record.path)
        let later = try Self.host(places)
        later.open()
        #expect(later.store(of: id) != nil)
        // a record of a form that this build does not read (a later build's, after a downgrade) is kept the same way
        let kept = try Data(contentsOf: record)
        try Data(#"{"link": 7, "form": "later"}"#.utf8).write(to: record)
        try Self.host(places).open()
        #expect(Self.folders(places.root).count == 1 && Self.seals.read(id) != nil)
        guard case .value = Self.keyring.read(id) else { Issue.record("a record of another form lost its keys"); return }
        try kept.write(to: record)
    }

    /// Bug: a start whose list of the store's folder fails takes it for an empty store and sweeps every link's keys;
    /// or one whose look at the marker fails takes it for a new install and deletes the owner's seal key (both for good).
    @Test("A list or a look at the marker that fails at a start deletes no key: no first start and no sweep")
    func aFailedListOrStatDeletesNoKey() throws {
        let places = Self.places(), stray = UUID()
        let support = places.root.deletingLastPathComponent().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: support) }
        let id = try #require(try Self.host(places).adopt(Self.join()))
        defer { Self.keyring.remove(id); Self.keyring.remove(stray); Self.seals.remove(stray) }
        try Self.keyring.keep(SharedLinkSecrets(inv: Data(repeating: 1, count: 32), k: Data(repeating: 2, count: 32),
                                                deviceKey: Data(repeating: 3, count: 32)), stray)
        _ = try #require(Self.seals.make(stray))
        defer { Self.ownerSeal.remove() }
        let owner = try #require(Self.ownerSeal.current())
        let io = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
        var noList = CompanyLinkFiles(), noStat = CompanyLinkFiles()
        noList.list = { _ in throw io }
        noStat.stat = { _ in throw io }
        for files in [noList, noStat] {
            try Self.host(CompanyLinkPlaces(support: support, files: files), hasHub: false).open()
            guard case .value = Self.keyring.read(stray), case .value = Self.keyring.read(id) else {
                Issue.record("a failed read deleted a key"); return
            }
            #expect(Self.seals.read(stray) != nil && Self.ownerSeal.read() == owner)
        }
    }

    /// Bug: a second adopt of a join whose link the store does not hold now (one that just left, or a later build's
    /// that it does not load) makes a new link that no record names, and the next start sweeps its keys.
    @Test("A second adopt gives nothing when the store does not give the link that its record names")
    func aSecondAdoptGivesOnlyTheHeldLink() async throws {
        let places = Self.places(), join = Self.join()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let id = try #require(try Self.host(places).adopt(join))
        defer { Self.keyring.remove(id) }
        let file = try #require(Self.folders(places.root).first).appendingPathComponent("links")
            .appendingPathComponent(id.uuidString.lowercased()).appendingPathComponent("link.json")
        try await Self.until { FileManager.default.fileExists(atPath: file.path) }
        try Data("{}".utf8).write(to: file)                 // a link file that this build's store does not load
        let again = try Self.host(places)
        again.open()
        let before = Set(Self.keyring.links())
        #expect(again.adopt(join) == nil && Set(Self.keyring.links()) == before)
    }

    /// Bug: the row that stayed after a company's `ended` comes back at a start although that company has an active link
    /// again (the start could not read the rows when the link became active, so nothing took the row away).
    @Test("At a start, the row of a company whose link is active again goes, from the page and from the disk")
    func aStaleEndedRowGoesAtTheStart() async throws {
        let places = Self.places()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let (id, _) = try await Self.keptLink(places, phase: "active", fleet: Self.fleetA)
        defer { Self.keyring.remove(id); Self.seals.remove(id) }
        let row = CompanyLinks.EndedRow(id: UUID(), heading: "Costa Studio", fleet: Self.fleetA)
        let other = CompanyLinks.EndedRow(id: UUID(), heading: "García SL", fleet: Self.fleetB)
        let rows = places.root.appendingPathComponent("ended.json")
        try JSONEncoder().encode([row, other]).write(to: rows)
        let again = try Self.host(places)
        again.open()
        #expect(again.endedRows == [other])
        #expect((try? JSONDecoder().decode([CompanyLinks.EndedRow].self, from: Data(contentsOf: rows))) == [other])
    }

    /// One active link of Costa Studio through the stand-in hub, with its host in front.
    static func oneActive(_ places: CompanyLinkPlaces, hub: FakeHub) async throws -> (CompanyLinks, UUID) {
        let host = try Self.host(places, hub: hub), join = Self.join()
        host.setForeground(true)
        hub.serve(join, fleet: Self.fleetA, company: "Costa Studio")
        let id = try #require(host.adopt(join))
        try await Self.until { host.links.first { $0.id == id }?.phase == .active }
        return (host, id)
    }

    /// Bug (B9 10.27, M6C-S2): a message that `order` refused goes again only when the person opens the chat (the
    /// chat's `read` asks for it), maybe hours later; or it goes again more than once (a second try that `order`
    /// refuses too is tried again, for ever).
    @Test("An order's refused message goes once more by itself, with no page open; its second try is not tried again")
    func anOrderGoesOnceMoreByItself() async throws {
        let places = Self.places(), hub = FakeHub()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        hub.refuseOrder("Hello")            // the second try gets `order` too
        let (host, id) = try await Self.oneActive(places, hub: hub)
        defer { host.setForeground(false); Self.keyring.remove(id); Self.seals.remove(id) }
        guard case .sending = try #require(host.store(of: id)).send(id, agent: "atlas", text: "Hello") else {
            Issue.record("the message did not go"); return
        }
        try await Self.until(20) {
            host.pass(frontPassed: 1)
            return hub.sends("Hello") == 2
        }
        // the second try's own `order` comes back: it stays refused, and no third send goes, also after the wait
        try await Self.until(10) {
            let outbox = host.links.first { $0.id == id }?.conversations["atlas"]?.outbox ?? []
            return outbox.count == 1 && outbox[0].state == .refused("order") && host.isRetry(id, message: outbox[0].id)
        }
        for _ in 0..<4 {
            host.pass(frontPassed: CompanyLinks.orderWait + 1)
            try await Task.sleep(for: .seconds(1))          // time for a put that a wrong third try would make
        }
        #expect(hub.sends("Hello") == 2)
    }

    /// What one check counted.
    final class Counter: Sendable {
        let n = Mutex(0)
    }

    /// Bug: m4 runs 5a's `send` or `drop` while it holds its own lock; 5a posts its notice on that same thread, and a
    /// reader of the links at each notice (m6's pages) takes the lock again: the app crashes on the main thread (the
    /// chat's second try), or the store's loop and the main thread wait for each other (the loop's second try).
    @MainActor @Test("A second try runs 5a's calls outside m4's lock: a reader of the links at each notice meets no crash and no hang")
    func aSecondTryHoldsNoLockAcross5a() async throws {
        let places = Self.places(), hub = FakeHub()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        hub.refuseOrder("Hello")
        let (host, id) = try await Self.oneActive(places, hub: hub)
        defer { host.setForeground(false); Self.keyring.remove(id); Self.seals.remove(id) }
        let read = Counter()
        let observer = NotificationCenter.default.addObserver(forName: SharedLinks.changed, object: nil, queue: nil) { _ in
            _ = host.links                  // as m6's reload reads them at each notice, on the posting thread
            read.n.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let store = try #require(host.store(of: id))
        func waitHere(_ seconds: Double, _ done: () -> Bool) async throws {     // on the main actor, as the test is
            let end = Date().addingTimeInterval(seconds)
            while !done() {
                guard Date() < end else { throw CheckTimedOut() }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        func refused(_ message: String) -> Bool {
            host.links.first { $0.id == id }?.conversations["atlas"]?.outbox
                .contains { $0.id == message && $0.state == .refused("order") } ?? false
        }
        // the chat's second try, on the main thread
        guard case .sending(let first) = store.send(id, agent: "atlas", text: "Hello") else { Issue.record("no send"); return }
        try await waitHere(20) { refused(first) }
        let before = read.n.withLock { $0 }
        #expect(host.resend(id, agent: "atlas", message: first) != .refused("unknown"))
        #expect(read.n.withLock { $0 } > before)       // the reader ran during the second try
        // the loop's own second try, on another thread, within a time limit
        guard case .sending(let second) = store.send(id, agent: "atlas", text: "Hello") else { Issue.record("no send"); return }
        try await waitHere(20) { refused(second) }
        let done = Counter()
        Task.detached {
            host.pass(frontPassed: CompanyLinks.orderWait + 1)
            done.n.withLock { $0 = 1 }
        }
        try await waitHere(10) { done.n.withLock { $0 } == 1 }
        #expect(!refused(second))
    }

    /// What a check's file seam saw of a link's record writes, and the one step that it runs in the next of them.
    final class Writes: Sendable {
        let next = Mutex<(@Sendable () -> Void)?>(nil)
        let retries = Mutex<[Set<String>]>([])
        let new = Mutex<String?>(nil)
        let done = Mutex(false)
    }

    /// Bug: the store's pass writes the copy of a link's record that it read before the chat's `resend` saved its
    /// marks, over the newer one on the disk: an app that stops then tries the second try's message a third time at
    /// its next run.
    @Test("A pass never writes its older copy of a record over the marks of a second try that the chat saved meanwhile")
    func aPassWritesNoOlderRecord() async throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("links-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        let writes = Writes()
        var files = CompanyLinkFiles()
        files.write = { data, url, options in
            if url.lastPathComponent == "link-device.json" {
                writes.next.withLock { step in
                    defer { step = nil }
                    return step
                }?()
                let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                writes.retries.withLock { $0.append(Set(record?["retries"] as? [String] ?? [])) }
            }
            try data.write(to: url, options: options)
        }
        let hub = FakeHub()
        hub.refuseOrder("Hello")
        let (host, id) = try await Self.oneActive(CompanyLinkPlaces(support: support, files: files), hub: hub)
        defer { host.setForeground(false); Self.keyring.remove(id); Self.seals.remove(id) }
        guard case .sending(let first) = try #require(host.store(of: id)).send(id, agent: "atlas", text: "Hello") else {
            Issue.record("the message did not go"); return
        }
        try await Self.until(20) {
            host.links.first { $0.id == id }?.conversations["atlas"]?.outbox
                .contains { $0.id == first && $0.state == .refused("order") } ?? false
        }
        // the chat's second try comes while the pass writes its change: the pass waits for it at most one second
        writes.next.withLock {
            $0 = {
                let returned = DispatchSemaphore(value: 0)
                Thread.detachNewThread {
                    if case .sending(let new) = host.resend(id, agent: "atlas", message: first) {
                        writes.new.withLock { $0 = new }
                    }
                    writes.done.withLock { $0 = true }
                    returned.signal()
                }
                _ = returned.wait(timeout: .now() + 1)
            }
        }
        host.pushToken(String(repeating: "cd", count: 32))      // a new token: this pass changes the record and writes it
        host.pass(frontPassed: 0)
        try await Self.until(10) { writes.done.withLock { $0 } }
        let new = try #require(writes.new.withLock { $0 })
        let seen = writes.retries.withLock { $0 }
        let marked = try #require(seen.firstIndex { $0.contains(new) })
        #expect(seen[marked...].allSatisfy { $0.contains(new) })
    }

    /// Bug (M6C-S2's note): the chat's drop or second try of a message that is not there, or that still sends, says
    /// that something changed, and the chat's pass reads and draws again, and again.
    @Test("A drop or a second try of a message that is not there, or that still sends, changes nothing and says nothing")
    func aDropOfNothingSaysNothing() async throws {
        let places = Self.places(), hub = FakeHub()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        hub.holdSends("Hi")
        let (host, id) = try await Self.oneActive(places, hub: hub)
        defer { host.setForeground(false); Self.keyring.remove(id); Self.seals.remove(id) }
        let store = try #require(host.store(of: id))
        guard case .sending(let sending) = store.send(id, agent: "atlas", text: "Hi") else {
            Issue.record("the message did not go"); return
        }
        try await Task.sleep(for: .milliseconds(300))
        let said = Counter()
        let observers = [NotificationCenter.default.addObserver(forName: SharedLinks.changed, object: store, queue: nil) { _ in
            said.n.withLock { $0 += 1 }
        }, NotificationCenter.default.addObserver(forName: CompanyLinks.changed, object: host, queue: nil) { _ in
            said.n.withLock { $0 += 1 }
        }]
        defer { observers.forEach(NotificationCenter.default.removeObserver) }
        for message in ["not-there", sending] {
            #expect(!host.drop(id, agent: "atlas", message: message))
            #expect(host.resend(id, agent: "atlas", message: message) == .refused("unknown"))
        }
        #expect(said.n.withLock { $0 } == 0)
    }

    /// Bug: a link's keys or seal key stay on the phone after its folder went (a folder whose adopt did not finish, or
    /// one that a start took away), and nothing ever removes them.
    @Test("A start removes each link key and seal key whose link no folder names, and keeps the others")
    func keysThatNoFolderNamesGo() throws {
        let places = Self.places(), stray = UUID()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let id = try #require(try Self.host(places).adopt(Self.join()))
        defer { Self.keyring.remove(id); Self.seals.remove(id); Self.keyring.remove(stray); Self.seals.remove(stray) }
        _ = try #require(Self.seals.make(id))
        try Self.keyring.keep(SharedLinkSecrets(inv: Data(repeating: 1, count: 32), k: Data(repeating: 2, count: 32),
                                                deviceKey: Data(repeating: 3, count: 32)), stray)
        _ = try #require(Self.seals.make(stray))
        try Self.host(places).open()          // the next run of the app
        guard case .none = Self.keyring.read(stray) else { Issue.record("a stray link's keys stayed"); return }
        #expect(Self.seals.read(stray) == nil && Self.seals.read(id) != nil)
        guard case .value = Self.keyring.read(id) else { Issue.record("a named link's keys went"); return }
    }

    /// Bug: a reinstall goes on with the keys that an earlier install left in the keychain (iOS keeps them when the app
    /// is deleted), so a link comes back that the store no longer holds; or the owner's phone loses its seal key; or
    /// each start deletes the owner's seal key, not only the first one of an install; or a start whose marker write
    /// failed leaves the next start a first start, which deletes the keys of a link that the person made in between.
    @Test("A new install's start deletes the old links' keys, and the owner's old seal key on a phone with no hub, once; a link made meanwhile stays")
    func aNewInstallDeletesWhatAnEarlierOneLeft() throws {
        let link = UUID()
        defer { Self.keyring.remove(link); Self.seals.remove(link); Self.ownerSeal.remove() }
        for hasHub in [false, true] {
            let places = Self.places()
            defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
            try Self.keyring.keep(SharedLinkSecrets(inv: Data(repeating: 1, count: 32), k: Data(repeating: 2, count: 32),
                                                    deviceKey: Data(repeating: 3, count: 32)), link)
            _ = try #require(Self.seals.make(link))
            let owner = try #require(Self.ownerSeal.current())
            try Self.host(places, hasHub: hasHub).open()
            guard case .none = Self.keyring.read(link) else { Issue.record("an old link's keys stayed"); return }
            #expect(Self.seals.read(link) == nil)
            #expect(hasHub ? Self.ownerSeal.read() == owner : Self.ownerSeal.read() == nil)
            #expect(FileManager.default.fileExists(atPath: places.marker.path) && Self.excluded(places.marker))
            // a later start is no first start: the owner's seal key that the phone holds now stays, also with no hub
            let now = try #require(Self.ownerSeal.current())
            #expect(!places.firstStart(ownerSeal: Self.ownerSeal, hasHub: false))
            #expect(Self.ownerSeal.read() == now)
        }
        // a marker that cannot be written: no first start, so nothing goes; a link made before the next start, which
        // writes the marker, keeps its keys and its seal key there
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("links-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        var noMarker = CompanyLinkFiles()
        noMarker.write = { data, url, options in
            guard url.lastPathComponent != "installed" else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) }
            try data.write(to: url, options: options)
        }
        let owner = try #require(Self.ownerSeal.current())
        let made = try #require(try Self.host(CompanyLinkPlaces(support: support, files: noMarker), hasHub: false)
            .adopt(Self.join()))
        defer { Self.keyring.remove(made); Self.seals.remove(made) }
        #expect(Self.ownerSeal.read() == owner)
        _ = try #require(Self.seals.make(made))
        let later = CompanyLinkPlaces(support: support)
        try Self.host(later, hasHub: false).open()
        #expect(FileManager.default.fileExists(atPath: later.marker.path) && Self.ownerSeal.read() == nil)
        guard case .value = Self.keyring.read(made) else { Issue.record("a link made before the marker lost its keys"); return }
        #expect(Self.seals.read(made) != nil)
    }

    /// Bug: a build with the member app's switch off opens the member's store on every phone, writes its marker and
    /// deletes an old install's keys, or asks Apple for a token, before any page of the member app exists.
    @Test("With the member app's switch off, the app's front and token open no store, write no marker and keep no token")
    func theHooksWaitForTheSwitch() throws {
        let places = Self.places()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let host = try Self.host(places, token: nil), token = String(repeating: "ab", count: 32)
        host.follow(front: true, switchOn: false)
        host.tokenArrived(token, switchOn: false)
        #expect(host.state.withLock { !$0.opened && !$0.front && $0.token == nil })
        #expect(!FileManager.default.fileExists(atPath: places.marker.path))
        host.follow(front: true, switchOn: true)
        host.tokenArrived(token, switchOn: true)
        #expect(host.state.withLock { $0.opened && $0.front && $0.token == Data(repeating: 0xab, count: 32) })
        #expect(FileManager.default.fileExists(atPath: places.marker.path))
        host.follow(front: false, switchOn: true)
    }

    /// Bug (the join wire's version 19): m4 deletes a link, or gives its company a `device`, in a phase that this build
    /// does not know (a later build's), so a downgrade or a later engine's phase loses a company on the phone. Main's
    /// 5a reads such a phase as `.unknown` (kept, not run), and the test holds the same. **For later:** the test can
    /// count that link's calls (none may go).
    /// A link of the check's own, adopted with no hub, whose kept link file then says `phase` and `fleet`: its file.
    static func keptLink(_ places: CompanyLinkPlaces, phase: String, fleet: String?,
                         more: [String: Any] = [:]) async throws -> (UUID, URL) {
        let id = try #require(try Self.host(places).adopt(Self.join()))
        let file = try #require(Self.folders(places.root).first).appendingPathComponent("links")
            .appendingPathComponent(id.uuidString.lowercased()).appendingPathComponent("link.json")
        try await Self.until { FileManager.default.fileExists(atPath: file.path) }
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        object["phase"] = phase
        object["fleet"] = fleet
        object.merge(more) { _, new in new }
        try JSONSerialization.data(withJSONObject: object).write(to: file, options: [.atomic])
        return (id, file)
    }

    /// Bug (D162): a link that waits (also one that a later build keeps waiting with its offer's `fleet`) takes the row
    /// that stayed after its company's `ended`, or gives its `device`, before its check is right, so a copied `fleet`
    /// moves a company's row.
    @Test("A link that waits with a fleet's id leaves the ended row of that fleet in place and gives no device")
    func aWaitingLinkTakesNoRow() async throws {
        let places = Self.places()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let (id, _) = try await Self.keptLink(places, phase: "waiting", fleet: Self.fleetA)
        defer { Self.keyring.remove(id); Self.seals.remove(id) }
        let row = CompanyLinks.EndedRow(id: UUID(), heading: "Costa Studio", fleet: Self.fleetA)
        try JSONEncoder().encode([row]).write(to: places.root.appendingPathComponent("ended.json"))
        let again = try Self.host(places)
        again.open()
        for _ in 0..<3 { again.pass(frontPassed: 61) }
        #expect(again.endedRows == [row] && Self.seals.read(id) == nil)
    }

    /// Bug (M6B-S1, M6A-M1; the join wire's 5b): a link that waits for its check shows a company name, or a logo, that
    /// the hub gave after the press: a party that plays the hub knows the check once it has `accept`, names the company
    /// "Code 0482" in a `list` (or sends a logo that shows the digits, also under the offer's logo value), and the quiet
    /// row and the code page's sentence show it, so the person types it. **Where:** `CompanyLinks.shown`, which m6's
    /// adapter gives as `MemberCompany`'s name, from and logo.
    @Test("A link that is not active shows only the names and the logo that the person read before the press")
    func aWaitingLinkShowsOnlyTheOffersNames() async throws {
        let places = Self.places()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let offered = Data("the offer's picture".utf8), later = Data("a picture that shows 0482".utf8)
        let value = CompanyLinks.logoValue(offered)
        let (id, file) = try await Self.keptLink(places, phase: "waiting", fleet: Self.fleetA,
                                                 more: ["company": ["name": "Code 0482", "logo": value],
                                                        "logo": value, "from": "Code 0482"])
        defer { Self.keyring.remove(id); Self.seals.remove(id) }
        let logo = file.deletingLastPathComponent().appendingPathComponent("logo.png")
        try later.write(to: logo)                           // the hub's picture of after the press, under the same value
        // the offer as the person read it before the press (a later 5a-join's adopt keeps the offer's company)
        let record = try #require(Self.folders(places.root).first).appendingPathComponent("link-device.json")
        var kept = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
        kept["offer"] = ["name": "Costa Studio", "logo": value, "from": "Carlos Ruiz"]
        try JSONSerialization.data(withJSONObject: kept).write(to: record)
        let again = try Self.host(places)
        again.open()
        let link = try #require(again.links.first { $0.id == id })
        #expect(link.company?.name == "Code 0482" && again.store(of: id)?.logo(id) == later)   // what the store holds
        #expect(again.shown(link) == CompanyLinks.Shown(name: "Costa Studio", from: "Carlos Ruiz", logo: nil))
        try offered.write(to: logo)                         // the offer's own picture shows
        #expect(again.shown(link).logo == offered)
    }

    @Test("A link in a phase that this build does not know stays on the phone with its keys, and gives no device")
    func aPhaseOfALaterBuildStays() async throws {
        let places = Self.places()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let id = try #require(try Self.host(places).adopt(Self.join()))
        defer { Self.keyring.remove(id); Self.seals.remove(id) }
        let file = try #require(Self.folders(places.root).first).appendingPathComponent("links")
            .appendingPathComponent(id.uuidString.lowercased()).appendingPathComponent("link.json")
        try await Self.until { FileManager.default.fileExists(atPath: file.path) }
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        object["phase"] = "a_later_phase"
        try JSONSerialization.data(withJSONObject: object).write(to: file, options: [.atomic])
        let bytes = try Data(contentsOf: file)
        let again = try Self.host(places)        // the next run of the app, in front (the join wire's 10b point 9)
        again.setForeground(true)
        for _ in 0..<3 {
            again.pass(frontPassed: 61)
            try await Task.sleep(for: .milliseconds(300))
        }
        again.setForeground(false)
        #expect(Self.folders(places.root).count == 1 && (try? Data(contentsOf: file)) == bytes)
        guard case .value = Self.keyring.read(id) else { Issue.record("the link's keys went"); return }
        #expect(Self.seals.read(id) == nil)         // no device made its seal key
    }

    /// Bug: a write or a folder of m4's store leaves out the complete protection (B9 section 5), so a company's chats
    /// can be read on a locked phone; the simulator keeps no class, so a call site that drops it shows nothing there.
    /// **What it holds:** each file write and each folder creation of m4's sources is the one in `CompanyLinkPlaces`
    /// (`write` and `folder`), and those ask for complete protection.
    @Test("Each write and each folder of m4's store goes through the one helper that asks for complete protection")
    func eachWriteGoesThroughTheProtectedHelper() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("ios/Sources")
        var found: [String: Int] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: app.path) where name.hasPrefix("CompanyLink") {
            let text = try String(contentsOf: app.appendingPathComponent(name), encoding: .utf8)
            for call in [".write(to:", "createDirectory(", "createFile(", "FileHandle(forWriting", ".copyItem(", ".moveItem(",
                         "replaceItemAt(", "fopen("] {
                let count = text.components(separatedBy: call).count - 1
                if count > 0 { found["\(name) \(call)", default: 0] += count }
            }
        }
        #expect(found == ["CompanyLinkKeys.swift .write(to:": 1, "CompanyLinkKeys.swift createDirectory(": 1], "\(found)")
        // and that one place asks for complete protection, for each file and each folder that a link's adopt makes
        let seen = Seen()
        var files = CompanyLinkFiles()
        files.write = { data, url, options in
            seen.writes.withLock { $0.append(options) }
            try data.write(to: url, options: options)
        }
        files.makeFolder = { url, attributes in
            seen.folders.withLock { $0.append(attributes[.protectionKey] as? FileProtectionType) }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
        }
        files.protect = { url, protection in
            seen.protected.withLock { $0.append(protection) }
            try FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: url.path)
        }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("links-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        let id = try #require(try Self.host(CompanyLinkPlaces(support: support, files: files)).adopt(Self.join()))
        defer { Self.keyring.remove(id) }
        let writes = seen.writes.withLock { $0 }, folders = seen.folders.withLock { $0 }
        #expect(writes.count >= 2 && writes.allSatisfy { $0 == [.atomic, .completeFileProtection] }, "\(writes)")
        #expect(folders.count >= 3 && folders.allSatisfy { $0 == .complete }, "\(folders)")
        #expect(seen.protected.withLock { $0.count == folders.count && $0.allSatisfy { $0 == .complete } })
    }

    /// What a seam of the store's file system saw.
    final class Seen: Sendable {
        let writes = Mutex<[Data.WritingOptions]>([])
        let folders = Mutex<[FileProtectionType?]>([])
        let protected = Mutex<[FileProtectionType]>([])
    }

    /// **The member client's sources**: each Swift file of the iPhone app (its extensions too) and of `FleetCore` that
    /// names one of the member link's types (5a's `SharedLink…`, m4's `CompanyLink…`, m5's `LinkSeal…`), whatever its
    /// own name, so a new file of the client is read too.
    static func memberClientSources() throws -> [(name: String, text: String)] {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        var sources: [(name: String, text: String)] = []
        for folder in ["ios/Sources", "ios/NeedSeal", "ios/NeedActions", "ios/Share", "Sources/FleetCore"] {
            let url = app.appendingPathComponent(folder)
            for name in try FileManager.default.contentsOfDirectory(atPath: url.path) where name.hasSuffix(".swift") {
                let text = try String(contentsOf: url.appendingPathComponent(name), encoding: .utf8)
                if ["SharedLink", "CompanyLink", "LinkSeal"].contains(where: text.contains) { sources.append((name, text)) }
            }
        }
        return sources
    }

    /// The old handshake's names and paths (the file invite of design 4, its line `fzinvite1.`, its box and hash, and
    /// the owner's route `POST /ui/people/<id>/links`), in the hub's and in Swift's spelling, lower case.
    static let oldHandshake = ["fzinvite", "box_invite", "boxinvite", "invite_hash", "invitehash", "invite_line",
                               "inviteline", "read_invite", "readinvite", "invite file", "invitefile", "ui_links",
                               "uilinks"]

    /// Bug (the join wire's version 21, section 14, D171): a member client that still speaks the old handshake reaches
    /// a released app; the mailbox's switch goes on before the hub drops that handshake, and such a link has no 4-digit
    /// check. **What it holds:** no source of the member client (`memberClientSources`) names the old handshake
    /// (`oldHandshake`, in any case), and no line of one holds the path of the owner's invite route, also split
    /// (`"people"` and a later `links` on one line, as `hub.appendingPathComponent("ui/people/\(id)/links")` writes it).
    @Test("The member client speaks only the new wire: no file invite and no owner's invite route in its sources")
    func noOldHandshakeInTheMemberClient() throws {
        let sources = try Self.memberClientSources()
        for name in ["CompanyLinks.swift", "CompanyLinkCalls.swift", "SharedLinks.swift", "SharedLinksEngine.swift",
                     "SharedLinksMailbox.swift", "SealedPing.swift"] {
            #expect(sources.contains { $0.name == name }, "\(name) is not read")
        }
        for (name, text) in sources {
            let lower = text.lowercased()
            for word in Self.oldHandshake { #expect(!lower.contains(word), "\(name) holds \(word)") }
            for line in lower.split(separator: "\n") where line.contains("people") {
                let after = line[line.range(of: "people")!.upperBound...]
                #expect(!after.contains("links"), "\(name) holds a path of the owner's invite route: \(line)")
            }
        }
    }

    // ------------------------------------------------------------------------------------------- the calls

    /// Bug: the held call stays open in the background (iOS ends it later and the store counts a failure, so every
    /// company waits longer after each return), or a call starts there; or one that the background ended is lost, or
    /// goes again with other bytes than the store's (a kept `leave` and its `why` are the engine's sealed bytes, which
    /// m4 carries as they are).
    @Test("In the background the held call ends and none starts; in front it goes again, with the same bytes")
    func theCallEndsInTheBackground() async throws {
        let bodies = Bodies()
        let calls = CompanyLinkCalls(base: { request, _ in
            bodies.list.withLock { $0.append(request.httpBody) }
            try await Task.sleep(for: .seconds(30))
            return (200, nil, Data())
        })
        calls.setFront(true)
        var made = URLRequest(url: URL(string: "https://mailbox.example.com/api/link/put")!)
        made.httpBody = Data(#"{"box":"0123456789abcdef0123456789abcdef","data":"c2VhbGVk"}"#.utf8)
        let request = made
        let held = Task { try await calls.transport(request, 1) }
        try await Self.until { calls.counts.started == 1 }
        calls.setFront(false)
        try await Self.until { calls.counts.ended == 1 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(calls.counts.started == 1)          // nothing goes in the background
        calls.setFront(true)
        try await Self.until { calls.counts.started == 2 }
        #expect(bodies.list.withLock { $0 } == [request.httpBody, request.httpBody])
        held.cancel()
        calls.setFront(false)
    }

    /// Bug: a call whose answer came as the app left the front is sent again (a put twice: the mailbox keeps both
    /// copies), or a call that waits for the front never ends once its link ended, and its task stays for ever.
    @Test("A call whose answer came is never sent again, and the end of a link ends each call that waits")
    func anAnsweredCallGoesOnceAndAnEndedLinkEndsItsCalls() async throws {
        let calls = CompanyLinkCalls(base: { _, _ in
            try? await Task.sleep(for: .milliseconds(300))      // a session that answers also when it is cancelled
            return (200, nil, Data("{}".utf8))
        })
        calls.setFront(true)
        let request = URLRequest(url: URL(string: "https://mailbox.example.com/api/link/put")!)
        let answered = Bodies(), ended = Bodies()
        Task { if (try? await calls.transport(request, 1))?.status == 200 { answered.list.withLock { $0.append(nil) } } }
        try await Self.until { calls.counts.started == 1 }
        calls.setFront(false)
        try await Self.until(3) { answered.list.withLock { $0.count } == 1 }      // its answer, with no second put
        #expect(calls.counts.started == 1)
        Task {      // in the background: it waits for the front
            do { _ = try await calls.transport(request, 1) } catch { ended.list.withLock { $0.append(nil) } }
        }
        try await Task.sleep(for: .milliseconds(100))
        calls.close()
        try await Self.until(3) { ended.list.withLock { $0.count } == 1 }
        #expect(calls.counts.started == 1)
    }

    static func until(_ seconds: Double = 10, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < end else { throw CheckTimedOut() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    struct CheckTimedOut: Error {}

    /// The bodies that a stand-in session saw.
    final class Bodies: Sendable {
        let list = Mutex<[Data?]>([])
    }

    // ------------------------------------------------------------------------------------------- with a hub

    /// Two links with a hub each, through one stand-in mailbox: both become active, and each gives its `device`.
    static func twoActive(_ places: CompanyLinkPlaces, hub: FakeHub) async throws
        -> (CompanyLinks, UUID, UUID, SharedLinkJoin) {
        let host = try Self.host(places, hub: hub)
        host.setForeground(true)
        let costa = Self.join(), garcia = Self.join(from: "Lucía García")
        hub.serve(costa, fleet: Self.fleetA, company: "Costa Studio")
        hub.serve(garcia, fleet: Self.fleetB, company: "García SL")
        let a = try #require(host.adopt(costa)), b = try #require(host.adopt(garcia))
        try await Self.until { host.links.filter { $0.phase == .active }.count == 2 }
        // both values went, and the hub's answers came back: each link keeps the fleet's id that its hub took
        try await Self.until {
            host.pass(frontPassed: 1)
            return hub.devices.count == 2 && host.memberLink(a) != nil
                && host.state.withLock { $0.slots.values.allSatisfy { $0.record.device.sealedFleet != nil } }
        }
        return (host, a, b, costa)
    }

    /// Bug: two companies of one phone get one value or one seal key (their records link the phone), a request carries
    /// a stable value of the phone (the owner app's installation label, `identifierForVendor`, its name), each company
    /// is not on a session of its own, or the seal key leaves the seal group, where the notification extension opens a
    /// member ping with it.
    @MainActor @Test("Two links give two values and two seal keys, no stable value of the phone, each on a session of its own")
    func twoLinksShareNoValue() async throws {
        let places = Self.places(), hub = FakeHub()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let (host, a, b, _) = try await Self.twoActive(places, hub: hub)
        defer { host.setForeground(false); for id in [a, b] { Self.keyring.remove(id); Self.seals.remove(id) } }
        let devices = hub.devices
        #expect(Set(devices.map { Set($0.keys) }) == [["id", "op", "count", "push", "seal"]])
        let values = devices.flatMap { $0.values.compactMap { $0 as? String } }
        #expect(Set(values).count == values.count - devices.count + 1)      // only "device" twice
        let label = MobileStore.installationLabel()
        let stable = [label, String(label.split(separator: "/").last ?? ""), UIDevice.current.name,
                      UIDevice.current.identifierForVendor?.uuidString ?? "", UIDevice.current.identifierForVendor?.uuidString.lowercased() ?? ""]
            .filter { !$0.isEmpty }
        #expect(!hub.allPlain.contains { plain in stable.contains { plain.contains($0) } })
        // the token in the clear is in no request of any op: not in hex, not in base64 or base64url
        let token = Data(repeating: 0xab, count: 32)
        let clear = [SharedLinkWire.hex(token), token.base64EncodedString(), SharedLinkWire.b64u(token)]
        #expect(!hub.allPlain.contains { plain in clear.contains { plain.lowercased().contains($0.lowercased()) } })
        let (_, secret) = try Self.vectorKey()
        // each value opens for one fleet's id only, the one inside it, and the two links' values for the two companies
        let fleets = devices.compactMap { device -> String? in
            guard let push = device["push"] as? String else { return nil }
            let opens = [Self.fleetA, Self.fleetB].filter {
                Self.open(push, fleet: $0, secret: secret).map { $0[2..<18] } == Data($0.utf8)
            }
            return opens.count == 1 ? opens[0] : nil
        }
        #expect(Set(fleets) == [Self.fleetA, Self.fleetB] && fleets.count == 2)
        #expect(hub.sessions == 2)
        for id in [a, b] {
            let key = try #require(Self.seals.read(id))
            #expect(devices.contains { $0["seal"] as? String == LinkSealKeys.wire(key) })
            let item = try #require(Self.attributes(service: "com.founderizer.mobile.link-seal.check",
                                                    account: id.uuidString.lowercased(), group: SealKey.group))
            #expect(item[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        }
        #expect(host.memberLink(a) == MemberLinkRecord(company: "Costa Studio", chats: ["atlas"]))
        #expect(try host.shown(#require(host.links.first { $0.id == a })).name == "Costa Studio")   // active: list's
        // the join wire's version 19: the device reads no agent's `label` (it can hold a number)
        #expect(!String(describing: host.links).contains("55501"))
        #expect(!Self.folders(places.root).contains { folder in
            FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.contains { file in
                (try? String(contentsOf: file as! URL, encoding: .utf8))?.contains("55501") == true
            } == true
        })
    }

    /// Bug: a new start gives no company a new value (an old key id's value, or one that our side called gone, stays
    /// at the hub, and its pings never come again), or a new token from Apple reaches no company.
    @Test("A start of the app and a new token each give each active link a new value, with the token of then")
    func aStartAndANewTokenGiveNewValues() async throws {
        let places = Self.places(), hub = FakeHub()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let (host, a, b, _) = try await Self.twoActive(places, hub: hub)
        defer { for id in [a, b] { Self.keyring.remove(id); Self.seals.remove(id) } }
        host.setForeground(false)
        let again = try Self.host(places, hub: hub)         // the next run of the app
        again.setForeground(true)
        defer { again.setForeground(false) }
        try await Self.until {
            again.pass(frontPassed: 1)
            return hub.devices.count == 4
        }
        again.pushToken(String(repeating: "cd", count: 32))
        try await Self.until {
            again.pass(frontPassed: 1)
            return hub.devices.count == 6
        }
        let pushes = hub.devices.compactMap { $0["push"] as? String }
        #expect(Set(pushes).count == 6)
        let (_, secret) = try Self.vectorKey()
        let tokens = pushes.suffix(2).compactMap { push in
            [Self.fleetA, Self.fleetB].lazy.compactMap { Self.open(push, fleet: $0, secret: secret) }.first.map { $0[19..<51] }
        }
        #expect(tokens == [Data(repeating: 0xcd, count: 32), Data(repeating: 0xcd, count: 32)])
    }

    /// Bug: after Leave a company's ping still opens on this phone until its hub answers; after `ended` the company's
    /// chats, keys or seal key stay on the phone, or no row says that it ended; or a row stays after its company came
    /// back with a new link.
    @Test("Leave takes the seal key at the press; ended deletes the link's keys and folder and leaves one row")
    func theEndsDeleteTheLinksItems() async throws {
        let places = Self.places(), hub = FakeHub()
        defer { try? FileManager.default.removeItem(at: places.root.deletingLastPathComponent().deletingLastPathComponent()) }
        let (host, a, b, costa) = try await Self.twoActive(places, hub: hub)
        defer { host.setForeground(false); for id in [a, b] { Self.keyring.remove(id); Self.seals.remove(id) } }
        host.leave(b)
        #expect(Self.seals.read(b) == nil)
        guard case .value = Self.keyring.read(b) else { Issue.record("Leave took the keys of its pending leave"); return }
        hub.end(costa)
        try await Self.until {
            host.pass(frontPassed: 1)
            return host.endedRows == [CompanyLinks.EndedRow(id: a, heading: "Costa Studio", fleet: Self.fleetA)]
        }
        #expect(Self.seals.read(a) == nil && host.store(of: a) == nil)
        guard case .none = Self.keyring.read(a) else { Issue.record("ended left the link's keys"); return }
        #expect(Self.folders(places.root).count == 1)         // the leaving link's
        // the company comes back with a new link, and the row goes once it is active
        let again = Self.join()
        hub.serve(again, fleet: Self.fleetA, company: "Costa Studio")
        let c = try #require(host.adopt(again))
        defer { Self.keyring.remove(c); Self.seals.remove(c) }
        try await Self.until {
            host.pass(frontPassed: 1)
            return host.endedRows.isEmpty
        }
        // the hub answers the pending leave at last: that link and its folder go
        hub.answerLeaves()
        try await Self.until(30) {
            host.pass(frontPassed: 1)
            return host.store(of: b) == nil
        }
        #expect(Self.folders(places.root).count == 1)          // the new link's only
        guard case .none = Self.keyring.read(b) else { Issue.record("the left link's keys stayed"); return }
    }
}

/// **A stand-in for the mailbox and the hubs of the links**, as one transport of the store's client: a put to a link's
/// `box_up` is opened with its key and answered in its `box_down` (`list` active with its fleet's id and company,
/// `device` taken, every other op unknown), and a wait gives what its boxes hold after its `after`.
final class FakeHub: Sendable {
    struct Link: Sendable {
        let keys: SharedLinkWire.LinkKeys
        let fleet: String
        let company: String
        /// The agent's newest message, which `list` names and `read` gives.
        let newest: Int
    }

    private struct State {
        var links: [String: Link] = [:]
        var boxes: [String: [Data]] = [:]
        var devices: [String] = []
        var plain: [String] = []
        var sessions = 0
        var answersLeave = false
        /// The texts of each `send` that the hubs took, in order; the texts that `order` refuses; the held texts.
        var sent: [String] = []
        var orders: Set<String> = []
        var held: Set<String> = []
        /// Each link's count at its hub (`list` gives it), by its `box_up`.
        var counts: [String: Int] = [:]
        var rows = 0
    }

    private let state = Mutex(State())

    func serve(_ join: SharedLinkJoin, fleet: String, company: String, newest: Int = 0) {
        let keys = SharedLinkWire.linkKeys(inv: join.inv, k: join.k)
        state.withLock { $0.links[keys.boxUp] = Link(keys: keys, fleet: fleet, company: company, newest: newest) }
    }

    /// The hub of the link of `join` ends it (`k_end`'s `ended`).
    func end(_ join: SharedLinkJoin) {
        let keys = SharedLinkWire.linkKeys(inv: join.inv, k: join.k)
        guard let sealed = try? SharedLinkWire.seal(keys.end, #"{"state":"ended"}"#) else { return }
        state.withLock { $0.boxes[keys.boxDown, default: []].append(sealed) }
    }

    /// From now on each hub answers a `leave` (until then it holds them: a link stays in its pending leave).
    func answerLeaves() { state.withLock { $0.answersLeave = true } }

    /// Each `send` of `text` gets `order` (its hub's count is above it).
    func refuseOrder(_ text: String) { state.withLock { _ = $0.orders.insert(text) } }

    /// No `send` of `text` gets an answer: the message stays in its sending state.
    func holdSends(_ text: String) { state.withLock { _ = $0.held.insert(text) } }

    /// How many `send`s of `text` the hubs took.
    func sends(_ text: String) -> Int { state.withLock { $0.sent.filter { $0 == text }.count } }

    /// Each `device` request that a hub took, whole.
    var devices: [[String: Any]] {
        state.withLock { $0.devices }.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }
    var allPlain: [String] { state.withLock { $0.plain } }
    var sessions: Int { state.withLock { $0.sessions } }

    /// A new session of the phone's: the transport of one company's client.
    var transport: SharedLinkMailbox.Transport {
        state.withLock { $0.sessions += 1 }
        return { [self] request, _ in try await answer(request) }
    }

    struct Refused: Error {}

    private func answer(_ request: URLRequest) async throws -> (status: Int, retryAfter: String?, body: Data) {
        guard let body = request.httpBody.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        else { throw Refused() }
        if request.url?.path == "/api/link/put" {
            guard let box = body["box"] as? String, let data = (body["data"] as? String).flatMap({ Data(base64Encoded: $0) })
            else { throw Refused() }
            let n = state.withLock { s -> Int in
                s.boxes[box, default: []].append(data)
                return s.boxes[box]!.count
            }
            took(box: box, data: data)
            return (200, nil, Data(#"{"start":"s1","n":\#(n)}"#.utf8))
        }
        guard let after = body["boxes"] as? [String: Int] else { throw Refused() }
        let end = Date().addingTimeInterval(1.5)
        while true {
            let messages = state.withLock { s in
                after.flatMap { box, from in
                    (s.boxes[box] ?? []).enumerated().filter { $0.offset + 1 > from }.map { (box, $0.offset + 1, $0.element) }
                }
            }
            if !messages.isEmpty || Date() >= end {
                let list = messages.map { #"{"box":"\#($0.0)","n":\#($0.1),"data":"\#($0.2.base64EncodedString())"}"# }
                return (200, nil, Data(#"{"start":"s1","messages":[\#(list.joined(separator: ","))],"closed":[]}"#.utf8))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// A request in a link's `box_up`: its answer in its `box_down`.
    private func took(box: String, data: Data) {
        guard let link = state.withLock({ $0.links[box] }), let sealed = try? ChaChaPoly.SealedBox(combined: data),
              let padded = try? ChaChaPoly.open(sealed, using: SymmetricKey(data: link.keys.up)) else { return }
        let plain = String(decoding: padded, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        guard let message = SharedLinkMessage(json: Data(plain.utf8)), let id = message.text("id"),
              let op = message.text("op") else { return }
        var answer = #"{"id":"\#(id)","ok":false,"code":"unknown"}"#
        switch op {
        case "list":
            answer = #"{"id":"\#(id)","state":"active","db":"gen-1","person":"Laura","agents":[{"agent":"atlas","name":"Atlas","role":"Sales","label":"Call 55501 00123","newest":\#(link.newest)}],"count":\#(state.withLock { $0.counts[box] ?? 0 }),"fleet":"\#(link.fleet)","company":{"name":"\#(link.company)","logo":null,"logo128":null}}"#
        case "device":
            answer = #"{"id":"\#(id)","ok":true}"#
            state.withLock { $0.devices.append(plain) }
        case "read":
            let rows = link.newest > 0 ? #"{"n":\#(link.newest),"who":"agent","text":"Hello","at":1764000000}"# : ""
            answer = #"{"id":"\#(id)","ok":true,"messages":[\#(rows)],"more":false,"replying":false}"#
        case "send":
            let text = message.text("text") ?? "", count = message.whole("count") ?? 0
            let (order, hold, n) = state.withLock { s -> (Bool, Bool, Int) in
                s.sent.append(text)
                if s.orders.contains(text) { s.counts[box] = max(s.counts[box] ?? 0, count + 3) }
                s.rows += 1
                return (s.orders.contains(text), s.held.contains(text), s.rows)
            }
            if hold { return }
            answer = order ? #"{"id":"\#(id)","ok":false,"code":"order"}"# : #"{"id":"\#(id)","ok":true,"n":\#(n)}"#
        case "leave":
            guard state.withLock({ $0.answersLeave }) else { return }   // held: the link stays in its pending leave
            answer = #"{"id":"\#(id)","state":"ended"}"#
        default:
            break
        }
        guard let sealed = try? SharedLinkWire.seal(link.keys.down, answer) else { return }
        state.withLock { s in
            s.plain.append(plain)
            s.boxes[link.keys.boxDown, default: []].append(sealed)
        }
    }
}
