import FleetCore
import Foundation
import Synchronization
import Testing
@testable import FleetMobile

/// **Siri's phrases** (element 9; the owner's yes of 25 November 2026, D5, D6 and D7): what each phrase says and what
/// it sends, with a stand-in fleet and stand-in questions, so the checks need no Siri. What the hub gets is checked
/// with a hub of the checks' own (`SiriCheckHub`), and the sample with the app's own sample. Each check names agents by
/// a book of its own, where the Manager is "Office Manager" and Studio "Design Studio", which no other suite gives.
@MainActor @Suite("Siri's phrases")
struct SiriTests {

    /// The bug that this stops: a card read without its agent or its options, a key request read as one that takes a
    /// spoken answer, card lines that are not the drawn ones ("Manager · say ...", "Studio · on your iPhone"), or words
    /// beside the card that tell him to say an option when the phrase has ended and nothing listens.
    @Test("what needs me: the count and the next step, each item with its agent and its options, the card's lines as drawn")
    func whatNeedsMe() async throws {
        let fleet = SiriStandIn()
        fleet.reading.needs = [try Self.card(1),
                               try Self.card(2, by: "studio", title: "A Stripe key for the refunds tool", options: [],
                                             ["kind": "secret", "voice": true])]
        let said = await SiriTurn.needs(fleet, names: Self.book())
        #expect(said.shown == "2 things need you. To answer one, say “Answer Founderizer”.")
        #expect(said.lines == [
            SiriLine(title: "Move the analytics export to another machine?", small: "Office Manager · say “Move it” or “Wait”"),
            SiriLine(title: "A Stripe key for the refunds tool", small: "Design Studio · on your iPhone"),
        ])
        #expect(said.words == "2 things need you. From Office Manager: Move the analytics export to another machine? "
                    + "Say “Move it” or “Wait”. From Design Studio: A Stripe key for the refunds tool. On your iPhone. "
                    + "To answer one, say “Answer Founderizer”.")
        #expect(fleet.writes == 0)
        let none = SiriStandIn()
        #expect(await SiriTurn.needs(none, names: Self.book()).words == SiriWords.nothing)
        // a card that takes no spoken answer has no next step to say
        let keyOnly = SiriStandIn()
        keyOnly.reading.needs = [fleet.reading.needs[1]]
        #expect(await SiriTurn.needs(keyOnly, names: Self.book()).shown == "1 thing needs you.")
    }

    /// The bug that this stops: a key request, a sign-in or a grant that a hub marked for voice by mistake, answered by
    /// a sentence that Siri heard; the never-list holds on the phone too (`VoiceNote.answersByVoice`).
    @Test("a card of the never-list is named and never answered by voice", arguments: [
        ["kind": "secret", "voice": true], ["kind": "takeover", "voice": true],
        ["voice": true, "give": ["agent": "nova", "level": "write", "repos": ["example/shop"]] as [String: any Sendable]],
    ] as [[String: any Sendable]])
    func neverList(fields: [String: any Sendable]) async throws {
        let fleet = SiriStandIn(), asks = SiriAnswers()
        asks.said = ["Move it"]
        fleet.reading.needs = [try Self.card(4, fields)]
        let said = try await SiriTurn.answer(fleet, asks: asks, names: Self.book())
        #expect(said.words == TalkWords.never && asks.questions.isEmpty && asks.backs.isEmpty && fleet.writes == 0)
        #expect(await SiriTurn.needs(fleet, names: Self.book()).lines.first?.small == "Office Manager · on your iPhone")
    }

    /// The bug that this stops: a card that the hub keeps from voice (money, or a hub before `voice`) answered because
    /// it has options that a voice can say.
    @Test("a card whose voice is not true takes no spoken answer")
    func voiceNotTrue() async throws {
        let fleet = SiriStandIn(), asks = SiriAnswers()
        asks.said = ["Move it"]
        fleet.reading.needs = [try Self.card(5, ["voice": false]), try Self.card(6, [:])]
        let said = try await SiriTurn.answer(fleet, asks: asks, names: Self.book())
        #expect(said.words == SiriWords.noVoice && asks.questions.isEmpty && fleet.writes == 0)
        #expect(await SiriTurn.needs(fleet, names: Self.book()).lines.map(\.small)
                    == ["Office Manager · on your iPhone", "Office Manager · on your iPhone"])
    }

    /// The bug that this stops: a message, new work or an answer that goes when he said no, or that goes without being
    /// read back, while no screen shows the words; or an answer read back with no word of the card that it goes to.
    @Test("a message, new work and an answer are read back, the answer with its card's title, and nothing goes without his yes")
    func noYesNoWrite() async throws {
        let fleet = SiriStandIn(), asks = SiriAnswers()
        fleet.reading.needs = [try Self.card(1)]
        fleet.reading.agents = [SiriAgent(name: "nova", title: nil, refuses: nil),
                                SiriAgent(name: "manager", title: "Office Manager", refuses: nil)]
        asks.saysYes = false
        asks.said = ["Move it"]
        asks.agents = ["nova"]
        let names = Self.book()
        #expect(try await SiriTurn.message(to: nil, words: "Is the sale ready?", fleet, asks: asks, names: names).words
                    == SiriWords.notSent)
        #expect(try await SiriTurn.work(words: "Write the April report", fleet, asks: asks, names: names).words
                    == SiriWords.notSent)
        #expect(try await SiriTurn.answer(fleet, asks: asks, names: names).words == SiriWords.notSent)
        #expect(fleet.writes == 0)
        #expect(asks.backs == ["Send to Nova: “Is the sale ready?”?",
                               "New work for Office Manager: “Write the April report”?",
                               "Answer Office Manager's question “Move the analytics export to another machine?” with “Move it”?"])
        #expect(asks.questions.last == "Your answer to “Move the analytics export to another machine?”? Say “Move it” or “Wait”.")

        asks.saysYes = true
        asks.said = ["Wait"]
        #expect(try await SiriTurn.answer(fleet, asks: asks, names: names).words == TalkWords.sent)
        #expect(fleet.answers.map { $0.press } == [.option(1)] && fleet.answers.map { $0.card.id } == [1])
    }

    /// The bug that this stops: a password, a card number or a key that he says, sent to an agent's chat or a card as
    /// words; or a read-back of it, which would say it aloud.
    @Test("words that sound like a key are never read back and never sent")
    func keyNeverSent() async throws {
        let fleet = SiriStandIn(), asks = SiriAnswers()
        fleet.reading.needs = [try Self.card(1)]
        fleet.reading.agents = [SiriAgent(name: "nova", title: nil, refuses: nil),
                                SiriAgent(name: "manager", title: nil, refuses: nil)]
        let names = Self.book()
        #expect(try await SiriTurn.message(to: "nova", words: "my password is hunter22", fleet, asks: asks,
                                           names: names).words == TalkWords.key)
        #expect(try await SiriTurn.work(words: "pay with 4242 4242 4242 4242", fleet, asks: asks, names: names).words
                    == TalkWords.key)
        asks.said = ["the code is 482 913"]
        #expect(try await SiriTurn.answer(fleet, asks: asks, names: names).words == TalkWords.key)
        #expect(asks.backs.isEmpty && fleet.writes == 0)
    }

    /// The bug that this stops: the first card answered whatever he named (`cards[0]`), when two take a spoken answer.
    @Test("the card that his words name, by its place or its words, is the one answered", arguments: [
        "the second one", "the spring sale email",
    ])
    func pickTheSecond(pick: String) async throws {
        let fleet = SiriStandIn(), asks = SiriAnswers()
        fleet.reading.needs = [try Self.card(1), try Self.card(2, title: "Send the spring sale email on Monday?",
                                                               options: ["Send it", "Not yet"])]
        asks.picks = [pick]
        asks.said = ["Send it"]
        #expect(try await SiriTurn.answer(fleet, asks: asks, names: Self.book()).words == TalkWords.sent)
        #expect(fleet.answers.map { $0.card.id } == [2] && fleet.answers.map { $0.press } == [.option(0)])
        #expect(asks.backs == ["Answer Office Manager's question “Send the spring sale email on Monday?” with “Send it”?"])
    }

    /// The bug that this stops: a guess. An item that his words do not name, answered all the same; or a word that only
    /// begins an option ("move") sent as that option, where he may have meant something else.
    @Test("an item that his words do not name is no choice, and an option is never guessed")
    func notGuessed() async throws {
        let fleet = SiriStandIn(), asks = SiriAnswers()
        let names = Self.book()
        fleet.reading.needs = [try Self.card(1), try Self.card(2, title: "Send the spring sale email on Monday?",
                                                               options: ["Send it", "Not yet"])]
        asks.picks = ["the blue one"]
        asks.said = ["Move it"]
        #expect(try await SiriTurn.answer(fleet, asks: asks, names: names).words == SiriWords.notSent)
        #expect(asks.questions == [TalkWords.which(["Move the analytics export to another machine?",
                                                    "Send the spring sale email on Monday?"])])
        #expect(asks.backs.isEmpty && fleet.writes == 0)

        let one = SiriStandIn(), again = SiriAnswers()
        one.reading.needs = [try Self.card(1)]
        again.said = ["move"]
        #expect(try await SiriTurn.answer(one, asks: again, names: names).words == TalkWords.sent)
        #expect(again.backs == ["Answer Office Manager's question “Move the analytics export to another machine?” with “move”?"])
        #expect(one.answers.map { $0.press } == [.words("move", files: [])])
    }

    /// The bug that this stops: Siri that asks "Which agent?" and his words on a phone that is in no fleet, and only
    /// then says why nothing can go; or a read of the built-in address, which names no hub.
    @Test("a phone with no hub says so first and does nothing else")
    func noHub() async throws {
        let fleet = SiriStandIn(), asks = SiriAnswers()
        fleet.hasHub = false
        let names = Self.book()
        var said = [await SiriTurn.needs(fleet, names: names), await SiriTurn.running(fleet, names: names),
                    await SiriTurn.replies(fleet, names: names)]
        said.append(try await SiriTurn.answer(fleet, asks: asks, names: names))
        said.append(try await SiriTurn.message(to: nil, words: nil, fleet, asks: asks, names: names))
        said.append(try await SiriTurn.work(words: nil, fleet, asks: asks, names: names))
        #expect(said.allSatisfy { $0.words == SiriWords.noHub && $0.lines.isEmpty })
        #expect(fleet.reads == 0 && asks.questions.isEmpty && asks.backs.isEmpty && fleet.writes == 0)
        #expect(!SiriHub(hub: nil, client: SiriApp.client, key: { nil }, seen: nil, names: AgentNames()).hasHub)
    }

    /// The bug that this stops: a reviewer who asks Siri in the sample and hears nothing; or a write of the sample that
    /// goes anywhere (App Review: the sample is the demo, and every write there says "Not sent: This is a sample.").
    @Test("the sample answers from its data and refuses every write", .timeLimit(.minutes(1)))
    func sampleRefuses() async throws {
        let names = AgentNames()
        let sample = SiriHub(hub: SampleHub.address, client: SiriApp.sampleClient, key: { nil }, seen: nil, names: names)
        let needs = await SiriTurn.needs(sample, names: names)
        #expect(needs.lines.map(\.title) == ["Send the spring sale email on Monday?", "Refund an order from 45 days ago?"])
        #expect(needs.lines.last?.small.hasSuffix(SiriWords.onPhone) == true)
        let asks = SiriAnswers()
        asks.said = ["Send it on Monday"]
        #expect(try await SiriTurn.answer(sample, asks: asks, names: names).words == SampleTalk.refusal)
        #expect(try await SiriTurn.message(to: "wren", words: "Is the sale ready?", sample, asks: asks,
                                           names: names).words == SampleTalk.refusal)
        #expect(try await SiriTurn.work(words: "Plan the summer sale", sample, asks: asks, names: names).words
                    == SampleTalk.refusal)
        #expect(asks.backs.count == 3)
    }

    /// The bug that this stops: three long replies read whole, minutes of speech (D7); or a reply cut with no word that
    /// more is in the chat, a fourth reply left out with none, or the hub's cut preview read as if it were the reply.
    @Test("the replies are cut short, newest first, with More is in the chat. where more waits")
    func repliesCut() async throws {
        let sentence = "The checkout fix is live on the shop and every test order went through on the phone."
        let long = Array(repeating: sentence, count: 6).joined(separator: " ")
        let names = Self.book()

        let one = SiriStandIn()
        one.reading.unread = [SiriReply(agent: "nova", ts: 300, text: "Done.")]
        one.whole = ["nova": long]
        #expect(await SiriTurn.replies(one, names: names).words
                    == "Nova: " + Array(repeating: sentence, count: 3).joined(separator: " ") + " " + TalkWords.more)

        let four = SiriStandIn()
        four.reading.unread = ["nova", "studio", "manager", "theo"].enumerated().map {
            SiriReply(agent: $0.element, ts: Double(400 - $0.offset), text: "Done.")
        }
        #expect(await SiriTurn.replies(four, names: names).words
                    == "Nova: Done. Design Studio: Done. Office Manager: Done. " + TalkWords.more)
        #expect(four.marked.map(\.agent) == ["nova", "studio", "manager"])

        let short = SiriStandIn()
        short.reading.unread = [SiriReply(agent: "nova", ts: 300, text: "Done. The backups ran at three.")]
        #expect(await SiriTurn.replies(short, names: names).words == "Nova: Done. The backups ran at three.")
        #expect(await SiriTurn.replies(SiriStandIn(), names: names).words == SiriWords.noReply)

        // a reply whose chat did not answer is the reading's preview, which the hub cuts
        let preview = SiriStandIn()
        preview.reading.unread = [SiriReply(agent: "nova", ts: 300, text: "The sale is ready. The banner is")]
        preview.unreadable = ["nova"]
        #expect(await SiriTurn.replies(preview, names: names).words
                    == "Nova: The sale is ready. The banner is. " + TalkWords.more)
    }

    /// The bug that this stops: a reply of which Siri said nothing (all code, a table or links) taken as read, so that
    /// Chats no longer marks it new and he never sees it.
    @Test("only the replies of which Siri said words are seen")
    func onlySaidRepliesAreSeen() async throws {
        let fleet = SiriStandIn()
        fleet.reading.unread = [SiriReply(agent: "nova", ts: 300, text: "```\nrm -rf build\n```"),
                                SiriReply(agent: "studio", ts: 200, text: "Done.")]
        #expect(await SiriTurn.replies(fleet, names: Self.book()).words == "Design Studio: Done. " + TalkWords.more)
        #expect(fleet.marked.map(\.agent) == ["studio"])
    }

    /// The bug that this stops: "Answer Founderizer" that says "Nothing needs you" while "What needs me" says that one
    /// thing needs him: a task that only he can move ("Stop not confirmed") waits in Needs you, on the screen.
    @Test("with no card and one task that only he can move, Answer says where it waits")
    func answerWithOnlyATask() async throws {
        let fleet = SiriStandIn(), asks = SiriAnswers()
        fleet.reading.ownerTasks = [MobileStore.OwnerTask(id: 3, title: "Fix the checkout error on iPhone", owner: "theo",
                                                          words: "Stop not confirmed", symbol: "exclamationmark.circle")]
        #expect(try await SiriTurn.answer(fleet, asks: asks, names: Self.book()).words == TalkWords.never)
        #expect(await SiriTurn.needs(fleet, names: Self.book()).shown == "1 thing needs you.")
        #expect(asks.questions.isEmpty && fleet.writes == 0)
    }

    // MARK: Helpers

    /// A book of names of the checks' own.
    static func book() -> AgentNames {
        let names = AgentNames()
        names.read([("manager", "Office Manager"), ("studio", "Design Studio")])
        return names
    }

    static func card(_ id: Int, by agent: String = "manager", title: String = "Move the analytics export to another machine?",
                     options: [String] = ["Move it", "Wait"], _ fields: [String: any Sendable] = ["voice": true]) throws -> OwnerNeed {
        var all: [String: Any] = ["id": id, "by": agent, "title": title, "why": "", "todo": "", "raised": 1_800_000_000 - id,
                                  "answer": NSNull(), "answered": NSNull(), "options": options]
        all.merge(fields) { _, new in new }
        return try JSONDecoder().decode(OwnerNeed.self, from: JSONSerialization.data(withJSONObject: all))
    }
}

/// **What a hub gets from Siri**: its messages, as spoken words and never as words of a live talk, to the agent that he
/// named or to the Manager; an answer to the card that he heard read back, and to no other; what needs him, counted as
/// the app counts; and the replies that he has not read, by the app's own record, with their whole words.
@MainActor @Suite("Siri's writes to a hub", .serialized, .sharedPhoneState)
struct SiriHubTests {
    /// The bug that this stops: Siri's message marked as a talk's (the hub would ask the agent for a reply to read
    /// aloud that nobody hears), not marked as spoken (the agent would not know that a word can be wrong), sent to the
    /// Manager in place of the agent that he named, or new work that goes to another agent.
    @Test("a message goes to the named agent and new work to the Manager, spoken and not as a talk",
          .timeLimit(.minutes(1)))
    func messagesAreSpoken() async throws {
        SiriCheckHub.reset()
        let names = AgentNames(), asks = SiriAnswers()
        let hub = try Self.hub(names: names)
        #expect(try await SiriTurn.message(to: "nova", words: "Is the sale ready?", hub, asks: asks, names: names).words
                    == TalkWords.sent)
        #expect(try await SiriTurn.work(words: "Write the April report", hub, asks: asks, names: names).words
                    == TalkWords.sent)
        let bodies = SiriCheckHub.bodies("/ui/messages")
        try #require(bodies.count == 2)
        #expect(bodies.map { $0["recipient"] as? String } == ["nova", "manager"])
        #expect(bodies.map { $0["text"] as? String } == ["Is the sale ready?", "Write the April report"])
        #expect(bodies.allSatisfy { $0["spoken"] as? Bool == true && $0["talk"] == nil })
    }

    /// The bug that this stops: an answer that goes to a card other than the one read back, or after the hub changed
    /// between the read-back and his yes: a restore that made the option "Delete", a card whose words changed, or one
    /// that was answered meanwhile on the Mac. Also an option sent as words, or words as an option.
    @Test("an answer goes to the card that was read back, and not after the hub or the card changed",
          .timeLimit(.minutes(1)))
    func answerFollowsTheReadBack() async throws {
        SiriCheckHub.reset()
        let names = AgentNames()
        let hub = try Self.hub(names: names)
        let asks = SiriAnswers()
        asks.said = ["Approve it", "Not before Friday"]
        #expect(try await SiriTurn.answer(hub, asks: asks, names: names).words == TalkWords.sent)
        #expect(try await SiriTurn.answer(hub, asks: asks, names: names).words == TalkWords.sent)
        #expect(asks.backs.first == "Answer Manager's question “Any notes for the April report?” with “Approve it”?")
        let bodies = SiriCheckHub.bodies("/ui/needs/\(SiriCheckHub.card)")
        try #require(bodies.count == 2)
        #expect(bodies[0]["choice"] as? Int == 0 && bodies[0]["answer"] == nil && bodies[0]["db"] as? String == "gen-siri")
        #expect(bodies[1]["answer"] as? String == "Not before Friday" && bodies[1]["choice"] == nil)

        for (edition, words) in [(1, SiriWords.changed), (2, SiriWords.changed), (3, SiriWords.answered)] {
            SiriCheckHub.reset()
            let changing = SiriAnswers()
            changing.said = ["Approve it"]
            changing.onYes = { SiriCheckHub.edition.withLock { $0 = edition } }
            #expect(try await SiriTurn.answer(hub, asks: changing, names: names).words == words, "edition \(edition)")
            #expect(SiriCheckHub.bodies("/ui/needs/\(SiriCheckHub.card)").isEmpty, "edition \(edition)")
        }
    }

    /// The bug that this stops: Siri that says "Nothing needs you" while the app's icon says 1, because a task that only
    /// he can move ("Stop not confirmed") is no card.
    @Test("what needs me counts the cards and the tasks that only he can move, as the tab does", .timeLimit(.minutes(1)))
    func countsAsTheTab() async throws {
        SiriCheckHub.reset()
        let names = AgentNames()
        let said = await SiriTurn.needs(try Self.hub(names: names), names: names)
        #expect(said.words.hasPrefix("3 things need you. "))
        #expect(said.lines.map(\.title) == ["Any notes for the April report?", "Refund the order?",
                                            "Fix the checkout error on iPhone"])
        #expect(said.lines.last?.small == "Theo · Stop not confirmed")
    }

    /// The bug that this stops: a reply that he saw read again, his own message read as a reply, the oldest reply
    /// first, the cut preview read when its chat has the whole words, the same replies read at a second "Read
    /// Founderizer", or replies of another hub generation called new by an old record.
    @Test("the replies that he has not read, by the app's own record, newest first, whole, and seen once read",
          .timeLimit(.minutes(1)))
    func unreadReplies() async throws {
        SiriCheckHub.reset()
        let address = try MobileClient.address(SiriCheckHub.address)
        let (store, suite) = Self.store(seen: ["manager": 150, "theo": 100],
                                        place: MobileStore.seenPlace(address, SiriCheckHub.database))
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let hub = try Self.hub(names: AgentNames(), seen: store)
        guard case .reading(let reading) = await hub.read() else { Issue.record("no reading"); return }
        #expect(reading.unread.map(\.agent) == ["nova", "theo"])
        let whole = await hub.replies(reading.unread)
        #expect(whole.map(\.text) == ["The sale is ready. The banner is live on the shop.", "Fixed"])
        #expect(whole.map(\.whole) == [true, true])

        #expect(await SiriTurn.replies(hub, names: AgentNames()).words
                    == "Nova: The sale is ready. The banner is live on the shop. Theo: Fixed.")
        #expect(await SiriTurn.replies(hub, names: AgentNames()).words == SiriWords.noReply)

        // the record kept what Siri read, in the store's own place for it
        let kept = UserDefaults(suiteName: suite)?.dictionary(forKey: "mobileRepliesSeen")?["seen"] as? [String: Double]
        #expect(kept == ["manager": 150, "nova": 300, "theo": 200])

        let (other, otherSuite) = Self.store(seen: [:], place: MobileStore.seenPlace(address, "gen-older"))
        defer { UserDefaults().removePersistentDomain(forName: otherSuite) }
        let otherHub = try Self.hub(names: AgentNames(), seen: other)
        guard case .reading(let elsewhere) = await otherHub.read() else {
            Issue.record("no reading"); return
        }
        #expect(elsewhere.unread.isEmpty)
    }

    /// Siri's fleet over the checks' hub, with no key.
    static func hub(names: AgentNames, seen: (any SiriSeen)? = nil) throws -> SiriHub {
        SiriHub(hub: try MobileClient.address(SiriCheckHub.address),
                client: MobileClient(answering: SiriCheckHub.host, with: SiriCheckHub.self), key: { nil },
                seen: seen, names: names)
    }

    /// A store of the app whose record of the replies that he saw is `seen`, of `place`, kept in a suite of settings of
    /// the check's own (its name comes back, for its removal at the check's end): no check writes the app's real record,
    /// which other suites read while they run beside this one.
    static func store(seen: [String: Double], place: String) -> (MobileStore, String) {
        let suite = "siri-check-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.set(["context": place, "seen": seen], forKey: "mobileRepliesSeen")
        return (MobileStore(seenDefaults: defaults), suite)
    }
}

/// **The questions of Siri, answered by a check**: what he says to each, and his yes or no to each read-back. A question
/// with no answer left ends the dialog, as he does when he says nothing. `onYes`: what happens while Siri waits for his
/// yes (the hub changes).
@MainActor final class SiriAnswers: SiriAsks {
    var picks: [String] = []
    var said: [String] = []
    var agents: [String] = []
    var saysYes = true
    var onYes: (() -> Void)?
    private(set) var questions: [String] = []
    private(set) var backs: [String] = []

    struct Ended: Error {}

    func which(_ question: String) async throws -> String { try Self.next(question, &picks, into: &questions) }
    func words(_ question: String) async throws -> String { try Self.next(question, &said, into: &questions) }
    func agent(_ question: String) async throws -> String { try Self.next(question, &agents, into: &questions) }
    func yes(_ question: String) async -> Bool {
        backs.append(question)
        onYes?()
        return saysYes
    }

    private static func next(_ question: String, _ answers: inout [String], into asked: inout [String]) throws -> String {
        asked.append(question)
        guard !answers.isEmpty else { throw Ended() }
        return answers.removeFirst()
    }
}

/// **A fleet of a check for Siri**: its reading, and each write that it took.
@MainActor final class SiriStandIn: SiriFleet {
    var hasHub = true
    var reading = SiriReading()
    var outcome: TalkSent = .sent(UUID())
    /// The whole words of a reply, by its agent; and the agents whose chat does not answer.
    var whole: [String: String] = [:]
    var unreadable: Set<String> = []
    private(set) var reads = 0
    private(set) var marked: [SiriReply] = []
    private(set) var said: [(words: String, agent: String)] = []
    private(set) var works: [String] = []
    private(set) var answers: [(card: OwnerNeed, press: MobileStore.WaitingPress)] = []
    var writes: Int { said.count + works.count + answers.count }

    func read() async -> SiriRead {
        reads += 1
        return .reading(reading)
    }

    func replies(_ unread: [SiriReply]) async -> [SiriReply] {
        unread.map { reply in
            var full = reply
            guard !unreadable.contains(reply.agent) else { return full }
            full.text = whole[reply.agent] ?? reply.text
            full.whole = true
            return full
        }
    }

    func markRead(_ replies: [SiriReply]) { marked += replies }

    func say(_ words: String, to agent: String, read db: String) async -> TalkSent {
        said.append((words, agent))
        return outcome
    }

    func work(_ words: String, read db: String) async -> TalkSent {
        works.append(words)
        return outcome
    }

    func answer(_ card: OwnerNeed, _ press: MobileStore.WaitingPress, read db: String) async -> TalkSent {
        answers.append((card, press))
        return outcome
    }
}

/// **A hub of the checks for Siri**: the Manager, Nova, Theo and Iris, the last line of each (the Manager's reply that
/// he saw, Nova's reply that he did not, Theo's reply, and Iris's line that is his own message), Nova's and Theo's
/// chats, a card that takes a spoken answer and one that does not, Theo's task with a stop that its helper did not
/// confirm, and a receipt for each message and answer. `edition`: 1, the card's words changed; 2, the hub was restored
/// (another generation); 3, the card was answered. Its address is under `.invalid`, which no network has: only this
/// protocol answers it.
final class SiriCheckHub: URLProtocol {
    static let host = "siri-check.founderizer.invalid"
    static let address = "http://\(host)"
    static let database = "gen-siri"
    static let card = 7

    struct Seen: Sendable {
        let method: String
        let path: String
        let body: Data
    }
    private static let seen = Mutex<[Seen]>([])
    static let edition = Mutex(0)

    static func reset() {
        seen.withLock { $0 = [] }
        edition.withLock { $0 = 0 }
    }

    /// The bodies of the writes to `path`, in order.
    static func bodies(_ path: String) -> [[String: Any]] {
        seen.withLock { $0 }.filter { $0.method == "POST" && $0.path == path }
            .compactMap { (try? JSONSerialization.jsonObject(with: $0.body)) as? [String: Any] }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.lowercased() == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let method = request.httpMethod ?? "GET", path = request.url?.path ?? ""
        let body = Self.body(of: request)
        Self.seen.withLock { $0.append(Seen(method: method, path: path, body: body)) }
        let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let answer: [String: Any]
        switch (method, path) {
        case ("GET", "/ui/mobile"): answer = Self.fleet(Self.edition.withLock { $0 })
        case ("GET", "/ui/mobile/chat/nova"): answer = Self.chat("nova", "The sale is ready. The banner is live on the shop.")
        case ("GET", "/ui/mobile/chat/theo"): answer = Self.chat("theo", "Fixed")
        case ("POST", "/ui/messages"), ("POST", "/ui/needs/\(Self.card)"):
            answer = ["ok": true, "request_id": fields["request_id"] ?? "", "event_id": 301, "created": 1_800_000_100,
                      "replayed": false, "client": request.value(forHTTPHeaderField: "X-Fleet-Client") ?? "",
                      "recipient": fields["recipient"] ?? NSNull(), "attachments": [Int]()]
        default:
            answer = ["error": "not found"]
        }
        let status = answer["error"] == nil ? 200 : 404
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: answer)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func fleet(_ edition: Int) -> [String: Any] {
        func agent(_ name: String, last ts: Double, side: String, _ preview: String) -> [String: Any] {
            ["name": name, "role": name == "manager" ? "manager" : "worker", "runtime": "claude", "open_tasks": 0,
             "usage": [Any](), "direct_chat": true, "last": ["ts": ts, "side": side, "preview": preview]]
        }
        func need(_ id: Int, _ title: String, _ options: [String], voice: Bool, raised: Double) -> [String: Any] {
            ["id": id, "by": "manager", "title": title, "why": "", "todo": "", "raised": raised, "answer": NSNull(),
             "answered": NSNull(), "options": options, "voice": voice]
        }
        let notes = edition == 1 ? need(card, "Delete the April report?", ["Delete", "Wait"], voice: true, raised: 1_799_999_500)
            : need(card, "Any notes for the April report?", ["Approve it", "Wait"], voice: true, raised: 1_799_999_500)
        return ["schema_version": 1, "db": edition == 2 ? "gen-siri-restored" : database, "time": 1_800_000_000,
                "ui_features": ["mobile", "direct_chat", "need_options", "voice_notes", "voice_talk"],
                "agents": [agent("manager", last: 150, side: "agent", "Seen already"),
                           agent("nova", last: 300, side: "agent", "The sale is ready. The banner is"),
                           agent("theo", last: 200, side: "agent", "Fixed"),
                           agent("iris", last: 400, side: "owner", "Please check the shop")],
                "needs": (edition == 3 ? [] : [notes]) + [need(8, "Refund the order?", ["Refund it", "Not now"], voice: false,
                                                               raised: 1_799_999_000)],
                "tasks": [["id": 3, "title": "Fix the checkout error on iPhone", "state": "working", "owner": "theo",
                           "requester": "manager", "attempt": 1, "created": 1_799_990_000, "works": true]],
                "recent": [Any](), "outcomes": [Any](),
                "holds": [["id": 9, "task": 3, "kind": "stop", "state": "not_confirmed", "attempt": 1]]]
    }

    private static func chat(_ agent: String, _ text: String) -> [String: Any] {
        ["db": database, "agent": agent, "cursor": 300,
         "items": [["kind": "report", "ts": 300, "id": 41, "text": text, "attachments": [Any]()]]]
    }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
