import Foundation

extension ClientStateDB {
    // A routine, independent result has no card until the existing Done disclosure opens.
    // Other tasks may point *to* it. Those links and owner waits bring it back into the job graph.
    private static func unlinked(_ row: String) -> String {
        """
        coalesce(\(row)->>'$.ask','')='' AND \(row)->>'$.duty_case' IS NULL
        AND \(row)->>'$.job' IS NULL AND \(row)->>'$.parent' IS NULL AND \(row)->>'$.follows' IS NULL
        """
    }
    /// A routine result of the row whose JSON text is `row` (`value` in a table's own query, `NEW.value` in a trigger).
    private static func routine(_ row: String) -> String {
        """
        (coalesce(\(row)->>'$.state','')='canceled' OR
         (coalesce(\(row)->>'$.state','')='completed' AND coalesce(\(row)->>'$.accepted',1)<>0))
        AND \(unlinked(row))
        """
    }
    private static let unlinked = unlinked("value")
    private static let routine = routine("value")
    private static let simpleOpen = """
        coalesce(value->>'$.state','') IN ('submitted','working') AND value->>'$.parked_until' IS NULL
        AND coalesce(value->>'$.waiting_on','')='' AND value->>'$.limit' IS NULL AND \(unlinked)
        """
    private static let moved = """
        CASE WHEN value->>'$.started' IS NULL THEN value->>'$.created'
             ELSE coalesce(value->>'$.last_activity',value->>'$.started',value->>'$.created') END
        """
    /// The board's partial indexes. The board's reading names two of them on the older blocks (`INDEXED BY`, reader B of
    /// R24: with no ANALYZE the planner took the primary key and read every older task): a cache keeps an index as it
    /// was first made (`IF NOT EXISTS`), so a change of `routine`, `simpleOpen` or `moved` needs new index names, or
    /// those reads fail on a cache made before it.
    static let boardIndexes = ["tasks","history"].map { table in
        """
        CREATE INDEX IF NOT EXISTS \(table)_board_cards ON \(table)(key) WHERE kind='tasks' AND NOT (\(routine));
        CREATE INDEX IF NOT EXISTS \(table)_board_grouped ON \(table)(key)
          WHERE kind='tasks' AND NOT (\(routine)) AND NOT (\(simpleOpen));
        CREATE INDEX IF NOT EXISTS \(table)_board_open ON \(table)((value->>'$.state'),(value->>'$.created') DESC,position DESC)
          WHERE kind='tasks' AND (\(simpleOpen));
        CREATE INDEX IF NOT EXISTS \(table)_board_done ON \(table)((\(moved)),value->>'$.owner',key)
          WHERE kind='tasks' AND (\(routine));
        CREATE INDEX IF NOT EXISTS \(table)_board_owner ON \(table)((value->>'$.owner')) WHERE kind='tasks';
        """
    }.joined(separator: "\n")

    /// **Counts that SQLite keeps at each write** (R24), where a read counted every row of the whole history at each
    /// reading of the hub or each draw, so its time grew with the fleet's age:
    /// - `board_folded`: for each owner of a task, its routine results (`n`, the board's folded results) and its tasks
    ///   (`total`, the owners of the board's filter, `boardOwners`);
    /// - `chat_counts`: for each agent, the rows of its chat (messages and reports, `chatCount`).
    /// A row of the window (`tasks`, `rows`) counts, and one of the older blocks (`history`) counts while the window holds
    /// no row of its kind and key: the window's row wins, as in the reads. A task with no owner counts under ''.
    /// `keptCountsMark` names the set: a database that has no trigger of that name gets the tables again, counted from
    /// the rows that it holds, and the triggers, in one transaction (`ClientStateDB.init`). A snapshot drops the
    /// triggers, writes its rows, and counts again with one GROUP BY (`keptCountsDrop`, `keptCountsMake`), as the
    /// PC's readers measured: its rows through the triggers took ten times as long. A REPLACE of an older block's row
    /// fires its delete trigger only with recursive triggers (`PRAGMA recursive_triggers`).
    static let keptCountsMark = "kept_counts_v1_history_delete"
    static let keptCountsTriggers = ["tasks_insert", "tasks_delete", "tasks_update", "rows_insert", "rows_delete", "rows_update",
                                     "history_insert", "history_update", "history_delete"].map { "kept_counts_v1_" + $0 }
    static var keptCountsDrop: String {
        keptCountsTriggers.map { "DROP TRIGGER IF EXISTS \($0);" }.joined(separator: "\n")
    }
    /// The agent of a chat's row whose JSON text is `row`, as `chatPage` and `chatCount` read it.
    private static func chatAgent(_ row: String) -> String {
        "coalesce(\(row)->>'$.recipient',\(row)->>'$.agent','manager')"
    }
    static var keptCountsMake: String {
        func task(_ owner: String, _ sign: Int, _ routineOf: String, _ condition: String, from: String = "") -> String {
            """
            INSERT INTO board_folded(owner,n,total)
              SELECT coalesce(\(owner),''),CASE WHEN \(routine(routineOf)) THEN \(sign) ELSE 0 END,\(sign)\(from) WHERE \(condition)
              ON CONFLICT(owner) DO UPDATE SET n=n+excluded.n,total=total+excluded.total;
            """
        }
        func chat(_ agent: String, _ sign: Int, _ condition: String, from: String = "") -> String {
            """
            INSERT INTO chat_counts(agent,n) SELECT \(agent),\(sign)\(from) WHERE \(condition)
              ON CONFLICT(agent) DO UPDATE SET n=n+excluded.n;
            """
        }
        // a row of the window, and the older block's row of its kind and key, which counts while the window holds none
        func windowTask(_ row: String, _ sign: Int) -> String {
            task("\(row).value->>'$.owner'", sign, "\(row).value", "\(row).kind='tasks'")
                + task("h.value->>'$.owner'", -sign, "h.value", "\(row).kind='tasks' AND h.kind='tasks' AND h.key=\(row).key",
                       from: " FROM history h")
        }
        func windowChat(_ row: String, _ sign: Int) -> String {
            chat(chatAgent("\(row).value"), sign, "1")
                + chat(chatAgent("h.value"), -sign, "h.kind=\(row).kind AND h.key=\(row).key", from: " FROM history h")
        }
        func older(_ row: String, _ sign: Int) -> String {
            task("\(row).value->>'$.owner'", sign, "\(row).value", """
                \(row).kind='tasks' AND NOT EXISTS(SELECT 1 FROM tasks t WHERE t.kind='tasks' AND t.key=\(row).key)
                """)
                + chat(chatAgent("\(row).value"), sign, """
                    \(row).kind IN ('messages','reports')
                    AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=\(row).kind AND r.key=\(row).key)
                    """)
        }
        let names = keptCountsTriggers
        return keptCountsTables + """
            CREATE TRIGGER IF NOT EXISTS \(names[0]) AFTER INSERT ON tasks BEGIN \(windowTask("NEW", 1)) END;
            CREATE TRIGGER IF NOT EXISTS \(names[1]) AFTER DELETE ON tasks BEGIN \(windowTask("OLD", -1)) END;
            CREATE TRIGGER IF NOT EXISTS \(names[2]) AFTER UPDATE ON tasks BEGIN \(windowTask("OLD", -1)) \(windowTask("NEW", 1)) END;
            CREATE TRIGGER IF NOT EXISTS \(names[3]) AFTER INSERT ON rows BEGIN \(windowChat("NEW", 1)) END;
            CREATE TRIGGER IF NOT EXISTS \(names[4]) AFTER DELETE ON rows BEGIN \(windowChat("OLD", -1)) END;
            CREATE TRIGGER IF NOT EXISTS \(names[5]) AFTER UPDATE ON rows BEGIN \(windowChat("OLD", -1)) \(windowChat("NEW", 1)) END;
            CREATE TRIGGER IF NOT EXISTS \(names[6]) AFTER INSERT ON history BEGIN \(older("NEW", 1)) END;
            CREATE TRIGGER IF NOT EXISTS \(names[7]) AFTER UPDATE ON history BEGIN \(older("OLD", -1)) \(older("NEW", 1)) END;
            CREATE TRIGGER IF NOT EXISTS \(names[8]) AFTER DELETE ON history BEGIN \(older("OLD", -1)) END;
            """
    }

    /// The kept counts' tables, counted from every row with one GROUP BY: at the first open of a database of an earlier
    /// version, and at a snapshot that takes the older blocks out (the window alone then).
    private static var keptCountsTables: String {
        """
            DROP TABLE IF EXISTS board_folded;
            CREATE TABLE board_folded(owner TEXT PRIMARY KEY, n INTEGER NOT NULL, total INTEGER NOT NULL) WITHOUT ROWID;
            INSERT INTO board_folded(owner,n,total) SELECT coalesce(owner,''),sum(routine),count(*) FROM (
              SELECT value->>'$.owner' AS owner,CASE WHEN \(routine) THEN 1 ELSE 0 END AS routine FROM tasks WHERE kind='tasks'
              UNION ALL SELECT value->>'$.owner',CASE WHEN \(routine) THEN 1 ELSE 0 END FROM history h WHERE kind='tasks'
                AND NOT EXISTS(SELECT 1 FROM tasks t WHERE t.kind=h.kind AND t.key=h.key)) GROUP BY 1;
            DROP TABLE IF EXISTS chat_counts;
            CREATE TABLE chat_counts(agent TEXT PRIMARY KEY, n INTEGER NOT NULL) WITHOUT ROWID;
            INSERT INTO chat_counts(agent,n) SELECT agent,count(*) FROM (
              SELECT \(chatAgent("value")) AS agent FROM rows
              UNION ALL SELECT \(chatAgent("value")) FROM history h WHERE kind IN ('messages','reports')
                AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key)) GROUP BY 1;

            """
    }

    /// **The window's share of the kept counts, with one GROUP BY for each count** (reader A of R24, its Must 1): its own
    /// rows, `sign` 1 to add and -1 to take out, and the opposite for the older blocks' rows of the keys that it holds,
    /// which it hides. A snapshot that keeps the older blocks takes the old window's share out before its rows go and
    /// adds the new one's after them, so it reads the window and the older rows of its keys, never the whole history.
    /// The window is the outer loop of each join (`CROSS JOIN`, which SQLite never reorders), and each older row is
    /// found by its primary key: with no ANALYZE the planner put the history outside and read every older task at each
    /// snapshot, under the cache's lock (readers A and B of R24, their Must 2).
    static func windowShare(_ sign: Int) -> String { windowShareStatements(sign).joined(separator: "\n") }
    /// The statements of `windowShare`, one by one: a check reads the plan of each (`BoardScaleTests`).
    static func windowShareStatements(_ sign: Int) -> [String] {
        let hidden = -sign
        return [
            """
            INSERT INTO board_folded(owner,n,total) SELECT coalesce(owner,''),\(sign)*sum(routine),\(sign)*count(*) FROM (
              SELECT value->>'$.owner' AS owner,CASE WHEN \(routine) THEN 1 ELSE 0 END AS routine FROM tasks WHERE kind='tasks')
              WHERE true GROUP BY 1 ON CONFLICT(owner) DO UPDATE SET n=n+excluded.n,total=total+excluded.total;
            """,
            """
            INSERT INTO board_folded(owner,n,total) SELECT coalesce(owner,''),\(hidden)*sum(routine),\(hidden)*count(*) FROM (
              SELECT h.value->>'$.owner' AS owner,CASE WHEN \(routine("h.value")) THEN 1 ELSE 0 END AS routine
                FROM tasks t CROSS JOIN history h ON h.kind='tasks' AND h.key=t.key WHERE t.kind='tasks')
              WHERE true GROUP BY 1 ON CONFLICT(owner) DO UPDATE SET n=n+excluded.n,total=total+excluded.total;
            """,
            """
            INSERT INTO chat_counts(agent,n) SELECT agent,\(sign)*count(*) FROM (SELECT \(chatAgent("value")) AS agent FROM rows)
              WHERE true GROUP BY 1 ON CONFLICT(agent) DO UPDATE SET n=n+excluded.n;
            """,
            """
            INSERT INTO chat_counts(agent,n) SELECT agent,\(hidden)*count(*) FROM (
              SELECT \(chatAgent("h.value")) AS agent FROM rows r CROSS JOIN history h ON h.kind=r.kind AND h.key=r.key
                WHERE r.kind IN ('messages','reports'))
              WHERE true GROUP BY 1 ON CONFLICT(agent) DO UPDATE SET n=n+excluded.n;
            """,
        ]
    }

    /// **The query of the board's cards of the older blocks** (`ClientStateDB.historyCards`): their tasks that are no
    /// routine result, with their keys and whether each is a simple open task (`simpleOpen`), which a page leaves out
    /// because its lanes count them. Read once for each write of the older blocks, where a paged reading read the keys
    /// of the older open tasks at each reading (reader B of R24, its Must 1).
    static let historyCardsQuery = """
        SELECT key,value,CASE WHEN \(simpleOpen) THEN 1 ELSE 0 END FROM history h WHERE kind='tasks' AND NOT (\(routine))
        """

    /// The kept counts' triggers alone (`keptCountsMake` without its tables).
    static var keptCountsTriggersMake: String {
        let make = keptCountsMake
        return String(make[make.range(of: "CREATE TRIGGER")!.lowerBound...])
    }

    /// The folded results of `agent`, or of every owner: the count that the triggers keep (`keptCountsMake`).
    func foldedCount(agent: String?) throws -> Int {
        let sql = agent == nil ? "SELECT coalesce(sum(n),0) FROM board_folded"
            : "SELECT coalesce((SELECT n FROM board_folded WHERE owner=?1),0)"
        guard let raw = try readRows(sql, agent.map { [.text($0)] } ?? []).first,
              let n = Int(String(decoding: raw, as: UTF8.self)) else { throw Failure.invalid }
        return n
    }

    /// The same count read from every row, as the board's reading read it before the triggers: the check of
    /// `foldedCount` (`BoardScaleTests`).
    func foldedByFullCount(agent: String?) throws -> Int {
        let plain = "kind='tasks' AND (\(Self.routine))" + (agent == nil ? "" : " AND value->>'$.owner'=?1")
        let unique = "NOT EXISTS(SELECT 1 FROM tasks t WHERE t.kind=h.kind AND t.key=h.key)"
        let count = "SELECT (SELECT count(*) FROM tasks WHERE \(plain)) + (SELECT count(*) FROM history h WHERE \(plain) AND \(unique))"
        guard let raw = try readRows(count, agent.map { [.text($0)] } ?? []).first,
              let n = Int(String(decoding: raw, as: UTF8.self)) else { throw Failure.invalid }
        return n
    }

    /// The owners of every task, from the counts that SQLite keeps (`keptCountsMake`): the board's filter read the owner
    /// of every row of the whole history at each draw.
    public func boardOwners() throws -> [String] {
        try readRows("SELECT owner FROM board_folded WHERE total>0", []).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The same owners read from every row, as before the counts: the check of `boardOwners` (`BoardScaleTests`).
    func boardOwnersOfEveryRow() throws -> [String] {
        let sql = """
            SELECT value->>'$.owner' FROM tasks WHERE kind='tasks'
            UNION SELECT value->>'$.owner' FROM history h WHERE kind='tasks'
            AND NOT EXISTS(SELECT 1 FROM tasks t WHERE t.kind=h.kind AND t.key=h.key)
            """
        return try readRows(sql, []).map { String(decoding: $0, as: UTF8.self) }
    }

    /// **The routine results of `owner` whose last move is at `since` or after** (R24b): the things of its card Work that
    /// ended lately (`WorkCard`), which the board's reading leaves out. A move is the last of the task's activity, its
    /// delivery and its check, as `WorkItem.endedAt` reads it. Their numbers alone, by the index of the owner.
    public func recentResults(owner: String, since: Double) throws -> Set<Int> {
        let condition = """
            kind='tasks' AND value->>'$.owner'=?1 AND (\(Self.routine)) AND max((\(Self.moved)),
              coalesce(value->>'$.delivered',0),coalesce(value->>'$.checked_at',0)) >= CAST(?2 AS REAL)
            """
        let sql = """
            SELECT key FROM tasks WHERE \(condition) UNION SELECT key FROM history h WHERE \(condition)
              AND NOT EXISTS(SELECT 1 FROM tasks t WHERE t.kind=h.kind AND t.key=h.key)
            """
        return Set(try readRows(sql, [.text(owner), .text(String(since))]).compactMap { Int(String(decoding: $0, as: UTF8.self)) })
    }

    /// Keep the full set of task links for the existing job and duty grouping rules. Only independent
    /// routine results can be replaced by a count. An open disclosure also reads the results in its period.
    /// `including`: tasks that the reading holds also when they are such results: the tasks that opened a case
    /// (`HubState.caseOpeners`) for a card's job levels, and an agent's recent results for its card Work (R24b).
    /// `since`: the first moment of the period in place of `period`'s, for the agent's table of tasks, whose periods
    /// are 24 hours or days in the zone of its costs (`AgentTaskTable.entries`). `includeFoldedCount` false: no count of
    /// the folded results (`folded` is 0), for a caller that reads the tasks alone.
    public func boardReading(_ state: HubState, period: ActivityPeriod = .all, since: Double? = nil,
                             agent: String? = nil, includeFolded: Bool = false, limits: [ActivityColumn: Int] = [:],
                             including: Set<Int> = [], includeFoldedCount: Bool = true) throws
        -> (state: HubState, folded: Int, deferred: [ActivityColumn: Int]) {
        try boardReading(state, period: period, since: since, agent: agent, includeFolded: includeFolded, limits: limits,
                         including: including, includeFoldedCount: includeFoldedCount, everyRow: false)
    }

    /// `everyRow`: the reading as it was before R24, from every row of the whole history at each call (a count over
    /// the routine results, every other task decoded, and each row that their links and asks name read by its key):
    /// the check that the kept counts and the kept older rows give the same board (`BoardScaleTests`).
    ///
    /// Otherwise each reading reads and decodes the window's rows, and takes the older blocks' rows from what this
    /// cache keeps for each write of the blocks: their cards (`historyCards`), and the older tasks and messages that a
    /// reading named by their keys (`olderTasks`, `olderMessages`), each read once. Its SQL and its decodes are then
    /// the window's, whatever the size of the history (readers A and B of R24, their Must 1 on c13a335c96: on one
    /// fleet's cache, 81 % of the older tasks were cards, and the routine tasks that their links name took 32 to 49 ms
    /// at each reading). Its Swift work over the older cards still grows with them.
    func boardReading(_ state: HubState, period: ActivityPeriod = .all, since: Double? = nil, agent: String? = nil,
                      includeFolded: Bool = false, limits: [ActivityColumn: Int] = [:], including: Set<Int> = [],
                      includeFoldedCount: Bool = true, everyRow: Bool) throws
        -> (state: HubState, folded: Int, deferred: [ActivityColumn: Int]) {
        noteBoardRead()
        guard let seq = state.seq else { throw Failure.gap }
        let expected = Cursor(db: state.db, seq: seq)
        let epochAtStart = try committedHistoryEpoch()
        let decoder = JSONDecoder()
        // each decode of this reading, for the check of its work (`recordingReads`)
        var decodes = 0
        func task(_ data: Data) throws -> FleetTask { decodes += 1; return try decoder.decode(FleetTask.self, from: data) }
        func keyList(_ keys: some Sequence<String>) throws -> Arg { .json(try JSONEncoder().encode(keys.sorted())) }
        let start = since
            ?? period.start(now: Date(timeIntervalSince1970: state.time), calendar: .current)?.timeIntervalSince1970
        // A period's first moment as a number with no affinity: CAST gave the comparison REAL affinity, which the
        // expression of the index of moves has not, so SQLite could not take its range (reader B of R24). Every row's
        // reading keeps the earlier form: the check that both take the same rows.
        let date = start.map { _ in " AND (\(Self.moved)) >= " + (everyRow ? "CAST(?1 AS REAL)" : "?1+0.0") } ?? ""
        let owner = agent == nil ? "" : " AND value->>'$.owner'=?\(start == nil ? 1 : 2)"
        var filter = start.map { [Arg.text(String($0))] } ?? []
        if let agent { filter.append(.text(agent)) }
        let plain = "kind='tasks' AND (\(Self.routine))" + date + owner
        let paginate = !limits.isEmpty && state.agents.allSatisfy { $0.limit == nil }
        let other = "kind='tasks' AND NOT (\(Self.routine))" + (paginate ? " AND NOT (\(Self.simpleOpen))" : "")
        let unique = "NOT EXISTS(SELECT 1 FROM tasks t WHERE t.kind=h.kind AND t.key=h.key)"
        // The older blocks through `index` (`INDEXED BY`, `boardIndexes`): a period's results by the index of moves, a
        // lane by the index of open tasks; with no ANALYZE the planner took the primary key and read every older task at
        // each reading (reader B of R24). Every row's reading takes the planner's choice.
        func history(_ index: String?) -> String { "history h" + (everyRow ? "" : index.map { " INDEXED BY \($0)" } ?? "") }
        func select(_ condition: String, index: String? = nil) -> String {
            "SELECT value FROM tasks WHERE \(condition) UNION ALL SELECT value FROM \(history(index)) WHERE \(condition) AND \(unique)"
        }
        let done = start == nil ? nil : "history_board_done"
        var result = state
        var members: [FleetTask]
        var window = Set<String>()
        if everyRow {
            members = try readRows(select(other), []).map(task)
        } else {
            // The window's cards at each reading, and the older blocks' cards decoded once for each change of the
            // blocks (`historyCards`), less those whose key the window holds: its row wins, as in `select`.
            members = try readRows("SELECT value FROM tasks WHERE \(other)", []).map(task)
            window = Set(try readRows("SELECT key FROM tasks WHERE kind='tasks'", []).map { String(decoding: $0, as: UTF8.self) })
            // one copy of the older cards: a page leaves out the older open tasks that its lanes count (`simpleOpen`)
            members += try historyCards().lazy.filter { !window.contains($0.key) && !(paginate && $0.open) }.map(\.task)
        }
        let links = members.flatMap { [$0.parent, $0.job, $0.follows].compactMap { $0 } }
        let ownerWaits = (state.holds ?? []).filter { $0.state != "released" }.map(\.task)
            + (state.outcomes ?? []).filter { $0.state == "unknown" }.map(\.task)
        let selected = Set(links + ownerWaits).union(including)
        // The selected ids that the window does not hold, each once, in the order of the reading's rows (the same at each
        // reading of the same rows), and their older tasks from the kept older rows: read and decoded once for each write
        // of the older blocks, where each reading read and decoded every one (`olderTasks`).
        let windowIds = Set(window.compactMap { Int($0) })
        var taken = Set<Int>()
        let linked = everyRow ? [] : (links + ownerWaits + including.sorted()).filter { !windowIds.contains($0) && taken.insert($0).inserted }
        let linkedOlder = everyRow ? [:] : try olderTasks(linked)
        /// The tasks of the selected ids that `condition` takes: of the window by key, and of the older blocks those that
        /// `keep` takes from the kept older rows; with `every`, of both by key at each reading, as before R24.
        func named(_ condition: String, every: Bool? = nil, keep: (OlderTask) -> Bool) throws -> [FleetTask] {
            guard !selected.isEmpty else { return [] }
            if every ?? everyRow {
                let keyed = condition + " AND key IN (SELECT value FROM json_each(?1))"
                return try readRows(select(keyed), [.json(try JSONEncoder().encode(selected.map(String.init)))]).map(task)
            }
            let mine = windowIds.filter { selected.contains($0) }.map(String.init)
            var rows = mine.isEmpty ? [] : try readRows(
                "SELECT value FROM tasks WHERE \(condition) AND key IN (SELECT value FROM json_each(?1))", [keyList(mine)]).map(task)
            for id in linked { if let older = linkedOlder[id], keep(older) { rows.append(older.task) } }
            return rows
        }
        // The uncommon roots, including roots outside the selected period, can change another card.
        let extra = try named("kind='tasks' AND (\(Self.routine))") { $0.routine }
        let total: Int
        if includeFolded {
            let ordinary = try readRows(select(plain, index: done), filter).map(task)
            members += ordinary.filter { !selected.contains($0.id) }
            total = 0
        } else if !includeFoldedCount {
            total = 0
        } else if start == nil, !everyRow {
            // the count that SQLite keeps for each owner: no read of the history (`keptCountsMake`)
            total = try foldedCount(agent: agent) - extra.filter { agent == nil || $0.owner == agent }.count
        } else {
            let count = "SELECT (SELECT count(*) FROM tasks WHERE \(plain)) + (SELECT count(*) FROM \(history(done)) WHERE \(plain) AND \(unique))"
            guard let raw = try readRows(count, filter).first, let n = Int(String(decoding: raw, as: UTF8.self)) else { throw Failure.invalid }
            total = n - extra.filter { $0.activityTime >= (start ?? -.infinity) && (agent == nil || $0.owner == agent) }.count
        }
        var deferred: [ActivityColumn: Int] = [:]
        if paginate {
            // Holds and inbound links can move a simple task to another lane or join it to a group.
            // Keep each such task whole even when it is below the visible page.
            let simple = "kind='tasks' AND (\(Self.simpleOpen))"
            let whole = try named(simple) { $0.open }
            members += whole
            // A lane leaves out the tasks that it keeps whole: every row's reading names each selected key; else the
            // keys of those tasks, which are the selected keys that a lane can hold, so the list has the window's size.
            let leftOut = everyRow ? Set(selected.map(String.init)) : Set(whole.map { String($0.id) })
            for (lane, status) in [(ActivityColumn.waiting, "submitted"), (.inProgress, "working")] {
                let excluded = leftOut.isEmpty ? "" : " AND key NOT IN (SELECT value FROM json_each(?\(filter.count + 1)))"
                let parameters = leftOut.isEmpty ? filter : filter + [try keyList(leftOut)]
                let condition = simple + " AND value->>'$.state'='\(status)'" + date + owner + excluded
                let visible = max(1, limits[lane] ?? 48)
                let older = history("history_board_open")
                let count = "SELECT (SELECT count(*) FROM tasks WHERE \(condition)) + (SELECT count(*) FROM \(older) WHERE \(condition) AND \(unique))"
                guard let raw = try readRows(count, parameters).first, let n = Int(String(decoding: raw, as: UTF8.self)) else { throw Failure.invalid }
                let sql = """
                    SELECT value FROM (SELECT value,value->>'$.created' AS began,position FROM tasks WHERE \(condition)
                        UNION ALL SELECT value,value->>'$.created',position FROM \(older) WHERE \(condition) AND \(unique))
                    ORDER BY began DESC,position DESC LIMIT ?
                    """
                members += try readRows(sql, parameters + [.integer(Int64(visible))]).map(task)
                deferred[lane] = max(0, n - visible)
            }
        }
        members += extra
        result.tasks = members
        result.needs = try needsPage(limit: Int.max).map { decodes += 1; return try decoder.decode(OwnerNeed.self, from: $0) }
        // Only messages that name these jobs can contribute a title, an owner, or a follow-up link. Each hop's asks are
        // those that no earlier hop took, each once, in the order of the reading's rows.
        let listed = HubState.askFirsts(of: [], asks: result.owner_asks)
        var seen = Set<String>(), messages = [OwnerMessage]()
        func fresh(_ names: [String]) -> [String] { (names + names.compactMap { listed[$0] }).filter { seen.insert($0).inserted } }
        var asks = fresh(members.compactMap(\.ask) + result.needs.compactMap(\.ask))
        let byKey = "kind='messages' AND key IN (SELECT value FROM json_each(?1))"
        func message(_ data: Data) throws -> OwnerMessage { decodes += 1; return try decoder.decode(OwnerMessage.self, from: data) }
        /// The messages of `keys`, of the window and of the older blocks, by key at each reading, as before R24.
        func messagesOfEveryRow(_ keys: Set<String>) throws -> [OwnerMessage] {
            let sql = "SELECT value FROM rows WHERE \(byKey) UNION ALL SELECT value FROM history h WHERE \(byKey) AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key)"
            return try readRows(sql, [.json(try JSONEncoder().encode(keys))]).map(message)
        }
        // The window's messages by key; the older ones from the kept older rows (`olderMessages`), read once for each
        // write of the older blocks, where each reading read each older card's ask again.
        let windowMessages = everyRow || asks.isEmpty ? []
            : Set(try readRows("SELECT key FROM rows WHERE kind='messages'", []).map { String(decoding: $0, as: UTF8.self) })
        func messagesByKey(_ keys: [String]) throws -> [OwnerMessage] {
            let mine = keys.filter { windowMessages.contains($0) }
            let windowRows = mine.isEmpty ? [] : try readRows("SELECT value FROM rows WHERE \(byKey)", [keyList(mine)]).map(message)
            let olderKeys = keys.filter { !windowMessages.contains($0) }
            let older = try olderMessages(olderKeys)
            return windowRows + olderKeys.compactMap { older[$0] }
        }
        for _ in 0...HubState.askHops where !asks.isEmpty {
            let page = try everyRow ? messagesOfEveryRow(Set(asks)) : messagesByKey(asks)
            messages += page
            asks = fresh(page.compactMap(\.ask))
        }
        result.messages = messages
        noteDecodes(decodes)
        // CLI-06: verify atomically in one WAL snapshot that neither cursor nor history/mask epoch moved.
        let end = try committedCursorAndHistoryEpoch()
        guard end.epoch == epochAtStart, end.cursor == expected else { throw Failure.gap }
        return (result, max(0, total), deferred)
    }

    /// **The queries of the older rows that a reading names by key** (`ClientStateDB.olderTasks`, `olderMessages`): an
    /// older task that is a routine result or a simple open task, with which of them it is (a reading takes no other
    /// older task by its key: readers A and B of R24, their Could on b0331529a5), and an older message.
    static let olderTasksQuery = """
        SELECT key,value,CASE WHEN \(routine) THEN 1 ELSE 0 END,CASE WHEN \(simpleOpen) THEN 1 ELSE 0 END
          FROM history h WHERE kind='tasks' AND key IN (SELECT value FROM json_each(?1)) AND ((\(routine)) OR (\(simpleOpen)))
        """
    static let olderMessagesQuery = "SELECT key,value,0,0 FROM history h WHERE kind='messages' AND key IN (SELECT value FROM json_each(?1))"
}
