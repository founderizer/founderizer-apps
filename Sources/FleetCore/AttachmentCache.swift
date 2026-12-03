import Foundation

/// **The bytes of the files of messages that a store holds, by attachment number** (R25: the Mac's and the iPhone's
/// stores kept the same rule twice). Only bytes whose read checked the file's size and SHA-256 are given out
/// (`held(_:)`), because a number can name another file: the hub can give a number again after its file went, and a new
/// generation numbers its files from 1 again. At most `limit` files stay, the oldest read going first; a file that the
/// store `pin`s itself (a sound of the iPhone's sample fleet) stays until the store lets it go.
public struct AttachmentCache: Sendable {
    /// How many files that a read brought stay.
    public let limit: Int
    /// The bytes, by attachment number.
    public private(set) var bytes: [Int: Data] = [:]
    /// The SHA-256 that the read of each file of `bytes` checked.
    private var sums: [Int: String] = [:]
    /// The files that a read brought, oldest first.
    private var order: [Int] = []

    public init(limit: Int) { self.limit = limit }

    /// The bytes held for this file: only bytes whose read checked its size and SHA-256.
    public func held(_ file: MessageAttachment) -> Data? {
        guard let data = bytes[file.id], data.count == file.size, sums[file.id] == file.sha256 else { return nil }
        return data
    }

    /// Bytes are held under this number, whatever file they were read for.
    public func holds(_ id: Int) -> Bool { bytes[id] != nil }

    /// The bytes of a read of `file` that checked them: the newest file, and the oldest goes beyond `limit`.
    public mutating func keep(_ data: Data, of file: MessageAttachment) {
        bytes[file.id] = data
        sums[file.id] = file.sha256
        order.removeAll { $0 == file.id }
        order.append(file.id)
        while order.count > limit, let oldest = order.first {
            bytes[oldest] = nil
            sums[oldest] = nil
            order.removeFirst()
        }
    }

    /// Bytes that the store made itself, which stay until it lets them go (`forget`), whatever the reads bring.
    public mutating func pin(_ data: Data, of file: MessageAttachment) {
        bytes[file.id] = data
        sums[file.id] = file.sha256
    }

    /// What is held under this number goes, so that its file is read again.
    public mutating func forget(_ id: Int) {
        bytes[id] = nil
        sums[id] = nil
        order.removeAll { $0 == id }
    }

    /// Everything goes: another hub or generation, whose numbers name other files.
    public mutating func forgetAll() {
        bytes = [:]
        sums = [:]
        order = []
    }
}
