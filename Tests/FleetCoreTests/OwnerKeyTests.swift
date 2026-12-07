import Darwin
import Foundation
import Security
import Synchronization
import Testing
@testable import FleetCore

/// **Data Protection Keychain storage and one-way migration of `FleetKeychainItem` (`R02`).**
///
/// Bugs this suite catches:
/// - Production reads or writes omit `kSecUseDataProtectionKeychain: true` or `ThisDeviceOnly`, or a file in
///   `Sources/FleetCore` or `Sources/Founderizer` calls `SecItem*` directly past `FleetKeychainItem`.
/// - A locked Mac screen (`-25308`, `errSecInteractionNotAllowed`) makes `isHeld` answer `false` (flipping the vault
///   plan to Set up), stalls `@MainActor` on `flock`, or causes `OwnerKeychain.keepAside` to skip backing up an
///   `.otherMac` key.
/// - Idle items (`RecoveryCode`, `OwnerAccessKey`, `ClaimKey`, Tailscale/cloud tokens) stay in `login.keychain-db`
///   forever because nothing reads them on startup.
/// - A failed Data Protection write, corrupted readback, or failed `keychain-move.ledger` atomic write deletes the
///   legacy copy, leaves a damaged Data Protection copy, or reports `.none` so `kept` / `make` mints a second key.
/// - An unprovisioned or downgraded build (`!prefersDataProtection` or `-34018`) breaks on `ENOENT` / read-only volumes
///   before migration, or after migration falls back to an empty `login.keychain-db` and mints a split-brain secret; or
///   iOS (`hasLegacyKeychain == false`) deletes its own Data Protection item via a legacy delete call.
struct OwnerKeyTests {
    private static let fleet = "0f1e2d3c4b5a6978"

    struct RecordedCall: Equatable, Sendable {
        enum Kind: String, Equatable, Sendable { case copyMatching, add, update, delete }
        let kind: Kind
        let secClass: String?
        let dataProtection: Bool?
        let service: String?
        let account: String?
        let returnData: Bool?
        let matchLimit: String?
        let authUI: String?
        let accessible: String?
        let synchronizable: Bool?
        let label: String?
        let valueData: Data?

        init(_ kind: Kind, query: [String: Any], attributes: [String: Any]? = nil) {
            self.kind = kind
            self.secClass = query[kSecClass as String] as? String
            self.dataProtection = query[kSecUseDataProtectionKeychain as String] as? Bool
            self.service = query[kSecAttrService as String] as? String
            self.account = query[kSecAttrAccount as String] as? String
            self.returnData = query[kSecReturnData as String] as? Bool
            self.matchLimit = query[kSecMatchLimit as String] as? String
            self.authUI = query[kSecUseAuthenticationUI as String] as? String
            let source = attributes ?? query
            self.accessible = source[kSecAttrAccessible as String] as? String
            self.synchronizable = source[kSecAttrSynchronizable as String] as? Bool
            self.label = source[kSecAttrLabel as String] as? String
            self.valueData = source[kSecValueData as String] as? Data
        }
    }

    final class SpyKeychain: FleetKeychainBackend, @unchecked Sendable {
        let folder: URL
        let lockFile: URL?
        /// On iOS (`unifiedStore == true`), queries with and without `kSecUseDataProtectionKeychain` hit one store.
        let unifiedStore: Bool
        private let lock = NSLock()
        private var dpItems: [String: Data] = [:]
        private var legacyItems: [String: Data] = [:]
        private(set) var calls: [RecordedCall] = []
        var dpStatusOverride: OSStatus?
        var dpAddFailure: OSStatus?
        var dpReadbackOverride: (status: OSStatus, data: Data?)?
        private var readbackInterceptPending = false

        init(withLockFile: Bool = true, unifiedStore: Bool = false) {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("owner-key-tests-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.folder = dir
            self.lockFile = withLockFile ? dir.appendingPathComponent("keychain-move.lock") : nil
            self.unifiedStore = unifiedStore
        }

        deinit { cleanup() }
        func cleanup() {
            _ = chmod(folder.path, 0o700)
            try? FileManager.default.removeItem(at: folder)
        }

        private func slot(_ query: [String: Any]) -> String {
            let service = (query[kSecAttrService as String] as? String) ?? ""
            let account = (query[kSecAttrAccount as String] as? String) ?? ""
            return "\(service)|\(account)"
        }

        private func usesDP(_ query: [String: Any]) -> Bool {
            unifiedStore || (query[kSecUseDataProtectionKeychain as String] as? Bool) == true
        }

        func seedLegacy(service: String, account: String, data: Data) {
            lock.withLock { legacyItems["\(service)|\(account)"] = data }
        }

        func seedDataProtection(service: String, account: String, data: Data) {
            lock.withLock { dpItems["\(service)|\(account)"] = data }
        }

        func dpValue(service: String, account: String) -> Data? {
            lock.withLock { dpItems["\(service)|\(account)"] }
        }

        func legacyValue(service: String, account: String) -> Data? {
            lock.withLock { legacyItems["\(service)|\(account)"] }
        }

        func clearCalls() { lock.withLock { calls.removeAll() } }
        func snapshotCalls() -> [RecordedCall] { lock.withLock { calls } }

        func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?) {
            lock.withLock {
                calls.append(RecordedCall(.copyMatching, query: query))
                let asksData = (query[kSecReturnData as String] as? Bool) == true
                if usesDP(query) {
                    if let override = dpStatusOverride { return (override, nil) }
                    if asksData, readbackInterceptPending, let intercept = dpReadbackOverride {
                        readbackInterceptPending = false
                        return intercept
                    }
                    guard let data = dpItems[slot(query)] else { return (errSecItemNotFound, nil) }
                    return (errSecSuccess, asksData ? data : nil)
                }
                guard let data = legacyItems[slot(query)] else { return (errSecItemNotFound, nil) }
                return (errSecSuccess, asksData ? data : nil)
            }
        }

        func add(_ attributes: [String: Any]) -> OSStatus {
            lock.withLock {
                calls.append(RecordedCall(.add, query: attributes))
                guard let data = attributes[kSecValueData as String] as? Data else { return errSecParam }
                if usesDP(attributes) {
                    if let override = dpStatusOverride { return override }
                    if let fail = dpAddFailure { return fail }
                    if dpItems[slot(attributes)] != nil { return errSecDuplicateItem }
                    dpItems[slot(attributes)] = data
                    if dpReadbackOverride != nil { readbackInterceptPending = true }
                    return errSecSuccess
                }
                if legacyItems[slot(attributes)] != nil { return errSecDuplicateItem }
                legacyItems[slot(attributes)] = data
                return errSecSuccess
            }
        }

        func update(_ query: [String: Any], _ attributesToUpdate: [String: Any]) -> OSStatus {
            lock.withLock {
                calls.append(RecordedCall(.update, query: query, attributes: attributesToUpdate))
                guard let data = attributesToUpdate[kSecValueData as String] as? Data else { return errSecParam }
                if usesDP(query) {
                    if let override = dpStatusOverride { return override }
                    guard dpItems[slot(query)] != nil else { return errSecItemNotFound }
                    dpItems[slot(query)] = data
                    if dpReadbackOverride != nil { readbackInterceptPending = true }
                    return errSecSuccess
                }
                guard legacyItems[slot(query)] != nil else { return errSecItemNotFound }
                legacyItems[slot(query)] = data
                return errSecSuccess
            }
        }

        func delete(_ query: [String: Any]) -> OSStatus {
            lock.withLock {
                calls.append(RecordedCall(.delete, query: query))
                if usesDP(query) {
                    if let override = dpStatusOverride { return override }
                    return dpItems.removeValue(forKey: slot(query)) == nil ? errSecItemNotFound : errSecSuccess
                }
                return legacyItems.removeValue(forKey: slot(query)) == nil ? errSecItemNotFound : errSecSuccess
            }
        }
    }

    @Test func productionItemsUseDataProtectionThisDeviceOnlyAndNoDirectSecItemBypass() throws {
        let productionItems = [
            OwnerKeychain.item, OwnerKeychain.aside, RecoveryKeychain.item, OwnerAccessKeychain.item,
            SharedLinkKeychain.item, StoreWriterKeychain.item, ClaimKey.waiting,
            TailscaleFleetKey.keychain.item, FleetKeychainItem.privateNetwork
        ] + CloudProvider.allCases.map(\.keychain.item)
        for item in productionItems {
            #expect(item.prefersDataProtection == FleetKeychainItem.dataProtectionEntitled)
            #expect(item.signed == FleetKeychainItem.developerIDSigned)
            #expect(item.hasLegacyKeychain == FleetKeychainItem.hasLegacyFileKeychain)
            let q = item.query(fleet: Self.fleet, dataProtection: true)
            #expect(q[kSecClass as String] as? String == (kSecClassGenericPassword as String))
            #expect(q[kSecUseDataProtectionKeychain as String] as? Bool == true)
            #expect(q[kSecAttrService as String] as? String == item.service)
            #expect(q[kSecAttrAccount as String] as? String == Self.fleet)
            let w = item.writeValues(Data([1]))
            #expect(w[kSecAttrAccessible as String] as? String == (kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String))
            #expect(w[kSecAttrSynchronizable as String] as? Bool == false)
            #expect(w[kSecAttrLabel as String] as? String == "Founderizer · \(item.label)")
        }

        let spy = SpyKeychain()
        defer { spy.cleanup() }
        let item = FleetKeychainItem(service: "com.founderizer.owner-key", label: "owner key", backend: spy)
        let first = Data("synthetic-first-key".utf8), second = Data("synthetic-second-key".utf8)
        try item.keep(first, fleet: Self.fleet)
        try item.keep(second, fleet: Self.fleet)
        #expect(item.isHeld(fleet: Self.fleet))
        #expect(item.read(fleet: Self.fleet) == second)
        try item.delete(fleet: Self.fleet)
        #expect(!item.isHeld(fleet: Self.fleet))

        let calls = spy.snapshotCalls()
        let adds = calls.filter { $0.kind == .add }
        let updates = calls.filter { $0.kind == .update }
        let dpHeldChecks = calls.filter { $0.kind == .copyMatching && $0.returnData == nil && $0.dataProtection == true }
        #expect(adds.count == 2 && adds.allSatisfy {
            $0.dataProtection == true &&
            $0.accessible == (kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String) &&
            $0.synchronizable == false &&
            $0.label == "Founderizer · owner key"
        })
        #expect(updates.count == 1 && updates[0].dataProtection == true && updates[0].valueData == second)
        #expect(!dpHeldChecks.isEmpty && dpHeldChecks.allSatisfy {
            $0.matchLimit == (kSecMatchLimitOne as String) &&
            $0.authUI == (kSecUseAuthenticationUISkip as String) &&
            $0.returnData == nil
        })

        #expect(FleetKeychainItem.hasDataProtectionEntitlement(["com.apple.application-identifier": "TEAMID1234.com.founderizer.app"]))
        #expect(FleetKeychainItem.hasDataProtectionEntitlement(["application-identifier": "TEAMID1234.com.founderizer.mobile"]))
        #expect(FleetKeychainItem.hasDataProtectionEntitlement(["keychain-access-groups": ["TEAMID1234.com.founderizer.app"]]))
        #expect(!FleetKeychainItem.hasDataProtectionEntitlement(["keychain-access-groups": [""]]))
        #expect(!FleetKeychainItem.hasDataProtectionEntitlement(["com.apple.security.app-sandbox": false]))

        // Rule check: no file in Sources/FleetCore or Sources/Founderizer calls SecItem* past OwnerKey.swift, and
        // CloudKeychain.swift: a cloud fleet's device key and its certificates are a key and an identity of the Keychain,
        // which a generic password of FleetKeychainItem cannot hold or give back (Wave C4).
        let appRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        var scanned = 0, bypassed: [String] = []
        for place in ["Sources/FleetCore", "Sources/Founderizer"] {
            let folder = appRoot.appendingPathComponent(place)
            let names = (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? [])
                .filter { $0.hasSuffix(".swift") }
            for name in names.sorted() where !(place == "Sources/FleetCore" && ["OwnerKey.swift", "CloudKeychain.swift"].contains(name)) {
                scanned += 1
                let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
                for (idx, line) in text.components(separatedBy: "\n").enumerated() {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("//") { continue }
                    if trimmed.contains("SecItemCopyMatching") || trimmed.contains("SecItemAdd")
                        || trimmed.contains("SecItemUpdate") || trimmed.contains("SecItemDelete") {
                        bypassed.append("\(place)/\(name):\(idx + 1)")
                    }
                }
            }
        }
        #expect(scanned > 300 && bypassed.isEmpty, "direct SecItem calls outside OwnerKey.swift: \(bypassed)")
    }

    @Test func legacyItemMigratesAtomicallyAndDataProtectionWinsOverStaleLegacy() throws {
        let spy = SpyKeychain()
        defer { spy.cleanup() }
        let service = "com.founderizer.recovery-code"
        let secret = Data("0123456789ABCDEFGHJKMNPQRS".utf8)
        spy.seedLegacy(service: service, account: Self.fleet, data: secret)
        let item = FleetKeychainItem(service: service, label: "recovery code", backend: spy)

        #expect(item.isHeld(fleet: Self.fleet))
        #expect(spy.snapshotCalls().allSatisfy { $0.returnData == nil })
        #expect(spy.legacyValue(service: service, account: Self.fleet) == secret)
        spy.clearCalls()

        #expect(try item.lookup(fleet: Self.fleet).get() == secret)
        #expect(spy.dpValue(service: service, account: Self.fleet) == secret)
        #expect(spy.legacyValue(service: service, account: Self.fleet) == nil)
        let ledger = try #require(spy.ledgerFile)
        #expect(FileManager.default.fileExists(atPath: ledger.path))
        let lockBytes = try Data(contentsOf: try #require(spy.lockFile))
        #expect(lockBytes.isEmpty, "keychain-move.lock must hold advisory lock only, separate from keychain-move.ledger")

        let migrationOps = spy.snapshotCalls().map { "\($0.kind.rawValue):\($0.dataProtection == true ? "dp" : "legacy")" }
        #expect(migrationOps == [
            "copyMatching:dp", "copyMatching:dp", "copyMatching:legacy",
            "add:dp", "copyMatching:dp", "delete:legacy"
        ])

        spy.clearCalls()
        #expect(item.read(fleet: Self.fleet) == secret)
        #expect(spy.snapshotCalls().count == 1 && spy.snapshotCalls()[0].dataProtection == true)

        let stale = Data("ZZZZZZZZZZZZZZZZZZZZZZZZZZ".utf8)
        spy.seedLegacy(service: service, account: Self.fleet, data: stale)
        let freshInstance = FleetKeychainItem(service: service, label: "recovery code", backend: spy)
        #expect(try freshInstance.lookup(fleet: Self.fleet).get() == secret)
        #expect(spy.dpValue(service: service, account: Self.fleet) == secret)
        #expect(spy.legacyValue(service: service, account: Self.fleet) == nil)

        let unmigrated = "fedcba9876543210"
        spy.seedLegacy(service: service, account: unmigrated, data: secret)
        item.remove(fleet: unmigrated)
        guard case .none = item.held(item.lookup(fleet: unmigrated), decode: { Optional($0) }) else {
            Issue.record("removed legacy item must stay deleted")
            return
        }
    }

    @Test func migrationAndKeepPreserveLegacyWhenWriteReadbackOrLedgerFails() throws {
        let spy = SpyKeychain()
        defer { spy.cleanup() }
        let service = "com.founderizer.owner-access"
        let legacyBytes = Data((0..<32).map(UInt8.init))
        spy.seedLegacy(service: service, account: Self.fleet, data: legacyBytes)
        let item = FleetKeychainItem(service: service, label: "owner access key", backend: spy)

        // 1. Data Protection add fails: legacy stays intact, DP stays empty, status is .notNow (never .none).
        spy.dpAddFailure = errSecIO
        let addFailed = item.lookup(fleet: Self.fleet)
        guard case .notNow(let f1) = item.held(addFailed, decode: { Optional($0) }), f1.status == errSecIO else {
            Issue.record("expected .notNow(errSecIO), got \(addFailed)")
            return
        }
        #expect(throws: FleetKeychainItem.Failure.self) { try item.mayMake(addFailed) }
        #expect(spy.legacyValue(service: service, account: Self.fleet) == legacyBytes)
        #expect(spy.dpValue(service: service, account: Self.fleet) == nil)
        spy.dpAddFailure = nil

        // 2. Data Protection readback returns corrupted bytes on lookup or keep: DP rolled back, legacy preserved.
        spy.dpReadbackOverride = (errSecSuccess, Data(repeating: 0xFF, count: 32))
        let corrupted = item.lookup(fleet: Self.fleet)
        guard case .notNow(let f2) = item.held(corrupted, decode: { Optional($0) }), f2.status == errSecDecode else {
            Issue.record("expected .notNow(errSecDecode), got \(corrupted)")
            return
        }
        #expect(spy.dpValue(service: service, account: Self.fleet) == nil)
        #expect(spy.legacyValue(service: service, account: Self.fleet) == legacyBytes)

        spy.dpReadbackOverride = (errSecSuccess, Data(repeating: 0xAA, count: 32))
        #expect(throws: FleetKeychainItem.Failure.self) { try item.keep(legacyBytes, fleet: Self.fleet) }
        #expect(spy.dpValue(service: service, account: Self.fleet) == nil)
        #expect(spy.legacyValue(service: service, account: Self.fleet) == legacyBytes)

        // 3. Post-add errSecItemNotFound maps to errSecIO (.notNow, never .none!).
        spy.dpReadbackOverride = (errSecItemNotFound, nil)
        let vanished = item.lookup(fleet: Self.fleet)
        guard case .notNow(let f3) = item.held(vanished, decode: { Optional($0) }), f3.status == errSecIO else {
            Issue.record("post-add errSecItemNotFound must never report .none: \(vanished)")
            return
        }
        #expect(throws: FleetKeychainItem.Failure.self) { try item.mayMake(vanished) }
        #expect(spy.legacyValue(service: service, account: Self.fleet) == legacyBytes)
        spy.dpReadbackOverride = nil

        // 4. If keychain-move.ledger cannot be written (directory obstructing path), legacy is NEVER deleted.
        let ledgerURL = try #require(spy.ledgerFile)
        try FileManager.default.createDirectory(at: ledgerURL, withIntermediateDirectories: false)
        #expect(try item.lookup(fleet: Self.fleet).get() == legacyBytes)
        #expect(spy.dpValue(service: service, account: Self.fleet) == legacyBytes)
        #expect(spy.legacyValue(service: service, account: Self.fleet) == legacyBytes,
                "legacy entry must stay until keychain-move.ledger records the move")
        #expect(!item.hasSweptLegacy(Self.fleet))

        // Once obstruction clears, the next lookup records keychain-move.ledger and sweeps the legacy entry.
        try FileManager.default.removeItem(at: ledgerURL)
        #expect(try item.lookup(fleet: Self.fleet).get() == legacyBytes)
        #expect(spy.legacyValue(service: service, account: Self.fleet) == nil)
        #expect(item.hasSweptLegacy(Self.fleet))
    }

    @Test func lockedScreenIsHeldFastLedgerAndKeepAsideSafety() throws {
        // 1. Locked screen (`-25308`, errSecInteractionNotAllowed) keeps `isHeld == true` so VaultPlan never says Set up.
        let lockedSpy = SpyKeychain()
        defer { lockedSpy.cleanup() }
        lockedSpy.dpStatusOverride = errSecInteractionNotAllowed
        let lockedItem = FleetKeychainItem(service: "com.founderizer.owner-key", label: "owner key", backend: lockedSpy)
        #expect(lockedItem.isHeld(fleet: Self.fleet))
        guard case .notNow(let f) = lockedItem.held(lockedItem.lookup(fleet: Self.fleet), decode: { Optional($0) }),
              f.status == errSecInteractionNotAllowed else {
            Issue.record("locked lookup must remain .notNow(-25308)")
            return
        }

        // 2. Fast ENOENT ledger path: in a read-only folder (0o555) or while lockFile is flock-held, unprovisioned
        // `isHeld` / `lookup` / `keep` never block on flock and never fail trying to create lock/ledger files.
        let roSpy = SpyKeychain()
        defer { roSpy.cleanup() }
        try #require(chmod(roSpy.folder.path, 0o555) == 0)
        let unprov = FleetKeychainItem(service: "com.founderizer.owner-key", label: "owner key",
                                       prefersDataProtection: false, lockWaitNanoseconds: 10_000_000, backend: roSpy)
        #expect(!unprov.isHeld(fleet: Self.fleet))
        guard case .none = unprov.held(unprov.lookup(fleet: Self.fleet), decode: { Optional($0) }) else {
            Issue.record("unmigrated ENOENT on read-only folder must report .none")
            return
        }
        let sample = Data("unprovisioned-legacy".utf8)
        try unprov.keep(sample, fleet: Self.fleet)
        #expect(unprov.isHeld(fleet: Self.fleet) && unprov.read(fleet: Self.fleet) == sample)
        #expect(!FileManager.default.fileExists(atPath: try #require(roSpy.lockFile).path))
        #expect(!FileManager.default.fileExists(atPath: try #require(roSpy.ledgerFile).path))
        _ = chmod(roSpy.folder.path, 0o700)

        // While another process holds LOCK_EX on keychain-move.lock, `isHeld` returns immediately with zero flock wait.
        let lockPath = try #require(roSpy.lockFile).path
        let heldFD = Darwin.open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        try #require(heldFD >= 0 && flock(heldFD, LOCK_EX | LOCK_NB) == 0)
        let start = DispatchTime.now().uptimeNanoseconds
        #expect(unprov.isHeld(fleet: Self.fleet))
        #expect(!unprov.isHeld(fleet: "absent-fleet"))
        let elapsedMs = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        _ = flock(heldFD, LOCK_UN); _ = Darwin.close(heldFD)
        #expect(elapsedMs < 100, "isHeld must never spin on flock (\(elapsedMs) ms)")

        // 3. `OwnerKeychain.asideIsKept` + `keepAside` throw on keychain errors instead of silently skipping backup.
        #expect(try OwnerKeychain.asideIsKept(.success(Data([1]))))
        #expect(try !OwnerKeychain.asideIsKept(.failure(FleetKeychainItem.Failure(label: "aside", status: errSecItemNotFound))))
        #expect(throws: FleetKeychainItem.Failure.self) {
            _ = try OwnerKeychain.asideIsKept(.failure(FleetKeychainItem.Failure(label: "aside", status: errSecNotAvailable)))
        }
        var backedUp: [Data] = []
        #expect(throws: FleetKeychainItem.Failure.self) {
            try OwnerKeychain.keepAside(
                .success(Data([0x42])), fleet: Self.fleet,
                kept: { _ in try OwnerKeychain.asideIsKept(.failure(FleetKeychainItem.Failure(label: "aside", status: errSecInteractionNotAllowed))) },
                keep: { data, _ in backedUp.append(data) }
            )
        }
        #expect(backedUp.isEmpty)
    }

    @Test func startupSweepMigratesIdleSecretsAndRetriesAfterUnlock() throws {
        let targets = OwnerKeychain.startupMigrationTargets(fleet: Self.fleet)
        let pairs = Set(targets.map { "\($0.item.service)|\($0.account)" })
        for required in [
            "com.founderizer.owner-key|\(Self.fleet)",
            "com.founderizer.owner-key.other-mac|\(Self.fleet)",
            "com.founderizer.recovery-code|\(Self.fleet)",
            "com.founderizer.owner-access|\(Self.fleet)",
            "com.founderizer.claim-key|\(Self.fleet)",
            "com.founderizer.claim-key|from-the-website",
            "com.founderizer.tailscale.fleet-client|fleet-client",
            "com.founderizer.app.private-network|tailscale-oauth-client"
        ] {
            #expect(pairs.contains(required), "missing startup migration target \(required)")
        }

        let spy = SpyKeychain()
        defer { spy.cleanup() }
        let recoveryBytes = Data("0123456789ABCDEFGHJKMNPQRS".utf8)
        let accessBytes = Data((0..<32).map { UInt8($0 + 3) })
        let tailscaleBytes = Data("{\"id\":\"k\",\"secret\":\"s\"}".utf8)
        spy.seedLegacy(service: "com.founderizer.recovery-code", account: Self.fleet, data: recoveryBytes)
        spy.seedLegacy(service: "com.founderizer.owner-access", account: Self.fleet, data: accessBytes)
        spy.seedLegacy(service: "com.founderizer.app.private-network", account: "tailscale-oauth-client", data: tailscaleBytes)

        let injected: [(item: FleetKeychainItem, account: String)] = [
            (FleetKeychainItem(service: "com.founderizer.owner-key", label: "owner key", backend: spy), Self.fleet),
            (FleetKeychainItem(service: "com.founderizer.recovery-code", label: "recovery code", backend: spy), Self.fleet),
            (FleetKeychainItem(service: "com.founderizer.owner-access", label: "owner access key", backend: spy), Self.fleet),
            (FleetKeychainItem(service: "com.founderizer.app.private-network", label: "your private network", backend: spy), "tailscale-oauth-client")
        ]

        // Locked at startup: returns false and leaves legacy items untouched for the next unlocked pass.
        spy.dpStatusOverride = errSecInteractionNotAllowed
        #expect(!OwnerKeychain.runStartupMigration(injected))
        #expect(spy.legacyValue(service: "com.founderizer.recovery-code", account: Self.fleet) == recoveryBytes)

        // Unlocked: migrates all idle secrets into Data Protection Keychain and deletes legacy entries.
        spy.dpStatusOverride = nil
        #expect(OwnerKeychain.runStartupMigration(injected))
        #expect(spy.dpValue(service: "com.founderizer.recovery-code", account: Self.fleet) == recoveryBytes)
        #expect(spy.dpValue(service: "com.founderizer.owner-access", account: Self.fleet) == accessBytes)
        #expect(spy.dpValue(service: "com.founderizer.app.private-network", account: "tailscale-oauth-client") == tailscaleBytes)
        #expect(spy.legacyValue(service: "com.founderizer.recovery-code", account: Self.fleet) == nil)
        #expect(spy.legacyValue(service: "com.founderizer.owner-access", account: Self.fleet) == nil)
        #expect(spy.legacyValue(service: "com.founderizer.app.private-network", account: "tailscale-oauth-client") == nil)
    }

    @Test func concurrentLookupsDowngradeGuardAndiOSSafety() async throws {
        let spy = SpyKeychain()
        defer { spy.cleanup() }
        let service = "com.founderizer.owner-key"
        let payload = Data((0..<32).map { UInt8($0 ^ 0x5A) })
        spy.seedLegacy(service: service, account: Self.fleet, data: payload)
        let item = FleetKeychainItem(service: service, label: "owner key", lockWaitNanoseconds: 25_000_000, backend: spy)

        // Contended flock and symlink lock file fail closed (.notNow).
        let lockPath = try #require(spy.lockFile).path
        let heldFD = Darwin.open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        try #require(heldFD >= 0 && flock(heldFD, LOCK_EX | LOCK_NB) == 0)
        guard case .notNow(let busy) = item.held(item.lookup(fleet: Self.fleet), decode: { Optional($0) }),
              busy.status == errSecNotAvailable else {
            _ = flock(heldFD, LOCK_UN); _ = Darwin.close(heldFD)
            Issue.record("contended lock must fail closed")
            return
        }
        _ = flock(heldFD, LOCK_UN); _ = Darwin.close(heldFD)

        try FileManager.default.removeItem(atPath: lockPath)
        try FileManager.default.createSymbolicLink(atPath: lockPath, withDestinationPath: "/dev/null")
        guard case .notNow = item.held(item.lookup(fleet: Self.fleet), decode: { Optional($0) }) else {
            Issue.record("symlink lock file must be refused")
            return
        }
        try FileManager.default.removeItem(atPath: lockPath)

        // 12 concurrent tasks racing on first migration execute exactly one DP add.
        spy.clearCalls()
        let results = await withTaskGroup(of: Data?.self) { group in
            for _ in 0..<12 { group.addTask { try? item.lookup(fleet: Self.fleet).get() } }
            var out: [Data?] = []
            for await value in group { out.append(value) }
            return out
        }
        #expect(results.count == 12 && results.allSatisfy { $0 == payload })
        #expect(spy.snapshotCalls().filter { $0.kind == .add && $0.dataProtection == true }.count == 1)

        // Post-migration downgrade guard: BOTH `prefersDataProtection == false` and `-34018` fail closed (.notNow).
        let downgradedUnprov = FleetKeychainItem(service: service, label: "owner key",
                                                 prefersDataProtection: false, backend: spy)
        guard case .notNow(let m1) = downgradedUnprov.held(downgradedUnprov.lookup(fleet: Self.fleet), decode: { Optional($0) }),
              m1.status == errSecMissingEntitlement else {
            Issue.record("unprovisioned binary after migration must fail closed with -34018")
            return
        }
        #expect(downgradedUnprov.isHeld(fleet: Self.fleet))
        #expect(throws: FleetKeychainItem.Failure.self) { try downgradedUnprov.keep(Data([9]), fleet: Self.fleet) }
        #expect(throws: FleetKeychainItem.Failure.self) { try downgradedUnprov.delete(fleet: Self.fleet) }

        spy.dpStatusOverride = errSecMissingEntitlement
        guard case .notNow(let m2) = item.held(item.lookup(fleet: Self.fleet), decode: { Optional($0) }),
              m2.status == errSecMissingEntitlement else {
            Issue.record("-34018 after migration must fail closed")
            return
        }

        // Unsigned CLI / test builds (`signed: false`) touch zero keychain calls.
        let unsignedSpy = SpyKeychain()
        defer { unsignedSpy.cleanup() }
        let unsigned = FleetKeychainItem(service: service, label: "owner key", signed: false, backend: unsignedSpy)
        #expect(!unsigned.isHeld(fleet: Self.fleet) && unsigned.read(fleet: Self.fleet) == nil)
        #expect(throws: FleetKeychainItem.Failure.self) { try unsigned.keep(Data([1]), fleet: Self.fleet) }
        #expect(throws: FleetKeychainItem.Failure.self) { try unsigned.delete(fleet: Self.fleet) }
        #expect(unsignedSpy.snapshotCalls().isEmpty)

        // iOS (`hasLegacyKeychain == false`) never issues legacy queries or deletes.
        let iosSpy = SpyKeychain(withLockFile: false, unifiedStore: true)
        defer { iosSpy.cleanup() }
        let iosItem = FleetKeychainItem(service: "com.founderizer.shared-link", label: "shared chat key",
                                        hasLegacyKeychain: false, backend: iosSpy)
        guard case .none = iosItem.held(iosItem.lookup(fleet: Self.fleet), decode: { Optional($0) }) else {
            Issue.record("missing item on iOS must be .none")
            return
        }
        #expect(iosSpy.snapshotCalls().count == 1)
        try iosItem.keep(payload, fleet: Self.fleet)
        #expect(iosItem.read(fleet: Self.fleet) == payload)
        #expect(iosSpy.snapshotCalls().filter { $0.kind == .delete }.isEmpty)
    }

    /// CLI-04 (Z3 INV-17B): GrantClock.next must never trap on Int.max / signed subtraction overflow and must serialize concurrent callers.
    @Test func grantClockNeverOverflowsAndSerializesConcurrentCallers() async {
        let defaults = TestDefaults("grant-clock-cli04-\(UUID().uuidString)")
        let fleet = "0123456789abcdef"
        defaults.set([fleet: Int.max], forKey: GrantClock.key)
        #expect(GrantClock.next(fleet: fleet, now: Int.max, in: defaults) == Int.max)
        defaults.set([fleet: Int.max - 1], forKey: GrantClock.key)
        #expect(GrantClock.next(fleet: fleet, now: -10, in: defaults) == -10)
        defaults.set([fleet: Int.max], forKey: GrantClock.key)
        #expect(GrantClock.next(fleet: fleet, now: Int.max - 10, in: defaults) == Int.max - 10)
        defaults.set([fleet: Int.min], forKey: GrantClock.key)
        #expect(GrantClock.next(fleet: fleet, now: Int.min, in: defaults) == Int.min + 1)
        defaults.set([fleet: 10], forKey: GrantClock.key)
        #expect(GrantClock.next(fleet: fleet, now: -10, in: defaults) == 11)

        // Concurrent calls on the same fleet produce strictly unique timestamps (no Mutex race).
        struct DefaultsBox: @unchecked Sendable { let raw: TestDefaults }
        let box = DefaultsBox(raw: defaults)
        let concurrentFleet = "fedcba9876543210"
        let base = 1_800_000_000
        let stamps = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<24 {
                group.addTask { GrantClock.next(fleet: concurrentFleet, now: base, in: box.raw) }
            }
            var seen: [Int] = []
            for await v in group { seen.append(v) }
            return seen
        }
        #expect(Set(stamps).count == 24)
        #expect(stamps.min() == base && stamps.max() == base + 23)
    }
}
