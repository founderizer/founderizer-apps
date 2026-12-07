import CryptoKit
import Foundation
import Synchronization

/// One copy of the owner's fleet, on the owner's own machine (owner API 1.5).
///
/// This is the whole of the backup warning's answer. The hub writes, keeps and schedules nothing — the owner's own
/// rule — so the only copy that exists is the one this Mac takes and keeps, and the hub counts a copy as made only
/// once this Mac has saved it and said so. Until 19 October 2026 nothing in the app pressed either route, so the
/// System status screen said "The owner has no confirmed backup of the hub database" and offered nothing.
///
/// The bytes never pass through memory whole: a copy has no limit of size (the owner, 22 November 2026: "why is there a
/// backup limit? it shouldn't?"), so it is written into a file of this app's own as it arrives, its SHA-256 is read from
/// that file in blocks, and only a file whose digest is the one the hub served is offered to the owner to keep. The
/// bound is this Mac's free space, which is read against the answer's `Content-Length` before the first byte is written
/// (`room`).
public struct FleetCopy: Sendable {
    /// Where this Mac put it while the owner decides where to keep it. It is inside a folder this app made for it.
    public let file: URL
    /// The name the hub gave it: `founderizer-<fleet id>-<time>.zip`.
    public let suggestedName: String
    public let sha256: String
    public let bytes: Int64

    public init(file: URL, suggestedName: String, sha256: String, bytes: Int64) {
        self.file = file; self.suggestedName = suggestedName; self.sha256 = sha256; self.bytes = bytes
    }

    /// What a copy leaves free on this Mac's disk beside itself, as the hub keeps `COPY_RESERVE` beside its own: a copy
    /// that took the system disk to 0 bytes would stop macOS's own writes (the second reader's N2, 22 November 2026).
    public static let reserve: Int64 = 256 << 20

    /// Whether a copy of `length` bytes (the answer's `Content-Length`, -1 when it gave none) goes onto a disk with
    /// `free` bytes free (nil when the system does not say) with `reserve` beside it: nil when it does, else the
    /// refusal, whose need is the copy and that reserve, as the hub's words say its own. An answer with no length is
    /// refused, because an answer with no end could fill the disk.
    public static func room(length: Int64, free: Int64?) -> FleetCopyError? {
        guard length >= 0 else { return .noLength }
        // No sum of the length, and no difference that a free size near Int64.min overflows: either would stop the app
        // (the second reader's R2-2, the reader A3's S2 of 4 December 2026).
        guard let free, free < reserve || free - reserve < length else { return nil }
        let need = length.addingReportingOverflow(reserve)
        return .noRoom(need: need.overflow ? .max : need.partialValue, free: free)
    }

    /// The start of the name of each folder that `takeCopy` makes for a copy in the temporary folder:
    /// `founderizer-copy-<pid>-<UUID>`, with the number of the process that takes the copy.
    static let arriving = AppFolders.build.isolated ? "founderizer-dev-copy-" : "founderizer-copy-"

    /// The name of a new folder for a copy of this process.
    static func arrivingName() -> String { arriving + "\(getpid())-" + UUID().uuidString }

    /// **The folders of copies that an earlier process of this app left in the temporary folder** (the second reader's
    /// N3, 22 November 2026): `takeCopy` removes its folder at the copy's end, but a quit, an update's restart, a crash
    /// or a power loss during a download leaves its folder with a part of up to the copy's size, which nothing else
    /// removes and which the next room check counts as used. The app removes them at its start: only folders of that
    /// exact name (no link, no file), made before `start`, the start of this process. Each process of an account shares
    /// that temporary folder, so a folder `founderizer-copy-<pid>-<UUID>` goes only when its process runs no more
    /// (`kill(pid, 0)` gives ESRCH): a second app process (a test build, `open -n`, a test of the app) never removes a
    /// copy that the first still takes, holds behind the save panel or moves (the second reader's R2-1). A number that
    /// came to another process keeps its folder until that one ends. A name with no number, `founderizer-copy-<UUID>`,
    /// is of an app from before the number, which can run beside this one and hold its copy there through the save
    /// panel: it stays, and macOS's own cleanup of the temporary folder takes it in time (the second reader's R3-1).
    /// The names removed.
    @discardableResult
    public static func leftoversGone(before start: Date,
                                     in folder: URL = URL(fileURLWithPath: NSTemporaryDirectory())) -> [String] {
        let manager = FileManager.default
        var gone: [String] = []
        for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard name.hasPrefix(arriving) else { continue }
            let rest = name.dropFirst(arriving.count)
            guard let dash = rest.firstIndex(of: "-"), let owner = pid_t(rest[..<dash]), owner > 0,
                  UUID(uuidString: String(rest[rest.index(after: dash)...])) != nil else { continue }
            let place = folder.appendingPathComponent(name)
            guard let values = try? place.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey]),
                  values.isDirectory == true, values.isSymbolicLink != true, let made = values.creationDate, made < start
            else { continue }
            if !(kill(owner, 0) == -1 && errno == ESRCH) { continue }     // its process runs
            if (try? manager.removeItem(at: place)) != nil { gone.append(name) }
        }
        return gone.sorted()
    }

    /// **The copy under its name in one step where the disk allows it, and never worse than main did** (the audit's
    /// finding 2, 24 November 2026). Save copy removed the file of that name as soon as the save panel gave the name,
    /// and only then moved the copy there: a move that failed left no copy at all, since the copy's own folder goes at
    /// the end of each save. Now each put checks what lands (`landed`): a disk other than `file`'s (`free` gives its
    /// free bytes, nil for the same disk, where a move is a rename) must have room for it, the size of what landed is
    /// checked against the copy's, and its bytes go onto the disk itself (`fullFlush`), where a flush that fails
    /// refuses it, so the caller never tells the hub of bytes that never landed, except where the disk takes no flush
    /// (`flushed`, `folderFlushed`, `takesNoFlush`: the reader A5's N4 of 4 December 2026). The automatic copy, and
    /// Save copy over a file on the Mac's own disk, land the copy whole under a name of the put's own first, and only
    /// then give it the chosen name, in one step, which goes onto the disk too before `put` returns, so no name of a
    /// copy stands over bytes that never landed. Every other Save copy moves the copy straight to the chosen name, as
    /// main did (`putStraight`, which says what stays at that name after a check that fails).
    ///
    /// Save copy (`new` false) writes nothing but the chosen file outside the system's temporary folder (Hub core's fix
    /// rounds of 3 December 2026): the app has no sandbox, and a save panel opens only the file that it gave, so a list
    /// of the chosen folder, a file beside the chosen one, or the system's folder for a safe save at the root of a
    /// removable or network disk could bring macOS's question for that disk, or for Desktop, Documents, Downloads or
    /// iCloud Drive, onto the owner's screen, or a refusal. A file of that name on the disk of the temporary folder
    /// (the Mac's own) is replaced in one step through the system's folder for a safe save, which is in the temporary
    /// folder there, or through a folder of this app's own there when the system makes none (`ownSpare`); either way
    /// `putOver` removes no file first. A name with no file, and a file on another disk, go as main went
    /// (`putStraight`).
    /// `new`: the automatic copy, in the folder that the owner chose for it with an open panel, under a name that must
    /// be new (`putNew`).
    ///
    /// A move to another disk copies the whole file, so a caller runs this off the main actor, in the lock of the
    /// copies' folder (`inFolderLock`).
    public static func put(_ file: URL, at place: URL, new: Bool = false,
                           free: (URL, URL) -> Int64? = FleetCopy.freeElsewhere) throws {
        try put(file, at: place, new: new, free: free, steps: Steps())
    }

    /// The steps of the disk that `put` takes, each one a test's own to change. A step answers 0 or the system's error
    /// number, read right after its call.
    struct Steps {
        /// The bytes of an open file onto the disk itself.
        var flush: (Int32) -> Int32 = { FleetCopy.fullFlush($0) }
        /// `rename`.
        var rename: (String, String) -> Int32 = { Darwin.rename($0, $1) == 0 ? 0 : errno }
        /// `renamex_np` with `RENAME_EXCL`.
        var exclusive: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) == 0 ? 0 : errno }
        /// `lstat` of a path: 0 when a file, a link or a folder is there, else the system's error number.
        var look: (String) -> Int32 = { path in
            var info = stat()
            return lstat(path, &info) == 0 ? 0 : errno
        }
        /// `unlink`.
        var remove: (String) -> Int32 = { Darwin.unlink($0) == 0 ? 0 : errno }
        /// `close` of the descriptor that `flushed` opened.
        var close: (Int32) -> Int32 = { Darwin.close($0) == 0 ? 0 : errno }
        /// `open` of a file for `flushed`: the descriptor, or the system's error number negated.
        var open: (String, Int32) -> Int32 = { path, flags in
            let opened = Darwin.open(path, flags)
            return opened >= 0 ? opened : -errno
        }
        /// Whether the disk of a folder is mounted read-only (`statfs`, `MNT_RDONLY`); false when `statfs` fails.
        var mountedReadOnly: (URL) -> Bool = { folder in
            var disk = statfs()
            return statfs(folder.path, &disk) == 0 && disk.f_flags & UInt32(MNT_RDONLY) != 0
        }
        /// Whether a file (or a link) stands at the chosen name on the disk of the system's temporary folder
        /// (`onDisk`).
        var onTemporaryDisk: (URL) -> Bool = { chosen in
            FleetCopy.onDisk(chosen, FleetCopy.disk(of: FileManager.default.temporaryDirectory))
        }
        /// The system's folder for a safe save of the chosen file, made new, or nil when it makes none.
        var spare: (URL) -> URL? = { chosen in
            try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: chosen,
                                         create: true)
        }
        /// The size of the file that landed (`size(of:)`), nil when it cannot be read.
        var size: (URL) -> Int64? = { FleetCopy.size(of: $0) }
        /// What runs once the copy is moved, before its size is checked.
        var moved: (URL) -> Void = { _ in }
        /// What runs once the copy is whole and flushed: right before it goes under the name, or (`putStraight`) once
        /// it is there.
        var landed: () -> Void = {}
    }

    static func put(_ file: URL, at place: URL, new: Bool, free: (URL, URL) -> Int64?, steps: Steps) throws {
        if new { return try putNew(file, at: place, free: free, steps: steps) }
        guard steps.onTemporaryDisk(place), let spare = steps.spare(place) ?? ownSpare() else {
            return try putStraight(file, at: place, free: free, steps: steps)
        }
        try putOver(file, at: place, spare: spare, free: free, steps: steps)
    }

    /// Whether a file (or a link) stands at the chosen name on the disk `device` (for `Steps.onTemporaryDisk`, the
    /// temporary folder's): read from that name alone (`lstat`), never from its folder; false for a name with no file,
    /// and for a disk that is not known.
    static func onDisk(_ chosen: URL, _ device: dev_t?) -> Bool {
        var info = stat()
        guard let device, lstat(chosen.path, &info) == 0 else { return false }
        return info.st_dev == device
    }

    /// **A folder of this app's own for a safe save, in the temporary folder** (the reader A3's N5 of 4 December 2026),
    /// for the temporary folder's disk where the system makes none (`spare` gives nil): the chosen file is on that disk,
    /// so the copy still goes over it in one rename, and not as `putStraight` goes, with an `unlink` first. The copy
    /// does not go over it straight from where it arrived: the caller removes that folder at the end of each save, and
    /// a copy that `replaced` keeps after a failed step must outlive it. Made new (`mkdir`, mode 0700), or nil.
    static func ownSpare() -> URL? {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("founderizer-saving-" + UUID().uuidString)
        return mkdir(made.path, 0o700) == 0 ? made : nil
    }

    /// **The automatic copy, under a name that must be new** (the validator's M1 of 26 November 2026): a hub chooses
    /// the name of the copy that it serves, so a hub that was broken into could name its copy as a file of the owner's
    /// in that folder, which the automatic copy then removed. A name that is taken refuses before the copy moves, so no
    /// copy moves to another disk for nothing. The copy lands as a hidden file of that folder (`partName`, which is no
    /// copy's name, so retention never counts it) and goes under the name only while the name is free, in one step
    /// (`renameNew`): a name that a file takes meanwhile keeps its file, the part goes, nothing is kept, and the
    /// refusal is the system's "File exists". No empty file holds the name while the part is written. Then the folder
    /// is flushed (`folderFlushed`), so that the name is on the disk before the hub hears of the copy. The hidden files
    /// that an ended process of this Mac left in that folder go first (`partsGone`). Its limit: two takers of one hub
    /// in one second (two Macs, two processes of the app) get one name from the hub, and the second refuses with "File
    /// exists" (the reader B's N8 of 3 December 2026), the safe way.
    static func putNew(_ file: URL, at place: URL, free: (URL, URL) -> Int64?, steps: Steps) throws {
        let folder = place.deletingLastPathComponent()
        partsGone(in: folder)
        var there = stat()
        if lstat(place.path, &there) == 0 { throw FleetCopyError.cannotKeep(words(EEXIST)) }
        let coming = folder.appendingPathComponent(partName())
        try landed(file, at: coming, free: free(file, folder), own: true, steps: steps)
        do {
            try renameNew(coming, to: place, steps: steps)
        } catch {
            unlink(coming.path)
            throw error
        }
        try folderFlushed(folder, steps: steps)
    }

    /// **Save copy over a file on the disk of the temporary folder, through the system's folder for a safe save**
    /// (`spare`, which the system makes for this step in the temporary folder of that disk): the copy lands whole
    /// there under the chosen name, goes over the chosen file in one step (`replaced`), the chosen file is flushed then
    /// (on APFS and HFS+ that writes the journal that holds the rename), and `spare` goes, with no removal of anything
    /// that it may hold besides the copy. A quit, a crash or a power loss before the rename leaves the copy in
    /// `spare`, which the system's cleanup of the temporary folder takes. A `spare` on another disk (EXDEV) goes on as
    /// main went (`putStraight`).
    static func putOver(_ file: URL, at place: URL, spare: URL, free: (URL, URL) -> Int64?, steps: Steps) throws {
        let coming = spare.appendingPathComponent(place.lastPathComponent)
        var kept = false
        defer {
            if !kept { unlink(coming.path); rmdir(spare.path) }
        }
        try landed(file, at: coming, free: free(file, spare), own: true, steps: steps)
        let code = replaced(coming, over: place, steps: steps, kept: &kept)
        if code == EXDEV { return try putStraight(coming, at: place, free: free, steps: steps) }
        guard code == 0 else { throw refusal(code, kept: kept ? coming : nil) }
        try flushed(place, steps: steps)
    }

    /// **Save copy as main did it** (the readers' A2 S2 and B2 M1 of 3 December 2026): a name with no file, a file of
    /// that name on another disk than the temporary folder's (a removable or network disk), and the temporary folder's
    /// disk when no folder for a safe save can be made there. The file of that name goes (`remove`, `unlink`, which
    /// removes no folder), and the copy moves to the name: nothing but the chosen file is touched, and on the Mac's own
    /// disk a name with no file gets the copy in one rename. Better than main: a disk with no room for the copy even
    /// once the old file is gone refuses before that file goes (with no reserve, so that it never refuses what main
    /// saved; with no sum, which a free size near Int64.max would overflow; and a negative free size counts as none
    /// known: the reader A3's S2 of 4 December 2026); the copy's bytes go onto the disk before the move where it can
    /// be a rename (a name with no file, whose disk is not read, or a file on the copy's own disk), so on the copy's
    /// own disk the name never stands over bytes that are not there (the readers' A3 N2 and B3 N5), while on another
    /// disk the move copies, and the name stands over bytes that are not flushed until the flush after the move, which
    /// still comes before the hub is told (the reader A4's N4); an `unlink` that answers an error but took the file (a
    /// lost answer of a share) goes on, as main did, where the name then shows no file (the reader B3's N3); and the
    /// size of what landed is checked, its bytes are flushed, and a failure there refuses, so the hub is not told. What
    /// stays at the name then is `landed`'s rule (the readers' A3 S1 and B3 S1): the moved file goes when its size was
    /// read and is not the copy's, or when the name had no file before, and else stays (a size that cannot be read, or
    /// a flush that fails, over a name whose file went: the bytes can be whole, and the old file is gone). A name that
    /// cannot be read counts as one with a file. Its limit, main's: the old file goes first, so a quit, a crash, a
    /// power loss or a move that fails after that leaves no copy, or a part of the copy under the chosen name; and
    /// after a short move neither file is left.
    static func putStraight(_ file: URL, at place: URL, free: (URL, URL) -> Int64?, steps: Steps) throws {
        var there = stat()
        let found = lstat(place.path, &there) == 0 ? 0 : errno
        if found == 0, let room = free(file, place), room >= 0, let bytes = size(of: file),
           bytes - Int64(there.st_size) > room {
            throw FleetCopyError.cannotKeep(words(ENOSPC))
        }
        if found != 0 || disk(of: file) == there.st_dev { try flushed(file, steps: steps) }
        if found == 0 {
            let code = steps.remove(place.path)
            if code != 0, code != ENOENT, steps.look(place.path) != ENOENT { throw FleetCopyError.cannotKeep(words(code)) }
        }
        try landed(file, at: place, free: nil, own: false, had: found != ENOENT, steps: steps)
    }

    /// **The copy at `coming`, whole and on the disk itself**: the room check (`there`: the free bytes of `coming`'s
    /// disk when it is another disk than `file`'s, which must hold the copy, with no reserve beside it: the reserve is
    /// for this Mac's own disk, and a negative free size counts as none known), the move, the size check (`steps.size`)
    /// and the flush, which refuse when they fail. On a failure the file at `coming` goes when its name is this put's
    /// own (`own`). Else it goes only after a move that worked, while it is still the file that the move made (device
    /// and inode, read right after the move: `madeGone`, whose FAT32 limit is this rule's too), and only when its size
    /// was read and is not the copy's, or the name had no file before (`had` false). In every other case it stays
    /// (`putStraight`): a size that cannot be read (a share that misses one answer) refuses as a flush that fails does,
    /// and keeps the file at a name whose old file went, since its bytes can be whole (the readers' A4 S1 and B4 N1 of
    /// 4 December 2026). After a move that failed nothing goes: the name can hold another program's file. Its limits:
    /// another APFS volume of the boot disk's container (another `st_dev`, whose size for important usage is 0)
    /// shares the boot disk's free space, so a copy into a folder there gets no reserve and can take that space to
    /// about 0 bytes until the download goes, as main did with no check at all (the reader A4's N5); and when the
    /// `lstat` right after the move fails, the moved file has no identity, so nothing goes, also a short file at a
    /// name that had none, which then stays there while the put refuses and the hub is not told (the reader B5's N1).
    static func landed(_ file: URL, at coming: URL, free there: Int64?, own: Bool, had: Bool = true,
                       steps: Steps) throws {
        let bytes = size(of: file)
        if let there, there >= 0, let bytes, there < bytes { throw FleetCopyError.cannotKeep(words(ENOSPC)) }
        var made: stat?, short = false
        do {
            try FileManager.default.moveItem(at: file, to: coming)
            var info = stat()
            if lstat(coming.path, &info) == 0 { made = info }
            steps.moved(coming)
            if let bytes {
                let got = steps.size(coming)
                if got != bytes {
                    short = got != nil
                    throw FleetCopyError.cannotKeep(words(EIO))
                }
            }
            try flushed(coming, steps: steps)
            steps.landed()
        } catch {
            if own { unlink(coming.path) } else if let made, short || !had { madeGone(coming, made, empty: false) }
            throw error as? FleetCopyError ?? FleetCopyError.cannotKeep(reason(error))
        }
    }

    /// **`coming` over `place` in one step** (`rename`): 0 when the copy is under the name, else the system's error
    /// number. It runs on the disk of the temporary folder only, where a rename replaces in one step; its guard is for
    /// a disk that does not (an SMB share removes the file at `place` before it asks the server for the rename, and FAT
    /// and exFAT replace no file in one step: the reader A's M1 of 3 December 2026). After a failed step the copy goes
    /// only when the name shows a file (the old one is still there): when the name is free, the copy goes back under
    /// it as a new name (`renameNew`, which falls back where the disk has no `RENAME_EXCL`), and in every other case
    /// (that step fails too, or the name cannot be read, as on a share that stops answering: the readers' A2 M1 and B2
    /// N1) the copy stays where it is and `kept` says so, so that the disk keeps one copy: the caller then never
    /// removes it and names it in the refusal (`refusal`). A name that cannot be read before the step counts as one
    /// with a file. EXDEV (another disk) comes back as it is, with both files as they were. A kept copy is in the
    /// temporary folder (the system's folder for a safe save, or `ownSpare`), which macOS clears after some days or at
    /// a restart, so the path that the refusal names can go (the reader A3's N8 of 4 December 2026): on APFS a copy is
    /// kept only when the name cannot be read after the failed step, so the old file is most likely still there.
    static func replaced(_ coming: URL, over place: URL, steps: Steps, kept: inout Bool) -> Int32 {
        let had = steps.look(place.path) != ENOENT
        let code = steps.rename(coming.path, place.path)
        guard code != 0, code != EXDEV, had else { return code }
        let now = steps.look(place.path)
        if now == 0 { return code }
        if now == ENOENT, (try? renameNew(coming, to: place, steps: steps)) != nil { return 0 }
        kept = true
        return code
    }

    /// The refusal of a step that failed, in the system's words, and where the copy stays when it was kept.
    static func refusal(_ code: Int32, kept: URL?) -> FleetCopyError {
        .cannotKeep(words(code) + (kept.map { " (\($0.path))" } ?? ""))
    }

    /// **The file at `url` onto the disk itself** (`steps.open`, `steps.flush`, `steps.close`): opened for writing,
    /// with no truncation, no file made and no link followed (a link at the name is never the file that the move
    /// made: the reader A5's N3 of 4 December 2026), so that a share's server that flushes only a handle with write
    /// access takes the flush (the reader B4's S1). An open for writing that says the disk is read-only (EROFS)
    /// refuses: the disk did not take the copy (the reader B5's S1). Where that open fails for another reason, the
    /// file opens for reading, and its flush's EACCES is let be only where the open for writing was refused for its
    /// access (EACCES, EPERM: a file with no write access for this user, or with the immutable flag), the case where
    /// a share's server refuses the flush of a handle with no write access (`takesNoFlush`). Each other failure
    /// refuses in the system's words, also a `close` that reports a late write error. Its limits: a write error of a
    /// share that only the close of the move's own descriptor reported may not come back on this new descriptor (the
    /// reader A2's N6 of 3 December 2026); and an open for writing that a share refuses for another reason (a sharing
    /// violation, not measured) leaves a handle for reading whose refused flush refuses the save where main saved,
    /// with nothing of the owner's lost (the reader A6's N2 of 4 December 2026).
    static func flushed(_ url: URL, steps: Steps) throws {
        var opened = steps.open(url.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
        let refused = opened < 0 ? -opened : 0
        if refused == EROFS { throw FleetCopyError.cannotKeep(words(EROFS)) }
        if refused != 0 { opened = steps.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW) }
        guard opened >= 0 else { throw FleetCopyError.cannotKeep(words(-opened)) }
        let forAccess = refused == EACCES || refused == EPERM
        let code = steps.flush(opened)
        let closed = steps.close(opened)
        if code != 0, !takesNoFlush(code, forAccess: forAccess) { throw FleetCopyError.cannotKeep(words(code)) }
        if closed != 0 { throw FleetCopyError.cannotKeep(words(closed)) }
    }

    /// The new name in `folder` onto the disk itself, before the hub hears of the copy (the readers' S2 of 3 December
    /// 2026): `steps.flush` on the folder, which opens only for reading (a folder does not open for writing), and can
    /// be a link. A disk that takes no flush of a folder (`takesNoFlush`, also a share's server that refuses it for
    /// the handle's access) is let be, but not where the folder's disk is mounted read-only (`steps.mountedReadOnly`,
    /// read only after such an answer): a read-only FAT32 or exFAT disk answers EACCES too, and the name may not be on
    /// it (the reader B5's S1 of 4 December 2026). Its limit (the readers' A2 N3 and B2 N2): a flush that fails
    /// refuses after the copy has its name, so the hub does not hear of that copy and retention does not run that
    /// time; the copy stays, and the next copy's retention counts it. On a disk whose folder flush always fails with
    /// another answer, every automatic copy refuses here, so retention never runs, and one more copy stays at each try
    /// until the disk is full (the reader A3's N3 of 4 December 2026). The readers B3 and B5 measured that APFS,
    /// HFS+, exFAT and FAT32 take that flush while they take writes; a share was not measured. The mount flag is the
    /// only sign of a read-only disk that is read here: a FAT disk that stops taking writes but stays mounted for
    /// writing is not seen (the reader B6's N4 of 4 December 2026).
    static func folderFlushed(_ folder: URL, steps: Steps) throws {
        let opened = open(folder.path, O_RDONLY | O_CLOEXEC)
        guard opened >= 0 else { throw FleetCopyError.cannotKeep(words(errno)) }
        let code = steps.flush(opened)
        close(opened)
        guard code != 0 else { return }
        if takesNoFlush(code, forAccess: true), !steps.mountedReadOnly(folder) { return }
        throw FleetCopyError.cannotKeep(words(code))
    }

    /// **The bytes of an open file onto the disk itself** (the readers' M2 and M1 of 3 December 2026): `F_FULLFSYNC`
    /// (`full`), which empties the disk's own cache too; only a disk that does not take it (`notSupported`) gets
    /// `fsync` (`plain`). Any other answer is the flush's failure (a late EIO, ENOSPC or EDQUOT of a network disk comes
    /// here), and so is a failed `fsync`: 0, or the system's error number. `full` and `plain` are a test's own.
    static func fullFlush(_ descriptor: Int32,
                          full: (Int32) -> Int32 = { fcntl($0, F_FULLFSYNC) == 0 ? 0 : errno },
                          plain: (Int32) -> Int32 = { fsync($0) == 0 ? 0 : errno }) -> Int32 {
        let code = full(descriptor)
        if code == 0 { return 0 }
        guard notSupported(code) else { return code }
        return plain(descriptor)
    }

    /// The answers of a disk that does not take a call at all (EOPNOTSUPP is not ENOTSUP on this system).
    static func notSupported(_ code: Int32) -> Bool { [ENOTSUP, EOPNOTSUPP, ENOTTY, EINVAL, ENOSYS].contains(code) }

    /// **The answers of a flush on a disk that takes none** (the readers' B4 S1 and B5 S1 of 4 December 2026): a disk
    /// that does not take the call (`notSupported`), and EACCES through a descriptor for reading whose handle can lack
    /// the access (`forAccess`: a file that the disk refused to open for writing for its access, or a folder). Samba,
    /// the server of most NAS, answers an SMB2 FLUSH on a handle with no write access with NT_STATUS_ACCESS_DENIED,
    /// which the Mac gives as EACCES (`smb2_flush.c`, `CHECK_WRITE`; a folder's handle needs FILE_ADD_FILE or
    /// FILE_ADD_SUBDIRECTORY access); there the save goes on as main did, and the bytes are on the server's terms.
    /// Through a descriptor for writing an EACCES refuses, and so does EPERM everywhere: no disk or server is known to
    /// answer a flush with it (the reader B5 met it only at the open for writing of a file with the immutable flag).
    /// Measured by the reader B5 on macOS 27 (4 December 2026, disk images): a disk that takes no write answers
    /// `F_FULLFSYNC` with EACCES on FAT32 and exFAT (FSKit) and EROFS on APFS and HFS+, and the open for writing with
    /// EROFS on all four, which `flushed` refuses. Its limit: Samba's rule is read from its code and was not measured
    /// on a share, since a share mounted on this Mac can bring macOS's question for a network disk.
    static func takesNoFlush(_ code: Int32, forAccess: Bool) -> Bool {
        notSupported(code) || forAccess && code == EACCES
    }

    /// The system's short words for an error number.
    static func words(_ code: Int32) -> String { String(cString: strerror(code)) }

    /// **The part under a name that must be new, in one step** (the Save path's open point 3, 3 December 2026):
    /// `renamex_np` with `RENAME_EXCL` gives the part the name only while no file, link or folder has it, and else
    /// refuses with EEXIST, which leaves both as they are. Measured on macOS 27 (3 December 2026, a disk image of
    /// each): APFS, HFS+ and FAT32 take it, so every folder on the Mac's own disk does, iCloud Drive's and the File
    /// Provider folders' (`~/Library/CloudStorage`) too, which are on that disk; exFAT says ENOTSUP. A network share
    /// (SMB, NFS, WebDAV) was not measured: one that does not take the flag says ENOTSUP, or EINVAL for a flag that it
    /// does not know, and EOPNOTSUPP or ENOSYS can come from others (`notSupported`). On those it falls back to the
    /// earlier way: a name made new first (`O_CREAT|O_EXCL`), then the plain `rename`; the empty file stands at the
    /// name between those two steps only, after the part was written, and goes again when the rename fails
    /// (`madeGone`). The fallback's limits (the readers' A N3 and B N2 of 3 December 2026): a file that another program
    /// puts at the name between those two steps is replaced, as is one that comes after `madeGone` removed the empty
    /// file; an empty file whose `fstat` failed stays after a failed rename; WebDAV's create checks only the Mac's own
    /// view of the folder; and a quit or a power loss between the two steps leaves the empty file, which retention
    /// neither counts nor removes.
    static func renameNew(_ part: URL, to place: URL, steps: Steps) throws {
        let code = steps.exclusive(part.path, place.path)
        if code == 0 { return }
        guard notSupported(code) else { throw FleetCopyError.cannotKeep(words(code)) }
        let opened = open(place.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard opened >= 0 else { throw FleetCopyError.cannotKeep(words(errno)) }
        var made = stat()
        let known = fstat(opened, &made) == 0
        close(opened)
        let failed = steps.rename(part.path, place.path)
        guard failed == 0 else {
            if known { madeGone(place, made) }
            throw FleetCopyError.cannotKeep(words(failed))
        }
    }

    /// **One write into the folder of copies at a time, in this app** (the Door area's read of 28 November 2026): Save
    /// copy's `put`, the automatic copy's `put`, and retention's list of the folder and its removals
    /// (`FleetCopyKeeper.pruned`) each run whole in `body`, one after the other, on one serial queue of the app and off
    /// the main actor, so no thread of Swift's own pool waits for another's move. None meets another half done:
    /// retention never removes a copy that a Save put in after retention listed the folder (a Save into an old name,
    /// past the newest seven, while the automatic copy's prune ran, was removed at once, and its line said "Saved to").
    /// What it leaves out (the readers' A N5 and B N3 of 3 December 2026): an owner command's `take_backup` into the
    /// same folder, a second process of the app (a test build, `open -n`), and another Mac on the same iCloud Drive or
    /// network folder, whose retention can still remove a name that a Save of this Mac just replaced; and one queue
    /// serves every folder, so a Save to a share that stops answering holds the automatic copy until it ends.
    public static func inFolderLock<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        folderWaiters.withLock { $0 += 1 }
        return try await withCheckedThrowingContinuation { continuation in
            folderQueue.async {
                folderWaiters.withLock { $0 -= 1 }
                continuation.resume(with: Result { try body() })
            }
        }
    }

    /// How many bodies wait now for `inFolderLock`, which another body holds: a test's sign, with no clock, that a
    /// write into the folder waits for its turn.
    public static var waitingForTheFolder: Int { folderWaiters.withLock { $0 } }

    private static let folderQueue = DispatchQueue(label: "com.founderizer.copies-folder", qos: .utility)
    private static let folderWaiters = Mutex(0)

    /// The start of the name of the automatic copy's hidden file.
    static let partPrefix = ".founderizer-save-"

    /// The name of a hidden file of the automatic copy: `.founderizer-save-<this Mac>-<pid>-<UUID>.part`.
    static func partName() -> String { partPrefix + "\(macMark)-\(getpid())-\(UUID().uuidString).part" }

    /// **This Mac's mark in the name of a hidden file of the automatic copy** (the readers' A S3 and B S1 of 3 December
    /// 2026): the first eight hex characters of the SHA-256 of a salt of this app's own and its hardware UUID; the salt
    /// keeps the mark apart from a hash of that UUID that another program writes (the readers' A3 N7, B4 N4 and A4 N6
    /// of 4 December 2026). Two Macs of the owner can keep copies in one folder (iCloud Drive's, a share), where one
    /// Mac's process number says nothing of the other's, so `partsGone` takes only this Mac's files. When the system
    /// does not give that UUID, the mark is a random one of this run of the app, never one that two Macs share (the
    /// reader B2's N4); the parts that such a run leaves stay.
    static let macMark: String = {
        #if os(macOS)
        var hardware = [UInt8](repeating: 0, count: 16), wait = timespec(tv_sec: 5, tv_nsec: 0)
        let id = gethostuuid(&hardware, &wait) == 0 ? hardware : withUnsafeBytes(of: UUID().uuid) { [UInt8]($0) }
        #else
        let id = withUnsafeBytes(of: UUID().uuid) { [UInt8]($0) }
        #endif
        return SHA256.hash(data: Data("founderizer-mac-mark:".utf8) + Data(id)).prefix(4)
            .map { String(format: "%02x", $0) }.joined()
    }()

    /// **The hidden files of the automatic copy that an ended process of this Mac left in this folder** (the
    /// validator's S1 of 26 November 2026): a quit, a crash or a power loss between the move and the rename leaves a
    /// whole copy there, hidden, which nothing else removes. Only files of that exact name with this Mac's mark
    /// (`.founderizer-save-<this Mac>-<pid>-<UUID>.part`, a file, no link, no folder) whose process runs no more
    /// (`kill(pid, 0)` gives ESRCH) go, with `unlink`, which removes no folder, as `leftoversGone` removes the copies'
    /// folders: a file of a process that runs may be on its way, and one of another Mac is that Mac's. The names
    /// removed. Its limit (Vault's read of 4 December 2026): such a part is a whole copy of every record (the keys,
    /// the Teams token, the sealed store), and only a later automatic copy of this Mac into this folder removes it. It
    /// stays, hidden and not counted by retention, when the owner picks another folder, turns the automatic copy off,
    /// or deletes the copies of this folder (after a leak, say), and when this Mac is gone from a shared folder. Parts
    /// of another mark do not go by their age: another Mac's part can be on its way.
    @discardableResult
    static func partsGone(in folder: URL) -> [String] {
        var gone: [String] = []
        let mine = partPrefix + macMark + "-"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard name.hasPrefix(mine), name.hasSuffix(".part") else { continue }
            let rest = name.dropFirst(mine.count).dropLast(".part".count)
            guard let dash = rest.firstIndex(of: "-"), let owner = pid_t(rest[..<dash]), owner > 0,
                  UUID(uuidString: String(rest[rest.index(after: dash)...])) != nil else { continue }
            let place = folder.appendingPathComponent(name)
            var info = stat()
            guard lstat(place.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            if !(kill(owner, 0) == -1 && errno == ESRCH) { continue }     // its process runs
            if unlink(place.path) == 0 { gone.append(name) }
        }
        return gone.sorted()
    }

    /// The file that this put made at `place` goes, and only that one: the same file (device and inode, read with no
    /// link followed), with no bytes when `empty` (the empty file that `renameNew` made new on a disk with no
    /// `RENAME_EXCL`; `landed` gives false for the file that its move made). A file that another program put there
    /// since stays. Its limits: the system removes by name only, so a file put there between the check and the removal
    /// goes (the reader A's N4 of 3 December 2026); and on FAT32 the inode is the place of the name in its folder, so a
    /// file that another program puts at that name right after this one went counts as the same file (measured by the
    /// readers A4 and B4 on 4 December 2026; exFAT, HFS+ and APFS give it another inode).
    static func madeGone(_ place: URL, _ made: stat, empty: Bool = true) {
        var now = stat()
        guard lstat(place.path, &now) == 0, now.st_dev == made.st_dev, now.st_ino == made.st_ino,
              !empty || now.st_size == 0 else { return }
        unlink(place.path)
    }

    /// The size of a file, or nil when it cannot be read.
    static func size(of file: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value
    }

    /// The bytes free on the disk of `folder` when it is another disk than the one of `file`, where a move copies;
    /// nil on the same disk, where a move is a rename that takes no room, and when the system does not say.
    public static func freeElsewhere(_ file: URL, _ folder: URL) -> Int64? {
        disk(of: file) == disk(of: folder) ? nil : available(at: folder)
    }

    /// The disk that holds this path (`st_dev`), or nil when it cannot be read.
    static func disk(of url: URL) -> dev_t? {
        var info = stat()
        return stat(url.path, &info) == 0 ? info.st_dev : nil
    }

    /// **The bytes free on the disk of this folder, as the copy's own room checks read them** (the reader B3's M1 of 4
    /// December 2026), or nil when the system says neither size: the size for important usage, which counts what the
    /// system can clear, where it is above 0, else the plain free size. The system gives the first one only for the
    /// boot disk, and 0 (not nil) for every other disk: measured on macOS 27 (4 December 2026), the boot disk said
    /// 627 302 935 418 bytes against a plain 556 784 631 808, and disk images of APFS, HFS+, exFAT and FAT32 said 0
    /// against some 41 000 000. With that 0, every automatic copy into a folder on a USB disk or a share, and Save copy
    /// over a file there that is smaller than the copy, refused for a full disk. `sizes`: the system's two sizes
    /// (`freeSizes`), a test's own (the reader B4's N3).
    static func available(at folder: URL,
                          sizes: (URL) -> (important: Int64?, plain: Int?) = FleetCopy.freeSizes) -> Int64? {
        let (important, plain) = sizes(folder)
        if let important, important > 0 { return important }
        return plain.map(Int64.init)
    }

    /// The system's two free sizes of the disk of this folder: for important usage, and plain; each nil when unknown.
    static func freeSizes(_ folder: URL) -> (important: Int64?, plain: Int?) {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                          .volumeAvailableCapacityKey])
        return (values?.volumeAvailableCapacityForImportantUsage, values?.volumeAvailableCapacity)
    }

    /// The system's short words for a step of the disk that failed ("No space left on device"), never Cocoa's
    /// sentence, which names the hidden file (the reader B's N6 of 3 December 2026): an error with no POSIX error
    /// under it gets the words of the nearest one.
    static func reason(_ error: Error) -> String {
        let made = error as NSError
        let posix = made.domain == NSPOSIXErrorDomain ? made : made.userInfo[NSUnderlyingErrorKey] as? NSError
        if let posix, posix.domain == NSPOSIXErrorDomain { return words(Int32(posix.code)) }
        let nearest = [NSFileWriteOutOfSpaceError: ENOSPC, NSFileWriteNoPermissionError: EACCES,
                       NSFileReadNoPermissionError: EACCES, NSFileWriteFileExistsError: EEXIST,
                       NSFileNoSuchFileError: ENOENT, NSFileReadNoSuchFileError: ENOENT,
                       NSFileWriteVolumeReadOnlyError: EROFS]
        return words(made.domain == NSCocoaErrorDomain ? nearest[made.code] ?? EIO : EIO)
    }

    /// The SHA-256 of a file, read in blocks so that no copy is ever held in memory.
    public static func digest(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty { hash.update(data: block) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The name out of `Content-Disposition`, with every path separator taken out, or a name of this Mac's own. A
    /// file name the hub chose is still a name from the network: it may not decide where this Mac writes.
    static func name(fromDisposition header: String?, at time: Date = Date()) -> String {
        let fallback = "founderizer-" + Self.stamp.string(from: time) + ".zip"
        guard let header, let range = header.range(of: "filename=") else { return fallback }
        let raw = header[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "\" ;"))
        let safe = raw.components(separatedBy: CharacterSet(charactersIn: "/\\:")).last ?? ""
        guard safe.hasSuffix(".zip"), safe.count <= 128, !safe.hasPrefix("."),
              safe.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else { return fallback }
        return safe
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()
}

public enum FleetCopyError: LocalizedError, Sendable, Equatable {
    case refused(Int, String), noRoom(need: Int64, free: Int64), noLength, checksum, cannotKeep(String)
    public var errorDescription: String? {
        switch self {
        case .refused(403, _): String(l10n: "This hub does not serve copies. Its team file turned them off.")
        case .refused(409, _): String(l10n: "The hub changed while the copy was being taken. Refresh and take it again.")
        case .refused(let status, let message):
            message.isEmpty ? String(l10n: "The hub could not give the copy (HTTP \(status)).") : message
        case .noRoom(let need, let free):
            String(l10n: "This Mac has no room for the copy. It needs \(FleetHealth.storageWords(need, rounding: .up)), and \(FleetHealth.storageWords(free, rounding: .down)) is free.")
        case .noLength: HubError.invalidResponse.errorDescription
        case .checksum: String(l10n: "The copy that arrived is not the copy the hub sent. Nothing was saved; try again.")
        case .cannotKeep(let reason): String(l10n: "The copy could not be saved: \(reason)")
        }
    }
}

extension HubClient {
    /// `GET /ui/backup`: one copy of this fleet, into a file of this app's own. No copy stays on the hub.
    ///
    /// The digest is read back from the file that landed and checked against the hub's own
    /// `X-Fleet-Backup-SHA256`, so a copy that arrived damaged is never offered to the owner and never confirmed.
    /// The copy is written into the file as it arrives (`CopyDownload`), after its `Content-Length` was read against the
    /// free space of this Mac's disk (`FleetCopy.room`). No clock ends a transfer that moves: the hub makes the copy
    /// before its first byte, so a byte may take 600 seconds, and the whole has no limit of time. The copy's folder,
    /// `founderizer-copy-<pid>-<UUID>` (`FleetCopy.leftoversGone`), is made in `temporary`: this Mac's temporary folder,
    /// or a test's own.
    public func takeCopy(hub: URL, database: String,
                         in temporary: URL = URL(fileURLWithPath: NSTemporaryDirectory())) async throws -> FleetCopy {
        guard AppFolders.build.permitsHub(hub) else { throw HubError.invalidAddress }
        var parts = URLComponents(url: hub.appendingPathComponent("ui/backup"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        var request = URLRequest(url: parts.url!)
        request.setValue("application/zip", forHTTPHeaderField: "Accept")
        let folder = temporary.appendingPathComponent(FleetCopy.arrivingName())
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            // Mode 600, new, and no link: the copy holds every record, and the copy that he keeps holds the fleet's
            // access key too. Its mode goes with it into the `with-key-` copy and his folder, where other accounts of
            // this Mac can read a file of mode 644 (the second reader's M1, 22 November 2026; URLSession's own
            // download file was 600).
            let arriving = folder.appendingPathComponent("copy.part")
            let made = open(arriving.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard made >= 0 else { throw FleetCopyError.cannotKeep(String(cString: strerror(errno))) }
            close(made)
            let http = try await CopyDownload(file: arriving).run(request)
            guard http.response.statusCode == 200 else {
                throw FleetCopyError.refused(http.response.statusCode,
                                             HubRefusal.read(status: http.response.statusCode, body: http.words).said ?? "")
            }
            let name = FleetCopy.name(fromDisposition: http.response.value(forHTTPHeaderField: "Content-Disposition"))
            let file = folder.appendingPathComponent(name)
            try FileManager.default.moveItem(at: arriving, to: file)
            let bytes = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard bytes > 0 else { throw FleetCopyError.checksum }
            let digest = try FleetCopy.digest(of: file)
            guard http.response.value(forHTTPHeaderField: "X-Fleet-DB") == database,
                  http.response.value(forHTTPHeaderField: "X-Fleet-Backup-SHA256") == digest else {
                throw FleetCopyError.checksum
            }
            return FleetCopy(file: file, suggestedName: name, sha256: digest, bytes: bytes)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// `POST /ui/backups/confirm`: this Mac saved that copy and checked it. Only a copy that the hub served is taken, so
    /// a copy that was never saved never clears the warning. `maker` says who saved it, this Mac app. `keyed` is always
    /// true: the hub's warnings count only a Mac's copy that says it (UI-API.md 1.346), and since the owner's answer to
    /// Q-R01 (2 December 2026) a whole copy is the hub's records and sealed vault, with no access key in any copy
    /// (`OwnerAccess`). The field keeps its name and its words of 1.346 until the hub's own change.
    @discardableResult
    public func confirmCopy(hub: URL, database: String, client: String, requestID: UUID = UUID(),
                            sha256: String, bytes: Int64, maker: String = "mac") async throws -> FleetHealth.Backup {
        guard FleetHealth.Backup.isDigest(sha256), bytes > 0 else { throw HubError.invalidResponse }
        let data = try await ownerCommand("ui/backups/confirm", hub: hub, database: database, client: client,
                                          requestID: requestID,
                                          fields: ["sha256": sha256, "bytes": Int(bytes), "keyed": true, "maker": maker])
        let receipt = try JSONDecoder().decode(CopyReceipt.self, from: data)
        guard receipt.ok, receipt.backup.sha256 == sha256, receipt.backup.bytes == bytes else {
            throw HubError.invalidResponse
        }
        return receipt.backup
    }

    private struct CopyReceipt: Decodable { let ok: Bool; let backup: FleetHealth.Backup }
}

/// **One copy of the fleet, written into a file as it arrives** (`HubClient.takeCopy`): a data task whose answer of 200
/// goes into `file` in the parts that the network gives, and whose answer of any other status is words, at most 8 KiB.
/// Before the first byte of a copy it reads the answer's `Content-Length` against the free space of the file's disk
/// (`FleetCopy.room`) and ends the task when the copy cannot fit, so an answer with no end cannot fill this Mac.
///
/// One closed `Phase` holds the run: a second `run` of one download fails at once, the file's handle exists only while
/// a 200 is written, and the waiting caller is resumed exactly once. A cancel of the calling task ends the data task
/// and throws `CancellationError` (a copy can take hours, and no clock ends it). A redirect is never followed: the
/// request carries this Mac's key for its hub, as `HubClient`'s own `NoRedirects` has it.
final class CopyDownload: NSObject, URLSessionDataDelegate, HubChallengeForwarding, @unchecked Sendable {
    typealias Answer = (response: HTTPURLResponse, words: Data)
    typealias Waiter = CheckedContinuation<Answer, Error>

    enum Phase {
        /// Made; `run` not called.
        case idle
        /// The request is on its way, and no answer's head came yet.
        case asking(Waiter)
        /// A 200: its bytes go into the file.
        case copying(Waiter, HTTPURLResponse, FileHandle)
        /// Another status: its first 8 KiB are kept as words.
        case refusal(Waiter, HTTPURLResponse, Data)
        /// The run failed (no room, a write, a cancel); it ends when the task does.
        case failed(Waiter, Error)
        case done
    }

    let file: URL
    private let lock = NSLock()
    private var phase = Phase.idle
    private var task: URLSessionDataTask?

    init(file: URL) { self.file = file }

    /// The answer, with the words of a refusal; the copy is in `file` when it is a 200. The request goes with this
    /// Mac's key for its hub (`OwnerMacKey.authorized`), signed for this session at the send itself: a data task with
    /// a delegate of its own cannot go through `hubData` (OwnerMacKeyTests names this file). The delegate answers a
    /// cloud hub's challenges (`HubChallengeForwarding`), so such a hub gets the key over its pin only.
    func run(_ request: URLRequest) async throws -> Answer {
        let configuration = URLSessionConfiguration.ephemeral
        // A wait for the next byte that covers the hub's making of the copy; no limit for the whole (the system's
        // own default of seven days), because no clock may end a transfer that moves. A cancel ends it.
        configuration.timeoutIntervalForRequest = 600
        HubSessions.harden(configuration)
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: Waiter) in
                enum Start { case run, alreadyRan, cancelled, refused(Error) }
                let task: URLSessionDataTask?
                let start: Start
                (start, task) = lock.withLock {
                    guard case .idle = phase else { return (.alreadyRan, nil) }
                    if Task.isCancelled { phase = .done; return (.cancelled, nil) }
                    let created: URLSessionDataTask
                    do {
                        created = try session.dataTask(with: OwnerMacKey.authorized(request, for: session))
                    } catch {
                        phase = .done
                        return (.refused(error), nil)
                    }
                    phase = .asking(waiter)
                    self.task = created
                    return (.run, created)
                }
                switch start {
                case .alreadyRan: return waiter.resume(throwing: HubError.invalidResponse)
                case .cancelled: return waiter.resume(throwing: CancellationError())
                case .refused(let error): return waiter.resume(throwing: error)
                case .run:
                    task?.resume()
                    if Task.isCancelled { self.cancel() }
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    /// The caller's task was cancelled: the run fails with `CancellationError`, and its data task ends.
    private func cancel() {
        let task: URLSessionDataTask? = lock.withLock {
            switch phase {
            case .asking(let waiter), .refusal(let waiter, _, _): phase = .failed(waiter, CancellationError())
            case .copying(let waiter, _, let handle):
                try? handle.close()
                phase = .failed(waiter, CancellationError())
            case .idle, .failed, .done: break
            }
            return self.task
        }
        task?.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    /// A cloud hub's two TLS challenges, as every hub session answers them (`HubSessions`).
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (disposition, credential) = HubSessions.handleChallenge(challenge)
        completionHandler(disposition, credential)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let disposition: URLSession.ResponseDisposition = lock.withLock {
            guard case .asking(let waiter) = phase else { return .cancel }
            guard let http = response as? HTTPURLResponse else {
                phase = .failed(waiter, HubError.invalidResponse)
                return .cancel
            }
            guard http.statusCode == 200 else {
                phase = .refusal(waiter, http, Data())
                return .allow
            }
            let free = FleetCopy.available(at: file.deletingLastPathComponent())
            if let refused = FleetCopy.room(length: http.expectedContentLength, free: free) {
                phase = .failed(waiter, refused)
                return .cancel
            }
            do {
                phase = .copying(waiter, http, try FileHandle(forWritingTo: file))
                return .allow
            } catch {
                phase = .failed(waiter, FleetCopyError.cannotKeep(error.localizedDescription))
                return .cancel
            }
        }
        completionHandler(disposition)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let stop: Bool = lock.withLock {
            switch phase {
            case .copying(let waiter, _, let handle):
                do { try handle.write(contentsOf: data) } catch {
                    try? handle.close()
                    phase = .failed(waiter, FleetCopyError.cannotKeep(error.localizedDescription))
                    return true
                }
            case .refusal(let waiter, let http, var words):
                if words.count + data.count <= 8192 { words.append(data) }
                phase = .refusal(waiter, http, words)
            case .idle, .asking, .failed, .done: break
            }
            return false
        }
        if stop { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let ending: (Waiter, Result<Answer, Error>)? = lock.withLock {
            defer { phase = .done; self.task = nil }
            switch phase {
            // A cloud hub's TLS that this app refused fails as that TLS failure, never as a cancel (C4-S1). A cancel of
            // the caller's own task is `.failed` with `CancellationError` by then (`cancel`).
            case .asking(let waiter):
                return (waiter, .failure(error.map { HubSessions.surfaced($0, url: task.originalRequest?.url) }
                                             ?? HubError.invalidResponse))
            case .copying(let waiter, let http, let handle):
                try? handle.close()
                return (waiter, error.map { .failure($0) } ?? .success((http, Data())))
            case .refusal(let waiter, let http, let words):
                return (waiter, error.map { .failure($0) } ?? .success((http, words)))
            case .failed(let waiter, let failure): return (waiter, .failure(failure))
            case .idle, .done: return nil
            }
        }
        if case let (waiter, result)? = ending { waiter.resume(with: result) }
    }
}
