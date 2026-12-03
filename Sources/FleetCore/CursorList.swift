import Foundation

/// HubState keeps its public Array API. A screen that needs history asks SQLite for its page.
/// A caller that needs the complete array gets the rows of this exact reading, once, while the cache can still give
/// them (also at a later cursor, with the reading's own window: `ClientStateDB.Version`); after that, its own window.
/// **A lookup by id and a narrow read never load the whole list** (R24b): the window first, then one read of the cache
/// (`row(id:)`, `rows(_:_:matches:)`). Each read of `wrappedValue` that loads is one `ClientStateDB.completeLoads`.
@propertyWrapper public struct CursorList<Row: Decodable & Sendable>: Decodable, Sendable {
    private final class Historical: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [Row]?
        private var version: ClientStateDB.Version?
        let kind: String
        /// The reading's own window, which a read takes from memory once the cache holds a later cursor.
        let window: ClientStateDB.Window<Row>
        init(_ version: ClientStateDB.Version, _ kind: String, _ window: ClientStateDB.Window<Row>) {
            self.version = version
            self.kind = kind
            self.window = window
        }
        func rows(fallback: [Row]) -> [Row] {
            lock.withLock {
                if let value { return value }
                let loaded = (try? version?.complete(Row.self, kind: kind, window: window)) ?? fallback
                value = loaded
                version = nil
                return loaded
            }
        }
        /// `loaded` over the rows that a caller loaded already, else `read` of the reading in the cache; nil when the
        /// cache can give this reading's rows no more, and the caller then keeps its window.
        func read<T>(loaded: ([Row]) -> T, _ body: (ClientStateDB.Version, String, ClientStateDB.Window<Row>) throws -> T) -> T? {
            lock.withLock {
                if let value { return loaded(value) }
                return version.flatMap { try? body($0, kind, window) }
            }
        }
    }

    var window: [Row]
    private var historical: Historical?
    public var wrappedValue: [Row] {
        get { historical?.rows(fallback: window) ?? window }
        set { window = newValue; historical = nil }
    }
    public init(wrappedValue: [Row]) { window = wrappedValue }
    public init(from decoder: Decoder) throws { window = try [Row](from: decoder) }

    /// The reading of the cache behind this list, nil for rows in memory alone: two lists with the same one hold the
    /// same rows, and a caller that needs them in memory does not take a list that has one (`replacingWindow`).
    var history: ObjectIdentifier? { historical.map(ObjectIdentifier.init) }

    /// **The rows that `matches`**, in the list's order: over the rows in memory, else over one read of the index of
    /// `field` in the cache (`ClientStateDB.narrow`), whose rows are each one whose `field` is `value`. Every row that
    /// `matches` must have that value.
    func rows(_ field: String, _ value: ClientStateDB.Arg, matches: (Row) -> Bool) -> [Row] {
        guard let historical else { return window.filter(matches) }
        return historical.read(loaded: { $0.filter(matches) }) {
            try $0.matching(Row.self, kind: $1, field: field, value: value, window: $2, matches: matches).filter(matches)
        } ?? window.filter(matches)
    }

    /// Whether the list has a row that `matches`: the window first, then the first row of the cache (whose `field` is
    /// `value`, which must say what `matches` says).
    func contains(_ field: String? = nil, _ value: ClientStateDB.Arg? = nil, matches: (Row) -> Bool) -> Bool {
        if window.contains(where: matches) { return true }
        return historical?.read(loaded: { $0.contains(where: matches) }) { version, kind, window in
            if let field, let value {
                return try !version.matching(Row.self, kind: kind, field: field, value: value, limit: 1, window: window,
                                             matches: matches).isEmpty
            }
            return try version.exists(Row.self, kind: kind, window: window)
        } == true
    }

    /// One row by its key: the window first (`matches`), then the key's row in the cache.
    func row(key: String, matches: (Row) -> Bool) -> Row? {
        if let row = window.first(where: matches) { return row }
        return historical?.read(loaded: { $0.first(where: matches) }) { try $0.one(Row.self, kind: $1, key: key, window: $2) } ?? nil
    }
}

extension CursorList where Row: Identifiable {
    /// **The rows of `kind` of the reading `version`, with this list as its window** (`HubState.withHistory`). `before`:
    /// the list's order, as the cache has it (`ClientStateDB.Version`), for a read at a later cursor.
    mutating func withHistory(_ version: ClientStateDB.Version, kind: String, before: @escaping (Row, Row) -> Bool) {
        historical = Historical(version, kind, .init(window, key: { "\($0.id)" }, before: before))
    }

    /// The same rows, by id and in their order. Two lists of one reading of the cache are the same without a load;
    /// a list of the cache and one in memory are taken as different, and the caller draws again.
    func sameRows(as other: Self) -> Bool {
        guard history == nil && other.history == nil else { return history == other.history }
        return window.lazy.map(\.id).elementsEqual(other.window.lazy.map(\.id))
    }
}

extension CursorList where Row: Identifiable, Row.ID == Int {
    /// A list in the order of its ids, as the cache has a list whose position is its id.
    mutating func withHistory(_ version: ClientStateDB.Version, kind: String) {
        withHistory(version, kind: kind) { $0.id < $1.id }
    }

    /// **One row by its id**, never the whole list: the window, then its row in the cache.
    func row(id: Int) -> Row? { row(key: String(id)) { $0.id == id } }
}
