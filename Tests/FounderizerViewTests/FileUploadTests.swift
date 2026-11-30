import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **A file's upload on the Mac, with minutes for each file on a slow link** (`MessageAttachment.fileWhole`; the
/// readers of the file sessions, 26 November 2026): the X stops it, several picked files show at once and go up in
/// turn, a file that a quit cut off goes up at the next start, and a new hub or database stops an upload of the old
/// one. The hub of each check holds the uploads (`LoopbackHub.holdUploads`), as a slow link does. Synthetic data only.
/// Its limit is a view suite's 10 minutes (`ViewHost.onMainLoop`): the clock runs while a test waits for its turn.
@Suite(.serialized, .timeLimit(.minutes(10))) struct FileUploadTests {
    private static let now = Int(Date().timeIntervalSince1970)
    @MainActor private static var box: String { FleetStore.stageKey(agent: "atlas") }

    private static func reading(db: String = "files-\(UUID().uuidString)") throws -> Data {
        let agents: [[String: Any]] = [
            ["name": "manager", "role": "manager", "title": "Fleet Manager", "runtime": "claude", "can": [], "placed": true],
            ["name": "atlas", "role": "worker", "title": "Marketing", "runtime": "claude", "can": [], "placed": true]]
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": db, "time": now, "agents": agents, "tasks": [],
            "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [],
            "reports": [], "ui_features": ["direct_chat", "attachments"]] as [String: Any])
    }

    /// The hub's answer to an upload: the file that the request carried, under `id`, taken at `created` (the read's
    /// time by default).
    private static func described(_ request: LoopbackHub.Request, id: Int, created: Double? = nil) -> (status: Int, body: Data) {
        let bytes = Data(request.body.utf8)
        let file: [String: Any] = ["id": id, "name": "note.txt", "mime": "text/plain", "size": bytes.count,
                                   "sha256": MessageAttachment.digest(bytes), "created": created ?? Double(now)]
        return (status: 200, body: (try? JSONSerialization.data(withJSONObject: file)) ?? Data())
    }

    /// A store of the app on this hub, with the files that an earlier launch kept, once it can write.
    @MainActor private static func store(on hub: LoopbackHub, _ state: Data,
                                         kept: [(file: FleetStore.StagedFile, bytes: Data)] = []) throws -> FleetStore {
        _ = ViewHost.store(try HubState.decode(state))         // the test's own defaults and folder
        AppDefaults.store.set(hub.address, forKey: "hubAddress")
        if !kept.isEmpty {
            let place = AppFolders.support.appendingPathComponent("Founderizer/staged")
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            for (file, bytes) in kept {
                try bytes.write(to: place.appendingPathComponent(file.requestID.uuidString.lowercased()))
            }
            AppDefaults.store.set(try JSONEncoder().encode([box: kept.map(\.file)]), forKey: "stagedFiles")
        }
        let store = FleetStore()
        Task { await store.refresh() }
        ViewHost.turn(10) { store.canWrite }
        store.destination = .agent("atlas")
        return store
    }

    /// The uploads that reached the hub, whole.
    private static func uploads(_ hub: LoopbackHub) -> Int {
        hub.requests.filter { $0.method == "POST" && $0.path == "/ui/attachments" }.count
    }

    /// **The X of a file that goes up takes it out at once, and its upload stops** (`FleetStore.removeStaged`). The
    /// bug that this stops: the X did nothing while the file went, which is minutes on a slow link now.
    @Test func theXOfAFileThatGoesUpTakesItOutAndStopsItsUpload() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (went: Bool, left: Bool, stopped: Bool, marked: Bool) in
            let state = try Self.reading()
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            hub.holdUploads()
            hub.answer("POST", "/ui/attachments") { Self.described($0, id: 42) }
            let store = try Self.store(on: hub, state)
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            Task { await store.stage(Data("A note of the check.\n".utf8), name: "note.txt", mime: "text/plain", for: Self.box) }
            let went = ViewHost.turn(10) { Self.uploads(hub) == 1 && !store.uploading.isEmpty }
            guard let file = store.stagedFiles(for: Self.box).first else {
                throw ViewHost.Missing(description: "the file is not in the box")
            }
            store.removeStaged(file, for: Self.box)
            let left = store.stagedFiles(for: Self.box).isEmpty
            let stopped = ViewHost.turn(2) { hub.cut("POST", "/ui/attachments") == 1 }
            ViewHost.turn(0.3)
            return (went, left, stopped, store.fileErrors[Self.box] != nil || !store.stagedFiles(for: Self.box).isEmpty)
        }
        #expect(seen.went, "the file did not go up\n\(screen)")
        #expect(seen.left, "the X did nothing while the file went up")
        #expect(seen.stopped, "the upload went on after the X")
        #expect(!seen.marked, "a file that he took out was marked")
    }

    /// **Files that he picks at once all show at once, and go up one after the other** (`FleetStore.stage` with
    /// `sending: false`, then `sendStaged`). The bug that this stops: each file waited for the upload before it, so the
    /// second and the third showed late, and a quit meanwhile lost them.
    @Test func pickedFilesShowAtOnceAndGoUpInTurn() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (shown: Int, together: Bool, ready: Bool) in
            let state = try Self.reading()
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            hub.holdUploads()
            hub.answer("POST", "/ui/attachments") { Self.described($0, id: 42) }
            let store = try Self.store(on: hub, state)
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("picked-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let picked = try ["one", "two", "three"].map { name -> URL in
                let url = folder.appendingPathComponent("\(name).txt")
                try Data("The \(name) note of the check.\n".utf8).write(to: url)
                return url
            }
            Task {
                for url in picked { await store.stage(contentsOf: url, for: Self.box, sending: false) }
                await store.sendStaged(in: Self.box)
            }
            ViewHost.turn(10) { Self.uploads(hub) == 1 }
            let shown = store.stagedFiles(for: Self.box).count
            var together = false
            for went in 1...3 {
                ViewHost.turn(10) { Self.uploads(hub) == went }
                if store.uploading.count > 1 { together = true }
                hub.letOneGo("POST", "/ui/attachments")
            }
            return (shown, together, ViewHost.turn(10) { store.readyFiles(for: Self.box).count == 3 })
        }
        #expect(seen.shown == 3, "a picked file showed only after the one before it was up\n\(screen)")
        #expect(!seen.together, "two files went up at once")
        #expect(seen.ready, "the three files did not all go up")
    }

    /// **A file that a quit cut off in the middle of its upload goes up at the next start**
    /// (`FleetStore.resumeStaged`). The bug that this stops: the start gave it back with no mark and no Retry, and it
    /// never went.
    @Test func aFileThatAQuitCutOffGoesUpAtTheStart() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> Bool in
            let state = try Self.reading()
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            hub.answer("POST", "/ui/attachments") { Self.described($0, id: 43) }
            let bytes = Data("A note that a quit cut off.\n".utf8)
            let waiting = FleetStore.StagedFile(requestID: UUID(), name: "note.txt", mime: "text/plain", size: bytes.count)
            let store = try Self.store(on: hub, state, kept: [(waiting, bytes)])
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            return ViewHost.turn(10) { store.readyFiles(for: Self.box) == [43] }
        }
        #expect(seen, "a file that a quit cut off did not go up at the start\n\(screen)")
    }

    /// The place of a staged file's bytes on this Mac.
    @MainActor private static func bytes(of id: UUID) -> URL {
        AppFolders.support.appendingPathComponent("Founderizer/staged/\(id.uuidString.lowercased())")
    }

    /// **A new database of the hub stops an upload of the old one, and the file goes with its database**
    /// (`FleetStore.forgetFilesOfAnotherFleet`). The bugs that this stops: the old upload went on for minutes, and its
    /// number named a file of a database that this Mac no longer reads; the file went up to the new database with no
    /// Send; or it stayed hidden in the box for good, with its bytes on this Mac.
    @Test func aNewDatabaseStopsAnUploadOfTheOldOne() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (stopped: Bool, alone: Bool, gone: Bool) in
            let state = try Self.reading()
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            hub.holdUploads()
            hub.answer("POST", "/ui/attachments") { Self.described($0, id: 44) }
            let store = try Self.store(on: hub, state)
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            Task { await store.stage(Data("A note of the old database.\n".utf8), name: "note.txt", mime: "text/plain",
                                     for: Self.box) }
            ViewHost.turn(10) { Self.uploads(hub) == 1 }
            guard let file = store.stagedFiles(for: Self.box).first else {
                throw ViewHost.Missing(description: "the file is not in the box")
            }
            hub.give(try Self.reading(db: "files-new-\(UUID().uuidString)"))
            Task { await store.refresh() }
            let stopped = ViewHost.turn(5) { hub.cut("POST", "/ui/attachments") == 1 }
            ViewHost.turn(1.5)
            let gone = store.stagedFiles(for: Self.box).isEmpty
                && !FileManager.default.fileExists(atPath: Self.bytes(of: file.requestID).path)
            return (stopped, Self.uploads(hub) == 1, gone)
        }
        #expect(seen.stopped, "the upload to the old database went on\n\(screen)")
        #expect(seen.alone, "a file of the old database went up to the new one")
        #expect(seen.gone, "a file of the old database stayed, or its bytes did")
    }

    /// **A file picked on one hub never goes to another** (`FleetStore.StagedFile.fleet`; the readers of 26 November
    /// 2026). The bug that this stops: the box kept its files when he connected to another hub, and the new hub's first
    /// reading sent them up there, to another fleet's server, with no Send. The file stays kept for its own hub.
    @Test func aFilePickedOnOneHubNeverGoesToAnother() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (cut: Bool, none: Bool, hidden: Bool, kept: Bool) in
            let first = try Self.reading(), second = try Self.reading()
            let hubA = try LoopbackHub(state: first), hubB = try LoopbackHub(state: second)
            defer { hubA.stop(); hubB.stop() }
            hubA.holdUploads()
            hubA.answer("POST", "/ui/attachments") { Self.described($0, id: 45) }
            hubB.answer("POST", "/ui/attachments") { Self.described($0, id: 46) }
            let store = try Self.store(on: hubA, first)
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            Task { await store.stage(Data("A note for the first hub.\n".utf8), name: "note.txt", mime: "text/plain",
                                     for: Self.box) }
            ViewHost.turn(10) { Self.uploads(hubA) == 1 }
            guard let file = store.stagedFiles(for: Self.box).first else {
                throw ViewHost.Missing(description: "the file is not in the box")
            }
            store.addressText = hubB.address
            Task { await store.connect() }
            let cut = ViewHost.turn(10) { hubA.cut("POST", "/ui/attachments") == 1 }
            ViewHost.turn(10) { store.hub.absoluteString.hasPrefix(hubB.address) && store.canWrite }
            ViewHost.turn(1.5)
            return (cut, Self.uploads(hubB) == 0, store.stagedFiles(for: Self.box).isEmpty,
                    FileManager.default.fileExists(atPath: Self.bytes(of: file.requestID).path))
        }
        #expect(seen.cut, "the upload to the first hub went on\n\(screen)")
        #expect(seen.none, "a file picked on the first hub went up to the second")
        #expect(seen.hidden, "the second hub's box shows the first hub's file")
        #expect(seen.kept, "the first hub's file was not kept for it")
    }

    /// **A new database while a file goes up again before a send sends nothing** (`FleetStore.freshFiles`; the readers
    /// of 26 November 2026). The bug that this stops: his words, read before the file went up again, answered the new
    /// database with no file: the words of an old item 7 to the new item 7, or of a chat to the new fleet's agent.
    @Test func aNewDatabaseDuringAReuploadSendsNothing() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (again: Bool, stopped: Bool, none: Bool) in
            let state = try Self.reading()
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            hub.answer("POST", "/ui/attachments") { Self.described($0, id: 47, created: Double(Self.now - 3 * 3600)) }
            let store = try Self.store(on: hub, state)
            defer { try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer")) }
            Task { await store.stage(Data("A plan of the check.\n".utf8), name: "note.txt", mime: "text/plain",
                                     for: Self.box) }
            ViewHost.turn(10) { store.readyFiles(for: Self.box) == [47] }
            hub.holdUploads()
            Task { await store.send(words: "Ship it on Monday.") }
            let again = ViewHost.turn(10) { Self.uploads(hub) == 2 }
            hub.give(try Self.reading(db: "files-new-\(UUID().uuidString)"))
            Task { await store.refresh() }
            let stopped = ViewHost.turn(5) { hub.cut("POST", "/ui/attachments") == 1 }
            ViewHost.turn(1.5)
            return (again, stopped, !hub.requests.contains { $0.method == "POST" && $0.path == "/ui/messages" })
        }
        #expect(seen.again, "the file that went up three hours ago did not go up again\n\(screen)")
        #expect(seen.stopped, "the upload to the old database went on")
        #expect(seen.none, "the old database's words went to the new one")
    }
}
