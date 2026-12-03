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
    struct KeptSnapshot: Codable {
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
    func keepSnapshot(_ body: Data, etag: String?) {
        guard !sample else { return }
        let kept = KeptSnapshot(hub: hub.absoluteString, etag: etag, at: Date().timeIntervalSince1970, body: body)
        guard let data = try? JSONEncoder().encode(kept) else { return }
        try? FileManager.default.createDirectory(at: snapshotFile.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: snapshotFile, options: [.atomic, .completeFileProtection])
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
    func keepChats() {
        guard !sample, let database = snapshot?.db ?? keptDatabase else { return }
        let chats = chatItems.mapValues { $0.suffix(40).map(\.wire) }
        guard let data = try? JSONSerialization.data(withJSONObject: ["hub": hub.absoluteString, "db": database,
                                                                      "chats": chats]) else { return }
        try? FileManager.default.createDirectory(at: chatsFile.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: chatsFile, options: [.atomic, .completeFileProtection])
    }
}
