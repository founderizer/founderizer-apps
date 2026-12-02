import Foundation

extension HubState {
    /// Carry forward the history that this Mac already has. Only the identities named by the hub
    /// change. A new block or cutoff still takes the existing reconciliation path, including its
    /// treatment of a row that left the window before the hub sent its historical block.
    public func replacingWindow(of shown: HubState, previous: HubState,
                                changed: [String: Set<String>]) -> HubState? {
        guard shown.db == db, previous.db == db, previous.older_tasks == older_tasks,
              previous.older_rows == older_rows else { return nil }
        var result = self
        if older_tasks != nil {
            result.older_tasks = nil
            func rows<Row: Identifiable>(_ kind: String, _ held: [Row], _ window: [Row]) -> [Row] where Row.ID == Int {
                Self.replacing(held, with: window, ids: Set((changed[kind] ?? []).compactMap(Int.init)), by: \.id)
            }
            result.tasks = rows("tasks", shown.tasks, tasks)
            result.notes = rows("notes", shown.notes, notes)
            result.permissions = rows("permissions", shown.permissions, permissions)
            if let holds { result.holds = rows("holds", shown.holds ?? [], holds) }
            if let steers { result.steers = rows("steers", shown.steers ?? [], steers) }
            if let outcomes { result.outcomes = rows("outcomes", shown.outcomes ?? [], outcomes) }
        }
        if let heads = older_rows {
            result.older_rows = nil
            if heads.needs != nil {
                let ids = Set((changed["needs"] ?? []).compactMap(Int.init))
                result.needs = Self.replacing(shown.needs, with: needs, ids: ids, by: \.id)
            }
            if heads.reports != nil {
                let ids = Set((changed["reports"] ?? []).compactMap(Int.init))
                result.reports = Self.replacing(shown.reports, with: reports, ids: ids, by: \.id)
            }
            if heads.messages != nil {
                // Messages are ordered by (created,request_id). Their stable identity is request_id alone.
                let ids = changed["messages"] ?? []
                var kept = shown.messages
                for id in ids {
                    let before = previous.messages.first { $0.id == id }
                    let after = messages.first { $0.id == id }
                    // An edit to an archived row is a tombstone in the window. Its block owns the copy.
                    if let before, let index = Self.messageIndex(before, in: kept), kept[index].id == id {
                        kept.remove(at: index)
                    }
                    if let after {
                        let index = Self.messagePosition(after, in: kept)
                        if index < kept.count && kept[index].id == id { kept[index] = after }
                        else { kept.insert(after, at: index) }
                    }
                }
                result.messages = kept
            }
        }
        return result
    }

    /// Reconstruct the bounded live window from one change set. The previous window contains no
    /// historical blocks. Unchanged arrays share their existing Swift storage.
    func patching(_ previous: HubState, changed: [String: Set<String>]) -> HubState {
        var result = self
        func rows<Row: Identifiable>(_ name: String, _ held: [Row], _ patch: [Row]) -> [Row] where Row.ID == Int {
            Self.replacing(held, with: patch, ids: Set((changed[name] ?? []).compactMap(Int.init)), by: \.id)
        }
        result.tasks = rows("tasks", previous.tasks, tasks)
        result.notes = rows("notes", previous.notes, notes)
        result.permissions = rows("permissions", previous.permissions, permissions)
        result.reports = rows("reports", previous.reports, reports)
        result.needs = rows("needs", previous.needs, needs)
        if let holds { result.holds = rows("holds", previous.holds ?? [], holds) }
        if let outcomes { result.outcomes = rows("outcomes", previous.outcomes ?? [], outcomes) }
        if let steers { result.steers = rows("steers", previous.steers ?? [], steers) }
        let ids = changed["messages"] ?? []
        var kept = previous.messages
        for id in ids {
            if let index = kept.firstIndex(where: { $0.id == id }) { kept.remove(at: index) }
            if let next = messages.first(where: { $0.id == id }) {
                kept.insert(next, at: Self.messagePosition(next, in: kept))
            }
        }
        result.messages = kept
        return result
    }

    private static func replacing<Row, ID: Comparable & Hashable>(
        _ shown: [Row], with window: [Row], ids: Set<ID>, by key: KeyPath<Row, ID>
    ) -> [Row] {
        guard !ids.isEmpty else { return shown }
        var result = shown
        for id in ids {
            let at = position(in: result) { $0[keyPath: key] < id }
            let inWindow = position(in: window) { $0[keyPath: key] < id }
            if inWindow < window.count && window[inWindow][keyPath: key] == id {
                if at < result.count && result[at][keyPath: key] == id { result[at] = window[inWindow] }
                else { result.insert(window[inWindow], at: at) }
            } else if at < result.count && result[at][keyPath: key] == id { result.remove(at: at) }
        }
        return result
    }

    private static func position<Row>(in rows: [Row], before: (Row) -> Bool) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let mid = low + (high - low) / 2
            if before(rows[mid]) { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private static func messagePosition(_ row: OwnerMessage, in rows: [OwnerMessage]) -> Int {
        position(in: rows) { ($0.created, $0.id) < (row.created, row.id) }
    }

    private static func messageIndex(_ row: OwnerMessage, in rows: [OwnerMessage]) -> Int? {
        let n = messagePosition(row, in: rows)
        return n < rows.count ? n : nil
    }
}
