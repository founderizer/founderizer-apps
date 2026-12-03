import Foundation
import SQLite3
import Darwin
import CryptoKit

/// A cache of one authenticated hub projection. A transaction owns both the rows and their cursor.
/// Each SQL statement below runs under the same lock as its transaction, including reads from a view.
public final class ClientStateDB: @unchecked Sendable {
    public struct Cursor: Equatable, Sendable {
        public let db: String
        public let seq: Int64
        public init(db: String, seq: Int64) { self.db = db; self.seq = seq }
    }

    public enum Failure: Error { case file, sqlite(Int32), invalid, gap, boundary }
    public enum View: Sendable { case desktop, mobile }
    public let view: View
    private let file: URL
    private let handle: OpaquePointer
    private let lock = NSLock()
    /// A checkpoint that readers kept from ending (`truncateLog`): the next write or `settle` tries it again, so that
    /// no frame of the log keeps a row that a snapshot replaced.
    private var truncatePending = false
    /// **How many times a reading of this cache was asked for a whole list** (`Version.complete`). A delta, a lookup by
    /// id and a narrow read (`Version.one`, `Version.matching`) add none (R24b): a test reads it to prove that.
    public var completeLoads: Int { loads.value }
    private let loads = Count()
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
        self.file = file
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
        var pointer: OpaquePointer?
        let rc = sqlite3_open_v2(file.path, &pointer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX | Self.protection, nil)
        guard rc == SQLITE_OK, let pointer else {
            sqlite3_close(pointer)
            throw Failure.sqlite(rc)
        }
        handle = pointer
        // secure_delete: a row that a snapshot replaces leaves no copy in the file's free pages, as the hub's own
        // records do (a text that was masked later, a deleted message); truncateLog takes it out of the log.
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA cache_size=-2048; PRAGMA secure_delete=ON;")
        try exec("CREATE TABLE IF NOT EXISTS meta(db_id TEXT NOT NULL, seq INTEGER NOT NULL, head TEXT NOT NULL)")
        for table in ["tasks", "needs", "agents", "rows", "related"] {
            try exec("""
                CREATE TABLE IF NOT EXISTS \(table)(
                  kind TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL,
                  position INTEGER NOT NULL, PRIMARY KEY(kind,key)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS \(table)_order ON \(table)(kind,position,key)
                """)
        }
        try exec("""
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
            """)
        try exec("""
            CREATE INDEX IF NOT EXISTS chat_window ON rows(
              coalesce(value->>'$.recipient',value->>'$.agent','manager'), (value->>'$.created') DESC, kind DESC, key DESC);
            CREATE INDEX IF NOT EXISTS board_page ON tasks((value->>'$.state'),position DESC);
            CREATE INDEX IF NOT EXISTS open_needs ON needs(position DESC)
              WHERE value->>'$.answered' IS NULL AND value->>'$.answer' IS NULL;
            """)
        for table in ["rows", "history"] {
            try exec("""
                CREATE INDEX IF NOT EXISTS \(table)_latest_report ON \(table)(coalesce(value->>'$.agent','manager'),position DESC)
                  WHERE kind='reports';
                CREATE INDEX IF NOT EXISTS \(table)_latest_message ON \(table)(coalesce(value->>'$.recipient','manager'),
                  (value->>'$.created') DESC,key DESC) WHERE kind='messages';
                CREATE INDEX IF NOT EXISTS \(table)_reply ON \(table)(coalesce(value->>'$.agent','manager'),value->>'$.in_reply_to',
                  (value->>'$.created')) WHERE kind='reports';
                """)
        }
        try exec(Self.needsIndexes)
        try exec(Self.boardIndexes)
        try exec(Self.narrowIndexes)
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
            let name = "\(table)_\(kind)_" + field.replacingOccurrences(of: ".", with: "_")
            return "CREATE INDEX IF NOT EXISTS \(name) ON \(table)((value->>'$.\(field)'),position) WHERE kind='\(kind)';"
        }
    }.joined(separator: "\n")



    deinit { sqlite3_close(handle) }

    private func exec(_ sql: String) throws {
        let rc = sqlite3_exec(handle, sql, nil, nil, nil)
        guard rc == SQLITE_OK else { throw Failure.sqlite(rc) }
    }

    enum Arg { case text(String), integer(Int64), json(Data) }

    @discardableResult
    private func run(_ sql: String, _ args: [Arg] = [], row: (OpaquePointer) throws -> Void = { _ in }) throws -> Int {
        try Self.run(handle, sql, args, row: row)
    }

    @discardableResult private static func run(_ handle: OpaquePointer, _ sql: String, _ args: [Arg],
                                               row: (OpaquePointer) throws -> Void) throws -> Int {
        var statement: OpaquePointer?
        var rc = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard rc == SQLITE_OK, let statement else { throw Failure.sqlite(rc) }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, argument) in args.enumerated() {
            let at = Int32(i + 1)
            switch argument {
            case .integer(let value): rc = sqlite3_bind_int64(statement, at, value)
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
            if rc == SQLITE_DONE { return count }
            guard rc == SQLITE_ROW else { throw Failure.sqlite(rc) }
            try row(statement)
            count += 1
        }
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock {
            try exec("BEGIN IMMEDIATE")
            do {
                let value = try body()
                try exec("COMMIT")
                if truncatePending { truncateLog() }
                return value
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    /// Under `lock`: every frame of the log into the file, and the log cut to nothing. A `Version` read that runs at
    /// that moment keeps it from ending; then it waits for the next write or `settle`.
    private func truncateLog() {
        var busy: Int64 = 1
        _ = try? run("PRAGMA wal_checkpoint(TRUNCATE)") { busy = sqlite3_column_int64($0, 0) }
        truncatePending = busy != 0
    }

    /// The store calls this after a reading: a checkpoint that a snapshot left pending, because a `Version` read ran
    /// at its commit, ends now. True when no frame waits.
    @discardableResult public func settle() -> Bool {
        lock.withLock {
            if truncatePending { truncateLog() }
            return !truncatePending
        }
    }

    /// The rows of one reading (its cursor), for a view or an outstanding command that still holds that HubState while
    /// the writer takes the next one. **It holds no read open between its reads**: a read held for the life of a
    /// reading keeps every checkpoint from the log, so the log grows with each commit and keeps the frames of the rows
    /// that a snapshot replaced (a text that new logins mask). Each read is one short transaction.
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
        private let handle: OpaquePointer
        private let lock = NSLock()
        private let cursor: Cursor
        private let loads: Count
        /// The logins' mark of this reading's snapshot (`mask`), which a read at a later cursor must find unchanged.
        private var mask: String?
        fileprivate init(file: URL, cursor: Cursor, loads: Count) throws {
            self.loads = loads
            var pointer: OpaquePointer?
            let rc = sqlite3_open_v2(file.path, &pointer, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | ClientStateDB.protection, nil)
            guard rc == SQLITE_OK, let pointer else {
                sqlite3_close(pointer)
                throw Failure.sqlite(rc)
            }
            handle = pointer
            self.cursor = cursor
            guard sqlite3_exec(pointer, "PRAGMA cache_size=-512", nil, nil, nil) == SQLITE_OK else { throw Failure.gap }
            mask = try lock.withLock {
                try transaction { seq in
                    guard seq == cursor.seq else { throw Failure.gap }
                    return try heldMask()
                }
            }
        }
        deinit { sqlite3_close(handle) }

        /// Under `lock`: `body` in one read transaction, which ends before it returns, with the number of the cursor that
        /// the cache holds for this reading's database (nil: it holds another).
        private func transaction<T>(_ body: (Int64?) throws -> T) throws -> T {
            guard sqlite3_exec(handle, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw Failure.gap }
            defer { sqlite3_exec(handle, "COMMIT", nil, nil, nil) }
            var seq: Int64?
            try ClientStateDB.run(handle, "SELECT seq FROM meta WHERE db_id=?", [.text(cursor.db)]) {
                seq = sqlite3_column_int64($0, 0)
            }
            return try body(seq)
        }

        /// In a transaction: the logins' mark of the snapshot that the cache holds, or nil.
        private func heldMask() throws -> String? {
            var mask: String?
            try ClientStateDB.run(handle, "SELECT head->>'$.mask' FROM meta", []) {
                if sqlite3_column_type($0, 0) != SQLITE_NULL { mask = String(decoding: ClientStateDB.bytes($0), as: UTF8.self) }
            }
            return mask
        }

        /// Under `lock`: `body` in one read transaction; `exact` when the cache holds this cursor, else it holds a later
        /// one of the same database and logins (only then is the header read for its `mask`). Any other cursor: `gap`.
        private func read<T>(_ body: (_ exact: Bool) throws -> T) throws -> T {
            try transaction { seq in
                guard let seq, seq >= cursor.seq, try seq == cursor.seq || heldMask() == mask else { throw Failure.gap }
                return try body(seq == cursor.seq)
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
            guard let kind = Kind(rawValue: name), ClientStateDB.narrow.contains(where: { $0.kind == name && $0.field == field })
            else { throw Failure.invalid }
            let condition = "kind='\(name)' AND value->>'$.\(field)'=?1"
            return try values(Row.self, """
                SELECT value FROM (SELECT value,key,position FROM \(kind.table) WHERE \(condition) UNION ALL
                    SELECT value,key,position FROM history h WHERE \(condition) AND
                    NOT EXISTS(SELECT 1 FROM \(kind.table) t WHERE t.kind=h.kind AND t.key=h.key))
                ORDER BY \(Self.order(kind)) LIMIT ?2
                """, [value, .integer(Int64(limit))], older: Self.older(kind, condition, keys: 3) + " LIMIT ?2",
                window: window, matches: matches, limit: limit)
        }

        /// Whether this reading has a row of `kind`: the first of either table, with no decode.
        func exists<Row>(_ type: Row.Type, kind name: String, window: Window<Row>? = nil) throws -> Bool {
            guard let kind = Kind(rawValue: name) else { throw Failure.invalid }
            return try lock.withLock {
                try read { exact in
                    if exact {
                        return try ClientStateDB.run(handle, """
                            SELECT 1 FROM \(kind.table) WHERE kind=?1 UNION ALL SELECT 1 FROM history WHERE kind=?1 LIMIT 1
                            """, [.text(name)], row: { _ in }) > 0
                    }
                    guard let window else { throw Failure.gap }
                    return try !window.rows.isEmpty || ClientStateDB.run(handle, Self.older(kind, "kind=?1", keys: 2) + " LIMIT 1",
                                                                         [.text(name), .json(window.keys)], row: { _ in }) > 0
                }
            }
        }

        private static func order(_ kind: Kind) -> String { kind == .messages ? "(value->>'$.created'),key" : "position,key" }

        /// The rows of the older blocks with `condition` whose key is in no row of the reading's window (argument
        /// number `keys`, `Window.keys`), in the list's order: the part of a reading that the cache still holds at a
        /// later cursor (`read`).
        private static func older(_ kind: Kind, _ condition: String, keys: Int) -> String {
            "SELECT value FROM history WHERE \(condition) AND key NOT IN (SELECT value FROM json_each(?\(keys))) ORDER BY \(order(kind))"
        }

        /// The decoded rows of one read of this reading: `sql` at its cursor; at a later cursor, the rows of `older`
        /// (with the keys of `window` as its last argument) and the rows of `window` that `matches`, in the list's order
        /// and at most `limit`.
        private func values<Row: Decodable>(_ type: Row.Type, _ sql: String, _ args: [Arg], older: String,
                                            window: Window<Row>?, matches: (Row) -> Bool = { _ in true },
                                            limit: Int = .max) throws -> [Row] {
            try lock.withLock {
                try read { exact in
                    var values: [Row] = []
                    let decoder = JSONDecoder()
                    func decode(_ stmt: OpaquePointer) throws {
                        values.append(try decoder.decode(Row.self, from: ClientStateDB.bytes(stmt)))
                    }
                    if exact {
                        try ClientStateDB.run(handle, sql, args, row: decode)
                        return values
                    }
                    guard let window else { throw Failure.gap }
                    try ClientStateDB.run(handle, older, args + [.json(window.keys)], row: decode)
                    return Array((window.rows.filter(matches) + values).sorted(by: window.before).prefix(limit))
                }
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

    public func version(_ cursor: Cursor) throws -> Version { try Version(file: file, cursor: cursor, loads: loads) }

    private static func bytes(_ stmt: OpaquePointer, _ column: Int32 = 0) -> Data {
        guard let pointer = sqlite3_column_text(stmt, column) else { return Data() }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(stmt, column)))
    }

    private func readCursor() throws -> Cursor? {
        var cursor: Cursor?
        try run("SELECT db_id,seq FROM meta") {
            cursor = Cursor(db: String(decoding: Self.bytes($0), as: UTF8.self), seq: sqlite3_column_int64($0, 1))
        }
        return cursor
    }

    public func cursor() throws -> Cursor? { try lock.withLock { try readCursor() } }

    private func includes(_ kind: Kind) -> Bool {
        view == .desktop || [.tasks, .needs, .agents, .holds, .outcomes].contains(kind)
    }

    /// Keep the rows as JSON text in SQLite. json_each visits the snapshot's arrays without constructing
    /// a Swift dictionary or a Swift model for each historical task and message.
    public func applySnapshot(_ data: Data) throws {
        try transaction {
            let previous = try readCursor()?.db
            let previousMask = try storedMask()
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
            if previous != db || mask == nil || previousMask != mask {
                try exec("DELETE FROM history; DELETE FROM block_marks; DELETE FROM history_heads")
            }
            header.removeValue(forKey: "reset")
            try run("INSERT INTO meta VALUES (?,?,?)", [.text(db), .integer(seq), .json(try Self.json(header))])
            truncatePending = true      // the rows of the replaced snapshot: out of the log at the commit
        }
    }

    /// The logins' mark of the held snapshot (`mask`), or nil.
    private func storedMask() throws -> String? {
        var mask: String?
        try run("SELECT head->>'$.mask' FROM meta") {
            if sqlite3_column_type($0, 0) != SQLITE_NULL { mask = String(decoding: Self.bytes($0), as: UTF8.self) }
        }
        return mask
    }

    /// The logins' mark of the held snapshot: the caller gives it back to `putBlock` with a block that it asked for
    /// after this read.
    public func mask() throws -> String? { try lock.withLock { try storedMask() } }

    /// Store the block under its hub mark. A missing or unreadable block can be fetched on the next pass.
    /// The caller checks the block's typed schema before passing it here. A window row wins over its
    /// historical copy while an ended task returns to work or a block moves across the cutoff.
    /// `mask`: the snapshot's `mask` that the caller read before it asked for the block. A block asked for under other
    /// logins can hold a text that the held snapshot masks: it is not stored, and the next pass asks again.
    public func putBlock(_ data: Data, db: String, list: String, from: Int, mark: String, mask: String? = nil) throws {
        let kinds = Self.blockKinds(list)
        guard !kinds.isEmpty else { throw Failure.invalid }
        try transaction {
            guard try readCursor()?.db == db, try storedMask() == mask else { throw Failure.gap }
            let valid = try run("SELECT 1 WHERE ?1->>'$.db'=?2 AND ?1->>'$.from'=?3 AND ?1->>'$.mark'=?4",
                                [.json(data), .text(db), .integer(Int64(from)), .text(mark)])
            guard valid == 1 else { throw Failure.invalid }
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
        }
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
        try lock.withLock {
            var heads = [String: String]()
            try run("SELECT kind,mark FROM history_heads") {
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
        try lock.withLock {
            var marks = [Int: String]()
            try run("SELECT block,mark FROM block_marks WHERE kind=?", [.text(list)]) {
                marks[Int(sqlite3_column_int64($0, 0))] = String(decoding: Self.bytes($0, 1), as: UTF8.self)
            }
            return marks
        }
    }

    public func removeBlocks(db: String, list: String, blocks: Set<Int>) throws {
        guard !blocks.isEmpty else { return }
        try transaction {
            guard try readCursor()?.db == db else { throw Failure.gap }
            for block in blocks {
                for kind in Self.blockKinds(list) {
                    try run("DELETE FROM history WHERE kind=? AND block=?", [.text(kind.rawValue), .integer(Int64(block))])
                }
                try run("DELETE FROM block_marks WHERE kind=? AND block=?", [.text(list), .integer(Int64(block))])
            }
        }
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
        return try transaction {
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
                head[name] = value
            }
            for item in gone {
                guard let name = item["kind"] as? String, let key = item["key"] as? String else { throw Failure.invalid }
                if name == "header" {
                    guard key.allSatisfy({ $0.isLetter || $0 == "_" }), Kind(rawValue: key) == nil else { throw Failure.invalid }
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
            try run("UPDATE meta SET seq=?", [.integer(seq)])
            return true
        }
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

    public func needsPage(limit: Int, offset: Int = 0) throws -> [Data] {
        try page("""
            SELECT value FROM needs WHERE value->>'$.answered' IS NULL AND value->>'$.answer' IS NULL
            ORDER BY position DESC LIMIT ? OFFSET ?
            """, [], limit, offset)
    }

    public func chatPage(agent: String, limit: Int, offset: Int = 0) throws -> [Data] {
        try page("""
            SELECT value,value->>'$.created' AS stamp,kind,key FROM rows
              WHERE coalesce(value->>'$.recipient',value->>'$.agent','manager')=?1
            UNION ALL
            SELECT value,value->>'$.created',kind,key FROM history h
              WHERE kind IN ('messages','reports') AND coalesce(value->>'$.recipient',value->>'$.agent','manager')=?1
                AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key)
            ORDER BY 2 DESC,3 DESC,4 DESC LIMIT ?2 OFFSET ?3
            """, [.text(agent)], limit, offset)
    }

    public func chatCount(agent: String) throws -> Int {
        try lock.withLock {
            var count = 0
            try run("""
                SELECT (SELECT count(*) FROM rows WHERE coalesce(value->>'$.recipient',value->>'$.agent','manager')=?1)
                     + (SELECT count(*) FROM history h WHERE kind IN ('messages','reports')
                         AND coalesce(value->>'$.recipient',value->>'$.agent','manager')=?1
                         AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key))
                """, [.text(agent)]) { count = Int(sqlite3_column_int64($0,0)) }
            return count
        }
    }

    public func latestReports(agents: [String]) throws -> [String: Int] {
        try lock.withLock {
            var result: [String: Int] = [:]
            for agent in agents {
                try run("""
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
    public func waitingReading(_ state: HubState, agent: String, answers: Bool) throws -> HubState {
        let condition = answers ? "value->>'$.kind' IN ('message','answer')" : "value->>'$.kind'='message'"
        // a compound with its own ORDER BY, as the pages (boardPage): the newest from the two indexes, and no sort of every
        // message of the fleet
        let latest = try readRows("""
            SELECT value,key,value->>'$.created' FROM rows WHERE kind='messages'
              AND coalesce(value->>'$.recipient','manager')=?1 AND \(condition)
            UNION ALL SELECT value,key,value->>'$.created' FROM history h WHERE kind='messages'
              AND coalesce(value->>'$.recipient','manager')=?1 AND \(condition)
              AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key)
            ORDER BY 3 DESC,2 DESC LIMIT 1
            """, [.text(agent)])
        var copy = state
        let decoder = JSONDecoder()
        copy.messages = try latest.map { try decoder.decode(OwnerMessage.self, from: $0) }
        copy.reports = []
        guard let message = copy.messages.first else { return copy }
        let base = "kind='reports' AND coalesce(value->>'$.agent','manager')=?1 AND coalesce(value->>'$.pushed',0)=0"
        for (predicate, value) in [("value->>'$.in_reply_to'=?2", Arg.text(message.request_id)),
                                    ("value->>'$.in_reply_to' IS NULL AND (value->>'$.created') >= CAST(?2 AS REAL)", .text(String(message.created)))] {
            let witnesses = try readRows("""
                SELECT value FROM rows WHERE \(base) AND \(predicate)
                UNION ALL SELECT value FROM history h WHERE \(base) AND \(predicate)
                AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key) LIMIT 1
                """, [.text(agent), value])
            copy.reports += try witnesses.map { try decoder.decode(ManagerReport.self, from: $0) }
        }
        return copy
    }

    public struct Summary: Equatable, Sendable {
        public let tasks: Int, rows: Int, openNeeds: Int, agents: Int
    }

    public func summary() throws -> Summary {
        try lock.withLock {
            var counts = [Int]()
            try run("""
                SELECT (SELECT count(*) FROM tasks),(SELECT count(*) FROM rows),
                       (SELECT count(*) FROM needs WHERE value->>'$.answered' IS NULL AND value->>'$.answer' IS NULL),
                       (SELECT count(*) FROM agents)
                """) { stmt in counts = (0..<4).map { Int(sqlite3_column_int64(stmt, Int32($0))) } }
            return Summary(tasks: counts[0], rows: counts[1], openNeeds: counts[2], agents: counts[3])
        }
    }

    func readRows(_ sql: String, _ args: [Arg]) throws -> [Data] {
        try lock.withLock {
            var rows: [Data] = []
            try run(sql, args) { rows.append(Self.bytes($0)) }
            return rows
        }
    }

    private func page(_ sql: String, _ args: [Arg], _ limit: Int, _ offset: Int) throws -> [Data] {
        try lock.withLock {
            var rows = [Data]()
            try run(sql, args + [.integer(Int64(max(0, limit))), .integer(Int64(max(0, offset)))]) {
                rows.append(Self.bytes($0))
            }
            return rows
        }
    }
}
