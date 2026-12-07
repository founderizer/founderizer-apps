import Foundation
import SQLite3
import Darwin
import CryptoKit

/// A cache of one authenticated hub projection. A transaction owns both the rows and their cursor.
/// **The writer and the reads have a connection each** (Slice 1): the snapshots, the deltas and the blocks take the
/// writer's own (`writer`, under `lock`); every read takes the reads' connection (`Reader`, under its own lock), also a
/// reading's (`Version`). In WAL mode a read never waits for a write's commit, and a commit never waits for a read: each
/// read ends its transaction before it returns, so no read keeps a checkpoint from the log (`truncateLog`).
public final class ClientStateDB: @unchecked Sendable {
    public struct Cursor: Equatable, Sendable {
        public let db: String
        public let seq: Int64
        public init(db: String, seq: Int64) { self.db = db; self.seq = seq }
    }

    public enum Failure: Error { case file, sqlite(Int32), invalid, gap, boundary }
    public enum View: Sendable { case desktop, mobile }
    public let view: View
    private let writer: Connection
    private let lock = NSLock()
    /// The reads' connection, which each reading of this cache shares and keeps open (`Version`).
    let reader: Reader
    /// Shared lightweight metadata lock (never held across SQLite I/O or transactions): guards `heldCursor`,
    /// `historyWrites`, and `_boardReads` so reads never wait on the writer's transaction `lock`.
    private let metaLock = NSLock()
    /// **The cursor of the rows that the file holds**, kept at each commit and rollback of the writer (`cursor()`): no
    /// SQL and no wait for the writer.
    private var heldCursor: Cursor?
    /// Bumped under `metaLock` right after each writer commit of the older blocks (`history`): the board's cards of the
    /// older blocks (`historyCards`) and named older rows (`olderTasks`, `olderMessages`) stay valid while it stays the same.
    private var historyWrites = 0
    /// The board's readings that this cache made (`boardReading`): the check that a store makes one for each reading.
    private var _boardReads = 0
    var boardReads: Int { metaLock.withLock { _boardReads } }
    /// The board's cards of the older blocks (their tasks that are no routine result, each with whether it is a simple
    /// open task), decoded once for each `historyWrites` (`historyCards`), under `cardsLock`, with the number of cards
    /// that it decoded in all.
    private var cards: (writes: Int, rows: [OlderCard])?
    private var _cardDecodes = 0
    var cardDecodes: Int { cardsLock.withLock { _cardDecodes } }
    private let cardsLock = NSLock()
    /// The older tasks and messages that the board's readings named by key (`olderTasks`, `olderMessages`), each read
    /// and decoded once for each `historyWrites`, under `cardsLock`, with the keys that it looked for: a key that the
    /// older blocks do not hold is looked for once too.
    private var namedOlder = NamedOlder(writes: -1)
    /// For a test: how many older rows are kept in memory right now (`cards` and `namedOlder`).
    var cachedOlderCount: Int {
        cardsLock.withLock { (cards?.rows.count ?? 0) + namedOlder.tasks.rows.count + namedOlder.messages.rows.count }
    }
    /// What `Connection.run` did while a check records it (`recordingReads`), else nil: each statement, the SQLite steps
    /// of all of them (`SQLITE_STMTSTATUS_VM_STEP`), and the board's decodes (`noteDecodes`). The `Version` reads pass
    /// `record: false` and are not recorded (reader B of R24, its Could 5).
    struct Recording { var statements: [String] = [], steps = 0, decodes = 0 }
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var active: Recording?
        var isActive: Bool { lock.withLock { active != nil } }
        func start() { lock.withLock { active = Recording() } }
        func finish() -> Recording {
            lock.withLock {
                defer { active = nil }
                return active ?? Recording()
            }
        }
        func note(sql: String, steps: Int) {
            lock.withLock {
                guard active != nil else { return }
                active?.statements.append(sql)
                active?.steps += steps
            }
        }
        func note(decodes: Int) { lock.withLock { active?.decodes += decodes } }
    }
    private let recorder: Recorder
    /// A checkpoint that readers kept from ending (`truncateLog`): the next write or `settle` tries it again, so that
    /// no frame of the log keeps a row that a snapshot replaced.
    private var truncatePending = false
    /// **How many times a reading of this cache was asked for a whole list** (`Version.complete`). A delta, a lookup by
    /// id and a narrow read (`Version.one`, `Version.matching`) add none (R24b): a test reads it to prove that.
    public var completeLoads: Int { loads.value }
    private let loads = Count()
    /// How many times a chat's page or count was read from SQLite (`chatPage`, `chatPageTyped`, `chatCount`): a test
    /// reads it to prove that a timeline reads each once (`ChatTimeline`).
    var chatReads: Int { chats.value }
    private let chats = Count()
    final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }
    /// On the iPhone, the class of each file that SQLite makes, the log and its index too: the class of every other
    /// state file of the app.
    #if os(iOS)
    static let protection = SQLITE_OPEN_FILEPROTECTION_COMPLETE
    #else
    static let protection: Int32 = 0
    #endif

    private enum Kind: String, CaseIterable {
        case tasks, messages, reports, needs, agents, notes, permissions, steers, holds, outcomes, goals, responsibilities
        var table: String {
            switch self {
            case .messages, .reports: "rows"
            case .tasks, .agents, .needs: rawValue
            default: "related"
            }
        }
        var identity: String {
            switch self { case .messages: "request_id"; case .agents: "name"; default: "id" }
        }
    }

    public static func file(for hub: URL, in folder: URL) -> URL {
        let digest = SHA256.hash(data: Data(hub.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent("state-" + digest, isDirectory: true).appendingPathComponent("client.sqlite")
    }

    public init(file: URL, view: View = .desktop) throws {
        self.view = view
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        #if os(iOS)
        // Before the first file: a file that SQLite makes later (`-wal`, `-shm`) takes its folder's class.
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: folder.path)
        #endif
        let fd = open(file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.file }
        defer { close(fd) }
        guard fchmod(fd, 0o600) == 0 else { throw Failure.file }
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
        #endif
        let recorder = Recorder()
        let writer = try Connection(file: file, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX | Self.protection,
                                    recorder: recorder)
        // secure_delete: a row that a snapshot replaces leaves no copy in the file's free pages, as the hub's own
        // records do (a text that was masked later, a deleted message); truncateLog takes it out of the log. A sort or
        // a temporary index stays in memory: no temporary file holds a row.
        try writer.exec("""
            PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA cache_size=-8192; PRAGMA temp_store=MEMORY;
            PRAGMA secure_delete=ON;
            """)
        try writer.exec("CREATE TABLE IF NOT EXISTS meta(db_id TEXT NOT NULL, seq INTEGER NOT NULL, head TEXT NOT NULL)")
        for table in ["tasks", "needs", "agents", "rows", "related"] {
            try writer.exec("""
                CREATE TABLE IF NOT EXISTS \(table)(
                  kind TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL,
                  position INTEGER NOT NULL, PRIMARY KEY(kind,key)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS \(table)_order ON \(table)(kind,position,key)
                """)
        }
        try writer.exec("""
            CREATE TABLE IF NOT EXISTS history(kind TEXT NOT NULL, key TEXT NOT NULL, block INTEGER NOT NULL,
                value TEXT NOT NULL, position INTEGER NOT NULL, PRIMARY KEY(kind,key)) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS history_block ON history(kind,block);
            CREATE INDEX IF NOT EXISTS history_chat ON history(
                coalesce(value->>'$.recipient',value->>'$.agent','manager'),(value->>'$.created') DESC,kind DESC,key DESC)
                WHERE kind IN ('messages','reports');
            CREATE INDEX IF NOT EXISTS history_board ON history((value->>'$.state'),position DESC) WHERE kind='tasks';
            CREATE TABLE IF NOT EXISTS history_heads(kind TEXT PRIMARY KEY,mark TEXT NOT NULL) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS block_marks(kind TEXT NOT NULL, block INTEGER NOT NULL, mark TEXT NOT NULL,
                PRIMARY KEY(kind,block)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS epochs(kind TEXT PRIMARY KEY, n INTEGER NOT NULL) WITHOUT ROWID;
            """)
        try writer.exec("""
            CREATE INDEX IF NOT EXISTS chat_window ON rows(
              coalesce(value->>'$.recipient',value->>'$.agent','manager'), (value->>'$.created') DESC, kind DESC, key DESC);
            CREATE INDEX IF NOT EXISTS board_page ON tasks((value->>'$.state'),position DESC);
            CREATE INDEX IF NOT EXISTS open_needs ON needs(position DESC)
              WHERE value->>'$.answered' IS NULL AND value->>'$.answer' IS NULL;
            """)
        for table in ["rows", "history"] {
            try writer.exec("""
                CREATE INDEX IF NOT EXISTS \(table)_latest_report ON \(table)(coalesce(value->>'$.agent','manager'),position DESC)
                  WHERE kind='reports';
                CREATE INDEX IF NOT EXISTS \(table)_latest_message ON \(table)(coalesce(value->>'$.recipient','manager'),
                  (value->>'$.created') DESC,key DESC) WHERE kind='messages';
                CREATE INDEX IF NOT EXISTS \(table)_reply ON \(table)(coalesce(value->>'$.agent','manager'),value->>'$.in_reply_to',
                  (value->>'$.created')) WHERE kind='reports';
                """)
        }
        try writer.exec(Self.needsIndexes)
        try writer.exec(Self.boardIndexes)
        try writer.exec(Self.narrowIndexes)
        // The counts that SQLite keeps (R24, `keptCountsMake`): a REPLACE of an older block's row fires its delete
        // trigger only with recursive triggers, which nothing else here has.
        try writer.exec("PRAGMA recursive_triggers=ON")
        if try writer.run("SELECT 1 FROM sqlite_master WHERE type='trigger' AND name=?", [.text(Self.keptCountsMark)], record: false) == 0 {
            // the triggers of any earlier set of counts go too, by their names' form
            var earlier: [String] = []
            try writer.run("""
                SELECT name FROM sqlite_master WHERE type='trigger' AND (name LIKE 'kept_counts_%' OR name LIKE 'board_folded_%')
                """, record: false) { earlier.append(String(decoding: Self.bytes($0), as: UTF8.self)) }
            try writer.exec("BEGIN IMMEDIATE")
            do {
                for name in earlier { try writer.exec("DROP TRIGGER IF EXISTS \"\(name)\"") }
                try writer.exec(Self.keptCountsDrop)
                try writer.exec(Self.keptCountsMake)
                try writer.exec("COMMIT")
            } catch {
                try? writer.exec("ROLLBACK")
                throw error
            }
        }
        self.recorder = recorder
        self.writer = writer
        // After the schema, WAL mode, and kept-counts triggers: the reads' connection opens a file that has all of them.
        reader = try Reader(file: file, recorder: recorder)
        heldCursor = try Self.storedCursor(writer)
    }

    /// **The narrow reads of a reading** (`Version.matching`): the rows of one kind whose field is one value, such as a
    /// task's subtasks or the messages that answer one request. Each has a partial index on the window's table and on
    /// the older blocks, so the query names its kind as a literal; no other field is read this way. The tasks of an owner
    /// take the board's index (`boardIndexes`).
    static let narrow: [(kind: String, field: String)] = [("tasks", "parent"), ("tasks", "owner"), ("notes", "task"),
        ("permissions", "task"), ("messages", "need_id"), ("messages", "about.task"), ("messages", "about.job"),
        ("reports", "in_reply_to"), ("reports", "turn")]
    static let narrowIndexes = narrow.filter { $0.field != "owner" }.flatMap { kind, field in
        [Kind(rawValue: kind)!.table, "history"].map { table in
            "CREATE INDEX IF NOT EXISTS \(narrowIndex(table, kind: kind, field: field)) ON \(table)((value->>'$.\(field)'),position) WHERE kind='\(kind)';"
        }
    }.joined(separator: "\n")

    /// The name of the index of one narrow read on `table`. **A narrow read names it** (`INDEXED BY`): each table is
    /// `WITHOUT ROWID` on `(kind,key)`, and with no statistics SQLite took that key's `kind=?` over a partial index of the
    /// field, and read every row of the kind.
    static func narrowIndex(_ table: String, kind: String, field: String) -> String {
        field == "owner" ? "\(table)_board_owner" : "\(table)_\(kind)_" + field.replacingOccurrences(of: ".", with: "_")
    }

    private func exec(_ sql: String) throws { try writer.exec(sql) }

    enum Arg { case text(String), integer(Int64), double(Double), json(Data) }

    @discardableResult
    private func run(_ sql: String, _ args: [Arg] = [], record: Bool = true, row: (OpaquePointer) throws -> Void = { _ in }) throws -> Int {
        try writer.run(sql, args, record: record, row: row)
    }

    /// **One SQLite connection with its prepared statements** (Slice 1): each statement is prepared once and kept, at most
    /// `capacity`, and the one that waited longest goes first. After each use a statement is reset and its arguments
    /// cleared, so a kept statement holds no read open (a read held between calls keeps every checkpoint from the log)
    /// and no copy of a row or of an argument, a snapshot's text included. Its owner runs one use at a time
    /// (`ClientStateDB.lock`, `Reader`).
    final class Connection {
        static let capacity = 96
        let handle: OpaquePointer
        private let recorder: Recorder?
        private final class Statement {
            let pointer: OpaquePointer
            var used: UInt64
            var busy = true
            init(_ pointer: OpaquePointer, used: UInt64) { self.pointer = pointer; self.used = used }
        }
        private var statements: [String: Statement] = [:]
        private var clock: UInt64 = 0

        init(file: URL, flags: Int32, recorder: Recorder? = nil) throws {
            var pointer: OpaquePointer?
            let rc = sqlite3_open_v2(file.path, &pointer, flags, nil)
            guard rc == SQLITE_OK, let pointer else {
                sqlite3_close(pointer)
                throw Failure.sqlite(rc)
            }
            handle = pointer
            self.recorder = recorder
        }

        /// Each kept statement first: SQLite closes no connection that still has one.
        deinit {
            for statement in statements.values { sqlite3_finalize(statement.pointer) }
            statements.removeAll()
            sqlite3_close(handle)
        }

        func exec(_ sql: String) throws {
            let rc = sqlite3_exec(handle, sql, nil, nil, nil)
            guard rc == SQLITE_OK else { throw Failure.sqlite(rc) }
        }

        /// The end of a read transaction: its commit, else its rollback, so that the next read can begin.
        func end() {
            if sqlite3_exec(handle, "COMMIT", nil, nil, nil) != SQLITE_OK { sqlite3_exec(handle, "ROLLBACK", nil, nil, nil) }
        }

        /// `body` in one read transaction (one state of the file, whatever another connection commits meanwhile), which
        /// ends before this returns.
        func snapshot<T>(_ body: () throws -> T) throws -> T {
            try exec("BEGIN")
            defer { end() }
            return try body()
        }

        /// Uncached `EXPLAIN QUERY PLAN` for tests: never records and never evicts cached statements.
        func explain(_ sql: String) throws -> [String] {
            var statement: OpaquePointer?
            let rc = sqlite3_prepare_v2(handle, "EXPLAIN QUERY PLAN " + sql, -1, &statement, nil)
            guard rc == SQLITE_OK, let statement else {
                sqlite3_finalize(statement)
                throw Failure.sqlite(rc)
            }
            defer { sqlite3_finalize(statement) }
            var lines: [String] = []
            while true {
                let step = sqlite3_step(statement)
                if step == SQLITE_DONE { return lines }
                guard step == SQLITE_ROW else { throw Failure.sqlite(step) }
                lines.append(String(decoding: ClientStateDB.bytes(statement, 3), as: UTF8.self))
            }
        }

        @discardableResult
        func run(_ sql: String, _ args: [Arg] = [], record: Bool = true, row: (OpaquePointer) throws -> Void = { _ in }) throws -> Int {
            let (statement, kept) = try take(sql)
            defer {
                // Always reset the VM step counter (`resetFlg = 1`) so cached statements start from 0 on their next use.
                _ = sqlite3_stmt_status(statement, SQLITE_STMTSTATUS_VM_STEP, 1)
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                if let kept { kept.busy = false } else { sqlite3_finalize(statement) }
            }
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            var rc = SQLITE_OK
            for (i, argument) in args.enumerated() {
                let at = Int32(i + 1)
                switch argument {
                case .integer(let value): rc = sqlite3_bind_int64(statement, at, value)
                case .double(let value): rc = sqlite3_bind_double(statement, at, value)
                case .text(let value):
                    rc = value.withCString { sqlite3_bind_text(statement, at, $0, Int32(value.utf8.count), copy) }
                case .json(let bytes):
                    rc = bytes.withUnsafeBytes {
                        sqlite3_bind_text64(statement, at, $0.bindMemory(to: CChar.self).baseAddress,
                                            UInt64($0.count), copy, UInt8(SQLITE_UTF8))
                    }
                }
                guard rc == SQLITE_OK else { throw Failure.sqlite(rc) }
            }
            var count = 0
            while true {
                rc = sqlite3_step(statement)
                if rc == SQLITE_DONE {
                    let steps = Int(sqlite3_stmt_status(statement, SQLITE_STMTSTATUS_VM_STEP, 1))
                    if record, let recorder, recorder.isActive { recorder.note(sql: sql, steps: steps) }
                    return count
                }
                guard rc == SQLITE_ROW else { throw Failure.sqlite(rc) }
                try row(statement)
                count += 1
            }
        }

        /// The first column of each row.
        func rows(_ sql: String, _ args: [Arg] = [], record: Bool = true) throws -> [Data] {
            var rows: [Data] = []
            try run(sql, args, record: record) { rows.append(ClientStateDB.bytes($0)) }
            return rows
        }

        /// The kept statement of `sql` (prepared now at its first use), or one of its own that goes after this use: the
        /// same statement is in use (a read inside a row of another), or every kept one is.
        private func take(_ sql: String) throws -> (OpaquePointer, Statement?) {
            clock &+= 1
            if let kept = statements[sql], !kept.busy {
                kept.busy = true
                kept.used = clock
                return (kept.pointer, kept)
            }
            var pointer: OpaquePointer?
            let rc = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &pointer, nil)
            guard rc == SQLITE_OK, let pointer else {
                sqlite3_finalize(pointer)
                throw Failure.sqlite(rc)
            }
            guard statements[sql] == nil else { return (pointer, nil) }
            if statements.count >= Self.capacity,
               let oldest = statements.filter({ !$0.value.busy }).min(by: { $0.value.used < $1.value.used }) {
                sqlite3_finalize(oldest.value.pointer)
                statements[oldest.key] = nil
            }
            guard statements.count < Self.capacity else { return (pointer, nil) }
            let kept = Statement(pointer, used: clock)
            statements[sql] = kept
            return (pointer, kept)
        }
    }

    /// **The reads' own connection** (Slice 1), which the cache and each reading of it share (`Version`) and keep open:
    /// read only, in WAL mode, with a page cache of its own, so it never waits for the writer's commit or checkpoint, and
    /// each `Version` costs no open and no read of the schema. One read at a time, under `lock`; each ends its
    /// transaction before it returns.
    final class Reader: @unchecked Sendable {
        private let lock = NSLock()
        private let connection: Connection

        init(file: URL, recorder: Recorder) throws {
            connection = try Connection(file: file, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | ClientStateDB.protection,
                                        recorder: recorder)
            #if os(iOS)
            // No map of the file on the iPhone: a locked phone takes its class's key away, and a page of a map faults.
            try connection.exec("PRAGMA cache_size=-4096; PRAGMA temp_store=MEMORY; PRAGMA query_only=ON;")
            #else
            try connection.exec("""
                PRAGMA cache_size=-16384; PRAGMA temp_store=MEMORY; PRAGMA mmap_size=134217728; PRAGMA query_only=ON;
                """)
            #endif
            // A read that begins at the moment the writer's checkpoint resets the log waits for it, and does not fail.
            sqlite3_busy_timeout(connection.handle, 2_000)
        }

        /// `body` with the connection, under the lock. A transaction that an earlier read left open ends first.
        func read<T>(_ body: (Connection) throws -> T) rethrows -> T {
            try lock.withLock {
                if sqlite3_get_autocommit(connection.handle) == 0 { connection.end() }
                return try body(connection)
            }
        }

        /// `body` in one read transaction: one state of the cache, whatever the writer commits meanwhile.
        func snapshot<T>(_ body: (Connection) throws -> T) throws -> T {
            try read { connection in try connection.snapshot { try body(connection) } }
        }
    }

    private func transaction<T>(movesCursor: Bool = false, onCommit: () -> Void = {}, _ body: () throws -> T) throws -> T {
        try lock.withLock {
            try exec("BEGIN IMMEDIATE")
            do {
                let value = try body()
                try exec("COMMIT")
                if movesCursor { keepCursor() }
                onCommit()
                if truncatePending { truncateLog() }
                return value
            } catch {
                try? exec("ROLLBACK")
                if movesCursor { keepCursor() }
                throw error
            }
        }
    }

    /// Under `lock`: the cursor that the file holds now, for `cursor()`.
    private func keepCursor() {
        let held = try? Self.storedCursor(writer)
        metaLock.withLock { heldCursor = held }
    }

    /// Under `lock`, right after a commit that changed `history` or `mask`: advance `historyWrites` so any reader that
    /// starts after the commit sees the new generation immediately.
    private func bumpHistoryWrites() {
        metaLock.withLock { historyWrites += 1 }
    }

    /// Under `lock` inside an active SQLite write transaction: atomically advance the persisted monotonic epoch `kind`
    /// (`"history"` on any history/mask write; `"version"` on destructive/mask/overwrite transitions) so WAL readers
    /// observe epoch updates in the exact same committed snapshot as `history` and `meta` (CLI-06).
    private func bumpEpoch(_ kind: String) throws {
        try run("INSERT INTO epochs VALUES(?,1) ON CONFLICT(kind) DO UPDATE SET n=n+1", [.text(kind)], record: false)
    }

    private static func storedEpoch(_ connection: Connection, kind: String) throws -> Int64 {
        var n: Int64 = 0
        try connection.run("SELECT n FROM epochs WHERE kind=?", [.text(kind)], record: false) {
            n = sqlite3_column_int64($0, 0)
        }
        return n
    }

    /// Outside `lock`, after a commit that cleared or changed `history`: drop decoded older rows from RAM immediately
    /// (preserving mask hygiene without nesting `cardsLock` inside the writer `lock`).
    private func clearOlderCache() {
        let current = metaLock.withLock { historyWrites }
        cardsLock.withLock {
            if cards?.writes != current { cards = nil }
            if namedOlder.writes != current { namedOlder = NamedOlder(writes: -1) }
        }
    }

    /// Under `lock`: every frame of the log into the file, and the log cut to nothing. A read that runs at that moment
    /// keeps it from ending; then it waits for the next write or `settle`.
    private func truncateLog() {
        var busy: Int64 = 1
        _ = try? run("PRAGMA wal_checkpoint(TRUNCATE)") { busy = sqlite3_column_int64($0, 0) }
        truncatePending = busy != 0
    }

    /// The store calls this after a reading: a checkpoint that a snapshot left pending, because a read ran at its
    /// commit, ends now. True when no frame waits.
    @discardableResult public func settle() -> Bool {
        lock.withLock {
            if truncatePending { truncateLog() }
            return !truncatePending
        }
    }

    /// For a test: `body` while the writer holds its lock and an open write that moves the cursor, which it then undoes.
    func whileWriting<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock {
            try exec("BEGIN IMMEDIATE")
            defer { try? exec("ROLLBACK") }
            try exec("UPDATE meta SET seq=seq+1000")
            return try body()
        }
    }

    /// The rows of one reading (its cursor), for a view or an outstanding command that still holds that HubState while
    /// the writer takes the next one. **It holds no read open between its reads**: a read held for the life of a
    /// reading keeps every checkpoint from the log, so the log grows with each commit and keeps the frames of the rows
    /// that a snapshot replaced (a text that new logins mask). Each read is one short transaction of the reads'
    /// connection (`Reader`), which every reading shares and keeps open while it lives.
    ///
    /// **A reading stays whole after the cache takes a later cursor** (R24b): the store writes the next delta, then holds
    /// the reading on screen up to nine seconds while he scrolls (`FleetStore.readingsRest`), and its views still draw
    /// a task by its number, its notes and the badges of his messages. A delta writes the window's tables alone and no
    /// row of an older block, and a moved boundary of the blocks is a snapshot (`applyDelta`, `Failure.boundary`). So
    /// while the cache holds a later cursor of the same database and logins (`mask`), the older blocks are still this
    /// reading's, and its window is the one that it holds in memory (`Window`): a read then takes the blocks' rows whose
    /// key is in no row of that window, and adds the window's own. Another database or logins, an earlier cursor, or a
    /// read with no window throws `gap`, and its caller keeps the reading's own window.
    public final class Version: @unchecked Sendable {
        private let reader: Reader
        private let cursor: Cursor
        private let loads: Count
        /// The logins' mark of this reading's snapshot (`mask`), which a read at a later cursor must find unchanged.
        private let mask: String?
        /// Persisted SQLite `"version"` epoch observed in the same WAL snapshot as `cursor` and `mask` (CLI-06).
        private let epoch: Int64
        fileprivate init(reader: Reader, cursor: Cursor, loads: Count) throws {
            self.reader = reader
            self.cursor = cursor
            self.loads = loads
            let opened: (mask: String?, epoch: Int64) = try reader.read { connection in
                try Version.transaction(connection, cursor) { seq in
                    guard seq == cursor.seq else { throw Failure.gap }
                    return (try ClientStateDB.heldMask(connection),
                            try ClientStateDB.storedEpoch(connection, kind: "version"))
                }
            }
            mask = opened.mask
            epoch = opened.epoch
        }

        /// Under the reader's lock: `body` in one read transaction, which ends before it returns, with the number of the
        /// cursor that the cache holds for this reading's database (nil: it holds another).
        private static func transaction<T>(_ connection: Connection, _ cursor: Cursor, _ body: (Int64?) throws -> T) throws -> T {
            guard (try? connection.exec("BEGIN")) != nil else { throw Failure.gap }
            defer { connection.end() }
            var seq: Int64?
            try connection.run("SELECT seq FROM meta WHERE db_id=?", [.text(cursor.db)], record: false) { seq = sqlite3_column_int64($0, 0) }
            return try body(seq)
        }

        /// Under the reader's lock: `body` in one read transaction; `exact` when the cache holds this cursor, else it
        /// holds a later one of the same database and logins (only then is the header read for its `mask`). Any other
        /// cursor, or any destructive/mask history epoch change in SQLite, throws `gap`.
        private func read<T>(_ body: (_ connection: Connection, _ exact: Bool) throws -> T) throws -> T {
            try reader.read { connection in
                try Self.transaction(connection, cursor) { seq in
                    guard let seq, seq >= cursor.seq,
                          try ClientStateDB.storedEpoch(connection, kind: "version") == epoch,
                          try seq == cursor.seq || ClientStateDB.heldMask(connection) == mask
                    else { throw Failure.gap }
                    return try body(connection, seq == cursor.seq)
                }
            }
        }

        /// The unpaged arrays exposed by HubState are decoded only if their caller asks for the entire
        /// list. The old and current halves never coexist as two decoded arrays.
        func complete<Row: Decodable>(_ type: Row.Type, kind name: String, window: Window<Row>? = nil) throws -> [Row] {
            guard let kind = Kind(rawValue: name) else { throw Failure.invalid }
            loads.add()
            return try values(Row.self, """
                SELECT value FROM (SELECT value,key,position FROM \(kind.table) WHERE kind=?1 UNION ALL
                    SELECT h.value,h.key,h.position FROM history h WHERE h.kind=?1 AND
                    NOT EXISTS(SELECT 1 FROM \(kind.table) t WHERE t.kind=h.kind AND t.key=h.key))
                ORDER BY \(Self.order(kind))
                """, [.text(name)], older: Self.older(kind, "kind=?1", keys: 2), window: window)
        }

        /// **One row of this reading by its key**: the window's row, else its copy in an older block, as `complete` has
        /// it. Two reads of a primary key, never the whole list (`CursorList.row`).
        func one<Row: Decodable>(_ type: Row.Type, kind name: String, key: String, window: Window<Row>? = nil) throws -> Row? {
            guard let kind = Kind(rawValue: name) else { throw Failure.invalid }
            return try values(Row.self, """
                SELECT value FROM \(kind.table) WHERE kind=?1 AND key=?2 UNION ALL
                SELECT value FROM history WHERE kind=?1 AND key=?2 LIMIT 1
                """, [.text(name), .text(key)], older: Self.older(kind, "kind=?1 AND key=?2", keys: 3), window: window,
                matches: { window?.key($0) == key }).first
        }

        /// **The rows of one kind whose `field` is `value`**, as `complete` has them and in its order (a window row wins
        /// over its copy in a block), by the index of that field (`ClientStateDB.narrow`): never the whole list.
        /// `limit` 1: whether there is one. `matches`: which rows of `window` have that value.
        func matching<Row: Decodable>(_ type: Row.Type, kind name: String, field: String, value: Arg, limit: Int = .max,
                                      window: Window<Row>?, matches: (Row) -> Bool) throws -> [Row] {
            let sql = try Self.narrowSQL(kind: name, field: field)
            return try values(Row.self, sql.exact, [value, .integer(Int64(limit))], older: sql.older,
                              window: window, matches: matches, limit: limit)
        }

        /// The statements of a narrow read: at the reading's cursor, and at a later one with the window's keys (`older`).
        /// Each half names its index (`ClientStateDB.narrowIndex`).
        static func narrowSQL(kind name: String, field: String) throws -> (exact: String, older: String) {
            guard let kind = Kind(rawValue: name), ClientStateDB.narrow.contains(where: { $0.kind == name && $0.field == field })
            else { throw Failure.invalid }
            let condition = "kind='\(name)' AND value->>'$.\(field)'=?1"
            let window = ClientStateDB.narrowIndex(kind.table, kind: name, field: field)
            let history = ClientStateDB.narrowIndex("history", kind: name, field: field)
            return ("""
                SELECT value FROM (SELECT value,key,position FROM \(kind.table) INDEXED BY \(window) WHERE \(condition) UNION ALL
                    SELECT value,key,position FROM history h INDEXED BY \(history) WHERE \(condition) AND
                    NOT EXISTS(SELECT 1 FROM \(kind.table) t WHERE t.kind=h.kind AND t.key=h.key))
                ORDER BY \(order(kind)) LIMIT ?2
                """, older(kind, condition, keys: 3, index: history) + " LIMIT ?2")
        }

        /// Whether this reading has a row of `kind`: the first of either table, with no decode.
        func exists<Row>(_ type: Row.Type, kind name: String, window: Window<Row>? = nil) throws -> Bool {
            guard let kind = Kind(rawValue: name) else { throw Failure.invalid }
            return try read { connection, exact in
                if exact {
                    return try connection.run("""
                        SELECT 1 FROM \(kind.table) WHERE kind=?1 UNION ALL SELECT 1 FROM history WHERE kind=?1 LIMIT 1
                        """, [.text(name)], record: false) > 0
                }
                guard let window else { throw Failure.gap }
                return try !window.rows.isEmpty || connection.run(Self.older(kind, "kind=?1", keys: 2) + " LIMIT 1",
                                                                  [.text(name), .json(window.keys)], record: false) > 0
            }
        }

        private static func order(_ kind: Kind) -> String { kind == .messages ? "(value->>'$.created'),key" : "position,key" }

        /// The rows of the older blocks with `condition` whose key is in no row of the reading's window (argument
        /// number `keys`, `Window.keys`), in the list's order: the part of a reading that the cache still holds at a
        /// later cursor (`read`). `index`: the index that a narrow read names.
        private static func older(_ kind: Kind, _ condition: String, keys: Int, index: String? = nil) -> String {
            let table = index.map { "history INDEXED BY \($0)" } ?? "history"
            return "SELECT value FROM \(table) WHERE \(condition) AND key NOT IN (SELECT value FROM json_each(?\(keys))) ORDER BY \(order(kind))"
        }

        /// The decoded rows of one read of this reading: `sql` at its cursor; at a later cursor, the rows of `older`
        /// (with the keys of `window` as its last argument) and the rows of `window` that `matches`, in the list's order
        /// and at most `limit`.
        private func values<Row: Decodable>(_ type: Row.Type, _ sql: String, _ args: [Arg], older: String,
                                            window: Window<Row>?, matches: (Row) -> Bool = { _ in true },
                                            limit: Int = .max) throws -> [Row] {
            try read { connection, exact in
                var values: [Row] = []
                let decoder = JSONDecoder()
                func decode(_ stmt: OpaquePointer) throws {
                    values.append(try decoder.decode(Row.self, from: ClientStateDB.bytes(stmt)))
                }
                if exact {
                    try connection.run(sql, args, record: false, row: decode)
                    return values
                }
                guard let window else { throw Failure.gap }
                try connection.run(older, args + [.json(window.keys)], record: false, row: decode)
                return Array((window.rows.filter(matches) + values).sorted(by: window.before).prefix(limit))
            }
        }
    }

    /// **The window that a reading holds in memory** (`CursorList`), for its reads once the cache holds a later cursor
    /// (`Version`): its rows, the key of each in the cache (`key`), and the order of the list (`before`, as
    /// `Version.order` has it).
    final class Window<Row>: @unchecked Sendable {
        let rows: [Row]
        let key: (Row) -> String
        let before: (Row, Row) -> Bool
        private let lock = NSLock()
        private var made: Data?
        init(_ rows: [Row], key: @escaping (Row) -> String, before: @escaping (Row, Row) -> Bool) {
            self.rows = rows
            self.key = key
            self.before = before
        }
        /// The keys of its rows, a JSON array, made at the first read that needs them.
        var keys: Data {
            lock.withLock {
                if let made { return made }
                let keys = (try? JSONSerialization.data(withJSONObject: rows.map(key))) ?? Data("[]".utf8)
                made = keys
                return keys
            }
        }
    }

    public func version(_ cursor: Cursor) throws -> Version {
        try Version(reader: reader, cursor: cursor, loads: loads)
    }

    /// For a test: the plan of each statement of the narrow read of `kind` by `field` (`Version.narrowSQL`).
    func narrowPlans(kind: String, field: String) throws -> [String] {
        let sql = try Version.narrowSQL(kind: kind, field: field)
        return try reader.read { connection in
            try [sql.exact, sql.older].flatMap { try connection.explain($0) }
        }
    }

    static func bytes(_ stmt: OpaquePointer, _ column: Int32 = 0) -> Data {
        guard let pointer = sqlite3_column_text(stmt, column) else { return Data() }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(stmt, column)))
    }

    private static func storedCursor(_ connection: Connection) throws -> Cursor? {
        var cursor: Cursor?
        try connection.run("SELECT db_id,seq FROM meta", record: false) {
            cursor = Cursor(db: String(decoding: Self.bytes($0), as: UTF8.self), seq: sqlite3_column_int64($0, 1))
        }
        return cursor
    }

    private func readCursor() throws -> Cursor? { try Self.storedCursor(writer) }

    /// The cursor of the rows that the cache holds: the one that the last commit left, from memory (`heldCursor`).
    public func cursor() throws -> Cursor? { metaLock.withLock { heldCursor } }

    /// The committed cursor from the WAL `reader` connection (`record: false`), closing the microsecond race between
    /// SQLite `COMMIT` and `keepCursor()` for `boardReading`'s final cursor guard.
    func committedCursor() throws -> Cursor? { try reader.read { try Self.storedCursor($0) } }

    /// The committed `"history"` epoch from SQLite WAL (`record: false`), used by `boardReading` to detect concurrent
    /// history writes (`putBlock`, `removeBlocks`, mask clears) without post-commit races (CLI-06).
    func committedHistoryEpoch() throws -> Int64 { try reader.read { try Self.storedEpoch($0, kind: "history") } }

    /// Atomically reads committed cursor and `"history"` epoch in one WAL read transaction (`record: false`).
    func committedCursorAndHistoryEpoch() throws -> (cursor: Cursor?, epoch: Int64) {
        try reader.snapshot { (try Self.storedCursor($0), try Self.storedEpoch($0, kind: "history")) }
    }

    private func includes(_ kind: Kind) -> Bool {
        view == .desktop || [.tasks, .needs, .agents, .holds, .outcomes].contains(kind)
    }

    /// Keep the rows as JSON text in SQLite. json_each visits the snapshot's arrays without constructing
    /// a Swift dictionary or a Swift model for each historical task and message.
    public func applySnapshot(_ data: Data) throws {
        var cleared = false
        try transaction(movesCursor: true, onCommit: { if cleared { self.bumpHistoryWrites() } }) {
            let previous = try readCursor()?.db
            let previousMask = try storedMask()
            // Its rows go in with no trigger. The kept counts lose the old window's share here and get the new one's
            // at the end (`windowShare`), so a snapshot that keeps the older blocks reads only their rows of the window's
            // keys, each by its primary key (readers A and B of R24).
            try exec(Self.keptCountsDrop)
            try exec(Self.windowShare(-1))
            try exec("DELETE FROM meta")
            for table in ["tasks", "rows", "needs", "agents", "related"] { try exec("DELETE FROM \(table)") }
            // Keep each list's presence (including a missing optional field), and its place in the object.
            // Replace its array with [] so the header never holds a second copy of the indexed rows.
            let kinds = Kind.allCases.filter(includes)
            var header: [String: Any] = [:]
            try run("SELECT key,type,CASE WHEN type IN ('array','object') THEN value ELSE json_quote(value) END FROM json_each(?)",
                    [.json(data)]) { stmt in
                let field = String(decoding: Self.bytes(stmt), as: UTF8.self)
                if let kind = Kind(rawValue: field), kinds.contains(kind),
                   String(decoding: Self.bytes(stmt, 1), as: UTF8.self) == "array" {
                    header[field] = [Any]()
                    let pos = kind == .agents ? "CAST(key AS INTEGER)" : "coalesce(value->>'$.id',key)"
                    try run("""
                        INSERT INTO \(kind.table)(kind,key,value,position)
                        SELECT ?,value->>'$.\(kind.identity)',value,\(pos) FROM json_each(?)
                        """, [.text(field), .json(Self.bytes(stmt, 2))])
                } else {
                    switch String(decoding: Self.bytes(stmt, 1), as: UTF8.self) {
                    case "true": header[field] = true
                    case "false": header[field] = false
                    default: header[field] = try JSONSerialization.jsonObject(with: Self.bytes(stmt, 2), options: .fragmentsAllowed)
                    }
                }
            }
            guard let db = header["db"] as? String, !db.isEmpty, let seq = Self.sequence(header["seq"]) else {
                throw Failure.invalid
            }
            // The rows of older blocks stay valid across a snapshot of the same database and logins: a reset for a
            // full journal, a new process of the hub or a periodic resync keeps them. Another database, or logins
            // that mask more or less (`mask`, absent from an older hub), takes them out.
            let mask = header["mask"] as? String
            cleared = previous != db || mask == nil || previousMask != mask
            if cleared {
                try exec("DELETE FROM history; DELETE FROM block_marks; DELETE FROM history_heads")
                try bumpEpoch("history")
                try bumpEpoch("version")
            }
            header.removeValue(forKey: "reset")
            // with the older blocks gone the counts are the window's alone, counted again; else the new window's share
            try exec(cleared ? Self.keptCountsMake : Self.windowShare(1) + Self.keptCountsTriggersMake)
            try run("INSERT INTO meta VALUES (?,?,?)", [.text(db), .integer(seq), .json(try Self.json(header))])
            truncatePending = true      // the rows of the replaced snapshot: out of the log at the commit
        }
        // and no decoded row of them out of memory, as soon as the commit took them from the file
        if cleared { clearOlderCache() }
    }

    /// The logins' mark of the held snapshot (`mask`), or nil.
    private func storedMask() throws -> String? { try Self.heldMask(writer) }

    /// In a transaction of `connection`: the logins' mark of the snapshot that the cache holds, or nil.
    private static func heldMask(_ connection: Connection) throws -> String? {
        var mask: String?
        try connection.run("SELECT head->>'$.mask' FROM meta", record: false) {
            if sqlite3_column_type($0, 0) != SQLITE_NULL { mask = String(decoding: Self.bytes($0), as: UTF8.self) }
        }
        return mask
    }

    /// The logins' mark of the held snapshot: the caller gives it back to `putBlock` with a block that it asked for
    /// after this read.
    public func mask() throws -> String? { try reader.read { try Self.heldMask($0) } }

    /// Store the block under its hub mark. A missing or unreadable block can be fetched on the next pass.
    /// The caller checks the block's typed schema before passing it here. A window row wins over its
    /// historical copy while an ended task returns to work or a block moves across the cutoff.
    /// `mask`: the snapshot's `mask` that the caller read before it asked for the block. A block asked for under other
    /// logins can hold a text that the held snapshot masks: it is not stored, and the next pass asks again.
    public func putBlock(_ data: Data, db: String, list: String, from: Int, mark: String, mask: String? = nil) throws {
        let kinds = Self.blockKinds(list)
        guard !kinds.isEmpty else { throw Failure.invalid }
        try transaction(onCommit: { self.bumpHistoryWrites() }) {
            guard try readCursor()?.db == db, try storedMask() == mask else { throw Failure.gap }
            let valid = try run("SELECT 1 WHERE ?1->>'$.db'=?2 AND ?1->>'$.from'=?3 AND ?1->>'$.mark'=?4",
                                [.json(data), .text(db), .integer(Int64(from)), .text(mark)])
            guard valid == 1 else { throw Failure.invalid }
            let existed = try run("SELECT 1 FROM block_marks WHERE kind=? AND block=?",
                                  [.text(list), .integer(Int64(from))], record: false) > 0
            for kind in kinds {
                try run("DELETE FROM history WHERE kind=? AND block=?", [.text(kind.rawValue), .integer(Int64(from))])
                try run("""
                    INSERT OR REPLACE INTO history(kind,key,block,value,position)
                    SELECT ?1,value->>'$.\(kind.identity)',?2,value,coalesce(value->>'$.id',key)
                      FROM json_each(?3,'$.\(kind.rawValue)')
                    """, [.text(kind.rawValue), .integer(Int64(from)), .json(data)])
            }
            try run("INSERT OR REPLACE INTO block_marks VALUES(?,?,?)",
                    [.text(list), .integer(Int64(from)), .text(mark)])
            try bumpEpoch("history")
            if existed { try bumpEpoch("version") }
        }
        clearOlderCache()
    }

    private static func blockKinds(_ list: String) -> [Kind] {
        switch list {
        case "tasks": [.tasks, .notes, .permissions, .holds, .outcomes, .steers]
        case "messages": [.messages]
        case "reports": [.reports]
        case "needs": [.needs]
        default: []
        }
    }

    public func indexedHeads() throws -> [String: String] {
        try reader.read { connection in
            var heads = [String: String]()
            try connection.run("SELECT kind,mark FROM history_heads") {
                heads[String(decoding: Self.bytes($0), as: UTF8.self)] = String(decoding: Self.bytes($0,1), as: UTF8.self)
            }
            return heads
        }
    }

    public func indexed(db: String, list: String, mark: String) throws {
        try transaction {
            guard try readCursor()?.db == db else { throw Failure.gap }
            try run("INSERT OR REPLACE INTO history_heads VALUES(?,?)", [.text(list), .text(mark)])
        }
    }

    public func blockMarks(list: String) throws -> [Int: String] {
        try reader.read { connection in
            var marks = [Int: String]()
            try connection.run("SELECT block,mark FROM block_marks WHERE kind=?", [.text(list)]) {
                marks[Int(sqlite3_column_int64($0, 0))] = String(decoding: Self.bytes($0, 1), as: UTF8.self)
            }
            return marks
        }
    }

    public func removeBlocks(db: String, list: String, blocks: Set<Int>) throws {
        guard !blocks.isEmpty else { return }
        try transaction(onCommit: { self.bumpHistoryWrites() }) {
            guard try readCursor()?.db == db else { throw Failure.gap }
            for block in blocks {
                for kind in Self.blockKinds(list) {
                    try run("DELETE FROM history WHERE kind=? AND block=?", [.text(kind.rawValue), .integer(Int64(block))])
                }
                try run("DELETE FROM block_marks WHERE kind=? AND block=?", [.text(list), .integer(Int64(block))])
            }
            try bumpEpoch("history")
            try bumpEpoch("version")
        }
        clearOlderCache()
    }

    private static func sequence(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              let seq = Int64(n.stringValue), seq >= 0 else { return nil }
        return seq
    }

    private static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    }

    /// Return true when a change can affect the displayed projection. A gap (`since` after the held cursor) needs a
    /// read from the held cursor. A delta whose rows this database holds already (`seq` at or before it) changes
    /// nothing: a poll overtook a stream frame. One that starts before the held cursor and ends after it applies,
    /// because each of its rows is the current value at its `seq`.
    @discardableResult public func applyDelta(_ data: Data) throws -> Bool {
        guard let frame = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              frame["reset"] as? Bool == false, let db = frame["db"] as? String,
              let seq = Self.sequence(frame["seq"]), let since = Self.sequence(frame["since"]), seq >= since,
              let changes = frame["changes"] as? [[String: Any]], let gone = frame["tombstones"] as? [[String: Any]]
        else { throw Failure.invalid }
        // Other logins in the header: no decoded row of the logins of before stays in memory.
        var masks = false
        let changed: Bool = try transaction(movesCursor: true, onCommit: { if masks { self.bumpHistoryWrites() } }) {
            guard let held = try readCursor(), held.db == db else { throw Failure.gap }
            if seq <= held.seq { return false }
            guard since <= held.seq else { throw Failure.gap }
            var head: [String: Any] = [:]
            // Read the header only for fields that change. Most frames carry one row.
            func putHeader(_ name: String, _ value: Any) throws {
                guard !["db", "seq", "schema_version"].contains(name), Kind(rawValue: name) == nil else { throw Failure.invalid }
                if name == "older_tasks" || name == "older_rows" {
                    var before: Any?
                    try run("SELECT head FROM meta") {
                        before = (try JSONSerialization.jsonObject(with: Self.bytes($0)) as? [String: Any])?[name]
                    }
                    guard Self.boundaries(before) == Self.boundaries(value) else { throw Failure.boundary }
                }
                if name == "mask" { masks = true }
                head[name] = value
            }
            for item in gone {
                guard let name = item["kind"] as? String, let key = item["key"] as? String else { throw Failure.invalid }
                if name == "header" {
                    guard key.allSatisfy({ $0.isLetter || $0 == "_" }), Kind(rawValue: key) == nil else { throw Failure.invalid }
                    if key == "mask" { masks = true }
                    try run("UPDATE meta SET head=json_remove(head,?)", [.text("$.\(key)")])
                } else if let kind = Kind(rawValue: name) {
                    try run("DELETE FROM \(kind.table) WHERE kind=? AND key=?", [.text(name), .text(key)])
                } else { throw Failure.invalid }
            }
            for item in changes {
                guard let name = item["kind"] as? String, let key = item["key"] as? String, let value = item["value"]
                else { throw Failure.invalid }
                if name == "header" { try putHeader(key, value); continue }
                guard let kind = Kind(rawValue: name) else { throw Failure.invalid }
                if view == .mobile && kind == .agents { continue } // mobile_agents carries the chat preview
                try upsert(kind, key: key, value: value)
            }
            if view == .mobile {
                for agent in frame["mobile_agents"] as? [[String: Any]] ?? [] {
                    guard let key = agent["name"] as? String else { throw Failure.invalid }
                    try upsert(.agents, key: key, value: agent)
                }
                if let counts = frame["mobile_counts"] { head["counts"] = counts }
                for (field, name) in [("recent_patch", "recent"), ("answered_patch", "answered_needs")] {
                    guard let patch = frame[field] as? [String: Any] else { continue }
                    guard let order = patch["order"] as? [Int], let updates = patch["rows"] as? [[String: Any]]
                    else { throw Failure.invalid }
                    var existing: [[String: Any]] = []
                    try run("SELECT head->? FROM meta", [.text("$." + name)]) {
                        existing = (try JSONSerialization.jsonObject(with: Self.bytes($0)) as? [[String: Any]]) ?? []
                    }
                    var byID: [Int: [String: Any]] = [:]
                    for row in existing + updates {
                        guard let id = row["id"] as? Int else { throw Failure.invalid }
                        byID[id] = row
                    }
                    head[name] = try order.map {
                        guard let row = byID[$0] else { throw Failure.gap }
                        return row
                    }
                }
                for key in ["ended_mark", "recent", "answered_needs", "asked", "asks"] where frame[key] != nil { head[key] = frame[key] }
            }
            for name in ["time", "token", "seq"] { head[name] = frame[name] }
            for (name, value) in head {
                guard name.allSatisfy({ $0.isLetter || $0 == "_" }) else { throw Failure.invalid }
                try run("UPDATE meta SET head=json_set(head,?,json(?))", [.text("$.\(name)"), .json(try Self.json(value))])
            }
            if masks {
                // CLI-06: a mask change or removal in a delta invalidates older blocks and must scrub them from disk and WAL.
                try exec(Self.keptCountsDrop)
                try exec("DELETE FROM history; DELETE FROM block_marks; DELETE FROM history_heads")
                try exec(Self.keptCountsMake)
                try bumpEpoch("history")
                try bumpEpoch("version")
                truncatePending = true
            }
            try run("UPDATE meta SET seq=?", [.integer(seq)])
            return true
        }
        if changed && masks { clearOlderCache() }
        return changed
    }

    private static func boundaries(_ value: Any?) -> [String: Int] {
        guard let dict = value as? [String: Any] else { return [:] }
        if let n = dict["before"] as? Int { return ["tasks": n] }
        return dict.compactMapValues { ($0 as? [String: Any])?["before"] as? Int }
    }

    private func upsert(_ kind: Kind, key: String, value: Any) throws {
        guard let dict = value as? [String: Any],
              (dict[kind.identity] as? String ?? (dict[kind.identity] as? NSNumber)?.stringValue) == key else {
            throw Failure.invalid
        }
        let n = Int64(key) ?? Int64.max
        try run("""
            INSERT INTO \(kind.table)(kind,key,value,position) VALUES(?,?,?,?)
            ON CONFLICT(kind,key) DO UPDATE SET value=excluded.value
            """, [.text(kind.rawValue), .text(key), .json(try Self.json(value)), .integer(n)])
    }

    /// Serialize only the hub's current window (or the compact mobile head). Paged screen reads below never
    /// serialize this compatibility projection and can address a full-history database directly.
    public func projection() throws -> Data { try projection(changed: nil) }

    /// The support lists and header are small. For a window patch only serialize named rows of
    /// the potentially large lists. An empty set emits [] and the previous Swift array can be shared.
    func projection(changed: [String: Set<String>]?) throws -> Data {
        try lock.withLock {
            var fields: [String: Any] = [:]
            guard try run("SELECT head FROM meta", row: {
                guard let object = try JSONSerialization.jsonObject(with: Self.bytes($0)) as? [String: Any] else { throw Failure.invalid }
                fields = object
            }) == 1 else { throw Failure.gap }
            var data = Data([123])
            for (i, pair) in fields.enumerated() {
                if i > 0 { data.append(44) }
                data.append(try Self.json(pair.key)); data.append(58)
                if let kind = Kind(rawValue: pair.key), includes(kind), pair.value is [Any] {
                    data.append(91)
                    let order = kind == .messages ? "(value->>'$.created'),key" : "position,key"
                    var first = true
                    var arguments = [Arg.text(kind.rawValue)]
                    var filter = ""
                    if let changed, [.tasks, .messages, .reports, .needs, .notes, .permissions, .steers, .holds, .outcomes].contains(kind) {
                        let keys = changed[kind.rawValue] ?? []
                        if keys.isEmpty { data.append(93); continue }
                        arguments.append(.json(try JSONEncoder().encode(keys)))
                        filter = " AND key IN (SELECT value FROM json_each(?))"
                    }
                    try run("SELECT value FROM \(kind.table) WHERE kind=?\(filter) ORDER BY \(order)", arguments) {
                        if !first { data.append(44) }
                        first = false
                        data.append(Self.bytes($0))
                    }
                    data.append(93)
                } else { data.append(try Self.json(pair.value)) }
            }
            data.append(125)
            return data
        }
    }

    /// Latest rows first. The offset is for a visible page, including a page that the owner opens in history.
    /// The page queries are compounds with their own ORDER BY: SQLite merges the two halves from their indexes and stops
    /// at the page. An ORDER BY over a UNION ALL subquery sorted every row of the column or the chat in a temporary
    /// B-tree first (10,000 reports of one agent: 7 ms for one page).
    public func boardPage(state: String, limit: Int, offset: Int = 0) throws -> [Data] {
        try page("""
            SELECT value,position FROM tasks WHERE value->>'$.state'=?1 UNION ALL
            SELECT value,position FROM history h WHERE kind='tasks' AND value->>'$.state'=?1 AND
              NOT EXISTS(SELECT 1 FROM tasks t WHERE t.kind=h.kind AND t.key=h.key)
            ORDER BY 2 DESC LIMIT ?2 OFFSET ?3
            """,
                 [.text(state)], limit, offset)
    }

    static let needsSQL = """
        SELECT value FROM needs WHERE value->>'$.answered' IS NULL AND value->>'$.answer' IS NULL
        ORDER BY position DESC LIMIT ? OFFSET ?
        """

    public func needsPage(limit: Int, offset: Int = 0) throws -> [Data] { try page(Self.needsSQL, [], limit, offset) }

    /// A chat's rows, the newest first, with each row's kind (`chatPageTyped`).
    private static let chatSQL = """
        SELECT value,value->>'$.created' AS stamp,kind,key FROM rows
          WHERE coalesce(value->>'$.recipient',value->>'$.agent','manager')=?1
        UNION ALL
        SELECT value,value->>'$.created',kind,key FROM history h
          WHERE kind IN ('messages','reports') AND coalesce(value->>'$.recipient',value->>'$.agent','manager')=?1
            AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key)
        ORDER BY 2 DESC,3 DESC,4 DESC LIMIT ?2 OFFSET ?3
        """

    public func chatPage(agent: String, limit: Int, offset: Int = 0) throws -> [Data] {
        chats.add()
        return try page(Self.chatSQL, [.text(agent)], limit, offset)
    }

    /// **A chat's page with each row's kind** (`messages` or `reports`), so its reader decodes each row as the one type
    /// that it is (`ChatTimeline`).
    public func chatPageTyped(agent: String, limit: Int, offset: Int = 0) throws -> [(kind: String, data: Data)] {
        chats.add()
        return try reader.read { connection in
            var rows: [(kind: String, data: Data)] = []
            try connection.run(Self.chatSQL, [.text(agent), .integer(Int64(max(0, limit))), .integer(Int64(max(0, offset)))]) {
                rows.append((String(decoding: Self.bytes($0, 2), as: UTF8.self), Self.bytes($0)))
            }
            return rows
        }
    }

    /// The rows of `agent`'s chat, from the count that SQLite keeps (`keptCountsMake`, R24): a chat's draws read it,
    /// and it counted every row of that chat's whole history each time.
    public func chatCount(agent: String) throws -> Int {
        chats.add()
        return try reader.read { connection in
            var count = 0
            try connection.run("SELECT coalesce((SELECT n FROM chat_counts WHERE agent=?1),0)", [.text(agent)]) {
                count = Int(sqlite3_column_int64($0, 0))
            }
            return count
        }
    }

    /// The same count read from every row, as before the kept count: its check (`BoardScaleTests`).
    func chatCountOfEveryRow(agent: String) throws -> Int {
        try reader.read { connection in
            var count = 0
            try connection.run("""
                SELECT (SELECT count(*) FROM rows WHERE coalesce(value->>'$.recipient',value->>'$.agent','manager')=?1)
                     + (SELECT count(*) FROM history h WHERE kind IN ('messages','reports')
                         AND coalesce(value->>'$.recipient',value->>'$.agent','manager')=?1
                         AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key))
                """, [.text(agent)]) { count = Int(sqlite3_column_int64($0, 0)) }
            return count
        }
    }

    public func latestReports(agents: [String]) throws -> [String: Int] {
        try reader.read { connection in
            var result: [String: Int] = [:]
            for agent in agents {
                try connection.run("""
                    SELECT max(id) FROM (
                      SELECT max(position) AS id FROM rows WHERE kind='reports' AND coalesce(value->>'$.agent','manager')=?1
                      UNION ALL
                      SELECT max(position) AS id FROM history h WHERE kind='reports' AND coalesce(value->>'$.agent','manager')=?1
                        AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key))
                    """, [.text(agent)]) {
                    if sqlite3_column_type($0, 0) != SQLITE_NULL { result[agent] = Int(sqlite3_column_int64($0, 0)) }
                }
            }
            return result
        }
    }

    /// The newest message and the two possible witnesses for a reply. This is the complete input
    /// that pendingChat needs, even when the owner last spoke to an agent before the current window.
    /// One transaction: the message and its witnesses are of one state of the cache.
    public func waitingReading(_ state: HubState, agent: String, answers: Bool) throws -> HubState {
        let condition = answers ? "value->>'$.kind' IN ('message','answer')" : "value->>'$.kind'='message'"
        let decoder = JSONDecoder()
        var copy = state
        try reader.snapshot { connection in
            // a compound with its own ORDER BY, as the pages (boardPage): the newest from the two indexes, and no sort of
            // every message of the fleet
            let latest = try connection.rows("""
                SELECT value,key,value->>'$.created' FROM rows WHERE kind='messages'
                  AND coalesce(value->>'$.recipient','manager')=?1 AND \(condition)
                UNION ALL SELECT value,key,value->>'$.created' FROM history h WHERE kind='messages'
                  AND coalesce(value->>'$.recipient','manager')=?1 AND \(condition)
                  AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key)
                ORDER BY 3 DESC,2 DESC LIMIT 1
                """, [.text(agent)])
            copy.messages = try latest.map { try decoder.decode(OwnerMessage.self, from: $0) }
            copy.reports = []
            guard let message = copy.messages.first else { return }
            let base = "kind='reports' AND coalesce(value->>'$.agent','manager')=?1 AND coalesce(value->>'$.pushed',0)=0"
            for (predicate, value) in [("value->>'$.in_reply_to'=?2", Arg.text(message.request_id)),
                                        ("value->>'$.in_reply_to' IS NULL AND (value->>'$.created') >= CAST(?2 AS REAL)", .text(String(message.created)))] {
                let witnesses = try connection.rows("""
                    SELECT value FROM rows WHERE \(base) AND \(predicate)
                    UNION ALL SELECT value FROM history h WHERE \(base) AND \(predicate)
                    AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key) LIMIT 1
                    """, [.text(agent), value])
                copy.reports += try witnesses.map { try decoder.decode(ManagerReport.self, from: $0) }
            }
        }
        return copy
    }

    /// One card of the older blocks: its key, its task, and whether it is a simple open task (`simpleOpen`).
    struct OlderCard { let key: String, task: FleetTask, open: Bool }
    /// **The board's cards of the older blocks** (R24): their tasks that are no routine result (`historyCardsQuery`), with
    /// their keys, in the order of that query, decoded once for each write of the older blocks (`historyWrites`), where
    /// the board's reading decoded every one of them at each reading of the hub. One copy: the caller leaves out the keys
    /// that the window holds (its rows win) and a page's open tasks. One query, so no caller can take a copy of other
    /// cards (reader A of R24, its Could 4). Runs on the WAL `reader` so it never waits for the writer's lock.
    func historyCards() throws -> [OlderCard] {
        try cardsLock.withLock {
            let writes = metaLock.withLock { historyWrites }
            if let kept = cards, kept.writes == writes { return kept.rows }
            var rows: [(key: String, value: Data, open: Bool)] = []
            try reader.read { connection in
                _ = try connection.run(Self.historyCardsQuery) { stmt in
                    rows.append((String(decoding: Self.bytes(stmt), as: UTF8.self), Self.bytes(stmt, 1),
                                 sqlite3_column_int64(stmt, 2) != 0))
                }
            }
            let decoder = JSONDecoder()
            let decoded = try rows.map { OlderCard(key: $0.key, task: try decoder.decode(FleetTask.self, from: $0.value), open: $0.open) }
            _cardDecodes += decoded.count
            noteDecodes(decoded.count)
            // Cache only when no writer committed a change to `history` mid-query: never spin under `cardsLock`, never cache stale rows.
            if metaLock.withLock({ historyWrites }) == writes { cards = (writes, decoded) }
            return decoded
        }
    }

    /// One older task that a board's reading named by its key: whether it is a routine result (`routine`) and whether it
    /// is a simple open task (`simpleOpen`).
    struct OlderTask { let task: FleetTask, routine: Bool, open: Bool }
    /// The older rows of one kind that the board's readings named, by key, with the keys that they looked for.
    struct NamedRows<Key: Hashable, Row> { var looked = Set<Key>(), rows: [Key: Row] = [:] }
    struct NamedOlder { var writes: Int, tasks = NamedRows<Int, OlderTask>(), messages = NamedRows<String, OwnerMessage>() }

    /// **The older tasks that the board's reading names** (R24): the tasks of the older blocks whose ids a reading named
    /// (a link of a card, an owner's wait), read and decoded once for each write of the older blocks (`historyWrites`),
    /// where each reading read and decoded each of them again (readers A and B of R24, their Must 1 on c13a335c96). Only
    /// the routine results and the simple open tasks (`olderTasksQuery`): a reading takes no other older task by its id
    /// (`extra`, and the tasks that it keeps whole), and `historyCards` holds the cards. The result holds each of `ids`
    /// that is such a task of the older blocks, by its id, and the others that this write's readings named: the caller
    /// looks up its own ids, and leaves out those that the window holds (its rows win).
    func olderTasks(_ ids: [Int]) throws -> [Int: OlderTask] {
        try namedRows(ids, \.tasks, Self.olderTasksQuery, key: { Int($0) }) { data, routine, open, decoder in
            OlderTask(task: try decoder.decode(FleetTask.self, from: data), routine: routine, open: open)
        }
    }

    /// **The older messages that the board's reading names** (R24): as `olderTasks`, the messages of the older blocks
    /// that the asks of the board's tasks name, by request id.
    func olderMessages(_ keys: [String]) throws -> [String: OwnerMessage] {
        try namedRows(keys, \.messages, Self.olderMessagesQuery, key: { $0 }) { data, _, _, decoder in
            try decoder.decode(OwnerMessage.self, from: data)
        }
    }

    /// The kept rows of one kind (`namedOlder`), which then hold each of `keys` that `query` gives. The keys that no
    /// reading looked for in this write of the older blocks are read with `query` (`key IN json_each(?1)`; its columns:
    /// the key, the value and two flags for `make`) in one statement on the WAL `reader`, and decoded outside SQLite's
    /// lock; a key that it does not give is looked for once too. The kept rows go back whole, with no copy: the caller
    /// looks up its keys.
    private func namedRows<Key: Hashable, Row>(_ keys: [Key], _ kind: WritableKeyPath<NamedOlder, NamedRows<Key, Row>>,
                                               _ query: String, key: (String) -> Key?,
                                               make: (Data, Bool, Bool, JSONDecoder) throws -> Row) throws -> [Key: Row] {
        try cardsLock.withLock {
            let writes = metaLock.withLock { historyWrites }
            let looked = namedOlder.writes == writes ? namedOlder[keyPath: kind].looked : []
            var taken = Set<Key>()
            let wanted = keys.filter { !looked.contains($0) && taken.insert($0).inserted }
            if wanted.isEmpty {
                if namedOlder.writes != writes { namedOlder = NamedOlder(writes: writes) }
                return namedOlder[keyPath: kind].rows
            }
            var raw: [(key: Key, value: Data, first: Bool, second: Bool)] = []
            let encoded = try JSONEncoder().encode(wanted.map { "\($0)" })
            try reader.read { connection in
                _ = try connection.run(query, [.json(encoded)]) { stmt in
                    guard let at = key(String(decoding: Self.bytes(stmt), as: UTF8.self)) else { return }
                    raw.append((at, Self.bytes(stmt, 1), sqlite3_column_int64(stmt, 2) != 0, sqlite3_column_int64(stmt, 3) != 0))
                }
            }
            let decoder = JSONDecoder()
            // Cache only when no writer committed a change to `history` mid-query: never spin under `cardsLock`, never cache stale rows.
            if metaLock.withLock({ historyWrites }) != writes {
                var uncached = namedOlder.writes == writes ? namedOlder[keyPath: kind].rows : [:]
                for row in raw { uncached[row.key] = try make(row.value, row.first, row.second, decoder) }
                noteDecodes(raw.count)
                return uncached
            }
            if namedOlder.writes != writes { namedOlder = NamedOlder(writes: writes) }
            for row in raw { namedOlder[keyPath: kind].rows[row.key] = try make(row.value, row.first, row.second, decoder) }
            namedOlder[keyPath: kind].looked.formUnion(wanted)
            noteDecodes(raw.count)
            return namedOlder[keyPath: kind].rows
        }
    }

    /// The statements that `body` ran on this cache's connections, their SQLite steps and the board's decodes, with its
    /// value: the check of the board's plans and of its work (`BoardScaleTests`).
    func recordingReads<T>(_ body: () throws -> T) throws -> (value: T, statements: [String], steps: Int, decodes: Int) {
        recorder.start()
        var finished = false
        defer { if !finished { _ = recorder.finish() } }
        let value = try body()
        finished = true
        let done = recorder.finish()
        return (value, done.statements, done.steps, done.decodes)
    }

    /// `count` more decodes of the board's reading, while a check records them (`recordingReads`).
    func noteDecodes(_ count: Int) { recorder.note(decodes: count) }

    /// SQLite's plan of `sql`, one line for each step (`EXPLAIN QUERY PLAN`'s detail): the check that a read finds the
    /// older rows by an index, never by reading every one (`BoardScaleTests`).
    func queryPlan(_ sql: String) throws -> [String] {
        try lock.withLock { try writer.explain(sql) }
    }

    /// One more board's reading (`boardReads`).
    func noteBoardRead() { metaLock.withLock { _boardReads += 1 } }

    public struct Summary: Equatable, Sendable {
        public let tasks: Int, rows: Int, openNeeds: Int, agents: Int
    }

    public func summary() throws -> Summary {
        try reader.read { connection in
            var counts = [Int]()
            try connection.run("""
                SELECT (SELECT count(*) FROM tasks),(SELECT count(*) FROM rows),
                       (SELECT count(*) FROM needs WHERE value->>'$.answered' IS NULL AND value->>'$.answer' IS NULL),
                       (SELECT count(*) FROM agents)
                """) { stmt in counts = (0..<4).map { Int(sqlite3_column_int64(stmt, Int32($0))) } }
            return Summary(tasks: counts[0], rows: counts[1], openNeeds: counts[2], agents: counts[3])
        }
    }

    func readRows(_ sql: String, _ args: [Arg]) throws -> [Data] { try reader.read { try $0.rows(sql, args) } }

    private func page(_ sql: String, _ args: [Arg], _ limit: Int, _ offset: Int) throws -> [Data] {
        try readRows(sql, args + [.integer(Int64(max(0, limit))), .integer(Int64(max(0, offset)))])
    }
}
