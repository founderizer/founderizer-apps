import Foundation
import Synchronization

/// **The mailbox's two calls, on the member's side** (agent-sharing-spec.md 4.1 and 4.2, with Teams design 4, 3.3).
///
/// - **No bearer, no account, no fleet id and no device id**: a box id and sealed bytes. The mailbox admits a member's
///   call by the box, never by the caller, and a member's app never gets `401` or `402`: those answer a hub's bearer.
/// - **Never `open`**: only a hub with a live licence makes or keeps a box. So a box that no such hub keeps is `closed`
///   for the app, and it asks for it again after 5 seconds, then 10, 20, 40, and then each 60 (`SharedLinkBoxes`).
/// - **No redirect followed, and a bounded read**: 1 MiB of messages and their frame for a wait, 64 KiB for a put and for
///   each refusal. A whole call ends at its wait plus 10 seconds.
/// - **The address is the app's own release channel** (`AppUpdate.defaultChannel`) with the two paths, as the hub's is
///   its `release_channel()`: one place of ours for both ends.
public struct SharedLinkMailbox: Sendable {
    /// Seconds that the mailbox holds one wait at most.
    public static let waitLongest = 25
    /// Seconds after its wait at which a call ends with no answer.
    public static let extraSeconds = 10
    /// Bytes of a wait's answer at most: 1 MiB of base64 data and the frame of its messages (the hub's WAIT_READ_MOST).
    public static let waitReadMost = 1024 * 1024 + 256 * 1024
    /// Bytes of a put's answer, and of each refusal, at most.
    public static let putReadMost = 64 * 1024
    /// Boxes that one wait names at most.
    public static let boxesMost = 256
    /// The hold after a 429, or a 503 with a Retry-After, that names no whole number of seconds; and its longest.
    public static let retryDefault = 60, retryMost = 1200

    /// One wait's answer.
    public struct WaitAnswer: Equatable, Sendable {
        /// The mailbox's id of its process: a new one sets each `after` to 0 (spec 4.2).
        public let start: String
        /// The sealed bytes of each message of a box that the call named, by box and then by `n`.
        public let messages: [Message]
        /// The highest `n` that the answer named for each box, also of a message that was dropped for its shape.
        public let newest: [String: Int]
        /// The named boxes that the mailbox does not hold now.
        public let closed: Set<String>
    }

    public struct Message: Equatable, Sendable {
        public let box: String
        public let n: Int
        public let data: Data
        /// True only when the mailbox says `"own": true` (a-join-wire.md 4): the put carried the put secret of the box's
        /// code. A strict flag: a 1, a text or no key is no `own`.
        public var own = false
    }

    /// Why a call gave nothing to use. Its words hold no box id and no byte of a message.
    public enum Failure: Error, Equatable, Sendable {
        /// `404 closed`: no box that the wait named exists now.
        case closed
        /// `404 no_reader`: nobody waited on the box of the put in the last 60 seconds.
        case noReader
        /// `429`, or a `503` with a Retry-After: no call before this many seconds.
        case held(Int)
        /// Any other answer: its status (a redirect too, which is never followed), and the mailbox's word, if any.
        case refused(Int, String?)
        /// No whole answer in time, no connection, or more bytes than the call reads.
        case noAnswer
    }

    /// One POST: the request, and the most bytes of the answer that are read; its status, its Retry-After and its bytes.
    public typealias Transport = @Sendable (URLRequest, Int) async throws -> (status: Int, retryAfter: String?, body: Data)

    public let channel: String
    let transport: Transport

    public init(channel: String = AppUpdate.defaultChannel, transport: Transport? = nil) {
        self.channel = channel
        self.transport = transport ?? Self.network()
    }

    /// One wait on `boxes` ({box: after}) for at most `seconds`.
    public func wait(boxes: [String: Int], seconds: Int = SharedLinkMailbox.waitLongest) async throws(Failure) -> WaitAnswer {
        guard (1...Self.boxesMost).contains(boxes.count), boxes.keys.allSatisfy(SharedLinkWire.isBox),
              boxes.values.allSatisfy({ (0...SharedLinkWire.nMost).contains($0) }),
              (0...Self.waitLongest).contains(seconds) else { throw .refused(0, "invalid") }
        let named = boxes.keys.sorted()
        let body = SharedLinkJSON.object([("boxes", .object(named.map { ($0, SharedLinkJSON.number(boxes[$0]!)) })),
                                          ("wait", .number(seconds))]).written
        let (status, data) = try await call("/api/link/wait", body: body, seconds: seconds + Self.extraSeconds,
                                            most: Self.waitReadMost)
        guard status == 200, let got = Self.object(data), let start = got.text("start"), Self.isStart(start) else {
            throw .refused(status, nil)     // the end of a wait is a 200 with its start: a 204 of a proxy hides a restart
        }
        var messages: [Message] = [], newest: [String: Int] = [:]
        for one in got.objects("messages") ?? [] {
            guard let box = one.text("box"), boxes[box] != nil, let n = one.whole("n"), n >= 1 else { continue }
            newest[box] = max(n, newest[box] ?? 0)
            guard let text = one.text("data"), let sealed = Data(base64Encoded: text),
                  (1...SharedLinkWire.sealedMost).contains(sealed.count) else { continue }
            messages.append(Message(box: box, n: n, data: sealed, own: one.flag("own") == true))
        }
        let closed = Set((got.fields["closed"] as? [Any] ?? []).compactMap { $0 as? String }.filter { boxes[$0] != nil })
        return WaitAnswer(start: start, messages: messages, newest: newest, closed: closed)
    }

    /// One put of sealed bytes into a box: the mailbox's `start` and the message's `n`.
    public func put(box: String, data: Data) async throws(Failure) -> (start: String, n: Int) {
        guard SharedLinkWire.isBox(box), (1...SharedLinkWire.sealedMost).contains(data.count) else {
            throw .refused(0, "invalid")
        }
        let body = SharedLinkJSON.object([("box", .text(box)), ("data", .text(data.base64EncodedString()))]).written
        let (status, answer) = try await call("/api/link/put", body: body, seconds: Self.extraSeconds,
                                              most: Self.putReadMost)
        guard status == 200, let got = Self.object(answer), let start = got.text("start"), Self.isStart(start),
              let n = got.whole("n"), n >= 1 else { throw .refused(status, nil) }
        return (start, n)
    }

    /// The status and the bytes of a 200, or the call's Failure.
    func call(_ path: String, body: String, seconds: Int, most: Int) async throws(Failure) -> (Int, Data) {
        guard let url = Self.address(channel, path) else { throw .refused(0, "address") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: TimeInterval(seconds))
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Founderizer", forHTTPHeaderField: "User-Agent")
        let answer: (status: Int, retryAfter: String?, body: Data)
        do {
            answer = try await transport(request, most)
        } catch {
            throw .noAnswer
        }
        guard answer.body.count <= most else { throw .noAnswer }
        if answer.status == 200 { return (200, answer.body) }
        let said = Self.object(answer.body)?.text("error")
        switch answer.status {
        case 404 where said == "closed": throw .closed
        case 404 where said == "no_reader": throw .noReader
        case 429: throw .held(Self.hold(answer.retryAfter))
        case 503 where answer.retryAfter != nil: throw .held(Self.hold(answer.retryAfter))
        default: throw .refused(answer.status, said)
        }
    }

    /// The seconds of a Retry-After, from 1 to `retryMost`; `retryDefault` when it names no whole number.
    static func hold(_ text: String?) -> Int {
        guard let seconds = Int((text ?? "").trimmingCharacters(in: .whitespaces)) else { return retryDefault }
        return min(max(seconds, 1), retryMost)
    }

    static func object(_ data: Data) -> SharedLinkMessage? { SharedLinkMessage(json: data) }

    /// The id of the mailbox's process: 1 to 64 characters of printable ASCII with no space.
    static func isStart(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && text.utf8.allSatisfy { (0x21...0x7e).contains($0) }
    }

    /// The address of a call: an https address of a host with no user, query or fragment; plain http only to this
    /// machine's own loopback address, for a test's stand-in.
    static func address(_ channel: String, _ path: String) -> URL? {
        guard !channel.contains("?"), !channel.contains("#"), let parts = URLComponents(string: channel),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        switch parts.scheme {
        case "https": break
        case "http" where ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host): break
        default: return nil
        }
        var trimmed = channel
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return URL(string: trimmed + path)
    }

    // ------------------------------------------------------------------------------------------- the network

    /// The calls through the system: an ephemeral session that keeps no cookie, no cache and no credential, that follows
    /// no redirect, and that reads at most the call's bytes. `configuration` is a test's.
    public static func network(_ configuration: URLSessionConfiguration = .ephemeral) -> Transport {
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: configuration)
        return { request, most in
            let limited: @Sendable () async throws -> (Int, String?, Data) = {
                let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect.shared)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                var body = Data()
                for try await byte in bytes {
                    body.append(byte)
                    if body.count > most { break }      // one byte more than the call reads: the caller refuses it
                }
                return (http.statusCode, http.value(forHTTPHeaderField: "Retry-After"), body)
            }
            // the whole call ends at its time, also when each step is slow (a socket's time bounds one step only)
            return try await withThrowingTaskGroup(of: (Int, String?, Data)?.self) { group in
                group.addTask { try await limited() }
                group.addTask {
                    try await Task.sleep(for: .seconds(request.timeoutInterval))
                    return nil
                }
                defer { group.cancelAll() }
                guard let first = try await group.next(), let answer = first else { throw URLError(.timedOut) }
                return (status: answer.0, retryAfter: answer.1, body: answer.2)
            }
        }
    }

    /// A redirect is never followed: the 3xx is the answer, which the call refuses.
    final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        static let shared = NoRedirect()
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

// ----------------------------------------------------------------------------------------------- the boxes' waits

/// **What the app knows of the mailbox**, for its one wait on all boxes: its `start`, the highest `n` read of each box,
/// and the boxes that it says are `closed` (design 4, 3.3).
public struct SharedLinkBoxes: Sendable {
    /// Seconds before a closed box is named again: 5, then 10, 20, 40, and then each 60.
    public static let closedWaits: [TimeInterval] = [5, 10, 20, 40, 60]

    struct Closed: Sendable {
        let since: Date
        var tries: Int
        var next: Date
    }

    var start: String?
    var after: [String: Int] = [:]
    var closed: [String: Closed] = [:]

    public init() {}

    /// The boxes of the next wait, with their `after`: each wanted box but a closed one before its next try.
    public func toWait(_ wanted: Set<String>, now: Date) -> [String: Int] {
        var boxes: [String: Int] = [:]
        for box in wanted where closed[box].map({ $0.next <= now }) ?? true { boxes[box] = after[box] ?? 0 }
        return boxes
    }

    /// The soonest time that a closed box of `wanted` is named again.
    public func nextTry(_ wanted: Set<String>) -> Date? { wanted.compactMap { closed[$0]?.next }.min() }

    /// Since when the box is closed, or nil.
    public func closedSince(_ box: String) -> Date? { closed[box]?.since }

    /// A wait's answer: a new `start` sets each `after` to 0 (spec 4.2) before the answer's own `n` count; each named box
    /// that is not closed is held again.
    public mutating func took(_ answer: SharedLinkMailbox.WaitAnswer, named: Set<String>, now: Date) {
        if answer.start != start {
            start = answer.start
            after = [:]
        }
        for (box, n) in answer.newest { after[box] = max(n, after[box] ?? 0) }
        for box in named {
            if answer.closed.contains(box) { close(box, now: now) } else { closed[box] = nil }
        }
    }

    /// `404 closed`: no named box exists now.
    public mutating func allClosed(_ named: Set<String>, now: Date) {
        for box in named { close(box, now: now) }
    }

    mutating func close(_ box: String, now: Date) {
        var entry = closed[box] ?? Closed(since: now, tries: 0, next: now)
        entry.next = now.addingTimeInterval(Self.closedWaits[min(entry.tries, Self.closedWaits.count - 1)])
        entry.tries += 1
        closed[box] = entry
    }

    /// A box that the app reads no more.
    public mutating func forget(_ box: String) {
        after[box] = nil
        closed[box] = nil
    }
}
