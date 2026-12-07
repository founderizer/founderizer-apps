import CryptoKit
import Foundation
import Security

/// **Where this device keeps its cloud credentials** (C4-M5, the review's C-M13: "the owner CLI and MCP path needs
/// access to the same identity").
///
/// - **iPhone**: the Data Protection Keychain only (`CloudKeychainStore`), with the key in the Secure Enclave.
/// - **Mac**: one identity of the owner's Mac for the app and for its program `founderizer-cli` (the owner's MCP
///   server and the command line), which `release.sh` signs with no entitlement. A program with no Data Protection
///   entitlement reads no item of the app's Keychain group, so a Mac's fleet starts in the Keychain only where the
///   program beside the app carries that group (`startsInKeychain`); everywhere else it starts in this user's own files
///   (`CloudFileCredentialStore`), which both read. A fleet stays in the store where it started.
/// - **Neither**: a test run, an isolated build and a copy not signed for release keep nothing and read nothing, and a
///   hub session fails closed for every cloud hub (C4-M4).
///
/// The files have the trust of `OwnerMacKey`'s key files beside them: a program of this Mac that runs as this user can
/// read them, as it reads this user's SSH keys; no other user can. The Keychain group adds that a program of this user
/// that is not signed by the team cannot use the key, and the Secure Enclave that the key never leaves the Mac. Release
/// turns that on for a Mac by giving `founderizer-cli` the app's group (`CloudKeychainStore.accessGroup`).
enum CloudSystemStore {
    static func make() -> any CloudCredentialStore {
        let keychain = CloudKeychainStore()
        #if os(macOS)
        return CloudMacStore(keychain: keychain.usable ? keychain : nil, files: CloudFileCredentialStore.system,
                             startsInKeychain: keychain.usable && programSharesKeychain())
        #else
        return keychain
        #endif
    }

    /// Whether the program beside this app (`Contents/MacOS/founderizer-cli`) is signed with the app's Keychain group.
    /// A placement, not a check of trust: wrong one way, the program fails closed; wrong the other, the keys are files.
    static func programSharesKeychain() -> Bool {
        #if os(macOS)
        let program = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/founderizer-cli")
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(program as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let entitlements = (info as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
              let groups = entitlements["keychain-access-groups"] as? [String]
        else { return false }
        return groups.contains(CloudKeychainStore.accessGroup)
        #else
        return false
        #endif
    }
}

/// **A Mac's two stores as one** (C4-M5): a fleet's record, key and certificates are in one of them, and every step of
/// that fleet goes to that one. A read asks the Keychain first and the files after it; a Keychain that cannot say is
/// an error, never a reason to read the files instead.
struct CloudMacStore: CloudCredentialStore {
    /// The Data Protection Keychain, when this process may use it.
    let keychain: (any CloudCredentialStore)?
    /// This user's files, when this process keeps any.
    let files: (any CloudCredentialStore)?
    /// Whether a new fleet starts in the Keychain: only where the app's program shares it.
    let startsInKeychain: Bool

    private var unusable: CloudFleetError {
        CloudFleetError(.keychain, "this build keeps no cloud key: only the app and its program, as they are signed for release, do")
    }

    /// The store that holds the fleet's record, or nil.
    private func holder(_ fleet: String?) throws -> (any CloudCredentialStore)? {
        guard let fleet else { return nil }
        if let keychain, try keychain.record(fleet: fleet) != nil { return keychain }
        if let files, try files.record(fleet: fleet) != nil { return files }
        return nil
    }

    /// Where a step of the fleet goes: the store that holds it, else the place of a new start.
    private func place(_ fleet: String?) throws -> any CloudCredentialStore {
        if let held = try holder(fleet) { return held }
        if startsInKeychain, let keychain { return keychain }
        if let files { return files }
        if let keychain { return keychain }
        throw unusable
    }

    func makeKey(tag: String) throws -> any CloudDeviceKey {
        try place(CloudCredentials.fleet(ofTag: tag)).makeKey(tag: tag)
    }

    func key(tag: String) throws -> (any CloudDeviceKey)? {
        try holder(CloudCredentials.fleet(ofTag: tag))?.key(tag: tag)
    }

    func keepCertificate(_ der: Data, tag: String) throws {
        try place(CloudCredentials.fleet(ofTag: tag)).keepCertificate(der, tag: tag)
    }

    func identity(tag: String, certificate der: Data) throws -> SecIdentity? {
        try holder(CloudCredentials.fleet(ofTag: tag))?.identity(tag: tag, certificate: der)
    }

    /// A key goes from both: one that was never in a store is no fault there.
    func forget(tag: String) throws {
        try keychain?.forget(tag: tag)
        try files?.forget(tag: tag)
    }

    func record(fleet: String) throws -> CloudFleetRecord? {
        if let keychain, let found = try keychain.record(fleet: fleet) { return found }
        return try files?.record(fleet: fleet)
    }

    func write(_ record: CloudFleetRecord) throws {
        try place(record.fleet).write(record)
    }

    func remove(fleet: String) throws {
        try keychain?.remove(fleet: fleet)
        try files?.remove(fleet: fleet)
    }

    /// The hold of the files, which the app and its program both read, also for a fleet in the Keychain (N2).
    func holdRenewal(fleet: String) throws -> CloudRenewalHold? {
        if let files { return try files.holdRenewal(fleet: fleet) }
        if let keychain { return try keychain.holdRenewal(fleet: fleet) }
        throw unusable
    }
}

/// **A Mac's cloud credentials in this user's own files** (C4-M5): `~/.founderizer/cloud`, a folder of mode 700 that
/// this user owns, beside `owner-keys`; in it, each file of mode 600, written whole beside its place and then moved
/// there, so no reader meets half a file:
///
/// - `<fleet>.record`: the record (`CloudFleetRecord`) as JSON;
/// - `<tag>.key`: the device key's 32 bytes in base64 (a P-256 key of this process's memory, `SoftwareCloudDeviceKey`);
/// - `<tag>.cert`: the DER of the key's certificate;
/// - `<fleet>.lock`: the lock of the fleet's renewal (`holdRenewal`), empty.
///
/// The identity of a TLS client certificate is made in memory from the two (`SecIdentityCreate`), with no Keychain. A
/// folder that is not this user's alone (another owner, a link, a mode that lets another user write) is refused, and so
/// is every file that cannot be read: a reader that cannot say throws.
public struct CloudFileCredentialStore: CloudCredentialStore {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// This user's store, or nil where nothing is kept: a test run, an isolated build, a copy not signed for release, an
    /// iPhone (`OwnerMacKey.home` is nil there).
    static var system: CloudFileCredentialStore? {
        guard let home = OwnerMacKey.home, !AppFolders.build.isolated, FleetKeychainItem.developerIDSigned else { return nil }
        return CloudFileCredentialStore(folder: AppFolders.build.clientDirectory(in: home).appendingPathComponent("cloud", isDirectory: true))
    }

    /// The most that one file of this store is read: a record with its two certificates is a few kilobytes.
    static let fileMost = 64 * 1024

    private static func refused(_ says: String) -> CloudFleetError { CloudFleetError(.keychain, says) }

    // MARK: the folder and its files

    /// Whether the folder is there, and only when it is this user's alone; it throws for one that is not.
    private func folderIsThere() throws -> Bool {
        var facts = stat()
        guard lstat(folder.path, &facts) == 0 else {
            if errno == ENOENT { return false }
            throw Self.refused("the cloud folder could not be read (\(errno))")
        }
        guard facts.st_mode & S_IFMT == S_IFDIR, facts.st_uid == geteuid(), facts.st_mode & 0o077 == 0 else {
            throw Self.refused("the cloud folder is not this user's alone")
        }
        return true
    }

    /// The file's bytes, nil when it is not there; it throws for one that cannot be read.
    private func read(_ name: String) throws -> Data? {
        guard try folderIsThere() else { return nil }
        switch KeptFile.read(folder.appendingPathComponent(name), atMost: Self.fileMost, followsLinks: false) {
        case .missing: return nil
        case .bytes(let data): return data
        case .refused(let why): throw Self.refused("the cloud file \(name) could not be read (\(why))")
        }
    }

    /// The folder, made with mode 700 when it is not there. One that is there and is not this user's alone is refused,
    /// never changed (`folderIsThere`).
    private func makeFolder() throws {
        guard try !folderIsThere() else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        _ = try folderIsThere()
    }

    /// One file, in place of anything at its name: made beside its place with mode 600 (`O_EXCL`, no link followed),
    /// then moved there, in the folder of `makeFolder`.
    private func write(_ data: Data, as name: String) throws {
        try makeFolder()
        let place = folder.appendingPathComponent(name)
        let part = folder.appendingPathComponent(".\(name).\(UUID().uuidString)")
        let handle = open(part.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard handle >= 0 else { throw Self.refused("the cloud file \(name) could not be made (\(errno))") }
        defer { unlink(part.path) }
        let written = data.withUnsafeBytes { Darwin.write(handle, $0.baseAddress, $0.count) }
        let synced = fsync(handle)
        let closed = close(handle)
        guard written == data.count, synced == 0, closed == 0, rename(part.path, place.path) == 0 else {
            throw Self.refused("the cloud file \(name) could not be written (\(errno))")
        }
    }

    private func unlinked(_ name: String) throws {
        guard try folderIsThere() else { return }
        guard unlink(folder.appendingPathComponent(name).path) == 0 || errno == ENOENT else {
            throw Self.refused("the cloud file \(name) could not be removed (\(errno))")
        }
    }

    /// A tag as `CloudCredentials.newTag` makes it, so that it names one file of this folder and nothing else.
    private static func name(tag: String, _ ending: String) throws -> String {
        guard CloudCredentials.fleet(ofTag: tag) != nil, tag.utf8.count <= 128,
              tag.utf8.allSatisfy({ CloudCSR.isLowerAlnum($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_")
                  || $0 == UInt8(ascii: "-") })
        else { throw refused("the key's tag is not in its form") }
        return tag + ending
    }

    private static func name(fleet: String, _ ending: String = ".record") throws -> String {
        guard CloudHubName.isFleet(fleet) else { throw refused("the fleet id is not in its form") }
        return fleet + ending
    }

    // MARK: keys

    public func makeKey(tag: String) throws -> any CloudDeviceKey {
        let key = SoftwareCloudDeviceKey(tag: tag)
        try write(Data(key.key.rawRepresentation.base64EncodedString().utf8), as: Self.name(tag: tag, ".key"))
        return key
    }

    public func key(tag: String) throws -> (any CloudDeviceKey)? {
        guard let data = try read(Self.name(tag: tag, ".key")) else { return nil }
        guard let raw = Data(base64Encoded: String(decoding: data, as: UTF8.self)), raw.count == 32,
              let key = try? P256.Signing.PrivateKey(rawRepresentation: raw)
        else { throw Self.refused("the cloud key \(tag) is not a P-256 key") }
        return SoftwareCloudDeviceKey(tag: tag, key: key)
    }

    // MARK: certificates and identities

    public func keepCertificate(_ der: Data, tag: String) throws {
        guard SecCertificateCreateWithData(nil, der as CFData) != nil else {
            throw CloudFleetError(.certificate, "the system did not read the certificate")
        }
        try write(der, as: Self.name(tag: tag, ".cert"))
    }

    /// The identity of the key `tag` and its kept certificate, made in this process's memory, when that certificate
    /// is exactly `der`; the system makes none for a key that is not the certificate's.
    public func identity(tag: String, certificate der: Data) throws -> SecIdentity? {
        guard let kept = try read(Self.name(tag: tag, ".cert")), kept == der,
              let device = try self.key(tag: tag) as? SoftwareCloudDeviceKey
        else { return nil }
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                         kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                                         kSecAttrKeySizeInBits as String: 256]
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let secKey = SecKeyCreateWithData(device.key.x963Representation as CFData, attributes as CFDictionary, nil)
        else { throw CloudFleetError(.certificate, "the system did not read the certificate or the key") }
        guard let identity = SecIdentityCreate(nil, certificate, secKey) else {
            throw CloudFleetError(.certificate, "the kept certificate is not of the kept key")
        }
        return identity
    }

    public func forget(tag: String) throws {
        try unlinked(Self.name(tag: tag, ".key"))
        try unlinked(Self.name(tag: tag, ".cert"))
    }

    // MARK: records

    public func record(fleet: String) throws -> CloudFleetRecord? {
        guard let data = try read(Self.name(fleet: fleet)) else { return nil }
        let record = try JSONDecoder().decode(CloudFleetRecord.self, from: data)
        guard record.fleet == fleet else { throw Self.refused("the cloud record is another fleet's") }
        return record
    }

    public func write(_ record: CloudFleetRecord) throws {
        try write(try JSONEncoder().encode(record), as: Self.name(fleet: record.fleet))
    }

    public func remove(fleet: String) throws {
        try unlinked(Self.name(fleet: fleet))
    }

    // MARK: the renewal's lock

    /// **One renewal of `fleet` on this Mac at a time** (N2): an exclusive `flock` of `<fleet>.lock` in this folder,
    /// asked for with no wait, so a renewal of the app and one of `founderizer-cli`, which read the same folder, never
    /// meet; nil while another process holds it. The file is made with mode 600 and no link followed, and must be this
    /// user's alone. The system ends the lock with its process, so a crash leaves none; the file stays, because a lock
    /// file that is removed can be locked by two processes at once.
    public func holdRenewal(fleet: String) throws -> CloudRenewalHold? {
        let name = try Self.name(fleet: fleet, ".lock")
        try makeFolder()
        let handle = open(folder.appendingPathComponent(name).path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard handle >= 0 else { throw Self.refused("the cloud file \(name) could not be opened (\(errno))") }
        var facts = stat()
        guard fstat(handle, &facts) == 0, facts.st_mode & S_IFMT == S_IFREG, facts.st_uid == geteuid(),
              facts.st_mode & 0o077 == 0
        else {
            close(handle)
            throw Self.refused("the cloud file \(name) is not this user's alone")
        }
        var locked = flock(handle, LOCK_EX | LOCK_NB)
        while locked != 0 && errno == EINTR { locked = flock(handle, LOCK_EX | LOCK_NB) }
        guard locked == 0 else {
            let failure = errno
            close(handle)
            if failure == EWOULDBLOCK { return nil }
            throw Self.refused("the cloud file \(name) could not be locked (\(failure))")
        }
        return CloudRenewalHold {
            flock(handle, LOCK_UN)
            close(handle)
        }
    }
}
