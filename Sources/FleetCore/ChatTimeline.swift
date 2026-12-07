import CryptoKit
import Foundation

public enum ChatEntry: Identifiable, Equatable, Sendable {
    case message(OwnerMessage), report(ManagerReport)
    public var id: String {
        switch self { case .message(let item): "message-\(item.id)"; case .report(let item): "report-\(item.id)" }
    }
    public var created: Double {
        switch self { case .message(let item): item.created; case .report(let item): item.created }
    }
    public var agent: String {
        switch self { case .message(let item): item.chatRecipient; case .report(let item): item.chatAgent }
    }
}

/// Rebuild only when chat data changes, not for every heartbeat or usage refresh.
public struct ChatTimeline: Sendable {
    private var messages: [OwnerMessage] = []
    private var reports: [ManagerReport] = []
    private var rows: [String: [ChatEntry]] = [:]
    private var database: ClientStateDB?
    private var kept = Kept()
    /// **The logins' mark of the cache (`ClientStateDB.mask`) when this timeline was made of it**, read ahead or at its
    /// draws: its pages and counts are the cache's rows under that mark while the cache holds it (`markHolds`). nil for a
    /// timeline of a reading's own rows and for a cache that refused the read; `.some(nil)` for a hub that masks nothing.
    /// The app makes a timeline again at each other mark (`FleetStore.timelineStands`), so no page of the mark before is
    /// drawn, and empties what it read of their words (`FleetStore.settleWords`).
    public private(set) var madeUnder: String??
    /// The timeline read its chats ahead (`warmed`): their pages and counts are in memory, under `madeUnder`.
    public private(set) var readAhead = false
    public init() {}
    public init(database: ClientStateDB) {
        self.database = database
        do {
            let mask = try database.mask()
            madeUnder = .some(mask)
        } catch { madeUnder = nil }
    }

    /// **The pages and counts that this timeline read from the cache** (Slice 1). A timeline of the cache is made for one
    /// reading (`FleetStore.updateTimeline`), and a chat and its row in the sidebar ask for the same page and count at
    /// each draw: each is read once. A smaller page is the end of a larger one, and a page shorter than it asked for
    /// holds the whole chat, so its length is the count.
    final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        /// Each agent's largest page: how many rows it asked for, its rows, the oldest first (nil: a row that is neither
        /// a message nor a report), and the digest of the cache's bytes that they were decoded from (`digest`).
        private var pages: [String: (limit: Int, rows: [ChatEntry?], digest: SHA256.Digest)] = [:]
        private var counts: [String: Int] = [:]

        func page(_ agent: String, limit: Int) -> [ChatEntry?]? {
            lock.withLock { pages[agent].flatMap { $0.limit >= limit ? Array($0.rows.suffix(limit)) : nil } }
        }
        /// The rows of the page of `limit` rows that the cache's bytes of `digest` decode to, when this kept them.
        func rows(_ agent: String, limit: Int, digest: SHA256.Digest) -> [ChatEntry?]? {
            lock.withLock { pages[agent].flatMap { $0.limit == limit && $0.digest == digest ? $0.rows : nil } }
        }
        func keep(_ agent: String, limit: Int, rows: [ChatEntry?], digest: SHA256.Digest) {
            lock.withLock {
                if (pages[agent]?.limit ?? -1) < limit { pages[agent] = (limit, rows, digest) }
                if rows.count < limit { counts[agent] = rows.count }
            }
        }
        func count(_ agent: String) -> Int? { lock.withLock { counts[agent] } }
        func keep(_ agent: String, count: Int) { lock.withLock { counts[agent] = count } }

        /// What a page of the cache is, byte for byte: each row's kind and its JSON, in the page's order.
        static func digest(_ page: [(kind: String, data: Data)]) -> SHA256.Digest {
            var hash = SHA256()
            for row in page {
                withUnsafeBytes(of: row.kind.utf8.count) { hash.update(bufferPointer: $0) }
                hash.update(data: Data(row.kind.utf8))
                withUnsafeBytes(of: row.data.count) { hash.update(bufferPointer: $0) }
                hash.update(data: row.data)
            }
            return hash.finalize()
        }
    }

    /// **A timeline of the cache whose chats are read already** (`ReadingPrep`, away from the main thread): the newest
    /// page of `limit` rows of each of `agents`, and its count, so a chat that he opens and each row of the sidebar draw
    /// with no read of the cache and no decode on the main thread. A cache that refused a read leaves that chat to its
    /// draw, as before.
    ///
    /// **A chat whose page is the same bytes as in `previous` takes its decoded rows**, so only a chat that changed is
    /// decoded: only from a timeline that read the same cache, the same file object, under the same logins' mark
    /// (`ClientStateDB.mask`), ahead or at its draws. Its digest holds every byte of the page (`Kept.digest`): words
    /// that were edited, or that a new snapshot masked, under the same ids and count, are other bytes, and so is every
    /// row of another database; the caller gives no `previous` of another database or cache either
    /// (`FleetStore.timelineCarries`).
    ///
    /// **Its rows are all of one mark** (`markHolds`): a snapshot of other logins that came in while it read gives a
    /// timeline that reads each chat at its draw, with no row of the mark before.
    public static func warmed(database: ClientStateDB, agents: [String], limit: Int,
                              previous: ChatTimeline?) -> ChatTimeline {
        var timeline = ChatTimeline(database: database)
        // (nil is a mark too: a hub that masks nothing)
        guard case .some(let mask) = timeline.madeUnder else { return timeline }
        timeline.readAhead = true
        let carried = previous.flatMap { $0.database === database && $0.madeUnder == .some(mask) ? $0.kept : nil }
        let decoder = JSONDecoder()
        for agent in Set(agents) {
            guard let page = try? database.chatPageTyped(agent: agent, limit: limit) else { continue }
            let digest = Kept.digest(page)
            let rows = carried?.rows(agent, limit: limit, digest: digest)
                ?? page.reversed().map { entry($0.kind, $0.data, decoder) }
            timeline.kept.keep(agent, limit: limit, rows: rows, digest: digest)
            if rows.count >= limit, let count = try? database.chatCount(agent: agent) {
                timeline.kept.keep(agent, count: count)
            }
        }
        return timeline.markHolds ? timeline : ChatTimeline(database: database)
    }

    /// The cache holds a snapshot of the mark that this timeline was made under (`madeUnder`): false after a snapshot or
    /// a change of other logins, for a cache that refused the read and for a timeline of a reading's own rows. One read
    /// of the cache's header (`ClientStateDB.mask`), which reads no chat.
    public var markHolds: Bool {
        guard case .some(let mask) = madeUnder, let database else { return false }
        do { return try database.mask() == mask } catch { return false }
    }

    /// This timeline reads `cache`, the same file object: a warmed timeline of a reading is drawn only with its cache.
    public func reads(_ cache: ClientStateDB) -> Bool { database === cache }

    public mutating func update(messages: [OwnerMessage], reports: [ManagerReport]) -> Bool {
        guard database != nil || self.messages != messages || self.reports != reports else { return false }
        database = nil
        kept = Kept()
        madeUnder = nil; readAhead = false
        self.messages = messages; self.reports = reports
        let entries = messages.map(ChatEntry.message) + reports.map(ChatEntry.report)
        rows = Dictionary(grouping: entries, by: \.agent).mapValues { $0.sorted { ($0.created, $0.id) < ($1.created, $1.id) } }
        return true
    }
    public func entries(for agent: String, limit: Int = 60) -> [ChatEntry] {
        if let database {
            let limit = max(0, limit)
            if let page = kept.page(agent, limit: limit) { return page.compactMap { $0 } }
            if let page = try? database.chatPageTyped(agent: agent, limit: limit) {
                let decoder = JSONDecoder()
                let rows = page.reversed().map { Self.entry($0.kind, $0.data, decoder) }
                kept.keep(agent, limit: limit, rows: rows, digest: Kept.digest(page))
                return rows.compactMap { $0 }
            }
        }
        return Array((rows[agent] ?? []).suffix(max(0, limit)))
    }
    public func count(for agent: String) -> Int {
        if let database {
            if let count = kept.count(agent) { return count }
            guard let count = try? database.chatCount(agent: agent) else { return 0 }
            kept.keep(agent, count: count)
            return count
        }
        return rows[agent]?.count ?? 0
    }

    /// One row of a chat as the type that its kind names; the other type only for a row that its own does not decode.
    private static func entry(_ kind: String, _ data: Data, _ decoder: JSONDecoder) -> ChatEntry? {
        func message() -> ChatEntry? { (try? decoder.decode(OwnerMessage.self, from: data)).map(ChatEntry.message) }
        func report() -> ChatEntry? { (try? decoder.decode(ManagerReport.self, from: data)).map(ChatEntry.report) }
        return kind == "reports" ? report() ?? message() : message() ?? report()
    }
}

/// **His words on their way, drawn from the request that the outbox saved before the POST** (fix round 3, item 11; D-6,
/// B-MOT-14): his bubble and the empty field in the frame he sends a message, and a request's card folded in the frame
/// he answers it, until the reading that holds the hub's own copy, which takes their place by the request's id. The
/// field emptied with the hub's receipt and his message came only with the reading after it: one and two round trips
/// after Return on his hub, with an empty field and no message between the two.
public enum WordsOnTheirWay {
    /// The saved request of a message or an answer that `belongs` to the chat or the card that asks, as said: `pending`
    /// while it is on its way or waits for its receipt — not a command, not a correction, and not one that the hub
    /// refused, which is his to change or discard — else `kept`, the one that view saw go, once the hub's `receipt`
    /// confirmed it: the store lets a request go with its receipt, a round trip before the reading that holds the hub's
    /// copy. Only on the request's own hub and generation.
    public static func request(pending: PendingRequest?, kept: PendingRequest?, receipt: SendReceipt?, hub: URL,
                               database: String?, where belongs: (PendingRequest) -> Bool) -> PendingRequest? {
        func here(_ request: PendingRequest) -> Bool {
            request.hub == hub && request.database == database && request.command == nil
                && request.replacesRequestID == nil && belongs(request)
        }
        if let pending, pending.refusal == nil, here(pending) { return pending }
        if let kept, here(kept), receipt?.matches(kept) == true { return kept }
        return nil
    }

    /// His message to `agent` on its way, until `messages`, the fleet's reading, hold the hub's copy of it.
    public static func message(to agent: String, pending: PendingRequest?, kept: PendingRequest?, receipt: SendReceipt?,
                               hub: URL, database: String?, messages: [OwnerMessage]) -> PendingRequest? {
        guard let request = request(pending: pending, kept: kept, receipt: receipt, hub: hub, database: database,
                                    where: { $0.needID == nil && ($0.recipient ?? "manager") == agent }),
              !messages.contains(where: {
                  $0.request_id.caseInsensitiveCompare(request.requestID.uuidString) == .orderedSame
              })
        else { return nil }
        return request
    }

    /// The same, with the hub's copy found in `reading` by its id alone (`HubState.message(requestID:)`), never by its
    /// whole history of messages: a chat and a card draw it at each update (R24b).
    public static func message(to agent: String, pending: PendingRequest?, kept: PendingRequest?, receipt: SendReceipt?,
                               hub: URL, reading: HubState?) -> PendingRequest? {
        message(to: agent, pending: pending, kept: kept, receipt: receipt, hub: hub, database: reading?.db, messages: [])
            .flatMap { reading?.message(requestID: $0.requestID.uuidString) == nil ? $0 : nil }
    }

    /// His answer to `need` on its way, while the reading still has the request open.
    public static func answer(to need: OwnerNeed, pending: PendingRequest?, kept: PendingRequest?, receipt: SendReceipt?,
                              hub: URL, database: String?) -> PendingRequest? {
        guard need.isOpen else { return nil }
        return request(pending: pending, kept: kept, receipt: receipt, hub: hub, database: database,
                       where: { $0.needID == need.id })
    }

    /// What a field shows of `draft`: nothing while the draft is the words on their way, which the store clears itself
    /// with the hub's receipt; words he writes meanwhile are his next draft.
    public static func field(_ draft: String, sending request: PendingRequest?) -> String {
        guard let request, draft.trimmingCharacters(in: .whitespacesAndNewlines) == request.text else { return draft }
        return ""
    }
}

extension OwnerMessage {
    /// **His message as the request that carries it says it, before the hub's copy is read** (`WordsOnTheirWay`): under
    /// the request's own id, which the hub's copy keeps, so that copy takes its place where it stands. Its time is this
    /// Mac's until the hub's comes; its files come with the hub's copy.
    public init(onItsWay request: PendingRequest) {
        request_id = request.requestID.uuidString.lowercased()
        recipient = request.recipient
        replaces_request_id = request.replacesRequestID
        kind = request.needID == nil ? "message" : "answer"
        need_id = request.needID
        text = request.text
        event_id = 0
        created = request.createdAt.timeIntervalSince1970
        read_at = nil
        edited = nil
        client = request.client
        origin = nil
        attachments = nil
        asked = nil
        ask = request.ask
        about = request.about.map { MessageAbout(place: $0, title: nil) }
        mentions = request.mentions.map(MessageMentions.init)
    }
}
