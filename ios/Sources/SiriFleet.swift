import FleetCore
import Foundation
import Observation
import UIKit

/// One agent as Siri names it: its name, its role, and why its chat takes no message (nil: it takes one).
struct SiriAgent: Equatable, Sendable {
    let name: String
    let title: String?
    let refuses: String?
}

/// One reply of an agent that he has not read: its preview from the reading, and its whole words once its chat is read
/// (`SiriFleet.replies`). `whole`: the words are the reply's own, not the reading's preview, which the hub cuts.
struct SiriReply: Equatable, Sendable {
    let agent: String
    let ts: Double
    var text: String
    var whole = false
}

/// **What Siri reads of the fleet**, once for each phrase.
struct SiriReading: Sendable {
    /// The hub's generation of this reading: a write goes only to the same one (`SiriFleet`).
    var db = ""
    /// The open items of Needs you, newest first, as Needs you lists them (`MobileStore.openNeeds`).
    var needs: [OwnerNeed] = []
    /// The tasks that only he can move, which Needs you lists and counts too (`MobileStore.ownerTasks`).
    var ownerTasks: [MobileStore.OwnerTask] = []
    var tasks: [TalkTask] = []
    var agents: [SiriAgent] = []
    /// The agents' newest replies that he has not read, newest first (the chats' rule, `MobileStore.isNewReply`).
    var unread: [SiriReply] = []
}

/// What a read of the fleet gave: the reading, or the words of why there is none.
enum SiriRead: Sendable {
    case reading(SiriReading)
    case refused(String)
}

/// **What Siri reads and writes of the fleet**: the hub or the sample that the app shows (`SiriHub`), and a stand-in
/// in the checks. Its writes are the talk's (`TalkFleet`): a message to an agent's chat, new work for the Manager and an
/// answer to a card, each with what came of it (`TalkSent`). A write goes only after his yes (`SiriTurn`), and **only to
/// the hub's generation that was read back** (`db`), and an answer only to the card as it was read back.
@MainActor protocol SiriFleet: AnyObject {
    /// The phone is in a fleet: a hub of its own, or the sample that the app shows.
    var hasHub: Bool { get }
    func read() async -> SiriRead
    /// The whole words of these replies, where their chats give them; else their previews.
    func replies(_ unread: [SiriReply]) async -> [SiriReply]
    /// Siri read these replies to him: they are seen.
    func markRead(_ replies: [SiriReply])
    /// His words, to the agent's chat, marked as spoken.
    func say(_ words: String, to agent: String, read db: String) async -> TalkSent
    /// New work for the Manager, as the talk's new work goes.
    func work(_ words: String, read db: String) async -> TalkSent
    func answer(_ card: OwnerNeed, _ press: MobileStore.WaitingPress, read db: String) async -> TalkSent
}

/// **Siri's questions**, which Apple's dialog asks (`SiriIntents.swift`) and a check answers itself.
@MainActor protocol SiriAsks {
    /// "Which one?": his words that name one item. It throws when he ends the dialog, as each question does: nothing
    /// goes then.
    func which(_ question: String) async throws -> String
    /// Siri asks for his words: an answer, a message, the work.
    func words(_ question: String) async throws -> String
    /// "Which agent?": the agent's name.
    func agent(_ question: String) async throws -> String
    /// The read-back: true only for his yes.
    func yes(_ question: String) async -> Bool
}

/// **The app's record of the replies that he saw** (`MobileStore`): which replies of a reading are new, and the ones
/// that Siri read to him, which are seen from then on.
@MainActor protocol SiriSeen: AnyObject {
    func isNewReply(_ agent: MobileAgent, hub: URL, db: String) -> Bool
    func markRead(_ replies: [(agent: String, ts: Double)], hub: URL, db: String)
}

extension MobileStore: SiriSeen {}

/// What Siri says at the end of a phrase: its words, and for "What needs me" the shorter words beside the card's lines.
struct SiriSaid: Equatable, Sendable {
    var words: String
    var shown: String?
    var lines: [SiriLine] = []

    init(_ words: String, shown: String? = nil, lines: [SiriLine] = []) {
        self.words = words
        self.shown = shown
        self.lines = lines
    }
}

/// **What each phrase does** (element 9), with no Siri in it: the fleet and Siri's questions are given to it. What only
/// reads needs no yes. **A write goes only after Siri said it back and he said yes**; words that sound like a key never
/// go (`TalkWords.neverGoes`); a card that takes no spoken answer is named and never answered by voice
/// (`VoiceNote.answersByVoice`); and nothing is guessed: an item that his words do not name, or an option that they do
/// not say whole, is no choice of his (`TalkWords.pick`, `TalkWords.option`). A phone with no hub says so first, and
/// does nothing else.
@MainActor enum SiriTurn {

    /// "What needs me in Founderizer?"
    static func needs(_ fleet: any SiriFleet, names: AgentNames = .shared) async -> SiriSaid {
        let reading: SiriReading
        switch await start(fleet) {
        case .refused(let words): return SiriSaid(words)
        case .reading(let read): reading = read
        }
        let said = SiriWords.needs(reading.needs, tasks: reading.ownerTasks, names: names)
        return SiriSaid(said.spoken, shown: said.shown, lines: said.lines)
    }

    /// "What is running in Founderizer?"
    static func running(_ fleet: any SiriFleet, names: AgentNames = .shared) async -> SiriSaid {
        switch await start(fleet) {
        case .refused(let words): SiriSaid(words)
        case .reading(let reading): SiriSaid(SiriWords.running(reading.tasks, names: names))
        }
    }

    /// "Read Founderizer": at most three replies, newest first; the ones that it said are seen from then on.
    static func replies(_ fleet: any SiriFleet, names: AgentNames = .shared) async -> SiriSaid {
        let reading: SiriReading
        switch await start(fleet) {
        case .refused(let words): return SiriSaid(words)
        case .reading(let read): reading = read
        }
        let first = Array(reading.unread.prefix(3))
        let whole = first.isEmpty ? [] : await fleet.replies(first)
        let said = SiriWords.replies(whole, more: reading.unread.count > first.count, names: names)
        // only the replies of which Siri said words are seen: one that is all code, a table or links stays new in Chats
        fleet.markRead(said.spoken)
        return SiriSaid(said.words)
    }

    /// "Answer Founderizer": which card (when more than one takes a spoken answer), his answer, the read-back with the
    /// card's title, his yes.
    static func answer(_ fleet: any SiriFleet, asks: any SiriAsks, names: AgentNames = .shared) async throws -> SiriSaid {
        let reading: SiriReading
        switch await start(fleet) {
        case .refused(let words): return SiriSaid(words)
        case .reading(let read): reading = read
        }
        let cards = reading.needs.filter(VoiceNote.answersByVoice)
        guard !cards.isEmpty else {
            // (counted as "What needs me" counts: the tasks that only he can move wait in Needs you too)
            let waiting = reading.needs.count + reading.ownerTasks.count
            if waiting == 0 { return SiriSaid(SiriWords.nothing) }
            return SiriSaid(waiting == 1 ? TalkWords.never : SiriWords.noVoice)
        }
        var card = cards[0]
        if cards.count > 1 {
            let titles = cards.map(\.shownTitle)
            let which = try await asks.which(TalkWords.which(titles))
            guard !TalkWords.isNo(which), let index = TalkWords.pick(which, from: titles) else {
                return SiriSaid(SiriWords.notSent)
            }
            card = cards[index]
        }
        let words = try await asks.words(SiriWords.yourAnswer(card)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return SiriSaid(SiriWords.notSent) }
        if TalkWords.neverGoes(words) { return SiriSaid(TalkWords.key) }
        let press = TalkWords.press(words, on: card)
        let back = SiriWords.answer(TalkWords.words(of: press, on: card), on: card, names: names)
        guard await asks.yes(back) else { return SiriSaid(SiriWords.notSent) }
        return SiriSaid(SiriWords.said(await fleet.answer(card, press, read: reading.db)))
    }

    /// "Message an agent in Founderizer": which agent (unless the phrase named one), his words, the read-back, his yes.
    /// The agent's reply comes later in the chat: Siri does not wait for it.
    static func message(to named: String?, words given: String?, _ fleet: any SiriFleet, asks: any SiriAsks,
                        names: AgentNames = .shared) async throws -> SiriSaid {
        let reading: SiriReading
        switch await start(fleet) {
        case .refused(let words): return SiriSaid(words)
        case .reading(let read): reading = read
        }
        let name: String
        if let named { name = named } else { name = try await asks.agent(SiriWords.whichAgent) }
        guard let agent = reading.agents.first(where: { $0.name == name }) else { return SiriSaid(SiriWords.noAgent) }
        if let refuses = agent.refuses { return SiriSaid(SiriWords.sentence(refuses)) }
        return try await write(given, asking: SiriWords.whatToSay, asks: asks,
                               back: { SiriWords.message($0, to: name, names: names) },
                               send: { await fleet.say($0, to: name, read: reading.db) })
    }

    /// "New work in Founderizer": the work, the read-back, his yes; it goes to the Manager.
    static func work(words given: String?, _ fleet: any SiriFleet, asks: any SiriAsks,
                     names: AgentNames = .shared) async throws -> SiriSaid {
        let reading: SiriReading
        switch await start(fleet) {
        case .refused(let words): return SiriSaid(words)
        case .reading(let read): reading = read
        }
        if let refuses = reading.agents.first(where: { $0.name == TalkSession.manager })?.refuses {
            return SiriSaid(SiriWords.sentence(refuses))
        }
        return try await write(given, asking: SiriWords.whatWork, asks: asks,
                               back: { TalkWords.work($0, for: TalkSession.manager, names: names) },
                               send: { await fleet.work($0, read: reading.db) })
    }

    /// His words (asked for, unless a shortcut gave them), never a key, said back, and sent after his yes.
    private static func write(_ given: String?, asking question: String, asks: any SiriAsks,
                              back: (String) -> String, send: (String) async -> TalkSent) async throws -> SiriSaid {
        let said: String
        if let given { said = given } else { said = try await asks.words(question) }
        let words = said.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return SiriSaid(SiriWords.notSent) }
        if TalkWords.neverGoes(words) { return SiriSaid(TalkWords.key) }
        guard await asks.yes(back(words)) else { return SiriSaid(SiriWords.notSent) }
        return SiriSaid(SiriWords.said(await send(words)))
    }

    /// A phone with no hub says so and reads nothing; else the reading, or the words of why there is none.
    private static func start(_ fleet: any SiriFleet) async -> SiriRead {
        guard fleet.hasHub else { return .refused(SiriWords.noHub) }
        return await fleet.read()
    }
}

/// **The fleet of Siri: the hub, read and written as a ping's button does** (`NeedPress.answer`): with this phone's key
/// copy for a press, which iOS lets a phrase read only on this phone while it is unlocked (each phrase asks for
/// `.requiresLocalDeviceAuthentication`, D6), a read of the hub for each phrase, and each write with its own request
/// number and this installation's label. **A write reads the hub again and goes only to what was read back**: the same
/// generation, and for an answer the same open card with the same title, agent and options; else it says why and
/// nothing goes. Nothing goes into the app's Outbox: a write that gets no answer is said so, and never sent again by
/// itself.
///
/// **The sample fleet** is the same with the sample's address, which the app answers itself (`SampleHub`): the reads are
/// the sample's data, and every write gets the sample's refusal, "Not sent: This is a sample.".
@MainActor final class SiriHub: SiriFleet {
    private let hub: URL?
    private let client: MobileClient
    private let key: () throws -> String?
    private weak var seen: (any SiriSeen)?
    private let names: AgentNames
    /// The reading of the last read, for the chats of its replies.
    private var last: (snapshot: MobileSnapshot, key: String?)?

    /// `hub`: nil on a phone with no hub. `client`: Siri's one client for the life of the app (`SiriApp.client`), or a
    /// check's. `seen`: the app's record of the replies that he saw. `names`: the book that the reading's roles go into
    /// (a check gives its own).
    init(hub: URL?, client: MobileClient, key: (() throws -> String?)? = nil,
         seen: (any SiriSeen)?, names: AgentNames = .shared) {
        self.hub = hub
        self.client = client
        self.key = key ?? {
            guard let hub else { return nil }
            if let perHub = try DeviceKey(hub: hub).pressKey() { return perHub }
            if MobileStore.legacyKeyMatches(hub) { return try DeviceKey().pressKey() }
            return nil
        }
        self.seen = seen
        self.names = names
    }

    var hasHub: Bool { hub != nil }

    func read() async -> SiriRead {
        guard let hub else { return .refused(SiriWords.noHub) }
        switch await snapshot() {
        case .failure(let refusal): return .refused(refusal.words)
        case .success(let read):
            last = read
            let snapshot = read.snapshot, features = Set(snapshot.ui_features ?? [])
            names.read(snapshot.agents.map { ($0.name, $0.title) })
            var reading = SiriReading()
            reading.db = snapshot.db
            reading.needs = MobileStore.newestFirst(snapshot.needs)
            reading.ownerTasks = MobileStore.ownerTasks(in: snapshot)
            reading.tasks = TalkTask.open(MobileStore.sorted(snapshot.tasks))
            reading.agents = snapshot.agents.map {
                SiriAgent(name: $0.name, title: $0.title, refuses: snapshot.chatUnavailableWords($0.name, features: features))
            }
            reading.unread = snapshot.agents.filter { seen?.isNewReply($0, hub: hub, db: snapshot.db) == true }
                .compactMap { agent in agent.last.map { SiriReply(agent: agent.name, ts: $0.ts, text: $0.preview) } }
                .sorted { $0.ts > $1.ts }
            return .reading(reading)
        }
    }

    /// Each reply's chat, side by side: its newest report, else the preview of the reading.
    func replies(_ unread: [SiriReply]) async -> [SiriReply] {
        guard let hub, let last else { return unread }
        let client = client, database = last.snapshot.db, key = last.key
        let found = await withTaskGroup(of: (Int, String?).self) { group in
            for (index, reply) in unread.enumerated() {
                group.addTask {
                    let page = try? await client.chat(at: hub, key: key, database: database, agent: reply.agent, since: nil)
                    return (index, page.flatMap { TalkReplies.last(in: $0.items) })
                }
            }
            var texts: [Int: String] = [:]
            for await (index, text) in group { texts[index] = text }
            return texts
        }
        return unread.enumerated().map { index, reply in
            var whole = reply
            if let text = found[index], !text.isEmpty {
                whole.text = text
                whole.whole = true
            }
            return whole
        }
    }

    func markRead(_ replies: [SiriReply]) {
        guard let hub, let last else { return }
        seen?.markRead(replies.map { ($0.agent, $0.ts) }, hub: hub, db: last.snapshot.db)
    }

    func say(_ words: String, to agent: String, read db: String) async -> TalkSent {
        await message(words, to: agent, read: db)
    }

    func work(_ words: String, read db: String) async -> TalkSent {
        await message(words, to: TalkSession.manager, read: db)
    }

    /// **An answer goes only to the card that was read back, still open, unchanged and taking a spoken answer**
    /// (`VoiceNote.answersByVoice`): one answered or gone meanwhile is "Already answered.", and one whose title, agent
    /// or options changed is not sent. **An option goes only where a ping's press would send it** (`NeedPress.refuses`),
    /// which is stricter than the app's own Send (`MobileStore.startsOnTheMac`): Siri, like a ping, shows no script of a
    /// door's card.
    func answer(_ card: OwnerNeed, _ press: MobileStore.WaitingPress, read db: String) async -> TalkSent {
        await write(read: db) { [hub] snapshot, installation in
            guard let hub else { return .failure(Refusal(words: SiriWords.noHub)) }
            guard let now = snapshot.needs.first(where: { $0.id == card.id }), now.isOpen else {
                return .failure(Refusal(words: SiriWords.answered))
            }
            guard now.shownTitle == card.shownTitle, now.by == card.by, now.choices == card.choices,
                  now.combines == card.combines else {
                return .failure(Refusal(words: SiriWords.changed))
            }
            guard VoiceNote.answersByVoice(now) else { return .failure(Refusal(words: TalkWords.never)) }
            switch press {
            case .option(let index):
                guard now.choices.indices.contains(index), !NeedPress.refuses(now, choice: index) else {
                    return .failure(Refusal(words: TalkWords.notSent))
                }
                return .success(PendingRequest(hub: hub, database: snapshot.db, client: installation, needID: now.id,
                                               choice: index, text: now.choices[index]))
            case .ticked(let indexes):
                guard now.combines, !indexes.isEmpty, indexes.allSatisfy(now.choices.indices.contains) else {
                    return .failure(Refusal(words: TalkWords.notSent))
                }
                return .success(PendingRequest(hub: hub, database: snapshot.db, client: installation, needID: now.id,
                                               choices: indexes, text: indexes.map { now.choices[$0] }.joined(separator: "; ")))
            case .words(let words, _):
                return Self.text(words).map {
                    PendingRequest(hub: hub, database: snapshot.db, client: installation, needID: now.id, text: $0)
                }
            }
        }
    }

    /// A message to the agent's chat, by the chat's rule (`MobileSnapshot.chatUnavailableWords`); with no direct chat on
    /// the hub (`MobileStore.supportsDirectChat`), only the Manager's, which takes it with no recipient.
    private func message(_ words: String, to agent: String, read db: String) async -> TalkSent {
        if TalkWords.neverGoes(words) { return .key }
        return await write(read: db) { [hub] snapshot, installation in
            let features = Set(snapshot.ui_features ?? [])
            guard let hub else { return .failure(Refusal(words: SiriWords.noHub)) }
            if let why = snapshot.chatUnavailableWords(agent, features: features) { return .failure(Refusal(words: why)) }
            return Self.text(words).map {
                PendingRequest(hub: hub, database: snapshot.db, client: installation,
                               recipient: MobileStore.supportsDirectChat(features) ? agent : nil, text: $0)
            }
        }
    }

    /// Words that may go, by the talk's own check of a write (`MobileStore.takesText`).
    private static func text(_ words: String) -> Result<String, Refusal> {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return MobileStore.takesText(text) ? .success(text) : .failure(Refusal(words: TalkWords.notSent))
    }

    /// **One write**: the hub read again, to the generation that was read back (`db`) or not at all, the request made
    /// from it, and its send, marked as spoken where the hub takes spoken words (owner feature `voice_notes`), and
    /// never as words of a live talk. A refusal says why in the words of a refused write of the app
    /// (`MobileError.notSentWords`); a send with no answer is `.lost`.
    private func write(read db: String, _ make: (MobileSnapshot, String) -> Result<PendingRequest, Refusal>) async -> TalkSent {
        let read: (snapshot: MobileSnapshot, key: String?)
        switch await snapshot() {
        case .failure(let refusal): return .refused(refusal.words)
        case .success(let done): read = done
        }
        guard read.snapshot.db == db else { return .refused(SiriWords.changed) }
        let request: PendingRequest
        switch make(read.snapshot, MobileStore.installationLabel()) {
        case .failure(let refusal): return .refused(refusal.words)
        case .success(let made): request = made
        }
        let spoken = Set(read.snapshot.ui_features ?? []).contains(VoiceNote.feature) ? true : nil
        do {
            _ = try await client.send(request, key: read.key, spoken: spoken, talk: false)
            return .sent(request.requestID)
        } catch let error as MobileError where error.isDefinitive {
            return .refused(error.notSentWords)
        } catch {
            return .lost
        }
    }

    /// This phone's key copy and the hub's compact read, or the words of why there is none.
    private func snapshot() async -> Result<(snapshot: MobileSnapshot, key: String?), Refusal> {
        guard let hub else { return .failure(Refusal(words: SiriWords.noHub)) }
        let key: String?
        do { key = try self.key() } catch { return .failure(Refusal(words: SiriWords.noKey)) }
        do {
            guard let read = try await client.snapshot(at: hub, key: key, database: nil, etag: nil) else {
                throw MobileError.invalidResponse
            }
            return .success((read.snapshot, key))
        } catch {
            return .failure(Refusal(words: (error as? MobileError ?? .noAnswer).localizedDescription))
        }
    }

    struct Refusal: Error {
        let words: String
    }
}

/// **The app's side of Siri**: the store that the app shows (it holds the sample, and the talk opens there), the
/// fleet of each phrase, and the talk that "Talk to Founderizer" opens.
@MainActor enum SiriApp {
    /// The store of the app's one window, from the app's start (`FleetMobileApp`).
    private(set) static weak var store: MobileStore?

    /// **Siri's one client for the life of the app**, and the sample's, which the app answers itself: a client holds a
    /// URL session, which a client for each phrase would leave open.
    static let client = MobileClient()
    static let sampleClient = MobileClient(answering: SampleHub.host, with: SampleHub.self)

    /// The app's store, at its start, and the agents of the reading that it kept.
    static func keep(_ store: MobileStore) {
        self.store = store
        agentsRead(store.agents)
    }

    /// The agents' names and roles that Siri knows for "Message Nova in Founderizer" (`SiriAgentQuery`).
    private static var told: [String]?

    /// **A reading of the store with other agents' names or roles** (`MobileStore.snapshot`): Siri learns them, once for
    /// each change. The app that hosts the unit tests tells it nothing.
    static func agentsRead(_ agents: [MobileAgent]) {
        let names = agents.map { "\($0.name)\n\($0.title ?? "")" }
        guard !MobileStore.hostsTests, names != told else { return }
        told = names
        SiriShortcuts.updateAppShortcutParameters()
    }

    /// **The fleet of a phrase**: the sample while the app shows it, else the hub that the app reads, or none. A reply
    /// is new by the chats' own rule and record (`MobileStore.isNewReply`). The app makes its store before any phrase
    /// runs (`FleetMobileApp.init`), so a phone with no store is one that the app does not know yet.
    static func fleet() -> any SiriFleet {
        guard let store else { return SiriHub(hub: nil, client: client, seen: nil) }
        if store.sample { return SiriHub(hub: store.hub, client: sampleClient, key: { nil }, seen: store) }
        return SiriHub(hub: store.hasNoHub ? nil : store.hub, client: client,
                       key: { try store.activePressKey() }, seen: store)
    }

    /// The agents that "Which agent?" knows, from the reading that the app holds (the sample's in the sample).
    static var agents: [(name: String, title: String?)] { (store?.agents ?? []).map { ($0.name, $0.title) } }

    /// **"Talk to Founderizer"**: the Manager's chat, and over it the talk with the Manager (element 7) where the chat's
    /// own Talk button stands (`TalkSession.shows`). The words of why nothing opens, or nil.
    ///
    /// **A talk is set only where it can show** (fix round 1, A3): never while something stands over the app's pages (a
    /// sheet, Quick Look, a picker, the file importer, a chat's own talk), which the window's root presents, and never
    /// while a talk runs. A talk that Siri set and that never showed is dropped at the next phrase, so no phrase waits
    /// behind it.
    static func openTalk() -> String? {
        guard let store, !store.hasNoHub else { return SiriWords.noHub }
        let talk = SiriTalk.shared
        if talk.session != nil, !talk.shown { talk.session = nil }
        guard !store.talkKeeps, talk.session == nil, VoiceNotes.shared.idle else { return nil }
        guard !screenCovered else { return SiriWords.closeFirst }
        store.tab = .chats
        store.chatRoute = [.chat(TalkSession.manager)]
        if TalkSession.shows(features: store.features, phoneReady: VoiceNote.phoneReady,
                             canChat: store.canChat(with: TalkSession.manager)) {
            talk.shown = false
            talk.session = .make(for: TalkSession.manager, in: store)
        }
        return nil
    }

    /// Something stands over the app's pages: the root of a window presents a view (UIKit presents every sheet and
    /// full-screen cover of SwiftUI, Quick Look and the pickers there).
    private static var screenCovered: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .contains { $0.rootViewController?.presentedViewController != nil }
    }
}

/// The talk that Siri opened, which the app's window shows over its pages (`FleetMobileApp`) until it ends; `shown`:
/// its screen appeared.
@MainActor @Observable final class SiriTalk {
    static let shared = SiriTalk()
    var session: TalkSession?
    @ObservationIgnored var shown = false
}
