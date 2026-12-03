import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

// The readings kept between launches, and the blocks of older tasks and rows that a read of the state leaves out.
extension FleetStore {
    /// A read of the blocks of older tasks or of older rows runs now (`readOlder`, `readOlderRows`): a test waits for
    /// its end.
    var readsOlderBlocks: Bool { olderRead != nil || olderRowsRead != nil }
    /// A read of this launch failed: the reading kept from the last launch under that page reading's name goes with it,
    /// the health (`servers.health`) or the releases (`releases`).
    func keptReadingFailed(_ name: String) {
        switch name {
        case "servers.health": keptHealth.readFailed()
        case "releases": keptReleases.readFailed()
        default: break
        }
    }
    /// The hub addresses that have answered this Mac, kept between launches.
    static var answeredHubs: [String] {
        get { AppDefaults.store.stringArray(forKey: "hubsAnswered") ?? [] }
        set { AppDefaults.store.set(newValue, forKey: "hubsAnswered") }
    }

    /// The file of the last reading of this hub address: one for each address, so a reading of another hub is never
    /// drawn. The hub generation is inside it. The readings kept with it stand beside it, one file for each kind.
    var lastReadingFile: URL { keptFile("state") }

    func keptFile(_ kind: String) -> URL {
        let address = [hub.host ?? "hub", hub.port.map(String.init)].compactMap { $0 }.joined(separator: "-")
            .replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        return readingsFolder.appendingPathComponent("\(kind)-\(address).json")
    }

    /// **The last reading of the fleet stays on this Mac** (T-07), so the next launch draws the window as he left it
    /// in its first frame, and the hub's answer replaces it: at most once a minute, and when the app quits.
    func keepReading(_ data: Data) {
        unwrittenReading = (data, lastReadingFile)
        if let written = readingWritten, Date().timeIntervalSince(written) < 60 { return }
        writeReading(now: false)
    }

    /// **A reading that the next launch draws in its first frame stays on this Mac with the fleet's**, written when the
    /// fleet's is: the health (`health`, the Settings dot; the polish of 30 October 2026: it came 0.2–0.3 s after the
    /// window), the releases (`releases`, the sidebar's Update row; the second review of the same day: it came after
    /// the launch's first reads, and moved the line and Settings under it), and the build of this app that waits
    /// (`app-update`, the same row for this Mac; review B, round 3).
    func keepForNextLaunch(_ value: some Encodable, as kind: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        unwrittenKept[kind] = (data, keptFile(kind))
    }

    /// Writes the newest reading, and the readings kept with it: away from the window's work while the app runs, at once
    /// when it quits.
    func writeReading(now: Bool) {
        let window = unwrittenReading, other = Array(unwrittenKept.values), folder = readingsFolder
        if window != nil || !other.isEmpty {
            unwrittenReading = nil; unwrittenKept = [:]; readingWritten = Date()
            readingWrites.async {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                         attributes: [.posixPermissions: 0o700])
                if let window, let bytes = KeptWindow.stored(window.data) {
                    try? bytes.write(to: window.file, options: .atomic)
                }
                for (data, file) in other { try? data.write(to: file, options: .atomic) }
            }
        }
        if now { readingWrites.sync {} }
    }

    // MARK: The blocks of older tasks

    /// **Reads the blocks of older tasks that this Mac does not hold as the hub has them now**, one read at a time,
    /// away from the reads of the state: the list first, then each block whose mark differs, the newest first. It
    /// runs after a read of the state whose mark is not the one that the held blocks are current at: at the first
    /// read of a launch, when a task ended below the window, and when the window moved up a block.
    func readOlder() {
        guard olderRead == nil, let window = lastWindow else { return }
        if window.seq != nil, let cache = cursorCache.current, cache.hub == hub {
            guard let head = window.older_tasks, indexedHeads["tasks"] != head.mark else { return }
            olderReads += 1
            let number = olderReads
            olderRead = Task { [weak self] in
                await self?.indexBlocks("tasks", hub: cache.hub, db: window.db, mark: head.mark, model: cache.store)
                if self?.olderReads == number { self?.olderRead = nil }
            }
            return
        }
        guard older.isBehind(window) else { return }
        let hub = hub, database = window.db
        olderReads += 1
        let number = olderReads
        olderRead = Task { [weak self] in
            await self?.readOlderBlocks(number, hub: hub, database: database)
            if self?.olderReads == number { self?.olderRead = nil }
        }
    }

    /// **A block whose answer cannot be read does not stop the others** (`OlderTasks.blockFailed`): it is counted
    /// (`OlderTasks.fail`), written to the log, and asked for again at the next reads, three times in all at its
    /// mark; then the read rests while the state's mark stands, with one more try at each new mark, and the pages
    /// keep what they showed of its tasks. Every other failure ends this read (the hub did not answer, the
    /// generation moved, the window came down over the block), and the next read of the state starts it again.
    ///
    /// The blocks come to the pages as a reading does: when a scroll rests (`readingsRest`), about once a second
    /// while many blocks come, and at the end.
    func readOlderBlocks(_ number: Int, hub: URL, database: String) async {
        func mine() -> Bool { number == olderReads && hub == self.hub && lastWindow?.db == database }
        do {
            let list = try await client.olderList(at: hub, database: database)
            guard mine() else { return }
            for entry in older.wanted(list) {
                do {
                    let (block, data) = try await client.olderBlock(at: hub, database: database, from: entry.from)
                    guard mine() else { return }
                    older.take(block)
                    blocksTaken += 1
                    keepBlock(data, from: entry.from, hub: hub)
                } catch where OlderTasks.blockFailed(error) {
                    guard mine() else { return }
                    older.fail(entry)
                    // The kind of the fault and no word of the hub's answer: the log can go into a report.
                    let fault = if case HubError.refusal(let refusal) = error { "status \(refusal.status)" } else { "an answer that this app cannot read" }
                    Self.olderLog.error("the block of older tasks from \(entry.from, privacy: .public) could not be read: \(fault, privacy: .public)")
                }
                if ContinuousClock.now - olderShown > .seconds(1) {
                    await readingsRest()
                    guard mine() else { return }
                    showOlder()
                }
            }
            if !older.finish(list).isEmpty { blocksTaken += 1 }
            tidyBlocks(keeping: Set(list.blocks.map(\.from)), hub: hub)
        } catch {
            // Nothing to say: the pages keep what they show, and the next read of the state asks again.
        }
        await readingsRest()
        if mine() { showOlder() }
    }

    /// Historical blocks of a cursor-enabled hub go straight to SQLite. Decode and verify at most
    /// one block at a time. On upgrade try the matching block from the old JSON cache first.
    func indexBlocks(_ name: String, hub address: URL, db: String, mark: String, model: ClientStateDB) async {
        let list = OlderRowsList(rawValue: name)
        func mine() -> Bool {
            !Task.isCancelled && address == hub && db == lastWindow?.db && cursorCache.store === model &&
                mark == (list.flatMap { lastWindow?.older_rows?[$0]?.mark } ?? lastWindow?.older_tasks?.mark)
        }
        guard mine() else { return }
        do {
            // the logins that masked the held snapshot: a block asked for under others is not stored (`putBlock`)
            let mask = try model.mask()
            let wanted: [(Int, String)]
            if let list {
                let index = try await client.olderRows(at: address, database: db, list: list)
                guard index.mark == mark else { return }
                wanted = index.blocks.map { ($0.from, $0.mark) }
            } else {
                let index = try await client.olderList(at: address, database: db)
                guard index.mark == mark else { return }
                wanted = index.blocks.map { ($0.from, $0.mark) }
            }
            let held = try model.blockMarks(list: name)
            for (from, revision) in wanted.reversed() where held[from] != revision {
                guard mine() else { return }
                let file = list.map { rowBlockFile($0, from, hub: address) } ?? blockFile(from, hub: address)
                var data: Data?
                if let bytes = KeptFile.bytes(of: file, atMost: KeptFile.largestRecord) {
                    if let list, let block = try? OlderRowsBlock.decode(bytes), block.db == db,
                       block.from == from, block.kind == list, block.mark == revision { data = bytes }
                    if list == nil, let block = try? OlderBlock.decode(bytes), block.db == db,
                       block.from == from, block.mark == revision { data = bytes }
                }
                let verified: Data
                if let data { verified = data }
                else if let list { verified = try await client.olderRowsBlock(at: address, database: db, list: list, from: from).data }
                else { verified = try await client.olderBlock(at: address, database: db, from: from).data }
                guard mine() else { return }
                try model.putBlock(verified, db: db, list: name, from: from, mark: revision, mask: mask)
            }
            guard mine() else { return }
            try model.removeBlocks(db: db, list: name, blocks: Set(held.keys).subtracting(wanted.map { $0.0 }))
            try model.indexed(db: db, list: name, mark: mark)
            indexedHeads[name] = mark
            if let window = lastWindow, let version = try readVersion(window) {
                older = OlderTasks(); olderRows = OlderRows()
                state = window.withHistory(version, previous: nil, changed: nil)
                chatTimeline = ChatTimeline(database: model)
                markRepliesSeen()
                settleCache()
            }
        } catch {
            if mine(), name == "reports" { rowsReadFailed = db }
        } // The next state poll retries an incomplete block index.
    }

    /// The log of the cache, cut after a snapshot whose commit met a reading's read (`ClientStateDB.settle`), off the
    /// main thread: no copy of a replaced row stays in it.
    func settleCache() {
        guard let store = cursorCache.store else { return }
        Task.detached(priority: .utility) { store.settle() }
    }

    func readVersion(_ window: HubState) throws -> ClientStateDB.Version? {
        guard let seq = window.seq, let model = indexedCache(for: window) else { return nil }
        return try model.version(.init(db: window.db, seq: seq))
    }

    /// The pages draw the newest window read with the blocks as they are now.
    ///
    /// **A read of the blocks that changed none of them draws nothing again**: every launch that kept its blocks reads
    /// the hub's lists once to learn that they are the hub's own (`OlderTasks.isBehind`), and that join gave the rows
    /// that the pages drew already. A new state draws every page that reads it again, the chat with its 60 rows
    /// before all (two of them in the launch's first 1.4 s, 26 November 2026). The state is the join of the same
    /// window (each state is one, `readState`) and of the same blocks (no block came since, `blocksTaken`), so the
    /// same rows in the same order are the same rows: what the join can still change is a row that left (a block that
    /// the list no longer names, a row that waited for its block), and that changes the rows.
    func showOlder() {
        olderShown = .now
        guard let window = lastWindow, let shown = state, shown.db == window.db else { return }
        if window.seq != nil, blocksDrawn == blocksTaken, indexedCache(for: window) != nil {
            updateTimeline(shown, window: window)
            markRepliesSeen()
            return
        }
        let fresh = joined(window, shown: shown)
        guard blocksTaken != blocksDrawn || !Self.sameRows(fresh, shown) else {
            markRepliesSeen()               // the reports' blocks may be the hub's own now
            return
        }
        state = fresh
        // The chats draw from the timeline, and a new generation's marks of seen replies wait for every report
        // (`markRepliesSeen`): both follow the blocks as they come, and not only the next read of the state.
        updateTimeline(fresh, window: window)
        markRepliesSeen()
    }

    func updateTimeline(_ fresh: HubState, window: HubState) {
        if let cache = indexedCache(for: window) {
            chatTimeline = ChatTimeline(database: cache)
        } else {
            var timeline = chatTimeline
            if timeline.update(messages: fresh.messages, reports: fresh.reports) { chatTimeline = timeline }
        }
    }

    /// The same rows, by id and in their order, in each list that a join of the blocks makes (`showOlder`).
    static func sameRows(_ one: HubState, _ other: HubState) -> Bool {
        func same<Row: Identifiable>(_ a: [Row]?, _ b: [Row]?) -> Bool {
            (a ?? []).lazy.map(\.id).elementsEqual((b ?? []).lazy.map(\.id))
        }
        return same(one.tasks, other.tasks) && same(one.notes, other.notes) && same(one.permissions, other.permissions)
            && same(one.holds, other.holds) && same(one.outcomes, other.outcomes) && same(one.steers, other.steers)
            && same(one.needs, other.needs) && same(one.reports, other.reports) && same(one.messages, other.messages)
            && (one.holds == nil) == (other.holds == nil) && (one.outcomes == nil) == (other.outcomes == nil)
            && (one.steers == nil) == (other.steers == nil)
    }

    /// The reading that the pages draw for a window read: joined with the blocks of older tasks, and then with the
    /// blocks of older items, reports and messages, which touch none of the tasks' lists.
    func joined(_ window: HubState, shown: HubState?) -> HubState {
        olderRows.join(older.join(window, shown: shown), shown: shown)
    }

    /// Another hub, or no fleet: no block of the hub of before is joined to a reading again, and a read of its
    /// blocks that is on its way takes none. Its files stay for the next connect to it (`readState` reads them
    /// then), and `forgetFleet` removes them.
    func forgetOlder() {
        cursorCache.close(); indexedHeads = [:]; cacheFailedAt = nil
        olderRead?.cancel(); olderRead = nil
        olderReads += 1
        launchHistory?.cancel(); launchHistory = nil
        older = OlderTasks(); lastWindow = nil
        olderRowsRead?.cancel(); olderRowsRead = nil
        olderRowsReads += 1
        olderRows = OlderRows(); rowsReadFailed = nil
    }

    func blockFile(_ from: Int, hub: URL) -> URL {
        StartAgain.olderFolder(of: hub, in: readingsFolder).appendingPathComponent("\(from).json")
    }

    /// One step on the disk for the blocks, after the step before it, away from the window's work.
    func afterOlderWrites(_ step: @escaping @Sendable () -> Void) {
        let before = olderWrite
        olderWrite = Task.detached(priority: .utility) {
            await before?.value
            step()
        }
    }

    /// **A block of older tasks stays on this Mac** beside the last reading, as the hub sent it, so that a launch
    /// reads from the hub only the blocks that changed since.
    func keepBlock(_ data: Data, from: Int, hub: URL) {
        let file = blockFile(from, hub: hub)
        afterOlderWrites {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            try? data.write(to: file, options: [.atomic])
        }
    }

    /// The files of the blocks that the hub's list does not name leave the disk: the window came down over them, or
    /// they are of a generation of before.
    func tidyBlocks(keeping named: Set<Int>, hub: URL) {
        let folder = StartAgain.olderFolder(of: hub, in: readingsFolder)
        afterOlderWrites {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                guard name.hasSuffix(".json"), let from = Int(name.dropLast(5)), !named.contains(from) else { continue }
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    // MARK: The blocks of older rows

    /// **Reads the blocks of older items, reports and messages that this Mac does not hold as the hub has them now**,
    /// as `readOlder` reads the tasks': one read at a time, for each list whose mark is not the one that its held
    /// blocks are current at, its list first, then each block whose mark differs, the newest first.
    func readOlderRows() {
        guard olderRowsRead == nil, let window = lastWindow else { return }
        if window.seq != nil, let cache = cursorCache.current, cache.hub == hub {
            let missing = OlderRowsList.allCases.compactMap { list -> (String, String)? in
                guard let head = window.older_rows?[list], indexedHeads[list.rawValue] != head.mark else { return nil }
                return (list.rawValue, head.mark)
            }
            guard !missing.isEmpty else { return }
            olderRowsReads += 1
            let number = olderRowsReads
            olderRowsRead = Task { [weak self] in
                for (list, mark) in missing {
                    await self?.indexBlocks(list, hub: cache.hub, db: window.db, mark: mark, model: cache.store)
                }
                if self?.olderRowsReads == number { self?.olderRowsRead = nil }
            }
            return
        }
        guard !olderRows.behind(window).isEmpty else { return }
        let hub = hub, database = window.db
        olderRowsReads += 1
        let number = olderRowsReads
        olderRowsRead = Task { [weak self] in
            await self?.readOlderRowBlocks(number, hub: hub, database: database)
            if self?.olderRowsReads == number { self?.olderRowsRead = nil }
        }
    }

    /// The read of `readOlderRows`, by the rules of `readOlderBlocks`: a block whose answer cannot be read does not stop
    /// the others, and every other failure ends this read, which the next read of the state starts again.
    func readOlderRowBlocks(_ number: Int, hub: URL, database: String) async {
        func mine() -> Bool { number == olderRowsReads && hub == self.hub && lastWindow?.db == database }
        lists: for list in lastWindow.map(olderRows.behind) ?? [] {
            do {
                let index = try await client.olderRows(at: hub, database: database, list: list)
                guard mine() else { return }
                for entry in olderRows.wanted(index) {
                    do {
                        let (block, data) = try await client.olderRowsBlock(at: hub, database: database, list: list,
                                                                            from: entry.from)
                        guard mine() else { return }
                        olderRows.take(block, size: index.block)
                        blocksTaken += 1
                        keepRowBlock(data, list: list, from: entry.from, hub: hub)
                    } catch where OlderTasks.blockFailed(error) {
                        guard mine() else { return }
                        olderRows.fail(entry, of: list)
                        // The kind of the fault and no word of the hub's answer: the log can go into a report.
                        let fault = if case HubError.refusal(let refusal) = error { "status \(refusal.status)" } else { "an answer that this app cannot read" }
                        Self.olderLog.error("the block of older \(list.rawValue, privacy: .public) from \(entry.from, privacy: .public) could not be read: \(fault, privacy: .public)")
                    }
                    if ContinuousClock.now - olderShown > .seconds(1) {
                        await readingsRest()
                        guard mine() else { return }
                        showOlder()
                    }
                }
                if !olderRows.finish(index).isEmpty { blocksTaken += 1 }
                tidyRowBlocks(list, keeping: Set(index.blocks.map(\.from)), hub: hub)
            } catch {
                if mine() { rowsReadFailed = database }
                break lists     // the pages keep what they show, and the next read of the state asks again
            }
        }
        await readingsRest()
        if mine() { showOlder() }
    }

    func rowBlockFile(_ list: OlderRowsList, _ from: Int, hub: URL) -> URL {
        StartAgain.olderRowsFolder(of: hub, list: list.rawValue, in: readingsFolder).appendingPathComponent("\(from).json")
    }

    /// **A block of older rows stays on this Mac** beside the last reading, as the hub sent it (`keepBlock`).
    func keepRowBlock(_ data: Data, list: OlderRowsList, from: Int, hub: URL) {
        let file = rowBlockFile(list, from, hub: hub)
        afterOlderWrites {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            try? data.write(to: file, options: [.atomic])
        }
    }

    /// The files of the blocks of a list that the hub's list does not name leave the disk (`tidyBlocks`).
    func tidyRowBlocks(_ list: OlderRowsList, keeping named: Set<Int>, hub: URL) {
        let folder = StartAgain.olderRowsFolder(of: hub, list: list.rawValue, in: readingsFolder)
        afterOlderWrites {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                guard name.hasSuffix(".json"), let from = Int(name.dropLast(5)), !named.contains(from) else { continue }
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }
}
