import FleetCore
import Foundation

/// **The agent's reply to his words of a talk, in its chat** (`TalkSession`): the report that names his message; and
/// the reports that name none (the Manager's replies name his message only when it says so) only once the turn that
/// took his words is over (`ChatWaiting.turnIsOver`): all of them after his message, in their order, so that no one of
/// them is read alone in the reply's place (the cut at 60 words and "More is in the chat." keep it short). Until then it
/// waits for one that names it, so that a word of the turn before is not read as the answer. A report that the agent wrote first
/// (`pushed`) answers nothing, and neither does one before his message or one that names another. Nothing while the
/// chat's read has not brought his message yet. A turn that ended with no report at all is over.
enum TalkReplies {
    /// **The agent's newest reply in its chat**: the words of its last report, which the talk reads again and Siri reads
    /// for "Read Founderizer" (`SiriHub.replies`).
    static func last(in items: [MobileChatItem]) -> String? { items.last { $0.kind == .report }?.text }

    static func reply(to request: UUID, in items: [MobileChatItem], turnEndedAfter: Double?) -> TalkReply {
        let id = request.uuidString
        guard let mine = items.last(where: { $0.kind == .message && $0.key.caseInsensitiveCompare(id) == .orderedSame })
        else { return .waiting }
        let replies = items.filter { $0.kind == .report && !$0.isPushed }
        if let named = replies.first(where: { $0.in_reply_to?.caseInsensitiveCompare(id) == .orderedSame }) {
            return .reply(named.text)
        }
        guard ChatWaiting.turnIsOver(sent: mine.ts, turnEndedAfter: turnEndedAfter) else { return .waiting }
        // (in the chat's own order, which the store keeps by time)
        let after = replies.filter { $0.in_reply_to == nil && $0.ts >= mine.ts }
        return after.isEmpty ? .over : .reply(after.map(\.text).joined(separator: "\n\n"))
    }
}

extension TalkTask {
    /// **The open tasks of a reading, as a talk and Siri name them**: each one that has not ended, and whether its
    /// agent works on it now.
    static func open(_ heads: [MobileTaskHead]) -> [TalkTask] {
        heads.filter { !$0.isTerminal }.map {
            TalkTask(id: $0.id, title: $0.title, agent: $0.owner, works: $0.state == "working" && $0.works != false)
        }
    }
}

/// **The fleet of a talk is the store**: its reading, and its writes through the Outbox (`MobileStore.talkWrite`).
extension MobileStore: TalkFleet {
    var talkNeeds: [OwnerNeed] { openNeeds }
    var talkOwnerTasks: [(title: String, words: String)] { ownerTasks.map { ($0.title, $0.words) } }
    var talkTasks: [TalkTask] { TalkTask.open(openTasks) }

    func lastReply(of agent: String) -> String? { TalkReplies.last(in: items(for: agent)) }

    /// The reply in the agent's chat; and **a wait that is not the agent's work ends the wait in the chat's own words**:
    /// its usage limit, or a server that does not answer (`ChatWaiting`).
    func reply(to request: UUID, from agent: String) -> TalkReply {
        let entry = self.agent(agent)
        let read = TalkReplies.reply(to: request, in: items(for: agent), turnEndedAfter: entry?.turn_ended_after)
        guard read == .waiting, showsCurrent, let entry, let snapshot,
              let line = ChatWaiting.of(agent: agent, pending: .waiting, sending: false, limit: entry.limit,
                                        offline: !entry.helperIsRecent(serverTime: snapshot.time)
                                            || entry.chat_undelivered == true,
                                        until: { comingTime($0, now: self.hubNow) }), !line.moving
        else { return read }
        return .blocked(line.detail ?? line.says)
    }

    /// The hub answers: no read of it failed.
    var reachable: Bool { readError == nil }

    func say(_ words: String, to agent: String, talk: Bool) async -> TalkSent {
        await talkWrite(words, to: agent, talk: talk)
    }

    /// New work goes to the Manager's chat, as the phone's goal does.
    func work(_ words: String, talk: Bool) async -> TalkSent {
        await talkWrite(words, to: TalkSession.manager, talk: talk)
    }

    func answer(_ need: Int, _ press: MobileStore.WaitingPress) async -> TalkSent {
        guard let card = openNeeds.first(where: { $0.id == need }) else { return .refused(TalkWords.notSent) }
        switch press {
        case .option(let index):
            guard card.choices.indices.contains(index) else { return .refused(TalkWords.notSent) }
            return await talkWrite(card.choices[index], to: card.by, needID: need, choice: index)
        case .ticked(let indexes):
            guard indexes.allSatisfy(card.choices.indices.contains) else { return .refused(TalkWords.notSent) }
            return await talkWrite(indexes.map { card.choices[$0] }.joined(separator: "; "), to: card.by,
                                   needID: need, choices: indexes)
        case .words(let words, _):
            return await talkWrite(words, to: card.by, needID: need)
        }
    }

    func control(_ task: Int, _ action: ControlAction) async -> TalkSent {
        await talkWrite("", to: TalkSession.manager, command: .control(task: task, action: action))
    }

    func keep(_ talk: TalkSession?) { keepTalk(talk) }
}

/// **The talk of the sample fleet** (App Review, guideline 2.5.4: the background sound needs a feature that a reviewer
/// can use): the same talk with no hub. It reads the sample through the store, as every page does, so the phone's
/// own answers come from the sample. **No write goes anywhere**: his words get one short reply from the sample's own
/// data, the agent's newest reply in its chat, after a short wait with the soft sound; an answer, new work, a Pause or a
/// Stop gets the sample's refusal after his yes, "Not sent: This is a sample.", as every write of the sample does.
@MainActor final class SampleTalk: TalkFleet {
    private let store: MobileStore
    /// How long the sample's agent takes to answer.
    private let after: TimeInterval
    private let now: () -> Date
    private var asked: [UUID: Date] = [:]

    init(store: MobileStore, after: TimeInterval = 2.5, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.after = after
        self.now = now
    }

    var talkNeeds: [OwnerNeed] { store.talkNeeds }
    var talkOwnerTasks: [(title: String, words: String)] { store.talkOwnerTasks }
    var talkTasks: [TalkTask] { store.talkTasks }
    func lastReply(of agent: String) -> String? { store.lastReply(of: agent) }
    var reachable: Bool { true }

    func reply(to request: UUID, from agent: String) -> TalkReply {
        guard let at = asked[request], now().timeIntervalSince(at) >= after else { return .waiting }
        asked[request] = nil
        return .reply(store.lastReply(of: agent) ?? store.agent(agent)?.last?.preview ?? TalkWords.noReply)
    }

    func say(_ words: String, to agent: String, talk: Bool) async -> TalkSent {
        if KeyInText.contains(words) { return .key }
        let request = UUID()
        asked[request] = now()
        return .sent(request)
    }

    func work(_ words: String, talk: Bool) async -> TalkSent { .refused(Self.refusal) }
    func answer(_ need: Int, _ press: MobileStore.WaitingPress) async -> TalkSent { .refused(Self.refusal) }
    func control(_ task: Int, _ action: ControlAction) async -> TalkSent { .refused(Self.refusal) }
    /// The talk of the sample keeps the app's reads too, with the same bounds while the screen is locked.
    func keep(_ talk: TalkSession?) { store.keep(talk) }

    /// "Not sent: This is a sample.", the words of every write of the sample.
    static var refusal: String { MobileError.notSent(HubRefusal(status: 409, hubWords: SampleHub.refusal)) }
}
