#if os(macOS)
import Foundation

/// This start of the app, in each record that it writes (`KeptRecords`).
public enum AppLaunch {
    public static let id = UUID().uuidString
}

/// **A record of work that this Mac did, which must outlive the page that did it** (an install, `InstallRecord`; a
/// server made at a provider, `BuildRecord`). The start of the app that wrote it is in it, so that a later start reads
/// work that was cut off as that, and never as work that runs.
public protocol KeptRecord: Codable, Equatable, Sendable, Identifiable where ID == UUID {
    /// The start of the app that wrote this record (`AppLaunch.id`).
    var launch: String { get }
    var began: Date { get }
    /// The record says that its work runs.
    var runs: Bool { get }
    /// The same record as a later start of the app reads it when it says that its work runs: cut off.
    func cutOff() -> Self
    /// Posted on `NotificationCenter.default` after a write that changed a record of this kind.
    static var changed: Notification.Name { get }
    /// A record that stays past the store's limit (`KeptRecords.write`).
    var keepsAlways: Bool { get }
}

public extension KeptRecord {
    var keepsAlways: Bool { false }
}

/// Where the app keeps its records: a folder of its own in `Application Support/Founderizer`.
enum KeptRecordsPlace {
    static func folder(_ name: String) -> URL {
        AppFolders.app.appendingPathComponent(name)
    }
}

/// **The records of one kind, in a folder of the app**: one small file for each record, written whole at each change,
/// readable by its user only. A process writes the files of its own work's records, and closes a record of an earlier
/// start only where later work proved it (`noteJoined`); past the limit it removes the oldest files, whoever wrote
/// them. The folder is read one time; after that every read is from memory and opens no file, so the records are for
/// the app's own process. Safe from any thread.
///
/// **Work that was cut off never reads as work that runs**: every read gives a record that says `runs` and that another
/// start of the app wrote as `cutOff()` gives it, never as its file has it.
///
/// **A sign of change**: `changes` goes up at each write that changed a record, and each such write posts the record's
/// `changed`, so a reader in this app knows when to read again without a look at the folder.
///
/// **A record can have a mark beside it, an empty file `<id>.swept`** (`sweep`, F17's SP1): the record, its file and
/// every read of it stay as they are, so an older build of the app, which reads only `<id>.json`, has every record too;
/// only `unswept` leaves a marked record out.
///
/// **Memory and the disk have a lock each.** `lock` guards what this object knows, for a moment; `disk` lets one
/// writer at a time change files, and is never taken while `lock` is held. So a read from memory never waits for a
/// slow disk. A record's file is always written from the record as memory has it at that moment, so two writers that
/// reach the disk out of order still leave the newest. **Each record that waits for the disk has the change count of
/// its newest change** (`unsaved`): a write that reached the disk clears it only when no newer change came meanwhile,
/// and the notification of a change says how many records still wait (`unsavedKey`), so a write that never reached
/// the disk is never silent. **A change is told after `disk` is free** (`post`): the app's reader of the notification
/// is a block on the main queue, and a post waits for that block.
public final class KeptRecords<Record: KeptRecord>: @unchecked Sendable {
    /// The largest file that is read as a record: a record is about 2 KiB.
    public static var largestFile: Int { 64 * 1024 }
    /// Posted on `NotificationCenter.default` after a write that changed a record of this kind, with this object.
    public static var changed: Notification.Name { Record.changed }
    /// The key of `changed`'s user info: how many records still waited for the disk at the end of that write's disk
    /// work, as an `Int`. Two writers' notifications can come in the other order: `waitingForDisk` gives the number
    /// now.
    public static var unsavedKey: String { "unsaved" }

    private let folder: URL
    private let launch: String
    private let keeps: Int
    private let lock = NSLock()
    /// Taken by each writer for its files, before `lock` and never inside it.
    private let disk = NSLock()
    private var records: [UUID: Record]?
    private var counted = 0
    /// The records whose newest change did not reach the disk yet, each with the change count of that change: each
    /// write, removal and sweep tries them again.
    private var unsaved: [UUID: Int] = [:]
    /// The records with a mark beside them (`sweep`).
    private var marked: Set<UUID> = []

    /// `keeps`: the newest records that stay; an older one goes with its file at the next write.
    public init(folder: URL, launch: String = AppLaunch.id, keeps: Int = 40) {
        self.folder = folder
        self.launch = launch
        self.keeps = max(1, keeps)
    }

    /// How many writes changed a record since this object was made.
    public var changes: Int {
        lock.lock(); defer { lock.unlock() }
        return counted
    }

    /// How many records wait for the disk: their newest change is in memory and not in their file.
    public var waitingForDisk: Int {
        lock.lock(); defer { lock.unlock() }
        return unsaved.count
    }

    /// Reads the folder, one time. Every read and every write does it when it is still to do; a caller that wants it
    /// off the main thread calls it there first.
    public func load() {
        lock.lock(); defer { lock.unlock() }
        _ = loaded()
    }

    /// Every record, newest first, each as this start of the app reads it.
    public func all() -> [Record] {
        lock.lock(); defer { lock.unlock() }
        return Self.sorted(loaded().values).map { $0.runs && $0.launch != launch ? $0.cutOff() : $0 }
    }

    /// The records of `all` with no mark beside them (`sweep`).
    public func unswept() -> [Record] {
        lock.lock(); defer { lock.unlock() }
        return Self.sorted(loaded().values.filter { !marked.contains($0.id) })
            .map { $0.runs && $0.launch != launch ? $0.cutOff() : $0 }
    }

    /// **These records get a mark beside them**: an empty file `<id>.swept`, and nothing else of a record changes, so
    /// it counts and says no change. A record whose mark does not reach the disk stays in `unswept`.
    public func sweep(_ ids: Set<UUID>) {
        disk.lock(); defer { disk.unlock() }
        let wanted: [UUID] = locked { ids.filter { loaded()[$0] != nil && !marked.contains($0) } }
        if !wanted.isEmpty {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        let made = wanted.filter { (try? Data().write(to: mark($0), options: .atomic)) != nil }
        locked {
            // A record that went meanwhile keeps no mark: its files went with it, under `disk`, before or after.
            for id in made where records?[id] != nil { marked.insert(id) }
        }
        saveWaiting()
    }

    /// Keeps the record as it is now. A record that did not change writes nothing and counts nothing. Every record
    /// whose last write did not reach the disk is written again at each call, also at one that changes nothing; a
    /// write counts only when it changed a record.
    public func write(_ record: Record) {
        let left: Int? = onDisk {
            writeFiles(record)
        }
        if let left { post(unsaved: left) }
    }

    /// With `disk` held: `write`'s work. It gives how many records still wait for the disk when the write changed a
    /// record, and nil when it changed none.
    private func writeFiles(_ record: Record) -> Int? {
        let step: (changed: Bool, gone: [UUID])? = locked {
            var all = loaded()
            let changed = all[record.id] != record
            guard changed || !unsaved.isEmpty else { return nil }
            all[record.id] = record
            // The oldest go, with their files; never one that this start of the app still runs, and never one that
            // stays.
            let extra = Self.sorted(all.values).dropFirst(keeps)
                .filter { !($0.runs && $0.launch == launch) && !$0.keepsAlways && $0.id != record.id }
            for old in extra { forget(old.id, in: &all) }
            records = all
            if changed {
                counted += 1
                unsaved[record.id] = counted
            }
            return (changed, extra.map(\.id))
        }
        guard let step else { return nil }
        for id in step.gone { removeFiles(id) }
        // The last write of a record (its end) has no next write of its own: each write, also one that changes
        // nothing, tries every record that still waits for the disk.
        let left = saveWaiting()
        return step.changed ? left : nil
    }

    /// **Takes records away, with their files**: the ones for which `matches` is true, as this start of the app
    /// reads them. For a fleet that the app forgets ("Start again"). It counts and says one change when a record went.
    public func remove(where matches: (Record) -> Bool) {
        let left: Int? = onDisk {
            let gone: [UUID] = locked {
                var all = loaded()
                let gone = all.values.filter { matches($0.runs && $0.launch != launch ? $0.cutOff() : $0) }.map(\.id)
                for id in gone { forget(id, in: &all) }
                records = all
                if !gone.isEmpty { counted += 1 }
                return gone
            }
            for id in gone { removeFiles(id) }
            let waiting = saveWaiting()
            return gone.isEmpty ? nil : waiting
        }
        if let left { post(unsaved: left) }
    }

    /// **Never with `disk` (or `lock`) held.** The app's reader of `changed` is a block on the main queue
    /// (SetupChannel), and a post waits until that block has run. A post under `disk` from another thread (a server
    /// that a provider made, `bought`) while the main thread waits for `disk` to write or remove a record waits for
    /// ever, and the window stops (T07's read B, 3 December 2026).
    private func post(unsaved: Int) {
        NotificationCenter.default.post(name: Record.changed, object: self, userInfo: [Self.unsavedKey: unsaved])
    }

    /// `body` with `disk` held, and `disk` free again when it gives its value.
    private func onDisk<T>(_ body: () -> T) -> T {
        disk.lock(); defer { disk.unlock() }
        return body()
    }

    /// `body` with `lock` held.
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    /// With `lock` held: the record leaves memory, its mark and its wait for the disk. Its files go after, under
    /// `disk` (`removeFiles`).
    private func forget(_ id: UUID, in all: inout [UUID: Record]) {
        all[id] = nil
        unsaved[id] = nil
        marked.remove(id)
    }

    /// With `disk` held: every record that waits is written from memory as it is now. A record that reached the disk
    /// stops waiting only when no newer change came while it was written. It gives how many still wait.
    @discardableResult
    private func saveWaiting() -> Int {
        let waiting: [(id: UUID, record: Record?, stamp: Int)] = locked {
            unsaved.map { (id: $0.key, record: records?[$0.key], stamp: $0.value) }
        }
        for item in waiting {
            let reached = item.record.map { save($0) } ?? true
            guard reached else { continue }
            locked { if unsaved[item.id] == item.stamp { unsaved[item.id] = nil } }
        }
        return locked { unsaved.count }
    }

    private static func sorted(_ records: some Collection<Record>) -> [Record] {
        records.sorted { $0.began != $1.began ? $0.began > $1.began : $0.id.uuidString < $1.id.uuidString }
    }

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString.lowercased()).json") }

    /// The mark beside a record (`sweep`).
    private func mark(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString.lowercased()).swept") }

    /// With `disk` held: the record's file goes, and its mark.
    private func removeFiles(_ id: UUID) {
        for place in [file(id), mark(id)] { try? FileManager.default.removeItem(at: place) }
    }

    /// With the lock held: the records of the folder, read at the first call. A file that is no record of this
    /// version, that is larger than a record can be, or that is no regular file (`bytes`), is passed over and stays.
    private func loaded() -> [UUID: Record] {
        if let records { return records }
        var found: [UUID: Record] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasSuffix(".json") {
            // No folder: with no such word the URL's own maker may look at the file by its name, through a link.
            guard let data = Self.bytes(of: folder.appendingPathComponent(name, isDirectory: false)),
                  let record = try? keptDecoder().decode(Record.self, from: data),
                  name == "\(record.id.uuidString.lowercased()).json" else { continue }
            found[record.id] = record
        }
        // The marks: by their names alone, of a record that the folder holds. A mark is an empty file.
        let ids = Set(found.keys.map { $0.uuidString.lowercased() })
        marked = Set(names.compactMap { name -> UUID? in
            guard name.hasSuffix(".swept"), ids.contains(String(name.dropLast(6))) else { return nil }
            return UUID(uuidString: String(name.dropLast(6)))
        })
        records = found
        return found
    }

    /// **A file's bytes, only when it is a regular file of at most `largestFile` bytes**; else nil.
    ///
    /// The read is `KeptFile`'s, with no step through a link: the file is opened with no wait, and then the opened
    /// file itself is asked what it is. So a named pipe, a device, a folder or a link in a record's place is passed
    /// over, and at most one byte more than a record can have is read.
    /// Before, the file's size was read by its name and the file was then read whole, by the system's own reader:
    ///
    /// - **A link** passed the size check with its own few bytes and was then read through, whatever it led to
    ///   (measured on 16 November 2026: a record behind a link was read).
    /// - **A named pipe** says size 0, and what its read does was the system's to decide. macOS 27 refuses it at
    ///   once (measured the same day). A system whose reader waits for the pipe's writer would hold the folder's one
    ///   read for ever, and with it each reader that waits for that read: every request of the owner's own agent
    ///   (`SetupChannel`, which reads the folders beside the app's start), and the app's main thread at its first own
    ///   use of a record. The app runs from macOS 15 on, which was not measured; a reviewer read in the public source
    ///   of Foundation that its reader opened a file with a wait before its version 6.2 (not measured either). So
    ///   the rule is the app's own now, and no system's.
    ///
    /// Only a program of this Mac's own user can put such a file there.
    static func bytes(of file: URL) -> Data? {
        KeptFile.bytes(of: file, atMost: largestFile, followsLinks: false)
    }

    /// With `disk` held: the record's file, whole, for its user only. False when it did not reach the disk.
    private func save(_ record: Record) -> Bool {
        guard let data = try? keptEncoder().encode(record) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let file = file(record.id)
        guard (try? data.write(to: file, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return true
    }
}

/// A record's file: its dates as whole milliseconds, its keys in order.
private func keptEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .millisecondsSince1970
    encoder.outputFormatting = [.sortedKeys]
    return encoder
}

private func keptDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .millisecondsSince1970
    return decoder
}
#endif
