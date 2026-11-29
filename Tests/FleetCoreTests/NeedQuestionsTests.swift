import Foundation
import Testing
@testable import FleetCore

/// **A card with steps** (owner feature `need_steps`, owner API 1.404; the owner's "B: steps" of 28 November 2026): two
/// or three questions of one job on one card, answered one after the other. What the Mac sends for each kind of answer,
/// and how the answered card reads what the hub kept, by the design's sections 2 and 5
/// (`founderizer-plans/team-card-words-2026-11-26/steps-build-design.md`). The words are examples.
struct NeedQuestionsTests {
    private static let now = Int(Date().timeIntervalSince1970)
    private static let yes = "Yes: add it on worker-1; also change the team policy"

    /// The card of picture B, open or answered as `answer` says.
    private func card(_ answer: [String: Any] = [:]) throws -> OwnerNeed {
        let row: [String: Any] = [
            "id": 71, "title": "Add an Android developer to the Founderizer team?", "why": "", "todo": "",
            "raised": Self.now - 120, "by": "manager", "options": [Self.yes, "No"], "recommended": Self.yes,
            "steps": [["label": "Add", "question": "Add an Android developer to the Founderizer team?",
                       "options": [Self.yes, "No"], "recommended": Self.yes, "ends": ["No"]],
                      ["label": "Name", "question": "Which name?", "options": ["Nico", "Tess", "Bruno"],
                       "recommended": "Nico", "ends": [String]()]]]
        return try JSONDecoder().decode(OwnerNeed.self, from: JSONSerialization.data(
            withJSONObject: row.merging(answer) { _, new in new }))
    }

    /// **The answered card has a check only for a press** (design section 2, reader B's M1): on a card with steps the
    /// hub keeps `chosen` as the first index of every press, also before his words at the second question, so today's
    /// rule read those words as a press and drew a check on an answer that can say no. Words at the first question,
    /// words after a press, a whole press and the first question's No, each read as the hub kept them. Bug: the check
    /// on "Add: Yes ...\nName: Felipe", his own name in words.
    @Test func theAnsweredCardReadsWordsOrAPressByWhatTheHubKept() throws {
        let words1 = try card(["answer": "Add: wait until Monday", "answered": Self.now, "chosen": NSNull(),
                               "steps_chosen": NSNull()])
        let words2 = try card(["answer": "Add: \(Self.yes)\nName: Felipe", "answered": Self.now, "chosen": 0,
                               "steps_chosen": [0]])
        let whole = try card(["answer": "Add: \(Self.yes)\nName: Tess", "answered": Self.now, "chosen": 0,
                              "steps_chosen": [0, 1]])
        let no = try card(["answer": "Add: No", "answered": Self.now, "chosen": 1, "steps_chosen": [1]])
        #expect(words1.answeredInWords, "his words at the first question")
        #expect(words2.answeredInWords, "his words at the second question, after his press of Yes")
        #expect(!whole.answeredInWords, "his whole press")
        #expect(!no.answeredInWords, "the first question's No")
        // while the reading still has the card open, the hub's lines of a press are a press, and other lines words
        let open = try card()
        #expect(open.offers("Add: \(Self.yes)\nName: Tess") && open.offers("Add: No"))
        #expect(!open.offers("Add: \(Self.yes)\nName: Felipe") && !open.offers("Add: \(Self.yes)"))
    }

    /// **What each answer sends** (design section 2): his whole press goes as `steps`, an index for each question, and
    /// no `answer`, because the hub writes the lines; his words at the second question go as `answer` with the index
    /// that he pressed before them; his words at the first question go as an answer of today, with no `steps`. A press
    /// is no answer in words while it waits, and words are. Bug: the whole press sent with its lines as `answer`, which
    /// the hub refuses (a list as long as the card's questions with an answer), so his last press never goes.
    @Test func aWholePressGoesAsStepsAndHisWordsGoWithThePressesBeforeThem() throws {
        let hub = URL(string: "http://127.0.0.1:9")!
        func body(_ request: PendingRequest) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: request.body()) as? [String: Any])
        }
        let need = try card()
        let whole = PendingRequest(hub: hub, database: "d", client: "c", needID: 71, steps: [0, 1],
                                   text: need.questionsAnswer([0, 1]))
        let after = PendingRequest(hub: hub, database: "d", client: "c", needID: 71, steps: [0], stepsThenWords: true,
                                   text: "Felipe")
        let first = PendingRequest(hub: hub, database: "d", client: "c", needID: 71, steps: [], stepsThenWords: true,
                                   text: "Wait until Monday")
        let pressed = try body(whole)
        #expect(pressed["steps"] as? [Int] == [0, 1] && pressed["answer"] == nil && pressed["choice"] == nil)
        #expect(whole.text == "Add: \(Self.yes)\nName: Tess", "the lines that the hub writes, shown while it waits")
        let words = try body(after)
        #expect(words["steps"] as? [Int] == [0] && words["answer"] as? String == "Felipe")
        let alone = try body(first)
        #expect(alone["steps"] == nil && alone["answer"] as? String == "Wait until Monday")
        #expect(!whole.answersInWords && after.answersInWords && first.answersInWords)
        // a request saved with steps reads back as it was saved
        let saved = try JSONDecoder().decode(PendingRequest.self, from: JSONEncoder().encode(after))
        #expect(saved.steps == [0] && saved.stepsThenWords && saved.text == "Felipe")
    }

    /// **The Mac compares typed words with an option's words as the hub does** (design section 2, reader B's v3 SHOULD):
    /// the hub refuses typed words that are an option of the question at hand, and his own apps send such words as that
    /// option's press, so each pair of the shared vectors, which the hub's own code made, gives the hub's answer here. A
    /// pair that the Mac reads as words where the hub reads an option would show him the hub's refusal. Bug: a compare
    /// that keeps the colon of "Yes: add it on worker-1" or the dot of "tonight.".
    @Test func typedWordsMatchAnOptionExactlyWhereTheHubsCompareSaysSo() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("vectors").appendingPathComponent("answer-words.json")
        let vectors = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let pairs = try #require(vectors["pairs"] as? [[String: Any]])
        #expect(pairs.contains { $0["same"] as? Bool == true } && pairs.contains { $0["same"] as? Bool == false })
        for pair in pairs {
            let typed = try #require(pair["typed"] as? String), option = try #require(pair["option"] as? String)
            #expect(NeedQuestion.words(typed) == pair["typed_words"] as? String, "\(typed.debugDescription)")
            #expect(NeedQuestion.words(option) == pair["option_words"] as? String, "\(option.debugDescription)")
            let question = NeedQuestion(label: "Add", question: nil, options: [option, "Something else"],
                                        recommended: nil, ends: nil)
            #expect((question.option(typed: typed) == 0) == (pair["same"] as? Bool == true),
                    "\(typed.debugDescription) against \(option.debugDescription)")
        }
        // the Mac's own pairs where Python's casefold is not lowercasing (the validator's read of 28 November 2026):
        // the ligature fi and the micro sign fold to "fi" and to the Greek mu
        for (typed, option, words) in [("\u{FB01}le", "file", "file"), ("\u{B5}s", "\u{3BC}s", "\u{3BC}s")] {
            #expect(NeedQuestion.words(typed) == words && NeedQuestion.words(option) == words, "\(typed.debugDescription)")
            let question = NeedQuestion(label: "Add", question: nil, options: [option, "Something else"],
                                        recommended: nil, ends: nil)
            #expect(question.option(typed: typed) == 0, "\(typed.debugDescription) against \(option.debugDescription)")
        }
    }
}
