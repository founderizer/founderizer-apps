import Foundation

/// **The cursor's cache of the hub that a store reads** (R24's `ClientStateDB`; R25: the Mac's and the iPhone's stores
/// kept the same rule twice): one cache open at a time, for one hub address, in its own folder under the store's
/// folder (`ClientStateDB.file`). The stream's frames and the reads' changes go into it (`StoreEngine`, the stores'
/// reads), and a cache that cannot be read or written, or the cache of a hub that the store left, goes with its folder.
public struct CursorCache: Sendable {
    /// The store's folder, which holds each hub's folder.
    public let folder: URL
    public let view: ClientStateDB.View
    /// The cache that is open, and its hub.
    public private(set) var current: (hub: URL, store: ClientStateDB)?

    public init(folder: URL, view: ClientStateDB.View) {
        self.folder = folder
        self.view = view
    }

    /// The hub whose cache is open, or nil.
    public var hub: URL? { current?.hub }
    /// The cache that is open, or nil.
    public var store: ClientStateDB? { current?.store }

    /// The cache of `hub`, opened once: the open cache of another hub closes.
    public mutating func open(_ hub: URL) throws -> ClientStateDB {
        if let current, current.hub == hub { return current.store }
        let store = try ClientStateDB(file: ClientStateDB.file(for: hub, in: folder), view: view)
        current = (hub, store)
        return store
    }

    /// The cache of `hub` goes, its folder with it; the next one starts from an empty file.
    public mutating func drop(_ hub: URL) {
        if current?.hub == hub { current = nil }
        try? FileManager.default.removeItem(at: ClientStateDB.file(for: hub, in: folder).deletingLastPathComponent())
    }

    /// The open cache closes, and its folder stays for the next read of its hub.
    public mutating func close() { current = nil }
}
