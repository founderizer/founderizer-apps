import CryptoKit
import Foundation
import Security
import Synchronization

/// **The owner's access key of one fleet**: one Ed25519 SSH key, made on the owner's Mac for a fleet.
///
///   - **Its public half is a line of root's `authorized_keys`** on each Linux server of the fleet, beside the line of
///     the app's own key (`AppSSHKey`).
///   - **Its private half is in this Mac's keychain** (`OwnerAccessKeychain`) **and nowhere else.**
///
/// **No copy of the fleet carries it** (the owner's answer to Q-R01, 2 December 2026: "Remove owner-access.key from
/// backups completely", with F17: a copy holds the hub's records and the sealed vault, and after a lost Mac the way onto
/// a server is the owner's own SSH or the provider's console). A copy that an older app kept holds it as the member
/// `owner-access.key`, in plain text: a restore sends that copy to a hub without it (`OwnerAccess.withoutKey`) and takes
/// no key from it, and a rotation retires it on the servers (`OwnerAccess.rotateOwnerAccess`), which the access sweep
/// runs by itself once for each key that an older copy can hold (`OwnerAccessRenewal`).
///
/// It is not Codable, and it prints as nothing, so no log, report or crash record can carry it by accident.
public struct OwnerAccessKey: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// The comment of its `authorized_keys` line and of its key file, which says what the line is to somebody who reads
    /// a server's file.
    public static let comment = "founderizer-owner-access"
    static let kind = "ssh-ed25519"
    static let magic = Data("openssh-key-v1".utf8) + [0]

    /// The 32 bytes of the Ed25519 private key, which are all the key is.
    public let seed: Data
    let publicKey: Data

    /// The key of these 32 bytes, or nil when they are not a key.
    public init?(seed: Data) {
        guard seed.count == 32, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else { return nil }
        self.seed = Data(seed)
        publicKey = key.publicKey.rawRepresentation
    }

    /// A new key from the system's random source.
    public static func make(random: (Int) throws -> Data = AgeSeal.secureRandom) throws -> OwnerAccessKey {
        guard let key = OwnerAccessKey(seed: try random(32)) else { throw AgeSeal.Failure.random }
        return key
    }

    /// Its public half in SSH's own form: the key's kind and its 32 bytes, each with its length before it.
    var publicBlob: Data { Self.string(Data(Self.kind.utf8)) + Self.string(publicKey) }

    /// The line of `authorized_keys`: "ssh-ed25519 AAAA… founderizer-owner-access".
    public var publicLine: String { "\(Self.kind) \(publicBlob.base64EncodedString()) \(Self.comment)" }

    /// Its fingerprint as `ssh-keygen -l` prints it: "SHA256:" and the digest of the public half, in base64 with no
    /// padding. It names the key where the key itself must not be written.
    public var fingerprint: String {
        "SHA256:" + Data(SHA256.hash(data: publicBlob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// **The key as an OpenSSH private key file**, with no passphrase, which `ssh -i` takes: a step of root writes it into
    /// a new file of mode 600, in a folder of mode 700 of its own, for one call of `ssh` (`HubRootRoute.withKeyFile`), and
    /// never into a copy. The same bytes for the same key.
    public var privateFile: String {
        // The two check numbers are equal, which is all that OpenSSH asks of them. They come from the public half, so
        // the file of a key never changes.
        let check = Data(SHA256.hash(data: Data("founderizer check".utf8) + publicKey).prefix(4))
        var secret = check + check + Self.string(Data(Self.kind.utf8)) + Self.string(publicKey)
            + Self.string(seed + publicKey) + Self.string(Data(Self.comment.utf8))
        var pad: UInt8 = 1
        while secret.count % 8 != 0 { secret.append(pad); pad += 1 }
        let none = Self.string(Data("none".utf8))
        let whole = Self.magic + none + none + Self.string(Data()) + Self.number(1) + Self.string(publicBlob) + Self.string(secret)
        let text = whole.base64EncodedString()
        var lines = ["-----BEGIN OPENSSH PRIVATE KEY-----"]
        var at = text.startIndex
        while at < text.endIndex {
            let end = text.index(at, offsetBy: 70, limitedBy: text.endIndex) ?? text.endIndex
            lines.append(String(text[at..<end]))
            at = end
        }
        lines.append("-----END OPENSSH PRIVATE KEY-----")
        return lines.joined(separator: "\n") + "\n"
    }

    /// The key that an OpenSSH private key file holds, when it is one Ed25519 key with no passphrase and its two
    /// halves belong together; else nil. Nothing of the file is trusted before its own public half is made again from its
    /// private half. No step of the app reads a key file: this is the reading that the PC's reader of the same file is
    /// held to (`app/vectors/vault-seal.json`, `VaultVectorsTests`).
    public init?(privateFile text: String) {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.count >= 3, lines.first == "-----BEGIN OPENSSH PRIVATE KEY-----",
              lines.last == "-----END OPENSSH PRIVATE KEY-----",
              let whole = Data(base64Encoded: lines.dropFirst().dropLast().joined()), whole.count <= 4096,
              whole.starts(with: Self.magic) else { return nil }
        var reader = Reader(whole.dropFirst(Self.magic.count))
        guard reader.string() == Data("none".utf8), reader.string() == Data("none".utf8), reader.string() == Data(),
              reader.number() == 1, let blob = reader.string(), let secret = reader.string(), reader.isAtEnd else { return nil }
        var inner = Reader(secret)
        guard let first = inner.number(), let second = inner.number(), first == second,
              inner.string() == Data(Self.kind.utf8), let publicKey = inner.string(), publicKey.count == 32,
              let both = inner.string(), both.count == 64, both.suffix(32) == publicKey, inner.string() != nil,
              let key = OwnerAccessKey(seed: Data(both.prefix(32))), key.publicKey == publicKey, key.publicBlob == blob
        else { return nil }
        self = key
    }

    public var description: String { "OwnerAccessKey" }
    public var debugDescription: String { "OwnerAccessKey" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    /// A number as SSH writes it: four bytes, the highest first.
    static func number(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    /// Bytes as SSH writes them: their count as a number, then the bytes.
    static func string(_ bytes: Data) -> Data { number(UInt32(bytes.count)) + bytes }

    /// Reads SSH's numbers and strings out of some bytes, and gives nil past their end.
    private struct Reader {
        private var rest: Data
        init(_ data: Data) { rest = Data(data) }
        var isAtEnd: Bool { rest.isEmpty }

        mutating func number() -> UInt32? {
            guard rest.count >= 4 else { return nil }
            let value = rest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            rest = Data(rest.dropFirst(4))
            return value
        }

        mutating func string() -> Data? {
            guard let count = number(), rest.count >= Int(count) else { return nil }
            let value = Data(rest.prefix(Int(count)))
            rest = Data(rest.dropFirst(Int(count)))
            return value
        }
    }
}

/// **Where the owner's access key is kept**: in this Mac's Data Protection Keychain (`ThisDeviceOnly`, falling back to
/// `login.keychain-db` only while unprovisioned and migrating one-way once provisioned), one item for each fleet
/// (service `com.founderizer.owner-access`, account the fleet's id), the way the owner key and the recovery code are
/// kept. The app shows and logs it nowhere, and its public half goes to the fleet's servers. Beside it, while a rotation
/// is open (`OwnerAccess.rotateOwnerAccess`), the key before it (`aside`), and the fingerprints of the keys that a
/// rotation retired (`retired`), which no rotation of this Mac takes again.
public enum OwnerAccessKeychain {
    public static let item = FleetKeychainItem(service: "com.founderizer.owner-access", label: "owner access key")
    public static let aside = FleetKeychainItem(service: "com.founderizer.owner-access-aside", label: "owner access key aside")
    public static let retired = FleetKeychainItem(service: "com.founderizer.owner-access-retired", label: "retired owner access keys")

    /// The key this Mac keeps for the fleet, or nil.
    public static func key(fleet: String) -> OwnerAccessKey? {
        item.read(fleet: fleet).flatMap { OwnerAccessKey(seed: $0) }
    }

    /// The key this Mac keeps for the fleet, made and kept now **only when the keychain says that none is there**
    /// (`FleetKeychainItem.held`): a read that fails now throws and keeps the key, because a new one would leave the old
    /// key's line on every server with no key on this Mac to retire it (the Door area's read of 24 November 2026; the
    /// sweep calls this each round). It is read back before it is returned, because a key that is not kept would be a
    /// line on the servers that nothing can retire. `made` is told of a key that it made now, which no copy of an older
    /// app can hold (`OwnerAccessRenewal.keepClean`).
    public static func kept(fleet: String, made: (OwnerAccessKey) -> Void = { _ in }) throws -> OwnerAccessKey {
        let read = item.lookup(fleet: fleet)
        switch item.held(read, decode: { OwnerAccessKey(seed: $0) }) {
        case .value(let key): return key
        case .notNow(let failure): throw failure
        case .none: try item.mayMake(read)
        }
        let key = try OwnerAccessKey.make()
        try keep(key, fleet: fleet)
        made(key)
        return key
    }

    /// Keeps this key for the fleet, in place of any earlier one, and reads it back.
    public static func keep(_ key: OwnerAccessKey, fleet: String) throws {
        try item.keep(key.seed, fleet: fleet)
        guard Self.key(fleet: fleet) == key else { throw FleetKeychainItem.Failure(label: item.label, status: errSecItemNotFound) }
    }

    /// The key before the active one while a rotation is open, or nil **only when the keychain says that none is there**
    /// (`FleetKeychainItem.held`). A read that fails now (a locked keychain, a refusal, data that is no key) throws: a
    /// rotation that took it for none would put a new key over the open one, and the old key, the one of the older
    /// copies, would stay on each server that the open rotation had not ended (the validators' read of round 2,
    /// 2 December 2026).
    public static func asideKey(fleet: String) throws -> OwnerAccessKey? {
        try heldKey(aside, fleet: fleet)
    }

    /// The active key, or nil **only when the keychain says that none is there** (`FleetKeychainItem.held`), and a throw
    /// for every other answer: the rotation reads it once with this, so a read that fails now never takes an open
    /// rotation for none (the first reader's low point 1 of round 3).
    public static func activeKey(fleet: String) throws -> OwnerAccessKey? {
        try heldKey(item, fleet: fleet)
    }

    /// The key that `slot` holds for the fleet, nil only when the keychain says that none is there, and a throw for
    /// every other answer.
    static func heldKey(_ slot: FleetKeychainItem, fleet: String) throws -> OwnerAccessKey? {
        switch slot.held(slot.lookup(fleet: fleet), decode: { OwnerAccessKey(seed: $0) }) {
        case .value(let key): return key
        case .none: return nil
        case .notNow(let failure): throw failure
        }
    }

    /// Keeps the key before the active one, and reads it back.
    public static func keepAside(_ key: OwnerAccessKey, fleet: String) throws {
        try aside.keep(key.seed, fleet: fleet)
        guard try asideKey(fleet: fleet) == key else {
            throw FleetKeychainItem.Failure(label: aside.label, status: errSecItemNotFound)
        }
    }

    /// The rotation ended on every server: the key before it goes.
    public static func clearAside(fleet: String) throws {
        try aside.delete(fleet: fleet)
    }

    /// The fingerprints of the keys of the fleet that a rotation retired, or none when the keychain says that it holds no
    /// list. A read that fails now throws: a list taken for empty would let a rotation take a retired key as its new
    /// one, and leave an earlier retired key's line out of its prune.
    public static func retiredFingerprints(fleet: String) throws -> Set<String> {
        switch retired.lookup(fleet: fleet) {
        case .success(let data):
            guard let text = String(data: data, encoding: .utf8) else {
                throw FleetKeychainItem.Failure(label: retired.label, status: errSecDecode)
            }
            return fingerprints(text)
        case .failure(let failure) where failure.status == errSecItemNotFound:
            return []
        case .failure(let failure):
            throw failure
        }
    }

    /// Adds these fingerprints to the fleet's retired ones. A keychain that cannot be read now throws, and nothing is
    /// written over the list that it holds.
    public static func recordRetired(_ added: Set<String>, fleet: String) throws {
        let valid = Set(added.filter { $0.hasPrefix("SHA256:") && !$0.contains(where: \.isNewline) })
        guard !valid.isEmpty else { return }
        let held = try retiredFingerprints(fleet: fleet)
        guard !held.isSuperset(of: valid) else { return }
        try retired.keep(Data((held.union(valid).sorted().joined(separator: "\n") + "\n").utf8), fleet: fleet)
    }

    private static func fingerprints(_ text: String) -> Set<String> {
        Set(text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("SHA256:") })
    }
}

/// **A hub's copy that passed the form check** (`OwnerAccess.checkHubForm`): its file, and what the file was when it
/// passed (its device, file number, size and time of change). Only the check makes one.
public struct HubCopy: Sendable {
    public let file: URL
    let identity: [Int]?

    /// **The file to keep**: the one that passed the form check, while it is still that file, else it throws and the
    /// caller keeps and confirms nothing (the validator's S1 of 26 November 2026). It is the hub's copy as the hub wrote
    /// it: no step of this app adds a member to a copy (Q-R01).
    public func unchanged() throws -> URL {
        guard Self.identity(of: file) == identity else {
            throw FleetCopyError.cannotKeep(RestoreError.notACopy.errorDescription ?? "")
        }
        return file
    }

    /// What a file is now, or nil when it cannot be read: a link is read as itself, never followed.
    static func identity(of file: URL) -> [Int]? {
        var info = stat()
        guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return [Int(info.st_dev), Int(info.st_ino), Int(info.st_size), Int(info.st_mtimespec.tv_sec),
                Int(info.st_mtimespec.tv_nsec), Int(info.st_ctimespec.tv_sec), Int(info.st_ctimespec.tv_nsec)]
    }
}

/// **The access key on the fleet's servers, and its name in an older copy.** A copy that this app keeps is the hub's own
/// file, in the one form that a hub writes, which holds no member of the key's name (`checkHubForm`). A copy that an
/// older app kept holds the key as the member `owner-access.key`; such a copy goes to a hub without it (`withoutKey`).
public enum OwnerAccess {
    /// The name of the key's member in a copy that an older app kept.
    public static let member = "owner-access.key"

    /// **The fleet of a copy, and nothing else of its manifest** (the audit's finding 1, 24 November 2026): only
    /// `fleet_id` is read, from `fleet.json` (at most 1 MiB), and it must be a fleet's id: 1 to 64 lowercase hex
    /// characters.
    static func fleet(of copy: URL) throws -> String {
        struct Fleet: Decodable { let fleet_id: String }
        let fleet: String
        do {
            let manifest = try ZipArchive.member(FleetManifest.manifestMember, in: copy, limit: 1 << 20)
            fleet = try JSONDecoder().decode(Fleet.self, from: manifest).fleet_id
        } catch {
            throw RestoreError.notACopy
        }
        guard !fleet.isEmpty, fleet.count <= 64, fleet.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
            throw RestoreError.notACopy
        }
        return fleet
    }

    /// Whether a member's name is the key's: the copy's own top level (a name whose other parts are only "." or empty,
    /// split at / and \\), in any case, read to its first NUL as unzip and ditto write it. That is the member that an
    /// older app wrote and that a reader of the copy writes as the file `owner-access.key`; a file of that name in a
    /// folder, such as an agent's skill file under config/skills, is another file (the Door area's read of 25 November
    /// 2026).
    public static func isKey(_ name: String) -> Bool {
        // By Unicode scalars, not by characters: a mark or a Prepend scalar next to a / would join it into one
        // character, and a split by characters would not see that /.
        var parts: [String] = []
        var part = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            if scalar == "\0" { break }
            if scalar == "/" || scalar == "\\" {
                parts.append(String(part))
                part = String.UnicodeScalarView()
            } else {
                part.append(scalar)
            }
        }
        parts.append(String(part))
        // The whole name resolved as ditto (Finder's Archive Utility) resolves it: "" and "." go, ".." takes the part
        // before it and stops at the top. The key is a name whose first part left is the key's, folded as this Mac's
        // disk folds names ("owner-acceß.key", the long s): the file itself, or a folder of that name.
        // A drive letter first ("C:", "C:\\") goes too, as bsdtar takes it away.
        if let drive = parts.first?.unicodeScalars, drive.count >= 2,
           CharacterSet.letters.contains(drive[drive.startIndex]), drive[drive.index(after: drive.startIndex)] == ":" {
            parts[0] = String(String.UnicodeScalarView(drive.dropFirst(2)))
        }
        var left: [String] = []
        for part in parts where !part.isEmpty && part != "." {
            if part == ".." { _ = left.popLast() } else { left.append(part) }
        }
        guard let first = left.first else { return false }
        return first.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) == member
    }

    /// **The copy as it goes to a hub: without the fleet's access key**, which is root on every server of the fleet and
    /// which no hub ever holds. A copy that this app keeps now holds no key; one that an older app kept holds it as
    /// `owner-access.key`. nil when the copy carries no member of that name and not this fleet's own key file
    /// (`known`, this Mac's keychain) anywhere in its bytes: it goes as it is. Else a new file, mode 600, in a new folder of
    /// this app's own, mode 700, which the caller removes: the copy without those members (`ZipArchive.copy`, which only
    /// reads the copy). It counts only when it holds every other member and no key member, when one key member ended
    /// where the directory starts (where an older app wrote the key: a hub that crafted its copy could hide that entry
    /// behind one of its own and cover its bytes with another member's extra field — the Door area's read of 25
    /// November 2026), and when the file holds neither the key members' bytes nor this fleet's own key file, anywhere.
    /// Else nothing goes: a `RestoreError`, `notACopy` for a file that is not a copy this app reads or wrote (a key
    /// member inside one would go with it), `cannotRead` for a file it could not read or write, such as a full disk.
    public static func withoutKey(_ copy: URL,
                                  known: (String) -> OwnerAccessKey? = { OwnerAccessKeychain.key(fleet: $0) }) throws -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("founderizer-restore-" + UUID().uuidString)
        do {
            let names = try ZipArchive.names(in: copy)
            let keys = names.filter(isKey)
            let fleetKey = (try? fleet(of: copy)).flatMap { known($0) }.map { Data($0.privateFile.utf8) }
            guard !keys.isEmpty else {
                // The fleet's own key file under another name is no copy that this app or an older one made.
                if let fleetKey, try holds(copy, any: [fleetKey]) { throw ZipArchive.Trouble.damaged }
                return nil
            }
            let secrets = try keys.map { try ZipArchive.member($0, in: copy, limit: 64 << 10) }.filter { !$0.isEmpty }
                + (fleetKey.map { [$0] } ?? [])
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let made = folder.appendingPathComponent("copy.zip")
            let (gone, atDirectory) = try ZipArchive.copy(copy, to: made, without: isKey)
            guard gone == keys, atDirectory, try ZipArchive.names(in: made) == names.filter({ !isKey($0) }),
                  try !holds(made, any: secrets) else { throw ZipArchive.Trouble.damaged }
            return made
        } catch {
            try? FileManager.default.removeItem(at: folder)
            if let error = error as? RestoreError { throw error }
            if error is ZipArchive.Trouble { throw RestoreError.notACopy }
            throw RestoreError.cannotRead(error.localizedDescription)
        }
    }

    /// **A hub's copy that the owner may keep** (`CopyKeeper`, `HealthView`): it must be in the one form that a hub writes
    /// (`HubCopyForm`, the owner tools' check), else it throws, and the caller keeps and confirms nothing. A hub that hides
    /// a member in a gap, after the last one, inside a member after its deflate stream ends, or behind a second directory
    /// could else make a reader of the kept copy (ditto, unzip) write a file of its own; and a member of the key's name
    /// is refused, never stripped, so no copy that a hub planted a key in stays with the owner (the validator's read of 25
    /// November 2026). It inflates the whole copy: call it off the main actor.
    @discardableResult
    public static func checkHubForm(_ copy: URL) throws -> HubCopy {
        let before = HubCopy.identity(of: copy)
        guard before != nil, HubCopyForm.fault(copy.path) == nil, HubCopy.identity(of: copy) == before else {
            throw FleetCopyError.cannotKeep(RestoreError.notACopy.errorDescription ?? "")
        }
        return HubCopy(file: copy, identity: before)
    }

    /// Whether the file holds any of these byte strings anywhere, read a mebibyte at a time.
    static func holds(_ file: URL, any needles: [Data]) throws -> Bool {
        guard let longest = needles.map(\.count).max(), longest > 0 else { return false }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var carry = Data()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            let window = carry + chunk
            if needles.contains(where: { window.range(of: $0) != nil }) { return true }
            carry = Data(window.suffix(longest - 1))
        }
        return false
    }

    /// What `install`'s program prints once the key's line is in the file.
    public static let inPlace = "founderizer-owner-access-in-place"
    /// Where root keeps the keys that it logs in with, on every system that the installers take.
    public static let rootKeys = "/root/.ssh/authorized_keys"

    /// **The program that puts the key's public half on one Linux server of the fleet**, for root there: its line goes
    /// into root's `authorized_keys`, once, after a file that may not end with a new line, and nothing else in the file
    /// changes. It prints `inPlace` when the line is there, also when it was there before.
    public static func install(_ key: OwnerAccessKey, file: String = rootKeys) -> String {
        install(line: key.publicLine, file: file)
    }

    /// The same program for any one line of `authorized_keys` (the hub's root route puts the line of this Mac's own
    /// key there with it, `HubRootRoute`), which prints `mark` when the line is there.
    public static func install(line: String, file: String = rootKeys, mark: String = inPlace) -> String {
        let line = InstallPlan.quote(line), file = InstallPlan.quote(file)
        return "f=\(file); umask 077; mkdir -p \"$(dirname \"$f\")\"; touch \"$f\"; "
            + "grep -qxF \(line) \"$f\" || { [ -z \"$(tail -c1 \"$f\")\" ] || echo >> \"$f\"; "
            + "printf '%s\\n' \(line) >> \"$f\"; }; grep -qxF \(line) \"$f\" && echo \(mark)"
    }

    /// Whether the program's output says that the line is in place.
    public static func isInPlace(_ output: String, mark: String = inPlace) -> Bool {
        output.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces) == mark }
    }

    /// The list of the keys that a rotation retired on a server, and the lock of root's keys there, both in root's key
    /// folder (`remoteRotateScript`).
    static let retiredList = ".founderizer-retired-keys"
    static let keysLock = ".founderizer-keys.lock"

    /// **A program that puts a line into root's keys, held to the rules of the rotation on the server** (the validators'
    /// N1 and S4 of 2 December 2026): before `program` runs, it holds `flock` on `.founderizer-keys.lock` beside `file`,
    /// as the rotation's own program does, so that neither writes over the other's change; and it puts in no line of a
    /// key that the server's `.founderizer-retired-keys` names, but prints `retired_key_refused:` and the key's
    /// fingerprint and ends with 12. So a Mac whose keychain still holds a key that a rotation retired (one restored from
    /// Time Machine, or a second Mac's older keychain) puts no line of that key back. `line` is the public line that
    /// `program` puts in; a line whose key cannot be read is checked against no list. A system with no `flock` program
    /// runs it with no lock: util-linux has it, and each Linux system that the installers take has util-linux. The access
    /// sweep (`installGuarded`) and the hub's root route (`HubRootRoute`) send it; `install` alone stays the program of
    /// the PC's vector (`app/vectors/remote-root.json`), which the PC's access line (`AccessLine.cs`) still sends.
    public static func guarded(_ program: String, line: String, file: String = rootKeys) -> String {
        let folder = (file as NSString).deletingLastPathComponent
        var text = "umask 077; mkdir -p \(InstallPlan.quote(folder)) && exec 9>>\(InstallPlan.quote(folder + "/" + keysLock))"
            + " || exit 13; if command -v flock >/dev/null 2>&1; then flock 9 || exit 13; fi; "
        if let named = fingerprint(ofLine: line) {
            text += "if grep -qxF \(InstallPlan.quote(named)) \(InstallPlan.quote(folder + "/" + retiredList)) 2>/dev/null; "
                + "then echo \(InstallPlan.quote(retiredRefusedPrefix + named)); exit 12; fi; "
        }
        return text + program
    }

    /// **The access sweep's program for one server**: `install`, held to the rules of the rotation (`guarded`).
    public static func installGuarded(_ key: OwnerAccessKey, file: String = rootKeys) -> String {
        guarded(install(key, file: file), line: key.publicLine, file: file)
    }

    /// The fingerprint of the key of one public line ("<kind> <base64> [comment]") as `ssh-keygen -l` prints it, or nil
    /// for a line whose key cannot be read. For a line of the owner's access key it is the key's own `fingerprint`.
    public static func fingerprint(ofLine line: String) -> String? {
        let words = line.split(separator: " ")
        guard words.count >= 2, let blob = Data(base64Encoded: String(words[1])), !blob.isEmpty else { return nil }
        return "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    // MARK: - The rotation of the key on the fleet's servers

    public enum RotationError: Error, Equatable, Sendable {
        /// This Mac keeps no key for the fleet.
        case missingCurrentKey
        /// The new key is the active one.
        case sameKey
        /// The new key is one that a rotation retired, on this Mac or on a server.
        case retiredKey(String)
        /// A rotation to this key is open: it ends first, to the same key.
        case pending(String)
        /// A rotation of the fleet's key runs on this Mac already.
        case busy
        /// No server was named: a new key would leave the old line on every server.
        case noHosts
    }

    public struct RotationOutcome: Equatable, Sendable {
        public let ok: Bool
        public let activeFingerprint: String
        public let retiredFingerprint: String
        public let completedHosts: [String]
        public let failedHosts: [String: String]
        public let asideKept: Bool

        public init(ok: Bool, activeFingerprint: String, retiredFingerprint: String,
                    completedHosts: [String], failedHosts: [String: String], asideKept: Bool) {
            self.ok = ok
            self.activeFingerprint = activeFingerprint
            self.retiredFingerprint = retiredFingerprint
            self.completedHosts = completedHosts
            self.failedHosts = failedHosts
            self.asideKept = asideKept
        }
    }

    /// Root's key folder on every system that the installers take.
    public static let rootSSHDir = "/root/.ssh"
    /// The program of phase 2a, and what it prints for root: `HubRootRoute`'s probe.
    static let verifyProbe = "echo founderizer-root=$(id -u)"
    static let verifyRootMark = "founderizer-root=0"
    static let appendedPrefix = "founderizer-rotate-appended:"
    static let prunedPrefix = "founderizer-rotate-pruned:"
    static let retiredRefusedPrefix = "retired_key_refused:"
    /// The fleets whose key this Mac rotates now: one rotation of a fleet at a time (the second reader's 4).
    private static let rotating = Mutex<Set<String>>([])

    /// **The program of phases 1 and 2b on one server**, which `python3 -I -` runs as root there, from its standard
    /// input (Python 3.10, its standard library only): `append <folder> <new line>` puts the new key's line into
    /// `authorized_keys`, and `prune <folder> <new line> <fingerprint>...` records the fingerprints in
    /// `.founderizer-retired-keys` and then takes out every line that names one of those keys anywhere (its key, a
    /// `cert-authority` line, a quoted option). Both:
    ///   - refuse a parent or key folder that is a link, not root's, or writable by its group or by others, and a file
    ///     there that is a link, not a plain file, not root's, or a second name of another file;
    ///   - hold `flock` on `.founderizer-keys.lock` for the read and the write, and write a new file of mode 600, synced,
    ///     then renamed over the old one, with every other line byte for byte;
    ///   - refuse a new key that `.founderizer-retired-keys` names (`retired_key_refused:`, exit 12), and a new key that
    ///     another line names already in another form (with options of its own, which a plain line beside it would
    ///     widen).
    /// `prune` also refuses when the new key's own line is not there, so no prune takes the session's last way in.
    static let remoteRotateScript = #"""
import base64, fcntl, hashlib, os, re, secrets, stat, sys

HEAD = b"\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20"
KEYS, LEDGER, LOCK = "authorized_keys", ".founderizer-retired-keys", ".founderizer-keys.lock"
MOST = 1 << 20
TOKEN = re.compile(rb"(?<![A-Za-z0-9+/=])[A-Za-z0-9+/]{68}(?![A-Za-z0-9+/=])")


def fingerprint(blob):
    return "SHA256:" + base64.b64encode(hashlib.sha256(blob).digest()).decode("ascii").rstrip("=")


def named(row):
    found = set()
    for token in TOKEN.findall(row):
        blob = base64.b64decode(token)
        if blob.startswith(HEAD):
            found.add(fingerprint(blob))
    return found


def rows(data):
    out = data.split(b"\n")
    if out[-1] == b"":
        out.pop()
    return out


mode, place, line, retire = sys.argv[1], sys.argv[2], sys.argv[3], set(sys.argv[4:])
parts = line.split(" ")
try:
    blob = base64.b64decode(parts[1], validate=True) if len(parts) == 3 else b""
except ValueError:
    blob = b""
if (len(parts) != 3 or parts[0] != "ssh-ed25519" or parts[2] != "founderizer-owner-access" or len(blob) != 51
        or not blob.startswith(HEAD) or base64.b64encode(blob).decode("ascii") != parts[1]):
    sys.exit("refused_line")
new, canon = fingerprint(blob), line.encode("ascii")
if (mode not in ("append", "prune") or (mode == "prune") != bool(retire) or new in retire
        or not all(entry.startswith("SHA256:") and "\n" not in entry for entry in retire)):
    sys.exit("refused_arguments")
me = os.geteuid()


def private(info, what):
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != me or info.st_mode & 0o022:
        sys.exit("refused_" + what)


place = os.path.abspath(place)
try:
    private(os.lstat(os.path.dirname(place)), "parent")
    if mode == "append" and not os.path.lexists(place):
        os.mkdir(place, 0o700)
    private(os.lstat(place), "folder")
    folder = os.open(place, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
except OSError as error:
    sys.exit("refused_folder: " + str(error.strerror))
private(os.fstat(folder), "folder")


def opened(name, flags):
    try:
        fd = os.open(name, flags | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=folder)
    except FileNotFoundError:
        return None
    except OSError as error:
        sys.exit("refused_file: " + name + ": " + str(error.strerror))
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != me or info.st_nlink != 1:
        os.close(fd)
        sys.exit("refused_file: " + name)
    return fd


def read(name):
    fd = opened(name, os.O_RDONLY)
    if fd is None:
        return b""
    try:
        data = b""
        while len(data) <= MOST:
            part = os.read(fd, 65536)
            if not part:
                return data
            data += part
        sys.exit("refused_file: " + name + " is too large")
    finally:
        os.close(fd)


def write(name, data):
    temporary = ".%s.%s" % (name, secrets.token_hex(8))
    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
    try:
        os.fchmod(fd, 0o600)
        view = memoryview(data)
        while view:
            view = view[os.write(fd, view):]
        os.fsync(fd)
    except BaseException:
        os.close(fd)
        os.unlink(temporary, dir_fd=folder)
        raise
    os.close(fd)
    os.replace(os.path.join(place, temporary), os.path.join(place, name))     # macOS's Python renames by path only
    try:
        os.fsync(folder)
    except OSError:
        pass


lock = opened(LOCK, os.O_RDWR | os.O_CREAT)
fcntl.flock(lock, fcntl.LOCK_EX)
ledger = {entry.strip().decode("ascii", "replace") for entry in rows(read(LEDGER))}
ledger = {entry for entry in ledger if entry.startswith("SHA256:")}
if new in ledger:
    print("retired_key_refused:" + new)
    sys.exit(12)
keys = rows(read(KEYS))
if any(new in named(row) and row != canon for row in keys):
    sys.exit("refused_new_key_on_another_line")
if mode == "append":
    if canon not in keys:
        write(KEYS, b"".join(row + b"\n" for row in keys + [canon]))
    print("founderizer-rotate-appended:" + new)
else:
    if canon not in keys:
        sys.exit("refused_missing_new_key")
    if not ledger >= retire:
        write(LEDGER, "".join(entry + "\n" for entry in sorted(ledger | retire)).encode("ascii"))
    kept = [row for row in keys if not named(row) & retire]
    if kept != keys:
        write(KEYS, b"".join(row + b"\n" for row in kept))
    print("founderizer-rotate-pruned:" + new)
"""#

    /// The command of phase 1 or 2b on a server: `python3 -I -`, which takes `remoteRotateScript` on its standard input,
    /// and its arguments, each quoted.
    static func remoteRotateCommand(mode: String, sshDir: String, newPublicLine: String,
                                    retireFingerprints: [String] = []) -> String {
        (["/usr/bin/python3", "-I", "-"] + ([mode, sshDir, newPublicLine] + retireFingerprints).map(InstallPlan.quote))
            .joined(separator: " ")
    }

    /// **The rotation of the fleet's access key on its Linux servers**, in two phases on each of `hosts` (the servers
    /// whose root holds the old key's line):
    ///   - **Phase 1, append**: logged in with the old key (or with the new one, on a server that a rotation before this
    ///     one finished), the new key's line goes into root's `authorized_keys` (`remoteRotateScript`).
    ///   - **Phase 2a, check**: a login with **the new key alone** (`IdentitiesOnly`) must answer as root.
    ///   - **Phase 2b, prune**: only then, over the new key, the old key's fingerprint goes into the server's
    ///     `.founderizer-retired-keys`, and every line that names the old key goes out.
    ///
    /// The new key is active on this Mac from the start, and the old one stays in `aside` until every server finished,
    /// so a server that did not is reached at the next call, which ends the same rotation and takes no other new key
    /// (`RotationError.pending`). `unreached` names the servers of the fleet that the caller could name no connection
    /// for now (`OwnerAccessRenewal`): each counts as one that did not finish, so the rotation stays open. Once all
    /// finished, the old key's fingerprint is retired on this Mac too, and `aside` goes. A key that this Mac or a server
    /// retired is never the new key again, and a prune takes out the lines of each key that this Mac retired before too,
    /// so a line that an earlier rotation missed goes as well. A keychain that cannot say now which key is active, whether
    /// a key is aside, or which keys are retired, throws before anything changes. One rotation of a fleet at a time.
    public static func rotateOwnerAccess(
        fleet: String,
        hosts: [InstallTarget],
        unreached: [String: String] = [:],
        newKey: OwnerAccessKey? = nil,
        sshDir: String = rootSSHDir,
        readActive: @Sendable (String) throws -> OwnerAccessKey? = OwnerAccessKeychain.activeKey,
        keepActive: @Sendable (OwnerAccessKey, String) throws -> Void = OwnerAccessKeychain.keep,
        readAside: @Sendable (String) throws -> OwnerAccessKey? = OwnerAccessKeychain.asideKey,
        keepAside: @Sendable (OwnerAccessKey, String) throws -> Void = OwnerAccessKeychain.keepAside,
        clearAside: @Sendable (String) throws -> Void = OwnerAccessKeychain.clearAside,
        readRetired: @Sendable (String) throws -> Set<String> = OwnerAccessKeychain.retiredFingerprints,
        recordRetired: @Sendable (Set<String>, String) throws -> Void = OwnerAccessKeychain.recordRetired,
        connect: @Sendable (_ target: InstallTarget, _ key: OwnerAccessKey, _ command: String, _ stdin: Data?) async
            -> (status: Int32, output: String)?
    ) async throws -> RotationOutcome {
        guard !hosts.isEmpty else { throw RotationError.noHosts }
        guard rotating.withLock({ $0.insert(fleet).inserted }) else { throw RotationError.busy }
        defer { rotating.withLock { _ = $0.remove(fleet) } }
        let retired = try readRetired(fleet)
        if let newKey, retired.contains(newKey.fingerprint) { throw RotationError.retiredKey(newKey.fingerprint) }

        let oldKey: OwnerAccessKey
        let targetKey: OwnerAccessKey
        // Only a keychain that says that no key is aside lets a new rotation start: a read that fails throws here, and
        // the open rotation stays as it is (the validators' read of round 2). Each slot is read once, so a read of the
        // active key that fails and one after it that works never start a new rotation over the open one.
        let heldAside = try readAside(fleet)
        let active = try readActive(fleet)
        if let heldAside, let active, heldAside != active {
            // A rotation to `active` is open. Another new key now would leave a server that took `active` and pruned
            // `aside` with a key that no slot of this Mac keeps (the validators' B3 and 4).
            if let newKey, newKey != active { throw RotationError.pending(active.fingerprint) }
            oldKey = heldAside
            targetKey = active
        } else {
            guard let current = active else { throw RotationError.missingCurrentKey }
            let next = try newKey ?? OwnerAccessKey.make()
            guard next != current else { throw RotationError.sameKey }
            try keepAside(current, fleet)
            try keepActive(next, fleet)
            oldKey = current
            targetKey = next
        }
        guard !retired.contains(targetKey.fingerprint) else { throw RotationError.retiredKey(targetKey.fingerprint) }

        let script = Data(remoteRotateScript.utf8)
        let append = remoteRotateCommand(mode: "append", sshDir: sshDir, newPublicLine: targetKey.publicLine)
        let prune = remoteRotateCommand(mode: "prune", sshDir: sshDir, newPublicLine: targetKey.publicLine,
                                        retireFingerprints: [oldKey.fingerprint] + retired.subtracting([oldKey.fingerprint]).sorted())
        func says(_ answer: (status: Int32, output: String)?, _ line: String) -> Bool {
            guard let answer, answer.status == 0 else { return false }
            return answer.output.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces) == line }
        }

        var completed: [String] = []
        var failed: [String: String] = [:]
        for host in hosts {
            let label = "\(host.host):\(host.port)"
            var appended = await connect(host, oldKey, append, script)
            if !says(appended, appendedPrefix + targetKey.fingerprint) {
                // A server that a rotation before this one finished takes the new key and no longer the old one.
                if let again = await connect(host, targetKey, append, script), again.status == 0 { appended = again }
            }
            if let output = appended?.output, output.split(whereSeparator: \.isNewline)
                .contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(retiredRefusedPrefix) }) {
                throw RotationError.retiredKey(targetKey.fingerprint)
            }
            guard says(appended, appendedPrefix + targetKey.fingerprint) else {
                let said = appended?.output.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                failed[label] = said.isEmpty ? (appended == nil ? "unreachable" : "phase1_append_failed") : said
                continue
            }
            guard says(await connect(host, targetKey, verifyProbe, nil), verifyRootMark) else {
                failed[label] = "phase2_verify_failed"
                continue
            }
            guard says(await connect(host, targetKey, prune, script), prunedPrefix + targetKey.fingerprint) else {
                failed[label] = "phase2_prune_failed"
                continue
            }
            completed.append(label)
        }
        for (server, why) in unreached where failed[server] == nil { failed[server] = why }

        guard failed.isEmpty else {
            return RotationOutcome(ok: false, activeFingerprint: targetKey.fingerprint,
                                   retiredFingerprint: oldKey.fingerprint, completedHosts: completed,
                                   failedHosts: failed, asideKept: true)
        }
        // Retired first, then `aside` goes: a failure between them leaves the rotation open, and the next call ends it.
        try recordRetired([oldKey.fingerprint], fleet)
        try clearAside(fleet)
        return RotationOutcome(ok: true, activeFingerprint: targetKey.fingerprint, retiredFingerprint: oldKey.fingerprint,
                               completedHosts: completed, failedHosts: [:], asideKept: false)
    }
}

#if os(macOS)
extension OwnerAccess {
    /// `rotateOwnerAccess` over this Mac's own `ssh`: each key from a file of mode 600 in a folder of mode 700 of its own
    /// for one call (`HubRootRoute.withKeyFile`), in app mode as root (`HubRootRoute.arguments`: that key alone with
    /// `IdentitiesOnly`, no configuration file, `BatchMode` and the strict host key rule).
    public static func rotateOwnerAccess(
        fleet: String,
        hosts: [InstallTarget],
        unreached: [String: String] = [:],
        newKey: OwnerAccessKey? = nil,
        run: ShellRunner = Shell.local,
        folder: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    ) async throws -> RotationOutcome {
        try await rotateOwnerAccess(fleet: fleet, hosts: hosts, unreached: unreached, newKey: newKey,
                                    connect: { target, key, command, stdin in
            let answer = try? await HubRootRoute.withKeyFile(key.privateFile, in: folder) { (file: String) async throws -> LocalShell.Answer in
                try await run("/usr/bin/ssh", HubRootRoute.arguments(target, keyFile: file, program: command), stdin, 60)
            }
            return answer.map { (status: $0.status, output: $0.output) }
        })
    }
}
#endif
