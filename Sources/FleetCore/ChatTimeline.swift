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
    public init() {}
    public init(database: ClientStateDB) { self.database = database }

    /// **The pages and counts that this timeline read from the cache** (Slice 1). A timeline of the cache is made for one
    /// reading (`FleetStore.updateTimeline`), and a chat and its row in the sidebar ask for the same page and count at
    /// each draw: each is read once. A smaller page is the end of a larger one, and a page shorter than it asked for
    /// holds the whole chat, so its length is the count.
    final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        /// Each agent's largest page: how many rows it asked for, and its rows, the oldest first (nil: a row that is
        /// neither a message nor a report).
        private var pages: [String: (limit: Int, rows: [ChatEntry?])] = [:]
        private var counts: [String: Int] = [:]

        func page(_ agent: String, limit: Int) -> [ChatEntry?]? {
            lock.withLock { pages[agent].flatMap { $0.limit >= limit ? Array($0.rows.suffix(limit)) : nil } }
        }
        func keep(_ agent: String, limit: Int, rows: [ChatEntry?]) {
            lock.withLock {
                if (pages[agent]?.limit ?? -1) < limit { pages[agent] = (limit, rows) }
                if rows.count < limit { counts[agent] = rows.count }
            }
        }
        func count(_ agent: String) -> Int? { lock.withLock { counts[agent] } }
        func keep(_ agent: String, count: Int) { lock.withLock { counts[agent] = count } }
    }

    public mutating func update(messages: [OwnerMessage], reports: [ManagerReport]) -> Bool {
        guard database != nil || self.messages != messages || self.reports != reports else { return false }
        database = nil
        kept = Kept()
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
                kept.keep(agent, limit: limit, rows: rows)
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
