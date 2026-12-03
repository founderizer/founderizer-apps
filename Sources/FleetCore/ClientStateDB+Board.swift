import Foundation

extension ClientStateDB {
    // A routine, independent result has no card until the existing Done disclosure opens.
    // Other tasks may point *to* it. Those links and owner waits bring it back into the job graph.
    private static let unlinked = """
        coalesce(value->>'$.ask','')='' AND value->>'$.duty_case' IS NULL
        AND value->>'$.job' IS NULL AND value->>'$.parent' IS NULL AND value->>'$.follows' IS NULL
        """
    private static let routine = """
        (coalesce(value->>'$.state','')='canceled' OR
         (coalesce(value->>'$.state','')='completed' AND coalesce(value->>'$.accepted',1)<>0))
        AND \(unlinked)
        """
    private static let simpleOpen = """
        coalesce(value->>'$.state','') IN ('submitted','working') AND value->>'$.parked_until' IS NULL
        AND coalesce(value->>'$.waiting_on','')='' AND value->>'$.limit' IS NULL AND \(unlinked)
        """
    private static let moved = """
        CASE WHEN value->>'$.started' IS NULL THEN value->>'$.created'
             ELSE coalesce(value->>'$.last_activity',value->>'$.started',value->>'$.created') END
        """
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

    public func boardOwners() throws -> [String] {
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
    /// are 24 hours or days in the zone of its costs (`AgentTaskTable.entries`).
    public func boardReading(_ state: HubState, period: ActivityPeriod = .all, since: Double? = nil,
                             agent: String? = nil, includeFolded: Bool = false, limits: [ActivityColumn: Int] = [:],
                             including: Set<Int> = []) throws
        -> (state: HubState, folded: Int, deferred: [ActivityColumn: Int]) {
        guard let seq = state.seq else { throw Failure.gap }
        let expected = Cursor(db: state.db, seq: seq)
        let decoder = JSONDecoder()
        let start = since
            ?? period.start(now: Date(timeIntervalSince1970: state.time), calendar: .current)?.timeIntervalSince1970
        let date = start.map { _ in " AND (\(Self.moved)) >= CAST(?1 AS REAL)" } ?? ""
        let owner = agent == nil ? "" : " AND value->>'$.owner'=?\(start == nil ? 1 : 2)"
        var filter = start.map { [Arg.text(String($0))] } ?? []
        if let agent { filter.append(.text(agent)) }
        let plain = "kind='tasks' AND (\(Self.routine))" + date + owner
        let paginate = !limits.isEmpty && state.agents.allSatisfy { $0.limit == nil }
        let other = "kind='tasks' AND NOT (\(Self.routine))" + (paginate ? " AND NOT (\(Self.simpleOpen))" : "")
        let unique = "NOT EXISTS(SELECT 1 FROM tasks t WHERE t.kind=h.kind AND t.key=h.key)"
        func select(_ condition: String) -> String {
            "SELECT value FROM tasks WHERE \(condition) UNION ALL SELECT value FROM history h WHERE \(condition) AND \(unique)"
        }
        var result = state
        var members = try readRows(select(other), []).map { try decoder.decode(FleetTask.self, from: $0) }
        let links = members.flatMap { [$0.parent, $0.job, $0.follows].compactMap { $0 } }
        let ownerWaits = (state.holds ?? []).filter { $0.state != "released" }.map(\.task)
            + (state.outcomes ?? []).filter { $0.state == "unknown" }.map(\.task)
        let selected = Set(links + ownerWaits).union(including)
        // The uncommon roots, including roots outside the selected period, can change another card.
        let keys = "kind='tasks' AND (\(Self.routine)) AND key IN (SELECT value FROM json_each(?1))"
        let extra = selected.isEmpty ? [] : try readRows(select(keys), [.json(try JSONEncoder().encode(selected.map(String.init)))])
            .map { try decoder.decode(FleetTask.self, from: $0) }
        let total: Int
        if includeFolded {
            let ordinary = try readRows(select(plain), filter).map { try decoder.decode(FleetTask.self, from: $0) }
            members += ordinary.filter { !selected.contains($0.id) }
            total = 0
        } else {
            let count = "SELECT (SELECT count(*) FROM tasks WHERE \(plain)) + (SELECT count(*) FROM history h WHERE \(plain) AND \(unique))"
            guard let raw = try readRows(count, filter).first, let n = Int(String(decoding: raw, as: UTF8.self)) else { throw Failure.invalid }
            total = n - extra.filter { $0.activityTime >= (start ?? -.infinity) && (agent == nil || $0.owner == agent) }.count
        }
        var deferred: [ActivityColumn: Int] = [:]
        if paginate {
            // Holds and inbound links can move a simple task to another lane or join it to a group.
            // Keep each such task whole even when it is below the visible page.
            let simple = "kind='tasks' AND (\(Self.simpleOpen))"
            let exceptions = simple + " AND key IN (SELECT value FROM json_each(?1))"
            if !selected.isEmpty {
                members += try readRows(select(exceptions), [.json(try JSONEncoder().encode(selected.map(String.init)))])
                    .map { try decoder.decode(FleetTask.self, from: $0) }
            }
            for (lane, status) in [(ActivityColumn.waiting, "submitted"), (.inProgress, "working")] {
                let excluded = selected.isEmpty ? "" : " AND key NOT IN (SELECT value FROM json_each(?\(filter.count + 1)))"
                let parameters = selected.isEmpty ? filter : filter + [.json(try JSONEncoder().encode(selected.map(String.init)))]
                let condition = simple + " AND value->>'$.state'='\(status)'" + date + owner + excluded
                let visible = max(1, limits[lane] ?? 48)
                let count = "SELECT (SELECT count(*) FROM tasks WHERE \(condition)) + (SELECT count(*) FROM history h WHERE \(condition) AND \(unique))"
                guard let raw = try readRows(count, parameters).first, let n = Int(String(decoding: raw, as: UTF8.self)) else { throw Failure.invalid }
                let sql = """
                    SELECT value FROM (SELECT value,value->>'$.created' AS began,position FROM tasks WHERE \(condition)
                        UNION ALL SELECT value,value->>'$.created',position FROM history h WHERE \(condition) AND \(unique))
                    ORDER BY began DESC,position DESC LIMIT ?
                    """
                members += try readRows(sql, parameters + [.integer(Int64(visible))]).map { try decoder.decode(FleetTask.self, from: $0) }
                deferred[lane] = max(0, n - visible)
            }
        }
        members += extra
        result.tasks = members
        result.needs = try needsPage(limit: Int.max).map { try decoder.decode(OwnerNeed.self, from: $0) }
        // Only messages that name these jobs can contribute a title, an owner, or a follow-up link.
        var asks = Set(members.compactMap(\.ask) + result.needs.compactMap(\.ask))
        let listed = HubState.askFirsts(of: [], asks: result.owner_asks)
        asks.formUnion(asks.compactMap { listed[$0] })
        var seen = Set<String>(), messages = [OwnerMessage]()
        let byKey = "kind='messages' AND key IN (SELECT value FROM json_each(?1))"
        for _ in 0...HubState.askHops where !asks.isEmpty {
            seen.formUnion(asks)
            let sql = "SELECT value FROM rows WHERE \(byKey) UNION ALL SELECT value FROM history h WHERE \(byKey) AND NOT EXISTS(SELECT 1 FROM rows r WHERE r.kind=h.kind AND r.key=h.key)"
            let page = try readRows(sql, [.json(try JSONEncoder().encode(asks))]).map { try decoder.decode(OwnerMessage.self, from: $0) }
            messages += page
            let next = page.compactMap(\.ask)
            asks = Set(next + next.compactMap { listed[$0] }).subtracting(seen)
        }
        result.messages = messages
        guard try cursor() == expected else { throw Failure.gap }
        return (result, total, deferred)
    }
}
