import CryptoKit
import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **Every copy that this Mac keeps is the hub's own, with no access key, and is confirmed as a whole one** (the owner's
/// answer to Q-R01, 2 December 2026: "Remove owner-access.key from backups completely"). The automatic copy and Save
/// copy put the fleet's root key into each copy that the owner kept, in iCloud Drive by default; now each keeps the hub's bytes
/// as they came and confirms them with `keyed: true`, which the hub's copy warnings count (UI-API.md 1.346). The stand-in
/// hub serves the fixture copy of FleetCoreTests and answers each confirm with its copy.
@Suite(.serialized, .timeLimit(.minutes(10)))
struct CopyKeyTests {
    static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("FleetCoreTests/Fixtures/copy.zip")
    static let fleet = "0f1e2d3c4b5a6978"

    /// One stand-in hub, a store that reads it, and a folder of the test's own for the copies; `body` runs on the main
    /// loop, and the hub and the folder go at its end.
    @MainActor final class Rig {
        let database = "copy-key-\(UUID().uuidString)"
        let hub: LoopbackHub
        let store: FleetStore
        let folder: URL
        let copy: Data
        let digest: String

        init() throws {
            copy = try Data(contentsOf: CopyKeyTests.fixture)
            digest = SHA256.hash(data: copy).map { String(format: "%02x", $0) }.joined()
            let state: [String: Any] = [
                "schema_version": 1, "db": database, "time": Int(Date().timeIntervalSince1970),
                "agents": [["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true]],
                "tasks": [], "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [],
                "reports": [], "ui_features": ["health", "restore"]]
            let reading = try JSONSerialization.data(withJSONObject: state)
            hub = try LoopbackHub(state: reading)
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("copy-key-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            _ = ViewHost.store(try HubState.decode(reading))       // the test's own defaults, emptied
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            AppDefaults.store.set(try folder.bookmarkData(), forKey: "copyFolder")
            hub.answer("POST", "/ui/backups/confirm") { request in
                let asked = (try? JSONSerialization.jsonObject(with: Data(request.body.utf8))) as? [String: Any] ?? [:]
                let answer: [String: Any] = ["ok": true, "backup": ["at": 1_792_500_000, "bytes": asked["bytes"] ?? 0,
                                                                    "sha256": asked["sha256"] ?? ""]]
                return (status: 200, body: (try? JSONSerialization.data(withJSONObject: answer)) ?? Data())
            }
            store = FleetStore()
        }

        func stop() {
            hub.stop()
            try? FileManager.default.removeItem(at: folder)
        }

        /// The confirms that the hub got, as their bodies.
        var confirms: [[String: Any]] {
            hub.requests.filter { $0.method == "POST" && $0.path == "/ui/backups/confirm" }
                .map { (try? JSONSerialization.jsonObject(with: Data($0.body.utf8))) as? [String: Any] ?? [:] }
        }

        /// The hub serves its copy under this name from now on, to a reading that is current.
        func serve(_ name: String) {
            Task { await store.refresh() }          // a copy is taken only from a reading that is current
            ViewHost.turn(10) { self.store.isFresh && self.store.state?.db == self.database && !self.store.refreshing }
            hub.give(copy: copy, fields: ["X-Fleet-DB": database, "X-Fleet-Backup-SHA256": digest,
                                          "Content-Disposition": "attachment; filename=\"\(name)\""])
        }

        /// One automatic copy under this name, at this time.
        func take(_ name: String, at now: Date) {
            serve(name)
            let before = confirms.count
            Task { await store.copies.tick(store: store, now: now) }
            ViewHost.turn(20) { self.confirms.count > before && !self.store.copies.busy }
        }

        /// One Save copy under this name, into the copies' folder (its panel answers with that place).
        func save(_ name: String, with model: FleetCopyModel) {
            serve(name)
            model.place = { _ in self.folder.appendingPathComponent(name) }
            let before = confirms.count
            Task { await model.save(store: store) }
            ViewHost.turn(20) { self.confirms.count > before && !model.busy }
        }
    }

    struct Seen: Sendable, Equatable {
        let keyed: [Bool?]
        let makers: [String?]
        let theHubs: [Bool]
        let keyText: [Bool]
        let failure: String?
        let saved: Bool
    }

    /// **The automatic copy, then Save copy**: each file in the owner's folder is the hub's copy byte for byte, with no member
    /// of the key's name and no OpenSSH private key in it, each confirm says `keyed: true` from the Mac, and neither the
    /// row nor Save copy says a failure. The bugs that it catches: a step that adds the fleet's root key to a copy again,
    /// sealed or not; a copy confirmed with `keyed: false`, so that the hub says for ever that no copy holds the key to
    /// the servers; a row that calls a whole copy a failure.
    @Test func eachCopyIsTheHubsOwnAndConfirmedAsAWholeOne() async throws {
        let names = ["founderizer-\(Self.fleet)-20261202T080000Z.zip", "founderizer-\(Self.fleet)-20261202T090000Z.zip"]
        let (seen, _) = try await ViewHost.onMainLoop(limit: 90) { () -> Seen in
            let rig = try Rig()
            defer { rig.stop() }
            rig.take(names[0], at: Date())
            let model = FleetCopyModel()
            rig.save(names[1], with: model)
            let kept = names.map { (try? Data(contentsOf: rig.folder.appendingPathComponent($0))) ?? Data() }
            return Seen(keyed: rig.confirms.map { $0["keyed"] as? Bool }, makers: rig.confirms.map { $0["maker"] as? String },
                        theHubs: kept.map { $0 == rig.copy },
                        keyText: kept.map { $0.range(of: Data("PRIVATE KEY-----".utf8)) != nil
                            || $0.range(of: Data(OwnerAccess.member.utf8)) != nil },
                        failure: rig.store.copies.schedule.failure ?? model.failure, saved: model.said != nil)
        }
        #expect(seen == Seen(keyed: [true, true], makers: ["mac", "mac"], theHubs: [true, true], keyText: [false, false],
                             failure: nil, saved: true))
    }

    /// **A copy that an older app kept with the key leaves the owner's folder in its turn** (Q-R01): the folder holds such a copy,
    /// the oldest, with the fleet's key in plain text as `owner-access.key`, and the seven copies after it; one automatic
    /// copy more, and the newest seven stay, so it goes. The bug that it catches: retention that still keeps the newest
    /// copy with the key, which keeps a root key of every server in iCloud Drive for as long as the copies run.
    @Test func anOlderCopyWithTheKeyGoesInItsTurn() async throws {
        struct Left: Sendable, Equatable { let made: Int32; let older: Bool; let copies: Int }
        let older = "founderizer-\(Self.fleet)-20261101T080000Z.zip"
        let (left, _) = try await ViewHost.onMainLoop(limit: 90) { () -> Left in
            let rig = try Rig()
            defer { rig.stop() }
            let now = Date()
            let manager = FileManager.default
            for day in 0..<7 {
                let name = "founderizer-\(Self.fleet)-202611\(20 + day)T080000Z.zip"
                try manager.copyItem(at: Self.fixture, to: rig.folder.appendingPathComponent(name))
                try manager.setAttributes([.modificationDate: now.addingTimeInterval(Double(-(day + 1)) * 86_400)],
                                          ofItemAtPath: rig.folder.appendingPathComponent(name).path)
            }
            let withKey = rig.folder.appendingPathComponent(older)
            try manager.copyItem(at: Self.fixture, to: withKey)
            let key = try #require(OwnerAccessKey(seed: Data((0..<32).map { UInt8($0 * 7 + 3) })))
            let python = Process()
            python.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            python.arguments = ["-c", """
                import sys, zipfile
                with zipfile.ZipFile(sys.argv[1], "a") as z:
                    z.writestr(sys.argv[2], sys.argv[3])
                """, withKey.path, OwnerAccess.member, key.privateFile]
            try python.run()
            python.waitUntilExit()
            try manager.setAttributes([.modificationDate: now.addingTimeInterval(-30 * 86_400)], ofItemAtPath: withKey.path)
            rig.take("founderizer-\(Self.fleet)-20261202T080000Z.zip", at: now)
            let names = try manager.contentsOfDirectory(atPath: rig.folder.path).filter { CopyFolder.isACopy(onDisk: $0) }
            return Left(made: python.terminationStatus, older: names.contains(older), copies: names.count)
        }
        #expect(left == Left(made: 0, older: false, copies: 7))
    }

    /// **A Save copy that fails on the Mac's own disk keeps the file that it would replace** (the audit's finding 2, 24
    /// November 2026; on another disk the copy goes as main did, `FleetCopy.putStraight`). He chose the name of a file
    /// of his in a folder on the Mac's own disk, and the panel asked him to replace it. The form check passes; then the
    /// move of the new copy fails (the folder of the copy that arrived is read-only, so the copy cannot leave it): his
    /// file is there with its bytes, the line says that the copy was not saved, the hub hears nothing, and no hidden
    /// file of the save stays in his folder. Then a Save copy that works puts the new copy in its place. The bugs that it
    /// catches: `FleetCopy.put` removing the file before the new copy was there, so a move that failed left no copy at
    /// all (the panel's own line is read by `theSavePanelRemovesNoFile`); a hidden file of the save left beside his
    /// copies; a replace that does not happen.
    @Test func aSaveCopyThatFailsKeepsTheFileItWouldReplace() async throws {
        struct Saw: Sendable, Equatable {
            let oldStays: Bool
            let notSaved: Bool
            let confirmsAfterFailure: Int
            let replaced: Bool
            let names: [String]
        }
        let name = "founderizer-\(Self.fleet)-20261126T080000Z.zip"
        let (saw, _) = try await ViewHost.onMainLoop(limit: 90) { () -> Saw in
            let rig = try Rig()
            defer { rig.stop() }
            let kept = rig.folder.appendingPathComponent(name)
            let old = Data("his own copy".utf8)
            try old.write(to: kept)
            rig.serve(name)
            let model = FleetCopyModel()
            var arrived: URL?
            model.place = { copy in
                arrived = copy.file.deletingLastPathComponent()
                try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: arrived!.path)
                return kept
            }
            Task { await model.save(store: rig.store) }
            ViewHost.turn(20) { model.failure != nil && !model.busy }
            if let arrived {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: arrived.path)
                try? FileManager.default.removeItem(at: arrived)
            }
            let oldStays = (try? Data(contentsOf: kept)) == old
            let notSaved = model.failure?.hasPrefix("The copy could not be saved: ") == true && model.said == nil
            let confirms = rig.confirms.count
            rig.save(name, with: FleetCopyModel())
            return Saw(oldStays: oldStays, notSaved: notSaved, confirmsAfterFailure: confirms,
                       replaced: (try? Data(contentsOf: kept)) == rig.copy,
                       names: try FileManager.default.contentsOfDirectory(atPath: rig.folder.path).sorted())
        }
        #expect(saw == Saw(oldStays: true, notSaved: true, confirmsAfterFailure: 0, replaced: true, names: [name]))
    }

    /// **Save copy's panel removes no file of his** (the audit's finding 2, 24 November 2026; the reader A's N1 of 3
    /// December 2026). No test can show the save panel, so this reads its code: `FleetCopyModel.panel` gives back the
    /// name that the owner chose and removes nothing, since `FleetCopy.put` replaces that file, on the Mac's own disk
    /// only once the copy is whole. The bug that it catches: the removal that the panel had until then put back, so a
    /// Save that fails leaves no copy at all.
    @Test func theSavePanelRemovesNoFile() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Founderizer/HealthView.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        let start = try #require(text.range(of: "static func panel(_ copy: FleetCopy) -> URL? {"))
        let end = try #require(text.range(of: "\n    }\n", range: start.upperBound..<text.endIndex))
        let body = text[start.upperBound..<end.lowerBound]
        #expect(body.contains("runModal()"))
        #expect(!["removeItem", "unlink", "trashItem", "replaceItem", "moveItem"].contains { body.contains($0) })
    }

    /// **The automatic copy never removes or replaces a file of his** (the validator's M1 of 26 November 2026). A hub
    /// chooses the name of the copy that it serves; here it names its copy as a file of his in the copies' folder. That
    /// file stays with its bytes, nothing else is kept, the hub hears nothing, and the row says that the copy was not
    /// saved. The bug that it catches: the automatic copy removed a file of the copy's name first, so a hub that was
    /// broken into could replace or delete a file of his there, and a move that failed left no file of that name at
    /// all.
    @Test func anAutomaticCopyNeverReplacesAFileOfHis() async throws {
        struct Saw: Sendable, Equatable {
            let stays: Bool
            let confirms: Int
            let failure: String?
            let names: [String]
        }
        let name = "founderizer-\(Self.fleet)-20261126T080000Z.zip"
        let (saw, _) = try await ViewHost.onMainLoop(limit: 90) { () -> Saw in
            let rig = try Rig()
            defer { rig.stop() }
            let his = rig.folder.appendingPathComponent(name)
            let bytes = Data("his own copy".utf8)
            try bytes.write(to: his)
            rig.serve(name)
            Task { await rig.store.copies.tick(store: rig.store, now: Date()) }
            ViewHost.turn(20) { rig.store.copies.schedule.failure != nil && !rig.store.copies.busy }
            return Saw(stays: (try? Data(contentsOf: his)) == bytes, confirms: rig.confirms.count,
                       failure: rig.store.copies.schedule.failure,
                       names: try FileManager.default.contentsOfDirectory(atPath: rig.folder.path).sorted())
        }
        #expect(saw == Saw(stays: true, confirms: 0,
                           failure: FleetCopyError.cannotKeep(String(cString: strerror(EEXIST))).errorDescription,
                           names: [name]))
    }

    @MainActor final class Done { var value = false }

    /// **The writes into the copies' folder take turns** (the Door area's read of 28 November 2026): Save copy's put,
    /// the automatic copy's put, and retention's list of the folder and its removals each run whole in one lock of the
    /// app (`FleetCopy.inFolderLock`), which the test holds here until the one that it starts waits for it
    /// (`FleetCopy.waitingForTheFolder`, no clock). While it is held, a Save into the name of the oldest copy, past the
    /// newest seven, writes nothing, retention removes nothing, and the automatic copy writes nothing; each does its
    /// work after it, and the Save's copy stays through the automatic copy's retention. The bugs that it catches: a put
    /// or a retention outside the lock, where retention lists the folder, a Save puts its copy over an old name, and
    /// retention removes that name at once while the Save's line says "Saved to".
    @Test func theWritesOfTheCopiesFolderTakeTurns() async throws {
        struct Saw: Sendable, Equatable {
            let saveWaited: Bool
            let saved: Bool
            let pruneWaited: Bool
            let pruned: Bool
            let automaticWaited: Bool
            let automaticKept: Bool
            let saveStays: Bool
        }
        let old = (0..<8).map { "founderizer-\(Self.fleet)-202611\(10 + $0)T080000Z.zip" }
        let later = "founderizer-\(Self.fleet)-20261202T090000Z.zip"
        let (saw, _) = try await ViewHost.onMainLoop(limit: 150) { () -> Saw in
            let rig = try Rig()
            defer { rig.stop() }
            let manager = FileManager.default
            let now = Date(), older = Data("an older copy".utf8)
            func olderCopies(in folder: URL) throws {
                for (day, name) in old.enumerated() {
                    let at = folder.appendingPathComponent(name)
                    try older.write(to: at)
                    try manager.setAttributes([.modificationDate: now.addingTimeInterval(Double(day - 10) * 86_400)],
                                              ofItemAtPath: at.path)
                }
            }
            // The test holds the lock, starts one writer, and lets the lock go once that writer waits for it; true when
            // the folder was as it was while the writer waited.
            @MainActor func held(_ start: () -> Void, unchanged: () -> Bool) -> Bool {
                let taken = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
                Task.detached { _ = try? await FleetCopy.inFolderLock { taken.signal(); release.wait() } }
                taken.wait()
                start()
                let waited = ViewHost.turn(20) { FleetCopy.waitingForTheFolder == 1 } && unchanged()
                release.signal()
                return waited
            }
            try olderCopies(in: rig.folder)
            let oldest = rig.folder.appendingPathComponent(old[0])
            // A Save into the oldest copy's name.
            rig.serve(old[0])
            let model = FleetCopyModel()
            model.place = { _ in oldest }
            let saveWaited = held({ Task { await model.save(store: rig.store) } },
                                  unchanged: { (try? Data(contentsOf: oldest)) == older })
            ViewHost.turn(20) { (model.said != nil || model.failure != nil) && !model.busy }
            let saved = model.said?.hasPrefix("Saved to") == true && (try? Data(contentsOf: oldest)) == rig.copy
            // Retention, in a folder of its own.
            let folder = rig.folder.appendingPathComponent("retention", isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            try olderCopies(in: folder)
            let done = Done()
            let pruneWaited = held({
                Task {
                    _ = await FleetCopyKeeper.pruned(in: folder, fleet: Self.fleet)
                    done.value = true
                }
            }, unchanged: { old.allSatisfy { manager.fileExists(atPath: folder.appendingPathComponent($0).path) } })
            ViewHost.turn(20) { done.value }
            let pruned = !manager.fileExists(atPath: folder.appendingPathComponent(old[0]).path)
                && old.dropFirst().allSatisfy { manager.fileExists(atPath: folder.appendingPathComponent($0).path) }
            // The automatic copy, under a new name.
            rig.serve(later)
            let before = rig.confirms.count
            let fresh = rig.folder.appendingPathComponent(later)
            let automaticWaited = held({ Task { await rig.store.copies.tick(store: rig.store, now: Date()) } },
                                       unchanged: { !manager.fileExists(atPath: fresh.path) })
            ViewHost.turn(20) { rig.confirms.count > before && !rig.store.copies.busy }
            return Saw(saveWaited: saveWaited, saved: saved, pruneWaited: pruneWaited, pruned: pruned,
                       automaticWaited: automaticWaited,
                       automaticKept: (try? Data(contentsOf: fresh)) == rig.copy,
                       saveStays: (try? Data(contentsOf: oldest)) == rig.copy)
        }
        #expect(saw == Saw(saveWaited: true, saved: true, pruneWaited: true, pruned: true, automaticWaited: true,
                           automaticKept: true, saveStays: true))
    }

    /// **Retention counts no empty file and no folder as a copy** (the audit's finding 2, 24 November 2026). An owner
    /// command made the name of its copy new and then failed to rename the copy onto it, which left an empty file with
    /// a copy's name. Here his folder has ten copies of the fleet, such an empty file newer than all of them, and a
    /// folder with a copy's name older than all of them; then one automatic copy. The newest seven copies stay (the new
    /// one and six of the ten), the empty file and the folder stay untouched, and the Where row counts seven copies.
    /// The bugs that it catches: retention counted the empty file as one of the seven, so a day of his copies went;
    /// retention removed a folder of a copy's name with all that it holds.
    @Test func retentionCountsNoEmptyFileAndNoFolderAsACopy() async throws {
        struct Saw: Sendable, Equatable {
            let names: [String]
            let counted: Int?
            let inside: Bool
        }
        let older = (0...9).map { "founderizer-\(Self.fleet)-202611\(10 + $0)T080000Z.zip" }
        let empty = "founderizer-\(Self.fleet)-20261125T080000Z.zip"
        let folderName = "founderizer-\(Self.fleet)-20261101T080000Z.zip"
        let new = "founderizer-\(Self.fleet)-20261126T080000Z.zip"
        let (saw, _) = try await ViewHost.onMainLoop(limit: 90) { () -> Saw in
            let rig = try Rig()
            defer { rig.stop() }
            let manager = FileManager.default
            let now = Date()
            for (day, name) in older.enumerated() {
                let file = rig.folder.appendingPathComponent(name)
                try rig.copy.write(to: file)
                try manager.setAttributes([.modificationDate: now.addingTimeInterval(Double(day - 13) * 86_400)],
                                          ofItemAtPath: file.path)
            }
            let blank = rig.folder.appendingPathComponent(empty)
            try Data().write(to: blank)
            try manager.setAttributes([.modificationDate: now.addingTimeInterval(-3_600)], ofItemAtPath: blank.path)
            let folder = rig.folder.appendingPathComponent(folderName, isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("his note".utf8).write(to: folder.appendingPathComponent("note.txt"))
            try manager.setAttributes([.modificationDate: now.addingTimeInterval(-40 * 86_400)],
                                      ofItemAtPath: folder.path)
            rig.take(new, at: now)
            return Saw(names: try manager.contentsOfDirectory(atPath: rig.folder.path).sorted(),
                       counted: rig.store.copies.kept?.count,
                       inside: manager.fileExists(atPath: folder.appendingPathComponent("note.txt").path))
        }
        #expect(saw == Saw(names: (Array(older.suffix(6)) + [empty, folderName, new]).sorted(), counted: 7,
                           inside: true))
    }
}
