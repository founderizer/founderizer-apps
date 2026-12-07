import Foundation

/// The hub's answer to `POST /ui/attachments/<id>/keep` (UI-API.md 1.31). `kept` is nil after a press that let the
/// file go; `going` says whether the hub's next sweep would then take it, which is false while it is kept and false
/// for a file whose message still has its ninety days.
public struct AttachmentKeepReceipt: Decodable, Sendable {
    public let ok: Bool
    public let request_id: String
    public let client: String
    public let attachment: Int
    public let kept: MessageAttachment.Kept?
    public let going: Bool
}

public enum HubError: LocalizedError, Sendable {
    /// A refusal carries what the hub said as one value (`HubRefusal`): its status, its English line, its code and the
    /// names inside it. Every funnel makes it with `HubRefusal.read(status:body:)`.
    case invalidAddress, invalidResponse, refusal(HubRefusal), unavailable

    public var errorDescription: String? {
        switch self {
        case .invalidAddress: String(l10n: "Enter an HTTP or HTTPS hub address without a path or login.")
        case .invalidResponse: String(l10n: "The hub response does not match API version 1.")
        case .refusal(let refusal): String(l10n: "Hub refused the request (\(refusal.status)): \(refusal.words)")
        case .unavailable: String(l10n: "The hub is unavailable. The last received state is shown.")
        }
    }

    /// A refusal that another send of the same request cannot change: bad input, no access, nothing of that name,
    /// too large, the wrong type, registered login text, or a hub that is not serving. 409 is **not** one of them,
    /// and used to be: see `conflict`.
    public var definitiveRefusal: Bool {
        if case .refusal(let refusal) = self {
            return [400, 403, 404, 413, 415, 422, 503].contains(refusal.status)
        }
        return false
    }

    /// A 409. It is a refusal, but not one of the final kind, and that is why it is its own question.
    ///
    /// The hub answers 409 to a write whose `base_revision` or `base_sha256` is no longer the current one, and it
    /// keeps the current one: so the same command against the current base is exactly what the owner meant, and a
    /// save that was dropped here cost him his typing for nothing. It answers 409 to other things as well — a
    /// changed generation, a request UUID used again with another body, an action the state does not allow now —
    /// and no retry settles those. Nothing in the status tells the two apart, and the words are prose this app does
    /// not read, so the sender decides by reading the base again: a base that moved was the stale one.
    public var conflict: Bool {
        if case .refusal(let refusal) = self { return refusal.status == 409 }
        return false
    }

    /// What a refusal that carried no words of its own is called, in one place, so a screen can tell it from a
    /// sentence the hub actually wrote.
    public static let unexplained = "Unexpected HTTP response."

    /// The hub's own sentence for a request it refused, or nil when it gave none.
    ///
    /// Every owner route writes `{"error": "<one line for the owner>"}` beside the status, for the owner to read.
    /// A screen that reports a failed read shows this where the hub wrote one, and its own words only where it did
    /// not — because "HTTP 403" and "HTTP 503" are the same sentence to him, and the hub had written two. The sentence
    /// is the refusal's `words`: the app's own for a code that it knows, in the language of the device.
    public static func said(_ error: Error) -> String? {
        guard case HubError.refusal(let refusal) = error else { return nil }
        return refusal.said
    }
}

/// **One read of a route at a time** (the fix round of 29 October 2026): a GET that is asked for while the same GET
/// is on its way gets that one's answer, and no second request goes. Settings › Apps asked `/ui/team` six times and
/// `/ui/resources` eight times in 0.6 s as it opened, and Manager's chat four routes twice each: every page and list
/// that draws a reading read it for itself. Each duplicate added to every read's time on the owner's hub.
///
/// A caller that is cancelled stops waiting at once, with `CancellationError`, as it would have with a read of its
/// own; the read goes on while another caller waits for it, and stops when none does. Nothing is kept: a read that
/// starts after the answer came is a new read. **A read never joins one that began before a write of this Mac was
/// answered** (`HubWrites`): a page that reads right after its own save must see what it saved.
final class HubReads: @unchecked Sendable {
    static let shared = HubReads()

    /// What one read answered: the bytes, and the response where the read keeps it.
    struct Answer: @unchecked Sendable {
        let data: Data
        let response: HTTPURLResponse?
    }

    private let reads: SharedReads<Answer>

    init(center: NotificationCenter = .default) { reads = SharedReads(center: center) }

    var inFlight: Int { reads.inFlight }

    func share(_ key: String, _ read: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        try await reads.share(key, read)
    }

    /// **The read a request is, for sharing**: a GET of the hub, by its address and its time limits, whichever client
    /// makes it and whatever it accepts (every `/ui` route answers JSON). A write is no read and shares nothing.
    ///
    /// **Only reads with the same time limits share** (review A5, fix round 2): a read runs in the session of the client
    /// that began it, so a 60-second read of `/ui/team` that joined a 10-second one gave up after 10 seconds, and a
    /// 10-second read that joined a 60-second one waited 60.
    ///
    /// **Only reads of one kind share** (`Kind`): a plain read and a bounded read of the same address give their answers
    /// in other forms (a bounded read keeps its response, its own bound and its own refusals), so the one never takes
    /// the other's answer.
    static func key(_ request: URLRequest, in session: URLSessionConfiguration, kind: Kind = .data) -> String? {
        guard (request.httpMethod ?? "GET") == "GET", let url = request.url else { return nil }
        let limits = [request.timeoutInterval, session.timeoutIntervalForRequest, session.timeoutIntervalForResource]
        // A read that says the owner is present is not the same read as one that does not (`OwnerPresence`): either
        // would carry the other's header, or lose it
        let present = request.value(forHTTPHeaderField: OwnerPresence.header) == nil ? "" : " present"
        return "GET \(url.absoluteString) " + limits.map { String(format: "%g", $0) }.joined(separator: "/") + present
            + kind.word
    }

    /// The kinds of reads that share: a plain read (`perform`), or a bounded one with its bound in bytes and whether
    /// it checks an output (`boundedArtifactRead`).
    enum Kind: Equatable {
        case data
        case bounded(limit: Int, checkedOutputs: Bool)

        var word: String {
            switch self {
            case .data: ""
            case .bounded(let limit, let checked): " bounded \(limit)" + (checked ? " checked" : "")
            }
        }
    }

}

/// The callers of a shared read may leave independently. The last one to leave cancels the work.
private final class SharedReads<Answer: Sendable>: @unchecked Sendable {
    /// One read on its way and the callers that wait for it.
    private final class Flight: @unchecked Sendable {
        var waiters: [UUID: CheckedContinuation<Answer, Error>] = [:]
        var task: Task<Void, Never>?
        /// The writes answered before it began (`writes`).
        let after: Int
        init(after: Int) { self.after = after }
    }

    private let lock = NSLock()
    private var flights: [String: Flight] = [:]
    /// The read each caller waits for, also one that a newer read of its address has replaced in `flights`.
    private var waiting: [UUID: (key: String, flight: Flight)] = [:]
    /// The writes of this Mac that the hub answered so far.
    private var writes = 0
    private let center: NotificationCenter
    private var observer: NSObjectProtocol?

    init(center: NotificationCenter = .default) {
        self.center = center
        observer = center.addObserver(forName: HubWrites.answered, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.writes += 1 }
        }
    }

    deinit {
        if let observer { center.removeObserver(observer) }
    }

    var answeredWrites: Int { lock.withLock { writes } }

    /// The reads on their way now, for the tests.
    var inFlight: Int { lock.withLock { flights.count } }

    /// The callers that wait for the read `key` on its way now, for the tests: a caller that joined it is one of them.
    func waiters(_ key: String) -> Int { lock.withLock { flights[key]?.waiters.count ?? 0 } }

    /// The answer of the read `key`: the one on its way, or a new one that `read` makes.
    ///
    /// A flight is made, given its waiter and its task in **one** hold of the lock: no caller can leave between the
    /// flight and its task, so no read runs with nobody to stop it, and no flight waits for a task that never comes.
    /// The task's own end (`finish`) takes the lock too, so it meets the flight whole.
    func share(_ key: String, _ read: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Answer, Error>) in
                let joined: Bool = lock.withLock {
                    // A caller that was cancelled before it waited starts no read and joins none.
                    guard !Task.isCancelled else { return false }
                    // Only a read that began after the last answered write is this read's answer too.
                    let flight: Flight
                    if let running = flights[key], running.after == writes {
                        flight = running
                    } else {
                        flight = Flight(after: writes)
                        flights[key] = flight
                        flight.task = Task { [weak self] in
                            let result: Result<Answer, Error>
                            do { result = .success(try await read()) } catch { result = .failure(error) }
                            self?.finish(flight, key: key, with: result)
                        }
                    }
                    flight.waiters[id] = waiter
                    waiting[id] = (key, flight)
                    return true
                }
                guard joined else { return waiter.resume(throwing: CancellationError()) }
                // A caller that was cancelled while it joined leaves at once.
                if Task.isCancelled { leave(id) }
            }
        } onCancel: {
            leave(id)
        }
    }

    private func finish(_ flight: Flight, key: String, with result: Result<Answer, Error>) {
        let waiters = lock.withLock { () -> [CheckedContinuation<Answer, Error>] in
            if flights[key] === flight { flights[key] = nil }
            for id in flight.waiters.keys { waiting[id] = nil }
            defer { flight.waiters = [:] }
            return Array(flight.waiters.values)
        }
        for waiter in waiters { waiter.resume(with: result) }
    }

    /// One caller stops waiting. The last one to go stops the read itself.
    private func leave(_ id: UUID) {
        let gone = lock.withLock { () -> (waiter: CheckedContinuation<Answer, Error>, stop: Task<Void, Never>?)? in
            guard let (key, flight) = waiting.removeValue(forKey: id),
                  let waiter = flight.waiters.removeValue(forKey: id) else { return nil }
            guard flight.waiters.isEmpty else { return (waiter, nil) }
            if flights[key] === flight { flights[key] = nil }
            return (waiter, flight.task)
        }
        gone?.stop?.cancel()
        gone?.waiter.resume(throwing: CancellationError())
    }
}

/// **One read of a page reading at a time, by its name** (`FleetStore.read`, fix round 2): a list that asks for a
/// reading while it is read gets that read's answer, whatever it decodes. Settings › Apps draws one reading of the
/// resources in four lists, and each list read it for itself. **A read never joins one that began before a write of
/// this Mac was answered** (`HubWrites`, review A7), as `HubReads` never does: a list read right after his save took
/// the read that began during it, and showed what stood before the save until its next read.
@MainActor public final class PageReads {
    private let reads: SharedReads<any Sendable>

    public init(center: NotificationCenter = .default) { reads = SharedReads(center: center) }

    /// A saved answer can be reused while this count is the same as when the read began.
    public var answeredWrites: Int { reads.answeredWrites }

    /// The callers that wait for the read `key` on its way now, for the tests (`SharedReads.waiters`).
    public func waiters(_ key: String) -> Int { reads.waiters(key) }

    public func read<Value: Sendable>(_ key: String, _ read: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let answer = try await reads.share(key) { try await read() }
        guard let value = answer as? Value else { throw HubError.invalidResponse }
        return value
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public final class HubClient: Sendable {
    /// **The address of no hub**, for an app that was never linked to one. It was the owner's own hub, so a new
    /// customer's Mac and phone read his private address first. A name under `.invalid` never resolves (RFC 2606), so
    /// a new app reads no one's fleet and opens on its first run at once; an app that was linked keeps its own address
    /// in `hubAddress`, so his own Mac and phone do not change (the onboarding of 4 November 2026).
    public static let defaultAddress = "http://fleet.invalid:8765"

    /// Whether an address is the address of no hub, in any spelling of it that `address(_:)` gives back.
    public static func isUnset(_ hub: URL) -> Bool {
        guard let none = URL(string: defaultAddress) else { return false }
        return hub.host?.lowercased() == none.host && hub.port == none.port
    }

    /// **One session for every `HubClient`.** The app makes a client wherever it talks to the hub, more than seventy
    /// places, and each one used to make a session of its own with a delegate. A session with a delegate lives until
    /// it is invalidated, and none of them ever was, so every client stayed in memory for as long as the app ran. The
    /// configuration and the delegate are the same for all of them, so one session serves them all.
    private static let shared = URLSession(configuration: hardened(idle: 10, whole: 15), delegate: NoRedirects(),
                                           delegateQueue: nil)
    /// **The one session of the two routes that move a file's bytes** (`upload`, `attachment`), with a file's limits
    /// (`MessageAttachment.fileWhole`, `fileIdle`; an upload's own, `uploadIdle`): with the 10 s and 15 s of a read, a
    /// file of some megabytes did not go on a slow link, and its Try again did not either. The words of a failure do
    /// not change.
    private static let files = URLSession(configuration: hardened(idle: MessageAttachment.fileIdle,
                                                                  whole: MessageAttachment.fileWhole),
                                          delegate: NoRedirects(), delegateQueue: nil)

    /// A session's configuration: ephemeral, no cookie, no credential and no cache, and its two time limits (`idle`:
    /// the seconds with no data after which a request ends; `whole`: the seconds that a request has in all).
    private static func hardened(idle: TimeInterval, whole: TimeInterval) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = idle
        configuration.timeoutIntervalForResource = whole
        return configuration
    }
    private let session: URLSession
    /// The reads it shares (`HubReads`): the app's one, or a test's own, so no other suite's write reaches the test.
    private let reads: HubReads

    public init() {
        session = Self.shared
        reads = .shared
    }

    init(reads: HubReads) {
        session = Self.shared
        self.reads = reads
    }

    public static func address(_ text: String) throws -> URL {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme, ["http", "https"].contains(scheme), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/", let url = parts.url
        else { throw HubError.invalidAddress }
        return url.appendingPathComponent("")
    }

    public func state(at hub: URL) async throws -> HubState {
        try await stateReading(at: hub).state
    }

    /// The state and the bytes it was read from, so the Mac can keep its last reading on disk and draw it at the
    /// next launch, before the hub answers. `present`: the owner is at the Mac app now (`OwnerPresence`), so the read
    /// says so, and the hub holds his phone's Needs-you pings while such reads come.
    ///
    /// **It asks for the window of the tasks** (owner API 1.254, `tasks=window`): the tasks that have not ended and
    /// the ended ones of the newest ids, so the answer does not grow with the fleet's history. Its `older_tasks`
    /// says where the other ended tasks are (`olderList`, `olderBlock`). A hub from before that change reads no
    /// such word and gives every task, with no `older_tasks`. **And for the window of the rest** (owner API 1.258,
    /// `rest=window`): the items that are open and the items, reports and messages of the newest keys, with
    /// `older_rows` (`olderRows`, `olderRowsBlock`); a hub from before that gives every row, with no `older_rows`.
    /// **Each read says what this build draws** (`AppDraws`), which a hub before owner API 1.285 ignores.
    public func stateReading(at hub: URL, present: Bool = false) async throws -> (state: HubState, data: Data) {
        let data = try await perform(Self.stateRequest(hub, present: present, asking: nil))
        return (try HubState.decode(data), data)
    }

    /// One read of the state as `stateRequest` asks it, with the headers of every read: presence and what this build
    /// draws.
    static func stateRequest(_ hub: URL, present: Bool, asking ask: StateChanges.Ask?) throws -> URLRequest {
        var query: [URLQueryItem] = []
        if ask != nil { query.append(.init(name: "changes", value: "1")) }
        if let base = ask?.base { query.append(.init(name: "base", value: base.id)) }
        var request = try HubWireRoutes.overview.read(at: hub, queryItems: query)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if present { request.setValue(OwnerPresence.value, forHTTPHeaderField: OwnerPresence.header) }
        // owner API 1.285: what this build draws, on each read, so the hub's word repairs itself at the next one
        request.setValue(AppDraws.value, forHTTPHeaderField: AppDraws.header)
        return request
    }

    /// A read of the state, its JSON (always a whole window's), the window to keep for the next read, whether the hub
    /// sent the window whole, and whether that whole window came after a changes answer that did not apply or decode
    /// (`StateChanges.paused`).
    public struct StateRead: Sendable {
        public let state: HubState
        public let data: Data
        public let window: StateChanges.Window?
        public let whole: Bool
        public let fellBack: Bool
        public internal(set) var changedKeys: [String: Set<String>]?
    }

    /// **A read of the state that may take only the changes** (owner API 1.370, `StateChanges`): as `stateReading(at:
    /// present:)` when `ask` is nil (a hub without the feature), else with `changes=1`, from the window of `ask`. A
    /// changes answer that does not apply, or whose window does not decode, is read once more with no base: the whole
    /// window. A failed request is no such answer, and fails the read as before.
    public func stateReading(at hub: URL, present: Bool, asking ask: StateChanges.Ask?) async throws -> StateRead {
        guard let ask else {
            let (state, data) = try await stateReading(at: hub, present: present)
            return StateRead(state: state, data: data, window: nil, whole: true, fellBack: false)
        }
        return try await Self.changesReading(hub: hub, base: ask.base) { base in
            try await self.perform(Self.stateRequest(hub, present: present, asking: base.map(StateChanges.Ask.from) ?? .whole))
        }
    }

    /// The read of `stateReading(at:present:asking:)`, with its requests given (`fetch`, from a base or from none).
    static func changesReading(hub: URL, base: StateChanges.Window?,
                               fetch: (StateChanges.Window?) async throws -> Data) async throws -> StateRead {
        if let base {
            let data = try await fetch(base)
            if let made = try? stateRead(data, base: base, hub: hub, fellBack: false) { return made }
            return try stateRead(try await fetch(nil), base: nil, hub: hub, fellBack: true)
        }
        return try stateRead(try await fetch(nil), base: nil, hub: hub, fellBack: false)
    }

    private static func stateRead(_ data: Data, base: StateChanges.Window?, hub: URL, fellBack: Bool) throws -> StateRead {
        let applied = try StateChanges.apply(data, base: base, hub: hub)
        return StateRead(state: try HubState.decode(applied.data), data: applied.data, window: applied.window,
                         whole: applied.whole, fellBack: fellBack)
    }

    public static let streamFeature = "ui_state_stream"
    private static let streams = URLSession(configuration: hardened(idle: 60, whole: 3600),
                                            delegate: NoRedirects(), delegateQueue: nil)

    public static func cursorRequest(hub: URL, cursor: ClientStateDB.Cursor?, view: ClientStateDB.View,
                                     stream: Bool, present: Bool = false, key: String? = nil) throws -> URLRequest {
        var request = try stateRequest(hub, present: present, asking: nil)
        var url = URLComponents(url: hub.appendingPathComponent(stream ? "ui/stream" : "ui/state"),
                                resolvingAgainstBaseURL: false)!
        url.queryItems = [.init(name: "since", value: String(cursor?.seq ?? 0))]
        if let cursor { url.queryItems?.append(.init(name: "db", value: cursor.db)) }
        if view == .mobile { url.queryItems?.append(.init(name: "view", value: "mobile")) }
        else { url.queryItems? += [.init(name: "tasks", value: "window"), .init(name: "rest", value: "window")] }
        request.url = url.url
        if let key { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        if stream { request.setValue("text/event-stream", forHTTPHeaderField: "Accept") }
        return request
    }

    /// The caller serializes the frame with its other refreshes. The server may finish a stream at any
    /// time. A reconnect always supplies the last committed cursor and reuses the normal signing path.
    public func stream(at hub: URL, cursor: ClientStateDB.Cursor, view: ClientStateDB.View, key: String? = nil,
                       draws: String? = nil, receive: @Sendable (Data) async throws -> Void) async throws {
        var request = try Self.cursorRequest(hub: hub, cursor: cursor, view: view, stream: true, key: key)
        if view == .mobile { request.setValue(draws, forHTTPHeaderField: AppDraws.header) }
        guard case .stream(let bytes, let reply) = try await Self.streams.hubRead(for: request),
              let reply = reply as? HTTPURLResponse, reply.statusCode == 200,
              reply.mimeType == "text/event-stream" else { throw HubError.invalidResponse }
        var line = Data(), payload = Data(), delta = false
        for try await byte in bytes {
            if byte != 10 {
                guard line.count < HubState.maximumBytes else { throw HubError.invalidResponse }
                line.append(byte)
                continue
            }
            if line.last == 13 { line.removeLast() }
            if line.isEmpty {
                if delta && !payload.isEmpty { try await receive(payload) }
                payload = Data(); delta = false
            } else if line.starts(with: "event:".utf8) {
                delta = String(decoding: line.dropFirst(6), as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces) == "delta"
            } else if line.starts(with: "data:".utf8) {
                let body = line.dropFirst(line.dropFirst(5).first == 32 ? 6 : 5)
                guard payload.count + body.count < HubState.maximumBytes else { throw HubError.invalidResponse }
                if !payload.isEmpty { payload.append(10) }
                payload.append(contentsOf: body)
            }
            line.removeAll(keepingCapacity: true)
        }
    }

    /// An empty poll keeps the previously decoded model. Network errors still reach the store. The frames of the
    /// stream (`frames`, oldest first) apply in their order, and a poll reads from `from` when there are none. A
    /// delta that cannot be applied (a gap, a moved boundary, a newer entity shape) reads the changes from the cursor
    /// that the cache holds, and a whole window only when that read cannot be applied either.
    public func cursorReading(at hub: URL, present: Bool, cache: ClientStateDB, from: ClientStateDB.Cursor?,
                              previous: HubState? = nil, frames: [Data] = []) async throws -> StateRead? {
        func read(_ cursor: ClientStateDB.Cursor?) async throws -> Data {
            try await perform(Self.cursorRequest(hub: hub, cursor: cursor, view: .desktop, stream: false, present: present))
        }
        let start = (try? cache.cursor()) ?? nil
        var whole: Data?, keys: [String: Set<String>] = [:], changed = false, deltas = false
        var older: (HubState, Data)?        // a hub that went back to a release with no cursor: its plain state
        func take(_ bytes: Data) throws {
            guard older == nil else { return }
            let envelope = try JSONDecoder().decode(CursorEnvelope.self, from: bytes)
            if envelope.since == nil || envelope.reset == true {
                let state = try HubState.decode(bytes)
                guard state.seq != nil else { older = (state, bytes); return }
                try cache.applySnapshot(bytes)
                whole = bytes; keys = [:]; changed = true; deltas = false
                return
            }
            guard try cache.applyDelta(bytes) else { return }
            let entries = try JSONDecoder().decode(CursorEntries.self, from: bytes)
            for entry in entries.changes + entries.tombstones { keys[entry.kind, default: []].insert(entry.key) }
            changed = true; deltas = true
        }
        var answers = frames
        if answers.isEmpty { answers = [try await read(from)] }
        do { for bytes in answers { try take(bytes) } }
        catch {
            let again = try await read((try? cache.cursor()) ?? nil)
            do { try take(again) } catch { try take(try await read(nil)) }
        }
        if let (state, data) = older {
            return StateRead(state: state, data: data, window: nil, whole: true, fellBack: false)
        }
        guard changed else { return nil }
        if let whole {
            let data = deltas ? try cache.projection() : whole
            return StateRead(state: try HubState.decode(data), data: data, window: nil, whole: true, fellBack: false)
        }
        if let previous, let start, previous.db == start.db, previous.seq == start.seq, !previous.leavesNeedsOut {
            let patch = try HubState.decode(cache.projection(changed: keys))
            if !patch.leavesNeedsOut {
                var read = StateRead(state: patch.patching(previous, changed: keys), data: Data(), window: nil,
                                     whole: false, fellBack: false)
                read.changedKeys = keys
                return read
            }
        }
        let data = try cache.projection()
        var read = StateRead(state: try HubState.decode(data), data: data, window: nil, whole: false, fellBack: false)
        read.changedKeys = keys
        return read
    }

    private struct CursorEntries: Decodable {
        struct Entry: Decodable { let kind: String; let key: String }
        let changes: [Entry]
        let tombstones: [Entry]
    }

    public struct CursorEnvelope: Decodable, Sendable {
        public let db: String
        public let seq: Int64?
        public let since: Int64?
        public let reset: Bool?
    }

    /// `GET /ui/tasks/older` (owner API 1.254): the blocks of the ended tasks that a window read of the state
    /// leaves out, each with its mark.
    public func olderList(at hub: URL, database: String) async throws -> OlderList {
        let list = try OlderList.decode(await perform(olderRequest(hub, database: database, from: nil)))
        guard list.db == database else { throw HubError.invalidResponse }
        return list
    }

    /// One of those blocks, by its first task id, and the bytes it was read from, which the Mac keeps on its disk.
    public func olderBlock(at hub: URL, database: String, from: Int) async throws -> (block: OlderBlock, data: Data) {
        let data = try await perform(olderRequest(hub, database: database, from: from))
        let block = try OlderBlock.decode(data)
        guard block.db == database, block.from == from else { throw HubError.invalidResponse }
        return (block, data)
    }

    private func olderRequest(_ hub: URL, database: String, from: Int?) -> URLRequest {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/tasks/older"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)] + (from.map { [.init(name: "from", value: String($0))] } ?? [])
        var request = URLRequest(url: parts.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// `GET /ui/older` (owner API 1.258): the blocks of one list of the items, reports and messages that a window read
    /// of the state leaves out, each with its mark.
    public func olderRows(at hub: URL, database: String, list: OlderRowsList) async throws -> OlderRowsIndex {
        let index = try OlderRowsIndex.decode(await perform(olderRowsRequest(hub, database: database, list: list, from: nil)))
        guard index.db == database, index.list == list.rawValue else { throw HubError.invalidResponse }
        return index
    }

    /// One of those blocks, by its first key, and the bytes it was read from, which the Mac keeps on its disk.
    public func olderRowsBlock(at hub: URL, database: String, list: OlderRowsList,
                               from: Int) async throws -> (block: OlderRowsBlock, data: Data) {
        let data = try await perform(olderRowsRequest(hub, database: database, list: list, from: from))
        let block = try OlderRowsBlock.decode(data)
        guard block.db == database, block.kind == list, block.from == from else { throw HubError.invalidResponse }
        return (block, data)
    }

    private func olderRowsRequest(_ hub: URL, database: String, list: OlderRowsList, from: Int?) throws -> URLRequest {
        let query = [URLQueryItem(name: "db", value: database), URLQueryItem(name: "list", value: list.rawValue)]
            + (from.map { [URLQueryItem(name: "from", value: String($0))] } ?? [])
        var request = try HubWireRoutes.older_rows.read(at: hub, queryItems: query)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    public func send(_ pending: PendingRequest) async throws -> SendReceipt {
        var request = URLRequest(url: pending.hub.appendingPathComponent(pending.route))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try pending.body()
        request.setValue(pending.client, forHTTPHeaderField: "X-Fleet-Client")
        return try await send(request, pending: pending)
    }

    public func sendSignedAnswer(_ pending: PendingRequest) async throws -> SendReceipt {
        guard let need = pending.needID else { throw HubError.invalidResponse }
        let request = try HubWireRoutes.signed_answer(need: String(need)).command(
            at: pending.hub, client: pending.client, data: pending.body())
        return try await send(request, pending: pending)
    }

    private func send(_ built: URLRequest, pending: PendingRequest) async throws -> SendReceipt {
        var request = built
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let receipt = try JSONDecoder().decode(SendReceipt.self, from: await perform(request))
        guard receipt.matches(pending) else { throw HubError.invalidResponse }
        return receipt
    }

    /// `POST /ui/attachments` (owner feature `attachments`): one file, before the message that carries it. Its own
    /// number makes it idempotent, so a send that is repeated is one file on the hub and never a second one.
    public func upload(_ data: Data, name: String, mime: String, requestID: UUID, client: String, hub: URL,
                       database: String) async throws -> MessageAttachment {
        // the store offers Word, Excel and PowerPoint only to a hub with `office_files` (FleetStore.stage)
        guard MessageAttachment.sendable(mime, office: true) else { throw AttachmentError.type }
        guard !data.isEmpty, data.count <= MessageAttachment.sizeLimit else { throw AttachmentError.tooLarge }
        var parts = URLComponents(url: hub.appendingPathComponent("ui/attachments"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        var request = URLRequest(url: parts.url!)
        request.httpMethod = "POST"
        request.setValue(mime, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(client, forHTTPHeaderField: "X-Fleet-Client")
        request.setValue(requestID.uuidString.lowercased(), forHTTPHeaderField: "X-Fleet-Request-Id")
        request.setValue(MessageAttachment.safeName(name, mime: mime), forHTTPHeaderField: "X-Fleet-Name")
        request.httpBody = data
        request.timeoutInterval = MessageAttachment.uploadIdle(data.count)     // a request's own limit wins
        let file = try JSONDecoder().decode(MessageAttachment.self, from: await send(request, through: Self.files))
        try file.validate()
        guard file.mime == mime, file.matches(data) else { throw AttachmentError.bytes }
        return file
    }

    /// `POST /ui/attachments/<id>/keep` (owner feature `attachment_knowledge`, UI-API.md 1.31): the hub keeps this
    /// file past the ninety days, or stops keeping it. It writes no knowledge file either way, which is the whole
    /// point of it: a screenshot, a mockup, a zip or a PDF cannot become one, and this is how the owner keeps that
    /// kind. `keep: false` is the way back, and it leaves a knowledge file the file already has exactly as it is.
    public func keep(_ file: MessageAttachment, _ keep: Bool, client: String, hub: URL,
                     database: String) async throws -> AttachmentKeepReceipt {
        try file.validate()
        let requestID = UUID().uuidString.lowercased()
        var request = URLRequest(url: hub.appendingPathComponent("ui/attachments/\(file.id)/keep"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(client, forHTTPHeaderField: "X-Fleet-Client")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["request_id": requestID, "db": database,
                                                                       "keep": keep])
        let receipt = try JSONDecoder().decode(AttachmentKeepReceipt.self, from: await perform(request))
        guard receipt.ok, receipt.request_id == requestID, receipt.client == client, receipt.attachment == file.id,
              (receipt.kept != nil) == keep else { throw HubError.invalidResponse }
        return receipt
    }

    /// `GET /ui/attachments/<id>`: the bytes of one file of a message, with their count and their SHA-256 checked
    /// before anything is shown or opened.
    public func attachment(_ file: MessageAttachment, hub: URL, database: String) async throws -> Data {
        try file.validate()
        var parts = URLComponents(url: hub.appendingPathComponent("ui/attachments/\(file.id)"),
                                  resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: MessageAttachment.sizeLimit,
                                                      file: true)
        guard file.matches(data) else { throw AttachmentError.bytes }
        return data
    }

    public func command(_ pending: PendingRequest) async throws -> ControlReceipt {
        guard let command = pending.command else { throw HubError.invalidResponse }
        switch command {
        case .machineUpdate(let agent), .machineCheck(let agent):
            guard agent.range(of: "^[a-z][a-z0-9_-]{0,63}$", options: .regularExpression) != nil else { throw HubError.invalidResponse }
        case .ownerDevice(let device, _, _), .ownerDeviceCode(let device):
            // The code route carries the device in its path.
            guard OwnerDevices.isName(device) else { throw HubError.invalidResponse }
        default: break
        }
        var request = URLRequest(url: pending.hub.appendingPathComponent(pending.route))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(pending.client, forHTTPHeaderField: "X-Fleet-Client")
        request.httpBody = try pending.body()
        let receipt = try JSONDecoder().decode(ControlReceipt.self, from: await perform(request))
        guard receipt.matches(pending) else { throw HubError.invalidResponse }
        return receipt
    }

    /// The base that a command's subject carries **now**: the `team.json` version, or the goal's or schedule's own
    /// revision.
    ///
    /// This is what tells one 409 from another. The hub refuses a write against a base that is no longer current,
    /// and it also refuses a changed generation, a request UUID used again with another body, and an action the
    /// state does not allow — all with 409 and all in prose this app does not read. So the sender asks the hub what
    /// the base is: a base that moved was the stale one, and a base that did not means the refusal was something
    /// else and no retry settles it.
    public func currentBase(for command: OwnerCommand, hub: URL, database: String) async throws -> OwnerCommand.Base? {
        switch command {
        case .goalState(let id, _, _):
            return .revision(try await goal(hub: hub, database: database, id: id).goal.revision)
        case .triggerState(let id, _, _):
            return .revision(try await trigger(hub: hub, database: database, id: id).trigger.revision)
        default:
            guard case .file = command.base else { return nil }
            return .file(sha256: try await team(hub: hub, database: database).sha256)
        }
    }

    public func health(hub: URL, database: String) async throws -> FleetHealth {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/health"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 1_048_576)
        let result = try JSONDecoder().decode(FleetHealth.self, from: data)
        try result.validate(database: database)
        return result
    }

    /// The hub's own faults and refused calls (owner feature `diagnostics`, UI-API.md 1.167), as `HubDiagnostics.checked`
    /// leaves them: each value in its shape, or its entry left out.
    public func diagnostics(hub: URL, database: String) async throws -> HubDiagnostics {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/diagnostics"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 262_144)
        let result = try JSONDecoder().decode(HubDiagnostics.self, from: data)
        guard result.db == database, result.faults.count <= 1000, result.refusals.count <= 1000,
              result.stalls.count <= 1000 else {
            throw HubError.invalidResponse
        }
        return result.checked()
    }

    public func machines(hub: URL, database: String) async throws -> MachineList {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/machines"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 1_048_576)
        let list = try JSONDecoder().decode(MachineList.self, from: data)
        try list.validate(database: database)
        return list
    }

    /// **Each agent's part of its account's main window** (`GET /ui/costs`, owner feature `costs`), for the week bars of
    /// the Agents page. The shares do not depend on the period that the route is asked for, so it asks for the last
    /// minute before the hub's `time`. The route still builds the fleet's whole report of costs under the hub's lock,
    /// so the pages read it seldom (`FleetStore.keepAccountShares`).
    public func accountShares(hub: URL, database: String, at time: Double) async throws -> AccountShares {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/costs"), resolvingAgainstBaseURL: false)!
        let stamp = ISO8601DateFormatter()
        parts.queryItems = [.init(name: "db", value: database),
                            .init(name: "from", value: stamp.string(from: Date(timeIntervalSince1970: time - 60))),
                            .init(name: "to", value: stamp.string(from: Date(timeIntervalSince1970: time)))]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 4_194_304)
        let shares = try JSONDecoder().decode(AccountShares.self, from: data)
        guard shares.db == database else { throw HubError.invalidResponse }
        return shares
    }

    /// **The tokens from the start of the date `from` of the fleet's time zone, by day, agent and model** (`GET
    /// /ui/costs` with `by`, owner feature `costs_by`, UI-API.md 1.260), for Settings › Stats. The hub adds them up
    /// from its 15-minute slots in a moment of its own, with no lock held, so a read of 90 days holds no writer back.
    public func tokenSeries(hub: URL, database: String, from: String) async throws -> TokenSeries {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/costs"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "from", value: from),
                            .init(name: "by", value: TokenSeries.parts.joined(separator: ","))]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 16_777_216)
        guard let series = try JSONDecoder().decode(TokenSeries.self, from: data).checked(database: database) else {
            throw HubError.invalidResponse
        }
        return series
    }

    /// **Per-task tokens of one agent from the date `from`, by day, task and model** (`GET /ui/costs?by=day,task,model`,
    /// owner feature `costs_by_task`), powering the agent drilldown modal, Agent › Tasks, and `TaskPanel`.
    public func taskTokenSeries(hub: URL, database: String, agent: String, from: String) async throws -> TaskTokenSeries {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/costs"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "agent", value: agent),
                            .init(name: "from", value: from),
                            .init(name: "by", value: TaskTokenSeries.parts.joined(separator: ","))]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 16_777_216)
        guard let series = try JSONDecoder().decode(TaskTokenSeries.self, from: data).checked(database: database) else {
            throw HubError.invalidResponse
        }
        return series
    }

    /// **Rolling 24-hour fleet tokens by hour, agent and model** (`GET /ui/costs?by=hour,agent,model`, `costs_by_hour`).
    public func hourlyTokenSeries(hub: URL, database: String, from: String) async throws -> TokenSeries {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/costs"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "from", value: from),
                            .init(name: "by", value: TokenSeries.hourlyParts.joined(separator: ","))]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 16_777_216)
        guard let series = try JSONDecoder().decode(TokenSeries.self, from: data).checkedHourly(database: database) else {
            throw HubError.invalidResponse
        }
        return series
    }

    /// **Rolling 24-hour per-task tokens of one agent by hour, task and model** (`GET /ui/costs?by=hour,task,model`).
    public func hourlyTaskTokenSeries(hub: URL, database: String, agent: String, from: String) async throws -> TaskTokenSeries {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/costs"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "agent", value: agent),
                            .init(name: "from", value: from),
                            .init(name: "by", value: TaskTokenSeries.hourlyParts.joined(separator: ","))]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 16_777_216)
        guard let series = try JSONDecoder().decode(TaskTokenSeries.self, from: data).checkedHourly(database: database) else {
            throw HubError.invalidResponse
        }
        return series
    }

    /// **Fleet-wide per-task tokens by day, agent, task and model** (`GET /ui/costs?by=day,agent,task,model`), shared
    /// across every agent's Tasks table, drilldown modal, and `TaskPanel` so delegated subtasks show their real cost and
    /// every view draws on its first frame.
    public func fleetTaskTokenSeries(hub: URL, database: String, from: String) async throws -> TaskTokenSeries {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/costs"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "from", value: from),
                            .init(name: "by", value: TaskTokenSeries.fleetParts.joined(separator: ","))]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 16_777_216)
        guard let series = try JSONDecoder().decode(TaskTokenSeries.self, from: data).checkedFleet(database: database) else {
            throw HubError.invalidResponse
        }
        return series
    }

    /// **Rolling 24-hour fleet-wide per-task tokens by hour, agent, task and model** (`GET /ui/costs?by=hour,agent,task,model`).
    public func hourlyFleetTaskTokenSeries(hub: URL, database: String, from: String) async throws -> TaskTokenSeries {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/costs"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "from", value: from),
                            .init(name: "by", value: TaskTokenSeries.fleetHourlyParts.joined(separator: ","))]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 16_777_216)
        guard let series = try JSONDecoder().decode(TaskTokenSeries.self, from: data).checkedFleetHourly(database: database) else {
            throw HubError.invalidResponse
        }
        return series
    }

    /// **The hub's record of its own server** (`GET /ui/vault`, its `hub`: the machine's name, its address and the
    /// fleet's `access` entry for it), or nil from a hub that names none. The key of this Mac needs it for a hub's
    /// server that runs no agent, which `machines` does not name (`OwnerKeyPlan.record`). It reads these two fields of
    /// the page and nothing else, and it keeps a machine of any name: the vault's own reading (`VaultReading.hub`)
    /// keeps only a name that a pin can carry, and a server from before servers can have another one.
    public func ownServer(hub: URL, database: String) async throws -> VaultHub? {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/vault"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 1_048_576)
        return try Self.ownServer(in: data, database: database)
    }

    /// The record out of the page's bytes. A page of another database is no answer; a record that is not one is none.
    static func ownServer(in data: Data, database: String) throws -> VaultHub? {
        struct Page: Decodable {
            let db: String
            let hub: VaultHub?
            private enum Keys: String, CodingKey { case db, hub }
            init(from decoder: Decoder) throws {
                let data = try decoder.container(keyedBy: Keys.self)
                db = try data.decode(String.self, forKey: .db)
                hub = try? data.decodeIfPresent(VaultHub.self, forKey: .hub)
            }
        }
        let page = try JSONDecoder().decode(Page.self, from: data)
        guard page.db == database else { throw HubError.invalidResponse }
        return page.hub
    }

    public func team(hub: URL, database: String) async throws -> TeamSnapshot {
        let request = try HubWireRoutes.page_team.read(at: hub, queryItems: [.init(name: "db", value: database)])
        let (data, _) = try await boundedArtifactRead(request, limit: 1_048_576)
        let result = try JSONDecoder().decode(TeamSnapshot.self, from: data)
        try result.validate(database: database)
        return result
    }

    /// `GET /ui/owner/devices` (owner feature `mobile`): the owner's own devices beside this Mac, each with its
    /// address, whether it has a key, its last read, its last contact and its open code's time. It carries no key and
    /// no code.
    public func ownerDevices(hub: URL, database: String) async throws -> OwnerDeviceList {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/owner/devices"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        var request = URLRequest(url: parts.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let list = try JSONDecoder().decode(OwnerDeviceList.self, from: await perform(request))
        try list.validate(database: database)
        return list
    }

    // ---- the connected apps (hub feature `connected_apps`, UI-API.md version 1.133): the owner's Mac only

    /// `GET /ui/connect`: whether connected apps are on, the hub's public MCP address and the open connections. A hub
    /// without the route, or one that answers 409, throws: the app then shows nothing of it.
    public func connectState(hub: URL, database: String) async throws -> ConnectState {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/connect"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        var request = URLRequest(url: parts.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let state = try JSONDecoder().decode(ConnectState.self, from: await perform(request))
        try state.validate(database: database)
        return state
    }

    /// `POST /ui/connect/code`: the owner's one-time code for one sign-in of a connected app at `level`. A new code
    /// replaces the open one on the hub. The code is in the answer only: the caller keeps it in its page, never in a
    /// file, a note, a log or the pasteboard.
    public func connectCode(hub: URL, database: String, client: String, requestID: UUID = UUID(),
                            level: String) async throws -> ConnectCode {
        guard ConnectedApps.levels.contains(level) else { throw HubError.invalidResponse }
        let answer = try JSONDecoder().decode(ConnectCode.self, from: await ownerCommand(
            "ui/connect/code", hub: hub, database: database, client: client, requestID: requestID,
            fields: ["level": level]))
        guard answer.ok, answer.request_id.lowercased() == requestID.uuidString.lowercased(), answer.client == client,
              answer.level == level, answer.expires.isFinite,
              answer.code.map(ConnectedApps.isCode) ?? true else { throw HubError.invalidResponse }
        return answer
    }

    /// `POST /ui/needs/<id>/later` (owner feature `need_later`, API 1.428): sets an open card aside until `until`, or
    /// brings it back immediately when `until` is nil.
    public func setNeedLater(hub: URL, database: String, client: String, requestID: UUID = UUID(),
                             needID: Int, until: Double?) async throws -> NeedLaterReceipt {
        guard needID > 0 else { throw HubError.invalidResponse }
        let value: Any = until ?? NSNull()
        let answer = try JSONDecoder().decode(NeedLaterReceipt.self, from: await ownerCommand(
            "ui/needs/\(needID)/later", hub: hub, database: database, client: client, requestID: requestID,
            fields: ["until": value]))
        guard answer.ok, answer.need == needID, answer.client == client,
              answer.request_id.lowercased() == requestID.uuidString.lowercased() else { throw HubError.invalidResponse }
        return answer
    }

    /// `POST /ui/connect/settings`: turns connected apps on or off in the hub's team.json (UI-API.md, version 1.133). Off
    /// also ends every connection on the hub.
    public func connectSettings(hub: URL, database: String, client: String, requestID: UUID = UUID(),
                                on: Bool) async throws -> ConnectSettings {
        let answer = try JSONDecoder().decode(ConnectSettings.self, from: await ownerCommand(
            "ui/connect/settings", hub: hub, database: database, client: client, requestID: requestID,
            fields: ["on": on]))
        guard answer.ok, answer.on == on, answer.client == client,
              answer.request_id.lowercased() == requestID.uuidString.lowercased() else { throw HubError.invalidResponse }
        return answer
    }

    /// `POST /ui/connect/<id>/revoke`: the owner ends one connection. Its tokens go on the hub, and a new sign-in
    /// needs a new code.
    public func connectRevoke(hub: URL, database: String, client: String, requestID: UUID = UUID(),
                              id: Int) async throws -> ConnectRevoke {
        guard id > 0 else { throw HubError.invalidResponse }
        let answer = try JSONDecoder().decode(ConnectRevoke.self, from: await ownerCommand(
            "ui/connect/\(id)/revoke", hub: hub, database: database, client: client, requestID: requestID, fields: [:]))
        guard answer.ok, answer.revoked, answer.id == id, answer.client == client,
              answer.request_id.lowercased() == requestID.uuidString.lowercased() else { throw HubError.invalidResponse }
        return answer
    }

    /// `GET /ui/servers` (owner feature `servers`): the servers, their readings, availability and newest jobs.
    public func servers(hub: URL, database: String) async throws -> ServerList {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/servers"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 2_097_152)
        let list = try JSONDecoder().decode(ServerList.self, from: data)
        try list.validate(database: database)
        return list
    }

    /// `GET /ui/team/agents/<agent>/move` (owner feature `agent_move_targets`; F1 P7 of the owner's feedback): each
    /// server, and whether this agent can move there (`MoveTargets`).
    public func moveTargets(hub: URL, database: String, agent: String) async throws -> MoveTargets {
        guard agent.range(of: AgentPlacement.namePattern, options: .regularExpression) != nil else {
            throw HubError.invalidResponse
        }
        var parts = URLComponents(url: hub.appendingPathComponent("ui/team/agents/\(agent)/move"),
                                  resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 262_144)
        let read = try JSONDecoder().decode(MoveTargets.self, from: data)
        guard read.db == database, read.agent == agent else { throw HubError.invalidResponse }
        return read
    }

    /// `POST /ui/servers/join`: a one-time join code for one new server, with the line for that server. The hub gives
    /// the code once and keeps only its SHA-256; a new code cancels the open one. The app keeps the code in the page only.
    /// `name` is the server's name on a hub from before `server_names`; a hub with it names the server by its name in
    /// Tailscale at the join, so it is sent none (nil) and answers the label "". `agent` is the first agent of a Mac,
    /// on a hub with `mac_setup`, which adds it by itself once that Mac has joined.
    public func joinCode(hub: URL, database: String, client: String, requestID: UUID = UUID(), name: String?,
                         kind: String, agent: String? = nil, ai: ServerAI? = nil) async throws -> JoinCode {
        guard name.map({ $0.range(of: Servers.namePattern, options: .regularExpression) != nil }) ?? true,
              Servers.kinds.contains(kind) else { throw HubError.invalidResponse }
        var fields: [String: Any] = name.map { ["name": $0, "kind": kind] } ?? ["kind": kind]
        if let agent { fields["agent"] = agent; fields["runtime"] = ai?.runtime ?? "claude" }
        if agent != nil, let ai { fields["chatgpt"] = ai.hasChatGPT }
        let answer = try JSONDecoder().decode(JoinCode.self, from: await ownerCommand(
            "ui/servers/join", hub: hub, database: database, client: client, requestID: requestID, fields: fields))
        guard answer.ok, answer.request_id.lowercased() == requestID.uuidString.lowercased(), answer.name == name ?? "",
              answer.kind == kind, answer.expires_at.isFinite else { throw HubError.invalidResponse }
        return answer
    }

    /// `POST /ui/servers/<server>/agents`: a new agent on an available server, against the version `sha256` of
    /// team.json; or the install again of the agent on it whose install failed.
    public func addServerAgent(hub: URL, database: String, client: String, requestID: UUID = UUID(), server: String,
                               sha256: String, agent: String, runtime: String, role: String,
                               reportsTo: String?) async throws -> ServerAgentReceipt {
        guard server.range(of: Servers.machinePattern, options: .regularExpression) != nil,
              agent.range(of: AgentPlacement.namePattern, options: .regularExpression) != nil,
              sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              ["codex", "claude"].contains(runtime), ["worker", "lead"].contains(role) else { throw HubError.invalidResponse }
        let fields: [String: Any] = ["base_sha256": sha256, "agent": agent, "runtime": runtime, "role": role,
                                     "reports_to": reportsTo.map { $0 as Any } ?? NSNull()]
        let receipt = try JSONDecoder().decode(ServerAgentReceipt.self, from: await ownerCommand(
            "ui/servers/\(server)/agents", hub: hub, database: database, client: client, requestID: requestID, fields: fields))
        guard receipt.ok, receipt.request_id.lowercased() == requestID.uuidString.lowercased(), receipt.agent == agent,
              receipt.server == server, receipt.job > 0 else { throw HubError.invalidResponse }
        return receipt
    }

    /// `POST /ui/servers/<server>/agents` with `account` (owner API 1.175): a new agent on an account with a kind,
    /// whose program the hub takes from the account, so no `runtime` goes. Its install has no sign-in step.
    public func addServerAgent(hub: URL, database: String, client: String, requestID: UUID = UUID(), server: String,
                               sha256: String, agent: String, account: String, role: String = "worker") async throws -> ServerAgentReceipt {
        guard server.range(of: Servers.machinePattern, options: .regularExpression) != nil,
              agent.range(of: AgentPlacement.namePattern, options: .regularExpression) != nil,
              account.range(of: "^[a-z][a-z0-9-]{1,30}$", options: .regularExpression) != nil,
              sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              ["worker", "lead"].contains(role) else { throw HubError.invalidResponse }
        let fields: [String: Any] = ["base_sha256": sha256, "agent": agent, "account": account, "role": role, "reports_to": NSNull()]
        let receipt = try JSONDecoder().decode(ServerAgentReceipt.self, from: await ownerCommand(
            "ui/servers/\(server)/agents", hub: hub, database: database, client: client, requestID: requestID, fields: fields))
        guard receipt.ok, receipt.request_id.lowercased() == requestID.uuidString.lowercased(), receipt.agent == agent,
              receipt.server == server, receipt.job > 0 else { throw HubError.invalidResponse }
        return receipt
    }

    /// `POST /ui/team/accounts` of an account with a kind (owner API 1.165): the whole entry, against the version
    /// `sha256` of team.json. A refusal carries its code and names (`HubRefusal`; the app's words: `RefusalWords`).
    public func saveModelAccount(hub: URL, database: String, client: String, requestID: UUID = UUID(), sha256: String,
                                 id: String, entry: TeamAccount) async throws -> String {
        guard id.range(of: "^[a-z][a-z0-9-]{1,30}$", options: .regularExpression) != nil,
              sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              let kind = entry.kind, ["key", "server"].contains(kind) else { throw HubError.invalidResponse }
        var fields: [String: Any] = ["base_sha256": sha256, "account": id, "provider": entry.provider, "title": entry.title,
                                     "kind": kind]
        if let secret = entry.secret { fields["secret"] = secret }
        if let address = entry.address { fields["address"] = address }
        if let model = entry.model { fields["model"] = model }
        let receipt = try JSONDecoder().decode(ModelAccountReceipt.self, from: await ownerCommand(
            "ui/team/accounts", hub: hub, database: database, client: client, requestID: requestID, fields: fields))
        guard receipt.account == id, receipt.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
        else { throw HubError.invalidResponse }
        return receipt.sha256
    }

    /// `POST /ui/servers/<server>/prepare`: the server's own service prepares `runtime` for an agent on it, before the
    /// owner switches the agent: it installs that provider when the server has none and signs it in. It changes no
    /// agent; the switch stays its own command. A failed preparation goes again with a new request.
    public func prepareServerRuntime(hub: URL, database: String, client: String, requestID: UUID = UUID(), server: String,
                                     agent: String, runtime: String) async throws -> ServerPrepareReceipt {
        guard server.range(of: Servers.machinePattern, options: .regularExpression) != nil,
              agent.range(of: AgentPlacement.namePattern, options: .regularExpression) != nil,
              RuntimeSwitch.runtimes.contains(runtime) else { throw HubError.invalidResponse }
        let receipt = try JSONDecoder().decode(ServerPrepareReceipt.self, from: await ownerCommand(
            "ui/servers/\(server)/prepare", hub: hub, database: database, client: client, requestID: requestID,
            fields: ["agent": agent, "runtime": runtime]))
        guard receipt.ok, receipt.request_id.lowercased() == requestID.uuidString.lowercased(), receipt.agent == agent,
              receipt.server == server, receipt.runtime == runtime, receipt.job > 0 else { throw HubError.invalidResponse }
        return receipt
    }

    /// `POST /ui/servers/<server>/remove`: a server with no agent leaves Fleet. It can join again with a new line.
    public func removeServer(hub: URL, database: String, client: String, requestID: UUID = UUID(), server: String,
                             sha256: String) async throws -> ServerRemoval {
        guard server.range(of: Servers.machinePattern, options: .regularExpression) != nil,
              sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw HubError.invalidResponse }
        let removal = try JSONDecoder().decode(ServerRemoval.self, from: await ownerCommand(
            "ui/servers/\(server)/remove", hub: hub, database: database, client: client, requestID: requestID,
            fields: ["base_sha256": sha256]))
        guard removal.ok, removal.removed, removal.server == server,
              removal.request_id.lowercased() == requestID.uuidString.lowercased() else { throw HubError.invalidResponse }
        return removal
    }

    // ---- how a machine is reached, on record (owner feature `machine_access`)

    /// `POST /ui/team/access`: put one machine's connection on record in `team.json`, against the version `sha256`
    /// of it that the page read. The hub refuses an old version (409), so a write that got no answer is safe to
    /// make again from a new reading.
    public func recordMachineAccess(hub: URL, database: String, client: String, requestID: UUID = UUID(),
                                    machine: String, sha256: String,
                                    form: MachineAccessForm) async throws -> MachineAccessReceipt {
        guard machine.range(of: Servers.machinePattern, options: .regularExpression) != nil,
              sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              let port = form.portNumber, form.isValid else { throw HubError.invalidResponse }
        return try await accessCommand(hub: hub, database: database, client: client, requestID: requestID,
                                       machine: machine,
                                       fields: ["base_sha256": sha256, "machine": machine,
                                                "ssh_user": form.trimmedUser, "ssh_port": port,
                                                "screen_sharing": form.screenSharing])
    }

    /// The same route with `delete`: the record goes. A connection that is gone must be recordable as gone, because
    /// an entry left standing says the fleet can reach a machine it cannot.
    public func forgetMachineAccess(hub: URL, database: String, client: String, requestID: UUID = UUID(),
                                    machine: String, sha256: String) async throws -> MachineAccessReceipt {
        guard machine.range(of: Servers.machinePattern, options: .regularExpression) != nil,
              sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw HubError.invalidResponse
        }
        return try await accessCommand(hub: hub, database: database, client: client, requestID: requestID,
                                       machine: machine,
                                       fields: ["base_sha256": sha256, "machine": machine, "delete": true])
    }

    private func accessCommand(hub: URL, database: String, client: String, requestID: UUID, machine: String,
                               fields: [String: Any]) async throws -> MachineAccessReceipt {
        let receipt = try JSONDecoder().decode(MachineAccessReceipt.self, from: await ownerCommand(
            "ui/team/access", hub: hub, database: database, client: client, requestID: requestID, fields: fields))
        guard receipt.ok, receipt.machine == machine,
              receipt.request_id.lowercased() == requestID.uuidString.lowercased() else {
            throw HubError.invalidResponse
        }
        return receipt
    }

    // ---- the release channel (owner features `releases` and `entitlement`)

    /// `GET /ui/releases`: this fleet's revision, what the channel last said, and the releases it knows with their
    /// update runs. It is the whole Updates screen in one read.
    public func releases(hub: URL, database: String) async throws -> ReleaseState {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/releases"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 1_048_576)
        let state = try JSONDecoder().decode(ReleaseState.self, from: data)
        try state.validate(database: database)
        return state
    }

    /// `POST /ui/releases/check`: ask the channel now. It records what it learned and changes nothing else.
    public func checkReleases(hub: URL, database: String, client: String,
                              requestID: UUID = UUID()) async throws -> ReleaseReceipt {
        try await releaseCommand("check", hub: hub, database: database, client: client, requestID: requestID,
                                 fields: [:])
    }

    /// `POST /ui/releases/update`: the owner's one click. It answers as soon as the run has started, because the run
    /// takes minutes; the next read of `/ui/releases` carries its state and, when it failed, the reason.
    public func updateRelease(hub: URL, database: String, client: String,
                              requestID: UUID = UUID()) async throws -> ReleaseReceipt {
        try await releaseCommand("update", hub: hub, database: database, client: client, requestID: requestID,
                                 fields: [:])
    }

    /// `POST /ui/releases/auto`: opt in to automatic updates, or out again. A held release is not taken even with
    /// this on, because the hold is inside the signed manifest.
    public func automaticReleases(_ on: Bool, hub: URL, database: String, client: String,
                                  requestID: UUID = UUID()) async throws -> ReleaseReceipt {
        try await releaseCommand("auto", hub: hub, database: database, client: client, requestID: requestID,
                                 fields: ["automatic": on])
    }

    /// `GET /ui/error-reports` (owner feature `error_reports`): whether Settings › Help › Help improve Founderizer is on.
    public func errorReports(hub: URL, database: String) async throws -> ErrorReportsState {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/error-reports"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 4096)
        let state = try JSONDecoder().decode(ErrorReportsState.self, from: data)
        try state.validate(database: database)
        return state
    }

    /// `POST /ui/error-reports`: the switch on or off, an owner command as `POST /ui/releases/auto` is.
    public func errorReports(_ send: Bool, hub: URL, database: String, client: String,
                             requestID: UUID = UUID()) async throws -> ErrorReportsReceipt {
        let receipt = try JSONDecoder().decode(ErrorReportsReceipt.self, from: await ownerCommand(
            "ui/error-reports", hub: hub, database: database, client: client, requestID: requestID, fields: ["send": send]))
        guard receipt.ok, receipt.request_id.lowercased() == requestID.uuidString.lowercased(),
              receipt.send.map({ $0 == send }) ?? true else { throw HubError.invalidResponse }
        return receipt
    }

    /// `POST /ui/teams/claim` (feature `teams_claim`, teams-design-1-shop-and-licence.md 3.11): the key of the
    /// platform's link, which the hub trades at the platform with its own fleet id. The hub keeps the licence and
    /// answers with the field `teams` as it holds it then. Only `ClaimGiving` calls it.
    ///
    /// The key is in this one request body and in nothing else that the app sends: the hub's record of the command
    /// keeps its SHA-256.
    ///
    /// The request has its own limit of 45 seconds (`claimSession`), above the hub's 30 for the platform: with the 15 of
    /// the other requests, a slow platform made the hub keep the licence while this Mac counted a failed give, and the
    /// used key went on to the next hub of the Mac (the coordinator's D65). A refusal is `TeamsClaimRefused`.
    public func claimTeams(key: String, hub: URL, database: String, client: String,
                           requestID: UUID = UUID()) async throws -> TeamsClaimReceipt {
        guard let key = ClaimKey.toSend(key) else { throw HubError.invalidResponse }
        let request = try ownerRequest("ui/teams/claim", hub: hub, database: database, client: client,
                                       requestID: requestID, fields: ["claim_key": key])
        let (data, response) = try await Self.claimSession.hubData(for: request)
        HubWrites.note(request)
        guard let response = response as? HTTPURLResponse else { throw HubError.invalidResponse }
        guard response.statusCode == 200 else {
            throw TeamsClaimRefused(refusal: .read(status: response.statusCode, body: data),
                                    keyCode: TeamsClaimRefused.keyCode(status: response.statusCode, body: data))
        }
        let receipt = try JSONDecoder().decode(TeamsClaimReceipt.self, from: data)
        guard receipt.ok, receipt.request_id.lowercased() == requestID.uuidString.lowercased() else {
            throw HubError.invalidResponse
        }
        return receipt
    }

    /// The session of `claimTeams` alone: 45 seconds for its one request, with no redirect, as the shared one.
    private static let claimSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 45
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private func releaseCommand(_ press: String, hub: URL, database: String, client: String, requestID: UUID,
                                fields: [String: Any]) async throws -> ReleaseReceipt {
        let receipt = try JSONDecoder().decode(ReleaseReceipt.self, from: await ownerCommand(
            "ui/releases/\(press)", hub: hub, database: database, client: client, requestID: requestID, fields: fields))
        guard receipt.ok, receipt.request_id.lowercased() == requestID.uuidString.lowercased() else {
            throw HubError.invalidResponse
        }
        return receipt
    }

    func ownerCommand(_ route: String, hub: URL, database: String, client: String, requestID: UUID,
                      fields: [String: Any]) async throws -> Data {
        try await perform(ownerRequest(route, hub: hub, database: database, client: client, requestID: requestID,
                                       fields: fields))
    }

    /// The POST of one owner command, with its `request_id` and `db`.
    func ownerRequest(_ route: String, hub: URL, database: String, client: String, requestID: UUID,
                      fields: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: hub.appendingPathComponent(route))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client, forHTTPHeaderField: "X-Fleet-Client")
        request.httpBody = try JSONSerialization.data(withJSONObject: fields.merging(
            ["request_id": requestID.uuidString.lowercased(), "db": database]) { _, new in new }, options: [.sortedKeys])
        return request
    }

    /// `GET /ui/history?mode=messages` (owner feature `history_messages`): the records that hold every typed word, the
    /// newest first, for the search card (`MessageSearch`).
    public func messageMatches(hub: URL, database: String, words: String, limit: Int = MessageSearch.limit) async throws -> [MessageMatch] {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/history"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "mode", value: "messages"),
                            .init(name: "query", value: words), .init(name: "limit", value: String(limit))]
        guard let url = parts.url else { throw HubError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let page = try JSONDecoder().decode(MessageMatches.self, from: await perform(request))
        try page.validate(database: database)
        return page.results
    }

    /// `GET /ui/secrets/salts` (owner feature `secrets`): the salts for the fingerprints of one login reference.
    public func secretSalts(hub: URL, database: String, login: String) async throws -> SecretSalts {
        guard LoginSecret.isReference(login) else { throw HubError.invalidResponse }
        var request = try HubWireRoutes.secret_salts.read(at: hub, queryItems: [
            .init(name: "db", value: database), .init(name: "login", value: login)])
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let salts = try JSONDecoder().decode(SecretSalts.self, from: await perform(request))
        guard salts.isValid, salts.login == login else { throw HubError.invalidResponse }
        return salts
    }

    /// `GET /ui/secrets/same` (owner feature `secret_compare`): whether the value of these fingerprints, made with the
    /// salts of `login`, is the value that the hub holds under that reference; nil when the hub cannot tell. No value
    /// leaves the Mac.
    public func secretSame(hub: URL, database: String, login: String, fingerprints: [SecretFingerprint]) async throws -> Bool? {
        guard LoginSecret.isReference(login), SecretFingerprint.areValid(fingerprints) else { throw HubError.invalidResponse }
        var parts = URLComponents(url: hub.appendingPathComponent("ui/secrets/same"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "login", value: login),
                            .init(name: "fingerprints", value: fingerprints.map { "\($0.kind):\($0.hash):\($0.len)" }.joined(separator: ","))]
        var request = URLRequest(url: parts.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let answer = try JSONDecoder().decode(SecretSame.self, from: await perform(request))
        guard answer.login == login else { throw HubError.invalidResponse }
        return answer.same
    }

    private struct SecretSame: Decodable { let login: String; let same: Bool? }

    /// `POST /ui/secrets/fingerprints`: the hub then blocks and masks the login's values in texts. It answers how many
    /// fingerprints are new and how many it had; the two cover every item that was sent.
    public func registerFingerprints(hub: URL, database: String, client: String, requestID: UUID = UUID(), login: String,
                                     items: [SecretFingerprint]) async throws -> SecretReceipt {
        let body = try SecretCommand.fingerprints(requestID: requestID, database: database, login: login, items: items)
        let receipt = try await secretCommand("ui/secrets/fingerprints", hub: hub, client: client, body: body)
        guard receipt.matches(requestID: requestID, client: client, login: login), let stored = receipt.stored, let known = receipt.known,
              stored >= 0, known >= 0, stored + known == items.count else { throw HubError.invalidResponse }
        return receipt
    }

    /// `POST /ui/team/logins`: the title of one login reference in the catalog, and with `note` the owner's words for
    /// its note (`""` takes it away; `SecretCommand.title`). A title gives no access.
    public func saveLoginTitle(hub: URL, database: String, client: String, requestID: UUID = UUID(), sha256: String, login: String,
                               title: String, note: String? = nil) async throws -> SecretReceipt {
        let body = try SecretCommand.title(requestID: requestID, database: database, sha256: sha256, login: login, title: title,
                                           note: note)
        let receipt = try await secretCommand("ui/team/logins", hub: hub, client: client, body: body)
        guard receipt.matches(requestID: requestID, client: client, login: login), receipt.deleted != true,
              receipt.sha256?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw HubError.invalidResponse }
        return receipt
    }

    /// `POST /ui/team/logins` with `delete`: one login reference leaves the catalog. Its value stays in the vaults.
    public func removeLogin(hub: URL, database: String, client: String, requestID: UUID = UUID(), sha256: String,
                            login: String) async throws -> SecretReceipt {
        let body = try SecretCommand.removal(requestID: requestID, database: database, sha256: sha256, login: login)
        let receipt = try await secretCommand("ui/team/logins", hub: hub, client: client, body: body)
        guard receipt.matches(requestID: requestID, client: client, login: login), receipt.deleted == true else {
            throw HubError.invalidResponse
        }
        return receipt
    }

    private func secretCommand(_ route: String, hub: URL, client: String, body: Data) async throws -> SecretReceipt {
        var request = URLRequest(url: hub.appendingPathComponent(route))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client, forHTTPHeaderField: "X-Fleet-Client")
        request.httpBody = body
        return try JSONDecoder().decode(SecretReceipt.self, from: await perform(request))
    }

    public func profiles(hub: URL, database: String) async throws -> ProfileList {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/profiles"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 2_097_152)
        let list = try JSONDecoder().decode(ProfileList.self, from: data)
        try list.validate(database: database)
        return list
    }

    /// `GET /ui/kpis?agent=` (owner API 1.275, feature `kpis`): one agent's active KPIs, oldest first, with 8 weeks of
    /// values. A reading of another generation or of another agent is no reading of this one.
    public func kpis(hub: URL, database: String, agent: String) async throws -> AgentKPIs {
        guard agent.range(of: "^[a-z][a-z0-9_-]{0,63}$", options: .regularExpression) != nil else {
            throw HubError.invalidResponse
        }
        var parts = URLComponents(url: hub.appendingPathComponent("ui/kpis"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "agent", value: agent)]
        var request = URLRequest(url: parts.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await boundedArtifactRead(request, limit: 2_097_152)
        let list = try JSONDecoder().decode(AgentKPIs.self, from: data)
        guard list.db == database, list.agent == agent, list.kpis.allSatisfy({ $0.agent == agent }) else {
            throw HubError.invalidResponse
        }
        return list
    }

    /// `GET /ui/notes/<agent>` (owner feature `agent_notes`): one agent's own working notes and every version of
    /// them. There is no write beside it, here or on the hub: these are not the owner's words.
    public func notes(hub: URL, database: String, agent: String) async throws -> AgentNotes {
        guard agent.range(of: "^[a-z][a-z0-9_-]{0,63}$", options: .regularExpression) != nil else {
            throw HubError.invalidResponse
        }
        var parts = URLComponents(url: hub.appendingPathComponent("ui/notes/\(agent)"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        var request = URLRequest(url: parts.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await boundedArtifactRead(request, limit: 1_048_576)
        let notes = try JSONDecoder().decode(AgentNotes.self, from: data)
        try notes.validate(database: database, agent: agent)
        return notes
    }

    /// `GET /ui/memory/<agent>` (owner feature `agent_memory`): the lessons of one agent that stand, newest first,
    /// each with the hub's own evidence. There is no write beside it, here or on the hub: these are the agent's.
    public func memory(hub: URL, database: String, agent: String) async throws -> AgentMemory {
        guard agent.range(of: "^[a-z][a-z0-9_-]{0,63}$", options: .regularExpression) != nil else {
            throw HubError.invalidResponse
        }
        var parts = URLComponents(url: hub.appendingPathComponent("ui/memory/\(agent)"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        var request = URLRequest(url: parts.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await boundedArtifactRead(request, limit: 4_194_304)
        let memory = try JSONDecoder().decode(AgentMemory.self, from: data)
        try memory.validate(database: database, agent: agent)
        return memory
    }

    public func goal(hub: URL, database: String, id: Int) async throws -> GoalDetail {
        guard id > 0 else { throw HubError.invalidResponse }
        var parts = URLComponents(url: hub.appendingPathComponent("ui/goals/\(id)"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 2_097_152)
        let detail = try JSONDecoder().decode(GoalDetail.self, from: data)
        try detail.validate(database: database, goalID: id)
        return detail
    }

    public func triggerChecks(hub: URL, database: String) async throws -> TriggerCheckCatalog {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/checks"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 2_097_152)
        let catalog = try JSONDecoder().decode(TriggerCheckCatalog.self, from: data)
        try catalog.validate(database: database)
        return catalog
    }

    public func capacity(hub: URL, database: String) async throws -> CapacityReport {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/capacity"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 2_097_152)
        let report = try JSONDecoder().decode(CapacityReport.self, from: data)
        try report.validate(database: database)
        return report
    }

    /// `GET /ui/mobile/asks/<id>` (owner feature `ask_follow_ups`, UI-API.md 1.360): the card of one ask of his, by the request
    /// id of a message of it: his messages, the agents' answers to them and the heads of its tasks, each in time order.
    /// A card of another generation, or of another ask, is no card of this one.
    public func askCard(hub: URL, database: String, id: String) async throws -> AskCard {
        guard UUID(uuidString: id) != nil else { throw HubError.invalidResponse }
        var parts = URLComponents(url: hub.appendingPathComponent("ui/mobile/asks/\(id.lowercased())"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        var request = URLRequest(url: parts.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await boundedArtifactRead(request, limit: 4_194_304)
        let card = try JSONDecoder().decode(AskCard.self, from: data)
        try card.validate(database: database, id: id)
        return card
    }

    public func triggers(hub: URL, database: String) async throws -> TriggerList {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/triggers"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 2_097_152)
        let list = try JSONDecoder().decode(TriggerList.self, from: data)
        try list.validate(database: database)
        return list
    }

    public func trigger(hub: URL, database: String, id: Int, before: Int? = nil) async throws -> TriggerDetail {
        guard id > 0, before == nil || before! > 0 else { throw HubError.invalidResponse }
        var parts = URLComponents(url: hub.appendingPathComponent("ui/triggers/\(id)"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "limit", value: "50")]
        if let before { parts.queryItems!.append(.init(name: "before", value: String(before))) }
        let (data, _) = try await boundedArtifactRead(URLRequest(url: parts.url!), limit: 2_097_152)
        let detail = try JSONDecoder().decode(TriggerDetail.self, from: data)
        try detail.validate(database: database, id: id, before: before)
        return detail
    }

    /// `limit`: the events of one page, at most the hub's 500 (`RuntimePage.validate`). **A thread's first read takes the
    /// hub's whole page** (fix round 3b), so a long task opens in one round trip: at 200 a page, the capture's live task
    /// took three or four, and its thread came 4.9 s after a click on a hub that answers a page in 1.2–1.6 s.
    public func events(hub: URL, database: String, task: Int, after: Int, limit: Int = 200) async throws -> RuntimePage {
        let limit = min(max(limit, 1), RuntimePage.most)
        var parts = URLComponents(url: hub.appendingPathComponent("ui/tasks/\(task)/events"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "after", value: String(after)),
                            .init(name: "limit", value: String(limit))]
        var request = URLRequest(url: parts.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // 3 MiB for 200 events, and as much for each event of a larger page.
        let (data, _) = try await boundedArtifactRead(request, limit: max(3, (3 * limit + 199) / 200) * 1024 * 1024)
        let page = try JSONDecoder().decode(RuntimePage.self, from: data)
        try page.validate(database: database, task: task, after: after)
        return page
    }

    public func artifacts(in context: ArtifactContext) async throws -> ArtifactList {
        var request = URLRequest(url: try context.listURL())
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await boundedArtifactRead(request, limit: 256 * 1024, checkedOutputs: true, shared: false)
        return try ArtifactList.decode(data, context: context)
    }

    public func desktop(in context: DesktopContext) async throws -> DesktopFrame {
        var request = URLRequest(url: try context.url())
        request.timeoutInterval = 4
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, _) = try await boundedArtifactRead(request, limit: 1_500_000, shared: false)
        return try JSONDecoder().decode(DesktopFrame.self, from: data)
    }

    public func artifact(_ artifact: CheckedArtifact, in context: ArtifactContext) async throws -> ArtifactPayload {
        var request = URLRequest(url: try context.fileURL(artifact))
        request.setValue(artifact.mime, forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (data, _) = try await boundedArtifactRead(request, limit: artifact.bytes, checkedOutputs: true, shared: false) { response in
            try ArtifactValidation.response(response, artifact: artifact, context: context)
        }
        return try ArtifactValidation.payload(data, artifact: artifact)
    }

    /// A bounded read of the hub. **An identical read on its way shares its answer** (`HubReads`), unless the caller
    /// checks the answer in a way of its own (`shared: false`: a checked output, a desktop frame). `file`: the read
    /// takes a file's time limits (`files`).
    private func boundedArtifactRead(_ request: URLRequest, limit: Int, checkedOutputs: Bool = false, shared: Bool = true,
                                     file: Bool = false,
                                     validate: @escaping @Sendable (HTTPURLResponse) throws -> Void = { _ in }) async throws -> (Data, HTTPURLResponse) {
        // A read that checks its answer in a way of its own never shares: another caller's check is not its check.
        let kind = HubReads.Kind.bounded(limit: limit, checkedOutputs: checkedOutputs)
        guard shared, let key = HubReads.key(request, in: limits(file: file), kind: kind) else {
            return try await transferRead(request, limit: limit, checkedOutputs: checkedOutputs, file: file,
                                          validate: validate)
        }
        let answer = try await reads.share(key) { [self] in
            let (data, response) = try await transferRead(request, limit: limit, checkedOutputs: checkedOutputs,
                                                          file: file, validate: validate)
            return HubReads.Answer(data: data, response: response)
        }
        // A bounded read shares only with bounded reads of its own bound, which keep their response.
        guard answer.data.count <= limit, let response = answer.response else { throw HubError.invalidResponse }
        return (answer.data, response)
    }

    /// The time limits of a read (this client's session), or of a file's read (`files`).
    private func limits(file: Bool) -> URLSessionConfiguration {
        file ? Self.files.configuration : session.configuration
    }

    private func transferRead(_ request: URLRequest, limit: Int, checkedOutputs: Bool, file: Bool,
                              validate: @Sendable (HTTPURLResponse) throws -> Void) async throws -> (Data, HTTPURLResponse) {
        // A separate ephemeral session lets every failure/cancellation stop the transfer immediately.
        let transfer = URLSession(configuration: limits(file: file), delegate: NoRedirects(), delegateQueue: nil)
        defer { transfer.invalidateAndCancel() }
        // With this Mac's key, to the hub's number, and its answer under this request's own address (`hubBytes`).
        // `hubRead` reads the body of an answer that is no 2xx, so that a refusal of this Mac's key counts as in `hubData`.
        let bytes: URLSession.AsyncBytes, answer: URLResponse
        switch try await transfer.hubRead(for: request) {
        case .stream(let stream, let response):
            bytes = stream
            answer = response
        case .answered(let body, let response):
            guard let response = response as? HTTPURLResponse, response.url == request.url else { throw ArtifactError.identity }
            throw Self.readRefusal(status: response.statusCode, body: body, checkedOutputs: checkedOutputs)
        }
        guard let response = answer as? HTTPURLResponse, response.url == request.url else { throw ArtifactError.identity }
        if response.statusCode != 200 {
            throw Self.readRefusal(status: response.statusCode, body: await Self.refusalBody(bytes), checkedOutputs: checkedOutputs)
        }
        guard response.expectedContentLength <= limit else { throw ArtifactError.size }
        try validate(response)
        var data = Data()
        data.reserveCapacity(min(limit, 256 * 1024))
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < limit else { throw ArtifactError.size }
            data.append(byte)
        }
        try Task.checkCancellation()
        return (data, response)
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        // A read of the hub that is on its way already is the answer to the same read now (`HubReads`); a write never is.
        guard let key = HubReads.key(request, in: session.configuration) else { return try await send(request) }
        return try await reads.share(key) { [self] in
            HubReads.Answer(data: try await send(request), response: nil)
        }.data
    }

    /// `carrier`: the session that carries it (`files`), or nil for this client's own.
    private func send(_ request: URLRequest, through carrier: URLSession? = nil) async throws -> Data {
        let (data, response) = try await (carrier ?? session).hubData(for: request)
        HubWrites.note(request)
        guard let response = response as? HTTPURLResponse else { throw HubError.invalidResponse }
        guard response.statusCode == 200 else { throw HubError.refusal(.read(status: response.statusCode, body: data)) }
        return data
    }

    /// The error for a read the hub refused. **Every status carries the hub's own sentence**, which this path used
    /// to throw away: a 403 and a 503 both reached the owner as a bare number, on all ten screens that read through
    /// it, while the hub had written him a line about each.
    ///
    /// `checkedOutputs` is the one exception, and only the two reads of a task's checked outputs ask for it, because
    /// that screen **acts** on two statuses: 409 says the list it holds is no longer the hub's, so `ArtifactPreview`
    /// empties it, and 422 that the hub blocked text carrying a registered login. Everywhere else a 409 means the
    /// hub's generation changed — the hub writes "hub generation changed; refresh state" — and the outputs' sentence,
    /// "The checked output list changed. Reload checked outputs.", was the wrong one on the other eight screens.
    ///
    /// The flag is why `ArtifactError.stale` keeps no words of its own: `Desktop` throws it for a screenshot that is
    /// too old, which is no refusal and has no sentence to carry, and words on that case would still leave the eight
    /// screens showing the outputs' line unless each one read the payload.
    static func readRefusal(status: Int, body: Data, checkedOutputs: Bool) -> Error {
        switch status {
        case 409 where checkedOutputs: return ArtifactError.stale
        case 422 where checkedOutputs: return ArtifactError.refusedText
        default: return HubError.refusal(.read(status: status, body: body))
        }
    }

    /// The refusal's own body, bounded: the hub writes one line, and a body that will not read must not hide the
    /// status behind it.
    private static func refusalBody(_ bytes: URLSession.AsyncBytes) async -> Data {
        var body = Data()
        body.reserveCapacity(4096)
        do {
            for try await byte in bytes {
                body.append(byte)
                if body.count >= 8192 { break }
            }
        } catch {}
        return body
    }
}
