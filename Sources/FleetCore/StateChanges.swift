import Foundation

/// **Changes only of the state** (owner API 1.370, owner feature `state_changes`). The Mac read the whole window of the
/// fleet (`GET /ui/state`) at each change that the hub announced and 3 seconds after its last read: on the first fleet
/// on 26 November 2026 about 1,632 reads an hour, each about 580 KB with gzip, while the rows that changed between two
/// reads 3 seconds apart were about 8 KB. A read that asks with `changes=1` gets `window`, the hub's id of its answer;
/// the next read with `base=<that id>` gets only what changed since: `set` (values, whole), `rows` (for each list of
/// rows that changed, its key, the new order and the new or changed rows) and `remove` (values that went).
///
/// This applies them to the window that this Mac holds, as JSON, and gives the whole window's JSON, which
/// `HubState.decode` reads as it reads a whole answer: the same values, so nothing that reads the state changes. A
/// changes answer that does not apply (another base or generation, a part that this build does not know, a list that
/// is no list of rows, a row that neither side has) throws, and the read takes the whole window once
/// (`HubClient.stateReading(at:present:asking:)`).
public enum StateChanges {
    public static let feature = "state_changes"
    /// What a changes answer carries itself, in place of the base's.
    static let head = ["schema_version", "db", "time", "token", "window"]

    /// A window that this Mac holds, from which the next changes apply: the hub's id of it, the hub, the generation and
    /// its values as JSON. It is made once and never changed.
    public struct Window: @unchecked Sendable {
        public let id: String
        public let hub: URL
        public let db: String
        let values: [String: Any]
    }

    /// How a read of the state asks for it (`ask`): for the whole window with an id, or for the changes from a window.
    public enum Ask: Sendable {
        case whole
        case from(Window)

        var base: Window? {
            if case .from(let window) = self { return window }
            return nil
        }
    }

    /// Why a changes answer does not apply to the window that this Mac holds.
    public enum Failure: Error, Equatable {
        case notAnObject
        /// The answer is of another window than the one this Mac holds, or this Mac holds none.
        case otherBase
        /// The answer is of another generation of the fleet.
        case otherGeneration
        /// A part that this build does not know: the hub sends more than it can apply.
        case unknownPart(String)
        /// Changes of rows for a value that is no list of rows on this Mac, or rows with no key.
        case notRows(String)
        /// The order names a row that neither the window nor the changes have.
        case noRow(String)
        /// One key twice: in the window's rows, in the changed rows or in the order. The hub never sends one, so this
        /// window or these changes are not the hub's.
        case duplicateRow(String)
    }

    /// What one answer of a read that asked gives: the whole window's JSON, the window to keep (nil from a hub that
    /// gave no id), and whether the hub sent the window whole.
    public struct Applied: @unchecked Sendable {
        public let data: Data
        public let window: Window?
        public let whole: Bool
    }

    /// **The whole window once a minute, the resync** (the coordinator's decision of 27 November 2026): it bounds a
    /// silent error, in an apply here or in the hub's changes, to one minute; without it such an error would stand for as
    /// long as the hub keeps the base. It is not there for the reading on the disk, which may hold an applied window
    /// (`LastStateOnDiskTests`).
    public static let resync: TimeInterval = 60
    /// **No changes for ten minutes after a changes answer that did not apply or decode**: a later hub with a shape of
    /// changes that this build does not know costs one request more every ten minutes, and not one at each read.
    public static let pause: TimeInterval = 600

    /// Whether the next read takes the whole window (`resync`): `lastWhole` is the Mac's uptime at its last whole
    /// window, nil before the first one; the uptime stops while the Mac sleeps.
    public static func wholeDue(lastWhole: TimeInterval?, now: TimeInterval) -> Bool {
        guard let lastWhole else { return true }
        return now - lastWhole >= resync
    }

    /// **The whole window at least once in ten minutes on the hub's cursor** (feature `ui_state_stream`): the
    /// journal names each row that a write changes, and this bounds what it cannot name (a row that time alone
    /// changes, such as a closed case that leaves a duty's last three days) and a silent error, to ten minutes. The
    /// snapshot keeps the rows of older blocks (`ClientStateDB.applySnapshot`), so it costs one window.
    public static let cursorResync: TimeInterval = 600

    /// Whether the next cursor read takes the whole window: `lastWhole` as in `wholeDue`. A launch that shows the
    /// cache that it kept reads its changes first, and counts the ten minutes from then.
    public static func cursorWholeDue(lastWhole: TimeInterval?, now: TimeInterval) -> Bool {
        guard let lastWhole else { return false }
        return now - lastWhole >= cursorResync
    }

    /// Whether changes are paused now (`pause`): `failedAt` is the Mac's uptime at the last changes answer that did not
    /// apply or decode, nil when none did.
    public static func paused(failedAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard let failedAt else { return false }
        return now - failedAt < pause
    }

    /// **How the next read asks.** As before (nil) on a hub that does not name the feature, and while changes are
    /// paused. For the whole window when this Mac holds no window of this hub and generation, or at the minute's resync.
    /// Else for the changes from the window that it holds.
    public static func ask(features: [String]?, held: Window?, hub: URL, db: String?, wholeDue: Bool,
                           paused: Bool) -> Ask? {
        guard features?.contains(feature) == true, !paused else { return nil }
        guard !wholeDue, let held, held.hub == hub, held.db == db else { return .whole }
        return .from(held)
    }

    /// One answer of `GET /ui/state?changes=1`, read from `base`, the window that this Mac sent as its base (nil when it
    /// sent none). A whole answer gives its own bytes; a changes answer gives the bytes of the base with the changes.
    public static func apply(_ data: Data, base: Window?, hub: URL) throws -> Applied {
        guard let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.notAnObject }
        guard let changes = answer["changes"] else {
            let window = (answer["window"] as? String).flatMap { id in
                (answer["db"] as? String).map { Window(id: id, hub: hub, db: $0, values: answer) }
            }
            return Applied(data: data, window: window, whole: true)
        }
        guard let base, answer["base"] as? String == base.id else { throw Failure.otherBase }
        guard answer["db"] as? String == base.db else { throw Failure.otherGeneration }
        guard let id = answer["window"] as? String else { throw Failure.unknownPart("window") }
        guard let parts = changes as? [String: Any] else { throw Failure.unknownPart("changes") }
        if let unknown = Set(parts.keys).subtracting(["set", "rows", "remove"]).sorted().first {
            throw Failure.unknownPart(unknown)
        }
        guard let set = (parts["set"] ?? [String: Any]()) as? [String: Any],
              let rows = (parts["rows"] ?? [String: Any]()) as? [String: Any],
              let remove = (parts["remove"] ?? [String]()) as? [String] else { throw Failure.unknownPart("changes") }
        var values = base.values
        for name in remove { values[name] = nil }
        for (name, value) in set { values[name] = value }
        for (name, part) in rows { values[name] = try changedRows(name, part, base: base.values[name]) }
        for name in head { values[name] = answer[name] }
        return Applied(data: try JSONSerialization.data(withJSONObject: values),
                       window: Window(id: id, hub: hub, db: base.db, values: values), whole: false)
    }

    /// The new list of rows of one value: by the key that the hub names, each row of the order from the changes, or
    /// else the base's row of that key.
    private static func changedRows(_ name: String, _ part: Any, base: Any?) throws -> [Any] {
        guard let part = part as? [String: Any] else { throw Failure.unknownPart(name) }
        if let unknown = Set(part.keys).subtracting(["key", "order", "set"]).sorted().first {
            throw Failure.unknownPart("\(name).\(unknown)")
        }
        guard let key = part["key"] as? String, let order = part["order"] as? [Any],
              let changed = part["set"] as? [[String: Any]], let old = base as? [[String: Any]] else {
            throw Failure.notRows(name)
        }
        var rows: [AnyHashable: Any] = [:], new: [AnyHashable: Any] = [:]
        for row in old {
            guard let id = rowKey(row[key]) else { throw Failure.notRows(name) }
            guard rows.updateValue(row, forKey: id) == nil else { throw Failure.duplicateRow(name) }
        }
        for row in changed {
            guard let id = rowKey(row[key]) else { throw Failure.notRows(name) }
            guard new.updateValue(row, forKey: id) == nil else { throw Failure.duplicateRow(name) }
        }
        rows.merge(new) { _, newer in newer }
        var named = Set<AnyHashable>()
        return try order.map { item -> Any in
            guard let id = rowKey(item), let row = rows[id] else { throw Failure.noRow(name) }
            guard named.insert(id).inserted else { throw Failure.duplicateRow(name) }
            return row
        }
    }

    /// A row's key as the hub gives it: a string, compared by its UTF-8 bytes as the hub compares it, or a number that
    /// is not true or false. Swift compares strings by Unicode canonical equivalence: "René" with é as one character
    /// and with e and an accent are one key for Swift and two rows for the hub (the second reader and Codex, 26
    /// November 2026).
    private static func rowKey(_ value: Any?) -> AnyHashable? {
        if let text = value as? String { return AnyHashable(Data(text.utf8)) }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return AnyHashable(number)
    }
}
