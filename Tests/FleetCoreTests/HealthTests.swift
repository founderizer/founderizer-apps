import Foundation
#if os(macOS)
import Network
#endif
import Testing
@testable import FleetCore

@Test func healthBindsGenerationAndDoesNotTurnMissingMeasuresIntoZero() throws {
    let data = Data(#"{"db":"generation","ok":true,"time":100,"hub":{"integrity":{}},"helpers":[],"warnings":[]}"#.utf8)
    let health = try JSONDecoder().decode(FleetHealth.self, from: data)
    try health.validate(database: "generation")
    #expect(health.hub.disk_free_bytes == nil)
    #expect(health.hub.db_bytes == nil)
    #expect(health.hub.integrity.result == nil)
    #expect(throws: (any Error).self) { try health.validate(database: "different") }
}

/// **The health reading this Mac keeps with the fleet's reads back whole, and only for its own hub generation** (the
/// polish of 30 October 2026): the Settings dot draws from it in a launch's first frame.
@Test func aKeptHealthReadingReadsBackForItsOwnGeneration() throws {
    let read = try JSONDecoder().decode(FleetHealth.self, from: JSONSerialization.data(withJSONObject: [
        "db": "generation", "ok": false, "time": 100,
        "hub": ["db_bytes": 100, "disk_free_bytes": 2048, "integrity": ["result": "ok", "at": 99]],
        "helpers": [["agent": "mini", "last_seen": 90, "offline": true]],
        "warnings": [["kind": "helper_offline", "detail": "Silent since 23:06.", "fix": "Check it.", "agent": "mini"],
                     ["kind": "backup_missing", "detail": "None saved yet."]],
        "backups_enabled": true]))
    let data = try JSONEncoder().encode(read)
    let kept = try #require(FleetHealth.kept(data, database: "generation"))
    #expect(kept.warnings.map(\.kind) == ["helper_offline", "backup_missing"])
    #expect(kept.warnings.first?.agent == "mini" && kept.warnings.first?.fix == "Check it.")
    #expect(FleetHealth.blocks(kept.warnings).map(\.title) == FleetHealth.blocks(read.warnings).map(\.title))
    #expect(kept.helpers.first?.offline == true && kept.hub.disk_free_bytes == 2048 && kept.takesCopies)
    // Another hub generation, or a file that is no reading, keeps nothing.
    #expect(FleetHealth.kept(data, database: "another") == nil)
    #expect(FleetHealth.kept(Data("not json".utf8), database: "generation") == nil)
}

/// **A kept health reading goes when a health read of this launch fails** (review B, round 4 of 30 October 2026): the
/// Settings dot showed the last launch's warnings until System status or Servers read the health again.
@Test func aKeptHealthReadingGoesWhenAHealthReadFails() throws {
    let read = try JSONDecoder().decode(FleetHealth.self, from: JSONSerialization.data(withJSONObject: [
        "db": "generation", "ok": false, "time": 100, "hub": ["integrity": [String: Any]()], "helpers": [Any](),
        "warnings": [["kind": "backup_missing", "detail": "None saved yet."]]]))
    var kept = KeptReading(read)
    #expect(kept.reading(of: "generation")?.warnings.map(\.kind) == ["backup_missing"])
    #expect(kept.reading(of: "another") == nil)
    kept.readFailed()
    #expect(kept.reading(of: "generation") == nil)
}

@Test func healthRejectsContradictoryOrDuplicateStatus() throws {
    func health(_ helpers: [[String: Any]], _ warnings: [[String: Any]], bytes: Int = 100) throws -> FleetHealth {
        try JSONDecoder().decode(FleetHealth.self, from: JSONSerialization.data(withJSONObject: [
            "db": "generation", "ok": true, "time": 100,
            "hub": ["db_bytes": bytes, "integrity": ["result": "ok", "at": 99]],
            "helpers": helpers, "warnings": warnings]))
    }
    #expect(throws: (any Error).self) { try health([], [["kind": "disk_low", "detail": "Low disk"]]).validate(database: "generation") }
    let helper: [String: Any] = ["agent": "vps", "offline": false]
    #expect(throws: (any Error).self) { try health([helper, helper], []).validate(database: "generation") }
    #expect(throws: (any Error).self) { try health([], [], bytes: -1).validate(database: "generation") }
}

/// Every warning the hub can raise carries the one line that puts it right and, when it is about one agent, that
/// agent. The owner, 19 October 2026: a screen that reports something wrong must carry the way to put it right,
/// so this is what decides the button, and no row may be left without one.
@Test func everyWarningKindHasOneActionBehindIt() throws {
    func warning(_ kind: String, agent: String? = nil) -> FleetHealth.Warning {
        FleetHealth.Warning(kind: kind, detail: "something", fix: "do this", agent: agent)
    }
    #expect(warning("backup_missing").act == .saveCopy)
    #expect(warning("backup_old").act == .saveCopy)
    #expect(warning("machine_behind", agent: "vps").act == .update(agent: "vps"))
    #expect(warning("machine_failed", agent: "vps").act == .update(agent: "vps"))
    // A release that did not start on a server: Update cannot help, and nothing on his side settles it.
    #expect(warning("machine_refused", agent: "vps").act == .tellUs)
    #expect(warning("machine_refused").act == .tellUs)
    #expect(warning("machine_stale", agent: "vps").act == .openMachine("vps"))
    #expect(warning("helper_offline", agent: "vps").act == .openMachine("vps"))
    #expect(warning("disk_low", agent: "manager").act == .openMachine("manager"))
    // A session that is not running gets Report a problem: its helper starts it again by itself, so no button of the
    // owner's starts it (`ManagerSession`, 16 November 2026). Its others keep the page where its session and its
    // machine are.
    #expect(warning("manager_down", agent: "manager").act == .tellUs)
    #expect(warning("manager_down").act == .tellUs)
    #expect(warning("manager_signed_out").act == .tellUs)
    #expect(warning("manager_switch_stalled", agent: "manager").act == .openAgent("manager"))
    #expect(warning("manager_limited", agent: "manager").act == .openAgent("manager"))
    #expect(warning("manager_screen", agent: "manager").act == .openAgent("manager"))
    #expect(warning("manager_silent", agent: "manager").act == .openAgent("manager"))
    // The hub's own records and a schema step they refused are ours, not his: saying so is the honest action.
    #expect(warning("integrity").act == .tellUs)
    #expect(warning("schema").act == .tellUs)
    // A hub from before this naming, or a kind this build does not know, still gets a button and never a blank row.
    #expect(warning("machine_behind").act == .tellUs)
    #expect(warning("something_new").act == .tellUs)
    #expect(warning("something_new", agent: "vps").act == .openMachine("vps"))
    for kind in ["backup_missing", "backup_old", "integrity", "schema", "disk_low", "helper_offline",
                 "machine_stale", "machine_behind", "machine_failed", "manager_down", "whatever_next"] {
        #expect(!warning(kind, agent: "vps").title.isEmpty)
        #expect(warning(kind, agent: "vps").act.label.isEmpty == false)
    }
    #expect(warning("machine_behind", agent: "vps").act.label == "Update Vps")
    #expect(warning("manager_down", agent: "manager").act.label == "Report a problem")
    #expect(warning("manager_down", agent: "manager").title == "Manager's session is not running")
    #expect(warning("backup_missing").title == "No copy of your fleet")
    // The hub's kind is never his title: an agent near its limit is said in his words.
    #expect(warning("allowance_pace", agent: "mini").title == "Mini nears its usage limit")
}

@Test func theCopyAndItsWarningComeOffTheSameReading() throws {
    let data = Data(#"""
    {"db":"g","ok":false,"time":100,"backups_enabled":true,
     "backup":{"at":90,"bytes":4096,"sha256":"aa01","age":10},
     "hub":{"integrity":{}},"helpers":[],
     "warnings":[{"kind":"backup_old","detail":"The last confirmed backup is 2 days old.","fix":"Save a new copy."}]}
    """#.utf8)
    let health = try JSONDecoder().decode(FleetHealth.self, from: data)
    // A digest that is not one is a hub this app does not believe, so nothing is offered for confirming.
    #expect(throws: (any Error).self) { try health.validate(database: "g") }
    let good = Data(String(data: data, encoding: .utf8)!
        .replacingOccurrences(of: "\"aa01\"", with: "\"\(String(repeating: "a", count: 64))\"").utf8)
    let read = try JSONDecoder().decode(FleetHealth.self, from: good)
    try read.validate(database: "g")
    #expect(read.takesCopies)
    #expect(read.backup?.bytes == 4096)
    #expect(read.warnings.first?.act == .saveCopy)
    #expect(read.warnings.first?.fix == "Save a new copy.")
}

/// A hub from before owner API 1.5, and one whose team file turned the copy off: neither offers a copy button,
/// and neither raises a copy warning either.
@Test func aHubThatServesNoCopyIsNotOfferedOne() throws {
    let old = try JSONDecoder().decode(FleetHealth.self, from: Data(
        #"{"db":"g","ok":true,"time":1,"hub":{"integrity":{}},"helpers":[],"warnings":[]}"#.utf8))
    #expect(!old.takesCopies)
    #expect(old.backup == nil)
    let off = try JSONDecoder().decode(FleetHealth.self, from: Data(
        #"{"db":"g","ok":true,"time":1,"backups_enabled":false,"hub":{"integrity":{}},"helpers":[],"warnings":[]}"#.utf8))
    #expect(!off.takesCopies)
}

/// The name a copy is offered under comes from the hub, and a hub is still the network: it may not send this Mac
/// up a directory or write a dotfile.
@Test func theNameOfACopyCannotLeaveTheFolderTheOwnerPicks() {
    let time = Date(timeIntervalSince1970: 1_760_000_000)
    #expect(FleetCopy.name(fromDisposition: "attachment; filename=\"founderizer-abc-20261019T101500Z.zip\"")
            == "founderizer-abc-20261019T101500Z.zip")
    #expect(FleetCopy.name(fromDisposition: "attachment; filename=\"../../etc/passwd.zip\"", at: time)
            == "passwd.zip")
    for refused in ["attachment; filename=\"/etc/shadow\"", "attachment; filename=\".bashrc\"",
                    "attachment; filename=\"copy.command\"", "attachment", nil] {
        #expect(FleetCopy.name(fromDisposition: refused, at: time) == "founderizer-20251009T085320Z.zip")
    }
}

/// **A copy has no limit of size; this Mac's free space is its bound** (the owner, 22 November 2026: "why is there a
/// backup limit? it shouldn't?"). Before the first byte is written, the answer's `Content-Length` is read against the
/// free space of the disk: a copy that does not fit, with 256 MiB left free beside it, is refused with both sizes, an
/// answer with no length is refused, because an answer with no end could fill the disk, and a disk whose room the
/// system does not say takes the copy. Near the bound the words never say that the Mac has what the copy needs: what
/// is free is rounded down, the need up (the validator's finding W1, 22 November 2026). The bugs that it catches: a
/// copy that fills the Mac, also to its last byte (the second reader's N2), a size that refuses a copy that fits,
/// "It needs 1.1 GB, and 1.1 GB is free", and a length or a free size that no sum or difference holds, which stops the
/// app (the second reader's R2-2, the reader A3's S2 of 4 December 2026).
@Test func aCopyIsTakenWhenThisMacHasRoomForIt() {
    let gib: Int64 = 1 << 30, reserve: Int64 = 256 << 20
    #expect(FleetCopy.reserve == reserve)
    #expect(FleetCopy.room(length: 300 << 20, free: (300 << 20) + reserve) == nil)
    #expect(FleetCopy.room(length: 300 << 20, free: 300 << 20) == .noRoom(need: (300 << 20) + reserve, free: 300 << 20))
    #expect(FleetCopy.room(length: 5 * gib, free: nil) == nil)
    #expect(FleetCopy.room(length: 0, free: reserve) == nil)
    #expect(FleetCopy.room(length: -1, free: 100 * gib) == .noLength)
    // A length that no sum with the reserve holds is refused, not a trap of the app (the second reader's R2-2), and so
    // is a free size that no difference with the reserve holds (the reader A3's S2).
    #expect(FleetCopy.room(length: .max, free: 100 * gib) == .noRoom(need: .max, free: 100 * gib))
    #expect(FleetCopy.room(length: 0, free: .min) == .noRoom(need: reserve, free: .min))
    let refused = FleetCopy.room(length: gib + gib / 5, free: 2 * gib / 5)
    #expect(refused == .noRoom(need: gib + gib / 5 + reserve, free: 2 * gib / 5))
    #expect(refused?.errorDescription == "This Mac has no room for the copy. It needs "
            + FleetHealth.storageWords(gib + gib / 5 + reserve, rounding: .up) + ", and "
            + FleetHealth.storageWords(2 * gib / 5, rounding: .down) + " is free.")
    let decimal = (0.5).formatted(.number.precision(.fractionLength(1))).dropFirst().first.map(String.init) ?? "."
    #expect(FleetHealth.storageWords(gib + gib / 5) == "1\(decimal)2 GB")
    let bound = Int64(1.13 * Double(gib))          // a copy and its reserve of some 1.1 GB, and 1 MiB less free
    #expect(FleetCopy.room(length: bound - reserve, free: bound - (1 << 20))?.errorDescription
            == "This Mac has no room for the copy. It needs 1\(decimal)2 GB, and 1\(decimal)1 GB is free.")
}

/// **The folders of copies that an earlier process of the app left go at its start** (the second reader's N3, 22
/// November 2026): a quit or an update's restart during a download left the copy's folder with its part in the
/// temporary folder, and nothing removed it. Only folders of that exact name and made before the start go, and a
/// folder `founderizer-copy-<pid>-<UUID>` only when its process runs no more: not one of a process that runs (here this
/// test's own), not one that a copy makes now, not a file or a link of that name (nor what the link names), not a
/// folder of another name, and not one of the older form `founderizer-copy-<UUID>`, which an older app that runs beside
/// this one makes and holds through its save panel. The bugs that they catch: a leftover that stays for good, and a
/// copy that another running app process takes, also an older app's, or another program's folder, that the start
/// removes (the second reader's R2-1 and R3-1).
@Test func theFoldersOfCopiesThatAnEarlierProcessLeftGoAtTheStart() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("leftovers-\(UUID().uuidString)")
    let elsewhere = manager.temporaryDirectory.appendingPathComponent("leftovers-target-\(UUID().uuidString)")
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    try manager.createDirectory(at: elsewhere, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: root); try? manager.removeItem(at: elsewhere) }
    let start = Date(), before = start.addingTimeInterval(-3600)
    func folder(_ name: String, made: Date) throws -> String {
        let place = root.appendingPathComponent(name)
        try manager.createDirectory(at: place, withIntermediateDirectories: false)
        try Data("part".utf8).write(to: place.appendingPathComponent("copy.part"))
        try manager.setAttributes([.creationDate: made], ofItemAtPath: place.path)
        return name
    }
    let ended = Process()                   // a process that ran and ended: its number runs no more
    ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try ended.run()
    ended.waitUntilExit()
    let gone = ended.processIdentifier, mine = getpid()
    let older = try folder("founderizer-copy-" + UUID().uuidString, made: before)
    let leftByAnEnded = try folder("founderizer-copy-\(gone)-" + UUID().uuidString, made: before)
    let held = try folder("founderizer-copy-\(mine)-" + UUID().uuidString, made: before)
    let endedButNew = try folder("founderizer-copy-\(gone)-" + UUID().uuidString, made: start.addingTimeInterval(1))
    let noNumber = try folder("founderizer-copy-x1-" + UUID().uuidString, made: before)
    let arriving = try folder("founderizer-copy-" + UUID().uuidString, made: start.addingTimeInterval(1))
    let notAUUID = try folder("founderizer-copy-notes", made: before)
    let another = try folder("founderizer-copyright-" + UUID().uuidString, made: before)
    let file = "founderizer-copy-" + UUID().uuidString
    try Data("a file".utf8).write(to: root.appendingPathComponent(file))
    try manager.setAttributes([.creationDate: before], ofItemAtPath: root.appendingPathComponent(file).path)
    let link = "founderizer-copy-" + UUID().uuidString
    try manager.createSymbolicLink(at: root.appendingPathComponent(link), withDestinationURL: elsewhere)
    #expect(kill(gone, 0) == -1 && errno == ESRCH, "the ended process's number runs again")
    #expect(FleetCopy.leftoversGone(before: start, in: root) == [leftByAnEnded])
    let stays = try Set(manager.contentsOfDirectory(atPath: root.path))
    #expect(stays == [older, held, endedButNew, noNumber, arriving, notAUUID, another, file, link])
    #expect(manager.fileExists(atPath: elsewhere.path))
}

/// **A copy goes under its name in one step, and a step that fails leaves no file of the save and changes none of his**
/// (`FleetCopy.put`; the audit's finding 2 of 24 November 2026, the validator's M1 and S1 to S3 of 26 November 2026). A
/// put over a file replaces it. A rename that fails after the move (the name is a folder) leaves no file of the save,
/// also none in the system's folder for a safe save, which goes (the reader A2's N5 of 3 December 2026). A folder on
/// another disk with no room refuses before any write, with the system's words for a full disk, while room for the
/// copy and no more is enough there: the reserve is for this Mac's own disk, and the free size that counts is the
/// plain one where the system's size for important usage is 0, as it is on every disk but the boot disk (the reader
/// B3's M1 of 4 December 2026; the two sizes come into `available` through its own parameter: the reader B4's N3).
/// The automatic copy has that room check too, at a new name, where a negative free size counts as none known (the
/// readers' B4 N6 and A4 N2). A copy whose size after the move is not the copy's is never put under the name (the
/// readers' N6 and N7). A put with a new name over a name that is taken keeps that file and nothing else; one whose
/// move fails leaves no empty file of the name. A hidden file of an ended process of this Mac goes at the next
/// automatic copy into its folder; one of a process that runs stays, and so does one of another Mac (the readers' S3
/// and S1 of 3 December 2026), whose process number says nothing here. A symbolic link at the name is replaced, and the
/// file that it points to is not written.
/// Save copy straight to the name on another disk (a stand-in; Hub core's fix rounds of 3 and 4 December 2026, the
/// readers' B3 N6, A3 S1, B3 S1 and A3 S2): with no room for the copy even once his file is gone, his file stays; with
/// room only then, the copy is saved, as main saved it, and so it is with a negative free size, which counts as none
/// known, and with one near Int64.max. A moved file whose size is not the copy's goes, also where his file went before
/// it, but a file that another program put at the name meanwhile stays (on FAT32 such a file can take the moved
/// file's inode, and then it goes: `madeGone`'s limit, which this folder on APFS does not show). The bugs that it
/// catches: a hidden whole copy left per failed rename; no room check, also none for the automatic copy, which then
/// starts its move onto a full disk; the reserve or the 0 of a disk that is not the boot disk (also `important ??
/// plain` back in `available`), which refuse every copy to a USB disk or a share; a negative free size that refuses
/// every automatic copy; no size check; a short file left under a copy's name, which retention then counts;
/// another program's file removed; a room check that refuses what main saved, or a sum that stops the app; a name of
/// his replaced by the automatic copy; an empty file with a copy's name left behind; hidden copies that pile up; a part
/// that another Mac writes into a shared folder removed while it is written; a copy written through a link into a file
/// elsewhere.
@Test func aCopyGoesUnderItsNameInOneStepAndAFailedStepLeavesNoFile() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appendingPathComponent("put-\(UUID().uuidString)")
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    let arriving = manager.temporaryDirectory.appendingPathComponent("put-arriving-\(UUID().uuidString)")
    try manager.createDirectory(at: arriving, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: arriving) }
    let bytes = Data("a copy of the fleet".utf8), his = Data("his own copy".utf8)
    func copy() throws -> URL {
        let file = arriving.appendingPathComponent(UUID().uuidString + ".zip")
        try bytes.write(to: file)
        return file
    }
    func names() throws -> [String] { try manager.contentsOfDirectory(atPath: folder.path).sorted() }
    let name = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261126T080000Z.zip")
    try his.write(to: name)
    // A put replaces his file in one step.
    try FleetCopy.put(try copy(), at: name)
    #expect(try Data(contentsOf: name) == bytes)
    try his.write(to: name)
    // The rename fails after the move: the name is a folder. The copy goes, and so does the system's folder.
    let taken = folder.appendingPathComponent("taken.zip")
    try manager.createDirectory(at: taken, withIntermediateDirectories: false)
    let spare = arriving.appendingPathComponent("spare")
    try manager.createDirectory(at: spare, withIntermediateDirectories: false)
    var spared = FleetCopy.Steps()
    spared.spare = { _ in spare }
    #expect(throws: FleetCopyError.self) {
        try FleetCopy.put(try copy(), at: taken, new: false, free: FleetCopy.freeElsewhere, steps: spared)
    }
    #expect(try names() == [name.lastPathComponent, "taken.zip"] && !manager.fileExists(atPath: spare.path))
    // No room on the other disk: nothing is written, and the copy that arrived stays where it is. Room for the copy
    // and no more is enough. The plain free size counts where the size for important usage is 0.
    let first = try copy()
    let noRoom = FleetCopyError.cannotKeep(String(cString: strerror(ENOSPC)))
    #expect(throws: noRoom) { try FleetCopy.put(first, at: name, free: { _, _ in Int64(bytes.count) - 1 }) }
    #expect(try Data(contentsOf: name) == his && manager.fileExists(atPath: first.path))
    #expect(throws: Never.self) { try FleetCopy.put(try copy(), at: name, free: { _, _ in Int64(bytes.count) }) }
    #expect((try? Data(contentsOf: name)) == bytes)
    try his.write(to: name)
    func available(_ important: Int64?, _ plain: Int?) -> Int64? {
        FleetCopy.available(at: folder, sizes: { _ in (important: important, plain: plain) })
    }
    #expect(available(0, 41_791_488) == 41_791_488 && available(nil, 41_791_488) == 41_791_488)
    #expect(available(627_302_935_418, 556_784_631_808) == 627_302_935_418 && available(0, nil) == nil)
    // The automatic copy's own room check, at a new name: no room refuses before any write, and the name stays free;
    // room for the copy and no more is enough, and so is a negative free size, which counts as none known.
    let fresh = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261126T070000Z.zip")
    let waiting = try copy()
    #expect(throws: noRoom) {
        try FleetCopy.put(waiting, at: fresh, new: true, free: { _, _ in Int64(bytes.count) - 1 })
    }
    #expect(!manager.fileExists(atPath: fresh.path) && manager.fileExists(atPath: waiting.path))
    for room in [Int64(bytes.count), -1] {
        #expect(throws: Never.self) { try FleetCopy.put(try copy(), at: fresh, new: true, free: { _, _ in room }) }
        #expect((try? Data(contentsOf: fresh)) == bytes)
        try? manager.removeItem(at: fresh)
    }
    // A copy whose size after the move is not the copy's is not put under the name.
    var short = FleetCopy.Steps()
    short.moved = { part in try? Data("a cop".utf8).write(to: part) }
    #expect(throws: FleetCopyError.cannotKeep(String(cString: strerror(EIO)))) {
        try FleetCopy.put(try copy(), at: name, new: false, free: FleetCopy.freeElsewhere, steps: short)
    }
    #expect(try Data(contentsOf: name) == his && names() == [name.lastPathComponent, "taken.zip"])
    // A new name that is taken keeps his file and nothing else.
    #expect(throws: FleetCopyError.cannotKeep(String(cString: strerror(EEXIST)))) {
        try FleetCopy.put(first, at: name, new: true)
    }
    #expect(try Data(contentsOf: name) == his && manager.fileExists(atPath: first.path))
    // A new name whose move fails (the copy that arrived is gone) leaves no empty file of that name.
    let other = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261126T090000Z.zip")
    #expect(throws: FleetCopyError.self) {
        try FleetCopy.put(arriving.appendingPathComponent("gone.zip"), at: other, new: true)
    }
    #expect(try names() == [name.lastPathComponent, "taken.zip"])
    // A hidden file of an ended process of this Mac goes at the next automatic copy into that folder; one of this
    // process stays, and one of another Mac with the ended process's number stays too.
    let ended = Process()
    ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try ended.run()
    ended.waitUntilExit()
    let elsewhere = FleetCopy.macMark == "00000000" ? "11111111" : "00000000"
    let left = FleetCopy.partPrefix + "\(FleetCopy.macMark)-\(ended.processIdentifier)-\(UUID().uuidString).part"
    let running = FleetCopy.partPrefix + "\(FleetCopy.macMark)-\(getpid())-\(UUID().uuidString).part"
    let otherMac = FleetCopy.partPrefix + "\(elsewhere)-\(ended.processIdentifier)-\(UUID().uuidString).part"
    for part in [left, running, otherMac] { try bytes.write(to: folder.appendingPathComponent(part)) }
    #expect(kill(ended.processIdentifier, 0) == -1 && errno == ESRCH, "the ended process's number runs again")
    try FleetCopy.put(first, at: other, new: true)
    #expect(try Data(contentsOf: other) == bytes)
    #expect(try names() == [running, otherMac, name.lastPathComponent, other.lastPathComponent, "taken.zip"].sorted())
    // A link at the name is replaced by the copy, and the file that it pointed to stays as it was.
    let target = arriving.appendingPathComponent("elsewhere.zip")
    try his.write(to: target)
    let link = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261126T100000Z.zip")
    try manager.createSymbolicLink(at: link, withDestinationURL: target)
    try FleetCopy.put(try copy(), at: link)
    #expect(try manager.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType == .typeRegular)
    #expect(try Data(contentsOf: link) == bytes && Data(contentsOf: target) == his)
    // Save copy straight to the name on another disk (a stand-in). A moved file whose size is not the copy's goes; a
    // file that another program put at the name meanwhile stays.
    var straight = FleetCopy.Steps(), cut = FleetCopy.Steps(), meanwhile = FleetCopy.Steps()
    straight.onTemporaryDisk = { _ in false }
    cut.onTemporaryDisk = { _ in false }
    meanwhile.onTemporaryDisk = { _ in false }
    cut.moved = { at in _ = truncate(at.path, 5) }
    meanwhile.moved = { at in
        unlink(at.path)
        try? Data("another's".utf8).write(to: at)
    }
    let chosen = folder.appendingPathComponent("his-copy.zip")
    let ioError = FleetCopyError.cannotKeep(String(cString: strerror(EIO)))
    try his.write(to: chosen)
    #expect(throws: ioError) {
        try FleetCopy.put(try copy(), at: chosen, new: false, free: FleetCopy.freeElsewhere, steps: cut)
    }
    #expect(!manager.fileExists(atPath: chosen.path))
    try his.write(to: chosen)
    #expect(throws: ioError) {
        try FleetCopy.put(try copy(), at: chosen, new: false, free: FleetCopy.freeElsewhere, steps: meanwhile)
    }
    #expect((try? Data(contentsOf: chosen)) == Data("another's".utf8))
    // With no room for the copy even once his file is gone, his file stays; with room only then, the copy is saved, as
    // main saved it, and so it is with a free size that is negative (none known) or near Int64.max.
    try his.write(to: chosen)
    let arrived = try copy()
    #expect(throws: noRoom) {
        try FleetCopy.put(arrived, at: chosen, new: false, free: { _, _ in 0 }, steps: straight)
    }
    #expect((try? Data(contentsOf: chosen)) == his && manager.fileExists(atPath: arrived.path))
    for room in [Int64(bytes.count - his.count), -1, .max] {
        try his.write(to: chosen)
        #expect(throws: Never.self) {
            try FleetCopy.put(try copy(), at: chosen, new: false, free: { _, _ in room }, steps: straight)
        }
        #expect((try? Data(contentsOf: chosen)) == bytes)
    }
}

/// **Save copy writes nothing but the chosen file outside the temporary folder, and never worse than main did**
/// (`FleetCopy.put` without `new`; Hub core's fix rounds of 3 December 2026, the readers' A S1, B M2, A2 S2 and B2 M1).
/// The app has no sandbox, and the save panel opens only the file that it gave, so a list of that folder, a file beside
/// the chosen one, or the system's folder for a safe save at the root of a removable or network disk can bring
/// macOS's question for that disk (or for Desktop, Downloads, iCloud Drive) onto the owner's screen. Over a file on
/// the temporary folder's disk the copy lands in the system's folder for a safe save: while it is written the chosen
/// folder holds only his file, a hidden file that an ended process of this Mac left there stays (no list, no removal),
/// the chosen file is flushed after the rename, and the system's folder goes. Where the system makes no such folder,
/// the copy still goes over his file in one rename, through a folder of the app's own in the temporary folder, so his
/// file stays at the name until then (the reader A3's N5 of 4 December 2026). A file on another disk (a disk
/// stand-in) and a name with no file go as main went: no such folder is asked for, and nothing is written beside the
/// chosen file. The check of the disk reads the name's own disk against the temporary folder's (the readers' A3 N1 and
/// B3 N1; /dev/null, on the system's devfs, is not on it: the reader A4's N3), and a move that can be a rename, to a
/// name with no file or over a file on the copy's own disk, gets the copy's bytes onto the disk before the name (the
/// readers' A3 N2, B3 N5 and A4 N3). The bugs that it catches: the part made beside the chosen file; the chosen folder
/// listed and cleaned; the rename not flushed before the hub is told; the system's folder left behind; the system's
/// folder asked for on another disk, which makes it at that disk's root, or for a name with no file, which reads its
/// folder; a hidden part beside his file where the system makes no such folder, or his file removed first there; a
/// check of the disk that answers yes for every file, or reads the chosen file's own disk; a name that stands over
/// bytes that are not on the disk.
@Test func aSaveCopyWritesInTheChosenFoldersFolderNothingButTheChosenFile() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appendingPathComponent("save-\(UUID().uuidString)")
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    let arriving = manager.temporaryDirectory.appendingPathComponent("save-arriving-\(UUID().uuidString)")
    try manager.createDirectory(at: arriving, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: arriving) }
    let bytes = Data("a copy of the fleet".utf8), his = Data("his own copy".utf8)
    func copy() throws -> URL {
        let file = arriving.appendingPathComponent(UUID().uuidString + ".zip")
        try bytes.write(to: file)
        return file
    }
    func listed(_ at: URL) -> [String] { ((try? manager.contentsOfDirectory(atPath: at.path)) ?? []).sorted() }
    func inode(_ path: String) -> ino_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_ino : nil
    }
    let ended = Process()
    ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try ended.run()
    ended.waitUntilExit()
    let stale = FleetCopy.partPrefix + "\(FleetCopy.macMark)-\(ended.processIdentifier)-\(UUID().uuidString).part"
    try bytes.write(to: folder.appendingPathComponent(stale))
    let chosen = folder.appendingPathComponent("his-copy.zip")
    try his.write(to: chosen)
    let spare = manager.temporaryDirectory.appendingPathComponent("save-spare-\(UUID().uuidString)")
    try manager.createDirectory(at: spare, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: spare) }
    var steps = FleetCopy.Steps()
    steps.spare = { _ in spare }
    var whileWritten: [String] = [], inSpare: [String] = [], renamed = false, flushedAfter: ino_t?, hisAtRename = false
    steps.landed = { whileWritten = listed(folder); inSpare = listed(spare) }
    steps.rename = { from, to in
        renamed = true
        hisAtRename = (try? Data(contentsOf: URL(fileURLWithPath: to))) == his
        return Darwin.rename(from, to) == 0 ? 0 : errno
    }
    steps.flush = { descriptor in
        var info = stat()
        if renamed { flushedAfter = fstat(descriptor, &info) == 0 ? info.st_ino : nil }
        return FleetCopy.fullFlush(descriptor)
    }
    try FleetCopy.put(try copy(), at: chosen, new: false, free: FleetCopy.freeElsewhere, steps: steps)
    #expect(whileWritten == [stale, "his-copy.zip"].sorted() && inSpare == ["his-copy.zip"])
    #expect(try Data(contentsOf: chosen) == bytes && flushedAfter == inode(chosen.path))
    #expect(listed(folder) == [stale, "his-copy.zip"].sorted() && !manager.fileExists(atPath: spare.path))
    // Another disk: as main went, a name with no file and his file alike. The temporary folder's disk where the
    // system makes no such folder: his file stays at the name until the rename over it. Nothing is beside the chosen
    // file at any step.
    try manager.removeItem(at: folder.appendingPathComponent(stale))
    try manager.createDirectory(at: spare, withIntermediateDirectories: false)
    var asked = 0, sawMoved: [String] = [], movedYet = false, flushedBefore = false
    steps.moved = { _ in sawMoved = listed(folder); movedYet = true }
    steps.landed = { whileWritten = listed(folder) }
    steps.flush = { descriptor in
        if !movedYet { flushedBefore = true }
        return FleetCopy.fullFlush(descriptor)
    }
    let fresh = folder.appendingPathComponent("new-copy.zip")
    for (elsewhere, place, names) in [(true, fresh, ["his-copy.zip", "new-copy.zip"]),
                                      (true, chosen, ["his-copy.zip", "new-copy.zip"]),
                                      (false, chosen, ["his-copy.zip", "new-copy.zip"])] {
        steps.onTemporaryDisk = { _ in !elsewhere }
        steps.spare = { _ in asked += 1; return elsewhere ? spare : nil }
        try his.write(to: chosen)
        hisAtRename = false
        movedYet = false
        flushedBefore = false
        try FleetCopy.put(try copy(), at: place, new: false, free: FleetCopy.freeElsewhere, steps: steps)
        #expect(try Data(contentsOf: place) == bytes && sawMoved == names && whileWritten == names)
        #expect(hisAtRename == !elsewhere && flushedBefore == elsewhere)
    }
    #expect(asked == 1 && listed(folder) == ["his-copy.zip", "new-copy.zip"] && listed(spare).isEmpty)
    // The default check reads the name's own disk against the temporary folder's: a file on another disk (a disk
    // stand-in, and /dev/null, whose disk is the system's devfs) is not on it, and neither is a name with no file.
    let device = try #require(FleetCopy.disk(of: manager.temporaryDirectory))
    #expect(FleetCopy.onDisk(chosen, device) && !FleetCopy.onDisk(chosen, device &+ 1))
    #expect(!FleetCopy.onDisk(chosen, nil) && !FleetCopy.onDisk(folder.appendingPathComponent("no-copy.zip"), device))
    let onTemporaryDisk = FleetCopy.Steps().onTemporaryDisk
    #expect(onTemporaryDisk(chosen) && !onTemporaryDisk(URL(fileURLWithPath: "/dev/null")))
    // A name with no file asks for no such folder on any disk: its folder is never read. The copy's bytes go onto the
    // disk before the move gives them the name.
    steps.onTemporaryDisk = onTemporaryDisk
    movedYet = false
    flushedBefore = false
    let other = folder.appendingPathComponent("other-copy.zip")
    try FleetCopy.put(try copy(), at: other, new: false, free: FleetCopy.freeElsewhere, steps: steps)
    #expect(asked == 1 && (try? Data(contentsOf: other)) == bytes && flushedBefore)
}

/// **A step that fails never costs the copy that the folder had** (`FleetCopy.put`; the readers' M1 and M2 of 3
/// December 2026, A2 M1, A2 S1, B2 S1 and B2 S2, A3 S1, B3 S1, B3 N3 and the readers' N7). A flush that fails refuses
/// before the rename, in both ways of a put, and so does a `close` that reports a late write error: his file stays byte
/// for byte, no file is left, and the new name stays free; `F_FULLFSYNC` that fails is the flush's failure, and only a
/// disk that does not take it gets `fsync` (which flush lets the save go on: `aFlushIsLetBeOnlyWhereTheDiskTakesNone`).
/// The refusal is in the system's short words, also for an error of Cocoa's. On another disk (a stand-in), where Save
/// copy moves the copy straight to the name, a flush that fails after the move leaves no file at a name that had none,
/// and keeps the copy at a name whose file went, since its bytes can be whole, and so does a size that cannot be read
/// there (the readers' A4 S1 and B4 N1); an `unlink` that answers an error but took his file goes on. A rename that
/// fails after the disk took his file away (an SMB share removes the old file before it asks the server for the rename)
/// puts the copy back under the free name, also on a disk with no `RENAME_EXCL` (exFAT, a share); when that fails too,
/// or when the name cannot be read (a share that stops answering), the copy stays whole where it is, and the refusal
/// names it. The bugs that it catches: a failed flush or `close` that goes on to replace his file with bytes that never
/// landed, which the hub then counts; an `fsync` after a failed `F_FULLFSYNC`, which reports no error that the first
/// call took; Cocoa's sentence, or the wrong words, in the refusal; a doubtful copy left under a name that had no file,
/// or the only copy removed after his file went, also for a size that one read missed; a refusal after an `unlink` that
/// took his file, which costs both; the copy removed after the old one went, so the folder holds no copy at all; a step
/// back with `RENAME_EXCL` only, which leaves the only copy at a hidden path on exFAT and shares.
@Test func aStepThatFailsNeverCostsTheCopyThatTheFolderHad() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appendingPathComponent("fail-\(UUID().uuidString)")
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    let arriving = manager.temporaryDirectory.appendingPathComponent("fail-arriving-\(UUID().uuidString)")
    try manager.createDirectory(at: arriving, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: arriving) }
    let bytes = Data("a copy of the fleet".utf8), his = Data("his own copy".utf8)
    func copy() throws -> URL {
        let file = arriving.appendingPathComponent(UUID().uuidString + ".zip")
        try bytes.write(to: file)
        return file
    }
    func listed() -> [String] { ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    let chosen = folder.appendingPathComponent("his-copy.zip")
    let new = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261203T120000Z.zip")
    try his.write(to: chosen)
    let ioError = FleetCopyError.cannotKeep(String(cString: strerror(EIO)))
    var failing = FleetCopy.Steps(), closing = FleetCopy.Steps()
    failing.flush = { _ in EIO }
    closing.close = { descriptor in
        _ = Darwin.close(descriptor)
        return EIO
    }
    for steps in [failing, closing] {
        for (place, isNew) in [(chosen, false), (new, true)] {
            #expect(throws: ioError) {
                try FleetCopy.put(try copy(), at: place, new: isNew, free: FleetCopy.freeElsewhere, steps: steps)
            }
        }
    }
    #expect((try? Data(contentsOf: chosen)) == his && listed() == ["his-copy.zip"])
    #expect(FleetCopy.fullFlush(-1, full: { _ in EIO }, plain: { _ in 0 }) == EIO)
    #expect(FleetCopy.fullFlush(-1, full: { _ in ENOTSUP }, plain: { _ in 0 }) == 0)
    #expect(FleetCopy.fullFlush(-1, full: { _ in ENOTSUP }, plain: { _ in EIO }) == EIO)
    func words(_ code: Int32) -> String { String(cString: strerror(code)) }
    func cocoa(_ code: Int, under: NSError? = nil) -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: code, userInfo: under.map { [NSUnderlyingErrorKey: $0 as Any] })
    }
    let quota = NSError(domain: NSPOSIXErrorDomain, code: Int(EDQUOT))
    #expect(FleetCopy.reason(quota) == words(EDQUOT))
    #expect(FleetCopy.reason(cocoa(NSFileWriteUnknownError, under: quota)) == words(EDQUOT))
    #expect(FleetCopy.reason(cocoa(NSFileWriteOutOfSpaceError)) == words(ENOSPC))
    #expect(FleetCopy.reason(cocoa(NSFileWriteVolumeReadOnlyError)) == words(EROFS))
    #expect(FleetCopy.reason(cocoa(NSFileReadUnknownError)) == words(EIO))
    #expect(FleetCopy.reason(URLError(.timedOut)) == words(EIO))
    // On another disk (a stand-in), a flush that fails after the move: a name that had no file keeps none, and a name
    // whose file went keeps the copy. An unlink that answers an error after it took his file goes on.
    var late = FleetCopy.Steps(), lost = FleetCopy.Steps(), moved = false
    late.onTemporaryDisk = { _ in false }
    late.moved = { _ in moved = true }
    late.flush = { descriptor in moved ? EIO : FleetCopy.fullFlush(descriptor) }
    let fresh = folder.appendingPathComponent("new-copy.zip")
    #expect(throws: ioError) {
        try FleetCopy.put(try copy(), at: fresh, new: false, free: FleetCopy.freeElsewhere, steps: late)
    }
    #expect(!manager.fileExists(atPath: fresh.path))
    try? manager.removeItem(at: fresh)
    moved = false
    #expect(throws: ioError) {
        try FleetCopy.put(try copy(), at: chosen, new: false, free: FleetCopy.freeElsewhere, steps: late)
    }
    #expect((try? Data(contentsOf: chosen)) == bytes)
    lost.onTemporaryDisk = { _ in false }
    lost.remove = { path in
        _ = unlink(path)
        return ETIMEDOUT
    }
    try his.write(to: chosen)
    #expect(throws: Never.self) {
        try FleetCopy.put(try copy(), at: chosen, new: false, free: FleetCopy.freeElsewhere, steps: lost)
    }
    #expect((try? Data(contentsOf: chosen)) == bytes)
    try his.write(to: chosen)
    try? manager.removeItem(at: new)
    // A size that cannot be read after the move (a share that misses one answer) refuses, and the copy stays at a
    // name whose file went, since its bytes can be whole.
    var unread = FleetCopy.Steps()
    unread.onTemporaryDisk = { _ in false }
    unread.size = { _ in nil }
    #expect(throws: ioError) {
        try FleetCopy.put(try copy(), at: chosen, new: false, free: FleetCopy.freeElsewhere, steps: unread)
    }
    #expect((try? Data(contentsOf: chosen)) == bytes)
    try his.write(to: chosen)
    // The disk takes his file away, then its rename fails: the copy goes back under the name.
    var smb = FleetCopy.Steps()
    smb.rename = { _, place in unlink(place); return EIO }
    try FleetCopy.put(try copy(), at: chosen, new: false, free: FleetCopy.freeElsewhere, steps: smb)
    #expect(try Data(contentsOf: chosen) == bytes)
    // The same on a disk with no RENAME_EXCL, where the rename fails once (a share's blip).
    var blip = smb, renames = 0
    blip.exclusive = { _, _ in ENOTSUP }
    blip.rename = { from, place in
        renames += 1
        if renames == 1 { unlink(place); return EIO }
        return Darwin.rename(from, place) == 0 ? 0 : errno
    }
    try his.write(to: chosen)
    try FleetCopy.put(try copy(), at: chosen, new: false, free: FleetCopy.freeElsewhere, steps: blip)
    #expect(try Data(contentsOf: chosen) == bytes && renames == 2 && listed() == ["his-copy.zip"])
    // And when the step back fails too, or the name cannot be read (ETIMEDOUT), the copy stays where it is, and the
    // refusal names it.
    var back = smb, silent = smb
    back.exclusive = { _, _ in EIO }
    silent.look = { _ in ETIMEDOUT }
    for failing in [back, silent] {
        try his.write(to: chosen)
        var refusal = ""
        do {
            try FleetCopy.put(try copy(), at: chosen, new: false, free: FleetCopy.freeElsewhere, steps: failing)
        } catch {
            refusal = (error as? LocalizedError)?.errorDescription ?? ""
        }
        let said = refusal.range(of: #"\((/.+)\)$"#, options: .regularExpression)
            .map { String(refusal[$0].dropFirst().dropLast()) }
        #expect(refusal.hasPrefix("The copy could not be saved: Input/output error (") && said != nil)
        #expect(said.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) } == bytes)
        if let said { try? manager.removeItem(at: URL(fileURLWithPath: said).deletingLastPathComponent()) }
    }
}

/// **A flush that fails lets the save go on only where the disk takes no flush** (`FleetCopy.flushed` and
/// `folderFlushed`; the readers' B4 S1, B5 S1, A5 N1, A5 N3 and A5 N5 of 4 December 2026). A file opens for writing
/// for its flush, so a share's server that flushes only a handle with write access (Samba, here a stand-in that
/// answers EACCES through a descriptor for reading) takes it, in each way of a put. Where the open for writing is
/// refused for its access (a file of mode 0400), the file opens for reading, its flush runs, and its EACCES is let be;
/// so is a folder's, which opens only for reading, on a disk that is not mounted read-only. An EACCES or EPERM through
/// a descriptor for writing refuses; an open for writing that says the disk is read-only (EROFS) refuses before any
/// flush; a folder flush that fails refuses, also an EACCES where the folder's disk is mounted read-only (as a
/// read-only FAT32 or exFAT disk answers), and the copy then stays under its name; a link that another program puts at
/// the name is not followed. The bugs that it catches: a flush through a descriptor for reading only, which Samba
/// refuses, so every copy to a NAS refuses; a file that does not open for writing refused, or let go with no flush; a
/// disk that took no write, or a lost write that the server refused, told to the hub as a copy (an EACCES or EPERM let
/// be through a descriptor for writing, a read-only disk's EROFS taken for a refused access, a folder's EACCES let be
/// on a read-only disk, a failed folder flush let be); a mount check that never says read-only; a file opened for
/// writing through a link.
@Test func aFlushIsLetBeOnlyWhereTheDiskTakesNone() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appendingPathComponent("flush-\(UUID().uuidString)")
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    let arriving = manager.temporaryDirectory.appendingPathComponent("flush-arriving-\(UUID().uuidString)")
    try manager.createDirectory(at: arriving, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: arriving) }
    let bytes = Data("a copy of the fleet".utf8), his = Data("his own copy".utf8)
    func copy() throws -> URL {
        let file = arriving.appendingPathComponent(UUID().uuidString + ".zip")
        try bytes.write(to: file)
        return file
    }
    func put(_ place: URL, new: Bool = false, _ steps: FleetCopy.Steps) throws {
        try FleetCopy.put(try copy(), at: place, new: new, free: FleetCopy.freeElsewhere, steps: steps)
    }
    func saved(_ place: URL, new: Bool = false, _ steps: FleetCopy.Steps) -> Bool {
        (try? put(place, new: new, steps)) != nil && (try? Data(contentsOf: place)) == bytes
    }
    func refusal(_ code: Int32) -> FleetCopyError { .cannotKeep(String(cString: strerror(code))) }
    func isFolder(_ descriptor: Int32) -> Bool {
        var info = stat()
        return fstat(descriptor, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
    func listed() -> [String] { ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    let chosen = folder.appendingPathComponent("his-copy.zip")
    let new = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261204T120000Z.zip")
    try his.write(to: chosen)
    // An EACCES or EPERM of a flush through a descriptor for writing refuses, in both ways of a put.
    var refusing = FleetCopy.Steps(), answer = EACCES
    refusing.flush = { _ in answer }
    for (place, isNew) in [(chosen, false), (new, true)] {
        answer = EACCES
        #expect(throws: refusal(EACCES)) { try put(place, new: isNew, refusing) }
        try? manager.removeItem(at: new)
        answer = EPERM
        #expect(throws: refusal(EPERM)) { try put(place, new: isNew, refusing) }
        try? manager.removeItem(at: new)
    }
    #expect((try? Data(contentsOf: chosen)) == his && listed() == ["his-copy.zip"])
    // A share's server that flushes no handle with no write access: each way of a put saves, a file that does not
    // open for writing (mode 0400) is flushed through a descriptor for reading, and that flush's EACCES is let be, as
    // is a folder's on a disk that is not mounted read-only.
    var share = FleetCopy.Steps(), flushedForReading = 0
    share.flush = { descriptor in
        guard fcntl(descriptor, F_GETFL) & O_ACCMODE == O_RDONLY else { return FleetCopy.fullFlush(descriptor) }
        if !isFolder(descriptor) { flushedForReading += 1 }
        return EACCES
    }
    var shareStraight = share
    shareStraight.onTemporaryDisk = { _ in false }
    var shareLocked = shareStraight
    shareLocked.moved = { at in _ = chmod(at.path, 0o400) }
    let straight = folder.appendingPathComponent("straight-copy.zip")
    let locked = folder.appendingPathComponent("locked-copy.zip")
    #expect(saved(chosen, share))
    #expect(saved(straight, shareStraight))
    #expect(saved(new, new: true, share))
    #expect(saved(locked, shareLocked))
    #expect(flushedForReading == 1)
    for place in [straight, locked, new] { try? manager.removeItem(at: place) }
    // An open for writing that says the disk is read-only refuses, with no flush through a descriptor for reading,
    // which a read-only FAT32 or exFAT disk answers with EACCES, and APFS or HFS+ with EROFS (here 0: the open's
    // answer alone refuses).
    try his.write(to: chosen)
    var readOnly = FleetCopy.Steps()
    readOnly.open = { path, flags in
        flags & O_ACCMODE == O_WRONLY ? -EROFS : FleetCopy.Steps().open(path, flags)
    }
    for (place, isNew) in [(chosen, false), (new, true)] {
        #expect(throws: refusal(EROFS)) { try put(place, new: isNew, readOnly) }
    }
    #expect((try? Data(contentsOf: chosen)) == his && listed() == ["his-copy.zip"])
    // A folder flush that fails refuses, and the copy stays under its name; so does a folder's EACCES where the
    // folder's disk is mounted read-only. The system says that this Mac's system volume ("/") is mounted read-only,
    // and the temporary folder's disk is not.
    var folderFails = FleetCopy.Steps(), folderAnswer = EIO
    folderFails.flush = { descriptor in isFolder(descriptor) ? folderAnswer : FleetCopy.fullFlush(descriptor) }
    #expect(throws: refusal(EIO)) { try put(new, new: true, folderFails) }
    #expect((try? Data(contentsOf: new)) == bytes)
    try? manager.removeItem(at: new)
    folderAnswer = EACCES
    folderFails.mountedReadOnly = { _ in true }
    #expect(throws: refusal(EACCES)) { try put(new, new: true, folderFails) }
    #expect((try? Data(contentsOf: new)) == bytes)
    try? manager.removeItem(at: new)
    let mounted = FleetCopy.Steps().mountedReadOnly
    #expect(mounted(URL(fileURLWithPath: "/")) && !mounted(folder))
    // A link that another program puts at the name before the flush is not followed: the put refuses, the file that
    // it points to stays as it was, and no file is left at the name.
    let target = arriving.appendingPathComponent("elsewhere.zip")
    try his.write(to: target)
    var linked = FleetCopy.Steps()
    linked.moved = { at in
        unlink(at.path)
        _ = symlink(target.path, at.path)
    }
    linked.size = { _ in Int64(bytes.count) }
    #expect(throws: refusal(ELOOP)) { try put(new, new: true, linked) }
    #expect(!manager.fileExists(atPath: new.path) && (try? Data(contentsOf: target)) == his)
    try? manager.removeItem(at: new)
}

/// **A new name that a file takes while the copy lands keeps that file** (`FleetCopy.put` with `new`, the automatic
/// copy's; the Save path's open point 3, 3 December 2026). The part is written and flushed, and right before its
/// rename a file of the owner's comes to the name. The rename refuses ("File exists"): that file stays byte for byte,
/// the part goes, nothing else is kept, and while the part was written no file stood at the name. A put that works
/// flushes the folder after its rename (the readers' S2 of 3 December 2026). The bugs that it catches: a plain
/// rename, which replaces the file that came; an empty file that holds the name while the part is written, which an
/// app that ends in the middle leaves with a copy's name; a new name that is not on the disk when the hub is told.
@Test func aNewNameThatAFileTakesWhileTheCopyLandsKeepsThatFile() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appendingPathComponent("put-new-\(UUID().uuidString)")
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    let arriving = manager.temporaryDirectory.appendingPathComponent("put-new-arriving-\(UUID().uuidString)")
    try manager.createDirectory(at: arriving, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: arriving) }
    let copy = arriving.appendingPathComponent("copy.zip"), his = Data("his own copy".utf8)
    try Data("a copy of the fleet".utf8).write(to: copy)
    let name = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261203T080000Z.zip")
    func listed() -> [String] { ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    var whileWritten: [String] = []
    var refusal: FleetCopyError?
    var steps = FleetCopy.Steps()
    steps.landed = {
        whileWritten = listed()
        try? his.write(to: name)
    }
    do {
        try FleetCopy.put(copy, at: name, new: true, free: FleetCopy.freeElsewhere, steps: steps)
    } catch {
        refusal = error as? FleetCopyError
    }
    #expect(refusal == .cannotKeep(String(cString: strerror(EEXIST))))
    #expect(whileWritten.count == 1 && whileWritten.first?.hasPrefix(FleetCopy.partPrefix) == true)
    #expect(try Data(contentsOf: name) == his)
    #expect(listed() == [name.lastPathComponent])
    // A put that works flushes the folder after the rename.
    try Data("a copy of the fleet".utf8).write(to: copy)
    var lastFlushedAFolder = false
    steps.landed = {}
    steps.flush = { descriptor in
        var info = stat()
        lastFlushedAFolder = fstat(descriptor, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        return FleetCopy.fullFlush(descriptor)
    }
    let later = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261203T090000Z.zip")
    try FleetCopy.put(copy, at: later, new: true, free: FleetCopy.freeElsewhere, steps: steps)
    #expect(lastFlushedAFolder && listed() == [name.lastPathComponent, later.lastPathComponent])
}

/// **On a disk with no `RENAME_EXCL` a new name still never replaces a file, and leaves no empty one**
/// (`FleetCopy.renameNew`'s fallback, for an exFAT disk or a share that answers ENOTSUP, EOPNOTSUPP or ENOSYS). A free
/// name gets the part; a taken name keeps its file; a rename that fails after the name was made new takes that empty
/// file away again, and only that one: a file that another program put at the name before the failure stays (the
/// reader A's S4 of 3 December 2026). The bugs that it catches: a fallback to a plain rename, which replaces his file;
/// an empty file left at a copy's name; a cleanup that removes whatever stands at the name.
@Test func aDiskWithNoExclusiveRenameNeverReplacesAFileAndLeavesNoEmptyOne() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appendingPathComponent("put-fallback-\(UUID().uuidString)")
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    func listed() throws -> [String] { try manager.contentsOfDirectory(atPath: folder.path).sorted() }
    let bytes = Data("a copy of the fleet".utf8), his = Data("his own copy".utf8), another = Data("another's".utf8)
    let part = folder.appendingPathComponent(FleetCopy.partName())
    let free = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261203T090000Z.zip")
    let taken = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261203T100000Z.zip")
    let gone = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261203T110000Z.zip")
    let came = folder.appendingPathComponent("founderizer-0f1e2d3c4b5a6978-20261203T120000Z.zip")
    try his.write(to: taken)
    for refusal in [ENOTSUP, EOPNOTSUPP, ENOSYS] {
        var steps = FleetCopy.Steps()
        steps.exclusive = { _, _ in refusal }
        try bytes.write(to: part)
        try? manager.removeItem(at: free)
        try FleetCopy.renameNew(part, to: free, steps: steps)
        #expect(try Data(contentsOf: free) == bytes)
    }
    var steps = FleetCopy.Steps()
    steps.exclusive = { _, _ in ENOTSUP }
    try bytes.write(to: part)
    #expect(throws: FleetCopyError.cannotKeep(String(cString: strerror(EEXIST)))) {
        try FleetCopy.renameNew(part, to: taken, steps: steps)
    }
    #expect(try Data(contentsOf: taken) == his)
    try manager.removeItem(at: part)
    #expect(throws: FleetCopyError.self) { try FleetCopy.renameNew(part, to: gone, steps: steps) }
    // Another program puts its file at the name before the rename fails: that file stays.
    try bytes.write(to: part)
    steps.rename = { _, place in
        unlink(place)
        try? another.write(to: URL(fileURLWithPath: place))
        return EIO
    }
    #expect(throws: FleetCopyError.cannotKeep(String(cString: strerror(EIO)))) {
        try FleetCopy.renameNew(part, to: came, steps: steps)
    }
    #expect(try Data(contentsOf: came) == another)
    try manager.removeItem(at: part)
    #expect(try listed() == [free.lastPathComponent, taken.lastPathComponent, came.lastPathComponent])
}

/// "The manager is not signed in" does not stand over the manager's own setup or sign-in, which is that sign-in; it
/// stands over every other page, and every other warning stands over its setup too.
@Test func theNotSignedInBandDoesNotStandOverTheManagersOwnSignIn() {
    #expect(ManagerSession.signedOutKind == "signed_out")
    #expect(!ManagerSession.bandShows(kind: "signed_out", overItsSetup: true))
    #expect(ManagerSession.bandShows(kind: "signed_out", overItsSetup: false))
    for kind in ["down", "limited", "screen", "silent", "switching", "switch_stalled", "", "SIGNED_OUT"] {
        #expect(ManagerSession.bandShows(kind: kind, overItsSetup: true))
    }
    #expect(ManagerSession.bandShows(kind: nil, overItsSetup: true))
}

/// The start of the manager's standing session (`manager_start`) stays a command of the owner's own agent
/// (`start_manager_session`), and no button of his: the machine's own helper starts a session that went by itself, so
/// a start asked for one that it was already making (16 November 2026).
@Test func theStartIsTheOwnersAgentsCommandOnly() throws {
    #expect(ManagerSession.feature == "manager_start")
    #expect(ManagerSession.downKind == "down")
    let command = OwnerCommand.managerStart(agent: "manager")
    #expect(command.route == "ui/machines/manager/manager")
    #expect(command.requiredFeature == "manager_start")
    #expect(command.fields == ["agent": "manager"])
    #expect(command.label == "Start the session of Manager")
    // It carries no input of its own: the route names the agent, and the hub takes nothing else.
    let body = try command.bodyFields(text: "")
    #expect(body as? [String: String] == ["agent": "manager", "note": ""])
}

/// **What the report form holds when the band of a session that is not running opens it** (the owner's choice of 16
/// November 2026): the problem, and since when in his own clock, a time of today alone and a date before it.
@Test func theBandsReportSaysTheProblemAndSinceWhen() {
    let zone = TimeZone(identifier: "UTC")!
    let since = 1_794_829_515.0
    // The clock is System status's own (`FleetTrouble.since`), whose words follow the Mac's region.
    let today = FleetTrouble.since(since, now: since + 600, zone: zone)
    let before = FleetTrouble.since(since, now: since + 86_400, zone: zone)
    #expect(!today.contains(",") && before.hasSuffix(today) && before != today)
    #expect(ManagerSession.reportText(since: since, now: since + 600, zone: zone)
        == "The manager session is not running, since \(today).")
    #expect(ManagerSession.reportText(since: since, now: since + 86_400, zone: zone)
        == "The manager session is not running, since \(before).")
    // A hub that gave no time: the problem alone, never a time that it did not say.
    #expect(ManagerSession.reportText(since: nil, now: since, zone: zone) == "The manager session is not running.")
    #expect(ManagerSession.reportText(since: 0, now: since, zone: zone) == "The manager session is not running.")
}

/// **Only a session that is not running while its helper answers gets Report a problem on its band** (16 November
/// 2026): its helper starts it again by itself. A server that went silent with a message waiting, another kind, and
/// a hub that names no cause keep the manager's page.
@Test func theBandReportsOnlyASessionThatIsNotRunning() throws {
    func warning(_ json: String) throws -> ManagerWarning {
        try JSONDecoder().decode(ManagerWarning.self, from: Data(json.utf8))
    }
    #expect(ManagerSession.reports(try warning(#"{"kind": "down", "since": 1.0, "cause": "not_running"}"#)))
    #expect(!ManagerSession.reports(try warning(#"{"kind": "down", "since": 1.0, "cause": "server_silent"}"#)))
    #expect(!ManagerSession.reports(try warning(#"{"kind": "down", "since": 1.0}"#)))         // an older hub
    #expect(try warning(#"{"kind": "down", "since": 1.0}"#).cause == nil)
    #expect(!ManagerSession.reports(try warning(#"{"kind": "limited", "since": 1.0, "cause": "not_running"}"#)))
    #expect(!ManagerSession.reports(nil))
    // An older hub's words lose the step that no button takes now, and only that.
    #expect(ManagerSession.bandWords("The manager session is not running. Start it again.")
        == "The manager session is not running.")
    #expect(ManagerSession.bandWords("The manager session is not running.") == "The manager session is not running.")
    #expect(ManagerSession.bandWords("The manager's server has been silent since 12:00; a message waits.")
        == "The manager's server has been silent since 12:00; a message waits.")
    // and its System status row loses that start too, in its words and its fix; another row keeps its fix
    let old = FleetHealth.blocks([
        .init(kind: "manager_down", detail: "The manager session is not running. Start it again.",
              fix: "Start the session of Manager again.", agent: "manager"),
        .init(kind: "tasks_stuck", detail: "2 tasks are stuck.", fix: "Tell Manager what to do with them.", agent: "manager"),
    ])
    #expect(old.map(\.detail) == ["The manager session is not running.", "2 tasks are stuck."])
    #expect(old.map(\.fixes) == [[], ["Tell Manager what to do with them."]])
    #expect(old[0].acts == [.tellUs])
}

/// The kinds the hub raises that had no title of his: each says its thing in his words, never the hub's kind in Title
/// Case ("Timers Stalled"; fix round 2, T-37), in seven words at most.
@Test func everyWarningKindHasATitleInHisWords() {
    for kind in ["allowance_spent", "timers_stalled", "vault_behind", "tasks_stuck", "circles_stuck", "reports_undecided",
                 "vault_pin_ends", "vault_pin_ended", "machine_refused"] {
        let title = FleetHealth.Warning(kind: kind, detail: "x", agent: "mini").title
        #expect(title != kind.replacingOccurrences(of: "_", with: " ").capitalized)
        #expect(title.split(separator: " ").count <= 7)
    }
    #expect(FleetHealth.Warning(kind: "allowance_spent", detail: "x", agent: "nova").title == "Nova reached its usage limit")
    #expect(FleetHealth.Warning(kind: "timers_stalled", detail: "x").title == "The hub's timers stopped")
    // The hub's line names the server and both releases: the title says only what happened.
    #expect(FleetHealth.Warning(kind: "machine_refused", detail: "x", agent: "ana").title == "A release did not start")
    // Package 4 of the vault's gates (C5): the owner's trust in a server's vault, in the Secrets page's own word.
    #expect(FleetHealth.Warning(kind: "vault_pin_ends", detail: "x", agent: "mini").title == "The trust in Mini's vault ends soon")
    #expect(FleetHealth.Warning(kind: "vault_pin_ends", detail: "x").title == "The trust in a server's vault ends soon")
    #expect(FleetHealth.Warning(kind: "vault_pin_ended", detail: "x", agent: "mini").title == "The trust in Mini's vault has ended")
    #expect(FleetHealth.Warning(kind: "vault_pin_ended", detail: "x").title == "The trust in a server's vault has ended")
    #expect(FleetHealth.Warning(kind: "vault_pin_ends", detail: "x", agent: "vps").act == .openMachine("vps"))
}

/// One block for one agent's server, saying each fact once: a server that sent no status beside a helper that is
/// silent is the same fact (fix round 2, T-37: "Silent since 23:06." and not also "No status for ten minutes.").
@Test func oneAgentsWarningsAreOneBlockThatSaysEachFactOnce() {
    let blocks = FleetHealth.blocks([
        .init(kind: "backup_missing", detail: "None saved yet.", fix: "Save one."),
        .init(kind: "helper_offline", detail: "Silent since 23:06.", fix: "Open Mini.", agent: "mini"),
        .init(kind: "machine_stale", detail: "No status for ten minutes.", fix: "Open Mini.", agent: "mini"),
        .init(kind: "allowance_pace", detail: "77% of its week is used.", fix: "Tell Manager.", agent: "nova"),
    ])
    #expect(blocks.map(\.title) == ["No copy of your fleet", "Mini is not answering", "Nova nears its usage limit"])
    #expect(blocks[1].detail == "Silent since 23:06.")
    #expect(blocks[1].fixes == ["Open Mini."])
    #expect(blocks[1].acts == [.openMachine("mini")])
    // A server that is only stale says so: the fact is its own then.
    let stale = FleetHealth.blocks([.init(kind: "machine_stale", detail: "No status for ten minutes.", agent: "vps")])
    #expect(stale.first?.detail == "No status for ten minutes.")
}

/// **Only an agent's server is one block** (review A1, fix round 2): the hub's `agent` names the page a button opens.
/// The manager's limit, its spent allowance, stuck tasks and undecided reports were one block "The manager needs you"
/// with two "Open Manager" buttons, and the hub's stalled timers carried the session's and the disk's facts.
@Test func warningsThatNameOneAgentAreBlocksOfTheirOwnUnlessTheyAreAboutItsServer() {
    let manager = FleetHealth.blocks([
        .init(kind: "manager_limited", detail: "The manager reached its usage limit.", fix: "Answer its limit menu.",
              agent: "manager"),
        .init(kind: "allowance_spent", detail: "All of its 7-day limit is used.", fix: "Sign Manager in to another account.",
              agent: "manager"),
        .init(kind: "tasks_stuck", detail: "2 tasks are stuck.", fix: "Tell Manager what to do with them.", agent: "manager"),
        .init(kind: "reports_undecided", detail: "3 reports wait for a decision.", fix: "Ask Manager to decide them.",
              agent: "manager"),
    ])
    #expect(manager.map(\.title) == ["The manager needs you", "Manager reached its usage limit", "Some tasks are stuck",
                                     "Reports wait for a decision"])
    #expect(manager.allSatisfy { $0.warnings.count == 1 && $0.fixes.count == 1 })
    let hub = FleetHealth.blocks([
        .init(kind: "timers_stalled", detail: "Since 14:53, nothing is restarted.", agent: "manager"),
        .init(kind: "manager_down", detail: "The manager session is not running.", agent: "manager"),
        .init(kind: "disk_low", detail: "The hub disk has 312 MiB free.", agent: "manager"),
    ])
    #expect(hub.map(\.title) == ["The hub's timers stopped", "Manager's session is not running",
                                 "The hub's disk is nearly full"])
    #expect(hub.map(\.detail) == ["Since 14:53, nothing is restarted.", "The manager session is not running.",
                                  "The hub disk has 312 MiB free."])
    // A silent helper and its server's own warnings stay one block; its usage is a block of its own, and an older
    // version is the block of every agent that runs one (4 November 2026). A release that did not start on its server
    // is a block of its own too: in the server's block the silent helper took its title, and its Report a problem.
    let mini = FleetHealth.blocks([
        .init(kind: "helper_offline", detail: "Silent since 23:06.", agent: "mini"),
        .init(kind: "machine_stale", detail: "No status for ten minutes.", agent: "mini"),
        .init(kind: "machine_refused", detail: "mini keeps release 2026.11.676, because release 2026.11.677 did not "
              + "start there. It takes the next release that starts there by itself.", agent: "mini"),
        .init(kind: "machine_behind", detail: "It runs an old revision.", agent: "mini"),
        .init(kind: "allowance_pace", detail: "77% of its week is used.", agent: "mini"),
    ])
    #expect(mini.map(\.title) == ["Mini is not answering", "A release did not start", "Mini runs an older version",
                                  "Mini nears its usage limit"])
    #expect(mini[0].acts == [.openMachine("mini")])
    #expect(mini[1].acts == [.tellUs] && mini[1].detail.hasPrefix("mini keeps release 2026.11.676"))
    #expect(mini[2].acts == [.updateFleet(["mini"])])
    // No block has two buttons with one label.
    for block in manager + hub + mini { #expect(Set(block.acts.map(\.label)).count == block.acts.count) }
}

/// **A worker's usage line tells him to tell the manager, so its button opens the manager's chat** (fix round 3, item
/// 35): "Open Nova" opened Nova's server page under "Tell Manager what must not wait."
@Test func aWorkersUsageWarningOpensTheManagersChat() {
    let pace = FleetHealth.Warning(kind: "allowance_pace", detail: "77% of its week.", fix: "Tell Manager what must not wait.",
                                   agent: "nova")
    #expect(pace.act(manager: "manager") == .openAgent("manager"))
    #expect(pace.act(manager: "manager").label == "Open Manager")
    #expect(FleetHealth.blocks([pace], manager: "manager").first?.acts == [.openAgent("manager")])
    // The manager's own usage keeps its own button; without a manager's name nothing changes.
    let own = FleetHealth.Warning(kind: "allowance_spent", detail: "All of it.", agent: "manager")
    #expect(own.act(manager: "manager") == .openMachine("manager"))
    #expect(pace.act == .openMachine("nova"))
}

/// **A storage size keeps one decimal** (fix round 3b): "829,83 GB" became "829,8 GB" between two reads of System status.
@Test func aStorageSizeKeepsOneDecimal() {
    let decimal = (0.5).formatted(.number.precision(.fractionLength(1))).dropFirst().first.map(String.init) ?? "."
    #expect(FleetHealth.storageWords(512) == "512 B")
    #expect(FleetHealth.storageWords(830 * 1024) == "830 KB")
    #expect(FleetHealth.storageWords(891_000_000_000) == "829\(decimal)8 GB")
    #expect(FleetHealth.storageWords(890_975_000_000) == "829\(decimal)8 GB")
    #expect(FleetHealth.storageWords(1024 * 1024 * 1024) == "1\(decimal)0 GB")
}

/// **The agents that run an older version are one block with one button** (the owner, 4 November 2026, of eleven blocks
/// with one Update button each: "this should be a table and why woudl we want to update one but not the others? there
/// should be a button to update the fleet, and simplify this!").
@Test func theAgentsThatRunAnOlderVersionAreOneBlockWithOneButton() {
    let blocks = FleetHealth.blocks([
        .init(kind: "machine_behind", detail: "It runs an older version than the hub.", agent: "manager"),
        .init(kind: "backup_old", detail: "The last confirmed backup is 2 days old.", fix: "Save a new copy."),
        .init(kind: "machine_failed", detail: "It still runs the version it had.", agent: "leo"),
        .init(kind: "machine_behind", detail: "It runs an older version than the hub.", agent: "web-lead"),
        .init(kind: "machine_behind", detail: "No agent named.", agent: nil),
        .init(kind: "machine_refused", detail: "box-1 keeps release 2026.11.676, because release 2026.11.677 did not "
              + "start there. It takes the next release that starts there by itself.", agent: "ana"),
    ])
    #expect(blocks.map(\.title) == ["3 agents run an older version", "Your copy is old", "A server is behind",
                                    "A release did not start"])
    // A release that did not start is not an update to press: its agent is not in the table of Update fleet.
    #expect(!FleetHealth.isUpdate("machine_refused"))
    let refused = blocks.first { $0.first.kind == "machine_refused" }
    #expect(refused?.acts == [.tellUs] && refused?.updates.isEmpty == true)
    #expect(refused?.detail.hasPrefix("box-1 keeps release 2026.11.676") == true)
    #expect(blocks[0].updates == ["manager", "leo", "web-lead"])
    #expect(blocks[0].acts == [.updateFleet(["manager", "leo", "web-lead"])])
    #expect(blocks[0].acts.first?.label == "Update fleet")
    // Report a problem and the Settings dot read the names, and the one whose update failed says so.
    #expect(blocks[0].detail == "Manager, Leo (its update failed), Web-Lead.")
    #expect(blocks[0].fixes.isEmpty)
    // Every other block has no agents to update; one agent alone is named in the title.
    #expect(blocks[1].updates.isEmpty && blocks[2].updates.isEmpty)
    #expect(FleetHealth.blocks([.init(kind: "machine_behind", detail: "x", agent: "otto")]).first?.title
        == "Otto runs an older version")
}

/// **The hub's disk says how much is used, of what, and where** (the owner, 4 November 2026: "it is also not clear what
/// Free Space means, and how much we're using, and where it is"); a hub before the load readings sends neither field.
// The owner, 13 November 2026: "Same thing for other long actions where we actually know the progress".
@Test func updateFleetSaysWhichAgentsRequestIsOnItsWay() {
    #expect(FleetHealth.Warning.Act.updatingWords(1, of: 11) == "Updating 1 of 11…")
    #expect(FleetHealth.Warning.Act.updatingWords(11, of: 11) == "Updating 11 of 11…")
    // One agent has no count.
    #expect(FleetHealth.Warning.Act.updatingWords(1, of: 1) == "Updating…")
}

@Test func theHubsDiskComesWithItsSizeAndItsServer() throws {
    let health = try JSONDecoder().decode(FleetHealth.self, from: Data(#"""
        {"db":"g","ok":true,"time":100,"helpers":[],"warnings":[],"hub":{"disk_free_bytes":67544813568,
         "disk_total_bytes":80290492416,"machine":"worker-2","integrity":{}}}
        """#.utf8))
    try health.validate(database: "g")
    #expect(health.hub.disk_total_bytes == 80_290_492_416 && health.hub.machine == "worker-2")
    let decimal = (0.5).formatted(.number.precision(.fractionLength(1))).dropFirst().first.map(String.init) ?? "."
    #expect(LoadWords.used(80_290_492_416 - 67_544_813_568, of: 80_290_492_416) == "11\(decimal)9 of 74\(decimal)8 GB used")
    let negative = try JSONDecoder().decode(FleetHealth.self, from: Data(#"""
        {"db":"g","ok":true,"time":100,"helpers":[],"warnings":[],"hub":{"disk_total_bytes":-1,"integrity":{}}}
        """#.utf8))
    #expect(throws: (any Error).self) { try negative.validate(database: "g") }
}

#if os(macOS)
/// A copy can take hours and no clock ends it, so a hub that holds the request ends only with the owner's cancel: the
/// download throws `CancellationError` at once (it used to wait out the 600 s read limit), and one download runs once.
@Test(.timeLimit(.minutes(1))) func aCopyThatTheHubHoldsEndsWithACancelAndRunsOnce() async throws {
    final class Held: @unchecked Sendable {
        let lock = NSLock()
        var connections: [NWConnection] = []
        var count: Int { lock.withLock { connections.count } }
    }
    let held = Held()
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    let listener = try NWListener(using: parameters)
    let queue = DispatchQueue(label: "silent-hub")
    listener.newConnectionHandler = { connection in
        held.lock.withLock { held.connections.append(connection) }
        connection.start(queue: queue)
    }
    listener.start(queue: queue)
    defer {
        listener.cancel()
        held.lock.withLock { held.connections.forEach { $0.cancel() } }
    }
    while (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
    let port = try #require(listener.port?.rawValue)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("copy-cancel-\(UUID().uuidString)")
    #expect(FileManager.default.createFile(atPath: file.path, contents: nil))
    defer { try? FileManager.default.removeItem(at: file) }
    let download = CopyDownload(file: file)
    let request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/ui/backup")))
    let running = Task { try await download.run(request) }
    while held.count == 0 { try await Task.sleep(for: .milliseconds(10)) }
    running.cancel()
    await #expect(throws: CancellationError.self) { _ = try await running.value }
    await #expect(throws: (any Error).self) { _ = try await download.run(request) }
    #expect(held.count == 1, "a second run of one download sent no second request")
}
#endif
