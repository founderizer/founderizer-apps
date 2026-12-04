import FleetCore
import Foundation
import os
import Synchronization
import Security

/// **Each link's own keys on this phone** (B9 10.10, "Keychain"; piece m4): `K`, the salt of its keys and the device's
/// public key (5a's `SharedLinkSecrets`, and whatever fields a later piece adds to it, such as the join's `r_d` and its
/// count of wrong values), as one item for each link in a keychain group for the app alone,
/// `$(AppIdentifierPrefix)com.founderizer.mobile.links`, with the link's id in the account, "when unlocked, this device
/// only", never synced. Each item names the group in `kSecAttrAccessGroup`: an item that names none goes into the app's
/// first group, the seal group, where the owner's roster and key stand and which the share extension reads.
///
/// The group is in `FleetMobile.entitlements` only, after the seal group, and in no extension's: no extension reads a
/// link's keys. Only each link's seal key stands in the seal group (`LinkSealKeys`, readable after first unlock), as
/// B9 10.10 says: m5b's `NeedSeal` opens a member ping with it and reads its `checking` label (on main, `NeedSeal`
/// reads only the owner's `SealKey`, and the app opens a member ping at the tap). A keep replaces the item's data in
/// one write, so each change of the secrets (one wrong value of the join's check, for example) is one write of one
/// item.
struct CompanyLinkKeychain: SharedLinkKeyring {
    /// The app's own group of the links' keys: the team's prefix and a name of the app's own (`SealKey.group`'s form).
    static let group = "6EBZ756H9Q.com.founderizer.mobile.links"
    static let service = "com.founderizer.mobile.link"
    private let service: String

    /// A check names a service of its own, so that it never takes or removes a key of a real link.
    init(service: String = CompanyLinkKeychain.service) {
        self.service = service
    }

    func read(_ id: UUID) -> FleetKeychainItem.Held<SharedLinkSecrets> {
        var query = base(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &value) {
        case errSecSuccess:
            guard let data = value as? Data, let secrets = try? JSONDecoder().decode(SharedLinkSecrets.self, from: data)
            else { return Self.notNow }
            return .value(secrets)
        case errSecItemNotFound:
            return .none
        default:        // a locked phone (errSecInteractionNotAllowed), or any other answer: the store asks again later
            return Self.notNow
        }
    }

    func keep(_ secrets: SharedLinkSecrets, _ id: UUID) throws {
        let data = try JSONEncoder().encode(secrets)
        let values: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(base(id) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = base(id)
            item.merge(values) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeepFailure(status: status) }
    }

    func remove(_ id: UUID) {
        SecItemDelete(base(id) as CFDictionary)
    }

    /// The link of each item of this service, for the start's sweep of keys whose link no folder names.
    func links() -> [UUID] {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccessGroup as String: Self.group,
                                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
                                    kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let rows = found as? [[String: Any]]
        else { return [] }
        return rows.compactMap { ($0[kSecAttrAccount as String] as? String).flatMap(UUID.init(uuidString:)) }
    }

    struct KeepFailure: Error, Equatable { let status: OSStatus }

    /// "Not now", as 5a's store reads it (the link waits, and its key is read again a minute later). FleetCore gives
    /// the value only through `held`, whose read of data that does not decode is that answer.
    static var notNow: FleetKeychainItem.Held<SharedLinkSecrets> { SharedLinkKeychain.item.held(.success(Data())) { _ in nil } }

    static func account(_ id: UUID) -> String { id.uuidString.lowercased() }

    private func base(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: Self.account(id),
         kSecAttrAccessGroup as String: Self.group,
         kSecAttrSynchronizable as String: false]
    }
}

/// **Where the member's store stands** (B9 10.10, "A new install, by a marker"; section 5: "Full file protection",
/// out of backups): `Application Support/Founderizer/member-links`, out of backups, never in Caches, which iOS can
/// empty when the phone is short of space, with complete file protection (readable only while the phone is unlocked)
/// on each folder and each file that it writes, as the owner's chats have; a file that 5a's store writes into a
/// link's folder takes the folder's class. One folder for each link to a company (`CompanyLinks`). The marker of this
/// install stands in a folder of its own beside it, out of backups too: iOS never empties Application Support, the
/// folder goes with the app, and a backup does not bring it to a new phone. **Each folder that m4 makes and each file
/// that it writes goes through `folder` and `write`**, the one place that sets the protection.
struct CompanyLinkPlaces: Sendable {
    let root: URL
    let marker: URL
    /// The file system as the store reaches it: the system's, or a check's that fails where it chooses.
    let files: CompanyLinkFiles

    static let phone = CompanyLinkPlaces(support: AppFolders.support)

    init(support: URL, files: CompanyLinkFiles = CompanyLinkFiles()) {
        let founderizer = support.appendingPathComponent("Founderizer", isDirectory: true)
        root = founderizer.appendingPathComponent("member-links", isDirectory: true)
        marker = founderizer.appendingPathComponent("member-install", isDirectory: true).appendingPathComponent("installed")
        self.files = files
    }

    /// The protection of each folder and file of the store.
    static let protection = FileProtectionType.complete
    /// How the store writes a file of its own: whole, with complete protection.
    static let writing: Data.WritingOptions = [.atomic, .completeFileProtection]

    /// The folder, made when it is not there, of this user only, with complete protection (a folder that was there
    /// takes it too) and out of backups. nil when it cannot be made.
    @discardableResult
    func folder(_ url: URL) -> URL? {
        do {
            try files.makeFolder(url, [.posixPermissions: 0o700, .protectionKey: Self.protection])
            try files.protect(url, Self.protection)
            try Self.outOfBackups(url)
            return url
        } catch {
            return nil
        }
    }

    /// **The one way m4 writes a file**: its folder by `folder`, then the file whole, with complete protection.
    func write(_ data: Data, to file: URL) throws {
        guard folder(file.deletingLastPathComponent()) != nil else { throw CocoaError(.fileWriteUnknown) }
        try files.write(data, file, Self.writing)
    }

    /// What a read of the file system gives: its value; `gone` for a file that is not there; `notNow` for any other
    /// failure (a locked phone, a refusal, an I/O error) and for a kept file that does not decode (a later build's
    /// form, after a downgrade), after which the file and what it names stay and the next start reads it again.
    enum Kept<Value> {
        case value(Value)
        case gone
        case notNow
    }

    func read<Value: Decodable>(_ type: Value.Type, _ file: URL) -> Kept<Value> {
        let data: Data
        do {
            data = try files.read(file)
        } catch where Self.missing(error) {
            return .gone
        } catch {
            return .notNow
        }
        guard let value = try? JSONDecoder().decode(Value.self, from: data) else {
            Self.saidOnce(file)
            return .notNow
        }
        return .value(value)
    }

    private static let said = Mutex<Set<String>>([])
    private static let log = Logger(subsystem: "com.founderizer.mobile", category: "member-links")

    /// One line in the system's log for a kept file that does not decode, once for each file in a run of the app.
    static func saidOnce(_ file: URL) {
        guard said.withLock({ $0.insert(file.lastPathComponent + file.deletingLastPathComponent().lastPathComponent).inserted })
        else { return }
        log.error("a kept file of a member link does not decode; it stays: \(file.lastPathComponent, privacy: .public)")
    }

    /// The names in a folder: none for a folder that is not there.
    func list(_ folder: URL) -> Kept<[String]> {
        do {
            return .value(try files.list(folder))
        } catch where Self.missing(error) {
            return .value([])
        } catch {
            return .notNow
        }
    }

    /// Whether a file is there: `.value(false)` only when the system says that it is not.
    func exists(_ file: URL) -> Kept<Bool> {
        do {
            try files.stat(file)
            return .value(true)
        } catch where Self.missing(error) {
            return .value(false)
        } catch {
            return .notNow
        }
    }

    /// True for the system's "no such file", and for nothing else.
    static func missing(_ error: any Error) -> Bool {
        if let error = error as? CocoaError {
            return [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code)
        }
        let ns = error as NSError
        return ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT)
    }

    /// The file or folder is in no backup (`isExcludedFromBackupKey`; for a folder, with all that it holds).
    static func outOfBackups(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var marked = url
        try marked.setResourceValues(values)
    }

    /// **The first start of this install**: with no marker, the keychain still holds what an earlier install of the app
    /// left (iOS keeps an app's keychain items when the app is deleted), and the owner's old seal key goes when the phone
    /// has no hub. The keys and seal keys of an earlier install's links are not this step's: no folder names them, so
    /// the start's sweep (`CompanyLinks.open`) removes them, and it keeps the keys of each link whose folder is there,
    /// also of one made after a start whose marker write failed (that start was no first start, and the next one is).
    /// The marker is written first, and nothing goes unless it was written. With the marker, nothing goes, and nothing
    /// goes either while the system cannot say whether the marker is there. True when it was a first start.
    @discardableResult
    func firstStart(ownerSeal: SealKey, hasHub: Bool) -> Bool {
        guard case .value(false) = exists(marker), (try? write(Data("1\n".utf8), to: marker)) != nil else { return false }
        try? Self.outOfBackups(marker)
        if !hasHub { ownerSeal.remove() }
        return true
    }
}

/// **The file system as m4's store reaches it**: each call of the store's goes through one of these, so a check can
/// make one fail (a locked phone, an I/O error) or see what it asks for.
struct CompanyLinkFiles: Sendable {
    var list: @Sendable (URL) throws -> [String] = { try FileManager.default.contentsOfDirectory(atPath: $0.path) }
    var stat: @Sendable (URL) throws -> Void = { _ = try FileManager.default.attributesOfItem(atPath: $0.path) }
    var read: @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }
    var write: @Sendable (Data, URL, Data.WritingOptions) throws -> Void = { try $0.write(to: $1, options: $2) }
    var makeFolder: @Sendable (URL, [FileAttributeKey: Any]) throws -> Void = {
        try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true, attributes: $1)
    }
    var protect: @Sendable (URL, FileProtectionType) throws -> Void = {
        try FileManager.default.setAttributes([.protectionKey: $1], ofItemAtPath: $0.path)
    }
}
