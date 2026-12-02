import Foundation

/// HubState keeps its public Array API. A screen that needs history asks SQLite for its page.
/// A caller that needs the complete array gets the rows of this exact reading, once, while the cache still holds it;
/// after that, the reading's own window (`ClientStateDB.Version`).
@propertyWrapper public struct CursorList<Row: Decodable & Sendable>: Decodable, Sendable {
    private final class Historical: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [Row]?
        private var version: ClientStateDB.Version?
        let kind: String
        init(_ version: ClientStateDB.Version, _ kind: String) { self.version = version; self.kind = kind }
        func rows(fallback: [Row]) -> [Row] {
            lock.withLock {
                if let value { return value }
                let loaded = (try? version?.complete(Row.self, kind: kind)) ?? fallback
                value = loaded
                version = nil
                return loaded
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
    mutating func withHistory(_ version: ClientStateDB.Version, kind: String) {
        historical = Historical(version, kind)
    }
}
