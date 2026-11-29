import Foundation
import Observation
import Synchronization

/// **The member's links: the store and its client** (Founderizer for Teams, design 4, piece 5a; agent-sharing-spec.md
/// 6.2). A person of a company's People list joins with the code that the owner gave (Teams' join, a-join-wire.md, a
/// later piece, which hands its ask here with `adopt`), and then talks to the agents of their list in their own app.
///
/// **Apart from `FleetStore.hub`**: the app holds one hub, and a member needs no fleet of their own. This store holds
/// the links and the copies of their conversations, and one client of the mailbox for all of them, while the app runs.
///
/// **Dormant alone**: with no ask adopted it holds no link, makes no call, and draws nothing (`links` is empty), and its
/// client sleeps until an ask comes.
///
/// **What the other fleet can make this app do: draw text in one chat, and nothing else** (spec 6.2). Each sentence in
/// the app's own voice is the app's own (`SharedLinkWords`); the other fleet gives names and codes. No file path, key of
/// a store, notification or draft is made from a text of the other side: each link and each conversation has an id of
/// the app's own. Each link's key is a `FleetKeychainItem`.
public final class SharedLinks: Observable, @unchecked Sendable {
    /// Posted on `NotificationCenter.default` after a change of a link.
    public static let changed = Notification.Name("SharedLinksChanged")

    /// The bytes of one kept file at most (`KeptFile`): a conversation of 2,000 messages of up to 4,000 characters.
    static let fileMost = 64 * 1024 * 1024
    /// Wait calls in flight at most: one for all boxes, and one beside it for boxes that a held call does not name (a new
    /// ask), never two on one box (the coordinator's D73 c).
    static let callsMost = 2
    /// A wait that ends sooner than this with no message is held a little before the next one (the hub's FAST_END and
    /// FAST_PAUSE): else a mailbox that answers at once, as in a deploy, makes each device call twice a second.
    static let fastEnd: TimeInterval = 1, fastPause: TimeInterval = 5
    /// A good wait this long after the last one is a wait that connects again (the app slept): `list` again.
    static let connectedGap: TimeInterval = 60
    /// Seconds between two reads of a key that the keychain could not give at the start (a locked keychain).
    static let unreadRetry: TimeInterval = 60

    let folder: URL
    let keyring: SharedLinkKeyring
    let mailbox: SharedLinkMailbox
    private let registrar = ObservationRegistrar()
    /// The writes and removals of the links' files, in their order, off the caller's thread.
    let writer = DispatchQueue(label: "com.founderizer.shared-links.files")

    struct Call {
        let boxes: Set<String>
        let at: Date
    }

    struct State {
        var engines: [UUID: SharedLinkEngine] = [:]
        /// Links whose key cannot be read now (a locked keychain): kept, shown, and not run until a read works.
        var unread: [UUID: SharedLink] = [:]
        var unreadTried: Date?
        var boxes = SharedLinkBoxes()
        /// No call to the mailbox before this time (a 429, or a 503 with a Retry-After).
        var hold: Date?
        /// No new wait before this time (after a fast wait with no message).
        var waitHold: Date?
        /// The wait calls in flight.
        var calls: [UUID: Call] = [:]
        /// The end of the last wait that the mailbox answered, and whether a wait failed or a hold came since.
        var lastGoodWait: Date?
        var failedSinceGood = false
        /// Waits in a row that failed: the next one waits 5, 10, 20, 40 and then 60 seconds, as the hub's DOWN_PAUSES.
        var failures = 0
        /// The last kept form of each link (with no conversation), so that a change writes only its own files.
        var written: [UUID: SharedLink] = [:]
        var writtenSecrets: [UUID: SharedLinkSecrets] = [:]
        /// Links that were taken away: no write of theirs goes after their removal.
        var removed: Set<UUID> = []
        var loaded = false
    }

    let state = Mutex(State())

    struct Napper {
        var waiting: (id: UUID, resume: CheckedContinuation<Void, Never>)?
        var woken = false
    }

    let napper = Mutex(Napper())

    /// `folder`: the app's own folder of the links (`Application Support/Founderizer/shared-links`), or a test's.
    public init(folder: URL? = nil, keyring: SharedLinkKeyring = SharedLinkKeychain(), mailbox: SharedLinkMailbox = SharedLinkMailbox()) {
        self.folder = folder ?? AppFolders.support.appendingPathComponent("Founderizer").appendingPathComponent("shared-links")
        self.keyring = keyring
        self.mailbox = mailbox
    }

    // ------------------------------------------------------------------------------------------- what the views read

    /// Each link that has a row, the oldest first: not one that leaves or left (B9 10.21, point 2: after the Leave, no
    /// row stays), and not one of a later version's phase (a-join-wire.md v19, 10b: the app shows nothing for it; it
    /// stays on disk as it is). Empty while no ask was adopted: nothing new shows.
    public var links: [SharedLink] {
        registrar.access(self, keyPath: \.links)
        load()
        return state.withLock { s in
            (s.engines.values.filter(\.shown).map(\.link) + s.unread.values.filter { $0.phase != .unknown })
                .sorted { $0.made < $1.made }
        }
    }

    /// True while a link exists: the window then draws the member's sidebar also with no fleet (spec 6.2).
    public var hasLinks: Bool { !links.isEmpty }

    /// True while the link does not answer (D7), and while its key cannot be read now; false for a link of a later
    /// version's phase, which has no row.
    public func silent(_ id: UUID) -> Bool {
        state.withLock { $0.engines[id]?.silent ?? ($0.unread[id].map { $0.phase != .unknown } ?? false) }
    }

    /// The PNG of the company's logo of the link, as the app keeps it, or nil (D87 d): the view decodes it.
    public func logo(_ id: UUID) -> Data? {
        guard state.withLock({ $0.engines[id]?.link.logo }) != nil else { return nil }
        return KeptFile.bytes(of: linkFolder(id).appendingPathComponent("logo.png"), atMost: SharedLinkEngine.logoBytes)
    }

    // ------------------------------------------------------------------------------------------- what the member does

    /// **The seam of the join**: the join's client half (a later piece, after Chat and files' a1 and a2) hands the ask
    /// that it made, and the store keeps it and asks `list` until the owner lets the device in. nil for keys or names
    /// that are not of the contract, and when the keychain does not keep the key (a link whose key is only in memory
    /// would read "No longer shared" at the next start while the hub holds it). The same keys again give the same link.
    @discardableResult
    public func adopt(_ join: SharedLinkJoin, now: Date = Date()) -> UUID? {
        load()
        guard var engine = SharedLinkEngine(join: join, now: now) else { return nil }
        let box = engine.secrets.keys.boxDown
        let id = engine.link.id
        do {
            try keyring.keep(engine.secrets, id)
        } catch {
            return nil
        }
        engine.start(now: now)
        var taken: UUID?
        changing { s in
            if let found = s.engines.first(where: { !$0.value.over && $0.value.secrets.keys.boxDown == box })?.key {
                taken = found          // a second adopt of the same keys at the same time: the first one stands
                return
            }
            s.engines[id] = engine
            s.writtenSecrets[id] = engine.secrets
        }
        if let taken {
            keyring.remove(id)
            return taken
        }
        wakeUp()
        return id
    }

    /// A member's message: it waits in the app until its answer.
    @discardableResult
    public func send(_ id: UUID, agent: String, text: String, now: Date = Date()) -> SharedLinkEngine.SendStart {
        var result = SharedLinkEngine.SendStart.refused("unknown")
        changing { s in result = s.engines[id]?.send(agent: agent, text: text, now: now) ?? .refused("unknown") }
        wakeUp()
        return result
    }

    /// The chat drew the conversation up to its newest message.
    public func drew(_ id: UUID, agent: String) { changing { $0.engines[id]?.drew(agent: agent) } }

    /// A message that did not go leaves the chat.
    public func drop(_ id: UUID, agent: String, message: String) {
        changing { $0.engines[id]?.drop(agent: agent, message: message) }
    }

    /// The bin on "This Mac": the link shows no row, and its `leave` goes until the hub answers it.
    public func leave(_ id: UUID, now: Date = Date()) {
        changing { $0.engines[id]?.leave(now: now) }
        wakeUp()
    }

    /// **Remove**, on the row of a share that is over (spec 7.2): the link, its copies and its key go from this Mac.
    public func remove(_ id: UUID) {
        changing { s in
            s.engines[id] = nil
            s.unread[id] = nil
            s.written[id] = nil
            s.writtenSecrets[id] = nil
            s.removed.insert(id)
        }
        keyring.remove(id)
        let folder = linkFolder(id)
        writer.async { try? FileManager.default.removeItem(at: folder) }
    }

    /// The answer of a request that `ask` sent, once it came (the 4-digit step's seam).
    public func answer(_ id: UUID, request: String) -> SharedLinkMessage? {
        state.withLock { $0.engines[id]?.answers[request] }
    }

    /// A request of an op that the engine does not know itself (`SharedLinkEngine.ask(op:fields:now:)`).
    public func ask(_ id: UUID, op: String, fields: [(String, SharedLinkJSON)], now: Date = Date()) -> String? {
        var request: String?
        changing { s in request = s.engines[id]?.ask(op: op, fields: fields, now: now) }
        wakeUp()
        return request
    }

    // ------------------------------------------------------------------------------------------- the client

    /// **The one client of the mailbox while the app runs**: at each pass the requests that wait go again, at most one
    /// put each second for one link, and one wait call holds all boxes (a second one only for a box that the held call
    /// does not name). Between two passes it sleeps until the next time that a link has work, and with no link until an
    /// ask comes: it calls nobody then.
    public func run() async {
        load()
        while !Task.isCancelled {
            let now = Date()
            step(now: now)
            await nap(nextPass(after: now))
        }
    }

    /// Seconds to the next pass: the soonest due time of a link, a hold, a closed box's next try or a key's next read,
    /// at least a quarter of a second and at most 5 seconds while a link exists; an hour with no link (an ask wakes it).
    func nextPass(after now: Date) -> TimeInterval {
        state.withLock { s in
            // only links with work count: an ended link, or one of an unknown phase, wakes nobody
            let working = s.engines.values.filter { !$0.boxes.isEmpty }
            let retrying = s.unread.values.contains { $0.phase != .unknown }
            guard !working.isEmpty || retrying else { return 3600 }
            let wanted = working.reduce(into: Set<String>()) { $0.formUnion($1.boxes) }
            var times = working.compactMap(\.nextDue)
            times += [s.hold, s.waitHold, s.boxes.nextTry(wanted)].compactMap { $0 }
            if retrying { times.append((s.unreadTried ?? now).addingTimeInterval(Self.unreadRetry)) }
            let soonest = times.min().map { $0.timeIntervalSince(now) } ?? 5
            return min(max(soonest, 0.25), 5)
        }
    }

    /// Sleeps `seconds`, or less when a call ends or the member does something (`wakeUp`).
    func nap(_ seconds: TimeInterval) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                let now = napper.withLock { n -> Bool in
                    if n.woken || Task.isCancelled {
                        n.woken = false
                        return true
                    }
                    n.waiting = (id, resume)
                    return false
                }
                if now {
                    resume.resume()
                    return
                }
                // the sleep always ends, so the wait always ends
                Task {
                    try? await Task.sleep(for: .seconds(seconds))
                    self.endNap(id)
                }
            }
        } onCancel: {
            endNap(id)          // the client's task ends: its nap ends now
        }
    }

    /// Ends the nap `id` (its time is up), or with nil the nap that waits now, or the next one.
    func endNap(_ id: UUID?) {
        let resume = napper.withLock { n -> CheckedContinuation<Void, Never>? in
            guard let waiting = n.waiting, id == nil || waiting.id == id else {
                if id == nil { n.woken = true }
                return nil
            }
            n.waiting = nil
            return waiting.resume
        }
        resume?.resume()
    }

    func wakeUp() { endNap(nil) }

    /// One pass of the client: the time passes, the puts that are due go, and a wait starts for the boxes that no call
    /// in flight names. Each call runs in a task of its own and hands its answer back here.
    func step(now: Date) {
        tick(now: now)
        for (id, put) in duePuts(now: now) {
            Task { [mailbox] in
                do {
                    _ = try await mailbox.put(box: put.box, data: put.data)
                } catch {
                    self.putFailed(error, link: id, now: Date())
                }
            }
        }
        guard let started = startWait(now: now) else { return }
        let (call, boxes) = started
        Task { [mailbox] in
            do {
                let answer = try await mailbox.wait(boxes: boxes)
                self.took(answer, call: call, now: Date())
            } catch {
                self.waitFailed(error, call: call, now: Date())
            }
            self.wakeUp()
        }
    }

    /// The time passes for each link; a key that could not be read is read again each minute.
    func tick(now: Date) {
        readUnread(now: now)
        changing { s in
            for id in s.engines.keys {
                let since = s.engines[id]!.boxes.first.flatMap { s.boxes.closedSince($0) }
                s.engines[id]!.closed(since: since, now: now)
                s.engines[id]!.tick(now: now)
            }
        }
    }

    /// The links whose key the keychain could not give at the start: once a minute their key is read again, and a link
    /// whose key comes runs from then on.
    func readUnread(now: Date) {
        let due = state.withLock { s -> [UUID: SharedLink] in
            guard s.unread.values.contains(where: { $0.phase != .unknown }),
                  (s.unreadTried.map { now.timeIntervalSince($0) >= Self.unreadRetry } ?? true) else { return [:] }
            s.unreadTried = now
            return s.unread.filter { $0.value.phase != .unknown }
        }
        guard !due.isEmpty else { return }
        var engines: [UUID: SharedLinkEngine] = [:]
        for (id, link) in due {
            if let engine = engine(for: link, read: keyring.read(id), now: now) { engines[id] = engine }
        }
        guard !engines.isEmpty else { return }
        changing { s in
            for (id, engine) in engines where s.unread[id] != nil {
                s.unread[id] = nil
                s.engines[id] = engine
                if !engine.over { s.writtenSecrets[id] = engine.secrets }
            }
        }
        wakeUp()
    }

    /// The puts that are due now, one for each link at most; none while the mailbox holds every call.
    func duePuts(now: Date) -> [(UUID, SharedLinkPut)] {
        var puts: [(UUID, SharedLinkPut)] = []
        changing { s in
            guard s.hold.map({ $0 <= now }) ?? true else { return }
            for id in s.engines.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                if let put = s.engines[id]!.takePut(now: now) { puts.append((id, put)) }
            }
        }
        return puts
    }

    /// The boxes of a new wait call, or nil: each box that a link reads, that is not closed before its next try, and
    /// that no call in flight names; none while the mailbox holds every call or after a fast empty wait, and none past
    /// `callsMost`.
    func startWait(now: Date) -> (UUID, [String: Int])? {
        state.withLock { s in
            guard s.hold.map({ $0 <= now }) ?? true, s.waitHold.map({ $0 <= now }) ?? true,
                  s.calls.count < Self.callsMost else { return nil }
            let wanted = s.engines.values.reduce(into: Set<String>()) { $0.formUnion($1.boxes) }
            let held = s.calls.values.reduce(into: Set<String>()) { $0.formUnion($1.boxes) }
            var boxes = s.boxes.toWait(wanted.subtracting(held), now: now)
            while boxes.count > SharedLinkMailbox.boxesMost { boxes.removeValue(forKey: boxes.keys.max()!) }
            guard !boxes.isEmpty else { return nil }
            let call = UUID()
            s.calls[call] = Call(boxes: Set(boxes.keys), at: now)
            return (call, boxes)
        }
    }

    /// A wait's answer: the boxes' waits and `start`, and each message to the link that reads its box. **A wait that
    /// connects again** (spec 6.2 and 3.7: "each time the wait connects: list") is one after a wait that failed or a
    /// hold, one more than `connectedGap` after the last good one, and one with a new `start` of the mailbox: then each
    /// link of its boxes asks `list` again, so that news that the mailbox dropped while nobody waited are not lost. A
    /// fast answer with no message holds the next wait for `fastPause`.
    func took(_ answer: SharedLinkMailbox.WaitAnswer, call: UUID, now: Date) {
        changing { s in
            let made = s.calls.removeValue(forKey: call)
            let named = made?.boxes ?? []
            let newStart = s.boxes.start != nil && s.boxes.start != answer.start
            let connects = s.failedSinceGood || newStart
                || (s.lastGoodWait.map { now.timeIntervalSince($0) > Self.connectedGap } ?? false)
            s.boxes.took(answer, named: named, now: now)
            s.lastGoodWait = now
            s.failedSinceGood = false
            s.failures = 0
            if answer.messages.isEmpty, let at = made?.at, now.timeIntervalSince(at) < Self.fastEnd {
                s.waitHold = now.addingTimeInterval(Self.fastPause)
            }
            if connects {
                for id in s.engines.keys where !s.engines[id]!.boxes.isDisjoint(with: named) {
                    s.engines[id]!.start(now: now)
                }
            }
            for message in answer.messages {
                guard let id = s.engines.first(where: { $0.value.boxes.contains(message.box) })?.key else { continue }
                s.engines[id]!.received(message.data, now: now)
            }
        }
    }

    /// A wait that gave nothing to use.
    func waitFailed(_ error: any Error, call: UUID, now: Date) {
        changing { s in
            let named = s.calls.removeValue(forKey: call)?.boxes ?? []
            s.failedSinceGood = true
            switch error as? SharedLinkMailbox.Failure {
            case .closed: s.boxes.allClosed(named, now: now)
            case .held(let seconds): s.hold = now.addingTimeInterval(TimeInterval(seconds))
            default:        // no answer: the next wait waits longer each time, as the hub's (no hot loop after a fault)
                let pause = SharedLinkEngine.waits[min(s.failures, SharedLinkEngine.waits.count - 1)]
                s.failures += 1
                s.hold = max(s.hold ?? now, now.addingTimeInterval(pause))
            }
        }
    }

    /// A put that gave nothing to use: `no_reader` and a missing answer heal by the request's own repeat; a hold stops
    /// each call until its time.
    func putFailed(_ error: any Error, link: UUID, now: Date) {
        guard case .held(let seconds) = error as? SharedLinkMailbox.Failure else { return }
        changing { s in
            s.hold = now.addingTimeInterval(TimeInterval(seconds))
            s.failedSinceGood = true
        }
    }

    // ------------------------------------------------------------------------------------------- kept files and keys

    func linkFolder(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true) }

    /// The engine of a kept link for its keychain's answer: the link with its key; an over link with no key needs none;
    /// a link whose key is not there (a copy on another Mac, or a removed key) is ended, as a share never comes back
    /// from a copy; nil while the keychain cannot answer now (the link waits in `unread`).
    func engine(for link: SharedLink, read: FleetKeychainItem.Held<SharedLinkSecrets>, now: Date) -> SharedLinkEngine? {
        let none = SharedLinkSecrets(inv: Data(), k: Data(), deviceKey: Data())
        switch read {
        case .value(let secrets):
            var engine = SharedLinkEngine(link: link, secrets: secrets)
            engine.start(now: now)
            return engine
        case .none:
            var ended = link
            if ![.refused, .again, .ended, .failed, .left].contains(link.phase) {
                ended.phase = link.phase == .leaving ? .left : .ended
            }
            return SharedLinkEngine(link: ended, secrets: none)
        case .notNow:
            return nil
        }
    }

    /// Reads the kept links and their keys, one time.
    func load() {
        guard !state.withLock({ $0.loaded }) else { return }
        var engines: [UUID: SharedLinkEngine] = [:], unread: [UUID: SharedLink] = [:], written: [UUID: SharedLink] = [:]
        var writtenSecrets: [UUID: SharedLinkSecrets] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let now = Date()
        for name in names {
            guard let id = UUID(uuidString: name), name == id.uuidString.lowercased(),
                  case .bytes(let data) = KeptFile.read(linkFolder(id).appendingPathComponent("link.json"), atMost: Self.fileMost,
                                                        followsLinks: false),
                  var link = try? JSONDecoder().decode(SharedLink.self, from: data), link.id == id else { continue }
            // a phase of a later version (a-join-wire.md v19, 10b points 7 and 9): kept as it is in `unread`, with no
            // row; its key is not read, and nothing writes or deletes its file or its key (it is in no `written`)
            if link.phase == .unknown {
                unread[id] = link
                continue
            }
            written[id] = link
            for file in (try? FileManager.default.contentsOfDirectory(atPath: linkFolder(id).path)) ?? []
            where file.hasPrefix("c-") && file.hasSuffix(".json") {
                guard case .bytes(let kept) = KeptFile.read(linkFolder(id).appendingPathComponent(file), atMost: Self.fileMost,
                                                            followsLinks: false),
                      let one = try? JSONDecoder().decode(KeptConversation.self, from: kept),
                      file == "c-\(one.conversation.id.uuidString.lowercased()).json" else { continue }
                link.conversations[one.agent] = one.conversation
            }
            let read = keyring.read(id)
            if let engine = engine(for: link, read: read, now: now) {
                engines[id] = engine
                if case .value(let secrets) = read { writtenSecrets[id] = secrets }
            } else {
                unread[id] = link
            }
        }
        state.withLock { s in
            guard !s.loaded else { return }
            s.loaded = true
            s.engines = engines
            s.unread = unread
            s.unreadTried = unread.isEmpty ? nil : now
            s.written = written
            s.writtenSecrets = writtenSecrets
        }
    }

    /// What one change gives to write, after the lock.
    struct Writes {
        var links: [(UUID, SharedLink)] = []
        var conversations: [(UUID, String, SharedConversation)] = []
        var logos: [(UUID, Data?)] = []
        var keep: [(UUID, SharedLinkSecrets)] = []
        var forget: [UUID] = []
        var gone: [UUID] = []
        var any = false
    }

    /// A change under the lock; then what changed goes to its key (here) and its files (in `writer`'s order, encoded
    /// there), and the views hear of it. A key whose write failed is written again at the next change.
    func changing(_ change: (inout State) -> Void) {
        var w = state.withLock { s -> Writes in
            var w = Writes()
            defer {         // the files of this change go into the writer's line under the lock, in the order of changes
                let files = (links: w.links, conversations: w.conversations, logos: w.logos, gone: w.gone)
                if !files.links.isEmpty || !files.conversations.isEmpty || !files.logos.isEmpty || !files.gone.isEmpty || w.any {
                    writer.async { [self] in write(files.links, files.conversations, files.logos, files.gone) }
                }
            }
            let before = s.engines.mapValues(\.link), silentBefore = s.engines.mapValues(\.silent)
            change(&s)
            for (id, engine) in s.engines {
                if let kept = engine.logoToKeep {
                    w.logos.append((id, kept.png))
                    s.engines[id]!.keptLogo(kept.value)
                } else if engine.link.company?.logo == nil, engine.link.logo != nil {
                    w.logos.append((id, nil))
                    s.engines[id]!.keptLogo(nil)
                }
                let link = s.engines[id]!.link
                if link.phase == .left {        // the hub answered the Leave: no row, no file and no key stay
                    w.gone.append(id)
                    continue
                }
                if engine.over, s.writtenSecrets[id] != nil {
                    w.forget.append(id)
                    s.writtenSecrets[id] = nil
                } else if !engine.over, s.writtenSecrets[id] != engine.secrets {
                    w.keep.append((id, engine.secrets))
                }
                guard before[id] != link || s.written[id] == nil else { continue }
                w.any = true
                for (agent, conversation) in link.conversations where before[id]?.conversations[agent] != conversation {
                    w.conversations.append((id, agent, conversation))
                }
                var bare = link
                bare.conversations = [:]
                if s.written[id] != bare {
                    s.written[id] = bare
                    w.links.append((id, bare))
                }
            }
            for id in w.gone {
                s.engines[id] = nil
                s.written[id] = nil
                s.writtenSecrets[id] = nil
                s.removed.insert(id)
            }
            w.any = w.any || !w.gone.isEmpty || before.count != s.engines.count
                || s.engines.mapValues(\.silent) != silentBefore
            return w
        }
        for (id, secrets) in w.keep where (try? keyring.keep(secrets, id)) != nil {
            state.withLock { s in if s.engines[id]?.secrets == secrets { s.writtenSecrets[id] = secrets } }
        }
        for id in w.forget + w.gone { keyring.remove(id) }
        if w.any {      // the views read again only after a change: the client's pass is no change
            w.any = false
            registrar.withMutation(of: self, keyPath: \.links) {}
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
    }

    /// In `writer`'s order: the files of a change, encoded here, for each link that was not taken away; then each
    /// conversation file that its link holds no more goes, and the folders of the links that left go whole.
    func write(_ links: [(UUID, SharedLink)], _ conversations: [(UUID, String, SharedConversation)], _ logos: [(UUID, Data?)],
               _ gone: [UUID]) {
        let removed = state.withLock { $0.removed }
        for (id, agent, conversation) in conversations where !removed.contains(id) {
            guard let data = try? JSONEncoder().encode(KeptConversation(agent: agent, conversation: conversation)) else { continue }
            Self.write(data, to: linkFolder(id).appendingPathComponent("c-\(conversation.id.uuidString.lowercased()).json"))
        }
        for (id, link) in links where !removed.contains(id) {
            if let data = try? JSONEncoder().encode(link) { Self.write(data, to: linkFolder(id).appendingPathComponent("link.json")) }
        }
        for (id, png) in logos where !removed.contains(id) {
            let file = linkFolder(id).appendingPathComponent("logo.png")
            if let png { Self.write(png, to: file) } else { try? FileManager.default.removeItem(at: file) }
        }
        for id in gone { try? FileManager.default.removeItem(at: linkFolder(id)) }
        removeDroppedConversations()
    }

    /// Waits for each write that a change gave (a test's).
    func flush() { writer.sync {} }

    /// The file of a conversation that its link holds no more (an agent removed, renamed, or a new `db`) goes.
    func removeDroppedConversations() {
        let kept = state.withLock { s in s.engines.mapValues { Set($0.link.conversations.values.map { "c-\($0.id.uuidString.lowercased()).json" }) } }
        for (id, files) in kept {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: linkFolder(id).path)) ?? []
            where file.hasPrefix("c-") && !files.contains(file) {
                try? FileManager.default.removeItem(at: linkFolder(id).appendingPathComponent(file))
            }
        }
    }

    /// A file of this user only, written whole, in a folder of this user only.
    static func write(_ data: Data, to file: URL) {
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: file, options: [.atomic])) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    struct KeptConversation: Codable {
        let agent: String
        let conversation: SharedConversation
    }
}

// ----------------------------------------------------------------------------------------------- the keys

/// Where each link's keys are kept.
public protocol SharedLinkKeyring: Sendable {
    func read(_ id: UUID) -> FleetKeychainItem.Held<SharedLinkSecrets>
    func keep(_ secrets: SharedLinkSecrets, _ id: UUID) throws
    func remove(_ id: UUID)
}

/// **One keychain item for each link** (service `com.founderizer.shared-link`, account the link's own id), of this
/// Mac only and never in iCloud, as the app's other keys are (`FleetKeychainItem`). A copy of the app that is not
/// signed with its Developer ID reads and keeps nothing there: it keeps the keys of the run in its memory only, so a
/// `run.sh` copy cannot go on with a link after it quits (design 4, section 8). **A build with its Developer ID never
/// falls back to memory**: a write that the keychain refuses throws, and the link is not made.
public struct SharedLinkKeychain: SharedLinkKeyring {
    public static let item = FleetKeychainItem(service: "com.founderizer.shared-link", label: "shared chat key")
    let memory = SharedLinkMemoryKeyring()
    /// Whether this build may use the keychain: its Developer ID (a test gives its own).
    let signed: Bool

    public init(signed: Bool = FleetKeychainItem.developerIDSigned) { self.signed = signed }

    public func read(_ id: UUID) -> FleetKeychainItem.Held<SharedLinkSecrets> {
        if !signed {        // a run.sh copy shares the released app's folder: its links are not "No longer shared" here
            if case .value(let secrets) = memory.read(id) { return .value(secrets) }
            return .notNow(FleetKeychainItem.Failure(label: Self.item.label, status: errSecInteractionNotAllowed))
        }
        return Self.item.held(Self.item.lookup(fleet: id.uuidString.lowercased())) {
            try? JSONDecoder().decode(SharedLinkSecrets.self, from: $0)
        }
    }

    public func keep(_ secrets: SharedLinkSecrets, _ id: UUID) throws {
        if !signed { return try memory.keep(secrets, id) }
        try Self.item.keep(try JSONEncoder().encode(secrets), fleet: id.uuidString.lowercased())
    }

    public func remove(_ id: UUID) {
        memory.remove(id)
        if signed { Self.item.remove(fleet: id.uuidString.lowercased()) }
    }
}

/// Keys in this process's memory only: a test's, and a copy of the app with no Developer ID.
public final class SharedLinkMemoryKeyring: SharedLinkKeyring {
    let keys = Mutex<[UUID: SharedLinkSecrets]>([:])

    public init() {}

    public func read(_ id: UUID) -> FleetKeychainItem.Held<SharedLinkSecrets> {
        if let secrets = keys.withLock({ $0[id] }) { return .value(secrets) }
        return .none
    }

    public func keep(_ secrets: SharedLinkSecrets, _ id: UUID) throws { keys.withLock { $0[id] = secrets } }

    public func remove(_ id: UUID) { _ = keys.withLock { $0.removeValue(forKey: id) } }
}
