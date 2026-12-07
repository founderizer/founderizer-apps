import Foundation

/// The keyboard needs the open IDs in order. The folded archive needs only its count.
/// The date and ID of an answered row are enough to group a page before its cards appear.
public struct NeedListIndex: Decodable, Sendable {
    public struct End: Decodable, Sendable {
        public let id: Int
        public let at: Double
        public init(id: Int, at: Double) { self.id = id; self.at = at }
    }

    public let open: [Int]
    public let later: [Int]
    public let endedCount: Int
    public let ended: [End]

    public init(needs: [OwnerNeed], endedLimit: Int, now: Double = Date().timeIntervalSince1970) {
        open = needs.filter { $0.isActiveOpen(at: now) }.map(\.id).sorted(by: >)
        later = needs.filter { $0.isLater(at: now) }
            .sorted { (($0.later_until ?? 0), -$0.id) < (($1.later_until ?? 0), -$1.id) }.map(\.id)
        let closed = needs.filter { !$0.isOpen && $0.replaced_by == nil }
        endedCount = closed.count
        ended = endedLimit > 0 ? Array(closed.map { End(id: $0.id, at: $0.answered ?? $0.raised) }
            .sorted { ($0.at, $0.id) > ($1.at, $1.id) }.prefix(endedLimit)) : []
    }
}

extension ClientStateDB {
    private static let visibleEnd = "kind='needs' AND value->>'$.replaced_by' IS NULL AND (value->>'$.answered' IS NOT NULL OR value->>'$.answer' IS NOT NULL)"
    private static let endDate = "coalesce(value->>'$.answered',value->>'$.raised')"
    static let needsIndexes = """
        CREATE INDEX IF NOT EXISTS need_wait_tasks ON tasks(position) WHERE kind='tasks' AND value->>'$.waiting_on' IS NOT NULL;
        CREATE INDEX IF NOT EXISTS ended_needs ON needs(\(endDate) DESC,position DESC,key) WHERE \(visibleEnd);
        CREATE INDEX IF NOT EXISTS history_ended_needs ON history(\(endDate) DESC,position DESC,key) WHERE \(visibleEnd);
        """

    public func needListIndex(endedLimit: Int, now: Double = Date().timeIntervalSince1970, at cursor: Cursor) throws -> NeedListIndex {
        let sql = """
            WITH ended AS NOT MATERIALIZED (
                SELECT position AS id,\(Self.endDate) AS at FROM needs WHERE \(Self.visibleEnd)
                UNION ALL
                SELECT position,\(Self.endDate) FROM history h WHERE \(Self.visibleEnd)
                  AND NOT EXISTS (SELECT 1 FROM needs n WHERE n.kind=h.kind AND n.key=h.key)
            ) SELECT json_object('open',(SELECT json_group_array(position) FROM (
                SELECT position FROM needs WHERE value->>'$.answered' IS NULL AND value->>'$.answer' IS NULL
                  AND (value->>'$.later_until' IS NULL OR CAST(value->>'$.later_until' AS REAL) <= ?1)
                ORDER BY position DESC)),
                'later',(SELECT json_group_array(position) FROM (
                SELECT position FROM needs WHERE value->>'$.answered' IS NULL AND value->>'$.answer' IS NULL
                  AND value->>'$.later_until' IS NOT NULL AND CAST(value->>'$.later_until' AS REAL) > ?1
                ORDER BY CAST(value->>'$.later_until' AS REAL) ASC, position DESC)),
                'endedCount',(SELECT count(*) FROM ended),
                'ended',(SELECT json_group_array(json_object('id',id,'at',at)) FROM (
                    SELECT id,at FROM ended ORDER BY at DESC,id DESC LIMIT ?2)))
            FROM meta WHERE db_id=?3 AND seq=?4
            """
        // CLI-06: bind Double `now` directly so fractional later_until agrees with Swift Double comparison.
        guard let data = try readRows(sql, [.double(now), .integer(Int64(max(0, endedLimit))),
                                            .text(cursor.db), .integer(cursor.seq)]).first
        else { throw Failure.gap }
        return try JSONDecoder().decode(NeedListIndex.self, from: data)
    }

    /// The Needs-you task cards and hand badges use the same owner-wait rules as the Tasks board.
    /// A closed task can still have an unknown outcome or an unconfirmed stop in a historical block.
    /// One read transaction at `cursor`, else `gap`: the tasks and the requests are of one state of the cache.
    public func needsTaskReading(_ state: HubState, at cursor: Cursor) throws -> HubState {
        let outcomes = (state.outcomes ?? []).filter { $0.state == "unknown" }.map(\.task)
        let holds = (state.holds ?? []).filter { $0.state == "not_confirmed" }.map(\.task)
        let ids = try JSONEncoder().encode(Set(outcomes + holds))
        let tasks = """
            WITH wanted(key) AS (SELECT CAST(value AS TEXT) FROM json_each(?1)
                UNION SELECT key FROM tasks WHERE kind='tasks' AND value->>'$.waiting_on' IS NOT NULL)
            SELECT value FROM (
                SELECT key,position,value FROM tasks WHERE kind='tasks' AND key IN wanted
                UNION ALL SELECT key,position,value FROM history h WHERE kind='tasks' AND key IN wanted
                AND NOT EXISTS (SELECT 1 FROM tasks t WHERE t.kind=h.kind AND t.key=h.key)
            ) ORDER BY position
            """
        var result = state
        let decoder = JSONDecoder()
        try reader.snapshot { connection in
            guard try connection.run("SELECT 1 FROM meta WHERE db_id=?1 AND seq=?2", [.text(cursor.db), .integer(cursor.seq)]) == 1
            else { throw Failure.gap }
            result.tasks = try connection.rows(tasks, [.json(ids)]).map { try decoder.decode(FleetTask.self, from: $0) }
            let waiting = Set(result.tasks.compactMap(\.waiting_on))
            if waiting.isEmpty {
                result.needs = []
            } else {
                let refs = try JSONEncoder().encode(waiting)
                let matching = """
                    WITH refs AS (SELECT value FROM json_each(?))
                    SELECT value FROM needs WHERE value->>'$.answered' IS NULL AND value->>'$.answer' IS NULL
                    AND (('N-'||key) IN refs OR ('Q-'||(value->>'$.question')) IN refs) ORDER BY position
                    """
                result.needs = try connection.rows(matching, [.json(refs)]).map { try decoder.decode(OwnerNeed.self, from: $0) }
            }
        }
        return result
    }

    public func needForCard(_ id: Int, at cursor: Cursor) throws -> OwnerNeed? {
        let sql = """
            SELECT value FROM needs WHERE kind='needs' AND key=?1 UNION ALL
            SELECT value FROM history WHERE kind='needs' AND key=?1 LIMIT 1
            """
        return try reader.snapshot { connection in
            // CLI-06: throw Failure.gap on cursor drift rather than conflating drift with deletion.
            guard try connection.run("SELECT 1 FROM meta WHERE db_id=?1 AND seq=?2",
                                     [.text(cursor.db), .integer(cursor.seq)]) == 1
            else { throw Failure.gap }
            return try connection.rows(sql, [.text(String(id))]).first.map {
                try JSONDecoder().decode(OwnerNeed.self, from: $0)
            }
        }
    }
}
