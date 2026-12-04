import FleetCore
import Foundation
import CryptoKit
import Synchronization

/// **The member's links on the iPhone: 5a's client, one for each company** (B9's piece m4; design 4's 5a in
/// `FleetCore`, which the Mac's member app shares). Each link to a company has a folder of its own under
/// `CompanyLinkPlaces.root` (out of backups), its own `SharedLinks` store in it, its own client of the mailbox with its
/// own system session, and so its own held call: no call, connection or file carries two companies. In front each
/// company has its one held call; in the background none (`CompanyLinkCalls`).
///
/// **What a company can learn of this phone**: its own link's sealed push value, new at each `device`
/// (`CompanyLinkPush`), the link's own seal key, and the times of its own calls. No stable value of the phone goes in
/// a link: not the owner app's installation label, not `identifierForVendor`, not the device's name.
///
/// **Its ends.** Leave (the bin's `leave`) takes the link's seal key at the press, and the link's keys stay with its
/// pending `leave` until the hub answers; then the store takes the link away and its folder goes. At `ended` the
/// link's keys, seal key and folder go at once (the chats, the list and the logo with it), and one row's record stays
/// in the app's own file beside the folders: the heading and the company's `fleet`, until the person removes it or a
/// new link of that `fleet` becomes active (B9 10.21, point 1). The other ends of a join (`refused`, `again`,
/// `failed`) are the join's client half's, with its sentences: the store already holds no key for them.
///
/// Dormant alone: with no link it makes no call and draws nothing; at its first time in front it writes the new
/// install's marker (`CompanyLinkPlaces.firstStart`).
final class CompanyLinks: MemberLinkRecords, @unchecked Sendable {
    /// The phone's one copy.
    static let phone = CompanyLinks()

    /// Posted on `NotificationCenter.default` after a link is made or ends, and after a change of the rows that stayed
    /// after `ended`. A change inside a link is its store's own `SharedLinks.changed`.
    static let changed = Notification.Name("CompanyLinksChanged")

    /// Seconds between two passes of the pending `device`s while the app is in front.
    static let passEvery: TimeInterval = 1

    /// What the app keeps of one link beside 5a's store, in the link's folder (`link-device.json`).
    struct Record: Codable, Equatable, Sendable {
        /// The link's own id (5a's `SharedLink.id`), or nil before its adopt.
        var link: UUID?
        /// The SHA-256 of the link's `box_down`, in hex: a second adopt of the same join goes to this link's store, whose
        /// guard gives the link that it holds (5a's "the same keys again give the same link").
        var box: String?
        var device = CompanyLinkDevice()
        /// **What the person read before the press** (the join wire's 5b): the company's name and logo value and the
        /// owner's name of the link as its adopt made it. Until the check is right the app shows only these.
        var offer: Offer?
        /// **`order`'s one second try** (B9 10.27): the ids of the second tries that went (a second try is not tried
        /// again), and of the refused messages that one replaced. Each id goes once its message leaves the outbox.
        var retries: Set<String>?
        var retried: Set<String>?
        /// What the person was told last of each agent's AI (the chat's changed-AI line, 10.8), by the agent's id.
        var told: [String: SharedAgentAI]?
    }

    struct Offer: Codable, Equatable, Sendable {
        let name: String?
        let logo: String?
        let from: String?
    }

    /// **The texts that a link's row and sentences show**: its company's name, the owner's name and the logo's PNG.
    struct Shown: Equatable, Sendable {
        let name: String?
        let from: String
        let logo: Data?
    }

    /// **The row that stays after `ended`**: the heading's text and the company's `fleet`, no secret, no chat.
    struct EndedRow: Codable, Equatable, Sendable, Identifiable {
        /// The id of the link that ended.
        let id: UUID
        let heading: String
        let fleet: String?
    }

    struct Slot {
        let id: UUID
        let folder: URL
        let store: SharedLinks
        let calls: CompanyLinkCalls
        var record: Record
        var saved: Record?
        var run: Task<Void, Never>?
        /// A start of the app and a new token are reasons for a new `device`, read at the next pass.
        var startWanted = true
        var tokenWanted = false
        /// Each message that `order` refused and that waits for its second try: the link's count when it was seen,
        /// and the seconds of time in front since then.
        var orders: [String: (count: Int, waited: TimeInterval)] = [:]
        /// The messages whose second try runs now (outside the lock), so that no other call makes it too.
        var trying: Set<String> = []
        /// One more at each write of a second try's marks: a sweep of the marks that read the store before it skips.
        var marks = 0
    }

    struct State {
        var opened = false
        var front = false
        var slots: [UUID: Slot] = [:]
        var ended: [EndedRow] = []
        /// False while `ended.json` could not be read (a locked phone, a refusal): it is read again before it is written,
        /// so a failed read never writes its rows away.
        var endedRead = false
        var token: Data?
        var lastPass: Date?
        var loop: Task<Void, Never>?
    }

    let places: CompanyLinkPlaces
    let keyring: CompanyLinkKeychain
    let sealKeys: LinkSealKeys
    let ownerSeal: SealKey
    let hasHub: @Sendable () -> Bool
    /// A new system session for each company's client.
    let session: @Sendable () -> SharedLinkMailbox.Transport
    let channel: String
    let pushKey: CompanyLinkPush.Key?
    let kind: CompanyLinkPush.Kind
    let delay: @Sendable () -> TimeInterval
    /// False in a check, which runs the passes itself.
    let passes: Bool
    let state = Mutex(State())
    /// The turn of one record write (`saveRecord`); it is taken before `state`, never in it, and holds no call of 5a.
    private let writing = Mutex(())

    init(places: CompanyLinkPlaces = .phone, keyring: CompanyLinkKeychain = CompanyLinkKeychain(),
         sealKeys: LinkSealKeys = LinkSealKeys(), ownerSeal: SealKey = SealKey(),
         hasHub: @escaping @Sendable () -> Bool = { CompanyLinks.phoneHasHub() },
         session: @escaping @Sendable () -> SharedLinkMailbox.Transport = { SharedLinkMailbox.network() },
         channel: String = AppUpdate.defaultChannel, pushKey: CompanyLinkPush.Key? = CompanyLinkPush.current,
         kind: CompanyLinkPush.Kind = .build, token: Data? = CompanyLinks.keptToken(),
         delay: @escaping @Sendable () -> TimeInterval = { .random(in: 0...CompanyLinkDevice.delayMost) },
         passes: Bool = true) {
        self.places = places
        self.keyring = keyring
        self.sealKeys = sealKeys
        self.ownerSeal = ownerSeal
        self.hasHub = hasHub
        self.session = session
        self.channel = channel
        self.pushKey = pushKey
        self.kind = kind
        self.delay = delay
        self.passes = passes
        state.withLock { $0.token = token }
    }

    /// The SHA-256 of a join's `box_down`, in hex: the record names the link's boxes by it, never by the box itself.
    static func boxHash(_ join: SharedLinkJoin) -> String {
        let box = SharedLinkWire.linkKeys(inv: join.inv, k: join.k).boxDown
        return SHA256.hash(data: Data(box.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// A phone with a saved hub of its own (the owner's): the built-in address is no hub (`MobileStore.hasNoHub`).
    static func phoneHasHub() -> Bool {
        MobileStore.savedHub() != (try? MobileClient.address(HubClient.defaultAddress))
    }

    /// The token that the app kept at its last registration (`PushRegistration.tokenKey`), as bytes.
    static func keptToken() -> Data? {
        UserDefaults.standard.string(forKey: PushRegistration.tokenKey).flatMap(CompanyLinkPush.tokenBytes)
    }

    // ------------------------------------------------------------------------------------------- what the app reads

    /// Each link that has a row, of every company, the oldest first.
    var links: [SharedLink] {
        stores.flatMap(\.links).sorted { $0.made < $1.made }
    }

    /// The store of the link's company, for its chats (send, drew, logo, …), or nil.
    func store(of link: UUID) -> SharedLinks? {
        state.withLock { s in s.slots.values.first { $0.record.link == link }?.store }
    }

    /// The rows that stay after `ended`.
    var endedRows: [EndedRow] { state.withLock { $0.ended } }

    /// **What the member's pages show of a link** (M6B-S1; the join wire's 5b). An active link shows its `list`'s
    /// company. A link that is not active yet (it waits, or waits for its 4-digit check) shows only what the person
    /// read before the press: a party that plays the hub knows the check once it has `accept`, and a `list` with the
    /// company "Code 0482", or a logo that shows those digits (also one sent to a device that waits, D146), must not
    /// reach the quiet row or a sentence. Its logo shows only when it is the offer's picture itself: the kept PNG's
    /// SHA-256 begins with the offer's logo value, so a later picture under the same value shows nothing.
    func shown(_ link: SharedLink) -> Shown {
        let store = store(of: link.id)
        guard link.phase != .active else {
            return Shown(name: link.company?.name, from: link.from ?? "", logo: store?.logo(link.id))
        }
        let offer = state.withLock { s in s.slots.values.first { $0.record.link == link.id }?.record.offer }
        let png = store?.logo(link.id)
        let logo = offer?.logo != nil && png.map(Self.logoValue) == offer?.logo ? png : nil
        return Shown(name: offer?.name, from: offer?.from ?? "", logo: logo)
    }

    /// A logo's value: the first 16 hex characters of its PNG's SHA-256 (5a's `SharedLinkCompany.logo`).
    static func logoValue(_ png: Data) -> String {
        String(SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// Seconds of time in front that a refused message waits for the hub's `list` (which 5a's engine asks at `order`)
    /// before its second try goes anyway.
    static let orderWait: TimeInterval = 30

    /// **`order`'s one second try, now** (B9 10.27; the chat's own call): the text of the refused message goes again as
    /// a new message, and the refused one leaves the outbox. `refused("unknown")` when nothing went: no such message,
    /// one that `order` did not refuse, or a second try (it is not tried again). The store's own loop makes the same
    /// try by itself when the hub's `list` came, with no page open (`pass`).
    func resend(_ link: UUID, agent: String, message: String, now: Date = Date()) -> SharedLinkEngine.SendStart {
        let slot = state.withLock { s in s.slots.values.first { $0.record.link == link }?.id }
        guard let slot, let new = secondTry(slot: slot, agent: agent, message: message, now: now) else {
            return .refused("unknown")
        }
        saveRecord(slot)
        return .sending(new)
    }

    /// True for a message that is `order`'s second try.
    func isRetry(_ link: UUID, message: String) -> Bool {
        state.withLock { s in s.slots.values.first { $0.record.link == link }?.record.retries?.contains(message) ?? false }
    }

    /// **Discard of a message that did not go** (5a's `drop`): true only when one left the outbox, so a chat that
    /// calls it for a message that is not there, or that is still sending, sees no change at all.
    @discardableResult
    func drop(_ link: UUID, agent: String, message: String) -> Bool {
        guard let store = store(of: link), let kept = store.links.first(where: { $0.id == link }),
              kept.conversations[agent]?.outbox.contains(where: { $0.id == message && $0.state != .sending }) == true
        else { return false }
        store.drop(link, agent: agent, message: message)
        return true
    }

    /// What the person was told last of the agent's AI, or nil.
    func toldAI(_ link: UUID, agent: String) -> SharedAgentAI? {
        state.withLock { s in s.slots.values.first { $0.record.link == link }?.record.told?[agent] }
    }

    /// The person saw the changed-AI line of the agent: `ai` is what they were told.
    func told(_ link: UUID, agent: String, ai: SharedAgentAI) {
        guard let slot = state.withLock({ s -> UUID? in
            guard let id = s.slots.values.first(where: { $0.record.link == link })?.id else { return nil }
            s.slots[id]!.record.told = (s.slots[id]!.record.told ?? [:]).merging([agent: ai]) { _, new in new }
            return id
        }) else { return }
        saveRecord(slot)
    }

    /// m5's seam: the record of an active link, for a tap on its ping.
    func memberLink(_ link: UUID) -> MemberLinkRecord? {
        guard let one = store(of: link)?.links.first(where: { $0.id == link }), one.phase == .active else { return nil }
        return MemberLinkRecord(company: one.heading ?? "", chats: one.agents.map(\.agent))
    }

    // ------------------------------------------------------------------------------------------- what the phone does

    /// **A new link for an ask that the join made**: a folder, a store, a mailbox client and a session of its own. nil
    /// when the store does not take it (5a's `adopt`: keys or names not of the contract, or a keychain that does not
    /// keep the keys); then nothing of it stays.
    @discardableResult
    func adopt(_ join: SharedLinkJoin, now: Date = Date()) -> UUID? {
        open()
        let box = Self.boxHash(join)
        if let held = state.withLock({ s in s.slots.values.first { $0.record.box == box } }) {
            let over: Set<SharedLinkPhase> = [.refused, .again, .ended, .failed, .left]
            if let link = held.record.link {
                // 5a shows no row of a link that leaves, and its link file stays until the hub answers: such a link
                // still owes its `leave`, so it is not over
                let kept = held.store.links.first { $0.id == link }
                // 5a shows no row of a link that leaves: its link file says that it is still there (and a stat that fails
                // now is no end either)
                var leaving = false
                if kept == nil {
                    if case .value(false) = places.exists(linkFile(held, link)) { leaving = false } else { leaving = true }
                }
                if kept.map({ !over.contains($0.phase) }) ?? leaving {
                    // the same keys again: 5a's guard gives the link that it holds. A link that it does not hold now (one
                    // that just left, or a later build's that it does not load) would come back as a new link that no
                    // record names, whose keys the next start sweeps: that one goes, and the adopt gives nothing
                    let given = held.store.adopt(join, now: now)
                    if given == link { return link }
                    if let given { held.store.remove(given) }
                    return nil
                }
            }
            end(held.id, row: nil)                          // that link is over: a new one takes its place
        }
        let id = UUID()
        let folder = places.root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
        guard places.folder(places.root) != nil, places.folder(folder) != nil else { return nil }
        var slot = makeSlot(id: id, folder: folder, record: Record())
        guard let link = slot.store.adopt(join, now: now) else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        slot.record.link = link
        slot.record.box = box
        if let made = slot.store.links.first(where: { $0.id == link }) {
            slot.record.offer = Offer(name: made.company?.name, logo: made.company?.logo, from: made.from)
        }
        slot.startWanted = false
        save(&slot)
        let front = state.withLock { s in
            s.slots[id] = slot
            return s.front
        }
        if front { run(id) }
        Self.notify(self)
        return link
    }

    /// **Leave** (the bin's `leave`, B9 10.21 point 2): the link's seal key goes at the press, so a ping until the hub's
    /// answer shows the neutral words and opens Chats; its keys stay with its pending `leave`.
    func leave(_ link: UUID, now: Date = Date()) {
        guard let store = store(of: link) else { return }
        store.leave(link, now: now)
        sealKeys.remove(link)
    }

    /// **Remove** on a row of a link that is over: the link, its keys and its folder go.
    func remove(_ link: UUID) {
        guard let id = state.withLock({ s in s.slots.values.first { $0.record.link == link }?.id }) else { return }
        end(id, row: nil)
    }

    /// **Remove** on the row that stayed after `ended`.
    func removeEnded(_ row: UUID) {
        let rows = state.withLock { s -> [EndedRow] in
            s.ended.removeAll { $0.id == row }
            return s.ended
        }
        writeEnded(rows)
        Self.notify(self)
    }

    /// The app's token from Apple, in hex as iOS gives it. A new one is a reason for a new `device` on each link.
    func pushToken(_ hex: String) {
        guard let token = CompanyLinkPush.tokenBytes(hex) else { return }
        state.withLock { s in
            guard s.token != token else { return }
            s.token = token
            for id in s.slots.keys { s.slots[id]!.tokenWanted = true }
        }
    }

    /// **The app's two hooks, behind the member app's switch** (B9's iPhone split, version 3: m6's `MemberApp.switchOn`,
    /// which the app's own code passes): while it is off, the app's front and Apple's token reach no link, so the build
    /// opens no store, writes no marker and asks Apple for nothing.
    func follow(front: Bool, switchOn: Bool) {
        guard switchOn else { return }
        setForeground(front)
    }

    /// The token from Apple (`PushDelegate`, through m6's `MemberLinksBackend.pushToken`), behind the same switch.
    func tokenArrived(_ hex: String, switchOn: Bool) {
        guard switchOn else { return }
        pushToken(hex)
    }

    /// **The app comes to the front, or leaves it.** The first time in front opens the store (the marker, then each
    /// link's folder: the keys read only on an unlocked phone). In front each company's client runs and its calls go;
    /// out of it each call ends, no pass runs, and each link's pending `device` keeps what is left of its delay.
    func setForeground(_ front: Bool, now: Date = Date()) {
        if front { open() }
        let slots = state.withLock { s -> [Slot]? in
            guard s.front != front else { return nil }      // `.inactive` and `.active` are both the front
            s.front = front
            s.lastPass = front ? now : nil
            s.loop?.cancel()
            s.loop = nil
            return Array(s.slots.values)
        }
        guard let slots else { return }
        for slot in slots {
            slot.calls.setFront(front)
            if front { run(slot.id) }
        }
        if front, passes {
            let loop = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(CompanyLinks.passEvery))
                    guard !Task.isCancelled, let self else { return }
                    self.pass(now: Date())
                }
            }
            state.withLock { $0.loop = loop }
        } else if !front {
            saveAll()
        }
    }

    // ------------------------------------------------------------------------------------------- the pass

    /// **One pass of every link**: its ends, and its pending `device`. `frontPassed`: the seconds of time in front since
    /// the last pass (by default, since the last pass or the return to the front).
    func pass(now: Date = Date(), frontPassed: TimeInterval? = nil) {
        // the reasons of a start and of a new token are taken here, once: one that comes during the pass is the next one's
        let (slots, passed, token) = state.withLock { s -> ([Slot], TimeInterval, Data?) in
            let passed = frontPassed.map { max($0, 0) } ?? 0
            let front = Self.frontSeconds(&s, now: now)
            let counted = frontPassed == nil ? front : passed
            let slots = Array(s.slots.values)
            for id in s.slots.keys {
                s.slots[id]!.startWanted = false
                s.slots[id]!.tokenWanted = false
            }
            return (slots, counted, s.token)
        }
        let all = slots.flatMap(\.store.links)
        for var slot in slots {
            guard let id = slot.record.link else {
                end(slot.id, row: nil)
                continue
            }
            guard let link = slot.store.links.first(where: { $0.id == id }) else {
                // not shown: it leaves (its link.json stays), or the hub answered its leave and the store took it away
                if case .value(false) = places.exists(linkFile(slot, id)) { end(slot.id, row: nil) }
                continue
            }
            if link.phase == .ended {
                end(slot.id, row: link.heading.map { EndedRow(id: id, heading: $0, fleet: link.fleet) })
                continue
            }
            if link.phase == .active, let fleet = link.fleet { endedRowGoes(fleet: fleet) }
            if slot.startWanted || slot.tokenWanted, link.phase == .active { slot.record.device.want(delay: delay()) }
            if let request = slot.record.device.request, let answer = slot.store.answer(id, request: request) {
                slot.record.device.answered(ok: answer.flag("ok") == true, code: answer.text("code"))
            }
            let act = slot.record.device.pass(link, others: all, frontPassed: passed, delay: delay)
            if case .send(let fleet, let count) = act, let token, let key = pushKey,
               let push = CompanyLinkPush.seal(token: token, kind: kind, fleet: fleet, key: key) {
                let had = sealKeys.read(id) != nil
                if let seal = sealKeys.make(id) {
                    if let request = slot.store.ask(id, op: "device", fields: [("count", .number(count)),
                                                                               ("push", .text(push)),
                                                                               ("seal", .text(LinkSealKeys.wire(seal)))],
                                                    now: now) {
                        slot.record.device.sent(request, fleet: fleet, count: count)
                    } else if !had {
                        sealKeys.remove(id)         // no device went: no seal key that no hub holds stays
                    }
                }
            }
            state.withLock { s in
                guard let held = s.slots[slot.id] else { return }
                // the second tries' marks are the state's own (the chat's `resend` writes them under the lock)
                slot.record.retries = held.record.retries
                slot.record.retried = held.record.retried
                slot.record.told = held.record.told
                s.slots[slot.id]!.record = slot.record
            }
            saveRecord(slot.id, always: false)      // the state's record, never this pass's older copy
            secondTries(slot.id, link: link, passed: passed, now: now)
        }
    }

    /// **The loop's own second tries** (B9 10.27, M6C-S2): each message that `order` refused goes again once, with no
    /// page open, when the hub's `list` raised the link's count (so the new count is above the hub's), or after
    /// `orderWait` seconds of time in front; then each mark of a message that left the outbox goes.
    private func secondTries(_ id: UUID, link: SharedLink, passed: TimeInterval, now: Date) {
        guard link.phase == .active else { return }
        let outboxes = link.conversations.flatMap { agent, copy in copy.outbox.map { (agent, $0) } }
        // under the lock only m4's own marks: which refused messages are due now
        let due = state.withLock { s -> [(agent: String, message: String)] in
            guard s.slots[id] != nil else { return [] }
            var due: [(agent: String, message: String)] = []
            // each message that `order` refused; `secondTry` makes none for a second try itself
            for (agent, out) in outboxes where out.state == .refused("order") {
                var seen = s.slots[id]!.orders[out.id] ?? (link.count, 0)
                seen.waited += passed
                if link.count > seen.count || seen.waited >= Self.orderWait {
                    s.slots[id]!.orders[out.id] = nil
                    due.append((agent, out.id))
                } else {
                    s.slots[id]!.orders[out.id] = seen
                }
            }
            return due
        }
        var changed = false
        for one in due where secondTry(slot: id, agent: one.agent, message: one.message, now: now) != nil { changed = true }
        // a mark whose message left the outbox goes, so the marks stay as few as the messages; the store is read
        // outside the lock, and the sweep skips when a second try wrote its marks meanwhile
        let read = state.withLock { s in s.slots[id].map { ($0.store, $0.marks) } }
        if let (store, marks) = read, let current = store.links.first(where: { $0.id == link.id }) {
            let held = Set(current.conversations.values.flatMap { $0.outbox.map(\.id) })
            let swept = state.withLock { s -> Bool in
                guard s.slots[id]?.marks == marks else { return false }
                var swept = false
                for key in [\Record.retries, \Record.retried] {
                    if let kept = s.slots[id]!.record[keyPath: key], !kept.isSubset(of: held) {
                        s.slots[id]!.record[keyPath: key] = kept.intersection(held)
                        swept = true
                    }
                }
                return swept
            }
            changed = changed || swept
        }
        if changed { saveRecord(id) }
    }

    /// **The second try of `message`**, or nil when it is none to try. No call of 5a's store runs under m4's lock: 5a
    /// posts its notice on the calling thread, and a reader of the links (m6's pages) takes that lock again. The lock
    /// first holds the message (`trying`), then 5a's `send` and `drop` run, then the lock writes the marks.
    private func secondTry(slot id: UUID, agent: String, message: String, now: Date) -> String? {
        guard let (store, link) = state.withLock({ s -> (SharedLinks, UUID)? in
            guard let slot = s.slots[id], let link = slot.record.link, !(slot.record.retries?.contains(message) ?? false),
                  !(slot.record.retried?.contains(message) ?? false), !slot.trying.contains(message) else { return nil }
            s.slots[id]!.trying.insert(message)
            return (slot.store, link)
        }) else { return nil }
        var new: String?
        if let kept = store.links.first(where: { $0.id == link }), kept.phase == .active,
           let out = kept.conversations[agent]?.outbox.first(where: { $0.id == message }), out.state == .refused("order"),
           case .sending(let made) = store.send(link, agent: agent, text: out.text, now: now) {
            store.drop(link, agent: agent, message: message)
            new = made
        }
        state.withLock { s in
            guard s.slots[id] != nil else { return }
            s.slots[id]!.trying.remove(message)
            guard let new else { return }
            s.slots[id]!.record.retries = (s.slots[id]!.record.retries ?? []).union([new])
            s.slots[id]!.record.retried = (s.slots[id]!.record.retried ?? []).union([message])
            s.slots[id]!.marks += 1
        }
        return new
    }

    /// **The slot's record as the state holds it now goes to its folder**: always, or (`always` false) when it changed.
    /// One write at a time, and each reads the state's record inside its turn: an older copy never goes over a newer
    /// one on the disk (the chat's `resend` between a pass's change and its write would else lose its marks there, and
    /// a run after a stop in that second would try its message a third time).
    private func saveRecord(_ id: UUID, always: Bool = true) {
        writing.withLock { _ in
            guard var slot = state.withLock({ $0.slots[id] }) else { return }
            save(&slot, always: always)
            state.withLock { $0.slots[id]?.saved = slot.saved }
        }
    }

    /// The seconds of time in front since the last pass, or since the return to the front: none in the background, and
    /// none of the time that the app spent there.
    static func frontSeconds(_ s: inout State, now: Date) -> TimeInterval {
        guard s.front, let last = s.lastPass else { return 0 }
        s.lastPass = now
        return max(now.timeIntervalSince(last), 0)
    }

    // ------------------------------------------------------------------------------------------- the store's places

    private var stores: [SharedLinks] { state.withLock { s in s.slots.values.map(\.store) } }

    private func makeSlot(id: UUID, folder: URL, record: Record) -> Slot {
        // the folder of 5a's store, protected before 5a writes a file in it: each of its files takes the class
        places.folder(folder.appendingPathComponent("links", isDirectory: true))
        let calls = CompanyLinkCalls(base: session())
        let mailbox = SharedLinkMailbox(channel: channel, transport: calls.transport)
        let store = SharedLinks(folder: folder.appendingPathComponent("links", isDirectory: true), keyring: keyring,
                                mailbox: mailbox)
        return Slot(id: id, folder: folder, store: store, calls: calls, record: record, saved: record)
    }

    private func linkFile(_ slot: Slot, _ link: UUID) -> URL {
        slot.folder.appendingPathComponent("links", isDirectory: true)
            .appendingPathComponent(link.uuidString.lowercased(), isDirectory: true).appendingPathComponent("link.json")
    }

    /// The marker, then each link's folder and the rows that stayed after `ended`; once.
    func open() {
        guard state.withLock({ s in
            defer { s.opened = true }
            return !s.opened
        }) else { return }
        places.firstStart(ownerSeal: ownerSeal, hasHub: hasHub())
        var slots: [UUID: Slot] = [:]
        // a marker that the system cannot say is there or not: no first start ran, and nothing is swept
        var unread = { if case .notNow = places.exists(places.marker) { true } else { false } }()
        let names: [String]
        switch places.list(places.root) {
        case .value(let listed): names = listed
        case .gone, .notNow:
            names = []
            unread = true               // no list now: nothing is swept, and the next start lists again
        }
        for name in names {
            guard let id = UUID(uuidString: name), name == id.uuidString.lowercased() else { continue }
            let folder = places.root.appendingPathComponent(name, isDirectory: true)
            switch places.read(Record.self, folder.appendingPathComponent("link-device.json")) {
            case .value(let record) where record.link != nil:
                places.folder(folder)        // a folder of an earlier build takes the protection too
                slots[id] = makeSlot(id: id, folder: folder, record: record)
            case .value, .gone:
                try? FileManager.default.removeItem(at: folder)     // a folder whose adopt did not end, or that went
            case .notNow:
                unread = true           // a locked phone or a refusal: the folder and its keys stay, for the next start
            }
        }
        var ended: [EndedRow]?
        switch places.read([EndedRow].self, endedFile) {
        case .value(let rows): ended = rows
        case .gone: ended = []
        case .notNow: ended = nil       // while it cannot be read, no row shows and nothing is written over it
        }
        // a row whose company has an active link again goes at the start, before a page reads it
        let active = Set(slots.values.flatMap(\.store.links).filter { $0.phase == .active }.compactMap(\.fleet))
        let stale = ended.map { rows in rows.contains { $0.fleet.map(active.contains) ?? false } } ?? false
        if stale { ended = ended?.filter { !($0.fleet.map(active.contains) ?? false) } }
        // a link's keys and seal key whose link no folder names (an earlier install's, a folder that went above, or one
        // that an adopt did not finish) open nothing on this phone: they go, but only when each folder could be read
        if !unread {
            let named = Set(slots.values.compactMap(\.record.link))
            for link in keyring.links() where !named.contains(link) { keyring.remove(link) }
            for seal in sealKeys.all() where !named.contains(seal.link) { sealKeys.remove(seal.link) }
        }
        state.withLock { s in
            s.slots.merge(slots) { kept, _ in kept }
            s.ended = ended ?? []
            s.endedRead = ended != nil
        }
        if stale, let ended { writeEnded(ended) }
    }

    /// The company's client runs, once for each run of the app.
    private func run(_ id: UUID) {
        let store = state.withLock { s -> SharedLinks? in
            guard s.slots[id] != nil, s.slots[id]!.run == nil else { return nil }
            s.slots[id]!.calls.setFront(s.front)
            return s.slots[id]!.store
        }
        guard let store else { return }
        let task = Task { await store.run() }
        state.withLock { $0.slots[id]?.run = task }
    }

    /// The link of the slot `id` ends on this phone: its keys, its seal key and its folder go, and `row` stays.
    private func end(_ id: UUID, row: EndedRow?) {
        guard let slot = state.withLock({ $0.slots.removeValue(forKey: id) }) else { return }
        if let link = slot.record.link {
            slot.store.remove(link)
            keyring.remove(link)
            sealKeys.remove(link)
        }
        slot.run?.cancel()
        slot.store.leave(UUID())        // wakes its client's nap, so that it sees its end now
        slot.calls.close()              // each call in flight or waiting for the front ends
        // in the write turn: a record write that read the slot before it went cannot make the folder again after this
        writing.withLock { _ in try? FileManager.default.removeItem(at: slot.folder) }
        if let row {
            let rows = state.withLock { s -> [EndedRow] in
                s.ended.removeAll { $0.id == row.id || ($0.fleet != nil && $0.fleet == row.fleet) }
                s.ended.append(row)
                return s.ended
            }
            writeEnded(rows)
        }
        Self.notify(self)
    }

    /// A new link of that `fleet` is active (its check was right): the row that stayed for it goes.
    private func endedRowGoes(fleet: String) {
        let rows = state.withLock { s -> [EndedRow]? in
            guard s.ended.contains(where: { $0.fleet == fleet }) else { return nil }
            s.ended.removeAll { $0.fleet == fleet }
            return s.ended
        }
        if let rows {
            writeEnded(rows)
            Self.notify(self)
        }
    }

    static func notify(_ links: CompanyLinks) {
        NotificationCenter.default.post(name: changed, object: links)
    }

    private var endedFile: URL { places.root.appendingPathComponent("ended.json") }

    private func writeEnded(_ rows: [EndedRow]) {
        var rows = rows
        if !state.withLock({ $0.endedRead }) {
            // the start could not read the file: read it now, and keep its rows with this run's; else write nothing
            let kept = places.read([EndedRow].self, endedFile)
            if isNotNow(kept) { return }
            if case .value(let old) = kept { rows = old.filter { row in !rows.contains { $0.id == row.id } } + rows }
            state.withLock { s in
                s.ended = rows
                s.endedRead = true
            }
        }
        guard let data = try? JSONEncoder().encode(rows) else { return }
        try? places.write(data, to: endedFile)
    }

    private func isNotNow<Value>(_ kept: CompanyLinkPlaces.Kept<Value>) -> Bool {
        if case .notNow = kept { true } else { false }
    }

    /// The link's record goes to its folder when it changed (the delay that counts down is kept at the background).
    private func save(_ slot: inout Slot, always: Bool = false) {
        func counted(_ record: Record?) -> Record? {
            guard var record else { return nil }
            record.device.pending = record.device.pending.map { _ in 0 }
            return record
        }
        guard always || counted(slot.record) != counted(slot.saved),
              let data = try? JSONEncoder().encode(slot.record) else { return }
        guard (try? places.write(data, to: slot.folder.appendingPathComponent("link-device.json"))) != nil
        else { return }
        slot.saved = slot.record
    }

    private func saveAll() {
        for id in state.withLock({ Array($0.slots.keys) }) { saveRecord(id) }
    }
}
