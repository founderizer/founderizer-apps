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
}
