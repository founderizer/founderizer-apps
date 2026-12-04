import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// The fleet and the chats kept between launches.
extension MobileStore {
    // MARK: The fleet and the chats kept between launches

    /// The last compact read as the hub sent it, with its tag and when it came, for one hub.
    struct KeptSnapshot: Codable, Sendable {
        let hub: String
        let etag: String?
        let at: Double
        let body: Data
    }

    /// The compact read that the last launch kept for this hub, or nil.
    static func keptSnapshot(_ file: URL, hub: URL) -> (snapshot: MobileSnapshot, etag: String?, at: Date)? {
        guard let data = try? Data(contentsOf: file),
              let kept = try? JSONDecoder().decode(KeptSnapshot.self, from: data), kept.hub == hub.absoluteString,
              let snapshot = try? MobileSnapshot.decode(kept.body)
        else { return nil }
        return (snapshot, kept.etag, Date(timeIntervalSince1970: kept.at))
    }

    /// Writes each new compact read to this phone, so the next launch draws the fleet in its first frame. A copy of
    /// what the hub said: nothing is sent from it, and its first read replaces it. The sample fleet is not kept.
    /// **Its encoding and its write go off the main actor, at most once in `keptWait`** (`KeptWrites`): the newest read
    /// that waits is the one written.
    func keepSnapshot(_ body: Data, etag: String?) {
        guard !sample else { return }
        let kept = KeptSnapshot(hub: hub.absoluteString, etag: etag, at: Date().timeIntervalSince1970, body: body)
        keptWrites.keep(snapshotFile, every: keptWait) { try? JSONEncoder().encode(kept) }
    }

    /// The chats as this phone holds them, for one hub and one hub generation.
    struct KeptChats: Decodable {
        let hub: String
        let db: String
        let chats: [String: [MobileChatItem]]
    }

    /// The chats that the last launch kept for this hub, or nil.
    static func keptChats(_ file: URL, hub: URL) -> KeptChats? {
        guard let data = try? Data(contentsOf: file),
              let kept = try? JSONDecoder().decode(KeptChats.self, from: data), kept.hub == hub.absoluteString
        else { return nil }
        return kept
    }

    /// Writes the chats to this phone, the newest 40 items of each, in the hub's own words, so the next launch opens
    /// a chat drawn with them and a chat stays drawn while the hub is away. It is a copy of what the hub said, and
    /// nothing is sent from it: the first read of a launch replaces it. The sample fleet is not kept.
    /// **Its encoding and its write go off the main actor, at most once in `keptWait`** (`KeptWrites`): every chat went
    /// to JSON on the main actor at each change of one.
    func keepChats() {
        guard !sample, let database = snapshot?.db ?? keptDatabase else { return }
        let chats = chatItems, place = hub.absoluteString
        keptWrites.keep(chatsFile, every: keptWait) {
            let wire = chats.mapValues { items in items.suffix(40).map { item in item.wire } }
            return try? JSONSerialization.data(withJSONObject: ["hub": place, "db": database, "chats": wire])
        }
    }

    /// **The kept files that wait for their write are written now, and the call returns once they are on the disk**:
    /// the app leaves the front (`scenePhase` is no longer active), and iOS may end it there before a write's wait.
    func flushKept() { keptWrites.flush() }
}

/// **The writes of the files that the store keeps between launches** (`keepSnapshot`, `keepChats`; slice 5). One
/// serial queue makes them off the main actor, which encoded the whole reading and wrote it at every read that changed
/// something, and every chat at each change of one. Each file is written at most once in its wait, with only the newest
/// content that it was given, made when the queue writes it: the first write of a quiet file goes at once, and the next
/// ones gather until the wait has passed since the last. Each write is atomic and has complete protection, as before,
/// in the same form, so a file of an earlier build reads as it did.
final class KeptWrites: @unchecked Sendable {
    /// The content of a file, made on the queue when it is written; nil writes nothing.
    typealias Content = @Sendable () -> Data?
    /// How each file is written: whole or not at all, and readable only while the phone is unlocked.
    static let options: Data.WritingOptions = [.atomic, .completeFileProtection]
    private let queue = DispatchQueue(label: "founderizer.mobile.kept-writes", qos: .utility)
    private let lock = NSLock()
    /// Under `lock`: the newest content of each file that waits for its write.
    private var waiting: [URL: Content] = [:]
    /// Under `lock`: the files whose write is on its way to the queue.
    private var due = Set<URL>()
    /// Under `lock`: when each file was last taken for a write, on a clock that only goes forward.
    private var takenAt: [URL: TimeInterval] = [:]

    /// `content` is the newest of `file`: it is written at once when the file was not written in the last `wait`
    /// seconds, else when they have passed, unless newer content takes its place first. A `wait` of none writes it
    /// before the call returns, after each write of the file on its way.
    func keep(_ file: URL, every wait: TimeInterval, _ content: @escaping Content) {
        guard wait > 0 else {
            lock.withLock { waiting[file] = nil }
            queue.sync { Self.write(content(), to: file) }
            return
        }
        let delay = lock.withLock { () -> TimeInterval? in
            waiting[file] = content
            guard due.insert(file).inserted else { return nil }
            let since = takenAt[file].map { ProcessInfo.processInfo.systemUptime - $0 } ?? wait
            return max(0, wait - since)
        }
        guard let delay else { return }
        let write: @Sendable () -> Void = { [self] in
            let content = self.lock.withLock { () -> Content? in
                self.due.remove(file)
                return self.take(file)
            }
            if let content { KeptWrites.write(content(), to: file) }
        }
        if delay == 0 { queue.async { write() } } else { queue.asyncAfter(deadline: .now() + delay) { write() } }
    }

    /// **Every write that waits goes now, and the call returns once each is on the disk** (`MobileStore.flushKept`).
    func flush() {
        queue.sync {
            let all = lock.withLock { () -> [(URL, Content)] in
                Array(waiting.keys).compactMap { file in take(file).map { (file, $0) } }
            }
            for (file, content) in all { Self.write(content(), to: file) }
        }
    }

    /// **The write of `file` that waits never goes**: what it holds belongs to what the store forgot. A write of it that
    /// the queue makes now ends as it is.
    func cancel(_ file: URL) { lock.withLock { waiting[file] = nil } }

    /// **`file` leaves the disk after each write of it on its way, and no write that waits brings it back**
    /// (`MobileStore.forgetGeneration`). The call returns once it is gone.
    func remove(_ file: URL) {
        cancel(file)
        queue.sync { _ = try? FileManager.default.removeItem(at: file) }
    }

    /// Under `lock`: the content that waits for `file`, which leaves the list, with the time of its write.
    private func take(_ file: URL) -> Content? {
        guard let content = waiting.removeValue(forKey: file) else { return nil }
        takenAt[file] = ProcessInfo.processInfo.systemUptime
        return content
    }

    private static func write(_ data: Data?, to file: URL) {
        guard let data else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: options)
    }
}
