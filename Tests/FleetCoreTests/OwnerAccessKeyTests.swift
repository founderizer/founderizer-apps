import Foundation
import Security
import Testing
@testable import FleetCore

/// The owner's access key: its file, its line on a server and its rotation there, and the copies of the fleet, which
/// hold no key since the owner's answer to Q-R01 (2 December 2026): a copy that this app keeps is the hub's own, and a
/// copy that an older app kept with the key goes to a hub without it. The key's file is checked against OpenSSH's own
/// `ssh-keygen`, and copies against the system's own `unzip` and Python's `zipfile`, so neither is tested against this
/// app's reading of what this app wrote. One test at a time: the tests of a restore's file compare the folders of this
/// Mac's temporary folder before and after.
@Suite(.serialized)
struct OwnerAccessKeyTests {
    private static let seed = Data((0..<32).map { UInt8($0 * 7 + 3) })

    private func folder() throws -> URL {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("owner-access-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        return made
    }

    private func fixtureCopy(in folder: URL) throws -> URL {
        let fixture = try #require(Bundle.module.url(forResource: "copy", withExtension: "zip", subdirectory: "Fixtures"))
        let copy = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261110T120000Z.zip")
        try FileManager.default.copyItem(at: fixture, to: copy)
        return copy
    }

    /// One program of the system, to its end: its exit status and what it printed.
    private func run(_ program: String, _ arguments: [String],
                     environment: [String: String]? = nil) throws -> (status: Int32, output: String) {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: program)
        child.arguments = arguments
        if let environment { child.environment = environment }
        let pipe = Pipe()
        child.standardOutput = pipe
        child.standardError = pipe
        child.standardInput = FileHandle.nullDevice
        try child.run()
        let said = pipe.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        return (child.terminationStatus, String(decoding: said, as: UTF8.self))
    }

    /// **A copy that an older app kept**: the hub's copy with the fleet's key file as one member more, `owner-access.key`,
    /// stored, where that app wrote it: at the old directory's place, before a directory of one entry more. The copy has
    /// no zip comment, so its end record is its last 22 bytes.
    private func olderCopy(of copy: URL, key: OwnerAccessKey) throws -> URL {
        let zip = try Data(contentsOf: copy)
        func number(_ at: Int, _ length: Int) -> Int { (0..<length).reduce(0) { $0 | Int(zip[at + $1]) << (8 * $1) } }
        func bytes(_ value: Int, _ length: Int) -> Data { Data((0..<length).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        let end = zip.count - 22
        guard number(end, 4) == 0x0605_4b50 else { throw ZipArchive.Trouble.notAZip }
        let count = number(end + 10, 2), size = number(end + 12, 4), offset = number(end + 16, 4)
        let name = Data(OwnerAccess.member.utf8), data = Data(key.privateFile.utf8)
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        let facts = bytes(20, 2) + bytes(0x0800, 2) + bytes(0, 2) + bytes(0x6000, 2) + bytes(0x5D6A, 2)
            + bytes(Int(~crc), 4) + bytes(data.count, 4) + bytes(data.count, 4) + bytes(name.count, 2) + bytes(0, 2)
        let local = bytes(0x0403_4b50, 4) + facts + name + data
        let entry = bytes(0x0201_4b50, 4) + bytes(0x031E, 2) + facts + bytes(0, 6) + bytes(0o100600 << 16, 4)
            + bytes(offset, 4) + name
        let closing = bytes(0x0605_4b50, 4) + bytes(0, 4) + bytes(count + 1, 2) + bytes(count + 1, 2)
            + bytes(size + entry.count, 4) + bytes(offset + local.count, 4) + bytes(0, 2)
        let older = copy.deletingLastPathComponent().appendingPathComponent("older-" + copy.lastPathComponent)
        try (zip.prefix(offset) + local + zip.subdata(in: offset..<(offset + size)) + entry + closing).write(to: older)
        return older
    }

    // MARK: the key

    @Test func theKeysFileIsAFileOpenSSHReads() throws {
        let key = try #require(OwnerAccessKey(seed: Self.seed))
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("owner-access.key")
        try Data(key.privateFile.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        // OpenSSH makes the public half again from the private file, and it is this key's line.
        let made = try run("/usr/bin/ssh-keygen", ["-y", "-f", file.path])
        #expect(made.status == 0, "ssh-keygen said: \(made.output)")
        let parts = made.output.split(separator: " ").map(String.init)
        #expect(parts.count >= 2)
        #expect(key.publicLine.hasPrefix(parts.prefix(2).joined(separator: " ") + " "))
        #expect(key.publicLine.hasSuffix(" " + OwnerAccessKey.comment))
        // And its fingerprint is the one OpenSSH prints.
        let print = try run("/usr/bin/ssh-keygen", ["-l", "-f", file.path])
        #expect(print.status == 0)
        #expect(print.output.contains(key.fingerprint))
    }

    @Test func aFileGivesItsKeyBackAndIsTheSameFileEachTime() throws {
        let key = try #require(OwnerAccessKey(seed: Self.seed))
        #expect(OwnerAccessKey(privateFile: key.privateFile) == key)
        #expect(key.privateFile == OwnerAccessKey(seed: Self.seed)?.privateFile)
        #expect(key.privateFile.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----\n"))
        #expect(key.privateFile.hasSuffix("-----END OPENSSH PRIVATE KEY-----\n"))
        #expect(key.privateFile.split(separator: "\n").allSatisfy { $0.count <= 70 })
        let other = try OwnerAccessKey.make()
        #expect(other != key)
        #expect(OwnerAccessKey(privateFile: other.privateFile) == other)
    }

    @Test func aKeyThatOpenSSHMadeIsRead() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("made")
        let made = try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "a comment of its own", "-f", file.path])
        #expect(made.status == 0, "ssh-keygen said: \(made.output)")
        let key = try #require(OwnerAccessKey(privateFile: try String(contentsOf: file, encoding: .utf8)))
        let line = try String(contentsOf: file.appendingPathExtension("pub"), encoding: .utf8)
        #expect(line.split(separator: " ").prefix(2).joined(separator: " ")
                == key.publicLine.split(separator: " ").prefix(2).joined(separator: " "))
    }

    @Test func whatIsNoKeyOfThisKindIsNoKey() throws {
        let key = try #require(OwnerAccessKey(seed: Self.seed))
        #expect(OwnerAccessKey(seed: Data(repeating: 1, count: 31)) == nil)
        #expect(OwnerAccessKey(privateFile: "") == nil)
        #expect(OwnerAccessKey(privateFile: "not a key at all") == nil)
        #expect(OwnerAccessKey(privateFile: "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----\n") == nil)
        // The file of one key with one character of its middle changed: the two halves no longer belong together, or
        // the file no longer reads at all.
        var lines = key.privateFile.split(separator: "\n").map(String.init)
        let middle = lines.count / 2
        lines[middle] = String(lines[middle].dropFirst()) + (lines[middle].hasPrefix("A") ? "B" : "A")
        #expect(OwnerAccessKey(privateFile: lines.joined(separator: "\n") + "\n") != key)
        // A key with a passphrase is another kind of file, and so is a key of another kind.
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let locked = folder.appendingPathComponent("locked")
        #expect(try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "a passphrase", "-f", locked.path]).status == 0)
        #expect(OwnerAccessKey(privateFile: try String(contentsOf: locked, encoding: .utf8)) == nil)
        let ecdsa = folder.appendingPathComponent("ecdsa")
        #expect(try run("/usr/bin/ssh-keygen", ["-q", "-t", "ecdsa", "-N", "", "-f", ecdsa.path]).status == 0)
        #expect(OwnerAccessKey(privateFile: try String(contentsOf: ecdsa, encoding: .utf8)) == nil)
    }

    @Test func theKeyPrintsAsNothing() throws {
        let key = try #require(OwnerAccessKey(seed: Self.seed))
        var dumped = ""
        dump(key, to: &dumped)
        let secret = key.seed.base64EncodedString()
        for text in ["\(key)", String(describing: key), String(reflecting: key), dumped] {
            #expect(!text.contains(secret))
            #expect(!text.contains("PRIVATE KEY"))
        }
        #expect("\(key)" == "OwnerAccessKey")
    }

    // MARK: the key's line on a server

    @Test func theLineGoesIntoRootsFileOnceAndNothingElseChanges() throws {
        let key = try #require(OwnerAccessKey(seed: Self.seed))
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A server whose root has no key folder yet: the folder and the file are made, for root alone.
        let fresh = folder.appendingPathComponent("fresh/.ssh/authorized_keys")
        let first = try run("/bin/sh", ["-c", OwnerAccess.install(key, file: fresh.path)])
        #expect(first.status == 0, "sh said: \(first.output)")
        #expect(OwnerAccess.isInPlace(first.output))
        #expect(try String(contentsOf: fresh, encoding: .utf8) == key.publicLine + "\n")
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: fresh.path)[.posixPermissions] as? NSNumber)
        #expect(mode.intValue == 0o600)
        // A second run says the same and adds nothing.
        let second = try run("/bin/sh", ["-c", OwnerAccess.install(key, file: fresh.path)])
        #expect(OwnerAccess.isInPlace(second.output))
        #expect(try String(contentsOf: fresh, encoding: .utf8) == key.publicLine + "\n")
        // A file that holds the app's own key and does not end with a new line keeps that key on its own line.
        let held = folder.appendingPathComponent("held")
        let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOtherKeyOfThisServerThatStaysAsItIs000000000 founderizer@Studio"
        try Data(other.utf8).write(to: held)
        let third = try run("/bin/sh", ["-c", OwnerAccess.install(key, file: held.path)])
        #expect(OwnerAccess.isInPlace(third.output))
        #expect(try String(contentsOf: held, encoding: .utf8) == other + "\n" + key.publicLine + "\n")
        // What a server says when it could not write is not the mark.
        #expect(!OwnerAccess.isInPlace("sudo: a password is required"))
        #expect(!OwnerAccess.isInPlace("not-" + OwnerAccess.inPlace))
        #expect(OwnerAccess.install(key).contains(OwnerAccess.rootKeys))
    }

    // MARK: no key in a copy

    /// **A copy of any size is read as a copy** (the owner, 22 November 2026: "why is there a backup limit? it
    /// shouldn't?"). The app refused a copy of more than 256 MiB in `ChosenCopy.read`. The copy here is a real ZIP of 300
    /// MiB of records that Python's own `zipfile` writes, its records a hole on the disk, so the test writes no 300 MiB.
    /// The bug that it catches: a limit of size left in the restore's reader.
    @Test func aCopyOfAnySizeIsReadAsACopy() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let manifest = try ZipArchive.member(FleetManifest.manifestMember, in: try fixtureCopy(in: folder), limit: 1 << 20)
        let copy = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261122T120000Z.zip")
        let made = try run("/usr/bin/python3", ["-c", """
            import hashlib, json, sys, zipfile
            path, manifest, size, zero = sys.argv[1], json.loads(sys.argv[2]), 300 << 20, bytes(1 << 20)
            records = hashlib.sha256()
            for _ in range(size // len(zero)):
                records.update(zero)
            manifest["files"] = {"fleet.sqlite3": {"bytes": size, "sha256": records.hexdigest()}}
            class Holes:
                # a file whose parts of zeros are holes: the copy is 300 MiB long and takes no 300 MiB of the disk
                def __init__(self, f): self.f = f
                def write(self, data):
                    if data and not data.strip(b"\\0"):
                        self.f.seek(len(data), 1)
                        return len(data)
                    return self.f.write(data)
                def __getattr__(self, name): return getattr(self.f, name)
            with open(path, "wb") as f, zipfile.ZipFile(Holes(f), "w", zipfile.ZIP_STORED) as z:
                z.writestr("fleet.json", json.dumps(manifest))
                with z.open(zipfile.ZipInfo("fleet.sqlite3", date_time=(1980, 1, 1, 0, 0, 0)), "w") as member:
                    for _ in range(size // len(zero)):
                        member.write(zero)
            """, copy.path, String(decoding: manifest, as: UTF8.self)])
        #expect(made.status == 0, "python said: \(made.output)")
        let size = try #require(try FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? NSNumber).int64Value
        #expect(size > 300 << 20)
        let chosen = try ChosenCopy.read(copy)
        #expect(chosen.bytes == size)
        #expect(chosen.manifest.files[FleetManifest.recordsMember]?.bytes == 300 << 20)
    }

    /// **A copy of a later hub is kept as it came** (the audit's finding 1, 24 November 2026; the validator's M1 of 26
    /// November 2026). The hub releases before the app: here the manifest is of format 2 and lists a member that this app
    /// does not know. The restore's check refuses it, and the form check keeps it all the same, as the hub wrote it. The
    /// bug that it catches: a form check that refuses a member by a list of names, so that every older Mac refuses every
    /// copy of a later hub.
    @Test func aCopyOfALaterHubIsKeptAsItCame() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261125T120000Z.zip")
        let made = try run("/usr/bin/python3", ["-c", """
            import json, sys, zipfile
            source, path = zipfile.ZipFile(sys.argv[1]), sys.argv[2]
            manifest = json.loads(source.read("fleet.json"))
            manifest["format"] = 2
            manifest["files"]["later/member.json"] = {"bytes": 2, "sha256": "0" * 64}
            with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
                for name in source.namelist():
                    z.writestr(name, json.dumps(manifest) if name == "fleet.json" else source.read(name))
                z.writestr("later/member.json", "{}")
            """, try fixtureCopy(in: folder).path, copy.path])
        #expect(made.status == 0, "python said: \(made.output)")
        #expect(throws: RestoreError.otherFormat(2)) { try ChosenCopy.read(copy) }
        let untouched = try Data(contentsOf: copy)
        let kept = try OwnerAccess.checkHubForm(copy).unchanged()
        #expect(kept == copy)
        #expect(try Data(contentsOf: kept) == untouched)
    }

    // MARK: the key never goes to a hub

    /// The folders of a restore's file in this Mac's temporary folder.
    private static func restoreFolders() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []
        return Set(names.filter { $0.hasPrefix("founderizer-restore-") })
    }

    /// **A restore sends no key** (the Door area's read of 25 November 2026): a copy that an older app kept carries the
    /// fleet's access key, which is root on every server, and `POST /ui/restore` sent that file whole, so the key lay on
    /// the hub's disk, in a folder of its user, for the restore's time. What goes up now is the hub's own copy again,
    /// byte for byte, and the file it went from is gone after the send. The bug: the upload is the kept copy itself.
    @Test func aRestoreSendsTheCopyWithoutTheKey() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try fixtureCopy(in: folder)
        let key = try #require(OwnerAccessKey(seed: Self.seed))
        let kept = try olderCopy(of: copy, key: key)
        let keptBytes = try Data(contentsOf: kept)
        let before = Self.restoreFolders()
        let state = RestoreHub.hub("restore-\(UUID().uuidString.lowercased()).test")
        let receipt = try await HubClient().restore(copy: kept, hub: URL(string: "http://\(state.host):8765")!,
                                                    database: "generation", client: "founderizer-swift/1/test",
                                                    requestID: UUID(), replace: false,
                                                    protocolClasses: [RestoreHub.self])
        #expect(receipt.ok)
        let sent = try #require(state.body)
        #expect(sent == (try Data(contentsOf: copy)), "what went up is not the hub's own copy")
        #expect(sent.range(of: Data(key.privateFile.utf8)) == nil, "the key's file went up")
        // The kept copy is as it was, with its key; the file that went up was in a folder of its own, which is gone.
        #expect(try Data(contentsOf: kept) == keptBytes)
        #expect(try ZipArchive.member(OwnerAccess.member, in: kept, limit: 4096) == Data(key.privateFile.utf8))
        let made = state.folders.subtracting(before)
        #expect(made.count == 1, "the upload came from no file of its own")
        #expect(Self.restoreFolders().isDisjoint(with: made))
        // A copy with no key goes as it is.
        #expect(try OwnerAccess.withoutKey(copy) { _ in nil } == nil)
    }

    /// The key goes under any spelling of its name and from a copy that another program wrote again (a prefix, data
    /// descriptors, a comment, deflated members), and every member that stays reads whole; the source is not touched.
    /// But it goes only with a member that ends where the directory starts, where an older app wrote the key: a copy whose
    /// key members are all in the middle is not one that an app made, and sends nothing (the pin of the Door area's
    /// third read, against a hub that hid the key's entry behind one of its own).
    @Test func theKeyGoesOnlyWhereTheAppWritesIt() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = try #require(OwnerAccessKey(seed: Self.seed))
        // The names that a reader or this Mac's disk writes as the top-level file, and the ones that it does not.
        for name in ["owner-access.key", "./Owner-Access.KEY", "/owner-access.key", ".\\owner-access.key",
                     "../owner-access.key", "a/../owner-access.key", "a/b/../../owner-access.key",
                     "a/../../owner-access.key", "x/./../owner-access.key", "..\\owner-access.key",
                     "owner-access.key/", "owner-access.key/x", "owner-access.key/x/..", "owner-access.key/./",
                     "C:owner-access.key", "C:\\owner-access.key", "c:/Owner-Access.key",
                     "owner-acce\u{DF}.key",
                     "owner-acce\u{17F}s.key", "owner-access.\u{212A}ey", "owner-access.key\u{0}x"] {
            #expect(OwnerAccess.isKey(name), "\(name)")
        }
        for name in ["config/skills/x/owner-access.key", "a/owner-access.key", "a/b/../owner-access.key",
                     "owner-access.key.txt",
                     "my-owner-access.key", "x\u{0600}/owner-access.key"] {
            #expect(!OwnerAccess.isKey(name), "\(name)")
        }
        for last in [true, false] {
            let zip = folder.appendingPathComponent("hand-made-\(last).zip")
            let made = try run("/usr/bin/python3", ["-c", """
                import sys, zipfile
                class Stream:                       # a file it cannot seek in: zipfile writes data descriptors (bit 3)
                    def __init__(self, f): self.f, self.n = f, 0
                    def write(self, b): self.n += len(b); return self.f.write(b)
                    def tell(self): return self.n
                    def flush(self): self.f.flush()
                with open(sys.argv[1], "wb") as f:
                    prefix = b"#!/bin/sh\\nexit 0\\n"        # a prefix, as a self-extracting archive has
                    f.write(prefix)
                    s = Stream(f)
                    s.n = len(prefix)                       # the places in the zip count from the file's start
                    with zipfile.ZipFile(s, "w") as z:
                        z.comment = b"a comment"
                        z.writestr("first.txt", "one" * 50, compress_type=zipfile.ZIP_STORED)
                        z.writestr(sys.argv[2], sys.argv[3], compress_type=zipfile.ZIP_STORED)
                        z.writestr("second.txt", "two" * 5000, compress_type=zipfile.ZIP_DEFLATED)
                        z.writestr("./Owner-Access.KEY", sys.argv[3], compress_type=zipfile.ZIP_DEFLATED)
                        z.writestr("owner-access.keyQx", sys.argv[3], compress_type=zipfile.ZIP_STORED)
                        z.writestr("config/skills/x/owner-access.key", "a skill", compress_type=zipfile.ZIP_STORED)
                        z.writestr("third/x.json", "{}", compress_type=zipfile.ZIP_STORED)
                        if sys.argv[4] == "true":
                            z.writestr("Owner-Access.Key", sys.argv[3], compress_type=zipfile.ZIP_STORED)
                data = open(sys.argv[1], "rb").read()       # a name that unzip writes to its NUL: owner-access.key
                open(sys.argv[1], "wb").write(data.replace(b"owner-access.keyQx", b"owner-access.key\\x00x"))
                """, zip.path, OwnerAccess.member, key.privateFile, String(last)])
            #expect(made.status == 0, "python said: \(made.output)")
            let source = try Data(contentsOf: zip)
            guard last else {
                #expect(throws: RestoreError.notACopy) { _ = try OwnerAccess.withoutKey(zip) { _ in nil } }
                #expect(try Data(contentsOf: zip) == source)
                continue
            }
            let plain = try #require(try OwnerAccess.withoutKey(zip) { _ in nil })
            defer { try? FileManager.default.removeItem(at: plain.deletingLastPathComponent()) }
            let mode = { (path: String) in (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue }
            #expect(mode(plain.deletingLastPathComponent().path) == 0o700)
            #expect(mode(plain.path) == 0o600)
            // a file of that name in a folder (an agent's skill file) is another file, and stays
            #expect(try ZipArchive.names(in: plain) == ["first.txt", "second.txt", "config/skills/x/owner-access.key",
                                                        "third/x.json"])
            #expect(try Data(contentsOf: plain).range(of: Data(key.privateFile.utf8)) == nil)
            let python = try run("/usr/bin/python3", ["-c", """
                import sys, zipfile
                z = zipfile.ZipFile(sys.argv[1])
                assert z.testzip() is None and z.comment == b"a comment", z.comment
                assert z.read("second.txt") == b"two" * 5000 and z.read("first.txt") == b"one" * 50
                assert z.read("third/x.json") == b"{}"
                """, plain.path])
            #expect(python.status == 0, "python said: \(python.output)")
            #expect(try run("/usr/bin/unzip", ["-tq", plain.path]).status == 0)
            #expect(try Data(contentsOf: zip) == source)            // the source is only read
        }
    }

    /// **The fleet's own key goes nowhere, whatever member holds its bytes**: the Mac knows that key (its keychain),
    /// and a copy whose other member carries its bytes sends nothing, as a hub's hidden entry would (the third read).
    @Test func theFleetsOwnKeyGoesInNoMember() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try fixtureCopy(in: folder)
        let key = try #require(OwnerAccessKey(seed: Self.seed))
        let kept = try olderCopy(of: copy, key: key)
        let plain = try #require(try OwnerAccess.withoutKey(kept) { _ in key })
        try FileManager.default.removeItem(at: plain.deletingLastPathComponent())
        // The same copy with the fleet's key in a member of another name, and a key of the hub's under the key's own
        // name, last: only the fleet's own key, which this Mac knows, finds it.
        let planted = try #require(OwnerAccessKey(seed: Data((0..<32).map { UInt8($0 * 5 + 9) })))
        let hiding = folder.appendingPathComponent("hiding.zip")
        let made = try run("/usr/bin/python3", ["-c", """
            import sys, zipfile
            with zipfile.ZipFile(sys.argv[1]) as z:
                members = [(n, z.read(n)) for n in z.namelist()]
            with zipfile.ZipFile(sys.argv[2], "w") as z:
                for n, b in members:
                    if n == sys.argv[3]:
                        z.writestr("notes.txt", b, compress_type=zipfile.ZIP_STORED)
                        b = sys.argv[4].encode()
                    z.writestr(n, b, compress_type=zipfile.ZIP_STORED)
            """, kept.path, hiding.path, OwnerAccess.member, planted.privateFile])
        #expect(made.status == 0, "python said: \(made.output)")
        let before = Self.restoreFolders()
        #expect(throws: RestoreError.notACopy) { _ = try OwnerAccess.withoutKey(hiding) { _ in key } }
        // And a copy with no member of the key's name, whose other member holds the fleet's key file: it sends nothing
        // either (the second reader's 5 of 2 December 2026: such a copy went up as it was).
        let renamed = folder.appendingPathComponent("renamed.zip")
        let again = try run("/usr/bin/python3", ["-c", """
            import shutil, sys, zipfile
            shutil.copyfile(sys.argv[1], sys.argv[2])
            with zipfile.ZipFile(sys.argv[2], "a") as z:
                z.writestr("notes.txt", sys.argv[3], compress_type=zipfile.ZIP_STORED)
            """, copy.path, renamed.path, key.privateFile])
        #expect(again.status == 0, "python said: \(again.output)")
        #expect(throws: RestoreError.notACopy) { _ = try OwnerAccess.withoutKey(renamed) { _ in key } }
        #expect(try OwnerAccess.withoutKey(renamed) { _ in nil } == nil)
        #expect(Self.restoreFolders().subtracting(before).isEmpty, "a refused copy left a file")
        // A Mac that does not hold the key cannot look for it; there the pin alone guards, which suffices because no
        // app wrote the key into another member's bytes and a hub never holds the fleet's key to put it there.
    }

    /// **A copy that a hub crafted sends nothing** (the Door area's second read): a member whose place in the directory
    /// is one byte past the directory's old start, where an older app then wrote the key. Cut by the next member's place, the
    /// key's record stayed whole in what went up. Members are now cut by their own headers, and a place that is not a
    /// member's header refuses the copy: nothing goes, and no file of it stays on this Mac.
    @Test func aCraftedCopySendsNothing() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = try #require(OwnerAccessKey(seed: Self.seed))
        // One byte past the directory's old start (inside the key's header), and on it (the key's own header).
        for past in [1, 0] {
            let zip = folder.appendingPathComponent("crafted-\(past).zip")
            let made = try run("/usr/bin/python3", ["-c", """
                import struct, sys, zipfile
                with zipfile.ZipFile(sys.argv[1], "w") as z:
                    z.writestr("a.txt", "a" * 100, compress_type=zipfile.ZIP_STORED)
                    z.writestr("x.bin", "x" * 10, compress_type=zipfile.ZIP_STORED)
                data = bytearray(open(sys.argv[1], "rb").read())
                end = data.rfind(b"PK\\x05\\x06")
                start = struct.unpack_from("<I", data, end + 16)[0]
                at = start
                while data[at:at + 4] == b"PK\\x01\\x02":
                    n, e, c = struct.unpack_from("<HHH", data, at + 28)
                    if data[at + 46:at + 46 + n] == b"x.bin":
                        struct.pack_into("<I", data, at + 42, start + int(sys.argv[2]))
                    at += 46 + n + e + c
                open(sys.argv[1], "wb").write(bytes(data))
                """, zip.path, String(past)])
            #expect(made.status == 0, "python said: \(made.output)")
            let older = try olderCopy(of: zip, key: key)
            let before = Self.restoreFolders()
            #expect(throws: RestoreError.notACopy, "\(past)") { _ = try OwnerAccess.withoutKey(older) { _ in nil } }
            #expect(Self.restoreFolders().subtracting(before).isEmpty, "a refused copy left a file")
        }
    }

    /// **A copy that is locked, read only or a link is only read** (the Door area's first read): a clone keeps the
    /// file's lock, mode and access list, so a restore that worked before stopped, and a clone with the key stayed; a
    /// link was written through into the kept copy itself.
    @Test func aLockedOrLinkedCopyIsOnlyRead() throws {
        let folder = try folder()
        let copy = try fixtureCopy(in: folder)
        let key = try #require(OwnerAccessKey(seed: Self.seed))
        let kept = try olderCopy(of: copy, key: key)
        defer {
            try? FileManager.default.setAttributes([.immutable: false, .posixPermissions: 0o600], ofItemAtPath: kept.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let link = folder.appendingPathComponent("link.zip")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: kept)
        try FileManager.default.setAttributes([.posixPermissions: 0o444, .immutable: true], ofItemAtPath: kept.path)
        let keptBytes = try Data(contentsOf: kept)
        for chosen in [kept, link] {
            let plain = try #require(try OwnerAccess.withoutKey(chosen) { _ in key })
            #expect(try Data(contentsOf: plain) == (try Data(contentsOf: copy)))
            try FileManager.default.removeItem(at: plain.deletingLastPathComponent())
        }
        #expect(try Data(contentsOf: kept) == keptBytes)
        #expect(try ZipArchive.member(OwnerAccess.member, in: kept, limit: 4096) == Data(key.privateFile.utf8))
    }

    /// **A hub's copy with a member of the key's name is never kept** (Q-R01): no hub and no app writes such a member, so
    /// a hub that puts one in, with a key of its own, is refused whole, never stripped and kept, and the hub is not told
    /// that a copy is kept. The bug that it catches: a key of a hub's in a copy that the owner keeps, which a person who
    /// reads an older way back by hand (`unzip -p … owner-access.key`) would put on a server as root's.
    @Test func aHubsCopyWithAKeyMemberIsNeverKept() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try fixtureCopy(in: folder)
        let planted = try #require(OwnerAccessKey(seed: Data((0..<32).map { UInt8($0 * 5 + 9) })))
        let added = try run("/usr/bin/python3", ["-c", """
            import sys, zipfile
            with zipfile.ZipFile(sys.argv[1], "a") as z:
                z.writestr(sys.argv[2], sys.argv[3])
                z.writestr("./OWNER-ACCESS.key", sys.argv[3])
            """, copy.path, OwnerAccess.member, planted.privateFile])
        #expect(added.status == 0, "python said: \(added.output)")
        #expect(throws: FleetCopyError.self) { try OwnerAccess.checkHubForm(copy) }
    }

    /// **A hub's copy is kept only in the one form that a hub writes** (the validator's read of 25 November 2026): a
    /// member that the directory does not name, here a whole local member of the key's name after the last member,
    /// is one that ditto writes as owner-access.key while this app's reader and unzip -p see none. Such a copy is not
    /// kept; the hub's own copy, in its form, is, as it came.
    @Test func aCopyIsKeptOnlyInTheFormThatAHubWrites() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let planted = try #require(OwnerAccessKey(seed: Data((0..<32).map { UInt8($0 * 5 + 9) })))
        let copy = try fixtureCopy(in: folder)
        #expect(HubCopyForm.fault(copy.path) == nil, "the hub's own copy is in its form")
        let hidden = folder.appendingPathComponent("hidden.zip")
        let made = try run("/usr/bin/python3", ["-c", """
            import struct, sys, zipfile, zlib
            data = bytearray(open(sys.argv[1], "rb").read())
            end = data.rfind(b"PK\\x05\\x06")
            start = struct.unpack_from("<I", data, end + 16)[0]
            text = sys.argv[3].encode()
            body = zlib.compressobj(9, zlib.DEFLATED, -15)
            packed = body.compress(text) + body.flush()
            name = sys.argv[4].encode()
            local = struct.pack("<IHHHHHIIIHH", 0x04034B50, 20, 0, 8, 0, 0, zlib.crc32(text), len(packed), len(text),
                                len(name), 0) + name + packed
            data[start:start] = local                          # after the last member, before the directory
            end += len(local)
            struct.pack_into("<I", data, end + 16, start + len(local))
            open(sys.argv[2], "wb").write(bytes(data))
            """, copy.path, hidden.path, planted.privateFile, OwnerAccess.member])
        #expect(made.status == 0, "python said: \(made.output)")
        #expect(try ZipArchive.names(in: hidden) == (try ZipArchive.names(in: copy)), "this app's reader sees no more")
        #expect(HubCopyForm.fault(hidden.path) != nil)
        #expect(throws: FleetCopyError.self) { try OwnerAccess.checkHubForm(hidden) }
        #expect(try OwnerAccess.checkHubForm(copy).unchanged() == copy)
    }

    /// **The file that is kept is only the one that passed the form check** (the validator's S1 of 26 November 2026): a
    /// file that changed after the check, or another file in its place, is not kept. The bug that it catches: the caller
    /// keeps a file that no check read.
    @Test func theFileThatIsKeptIsTheOneThatPassedTheForm() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try fixtureCopy(in: folder)
        let form = try OwnerAccess.checkHubForm(copy)
        #expect(try form.unchanged() == copy)
        let handle = try FileHandle(forWritingTo: copy)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        #expect(throws: FleetCopyError.self) { try form.unchanged() }
    }

    /// **The form check refuses a member by what is unsafe in its name, never by a list** (the validator's M1 of 26
    /// November 2026, one rule with the Setup area's CopyShape): a name whose last part is the key's or its public half's,
    /// in any case and folder, or one that is not a plain name, is refused; a member that this app does not know is kept.
    /// The bugs that it catches: a list of names again, which refuses every copy of a later hub; a rule that lets a
    /// dotted, slashed, colon or case twin of the key's name through.
    @Test func theFormRefusesUnsafeNamesAndNoOther() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try fixtureCopy(in: folder)
        func with(_ name: String) throws -> URL {
            let out = folder.appendingPathComponent("named-\(UUID().uuidString).zip")
            let made = try run("/usr/bin/python3", ["-c", """
                import sys, zipfile
                src, out, name = sys.argv[1:4]
                with zipfile.ZipFile(src) as source, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
                    for member in source.namelist():
                        z.writestr(member, source.read(member))
                    z.writestr(name, "x")
                """, copy.path, out.path, name])
            #expect(made.status == 0, "python said: \(made.output)")
            return out
        }
        for name in ["owner-access.key", "Owner-Access.Key", "./owner-access.key", "a/../owner-access.key",
                     "/C:/owner-access.key", "C:owner-access.key", "owner-access.key/../x", "a\\b", "a//b", "a/./b",
                     "caf\u{e9}.txt", "with space", "notes/owner-access.key", "a/OWNER-ACCESS.PUB", "owner-access.key.",
                     "a/Owner-Access.Pub..."] {
            #expect(HubCopyForm.fault(try with(name).path) != nil, "\(name) is refused")
        }
        for name in ["later/member.json", "vault/central.json", "config/new-kind.toml", "a/.../b"] {
            let kept = try with(name)
            #expect(HubCopyForm.fault(kept.path) == nil, "\(name) is kept")
            #expect(throws: Never.self) { try OwnerAccess.checkHubForm(kept) }
        }
    }

    // MARK: the key's rotation on the servers

    typealias Connect = @Sendable (InstallTarget, OwnerAccessKey, String, Data?) async -> (status: Int32, output: String)?

    /// **A rotation ends on every server before the old key goes, and takes no other new key meanwhile** (R01b; the
    /// validators' B3 and 4 of 2 December 2026). Two servers with the old key's line; the stand-in `ssh` lets in only a
    /// key whose line is in that server's file, and runs the server's program there for real. Server 1 finishes; server 2
    /// refuses the check with the new key, so it keeps the old line, and the old key stays aside. While that rotation is
    /// open, one with a third key is refused (server 1 holds only the new key, which this Mac would lose), and so is a
    /// second rotation of the fleet that starts while one runs. Once server 2 lets the new key in, the next call ends the
    /// same rotation there: the old line goes, both servers and this Mac list the old key as retired, the aside key
    /// goes, and a rotation back to the old key is refused. Each other line of a server stays as it was. A line of the
    /// old key that a hand put back on server 2 goes with the next rotation, whose prune names each key that this Mac
    /// retired (the second reader's optional point of round 2).
    @Test func aRotationEndsOnEveryServerBeforeTheOldKeyGoes() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fleet = "0f1e2d3c4b5a6978"
        let k1 = try #require(OwnerAccessKey(seed: Self.seed))
        let k2 = try #require(OwnerAccessKey(seed: Data((0..<32).map { UInt8($0 * 3 + 11) })))
        let k3 = try #require(OwnerAccessKey(seed: Data((0..<32).map { UInt8($0 * 5 + 9) })))
        let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOtherKeyOfThisServerThatStaysAsItIs000000000 founderizer@Studio"
        let ssh1 = folder.appendingPathComponent("host1").creatingDirectory().appendingPathComponent(".ssh").creatingDirectory()
        let ssh2 = folder.appendingPathComponent("host2").creatingDirectory().appendingPathComponent(".ssh").creatingDirectory()
        let auth1 = ssh1.appendingPathComponent("authorized_keys"), auth2 = ssh2.appendingPathComponent("authorized_keys")
        try Data((other + "\n" + k1.publicLine + "\n").utf8).write(to: auth1)
        try Data((k1.publicLine + "\n").utf8).write(to: auth2)
        let targets = [InstallTarget(host: "100.64.0.10", user: "root", port: 22),
                       InstallTarget(host: "100.64.0.11", user: "root", port: 22)]

        let active = LockBox<OwnerAccessKey?>(k1), aside = LockBox<OwnerAccessKey?>(nil)
        let retired = LockBox<Set<String>>([]), refuseCheck = LockBox(true), during = LockBox<[OwnerAccess.RotationError]>([])
        let rotation: @Sendable (OwnerAccessKey?, Connect) async throws -> OwnerAccess.RotationOutcome = { newKey, connect in
            try await OwnerAccess.rotateOwnerAccess(
                fleet: fleet, hosts: targets, newKey: newKey,
                readActive: { _ in active.get() }, keepActive: { key, _ in active.set(key) },
                readAside: { _ in aside.get() }, keepAside: { key, _ in aside.set(key) }, clearAside: { _ in aside.set(nil) },
                readRetired: { _ in retired.get() }, recordRetired: { added, _ in retired.mutate { $0.formUnion(added) } },
                connect: connect)
        }
        let ssh: Connect = { target, offered, command, stdin in
            let place = target.host == "100.64.0.10" ? ssh1 : ssh2
            let lines = (try? String(contentsOf: place.appendingPathComponent("authorized_keys"), encoding: .utf8)) ?? ""
            guard lines.split(separator: "\n").contains(where: { $0 == offered.publicLine }) else {
                return (255, "Permission denied (publickey).")
            }
            if command == OwnerAccess.verifyProbe {
                if during.get().isEmpty {           // a second rotation of the fleet while this one runs
                    do { _ = try await rotation(nil) { _, _, _, _ in nil } } catch let error as OwnerAccess.RotationError {
                        during.set([error])
                    } catch {}
                }
                if target.host == "100.64.0.11" && refuseCheck.get() { return (255, "Permission denied (publickey).") }
                return (0, "founderizer-root=0\n")
            }
            return Self.runOnServer(command, in: place, stdin: stdin)
        }

        let partial = try await rotation(k2, ssh)
        #expect(!partial.ok && partial.asideKept && partial.completedHosts == ["100.64.0.10:22"])
        #expect(partial.failedHosts == ["100.64.0.11:22": "phase2_verify_failed"])
        #expect(active.get() == k2 && aside.get() == k1 && retired.get().isEmpty)
        #expect(during.get() == [.busy])
        #expect(try String(contentsOf: auth1, encoding: .utf8) == other + "\n" + k2.publicLine + "\n")
        #expect(try String(contentsOf: auth2, encoding: .utf8) == k1.publicLine + "\n" + k2.publicLine + "\n")
        await #expect(throws: OwnerAccess.RotationError.pending(k2.fingerprint)) { _ = try await rotation(k3, ssh) }
        #expect(active.get() == k2 && aside.get() == k1)

        refuseCheck.set(false)
        let ended = try await rotation(nil, ssh)
        #expect(ended.ok && !ended.asideKept && ended.completedHosts == ["100.64.0.10:22", "100.64.0.11:22"])
        #expect(active.get() == k2 && aside.get() == nil && retired.get() == [k1.fingerprint])
        #expect(try String(contentsOf: auth1, encoding: .utf8) == other + "\n" + k2.publicLine + "\n")
        #expect(try String(contentsOf: auth2, encoding: .utf8) == k2.publicLine + "\n")
        for place in [ssh1, ssh2] {
            let ledger = place.appendingPathComponent(".founderizer-retired-keys")
            #expect(try String(contentsOf: ledger, encoding: .utf8) == k1.fingerprint + "\n")
        }
        await #expect(throws: OwnerAccess.RotationError.retiredKey(k1.fingerprint)) { _ = try await rotation(k1, ssh) }
        #expect(active.get() == k2 && aside.get() == nil)

        try Data((k2.publicLine + "\n" + k1.publicLine + "\n").utf8).write(to: auth2)
        let next = try await rotation(k3, ssh)
        #expect(next.ok && active.get() == k3 && aside.get() == nil && retired.get() == [k1.fingerprint, k2.fingerprint])
        #expect(try String(contentsOf: auth1, encoding: .utf8) == other + "\n" + k3.publicLine + "\n")
        #expect(try String(contentsOf: auth2, encoding: .utf8) == k3.publicLine + "\n")
        let both = [k1.fingerprint, k2.fingerprint].sorted().joined(separator: "\n") + "\n"
        for place in [ssh1, ssh2] {
            #expect(try String(contentsOf: place.appendingPathComponent(".founderizer-retired-keys"), encoding: .utf8) == both)
        }
    }

    /// **A program of the rotation on a server of the stand-in `ssh`**, run for real by `/bin/sh` with the server's own
    /// folder of the test in the place of root's key folder, and the rotation's program on its standard input.
    private static func runOnServer(_ command: String, in place: URL, stdin: Data?) -> (status: Int32, output: String)? {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", command.replacingOccurrences(of: InstallPlan.quote(OwnerAccess.rootSSHDir),
                                                              with: InstallPlan.quote(place.path))]
        let out = Pipe(), into = Pipe()
        child.standardOutput = out
        child.standardError = out
        child.standardInput = into
        guard (try? child.run()) != nil else { return nil }
        into.fileHandleForWriting.write(stdin ?? Data())
        try? into.fileHandleForWriting.close()
        let said = out.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        return (child.terminationStatus, String(decoding: said, as: UTF8.self))
    }

    /// **One server of the stand-in `ssh`**: it lets in only a key whose line is in its own `authorized_keys` (in
    /// `place`, its root key folder), answers the root probe as root, and runs each other program for real
    /// (`runOnServer`).
    private static func serve(_ place: URL, _ offered: OwnerAccessKey, _ command: String,
                              _ stdin: Data?) -> (status: Int32, output: String)? {
        let lines = (try? String(contentsOf: place.appendingPathComponent("authorized_keys"), encoding: .utf8)) ?? ""
        guard lines.split(separator: "\n").contains(where: { $0 == offered.publicLine }) else {
            return (255, "Permission denied (publickey).")
        }
        if command == OwnerAccess.verifyProbe { return (0, "founderizer-root=0\n") }
        return runOnServer(command, in: place, stdin: stdin)
    }

    /// **A rotation starts nothing while the keychain cannot read the key aside** (the second reader's must-fix 2 and the
    /// first reader's should-fix of round 2). The read of the key aside gave nil for a locked keychain or a refusal, so a
    /// rotation from k1 to k2 that was open on a server became one from k2 to k3, and k1, the key of the older copies,
    /// stayed on that server with nothing to retire it. Now the read gives nil only for "not there" and throws for
    /// every other answer of the keychain, and a rotation whose read of the key aside, or of the retired keys, throws
    /// changes no key and reaches no server. The same holds for a read of the active key that fails once and then works
    /// (the first reader's low point 1 of round 3): two reads of it took the open rotation for none, made k3 and put k2
    /// aside over k1.
    @Test func aRotationStartsNothingWhileTheKeyAsideCannotBeRead() async throws {
        let fleet = "0f1e2d3c4b5a6978"
        let k1 = try #require(OwnerAccessKey(seed: Self.seed))
        let k2 = try #require(OwnerAccessKey(seed: Data((0..<32).map { UInt8($0 * 3 + 11) })))
        let spy = OwnerKeyTests.SpyKeychain()
        defer { spy.cleanup() }
        let slot = FleetKeychainItem(service: OwnerAccessKeychain.aside.service, label: OwnerAccessKeychain.aside.label,
                                     hasLegacyKeychain: false, backend: spy)
        #expect(try OwnerAccessKeychain.heldKey(slot, fleet: fleet) == nil)
        spy.seedDataProtection(service: slot.service, account: fleet, data: k1.seed)
        #expect(try OwnerAccessKeychain.heldKey(slot, fleet: fleet) == k1)
        spy.dpStatusOverride = errSecInteractionNotAllowed
        #expect(throws: FleetKeychainItem.Failure.self) { _ = try OwnerAccessKeychain.heldKey(slot, fleet: fleet) }

        let active = LockBox<OwnerAccessKey?>(k2), aside = LockBox<OwnerAccessKey?>(k1), reached = LockBox(0)
        let target = InstallTarget(host: "100.64.0.10", user: "root", port: 22)
        for failing in ["aside", "retired", "active"] {
            let reads = LockBox(0)
            await #expect(throws: FleetKeychainItem.Failure.self) {
                _ = try await OwnerAccess.rotateOwnerAccess(
                    fleet: fleet, hosts: [target],
                    readActive: { _ in
                        reads.mutate { $0 += 1 }
                        if failing == "active", reads.get() == 1 {
                            throw FleetKeychainItem.Failure(label: "owner access key", status: errSecInteractionNotAllowed)
                        }
                        return active.get()
                    },
                    keepActive: { key, _ in active.set(key) },
                    readAside: { _ in try failing == "aside" ? OwnerAccessKeychain.heldKey(slot, fleet: fleet) : aside.get() },
                    keepAside: { key, _ in aside.set(key) }, clearAside: { _ in aside.set(nil) },
                    readRetired: { _ in
                        guard failing != "retired" else {
                            throw FleetKeychainItem.Failure(label: "retired owner access keys", status: errSecInteractionNotAllowed)
                        }
                        return []
                    },
                    recordRetired: { _, _ in }, connect: { _, _, _, _ in reached.mutate { $0 += 1 }; return nil })
            }
            #expect(active.get() == k2 && aside.get() == k1 && reached.get() == 0, "\(failing)")
            #expect(failing != "active" || reads.get() == 1, "the active key is read once: \(reads.get())")
        }
    }

    /// **The access sweep rotates a key that a copy of an older app can hold, once, on every server of the fleet, and
    /// ends the rotation when a server that was off comes back** (R01; the first reader's N1 and the second reader's 3
    /// of round 2: nothing called the rotation, so the key in every older copy stayed root on each server).
    /// `OwnerAccessRenewal.pass`, which the sweep runs at each of its passes, drives the real rotation over the stand-in
    /// `ssh` (`serve`). The fleet's key is from before this version (`clean` names no key). Pass 1 starts one rotation,
    /// ends it on app-1, and keeps the old key aside while this Mac's Tailscale does not name app-2. Pass 2, with app-2
    /// named but not answering, ends nothing and makes no other new key. Pass 3, with app-2 back, ends it there: the
    /// old key is retired on both servers and on this Mac. Pass 4 finds the key clean and reaches no server, and so does
    /// a pass whose keychain cannot say whether a key is aside.
    @Test func theSweepRotatesAKeyFromBeforeOnceOnEveryServer() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fleet = "0f1e2d3c4b5a6978"
        let k1 = try #require(OwnerAccessKey(seed: Self.seed))
        var places: [String: URL] = [:]
        for host in ["100.64.0.10", "100.64.0.11"] {
            let place = folder.appendingPathComponent(host).creatingDirectory().appendingPathComponent(".ssh").creatingDirectory()
            try Data((k1.publicLine + "\n").utf8).write(to: place.appendingPathComponent("authorized_keys"))
            places[host] = place
        }
        let held = places
        let targets = ["app-1": InstallTarget(host: "100.64.0.10", user: "root", port: 22),
                       "app-2": InstallTarget(host: "100.64.0.11", user: "root", port: 22)]
        func keys(_ host: String) throws -> String {
            try String(contentsOf: try #require(places[host]).appendingPathComponent("authorized_keys"), encoding: .utf8)
        }
        struct NotNamed: Error {}
        struct Locked: Error {}
        let active = LockBox<OwnerAccessKey?>(k1), aside = LockBox<OwnerAccessKey?>(nil), retired = LockBox<Set<String>>([])
        let clean = LockBox<String?>(nil), named = LockBox<Set<String>>(["app-1"]), answers = LockBox<Set<String>>(["100.64.0.10"])
        let reached = LockBox(0), locked = LockBox(false)
        let ssh: Connect = { target, offered, command, stdin in
            reached.mutate { $0 += 1 }
            guard answers.get().contains(target.host), let place = held[target.host] else { return nil }
            return Self.serve(place, offered, command, stdin)
        }
        let pass: @Sendable () async -> OwnerAccessRenewal.Outcome = {
            await OwnerAccessRenewal.pass(
                fleet: fleet, servers: ["app-1", "app-2"], clean: clean.get(), keepClean: { clean.set($0) },
                readActive: { _ in active.get() },
                readAside: { _ in
                    if locked.get() { throw Locked() }
                    return aside.get()
                },
                target: { name in
                    guard named.get().contains(name), let target = targets[name] else { throw NotNamed() }
                    return target
                },
                rotate: { hosts, unreached, next in
                    try await OwnerAccess.rotateOwnerAccess(
                        fleet: fleet, hosts: hosts, unreached: unreached, newKey: next,
                        readActive: { _ in active.get() }, keepActive: { key, _ in active.set(key) },
                        readAside: { _ in aside.get() }, keepAside: { key, _ in aside.set(key) },
                        clearAside: { _ in aside.set(nil) }, readRetired: { _ in retired.get() },
                        recordRetired: { added, _ in retired.mutate { $0.formUnion(added) } }, connect: ssh)
                })
        }

        let first = await pass()
        let k2 = try #require(active.get())
        #expect(k2 != k1 && aside.get() == k1 && clean.get() == k2.fingerprint && retired.get().isEmpty)
        guard case .rotated(let started) = first else { Issue.record("pass 1: \(first)"); return }
        #expect(!started.ok && started.completedHosts == ["100.64.0.10:22"] && Array(started.failedHosts.keys) == ["app-2"])
        #expect(try keys("100.64.0.10") == k2.publicLine + "\n" && keys("100.64.0.11") == k1.publicLine + "\n")

        named.set(["app-1", "app-2"])
        let second = await pass()
        #expect(second == .rotated(OwnerAccess.RotationOutcome(
            ok: false, activeFingerprint: k2.fingerprint, retiredFingerprint: k1.fingerprint,
            completedHosts: ["100.64.0.10:22"], failedHosts: ["100.64.0.11:22": "unreachable"], asideKept: true)))
        #expect(active.get() == k2 && aside.get() == k1 && retired.get().isEmpty)

        answers.set(["100.64.0.10", "100.64.0.11"])
        let third = await pass()
        #expect(third == .rotated(OwnerAccess.RotationOutcome(
            ok: true, activeFingerprint: k2.fingerprint, retiredFingerprint: k1.fingerprint,
            completedHosts: ["100.64.0.10:22", "100.64.0.11:22"], failedHosts: [:], asideKept: false)))
        #expect(active.get() == k2 && aside.get() == nil && retired.get() == [k1.fingerprint] && clean.get() == k2.fingerprint)
        for host in ["100.64.0.10", "100.64.0.11"] {
            #expect(try keys(host) == k2.publicLine + "\n", "\(host)")
            let ledger = try #require(places[host]).appendingPathComponent(".founderizer-retired-keys")
            #expect(try String(contentsOf: ledger, encoding: .utf8) == k1.fingerprint + "\n", "\(host)")
        }

        let before = reached.get()
        let fourth = await pass()
        #expect(fourth == .clean && reached.get() == before && active.get() == k2 && aside.get() == nil)
        clean.set(nil)
        locked.set(true)
        let fifth = await pass()
        guard case .notNow = fifth else { Issue.record("a locked keychain: \(fifth)"); return }
        #expect(reached.get() == before && active.get() == k2 && aside.get() == nil)
    }

    /// **The sweep's line goes in under the lock of root's keys, and never for a key that a rotation retired there**
    /// (the first reader's N1 and S4 of round 2: the sweep, the hub's root route and hub.sh step 15 read no list of
    /// retired keys, so a Mac with an older keychain put a retired key's line back). The program runs under this Mac's
    /// `/bin/sh` and dash, with a stand-in `flock` first on its PATH that writes how it was called and whether the
    /// program's descriptor 9, on the lock file beside root's keys, is open in it.
    @Test func aRetiredKeyNeverGoesBackOntoAServer() throws {
        let key = try #require(OwnerAccessKey(seed: Self.seed))
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bin = folder.appendingPathComponent("bin").creatingDirectory()
        let said = folder.appendingPathComponent("flock-said")
        try "#!/bin/sh\nprintf '%s' \"$*\" > '\(said.path)'; [ -e /dev/fd/9 ] && printf ' held' >> '\(said.path)'\n"
            .write(to: bin.appendingPathComponent("flock"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("flock").path)
        let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOtherKeyOfThisServerThatStaysAsItIs000000000 founderizer@Studio"
        let path = ["PATH": bin.path + ":/usr/bin:/bin"]
        for sh in ["/bin/sh", "/bin/dash"] {
            let place = folder.appendingPathComponent(URL(fileURLWithPath: sh).lastPathComponent).creatingDirectory()
                .appendingPathComponent(".ssh").creatingDirectory()
            let keys = place.appendingPathComponent("authorized_keys")
            try Data((other + "\n").utf8).write(to: keys)
            let program = OwnerAccess.installGuarded(key, file: keys.path)
            let put = try run(sh, ["-c", program], environment: path)
            #expect(put.status == 0 && OwnerAccess.isInPlace(put.output), "\(sh) said: \(put.output)")
            #expect(try String(contentsOf: keys, encoding: .utf8) == other + "\n" + key.publicLine + "\n")
            #expect(try String(contentsOf: said, encoding: .utf8) == "9 held", "\(sh)")
            let lock = place.appendingPathComponent(".founderizer-keys.lock").path
            let mode = try #require(try FileManager.default.attributesOfItem(atPath: lock)[.posixPermissions] as? NSNumber)
            #expect(mode.intValue == 0o600)

            try Data((other + "\n").utf8).write(to: keys)
            try Data(("SHA256:another\n" + key.fingerprint + "\n").utf8).write(to: place.appendingPathComponent(".founderizer-retired-keys"))
            let refused = try run(sh, ["-c", program], environment: path)
            #expect(refused.status == 12 && refused.output.contains("retired_key_refused:" + key.fingerprint), "\(sh) said: \(refused.output)")
            #expect(!OwnerAccess.isInPlace(refused.output))
            #expect(try String(contentsOf: keys, encoding: .utf8) == other + "\n")
        }
        #expect(OwnerAccess.fingerprint(ofLine: key.publicLine) == key.fingerprint)
    }

    /// **The server's program refuses what would widen root's way in, and takes out every line of the old key**
    /// (`OwnerAccess.remoteRotateScript`; the second reader's 7 of 2 December 2026), run by this Mac's own Python on
    /// folders of the test's own. Refused, with nothing written: an `authorized_keys` that is a link or a second name of
    /// another file, a key folder that is a link or that its group can write, a new key that `.founderizer-retired-keys`
    /// names (`retired_key_refused:`, exit 12), and a new key that a line with options of its own names already, which a
    /// plain line beside it would widen. A prune writes the retired list, then takes out the old key's own line, its
    /// `cert-authority` line and a line that names it in a quoted option; every other line stays byte for byte (a
    /// carriage return, a byte that is no UTF-8, no new line at the end of the file). A prune whose new line is not there
    /// changes nothing.
    @Test func theServersProgramRefusesWhatWouldWidenRootAndTakesOutEveryOldLine() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try #require(OwnerAccessKey(seed: Self.seed))
        let new = try #require(OwnerAccessKey(seed: Data((0..<32).map { UInt8($0 * 3 + 11) })))
        let third = try #require(OwnerAccessKey(seed: Data((0..<32).map { UInt8($0 * 5 + 9) })))
        func blob(_ key: OwnerAccessKey) -> String { String(key.publicLine.split(separator: " ")[1]) }
        func server(_ name: String, _ keys: Data) throws -> URL {
            let place = folder.appendingPathComponent(name).creatingDirectory().appendingPathComponent(".ssh").creatingDirectory()
            try keys.write(to: place.appendingPathComponent("authorized_keys"))
            return place
        }
        func program(_ place: URL, _ arguments: [String]) throws -> (status: Int32, output: String) {
            try run("/usr/bin/python3", ["-c", OwnerAccess.remoteRotateScript, arguments[0], place.path] + arguments.dropFirst())
        }
        let held = Data((old.publicLine + "\n").utf8)

        let outside = folder.appendingPathComponent("outside")
        try held.write(to: outside)
        let linked = folder.appendingPathComponent("linked").creatingDirectory().appendingPathComponent(".ssh").creatingDirectory()
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("authorized_keys"), withDestinationURL: outside)
        let twice = try server("twice", Data())
        try FileManager.default.removeItem(at: twice.appendingPathComponent("authorized_keys"))
        try FileManager.default.linkItem(at: outside, to: twice.appendingPathComponent("authorized_keys"))
        let folderLink = folder.appendingPathComponent("folder-link").creatingDirectory().appendingPathComponent(".ssh")
        try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: linked)
        let open = try server("open", held)
        try FileManager.default.setAttributes([.posixPermissions: 0o770], ofItemAtPath: open.path)
        for place in [linked, twice, folderLink, open] {
            let said = try program(place, ["append", new.publicLine])
            #expect(said.status != 0 && !said.output.contains("founderizer-rotate-appended"), "\(place.path): \(said.output)")
        }
        #expect(try Data(contentsOf: outside) == held)
        #expect(try Data(contentsOf: open.appendingPathComponent("authorized_keys")) == held)

        let ledgered = try server("ledgered", held)
        try Data((new.fingerprint + "\n").utf8).write(to: ledgered.appendingPathComponent(".founderizer-retired-keys"))
        let refused = try program(ledgered, ["append", new.publicLine])
        #expect(refused.status == 12 && refused.output.contains("retired_key_refused:" + new.fingerprint), "\(refused.output)")
        #expect(try Data(contentsOf: ledgered.appendingPathComponent("authorized_keys")) == held)
        let restricted = Data((old.publicLine + "\nrestrict,command=\"true\" " + new.publicLine + "\n").utf8)
        let narrow = try server("narrow", restricted)
        #expect(try program(narrow, ["append", new.publicLine]).status != 0)
        #expect(try Data(contentsOf: narrow.appendingPathComponent("authorized_keys")) == restricted)

        let kept = [Data(("ssh-ed25519 " + blob(third) + " founderizer@Studio\r").utf8), Data("# a note ".utf8) + Data([0xFF])]
        let gone = [Data(old.publicLine.utf8), Data(("cert-authority ssh-ed25519 " + blob(old) + " a CA").utf8),
                    Data(("command=\"echo " + blob(old) + "\" ssh-ed25519 " + blob(third) + " x").utf8)]
        let mixed = [kept[0], gone[0], gone[1], kept[1], gone[2]].reduce(Data()) { $0 + $1 + Data("\n".utf8) }
        let missing = try server("missing", mixed)
        #expect(try program(missing, ["prune", new.publicLine, old.fingerprint]).status != 0)
        #expect(try Data(contentsOf: missing.appendingPathComponent("authorized_keys")) == mixed)
        #expect(!FileManager.default.fileExists(atPath: missing.appendingPathComponent(".founderizer-retired-keys").path))
        let pruned = try server("pruned", mixed + Data(new.publicLine.utf8))
        let said = try program(pruned, ["prune", new.publicLine, old.fingerprint])
        #expect(said.status == 0 && said.output.contains("founderizer-rotate-pruned:" + new.fingerprint), "\(said.output)")
        let file = pruned.appendingPathComponent("authorized_keys")
        let left = [kept[0], kept[1], Data(new.publicLine.utf8)].reduce(Data()) { $0 + $1 + Data("\n".utf8) }
        #expect(try Data(contentsOf: file) == left)
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
        #expect(mode.intValue == 0o600)
        #expect(try String(contentsOf: pruned.appendingPathComponent(".founderizer-retired-keys"), encoding: .utf8)
                == old.fingerprint + "\n")
    }
}

/// **A stand-in for the hub's `POST /ui/restore`**, which opens no port: it keeps the body that came, and the folders
/// of a restore's file in the temporary folder at that moment, and answers as the hub does.
final class RestoreHub: URLProtocol, @unchecked Sendable {
    final class State: @unchecked Sendable {
        let host: String
        var body: Data?
        var folders: Set<String> = []
        init(host: String) { self.host = host }
    }
    nonisolated(unsafe) private static var hubs: [String: State] = [:]
    private static let lock = NSLock()

    static func hub(_ host: String) -> State {
        lock.lock(); defer { lock.unlock() }
        let state = State(host: host)
        hubs[host] = state
        return state
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lock.lock()
        let state = Self.hubs[request.url?.host ?? ""]
        Self.lock.unlock()
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(buffer, count: read)
            }
            stream.close()
        }
        state?.body = body
        state?.folders = Set(((try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? [])
            .filter { $0.hasPrefix("founderizer-restore-") })
        let json = #"{"ok": true, "fleet_id": "0f1e2d3c4b5a6978", "made_at": null, "records_bytes": 18816, "files": [], "changed": [], "removed": [], "keep_replaced": false, "restarting": true, "replayed": null}"#
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class LockBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ newValue: T) { lock.withLock { value = newValue } }
    func mutate(_ body: (inout T) -> Void) { lock.withLock { body(&value) } }
}

private extension URL {
    /// The folder, made for its owner alone when it is not there.
    func creatingDirectory() -> URL {
        try? FileManager.default.createDirectory(at: self, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return self
    }
}
