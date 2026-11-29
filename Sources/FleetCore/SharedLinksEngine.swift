import CryptoKit
import Foundation

// The member's side of one link after its join (Founderizer for Teams, design 4, piece 5a): the operations of
// agent-sharing-spec.md 3.6 with design 4's `work` (3.6) and decisions D6 and D7, the company of D87, the ends, and the
// waits of a request that gets no answer. The join itself (Teams' new handshake, a-join-wire.md) is a later piece: its
// client half gives what it holds to `SharedLinks.adopt(_:now:)` (`SharedLinkJoin`), and from there this engine asks
// `list` until the owner lets the device in. Pure: each input carries the time, and the engine gives the puts that it
// wants, so a test drives it with a clock of its own and no network. The store (`SharedLinks`) keeps it and runs the
// calls.

/// **What the app keeps of one link**, beside its keys: written whole to the app's own folder at each change, never to
/// a path that the other side named. The keys are in the keychain (`SharedLinkSecrets`).
public struct SharedLink: Codable, Equatable, Sendable, Identifiable {
    /// The app's own id of the link: its keychain item, its folder and every key of a notification or a draft.
    public let id: UUID
    public var phase: SharedLinkPhase
    /// The owner's name of the offer (`from`), fixed when the person pressed Join (spec 6.2).
    public var from: String?
    /// The first agent of the offer.
    public var first: SharedAgentName?
    /// The hub's generation (`db` of `list`): a new one drops the copies of the conversations (spec 6.2).
    public var db: String?
    /// The fleet's id of the hub's licence (`fleet` of `list`), which a phone seals its push value for (B9's m4); nil
    /// while the fleet holds no licence, or from a hub before it.
    public var fleet: String?
    /// The agents of `list`, in its order.
    public var agents: [SharedLinkAgent] = []
    /// The device's own count of its messages: each new `send` has a higher one (spec 3.6).
    public var count: Int = 0
    /// The company of `list` (decision D87): its name, and the value of its logo.
    public var company: SharedLinkCompany?
    /// The value of the logo whose PNG the store keeps for this link, or nil.
    public var logo: String?
    /// The work that the member's conversations opened (design 4, 3.6), as `work` gave it last; nil while none was
    /// read, or while the hub does not know `work` (D6). It stays while the fleet does not answer.
    public var jobs: [SharedJob]?
    /// The copy of each conversation, by the agent's id of `list`.
    public var conversations: [String: SharedConversation] = [:]
    public let made: Date
    /// When the member pressed the bin on "This Mac" (`leave`), or nil. The link then shows no row, keeps its keys and
    /// its pending `leave` until the hub answers it or says `ended` (B9 10.21, point 2), and the store then takes it
    /// away whole. Kept, so that a start of the app sends the `leave` again.
    public var leaveAsked: Date?
    /// The end of an ask that waits: 8 days after its first `find` (a-join-wire.md 10), so that a device that missed the
    /// ask's end does not wait for ever. nil for a link that was adopted with no such time.
    public var waitUntil: Date?

    /// The heading of the link's group in the sidebar: the company's name where the hub gives one (D88, the join design's
    /// E22), else "Shared by <the owner's name>" (spec 7.2).
    public var heading: String? {
        if let name = company?.name { return name }
        return from.map { String(l10n: "Shared by \($0)") }
    }
}

/// Where a link stands.
public enum SharedLinkPhase: String, Codable, Sendable {
    /// The device's ask waits for the owner: `list` answers `offered` or `waiting`, and the app asks again each 5
    /// seconds.
    case waiting
    /// The device is the link's: the shared chats.
    case active
    /// The owner refused the device (a `k_end` answer `refused`).
    case refused
    /// The owner typed three wrong numbers (`again`): the join's client half starts a new round.
    case again
    /// The share ended after the join (a `k_end` answer `ended`): "No longer shared".
    case ended
    /// The ask ended before its join (`ended` while it waited, or its 8 days passed): the code does not work now.
    case failed
    /// The member pressed the bin on "This Mac": no row; the `leave` goes until the hub answers it (B9 10.21, point 2).
    case leaving
    /// The hub answered the `leave`: the store takes the link away whole, its key too.
    case left
    /// A phase of a later version (such as the join's `checking`): the link is kept as it is and not run, so that this
    /// version never takes `active` without the later version's check, and never writes over its file.
    case unknown
}

/// An agent of `list`.
public struct SharedLinkAgent: Codable, Equatable, Sendable {
    /// The agent's id in the fleet, as text of 64 characters at most: no path and no key is made from it.
    public let agent: String
    public let words: SharedAgentName
    /// The newest number of its conversation, as `list` gave it.
    public var newest: Int
    /// What runs the agent (`ai`), or nil from a hub before it.
    public var ai: SharedAgentAI? = nil
}

/// The company of `list` and of the join's offer (decision D87).
public struct SharedLinkCompany: Codable, Equatable, Sendable {
    /// Its name, or nil.
    public let name: String?
    /// The first 16 hex characters of its logo's SHA-256, or nil.
    public let logo: String?
    /// The value of its picture of 128 pixels, or nil (the Teams coordinator's D150 e, not served yet): a company with
    /// no large picture is a normal state, and the app reads the logo of 64 pixels only.
    public var logo128: String? = nil

    /// The company of a `company` object: its name by the names' rule, and each logo's value only as 16 hex
    /// characters; nil for no object and for one with neither a name nor a logo.
    public static func read(_ company: SharedLinkMessage?) -> SharedLinkCompany? {
        guard let company else { return nil }
        let name = company.text("name").flatMap { SharedLinkNames.ok($0) ? $0 : nil }
        let logo = company.text("logo").flatMap(logoValue)
        // the large picture's value (D150 e): absent or null is a normal state, and this app reads the 64-pixel one only
        let logo128 = company.text("logo128").flatMap(logoValue)
        return name == nil && logo == nil ? nil : SharedLinkCompany(name: name, logo: logo, logo128: logo128)
    }

    /// A logo's value: the first 16 hex characters of its PNG's SHA-256, in lower case; nil for any other text.
    static func logoValue(_ text: String) -> String? {
        text.utf8.count == 16 && text.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) ? text : nil
    }
}

/// One task of `work` (design 4, 3.6).
public struct SharedJob: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case working, done, failed, canceled }
    public let n: Int
    public let agent: String
    public let title: String
    public let state: State
    public let line: String?
    public let at: Int

    /// The title as the task list shows it: the hub can send an empty title (its `title or ""`), and then the app's own
    /// word for a task stands in its place.
    public var shownTitle: String { title.isEmpty ? String(l10n: "Task") : title }
}

/// The copy of one conversation.
public struct SharedConversation: Codable, Equatable, Sendable {
    /// The app's own id of the conversation: its file, its notification and its draft.
    public let id: UUID
    /// The messages, in the order of `n`, 2,000 at most (spec 6.2).
    public var messages: [SharedMessage] = []
    /// The member's messages that wait for their answer, or that did not go.
    public var outbox: [SharedOutgoing] = []
    /// The newest `n` that the chat drew: `seen` of a `send`.
    public var seen: Int = 0
    /// True while the agent read the member's newest message and has not answered (`replying`).
    public var replying = false
    /// The highest `n` that a `read` served, also of a row that the app does not keep (a `who` that it does not know):
    /// the next `read` goes on after it, so such a row is never read again and again.
    public var served = 0

    public var newest: Int { messages.last?.n ?? 0 }
    /// Where the next `read` starts.
    public var readFrom: Int { max(newest, served) }
    public static let kept = 2000
}

/// One message of a conversation.
public struct SharedMessage: Codable, Equatable, Sendable {
    public enum Who: String, Codable, Sendable { case you, agent }
    public let n: Int
    public let who: Who
    public let text: String
    public let at: Int
}

/// A message of the member that is not in the conversation yet.
public struct SharedOutgoing: Codable, Equatable, Sendable {
    public enum State: Codable, Equatable, Sendable {
        /// Sent, with no final answer yet (also after `slow`: it goes again after 60 seconds).
        case sending
        /// A final refusal: the bubble dimmed, with the line of its code (`SharedLinkWords.notSent`).
        case refused(String)
        /// `newer`: the agent wrote first. The app reads it, and the text goes back to the composer, with no line.
        case newer
    }
    /// The request's id, which becomes the message's `msg_id` in the hub.
    public let id: String
    public let count: Int
    public let seen: Int
    public let text: String
    public var state: State
}

/// **The keys of one link**, kept in one keychain item (spec 6.2): `K`, the salt of its keys (`inv`, as today's hub and
/// vectors make them) and the device's public key.
public struct SharedLinkSecrets: Codable, Equatable, Sendable {
    public var inv: Data
    public var k: Data
    public var deviceKey: Data

    public init(inv: Data, k: Data, deviceKey: Data) {
        self.inv = inv
        self.k = k
        self.deviceKey = deviceKey
    }

    public var keys: SharedLinkWire.LinkKeys { SharedLinkWire.linkKeys(inv: inv, k: k) }
}

/// **The seam of the join** (a-join-wire.md; its client half is a later piece, after Chat and files' a1 and a2): what a
/// device holds once its ask is made, which `SharedLinks.adopt(_:now:)` takes. From then on this engine asks `list` until
/// the owner lets the device in, and the link's ops go as built.
public struct SharedLinkJoin: Sendable {
    /// The salt of the link's keys: today's `inv` (5a-join puts the join's `ts` in its place, as its own tested step).
    public let inv: Data
    /// `K`.
    public let k: Data
    /// The device's public key.
    public let deviceKey: Data
    /// The owner's name of the offer.
    public let from: String
    /// The first agent of the offer, or nil.
    public let first: SharedAgentName?
    /// The time of the ask's first `find`: its wait ends 8 days later (a-join-wire.md 10).
    public let firstFind: Date

    /// Days that an ask waits at most after its first `find`.
    public static let waitDays: TimeInterval = 8 * 86400

    public init(inv: Data, k: Data, deviceKey: Data, from: String, first: SharedAgentName?, firstFind: Date) {
        self.inv = inv
        self.k = k
        self.deviceKey = deviceKey
        self.from = from
        self.first = first
        self.firstFind = firstFind
    }

    /// True for keys of 32 bytes and names by the names' rule.
    var valid: Bool {
        inv.count == 32 && k.count == 32 && deviceKey.count == 32 && SharedLinkNames.ok(from)
            && first.map { SharedLinkNames.ok($0.name) && SharedLinkNames.roleOK($0.role) } ?? true
    }
}

/// One put that the engine wants: sealed bytes for a box.
public struct SharedLinkPut: Equatable, Sendable {
    public let box: String
    public let data: Data
    /// What the put carries, so that a newer copy of the same request takes its place in the line.
    let what: String
}

/// **The member's side of one link.**
public struct SharedLinkEngine: Sendable {
    /// Seconds before a request with no answer goes again: 5, then 10, 20, 40, and then each 60 (spec 3.4, 3.5).
    public static let waits: [TimeInterval] = [5, 10, 20, 40, 60]
    /// `list` requests in a row with no answer before the link "Does not answer" (D7: about 3 minutes with the waits).
    public static let silentLists = 6
    /// Seconds of `closed` for the link's box before it "Does not answer" (D7).
    public static let silentClosed: TimeInterval = 180
    /// Seconds between two `list` while the device's ask waits (spec 3.4; a-join-wire.md 10).
    public static let askEvery: TimeInterval = 5
    /// Seconds before a `slow` message goes again, with its id and its count (spec 3.6).
    public static let slowWait: TimeInterval = 60
    /// Seconds between two puts of one link at least (the coordinator's D73 c: about one put each second).
    public static let putGap: TimeInterval = 1
    /// Seconds that a request of `ask(op:fields:)` is sent again at most: within the 600 seconds of an op's `at` window
    /// (`leave_person`, `device_remove`), and never for ever, as an op that the hub does not repeat by its id would act
    /// twice.
    public static let askWithin: TimeInterval = 600
    /// Seconds between two `list` that news of an agent that `list` does not name asks at most.
    public static let unknownNewsEvery: TimeInterval = 60
    /// A pending `leave` goes at the pace of a request with no answer for its first hour, then once an hour, and the
    /// link ends 30 days after the press (a-join-wire.md v18, 10b point 8).
    public static let leaveHourly: TimeInterval = 3600, leaveDays: TimeInterval = 30 * 86400
    /// Seconds that the mailbox keeps a put (a-join-wire.md 12, point 2).
    public static let putLife: TimeInterval = 120
    /// Seconds that the id of a dropped message is kept (the validator's T5a-S10, point 3): its put can wait `putLife`
    /// in the mailbox, and its answer `putLife` more.
    public static let droppedKeep: TimeInterval = 2 * putLife
    /// Agents of `list` at most.
    public static let agentsMost = 16
    /// The PNG of a company's logo: bytes and pixels of a side at most (D87 c, f).
    public static let logoBytes = 12288, logoSide = 128

    public private(set) var link: SharedLink
    public private(set) var secrets: SharedLinkSecrets
    /// True while the link does not answer (D7).
    public private(set) var silent = false
    /// A logo's PNG that `logo` gave and the store has not kept yet.
    public private(set) var logoToKeep: (value: String, png: Data)?

    struct Pending: Sendable {
        enum Op: Sendable {
            case list, work, leave
            case read(agent: String)
            case send(agent: String)
            case logo(String)
            case other(String)
        }
        let id: String
        let op: Op
        let json: String
        var sends = 0
        var next: Date
        /// No send after this time (a request of `ask(op:fields:)`), or nil: such a request is given up then.
        var until: Date? = nil
        /// A message that waits for the final answer of the one before it (one `send` of a link at a time).
        var held = false

        var isSend: Bool { if case .send = op { true } else { false } }

        var simple: Simple? {
            switch op {
            case .list: .list
            case .work: .work
            case .leave: .leave
            default: nil
            }
        }
    }

    var pending: [Pending] = []
    var line: [SharedLinkPut] = []
    var lastPut: Date?
    var listNext: Date?
    var unansweredLists = 0
    var closedSince: Date?
    /// When news of an agent that `list` does not name asked `list` last (design 4, 3.11: the agent writes first).
    var unknownNewsList: Date?
    /// The newest `n` that a `news` named for each agent, which a `read` then fetches: one read for many news (D73 c).
    var news: [String: Int] = [:]
    var workAgain = false
    /// The messages in flight that a new generation dropped, by id, with their agent, for `droppedKeep`: a put of one
    /// that was on its way can still reach the restored hub (the validator's T5a-S9).
    var dropped: [String: (agent: String, until: Date)] = [:]
    /// The hub does not know `work` or `logo` (D6, D87 e): asked no more by this engine.
    var workUnknown = false, logoUnknown = false
    /// The answers of requests that the engine keeps for a caller of `ask` (the 4-digit step's seam).
    public private(set) var answers: [String: SharedLinkMessage] = [:]
    /// The requests of `ask(op:fields:)` that got no answer within their time, and go no more.
    public private(set) var givenUp: Set<String> = []
    let newID: @Sendable () -> String

    /// A new link for an ask that the join made (`SharedLinkJoin`): it waits, and `list` goes at `start`; nil for keys or
    /// names that are not of the contract.
    public init?(join: SharedLinkJoin, now: Date, id: UUID = UUID(),
                 newID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        guard join.valid else { return nil }
        self.secrets = SharedLinkSecrets(inv: join.inv, k: join.k, deviceKey: join.deviceKey)
        self.link = SharedLink(id: id, phase: .waiting, from: join.from, first: join.first, made: now)
        self.link.waitUntil = join.firstFind.addingTimeInterval(SharedLinkJoin.waitDays)
        self.newID = newID
    }

    /// A link as the store kept it. A message that was in flight when the app stopped goes again at the first `tick`,
    /// with its id, count, seen and text: the hub keeps the first answer of an id, so a repeat stores nothing twice.
    public init(link: SharedLink, secrets: SharedLinkSecrets,
                newID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
        self.link = link
        self.secrets = secrets
        self.newID = newID
        guard link.phase == .active else { return }
        let inFlight = link.conversations.flatMap { agent, conversation in
            conversation.outbox.filter { $0.state == .sending }.map { (agent, $0) }
        }.sorted { $0.1.count < $1.1.count }
        for (agent, sent) in inFlight {
            let held = pending.contains(where: \.isSend)
            pending.append(Pending(id: sent.id, op: .send(agent: agent), json: Self.sendJSON(
                id: sent.id, agent: agent, count: sent.count, seen: sent.seen, text: sent.text),
                next: held ? .distantFuture : .distantPast, held: held))
        }
    }

    /// The JSON of a `send`.
    static func sendJSON(id: String, agent: String, count: Int, seen: Int, text: String) -> String {
        SharedLinkJSON.object([("id", .text(id)), ("op", .text("send")), ("agent", .text(agent)), ("count", .number(count)),
                               ("seen", .number(seen)), ("text", .text(text))]).written
    }

    /// True while the link is over: nothing is read and nothing is sent.
    public var over: Bool { [.refused, .again, .ended, .failed, .left].contains(link.phase) }

    /// True while the link has a row on the member's screen: not while it leaves or after it left.
    public var shown: Bool { link.phase != .leaving && link.phase != .left }

    /// The boxes that the app reads for this link: `box_down`, while the link is not over (also while it leaves, for the
    /// answer of its `leave`).
    public var boxes: Set<String> { over ? [] : [secrets.keys.boxDown] }

    // ------------------------------------------------------------------------------------------- inputs

    /// At each start of the app and each time its wait connects (spec 6.2): `list`, and after its answer `work`. A hub
    /// that said it does not know `work` or `logo` is asked for them again only by the next start of the app (a new
    /// engine), or at a new generation of the hub.
    public mutating func start(now: Date) {
        if link.phase == .waiting || link.phase == .active { ask(.list, now: now) }
        if link.phase == .leaving { ask(.leave, now: now) }
    }

    /// What `send` did with a member's text.
    public enum SendStart: Equatable, Sendable {
        /// It waits for its answer, as the outgoing message of this id.
        case sending(String)
        /// Refused in the app, before anything went: the code of 3.6 (`not_text`, `too_long`, `unknown`).
        case refused(String)
    }

    /// A member's message to an agent of the link. It waits in the app until its answer (spec 6.2).
    public mutating func send(agent: String, text: String, now: Date) -> SendStart {
        guard link.phase == .active, link.agents.contains(where: { $0.agent == agent }) else { return .refused("unknown") }
        if let problem = SharedLinkWire.textProblem(text) { return .refused(problem) }
        let id = newID(), count = link.count + 1
        let seen = link.conversations[agent]?.seen ?? 0
        let json = Self.sendJSON(id: id, agent: agent, count: count, seen: seen, text: text)
        guard SharedLinkWire.sealedSize(json) <= SharedLinkWire.sealedMost else { return .refused("too_long") }
        link.count = count
        var copy = conversation(agent)
        copy.outbox.append(SharedOutgoing(id: id, count: count, seen: seen, text: text, state: .sending))
        link.conversations[agent] = copy
        let first = Pending(id: id, op: .send(agent: agent), json: json, next: now)
        if pending.contains(where: \.isSend) {
            // one message of a link at a time: a later one goes when the one before has its final answer, else the hub
            // can store the later count first and refuse the earlier one with `order`
            pending.append(Pending(id: id, op: .send(agent: agent), json: json, next: .distantFuture, held: true))
        } else {
            request(first, now: now)
        }
        return .sending(id)
    }

    /// The chat drew the conversation up to its newest message: the next `send`'s `seen`.
    public mutating func drew(agent: String) {
        guard var conversation = link.conversations[agent] else { return }
        conversation.seen = conversation.newest
        link.conversations[agent] = conversation
    }

    /// The member takes a message that did not go out of the chat (its text goes back to the composer, or away).
    public mutating func drop(agent: String, message id: String) {
        link.conversations[agent]?.outbox.removeAll { $0.id == id && $0.state != .sending }
    }

    /// **The bin on "This Mac"** (spec 3.6, `leave`; B9 10.21, point 2): it ends this device only. The link shows no
    /// row from now on; its keys and its pending `leave` stay, and the `leave` goes again at the pace of a request with
    /// no answer, until the hub answers it or says `ended`; then the store takes the link away whole. Each other request
    /// and each message in flight stop now. The person's Leave of the whole company (point 1, the join's own op, with its
    /// own wait of 120 seconds) is not built: it is another op, which `ask(op:fields:now:)` can carry.
    public mutating func leave(now: Date) {
        guard [.active, .waiting].contains(link.phase) else { return }
        link.phase = .leaving
        link.leaveAsked = now
        let leaves = Set(pending.filter { $0.simple == .leave }.map(\.id))
        pending.removeAll { $0.simple != .leave }
        line.removeAll { !leaves.contains($0.what) }
        notSent(code: "unknown")
        news = [:]
        listNext = nil
        ask(.leave, now: now)
    }

    /// **A request of an op that the engine itself does not know**, for a later piece (the 4-digit step of a person's own
    /// Connect, whose ops come with Chat and files' Channels piece 1): `{"id","op",…fields}`, sent and repeated as each
    /// request; its answer is kept in `answers` under the id that this gives. nil while the link is not active.
    public mutating func ask(op: String, fields: [(String, SharedLinkJSON)], now: Date) -> String? {
        guard link.phase == .active, !["list", "read", "send", "work", "leave", "logo"].contains(op) else { return nil }
        let id = newID()
        let json = SharedLinkJSON.object([("id", .text(id)), ("op", .text(op))] + fields).written
        guard SharedLinkWire.sealedSize(json) <= SharedLinkWire.sealedMost else { return nil }
        request(Pending(id: id, op: .other(op), json: json, next: now, until: now.addingTimeInterval(Self.askWithin)), now: now)
        return id
    }

    /// The mailbox said `closed` for this link's box since `since`, or nil when it holds the box again. A box that comes
    /// back is a wait that connects: `list` and `work` again (spec 6.2).
    public mutating func closed(since: Date?, now: Date) {
        let back = closedSince != nil && since == nil
        closedSince = since
        if back { start(now: now) }
        settleSilence(now: now)
    }

    /// The time passes: the requests that got no answer go again, a Leave with no answer ends, and D7 is read.
    public mutating func tick(now: Date) {
        if link.phase == .waiting, let until = link.waitUntil, until <= now {
            end(.failed)
            return
        }
        if link.phase == .leaving, let asked = link.leaveAsked, now.timeIntervalSince(asked) >= Self.leaveDays {
            end(.left)
            return
        }
        dropped = dropped.filter { $0.value.until > now }
        let ending = Set(pending.filter { $0.until.map { $0 <= now } ?? false }.map(\.id))
        if !ending.isEmpty {        // given up: its request goes no more, also a copy that waits in the line
            givenUp.formUnion(ending)
            pending.removeAll { ending.contains($0.id) }
            line.removeAll { ending.contains($0.what) }
        }
        if link.phase == .waiting, let next = listNext, next <= now, !pending.contains(where: { $0.simple == .list }) {
            listNext = nil
            ask(.list, now: now)
        }
        for index in pending.indices where pending[index].next <= now && !pending[index].held {
            if pending[index].simple == .list { unansweredLists += 1 }      // its wait passed with no answer
            repeatRequest(at: index, now: now)
        }
        settleSilence(now: now)
    }

    /// The next time that `tick` has work, for the store's timer.
    public var nextDue: Date? {
        var times = pending.filter { !$0.held }.map(\.next)
        if link.phase == .waiting, let next = listNext { times.append(next) }
        if link.phase == .waiting, let until = link.waitUntil { times.append(until) }
        if link.phase == .leaving, let asked = link.leaveAsked { times.append(asked.addingTimeInterval(Self.leaveDays)) }
        if !line.isEmpty, let last = lastPut { times.append(last.addingTimeInterval(Self.putGap)) }
        return times.min()
    }

    /// The next put of this link, at most one each `putGap` seconds (D73 c).
    public mutating func takePut(now: Date) -> SharedLinkPut? {
        guard !line.isEmpty, lastPut.map({ now.timeIntervalSince($0) >= Self.putGap }) ?? true else { return nil }
        lastPut = now
        return line.removeFirst()
    }

    /// One message of the link's `box_down`: `k_down` first, then `k_end` (spec 3.5).
    public mutating func received(_ data: Data, now: Date) {
        let keys = secrets.keys
        if let message = SharedLinkWire.open(keys.down, data) {
            answered(message, now: now)
        } else if let message = SharedLinkWire.open(keys.end, data) {
            // the three ends of a-join-wire.md 5: an ask that ended before its join is a code that does not work now
            switch message.text("state") {
            case "refused" where link.phase == .leaving, "again" where link.phase == .leaving:
                end(.left)          // a refused ask owes no leave (a-join-wire.md v18, 10b point 8)
            case "refused" where link.phase == .waiting: end(.refused)
            case "again" where link.phase == .waiting: end(.again)
            case "ended" where link.phase == .leaving: end(.left)       // the hub ended it: the pending leave ends too
            case "ended" where !over: end(link.phase == .active ? .ended : .failed)
            default: break
            }
        }
    }

    /// The store kept the logo's PNG of `value`.
    public mutating func keptLogo(_ value: String?) {
        link.logo = value
        logoToKeep = nil
    }

    // ------------------------------------------------------------------------------------------- requests (3.5, 3.6)

    enum Simple: Sendable { case list, work, leave }

    mutating func ask(_ simple: Simple, now: Date) {
        let op: Pending.Op, name: String
        switch simple {
        case .list: (op, name) = (.list, "list")
        case .work: (op, name) = (.work, "work")
        case .leave: (op, name) = (.leave, "leave")
        }
        if pending.contains(where: { $0.simple == simple }) { return }
        let id = newID()
        request(Pending(id: id, op: op, json: SharedLinkJSON.object([("id", .text(id)), ("op", .text(name))]).written,
                        next: now), now: now)
    }

    mutating func read(agent: String, now: Date) {
        guard !pending.contains(where: { if case .read(let a) = $0.op { a == agent } else { false } }) else { return }
        let id = newID(), after = link.conversations[agent]?.readFrom ?? 0
        let json = SharedLinkJSON.object([("id", .text(id)), ("op", .text("read")), ("agent", .text(agent)),
                                          ("after", .number(after))]).written
        request(Pending(id: id, op: .read(agent: agent), json: json, next: now), now: now)
    }

    mutating func askLogo(_ value: String, now: Date) {
        guard !logoUnknown, !pending.contains(where: { if case .logo = $0.op { true } else { false } }) else { return }
        let id = newID()
        let json = SharedLinkJSON.object([("id", .text(id)), ("op", .text("logo")), ("logo", .text(value))]).written
        request(Pending(id: id, op: .logo(value), json: json, next: now), now: now)
    }

    mutating func request(_ new: Pending, now: Date) {
        pending.append(new)
        repeatRequest(at: pending.count - 1, now: now)
    }

    /// A request goes (again) with its id and its JSON, sealed with a new nonce, so that the hub, which drops a copy of
    /// the same bytes, opens it and gives its first answer again (spec 3.5; `send`'s repeat).
    mutating func repeatRequest(at index: Int, now: Date) {
        let keys = secrets.keys
        enqueue(box: keys.boxUp, key: keys.up, json: pending[index].json, what: pending[index].id)
        // while the device joins, `list` goes each 5 seconds (spec 3.4, step 4); else the waits of a repeat
        let joining = link.phase == .waiting && pending[index].simple == .list
        // a pending leave after its first hour goes once an hour
        let hourly = link.phase == .leaving && link.leaveAsked.map { now.timeIntervalSince($0) >= Self.leaveHourly } ?? false
        pending[index].next = now.addingTimeInterval(joining ? Self.askEvery : hourly ? Self.leaveHourly
                                                     : Self.waits[min(pending[index].sends, Self.waits.count - 1)])
        pending[index].sends += 1
    }

    mutating func enqueue(box: String, key: Data, json: String, what: String) {
        guard let data = try? SharedLinkWire.seal(key, json) else { return }
        line.removeAll { $0.what == what }
        line.append(SharedLinkPut(box: box, data: data, what: what))
    }

    // ------------------------------------------------------------------------------------------- answers

    mutating func answered(_ message: SharedLinkMessage, now: Date) {
        if let event = message.text("ev") {
            heard(event, message, now: now)
            return
        }
        guard let id = message.text("id") else { return }
        guard let index = pending.firstIndex(where: { $0.id == id }) else {
            // a message that a new generation dropped while its put was on its way: the restored hub stored it, so it
            // leaves the outbox and `read` brings its row; any other answer leaves its "Not sent."
            if let drop = dropped.removeValue(forKey: id), drop.until > now, message.flag("ok") == true {
                sendAnswer(agent: drop.agent, id: id, message, now: now)
            }
            return
        }
        let request = pending.remove(at: index)
        line.removeAll { $0.what == id }        // a copy that a repeat queued goes no more
        silent = false
        unansweredLists = 0
        switch request.op {
        case .list: listed(message, now: now)
        case .read(let agent): readAnswer(agent: agent, message, now: now)
        case .send(let agent):
            sendAnswer(agent: agent, id: id, message, now: now)
            releaseNextSend(now: now)
        case .work: workAnswer(message, now: now)
        case .leave: if message.text("state") == "ended" { end(.left) }
        case .logo(let value): logoAnswer(value, message)
        case .other: answers[id] = message
        }
    }

    mutating func heard(_ event: String, _ message: SharedLinkMessage, now: Date) {
        guard link.phase == .active, let agent = message.text("agent") else { return }
        guard link.agents.contains(where: { $0.agent == agent }) else {
            // news of an agent that `list` does not name yet (the agent writes first, design 4, 3.11): `list` again, once
            // a minute at most
            if event == "news", SharedLinkNames.agentOK(agent),
               unknownNewsList.map({ now.timeIntervalSince($0) >= Self.unknownNewsEvery }) ?? true {
                unknownNewsList = now
                ask(.list, now: now)
            }
            return
        }
        silent = false
        if event == "news", let n = message.whole("n") {
            if n > (link.conversations[agent]?.readFrom ?? 0) {
                news[agent] = max(news[agent] ?? 0, n)
                read(agent: agent, now: now)
            }
            if pending.contains(where: { $0.simple == .work }) {
                workAgain = true
            } else if !workUnknown {
                ask(.work, now: now)
            }
        } else if event == "replying" {
            link.conversations[agent]?.replying = true
        }
    }

    mutating func listed(_ message: SharedLinkMessage, now: Date) {
        switch message.text("state") {
        case "offered" where link.phase == .waiting, "waiting" where link.phase == .waiting:
            listNext = now.addingTimeInterval(Self.askEvery)
        case "active" where [.waiting, .active].contains(link.phase):
            link.phase = .active
            listNext = nil
            active(message, now: now)
        default:
            break
        }
    }

    mutating func active(_ message: SharedLinkMessage, now: Date) {
        if let db = message.text("db"), !db.isEmpty, db.unicodeScalars.count <= 64 {
            if link.db != nil, link.db != db {      // a new generation: the copies go, and each is read again from 0
                notSent(code: "unknown")
                // each read and each message in flight goes no more; a put of a message that was on its way can still
                // be stored, and its `ok` is taken for `droppedKeep`
                let gone = Set(pending.filter { request in
                    if case .read = request.op { return true }
                    return request.isSend
                }.map(\.id))
                for request in pending where gone.contains(request.id) && !request.held {
                    if case .send(let agent) = request.op { dropped[request.id] = (agent, now.addingTimeInterval(Self.droppedKeep)) }
                }
                pending.removeAll { gone.contains($0.id) }
                line.removeAll { gone.contains($0.what) }
                // each message that did not go stays, with its line; the rows of the old generation go
                link.conversations = link.conversations.compactMapValues { copy in
                    copy.outbox.isEmpty ? nil : SharedConversation(id: copy.id, outbox: copy.outbox)
                }
                link.jobs = nil
                news = [:]
                workUnknown = false
                logoUnknown = false
            }
            link.db = db
        }
        var agents: [SharedLinkAgent] = []
        for entry in message.objects("agents") ?? [] where agents.count < Self.agentsMost {
            guard let agent = entry.text("agent"), SharedLinkNames.agentOK(agent),
                  !agents.contains(where: { $0.agent == agent }),
                  let name = entry.text("name"), SharedLinkNames.ok(name),
                  let role = entry.text("role"), SharedLinkNames.roleOK(role),
                  let newest = entry.whole("newest") else { continue }
            agents.append(SharedLinkAgent(agent: agent, words: SharedAgentName(name: name, role: role), newest: newest,
                                          ai: SharedAgentAI.of(entry)))
        }
        link.agents = agents
        // an agent that is not listed now (removed, or renamed: D3) loses its copy
        for agent in link.conversations.keys where !agents.contains(where: { $0.agent == agent }) {
            link.conversations[agent] = nil
            news[agent] = nil
        }
        if let count = message.whole("count"), count > link.count { link.count = count }
        link.fleet = SharedLinkWire.fleetID(message.text("fleet"))       // absent while the fleet holds no licence
        company(message.object("company"), now: now)
        for agent in agents where agent.newest > (link.conversations[agent.agent]?.readFrom ?? 0) {
            news[agent.agent] = max(news[agent.agent] ?? 0, agent.newest)
            read(agent: agent.agent, now: now)
        }
        if !workUnknown { ask(.work, now: now) }
    }

    mutating func company(_ company: SharedLinkMessage?, now: Date) {
        link.company = SharedLinkCompany.read(company)
        if let logo = link.company?.logo, logo != link.logo { askLogo(logo, now: now) }
    }

    mutating func readAnswer(agent: String, _ message: SharedLinkMessage, now: Date) {
        guard message.flag("ok") == true, link.agents.contains(where: { $0.agent == agent }) else {
            news[agent] = nil
            return
        }
        var copy = conversation(agent)
        let before = copy.readFrom
        for entry in message.objects("messages") ?? [] {
            guard let n = entry.whole("n"), n > copy.readFrom else { continue }
            copy.served = n         // the hub served it: the next read goes on after it, kept or not
            guard let who = entry.text("who").flatMap({ SharedMessage.Who(rawValue: $0) }),
                  let text = entry.text("text"), let at = entry.whole("at") else { continue }
            copy.messages.append(SharedMessage(n: n, who: who, text: text, at: at))
        }
        if copy.messages.count > SharedConversation.kept { copy.messages.removeFirst(copy.messages.count - SharedConversation.kept) }
        copy.replying = message.flag("replying") ?? false
        link.conversations[agent] = copy
        // a page that serves no row past the last one ends the chase, whatever `more` or a news said: else the app reads
        // for ever (a row already in the copy, a `more` page with no row, a `list` newest above what `read` serves)
        if copy.readFrom > before, message.flag("more") == true || (news[agent] ?? 0) > copy.readFrom {
            read(agent: agent, now: now)
        } else {
            news[agent] = nil
        }
    }

    mutating func sendAnswer(agent: String, id: String, _ message: SharedLinkMessage, now: Date) {
        guard var copy = link.conversations[agent], let index = copy.outbox.firstIndex(where: { $0.id == id }) else { return }
        if message.flag("ok") == true, let n = message.whole("n") {
            copy.outbox.remove(at: index)
            link.conversations[agent] = copy
            if n > copy.readFrom {
                news[agent] = max(news[agent] ?? 0, n)
                read(agent: agent, now: now)
            }
            return
        }
        let code = message.text("code") ?? "unknown"
        switch code {
        case "slow":            // not final: the same request again after 60 seconds, with no line
            let sent = copy.outbox[index]
            let json = SharedLinkJSON.object([("id", .text(id)), ("op", .text("send")), ("agent", .text(agent)),
                                              ("count", .number(sent.count)), ("seen", .number(sent.seen)),
                                              ("text", .text(sent.text))]).written
            pending.append(Pending(id: id, op: .send(agent: agent), json: json, sends: Self.waits.count - 1,
                                   next: now.addingTimeInterval(Self.slowWait)))
        case "newer":           // the agent wrote first: read once, and the text goes back to the composer
            copy.outbox[index].state = .newer
            link.conversations[agent] = copy
            read(agent: agent, now: now)
        default:
            copy.outbox[index].state = .refused(code)
            link.conversations[agent] = copy
            if code == "order" { ask(.list, now: now) }     // `list` gives the hub's count, and the next send goes above it
        }
    }

    /// The next message of the link goes, once the one before it has its final answer (`slow` is none).
    mutating func releaseNextSend(now: Date) {
        guard !pending.contains(where: { $0.isSend && !$0.held }),
              let index = pending.firstIndex(where: { $0.isSend && $0.held }) else { return }
        pending[index].held = false
        repeatRequest(at: index, now: now)
    }

    mutating func workAnswer(_ message: SharedLinkMessage, now: Date) {
        if message.flag("ok") != true {         // D6: an older hub does not know `work`: no list, and no fault
            if message.text("code") == "unknown" { workUnknown = true }
            return
        }
        var jobs: [SharedJob] = []
        for entry in message.objects("jobs") ?? [] {
            guard let n = entry.whole("n"), let agent = entry.text("agent"), SharedLinkNames.agentOK(agent),
                  let title = entry.text("title"),
                  let state = entry.text("state").flatMap({ SharedJob.State(rawValue: $0) }), let at = entry.whole("at") else { continue }
            jobs.append(SharedJob(n: n, agent: agent, title: title, state: state,
                                  line: state == .working ? nil : entry.text("line"), at: at))
        }
        link.jobs = jobs
        if workAgain {          // news came while it was asked: one more `work` for all of them
            workAgain = false
            ask(.work, now: now)
        }
    }

    mutating func logoAnswer(_ value: String, _ message: SharedLinkMessage) {
        if message.flag("ok") == true, let text = message.text("png"), let png = Self.logoPNG(text) {
            logoToKeep = (value, png)
        } else if message.text("code") == "unknown" {
            logoUnknown = true
        }
        // `changed`: the next `list` gives the new value, and its logo is asked then
    }

    /// The PNG of a logo's answer, or nil: strict standard base64, at most `logoBytes`, a PNG's signature and a header
    /// whose sides are 1 to `logoSide` pixels (D87 f). The system decodes it only when a view draws it.
    public static func logoPNG(_ text: String) -> Data? {
        guard text.utf8.count <= (logoBytes + 2) / 3 * 4, let png = SharedLinkWire.unbase64(text), png.count <= logoBytes,
              png.count > 24, png.prefix(8) == Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
              png[png.startIndex + 12 ..< png.startIndex + 16] == Data("IHDR".utf8) else { return nil }
        func side(_ at: Int) -> Int { png[png.startIndex + at ..< png.startIndex + at + 4].reduce(0) { $0 << 8 | Int($1) } }
        let width = side(16), height = side(20)
        return (1...logoSide).contains(width) && (1...logoSide).contains(height) ? png : nil
    }

    // ------------------------------------------------------------------------------------------- the ends

    mutating func end(_ phase: SharedLinkPhase) {
        link.phase = phase
        pending = []
        line = []
        news = [:]
        silent = false
        listNext = nil
        notSent(code: "unknown")
        for agent in link.conversations.keys { link.conversations[agent]?.replying = false }
    }

    /// Each message in flight did not go: it keeps its text, with the line of its code under it ("Not sent."), so that
    /// a member's text is never lost without a word.
    mutating func notSent(code: String) {
        for agent in link.conversations.keys {
            guard let outbox = link.conversations[agent]?.outbox else { continue }
            link.conversations[agent]?.outbox = outbox.map { sent in
                var sent = sent
                if sent.state == .sending { sent.state = .refused(code) }
                return sent
            }
        }
    }

    /// D7: an active link does not answer after six `list` in a row with no answer, or after `closed` for its box for
    /// three minutes; the first answer takes it away.
    mutating func settleSilence(now: Date) {
        guard link.phase == .active else { return }
        if unansweredLists >= Self.silentLists { silent = true }
        if let since = closedSince, now.timeIntervalSince(since) >= Self.silentClosed { silent = true }
    }

    mutating func conversation(_ agent: String) -> SharedConversation {
        if let copy = link.conversations[agent] { return copy }
        let copy = SharedConversation(id: UUID())
        link.conversations[agent] = copy
        return copy
    }
}

// ----------------------------------------------------------------------------------------------- the kept files' forms

/// An element of a kept list that this version cannot read (a later version's form): left out, and the rest stays.
struct LossyElement<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

extension SharedLink {
    enum CodingKeys: String, CodingKey {
        case id, phase, from, first, db, fleet, agents, count, company, logo, jobs, conversations, made, leaveAsked, waitUntil
    }

    /// **A kept link of this version or of another one** (`link.json`): a key that a later version adds is passed; a
    /// key that is not there takes its default; a phase that this version does not know (a later one's, such as
    /// `checking`), or no phase, reads as `unknown`: the store keeps such a link and does not run it; and an element of a
    /// list that it cannot read is left out. So no kept link is lost, or read as "No longer shared", for its form; only
    /// its id must be there.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func soft<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? { (try? c.decodeIfPresent(type, forKey: key)) ?? nil }
        id = try c.decode(UUID.self, forKey: .id)
        phase = soft(String.self, .phase).flatMap { SharedLinkPhase(rawValue: $0) } ?? .unknown
        from = soft(String.self, .from)
        first = soft(SharedAgentName.self, .first)
        db = soft(String.self, .db)
        fleet = soft(String.self, .fleet)
        agents = soft([LossyElement<SharedLinkAgent>].self, .agents)?.compactMap(\.value) ?? []
        count = soft(Int.self, .count) ?? 0
        company = soft(SharedLinkCompany.self, .company)
        logo = soft(String.self, .logo)
        jobs = soft([LossyElement<SharedJob>].self, .jobs)?.compactMap(\.value)
        conversations = soft([String: SharedConversation].self, .conversations) ?? [:]
        made = soft(Date.self, .made) ?? .distantPast
        leaveAsked = soft(Date.self, .leaveAsked)
        waitUntil = soft(Date.self, .waitUntil)
    }
}

extension SharedConversation {
    enum CodingKeys: String, CodingKey { case id, messages, outbox, seen, replying, served }

    /// A kept conversation of this version or of another one (`c-<id>.json`), read as `SharedLink` reads its link: a
    /// message that this version cannot read is left out, and a message of the member keeps its text.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func soft<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? { (try? c.decodeIfPresent(type, forKey: key)) ?? nil }
        id = try c.decode(UUID.self, forKey: .id)
        messages = soft([LossyElement<SharedMessage>].self, .messages)?.compactMap(\.value) ?? []
        outbox = soft([LossyElement<SharedOutgoing>].self, .outbox)?.compactMap(\.value) ?? []
        seen = soft(Int.self, .seen) ?? 0
        replying = soft(Bool.self, .replying) ?? false
        served = soft(Int.self, .served) ?? 0
    }
}

extension SharedOutgoing {
    enum CodingKeys: String, CodingKey { case id, count, seen, text, state }

    /// A member's message as it was kept: a state that this version does not know reads as a refusal with the line
    /// "Not sent.", so the text stays in the chat.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        count = try c.decode(Int.self, forKey: .count)
        seen = (try? c.decodeIfPresent(Int.self, forKey: .seen)) ?? nil ?? 0
        text = try c.decode(String.self, forKey: .text)
        state = (try? c.decodeIfPresent(State.self, forKey: .state)) ?? nil ?? .refused("unknown")
    }
}
