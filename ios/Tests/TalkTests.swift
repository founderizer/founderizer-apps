@preconcurrency import AVFoundation
import FleetCore
import Foundation
import Synchronization
import Testing
@testable import FleetMobile

/// **A talk with an agent** (owner feature `voice_talk`; the owner's yes of 25 November 2026 to elements 6, 7 and 8):
/// the phrases that the phone answers itself, what never goes by voice, the read-back and its yes, the end of a
/// sentence, the barge-in, Mute, End, the silence limits and what of a reply is read aloud. The talk here has a
/// stand-in microphone, transcriber, voice, clock and fleet, so the checks take no sound and wait for no clock. What a
/// talk sends through the store, and the sample fleet's talk, are checked in the sample fleet's suite (below), which
/// runs one check at a time.
@MainActor @Suite("A talk")
struct TalkTests {
    // MARK: The words

    /// The bug that this stops: a fast question that goes to the agent and waits seconds for it, in English or in
    /// Spanish, with an accent or a capital; or a guess, where a sentence that only begins like a question or a command
    /// ("what needs me to sign", "new workflow", "stop worrying") is taken by the phone and never reaches the agent.
    @Test("the phone's own questions and commands, in English and Spanish, and a near miss goes to the agent")
    func phrases() {
        let meanings: [(String, TalkWords.Meaning)] = [
            ("What needs me?", .needs), ("Hey, what's waiting for me?", .needs), ("¿Qué tengo pendiente?", .needs),
            ("QUÉ ME NECESITA", .needs), ("What is running now?", .running), ("¿Qué está en marcha?", .running),
            ("Read me the last reply.", .lastReply), ("Léeme la última respuesta", .lastReply),
            ("Answer: move it to the VPS.", .answer("move it to the VPS")),
            ("Responde: muévelo al VPS", .answer("muévelo al VPS")),
            ("New work: write the April report", .work("write the April report")),
            ("Nueva tarea: escribe el informe de abril", .work("escribe el informe de abril")),
            ("Pause the checkout fix", .control(.pause, "the checkout fix")),
            ("Pausa la corrección del pago", .control(.pause, "la corrección del pago")),
            ("Stop the backups", .control(.stop, "the backups")), ("Detén las copias", .control(.stop, "las copias")),
        ]
        for (sentence, meaning) in meanings { #expect(TalkWords.meaning(of: sentence) == meaning, "\(sentence)") }
        for nearMiss in ["What needs me to sign this contract?", "New workflow for the shop", "Stopwatch on the site",
                         "Para el lunes, prepara el informe", "Read me a story", "Answer", "Pause",
                         "What is the running cost of the shop?", "¿Qué tareas faltan para el lunes?"] {
            #expect(TalkWords.meaning(of: nearMiss) == .words, "\(nearMiss)")
        }
        for yes in ["Yes.", "yes, send it", "Sí", "Sí, envíalo"] { #expect(TalkWords.isYes(yes), "\(yes)") }
        for notYes in ["Yes, but wait", "yeah maybe", "No", "send it later"] { #expect(!TalkWords.isYes(notYes), "\(notYes)") }
        for no in ["No.", "Cancel it", "no, cancélalo", "Don't"] { #expect(TalkWords.isNo(no), "\(no)") }
    }

    /// The bug that this stops: a key, a card number, a bank account or a password that he says, which would go into the
    /// agent's conversation and the hub's records as words; or a check so wide that a phone number or an order
    /// number never reaches the agent.
    @Test("a key, a card, an account, a password and a code never go by voice, and ordinary numbers do")
    func neverByVoice() {
        for never in ["Use this one: sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4),
                      "my card is 4242 4242 4242 4242", "the IBAN is ES91 2100 0418 4502 0005 1332 please",
                      "my password is hunter22", "la contraseña es gato2024", "the code is 482 913",
                      "A B C 1 2 3 X Y Z 7 8 9 Q",
                      // (reader E: a card with its security code after it, an account spoken apart, a password of words)
                      "4242 4242 4242 4242 123", "the IBAN is ES 91 2100 0418 4502 0005 1332",
                      "my wifi password is sunflower", "la contraseña es girasol",
                      // (reader E, round 2: a secret named with digits and no "is")
                      "my PIN 4321", "the wifi password hunter22"] {
            #expect(TalkWords.neverGoes(never), "\(never)")
        }
        for fine in ["call me at 600 123 456", "order 12345 is late", "ship release 1.2.3 on Monday",
                     "the token expires tomorrow", "the code review is done", "4,800 subscribers get it",
                     "the password is wrong", "la contraseña es incorrecta", "the password is in the vault",
                     "Order 1234 ships on 25 November 2026 with 3 boxes of 20 and 2 of 12",
                     "es 20 de mayo de 2025 y son 48 pedidos",
                     "La clave es hablar con el cliente", "The token is used for the shop's sign-in"] {
            #expect(!TalkWords.neverGoes(fine), "\(fine)")
        }
    }

    /// The bug that this stops: a reply read whole, minutes long, when he asked for short spoken replies (D7), or cut
    /// in the middle of a sentence; or "More is in the chat." under a reply that was read whole.
    @Test("a long reply is cut at a sentence near 60 words, with More is in the chat.; a short one is read whole")
    func longReply() throws {
        let sentence = "The checkout fix is live on the shop and every test order went through on the phone."
        #expect(sentence.split(separator: " ").count == 17)
        let reply = Array(repeating: sentence, count: 6).joined(separator: " ")
        let spoken = TalkWords.speech(of: reply, else: "en")
        try #require(spoken.count == 2)
        #expect(spoken.first?.words == Array(repeating: sentence, count: 3).joined(separator: " "))
        #expect(spoken.last == TalkWords.phone(TalkWords.more) && spoken.first?.language == "en")
        // one sentence longer than 60 words alone is cut at 60 words
        let long = Array(repeating: "word", count: 80).joined(separator: " ") + "."
        #expect(TalkWords.short(long).words.split(separator: " ").count == 60 && TalkWords.short(long).cut)
        let short = TalkWords.speech(of: "Done. The backups ran at three.", else: "en")
        #expect(short.map(\.words) == ["Done. The backups ran at three."])
        // a reply in Spanish is read in Spanish
        #expect(TalkWords.speech(of: "Hecho. Las copias de seguridad se hicieron a las tres de la mañana.",
                                 else: "en").first?.language == "es")
    }

    /// The bug that this stops: an address, a block of code, a table or a key read aloud character by character,
    /// where the agent put them for the chat (the hub's note asks for them after its short sentences).
    @Test("links, code, tables and keys are not read aloud; a link's own words are")
    func whatIsRead() {
        let reply = """
            Done. See [the report](https://example.com/r) and https://example.com/x.

            ```
            rm -rf build
            ```

            | Task | State |
            |---|---|
            | Checkout | Live |

            ## Next
            - Run `make deploy` tonight
            - Key: sk-ant-api03-EXAMPLEEXAMPLEEXAMPLEEXAMPLE
            """
        let aloud = TalkWords.aloud(reply)
        for gone in ["https", "example.com", "rm -rf", "|", "Checkout", "make deploy", "sk-", "```", "##", "["] {
            #expect(!aloud.contains(gone), "\(gone) in \(aloud)")
        }
        for kept in ["Done.", "the report", "Next.", "Run", "tonight"] { #expect(aloud.contains(kept), "\(kept) in \(aloud)") }
        // a reply that is only a link and code has nothing to read: the chat has it
        #expect(TalkWords.speech(of: "https://example.com/x\n\n```\nls\n```", else: "en") == [TalkWords.phone(TalkWords.more)])
    }

    /// The bug that this stops: a state word that says the wrong thing ("Speaking" while the phone waits for the
    /// agent), or no agent's name in the wait.
    @Test("the state in one word, and the agent's name while it answers")
    func stateWords() {
        #expect(TalkSession.words(of: .listening, agent: "nova", names: Talk.names()) == "Listening")
        #expect(TalkSession.words(of: .sending, agent: "nova", names: Talk.names()) == "Sending")
        #expect(TalkSession.words(of: .answering, agent: "manager", names: Talk.names()) == "Office Manager is answering")
        #expect(TalkSession.words(of: .speaking, agent: "nova", names: Talk.names()) == "Speaking")
        #expect(TalkSession.words(of: .asks, agent: "nova", names: Talk.names()) == "Asks you")
    }

    /// The bug that this stops: Talk on a hub that does not mark the words of a talk (its agent would write a long
    /// reply for the screen), on a phone that cannot make the words, or in a chat that takes no message.
    @Test("Talk shows only on a hub that takes a talk, on a phone that makes the words, in a chat that takes messages")
    func talkButton() {
        #expect(TalkSession.shows(features: ["mobile", "voice_talk"], phoneReady: true, canChat: true))
        #expect(!TalkSession.shows(features: ["mobile", "voice_notes"], phoneReady: true, canChat: true))
        #expect(!TalkSession.shows(features: ["mobile", "voice_talk"], phoneReady: false, canChat: true))
        #expect(!TalkSession.shows(features: ["mobile", "voice_talk"], phoneReady: true, canChat: false))
    }

    /// The bug that this stops: the agent's reply to another message read as the reply, a message that the agent wrote
    /// first, or one from before his words; a word of the Manager's turn before his words, which names no message, read
    /// as the answer while its turn on his words still runs; or a wait with no end after a turn with no reply.
    @Test("the reply names his words; one that names none counts only after the turn on his words is over")
    func whichReply() throws {
        let mine = UUID(), other = UUID()
        func item(_ fields: [String: Any]) throws -> MobileChatItem {
            try JSONDecoder().decode(MobileChatItem.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let message = try item(["kind": "message", "ts": 100.0, "id": mine.uuidString.lowercased(), "text": "Ship it?"])
        let before = try item(["kind": "report", "ts": 99.0, "id": 1, "text": "Earlier words."])
        let toAnother = try item(["kind": "report", "ts": 101.0, "id": 2, "text": "Of the other one.",
                                  "in_reply_to": other.uuidString.lowercased()])
        let first = try item(["kind": "report", "ts": 102.0, "id": 3, "text": "A word first.", "pushed": true])
        #expect(TalkReplies.reply(to: mine, in: [before], turnEndedAfter: nil) == .waiting, "his words are not read back yet")
        var items = [before, message, toAnother, first]
        #expect(TalkReplies.reply(to: mine, in: items, turnEndedAfter: nil) == .waiting)
        #expect(TalkReplies.reply(to: mine, in: items, turnEndedAfter: 100) == .over)
        items.append(try item(["kind": "report", "ts": 103.0, "id": 4, "text": "Yes, Monday."]))
        #expect(TalkReplies.reply(to: mine, in: items, turnEndedAfter: nil) == .waiting, "its turn still runs")
        #expect(TalkReplies.reply(to: mine, in: items, turnEndedAfter: 99) == .waiting, "the turn before his words ended")
        #expect(TalkReplies.reply(to: mine, in: items, turnEndedAfter: 100) == .reply("Yes, Monday."))
        // all of the turn's words, in their order: no one of them alone in the reply's place
        items.append(try item(["kind": "report", "ts": 103.5, "id": 6, "text": "The banner goes live on Sunday."]))
        #expect(TalkReplies.reply(to: mine, in: items, turnEndedAfter: 100)
                == .reply("Yes, Monday.\n\nThe banner goes live on Sunday."))
        items.append(try item(["kind": "report", "ts": 104.0, "id": 5, "text": "It ships Monday.",
                               "in_reply_to": mine.uuidString.lowercased()]))
        #expect(TalkReplies.reply(to: mine, in: items, turnEndedAfter: nil) == .reply("It ships Monday."))
    }

    // MARK: The loop

    /// The bug that this stops: a sentence sent in a pause of his, before its end; words that go without the mark of a
    /// talk; a wait with no soft sound; a reply that is not read; or a phone that does not listen after it.
    @Test("his words go 1.2 s after his last word, the reply is read aloud, and the phone listens again")
    func loop() async throws {
        let talk = try await Talk.start()
        #expect(talk.session.state == .listening && talk.mic.started == 1 && talk.fleet.kept == [true])
        let hearing = try #require(talk.ears.newest)
        hearing.say("Is the spring release on track?")
        #expect(talk.session.words == "Is the spring release on track?")
        try await talk.wait(.milliseconds(1100))
        #expect(talk.fleet.said.isEmpty, "a pause of 1.1 s ended his sentence")
        try await talk.wait(.milliseconds(100))
        #expect(talk.fleet.said.map(\.words) == ["Is the spring release on track?"])
        #expect(talk.fleet.said.first?.talk == true && talk.fleet.said.first?.agent == "manager")
        #expect(talk.session.state == .answering && talk.voice.waits && talk.mic.feeding == nil)
        talk.fleet.reply = .reply("Yes. The release note is in progress.")
        try await talk.wait(.milliseconds(100))
        #expect(talk.session.state == .speaking && !talk.voice.waits)
        #expect(talk.voice.last == "Yes. The release note is in progress.")
        #expect(talk.session.before == "Yes. The release note is in progress.")
        talk.voice.end()
        try await talk.settle()
        #expect(talk.session.state == .listening && talk.mic.feeding != nil)
        talk.session.end()
    }

    /// The bug that this stops: a talk that keeps the microphone and the key on a locked phone with nobody speaking, or
    /// one that ends while the agent works on its reply, or a reply that never comes and a wait with no end.
    @Test("a minute of silence while it listens ends the talk; a wait ends only at the loop's bound")
    func silence() async throws {
        let talk = try await Talk.start()
        try await talk.wait(.seconds(59))
        #expect(talk.session.state == .listening)
        try await talk.wait(.seconds(1))
        #expect(talk.session.state == .ended && talk.mic.stops == 1 && talk.fleet.kept == [true, false])
        #expect(talk.session.idle)

        let waiting = try await Talk.start()
        try await waiting.sentence("Write the release note")
        #expect(waiting.session.state == .answering)
        try await waiting.wait(.seconds(300))
        #expect(waiting.session.state == .answering, "the minute counts only while it listens")
        try await waiting.wait(.seconds(300))
        #expect(waiting.session.state == .ended && !waiting.voice.waits && waiting.session.idle)
    }

    /// The bug that this stops: a key that goes to the agent as words when he says it, or that stands on the screen
    /// in its place; and a key in an answer to a card, which would go after a yes.
    @Test("a key in his words is never sent: the phone says so in its place")
    func aKeyIsNotSent() async throws {
        let fleet = Fleet()
        fleet.talkNeeds = [try Self.card(7)]
        let talk = try await Talk.start(fleet: fleet)
        for words in ["Use this key: sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4),
                      "my card is 4242 4242 4242 4242", "Answer: my password is hunter22"] {
            try await talk.sentence(words)
            #expect(talk.fleet.writes == 0 && talk.session.readBack == nil, "\(words)")
            #expect(talk.voice.last == TalkWords.key && talk.session.words == TalkWords.key)
            talk.voice.end()
            try await talk.settle()
        }
        talk.session.end()
    }

    /// The bug that this stops: a card that the hub keeps from voice (money here; a key, a sign-in, access) answered
    /// after a spoken yes, or read back as if it could be.
    @Test("a card that takes no answer by voice is named and left for Needs you: no read-back, no answer")
    func aNeverCard() async throws {
        let fleet = Fleet()
        fleet.talkNeeds = [try Self.card(1, fields: ["voice": false, "title": "Refund an order from 45 days ago?",
                                                     "options": ["Refund it", "Say no, politely"]])]
        let talk = try await Talk.start(fleet: fleet)
        try await talk.sentence("Answer: refund it")
        #expect(talk.voice.last == TalkWords.never && talk.session.readBack == nil && talk.fleet.writes == 0)
        talk.session.press(yes: true)
        #expect(talk.fleet.writes == 0, "a press of Yes answered it")
        // the phone's own check too: a key request that a hub calls a card for voice
        fleet.talkNeeds = [try Self.card(2, fields: ["kind": "secret", "voice": true])]
        talk.voice.end()
        try await talk.sentence("Answer: here it is")
        #expect(talk.voice.last == TalkWords.never && talk.fleet.writes == 0)
        talk.session.end()
    }

    /// The bug that this stops: an answer, new work, a Pause or a Stop that goes at the end of its read-back, at a "yes,
    /// but", at a "no", or at no word; and a "stop" or "answer" that is no command and never reaches the agent.
    @Test("an answer, new work, a Pause and a Stop go only after his yes")
    func onlyAfterAYes() async throws {
        let fleet = Fleet()
        fleet.talkNeeds = [try Self.card(7)]
        fleet.talkTasks = [TalkTask(id: 3, title: "Fix the checkout error on iPhone", agent: "theo", works: true)]
        let talk = try await Talk.start(fleet: fleet)
        func readBack(_ sentence: String) async throws -> TalkSession.ReadBack {
            let before = talk.fleet.writes          // what earlier yeses sent: a read-back itself sends nothing
            try await talk.sentence(sentence)
            let back = try #require(talk.session.readBack, "\(sentence)")
            #expect(talk.voice.said.last?.map(\.words) == [back.question, TalkWords.hint]
                    && talk.fleet.writes == before)
            // while the phone says it back, it asks him already (as drawn)
            #expect(talk.session.state == .speaking && talk.session.stateWords == "Asks you")
            talk.voice.end()
            try await talk.settle()
            #expect(talk.session.state == .asks && talk.fleet.writes == before)
            return back
        }
        let back = try await readBack("Answer: move it to the VPS")
        #expect(back.act == .answer(7, .option(0)) && back.subject == "Move the export to another machine?")
        #expect(back.question == "Answer Office Manager's question: “Move it to the VPS”?")
        try await talk.sentence("Yes, but wait")
        #expect(talk.fleet.writes == 0 && talk.voice.last == TalkWords.notSent && talk.session.readBack == nil)
        talk.voice.end()
        _ = try await readBack("Answer: move it to the VPS")
        try await talk.sentence("No")
        #expect(talk.fleet.writes == 0 && talk.voice.last == TalkWords.notSent)
        talk.voice.end()
        _ = try await readBack("Answer: the second one")
        talk.session.press(yes: true)
        try await talk.settle()
        #expect(talk.fleet.answers.count == 1 && talk.fleet.answers.first?.press == .option(1))
        #expect(talk.voice.last == TalkWords.sent)
        talk.voice.end()

        // his words to the card, not an option: the same
        _ = try await readBack("Answer: move it after the release")
        try await talk.sentence("Sí")
        #expect(talk.fleet.answers.last?.press == .words("move it after the release", files: []))

        // new work in the Manager's own talk waits for the Manager's reply
        talk.voice.end()
        let work = try await readBack("New work: write the April report")
        #expect(work.act == .work("write the April report") && talk.fleet.works.isEmpty)
        try await talk.sentence("Yes")
        #expect(talk.fleet.works.map(\.words) == ["write the April report"] && talk.session.state == .answering)
        talk.fleet.reply = .reply("On it.")
        try await talk.wait(.milliseconds(100))
        talk.voice.end()

        // a task by the words of its title
        let pause = try await readBack("Pause the checkout error")
        #expect(pause.act == .control(3, .pause) && talk.fleet.controls.isEmpty)
        talk.session.press(yes: true)
        try await talk.settle()
        #expect(talk.fleet.controls.map(\.action) == [.pause])
        talk.voice.end()

        // "stop" that names no task is words for the agent, and goes as words
        try await talk.sentence("Stop worrying about the budget")
        #expect(talk.fleet.said.last?.words == "Stop worrying about the budget" && talk.fleet.controls.count == 1)
        talk.session.end()
    }

    /// The bug that this stops: a read-back that keeps waiting with the microphone on, or that sends when he says
    /// nothing.
    @Test("8 seconds of silence after a read-back are a no")
    func eightSeconds() async throws {
        let fleet = Fleet()
        fleet.talkNeeds = [try Self.card(7)]
        let talk = try await Talk.start(fleet: fleet)
        try await talk.sentence("Answer: wait for mini")
        talk.voice.end()
        try await talk.settle()
        try await talk.wait(.milliseconds(7900))
        #expect(talk.session.state == .asks && talk.session.readBack != nil)
        try await talk.wait(.milliseconds(100))
        #expect(talk.session.readBack == nil && talk.fleet.writes == 0 && talk.voice.last == TalkWords.notSent)
        talk.session.end()
    }

    /// The bug that this stops: a reply that he cannot stop by speaking over it, or one that its own echo stops.
    @Test("his speech over the reply stops it, and the reply's own echo does not")
    func bargeIn() async throws {
        let talk = try await Talk.start()
        try await talk.sentence("Is the spring release on track?")
        talk.fleet.reply = .reply("Yes. The release note is in progress.")
        try await talk.wait(.milliseconds(100))
        try await talk.settle()
        let hearing = try #require(talk.ears.newest)
        hearing.say("Yes. The release")
        #expect(talk.session.state == .speaking && talk.voice.hushes == 0, "its own echo stopped it")
        // its echo with a word heard wrong, or with its words out of their start, is no word of his either
        hearing.say("Yes the release notes is in progress")
        #expect(talk.session.state == .speaking && talk.voice.hushes == 0, "a word heard wrong let the echo stop it")
        hearing.say("the release note is in progress")
        #expect(talk.session.state == .speaking && talk.voice.hushes == 0)
        hearing.say("Yes the release notes")
        #expect(talk.session.state == .speaking && talk.voice.hushes == 0, "one word after its echo stopped it")
        hearing.say("Yes. The release wait, stop")
        #expect(talk.session.state == .listening && talk.voice.hushes == 1 && talk.session.words == "wait, stop")
        try await talk.wait(.milliseconds(1200))
        #expect(talk.fleet.said.last?.words == "wait, stop")
        talk.session.end()
    }

    /// The bug that this stops: the phone's own words, heard while it spoke and mostly its own, sent to the agent as his
    /// at the end of the sentence.
    @Test("words heard while the phone spoke go as his only when most of them are not the phone's")
    func mostlyHis() {
        let spoken = "Yes. The release note is in progress."
        #expect(TalkWords.withoutEcho("Yes the release notes is in progress", of: spoken).isEmpty)
        #expect(TalkWords.withoutEcho("Yes the release wait, stop", of: spoken) == "wait, stop")
        #expect(TalkWords.withoutEcho("stop", of: spoken) == "stop")
        // one word after a run of its words can be its next word: not his yet
        #expect(TalkWords.withoutEcho("Yes the release notes", of: spoken).isEmpty)
        #expect(!TalkWords.mostlyHis("note in progress, wait", of: spoken))
        #expect(TalkWords.mostlyHis("wait, read me the backups", of: spoken))
    }

    /// The bug that this stops: his short answer after the phone stopped, thrown away as its echo because the phone had
    /// said those words: "yes" to a card whose option is "Yes", or a title's words after "Which one?".
    @Test("after the phone stops, his yes to a Yes option and his pick after Which one? count")
    func freshHearing() async throws {
        let fleet = Fleet()
        fleet.talkNeeds = [try Self.card(7, fields: ["title": "Send the spring sale email on Monday?",
                                                     "options": ["Yes", "Not yet"]]),
                           try Self.card(8)]
        let talk = try await Talk.start(fleet: fleet)
        try await talk.sentence("Answer: send it")
        #expect(talk.voice.last.hasPrefix(TalkWords.whichOne))
        talk.voice.end()
        try await talk.sentence("the spring sale email")
        let back = try #require(talk.session.readBack)
        #expect(back.act == .answer(7, .words("send it", files: [])))
        talk.voice.end()
        try await talk.sentence("No")
        talk.voice.end()
        try await talk.sentence("Answer: yes")
        #expect(talk.voice.last.hasPrefix(TalkWords.whichOne))
        talk.voice.end()
        try await talk.sentence("the first one")
        #expect(talk.session.readBack?.act == .answer(7, .option(0)))
        // its own words while it says the read-back, then his "Yes" in the same hearing: the hearing goes on at the
        // voice's end, with no gap for his first word, and only what came after its end counts
        let hearing = try #require(talk.ears.newest), hearings = talk.ears.count, question = talk.voice.last
        hearing.say(question)
        #expect(talk.session.state == .speaking && talk.voice.hushes == 0)
        talk.voice.end()
        try await talk.wait(.milliseconds(1500))
        #expect(talk.ears.count == hearings, "a new hearing started at the voice's end, with a gap")
        hearing.say(question + " Yes")
        try await talk.wait(TalkSession.sentenceEnd)
        #expect(fleet.answers.map(\.press) == [.option(0)])
        talk.session.end()
    }

    /// The bug that this stops: the phone's own last words of a read-back, which the transcriber gives a few hundred ms
    /// after the sound and so after the voice's end, taken as his yes, and a card answered with no yes of his.
    @Test("a late echo of the read-back is no yes; his own yes after it is, also in the transcriber's final words")
    func lateEchoIsNoYes() async throws {
        let fleet = Fleet()
        fleet.talkNeeds = [try Self.card(7, fields: ["options": ["Yes", "Not yet"]])]
        let talk = try await Talk.start(fleet: fleet)
        try await talk.sentence("Answer: yes")
        let back = try #require(talk.session.readBack)
        #expect(back.act == .answer(7, .option(0)))
        // the hint is said last, so the phone's last words hold a no
        #expect(talk.voice.said.last?.map(\.words) == [back.question, TalkWords.hint])
        let hearing = try #require(talk.ears.newest)
        let question = TalkWords.tokens(back.question)
        // while it speaks: its question as the transcriber writes it, with no "yes" yet
        hearing.say(question.dropLast().joined(separator: " "))
        talk.voice.end()
        // the voice ended; the "Yes" of its question comes now, late
        hearing.say(question.joined(separator: " "))
        try await talk.wait(.milliseconds(1500))
        #expect(fleet.answers.isEmpty && talk.session.readBack != nil, "its own late Yes answered the card")
        // his own yes, 1.5 s after the voice's end, in the transcriber's final words with new capitals and marks
        hearing.say(back.question + " Yes.")
        try await talk.wait(TalkSession.sentenceEnd)
        #expect(fleet.answers.map(\.press) == [.option(0)])
        talk.session.end()
    }

    /// The bug that this stops: Mute that stops the reply too, or words that the phone takes while he is muted.
    @Test("Mute stops the microphone only: the reply goes on, and nothing is heard")
    func mute() async throws {
        let talk = try await Talk.start()
        try await talk.sentence("Is the spring release on track?")
        talk.fleet.reply = .reply("Yes. The release note is in progress.")
        try await talk.wait(.milliseconds(100))
        try await talk.settle()
        talk.session.toggleMute()
        #expect(talk.mic.muted && talk.voice.hushes == 0 && talk.session.state == .speaking)
        talk.ears.newest?.say("stop it now")
        #expect(talk.voice.hushes == 0 && talk.session.state == .speaking)
        talk.voice.end()
        #expect(talk.session.state == .listening)
        try await talk.wait(.seconds(2))
        #expect(talk.fleet.said.count == 1)
        talk.session.toggleMute()
        try await talk.settle()
        #expect(!talk.mic.muted && talk.mic.feeding != nil)
        talk.session.end()
    }

    /// The bug that this stops: End while the phone waits for a reply, after which the soft sound, the microphone, the
    /// key on a locked phone or the wait itself go on.
    @Test("End stops the wait, the soft sound, the voice, the microphone, its clock and every task of the talk")
    func endStopsAll() async throws {
        let talk = try await Talk.start(every: .milliseconds(5))
        try await TalkTests.until { talk.session.ticks > 2 }
        try await talk.sentence("Write the release note")
        #expect(talk.session.state == .answering && talk.voice.waits)
        talk.session.end()
        #expect(talk.session.state == .ended && !talk.voice.waits && talk.voice.hushes >= 1)
        #expect(talk.mic.stops == 1 && talk.mic.feeding == nil && talk.fleet.kept == [true, false])
        try await talk.settle()
        #expect(talk.session.idle)
        let reads = talk.fleet.replyReads, ticks = talk.session.ticks
        try await Task.sleep(for: .milliseconds(60))
        #expect(talk.session.ticks == ticks, "its clock goes on after End")
        talk.fleet.reply = .reply("Done.")
        try await talk.wait(.seconds(5))
        #expect(talk.fleet.replyReads == reads && talk.voice.said.count == 0)
    }

    /// The bug that this stops: a talk that runs on with no way to hear him (a refused permission), or that says
    /// nothing of why.
    @Test("a refused microphone says so in the state's place, and nothing runs")
    func refused() async throws {
        let talk = try await Talk.start(allows: false)
        #expect(talk.session.problem == "Founderizer may not use the microphone. Allow it in the iPhone's Settings.")
        #expect(talk.session.stateWords == talk.session.problem && talk.mic.started == 0)
        #expect(talk.fleet.kept == [true, false] && talk.ears.newest == nil)
    }

    // MARK: The screen's lock (the Vault area's three bounds of 25 November 2026)

    /// The bug that this stops: this phone's key in memory on a locked phone for as long as somebody near it keeps
    /// talking (each word, a reply or a wait kept the talk going), or a bound that an unlock does not lift.
    @Test("a talk ends 10 minutes after the screen locks, whatever is said; an unlock lifts the bound")
    func lockedTenMinutes() async throws {
        let talk = try await Talk.start()
        try await talk.sentence("Read me the whole report")
        talk.fleet.reply = .reply("The report is long. It has four parts.")
        try await talk.wait(.milliseconds(100))
        talk.fleet.reply = .waiting
        #expect(talk.session.state == .speaking)
        talk.fleet.behind(true)
        #expect(talk.session.locked)
        try await talk.wait(.seconds(300))
        let hearing = try #require(talk.ears.newest)
        hearing.say("wait, one more thing")
        try await talk.wait(.milliseconds(1200))
        #expect(talk.session.state == .answering && talk.fleet.said.count == 2)
        try await talk.wait(.milliseconds(298_700))
        #expect(talk.session.state == .answering, "it ended before its 10 minutes")
        try await talk.wait(.milliseconds(100))
        #expect(talk.session.state == .ended && talk.fleet.kept == [true, false] && talk.session.idle)

        let unlocked = try await Talk.start()
        try await unlocked.sentence("Read me the whole report")
        unlocked.fleet.reply = .reply("The report is long. It has four parts.")
        try await unlocked.wait(.milliseconds(100))
        unlocked.fleet.behind(true)
        try await unlocked.wait(.seconds(100))
        unlocked.fleet.behind(false)
        try await unlocked.wait(.seconds(600))
        #expect(unlocked.session.state == .speaking && !unlocked.session.locked, "an unlock did not lift the bound")
        unlocked.session.end()
    }

    /// The bug that this stops: a card answered or a task stopped by a voice near a locked phone, also by a yes to a
    /// read-back that was asked before the lock; or a talk that stays shut after the unlock.
    @Test("while locked, no card answer and no Stop go, and words and a Pause do; after an unlock all do")
    func lockedNoAnswerNoStop() async throws {
        let fleet = Fleet()
        fleet.talkNeeds = [try Self.card(7)]
        fleet.talkTasks = [TalkTask(id: 3, title: "Fix the checkout error on iPhone", agent: "manager", works: true)]
        let talk = try await Talk.start(fleet: fleet)
        func asked(_ sentence: String) async throws {
            try await talk.sentence(sentence)
            talk.voice.end()
            try await talk.settle()
            try #require(talk.session.state == .asks, "\(sentence)")
        }
        try await asked("Answer: wait for mini")
        fleet.behind(true)
        try await talk.sentence("Yes")
        #expect(fleet.writes == 0 && talk.voice.last == TalkWords.never)
        talk.voice.end()
        try await talk.sentence("Answer: move it to the VPS")
        #expect(fleet.writes == 0 && talk.voice.last == TalkWords.never && talk.session.readBack == nil)
        talk.voice.end()
        try await talk.sentence("Stop the checkout error")
        #expect(fleet.writes == 0 && talk.voice.last == TalkWords.stopLocked && talk.session.readBack == nil)
        talk.voice.end()
        try await asked("Pause the checkout error")
        try await talk.sentence("Yes")
        #expect(fleet.controls.map(\.action) == [.pause])
        talk.voice.end()
        try await talk.sentence("Is the fix live?")
        #expect(fleet.said.map(\.words) == ["Is the fix live?"] && fleet.answers.isEmpty)
        fleet.reply = .reply("Yes.")
        try await talk.wait(.milliseconds(100))
        talk.voice.end()

        fleet.behind(false)
        try await asked("Answer: wait for mini")
        try await talk.sentence("Yes")
        #expect(fleet.answers.map(\.press) == [.option(1)])
        talk.voice.end()
        try await asked("Stop the checkout error")
        try await talk.sentence("Yes")
        #expect(fleet.controls.map(\.action) == [.pause, .stop])
        talk.session.end()
    }

    /// The bug that this stops: a call or another app's sound that pauses a talk on a locked phone, which keeps the key
    /// in memory for as long as the call lasts; or an app that ends with the leave still waiting.
    @Test("while locked, a call ends the talk; unlocked, it pauses it; the app's end ends it")
    func lockedCallEnds() async throws {
        let talk = try await Talk.start()
        talk.mic.interrupted?(true)
        #expect(talk.session.state == .listening && talk.fleet.kept == [true] && talk.mic.feeding == nil)
        talk.mic.interrupted?(false)
        try await talk.settle()
        #expect(talk.mic.feeding != nil)
        talk.fleet.behind(true)
        talk.mic.interrupted?(true)
        #expect(talk.session.state == .ended && talk.fleet.kept == [true, false] && talk.mic.stops == 1)

        // a talk that a call paused in front, then the leave: it ends, so that no paused talk keeps the key unbounded
        let paused = try await Talk.start()
        paused.mic.interrupted?(true)
        #expect(paused.session.state == .listening)
        paused.fleet.behind(true)
        #expect(paused.session.state == .ended && paused.fleet.kept == [true, false])

        let ending = try await Talk.start()
        ending.mic.ended?()
        #expect(ending.session.state == .ended && ending.fleet.kept == [true, false] && ending.session.idle)
    }

    // MARK: Helpers

    static func card(_ id: Int, fields: [String: Any] = [:]) throws -> OwnerNeed {
        var all: [String: Any] = ["id": id, "by": "manager", "title": "Move the export to another machine?",
                                  "why": "mini has been silent for 20 minutes.", "todo": "", "raised": 1_800_000_000,
                                  "options": ["Move it to the VPS", "Wait for mini"], "voice": true]
        all.merge(fields) { _, new in new }
        return try JSONDecoder().decode(OwnerNeed.self, from: JSONSerialization.data(withJSONObject: all))
    }

    @MainActor static func until(_ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(done(), "it did not happen in 5 seconds")
    }
}

/// A talk with stand-ins, and the hands of a check: his words, and the clock.
@MainActor struct Talk {
    let session: TalkSession
    let fleet: Fleet
    let mic = Mic()
    let ears = Ears()
    let voice = Voice()
    let clock = ManualClock()

    /// `over`: a fleet of the app's own (the sample's) in the place of the check's.
    /// `every`: the talk's own clock looks too, as on the phone.
    static func start(agent: String = "manager", fleet: Fleet = Fleet(), over other: (any TalkFleet)? = nil,
                      allows: Bool = true, every: Duration? = nil) async throws -> Talk {
        let defaults = UserDefaults(suiteName: "talk-check")!
        defaults.set("en-US", forKey: VoiceLanguage.kept)
        let talk = Talk(fleet: fleet, over: other, agent: agent, defaults: defaults, every: every)
        talk.mic.allows = allows
        await talk.session.start()
        try await talk.settle()
        return talk
    }

    private init(fleet: Fleet, over other: (any TalkFleet)?, agent: String, defaults: UserDefaults, every: Duration?) {
        self.fleet = fleet
        session = TalkSession(agent: agent, fleet: other ?? fleet, microphone: mic, speech: ears, speaker: voice,
                              clock: clock, defaults: defaults, every: every, names: Self.names())
    }

    /// **The talk's own book of roles**: the store of another check fills the app's one book from its reading at any
    /// time, while checks run side by side, so a talk that read that book said "Fleet Manager" or "Manager" by chance.
    /// The Manager's role here is one that no other check gives, so a talk that names by the app's book fails each time.
    nonisolated static func names() -> AgentNames {
        let names = AgentNames()
        names.read([(name: "manager", title: "Office Manager")])
        return names
    }

    /// Until no task of the talk runs.
    func settle() async throws { try await TalkTests.until { !session.busy } }

    /// The clock moves, and the talk looks at it.
    func wait(_ time: Duration) async throws {
        try await settle()
        clock.now += time
        session.tick()
        try await settle()
    }

    /// **He says a sentence and stops**: a second after the phone's last word, his words, then 1.2 s of silence.
    func sentence(_ words: String) async throws {
        try await wait(.seconds(1))
        let hearing = try #require(ears.newest)
        hearing.say(words)
        try await wait(TalkSession.sentenceEnd)
    }
}

@MainActor final class Mic: TalkMicrophone {
    var allows = true
    var started = 0
    var stops = 0
    var feeding: (any VoiceListening)?
    var muted = false
    var level: Float = 0.4
    var interrupted: (@MainActor (Bool) -> Void)?
    var ended: (@MainActor () -> Void)?
    func allowed() async -> Bool { allows }
    func start() throws { started += 1 }
    func feed(_ listening: (any VoiceListening)?) { feeding = listening }
    func stop() { stops += 1 }
}

/// The voice of a check: what it was asked to say, and its end when the check says so (`end()`).
@MainActor final class Voice: TalkSpeaker {
    var said: [[TalkSpeech]] = []
    var hushes = 0
    var waits = false
    private var done: (@MainActor () -> Void)?
    var last: String { said.last?.map(\.words).joined(separator: " ") ?? "" }
    func say(_ speech: [TalkSpeech], done: @escaping @MainActor () -> Void) {
        said.append(speech)
        self.done = done
    }
    func hush() {
        hushes += 1
        done = nil
    }
    /// The last word is said.
    func end() {
        let finished = done
        done = nil
        finished?()
    }
}

@MainActor final class ManualClock: TalkClock {
    var now: Duration = .zero
}

/// The transcriber of a check: each hearing takes the words that the check says into it.
final class Ears: VoiceWords, @unchecked Sendable {
    private let lock = NSLock()
    private var hearings: [Hearing] = []
    var newest: Hearing? { lock.withLock { hearings.last } }
    /// How many hearings began.
    var count: Int { lock.withLock { hearings.count } }
    func allowed() async -> Bool { true }
    func locale(for identifier: String) async -> String? {
        VoiceLanguage.pair.contains(VoiceLanguage.language(of: identifier)) ? identifier : nil
    }
    func isInstalled(_ locale: String) async -> Bool { true }
    func install(_ locale: String) async -> Bool { true }
    func listen(in locale: String, words: @escaping @MainActor @Sendable (String) -> Void) async throws
        -> any VoiceListening {
        let hearing = Hearing(locale: locale, words: words)
        lock.withLock { hearings.append(hearing) }
        return hearing
    }
    func transcribe(_ file: URL, in locale: String) async throws -> VoiceHeard { throw VoiceFault.noWords }
}

final class Hearing: VoiceListening, @unchecked Sendable {
    let locale: String
    private let words: @MainActor @Sendable (String) -> Void
    private let lock = NSLock()
    private var heard = ""
    init(locale: String, words: @escaping @MainActor @Sendable (String) -> Void) {
        self.locale = locale
        self.words = words
    }
    var format: AVAudioFormat? { nil }
    func take(_ buffer: AVAudioPCMBuffer) {}
    func finish() async -> VoiceHeard {
        VoiceHeard(words: lock.withLock { heard }, confidence: nil, locale: locale)
    }
    func cancel() async {}
    /// His words so far, as the transcriber gives them.
    @MainActor func say(_ text: String) {
        lock.withLock { heard = text }
        words(text)
    }
}

/// The fleet of a check: what the talk read and wrote.
@MainActor final class Fleet: TalkFleet {
    var talkNeeds: [OwnerNeed] = []
    var talkOwnerTasks: [(title: String, words: String)] = []
    var talkTasks: [TalkTask] = []
    var last: String?
    var reply = TalkReply.waiting
    var replyReads = 0
    var reachable = true
    var outcome: TalkSent?
    var said: [(words: String, agent: String, talk: Bool)] = []
    var works: [(words: String, talk: Bool)] = []
    var answers: [(need: Int, press: MobileStore.WaitingPress)] = []
    var controls: [(task: Int, action: ControlAction)] = []
    var kept: [Bool] = []
    private weak var talking: TalkSession?
    var writes: Int { said.count + works.count + answers.count + controls.count }

    func lastReply(of agent: String) -> String? { last }
    func reply(to request: UUID, from agent: String) -> TalkReply {
        replyReads += 1
        return reply
    }
    func say(_ words: String, to agent: String, talk: Bool) async -> TalkSent {
        said.append((words, agent, talk))
        return outcome ?? .sent(UUID())
    }
    func work(_ words: String, talk: Bool) async -> TalkSent {
        works.append((words, talk))
        return outcome ?? .sent(UUID())
    }
    func answer(_ need: Int, _ press: MobileStore.WaitingPress) async -> TalkSent {
        answers.append((need, press))
        return outcome ?? .sent(UUID())
    }
    func control(_ task: Int, _ action: ControlAction) async -> TalkSent {
        controls.append((task, action))
        return outcome ?? .sent(UUID())
    }
    func keep(_ talk: TalkSession?) {
        kept.append(talk != nil)
        talking = talk
    }
    /// The app's leave (true) and return (false), as the store tells the talk that keeps the key.
    func behind(_ on: Bool) { talking?.behind(on) }
}

extension SampleFleetTests {
    /// **What a talk sends goes through the Outbox, as words of a talk, and never through a composer**
    /// (`MobileStore.talkWrite`): his words with `"spoken": true` and `"talk": true`, an answer in words with `"spoken"`
    /// alone, an option with neither, and a Stop as the task's command; his typed draft in that chat stays. The bugs
    /// that this stops: a talk that overwrites his draft or sends the files that wait in it; words that reach the agent
    /// with no note that their reply is read aloud; a key that goes; an answer to a card that the hub keeps from voice;
    /// and a send that got no answer, which must wait for Try again with the same body. In this suite, which runs one
    /// check at a time: a store that reads a hub writes what the sample fleet's checks compare.
    @MainActor @Test("a talk's words go marked as a talk, an answer as spoken, a Stop as a command, and his draft stays",
                     .timeLimit(.minutes(1)))
    func aTalkWrites() async throws {
        try await SpokenTalkHub.keepingThePhone {
            let holder = DeviceKey(account: "device-key-talk-check")
            try holder.remove()
            defer { try? holder.remove() }
            let store = MobileStore(deviceKey: holder, signingKey: DeviceSigningKey(account: "talk-check-signing"),
                                    recoveryKey: DeviceRecoveryKey(account: "talk-check-recovery"),
                                    recoveryCopy: RecoveryCodeCopy(account: "talk-check-copy"),
                                    client: MobileClient(answering: SpokenTalkHub.host, with: SpokenTalkHub.self))
            try #require(store.pending == nil, "the simulator holds a request of its own")
            store.addressText = SpokenTalkHub.address
            await store.connect()
            try #require(store.canWrite && store.canChat(with: "theo"))
            store.setDraft("A draft that he typed", for: "theo")
            // a file waits in the chat's composer and in the card's box, and both hold words of a voice note
            let chat = MobileStore.stageKey(agent: "theo"), box = MobileStore.stageKey(need: SpokenTalkHub.card)
            await store.stage(Data("notes for the fix".utf8), name: "notes.txt", mime: "text/plain", for: chat)
            await store.stage(Data("notes for the card".utf8), name: "card.txt", mime: "text/plain", for: box)
            try #require(store.readyFiles(for: chat).count == 1 && store.readyFiles(for: box).count == 1)
            VoiceMarks.mark(chat)
            VoiceMarks.mark(box)
            let waiting = (chat: store.stagedFiles(for: chat), box: store.stagedFiles(for: box))
            @MainActor func session() -> TalkSession {
                TalkSession(agent: "theo", fleet: store, microphone: Mic(), speech: Ears(), speaker: Voice(),
                            clock: ManualClock(), every: nil)
            }

            guard case .sent = await store.say("Is the fix live?", to: "theo", talk: true) else {
                Issue.record("his words of a talk did not go")
                return
            }
            let words = try #require(SpokenTalkHub.bodies("/ui/messages").last)
            #expect(words["text"] as? String == "Is the fix live?" && words["recipient"] as? String == "theo")
            #expect(words["spoken"] as? Bool == true && words["talk"] as? Bool == true && words["attachments"] == nil)
            #expect(store.draft(for: "theo") == "A draft that he typed", "the talk took his draft")

            let key = "Use " + "sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4)
            #expect(await store.say(key, to: "theo", talk: true) == .key)
            #expect(SpokenTalkHub.bodies("/ui/messages").count == 1)

            _ = await store.answer(SpokenTalkHub.card, .words("Move it after the release", files: []))
            let answer = try #require(SpokenTalkHub.bodies("/ui/needs/\(SpokenTalkHub.card)").last)
            #expect(answer["answer"] as? String == "Move it after the release" && answer["spoken"] as? Bool == true)
            #expect(answer["talk"] == nil && answer["attachments"] == nil)
            _ = await store.answer(SpokenTalkHub.card, .option(1))
            let option = try #require(SpokenTalkHub.bodies("/ui/needs/\(SpokenTalkHub.card)").last)
            #expect(option["choice"] as? Int == 1 && option["spoken"] == nil)

            #expect(await store.answer(SpokenTalkHub.moneyCard, .option(0)) == .refused(TalkWords.never))
            #expect(SpokenTalkHub.bodies("/ui/needs/\(SpokenTalkHub.moneyCard)").isEmpty)

            guard case .sent = await store.control(SpokenTalkHub.task, .stop) else {
                Issue.record("the Stop did not go")
                return
            }
            #expect(SpokenTalkHub.bodies("/ui/tasks/\(SpokenTalkHub.task)/control").last?["action"] as? String == "stop")

            // **a Stop of a talk that got no answer leaves the Outbox at once**: "Not sent", and no later write waits
            // behind it unseen
            SpokenTalkHub.cuts.withLock { $0 = 1 }
            #expect(await store.control(SpokenTalkHub.task, .stop) == .refused(TalkWords.notSent))
            #expect(store.pending == nil && store.pauseState(of: SpokenTalkHub.task) == nil)
            guard case .sent = await store.say("Did it stop?", to: "theo", talk: true) else {
                Issue.record("a write waited behind a Stop that got no answer")
                return
            }
            // **a Stop that the hub refused is no word about the next one**, which goes
            SpokenTalkHub.refusals.withLock { $0 = 1 }
            guard case .refused = await store.control(SpokenTalkHub.task, .stop) else {
                Issue.record("the hub's refusal of a Stop was not said")
                return
            }
            guard case .sent = await store.control(SpokenTalkHub.task, .stop) else {
                Issue.record("a Stop that went was said as refused")
                return
            }

            // **while the screen is locked** (the leave that a talk's key waits for): no card answer and no Stop; words and
            // a Pause go, and after the return all do
            let talk = session()
            store.keep(talk)
            store.setForeground(false)
            #expect(store.leftWhileTalking && store.talkKeeps)
            let answers = SpokenTalkHub.bodies("/ui/needs/\(SpokenTalkHub.card)").count
            #expect(await store.answer(SpokenTalkHub.card, .option(0)) == .refused(TalkWords.never))
            #expect(await store.control(SpokenTalkHub.task, .stop) == .refused(TalkWords.stopLocked))
            #expect(SpokenTalkHub.bodies("/ui/needs/\(SpokenTalkHub.card)").count == answers)
            guard case .sent = await store.control(SpokenTalkHub.task, .pause),
                  case .sent = await store.say("Is it live now?", to: "theo", talk: true) else {
                Issue.record("a Pause or his words did not go while locked")
                return
            }
            #expect(SpokenTalkHub.bodies("/ui/tasks/\(SpokenTalkHub.task)/control").last?["action"] as? String == "pause")
            store.setForeground(true)
            #expect(!store.leftWhileTalking)
            guard case .sent = await store.answer(SpokenTalkHub.card, .option(0)) else {
                Issue.record("an answer did not go after the return")
                return
            }
            store.keep(nil)
            withExtendedLifetime(talk) {}

            // **a talk freed without its End keeps no key**: the next read runs the leave that waited for it
            do {
                let freed = session()
                store.keep(freed)
                withExtendedLifetime(freed) {
                    store.setForeground(false)
                    #expect(store.leftWhileTalking)
                }
            }
            #expect(!store.talkKeeps)
            await store.refresh()
            #expect(!store.leftWhileTalking, "a freed talk kept the key")
            store.setForeground(true)

            // the hub does not answer: the connection is lost, and Try again sends the same body
            SpokenTalkHub.cuts.withLock { $0 = 1 }
            #expect(await store.say("Are you there?", to: "theo", talk: true) == .lost)
            #expect(store.pending?.text == "Are you there?")
            await store.retry()
            #expect(store.pending == nil)
            let again = SpokenTalkHub.bodies("/ui/messages").suffix(2)
            try #require(again.count == 2)
            #expect(NSDictionary(dictionary: again.first!) == NSDictionary(dictionary: again.last!))
            #expect(again.last?["talk"] as? Bool == true)

            // nothing of a composer changed: its files wait and its voice note's words keep their mark
            #expect(store.stagedFiles(for: chat) == waiting.chat && store.stagedFiles(for: box) == waiting.box)
            #expect(VoiceMarks.isMarked(chat) && VoiceMarks.isMarked(box))
            for (composer, files) in [(chat, waiting.chat), (box, waiting.box)] {
                for file in files { store.removeStaged(file, for: composer) }
            }
        }
    }

    /// **The sample fleet's talk runs with no hub** (App Review, guideline 2.5.4, App shell's condition of 25 November
    /// 2026): its own answers from the sample, one canned reply from its own data, the read-back with its cards, and no
    /// write anywhere. The bugs that this stops: a reviewer who presses Talk in the sample and hears nothing, a sample
    /// talk that writes through the store, and a card of the sample that the hub keeps from voice (its refund, money)
    /// that a spoken yes answers.
    @MainActor @Test("the sample fleet's talk answers from the sample, says back its card, and sends nothing",
                     .timeLimit(.minutes(1)))
    func theSampleTalks() async throws {
        let saved = UserDefaults.standard.string(forKey: "hubAddress")
        UserDefaults.standard.removeObject(forKey: "hubAddress")
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: "hubAddress") }
            else { UserDefaults.standard.removeObject(forKey: "hubAddress") }
        }
        let store = MobileStore()
        try #require(store.pending == nil, "the simulator holds a request of its own")
        store.startSample()
        defer { store.leaveSample() }
        store.chatRoute = [.chat("manager")]
        await store.refresh()
        try #require(store.features.contains("voice_talk") && store.openNeeds.count == 2)
        let talk = try await Talk.start(over: SampleTalk(store: store, after: 0))

        try await talk.sentence("What needs me?")
        for title in store.openNeeds.map(\.title) { #expect(talk.voice.last.contains(title), "\(title)") }
        talk.voice.end()

        try await talk.sentence("Is the sale ready?")
        #expect(talk.session.state == .answering)
        try await talk.wait(.milliseconds(100))
        let canned = try #require(store.lastReply(of: "manager"))
        #expect(talk.voice.last == canned && talk.session.before == canned)
        talk.voice.end()

        // two cards of the Manager: which one; the refund speaks of money and waits for Needs you
        try await talk.sentence("Answer: refund it")
        #expect(talk.voice.last.hasPrefix(TalkWords.whichOne))
        talk.voice.end()
        try await talk.sentence("The refund")
        #expect(talk.voice.last == TalkWords.never && talk.session.readBack == nil)
        talk.voice.end()
        try await talk.sentence("Answer: send it on Monday")
        talk.voice.end()
        try await talk.sentence("The email")
        let back = try #require(talk.session.readBack)
        #expect(back.question == "Answer Office Manager's question: “Send it on Monday”?")
        talk.voice.end()
        try await talk.sentence("Yes")
        #expect(talk.voice.last == "Not sent: This is a sample.")
        #expect(store.pending == nil, "the sample's talk wrote through the store")
        talk.session.end()
    }
}

/// **A hub that takes the words of a talk, as a check sees it** (`SampleFleetTests.aTalkWrites`): the Manager and Theo,
/// a card that takes a spoken answer and one that does not (money), and Theo's task. It keeps each request with its
/// body, confirms each message, answer and task command, and cuts as many writes as `cuts` says with no answer. Its
/// address is under `.invalid`, which no network has: only this protocol answers it.
final class SpokenTalkHub: URLProtocol {
    static let host = "talk-check.founderizer.invalid"
    static let address = "http://\(host)"
    static let card = 7
    static let moneyCard = 8
    static let task = 3
    static let database = "gen-talk"

    struct Seen: Sendable {
        let method: String
        let path: String
        let body: Data
    }
    static let seen = Mutex<[Seen]>([])
    static let cuts = Mutex(0)
    /// How many task commands it refuses for good next (409).
    static let refusals = Mutex(0)
    private static let files = Mutex(60)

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
        let client = request.value(forHTTPHeaderField: "X-Fleet-Client") ?? ""
        let name = request.value(forHTTPHeaderField: "X-Fleet-Name") ?? "file"
        let mime = request.value(forHTTPHeaderField: "Content-Type") ?? ""
        let body = Self.body(of: request)
        Self.seen.withLock { $0.append(Seen(method: method, path: path, body: body)) }
        if method == "POST", Self.cuts.withLock({ left in
            defer { left = max(0, left - 1) }
            return left > 0
        }) {
            self.client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let request = fields["request_id"] ?? ""
        let answer: [String: Any]
        switch (method, path) {
        case ("GET", "/ui/mobile"): answer = Self.fleet
        case ("GET", let chat) where chat.hasPrefix("/ui/mobile/chat/"):
            answer = ["db": Self.database, "agent": String(chat.dropFirst(16)), "items": [Any](), "cursor": 0]
        case ("POST", "/ui/messages"), ("POST", "/ui/needs/\(Self.card)"):
            answer = ["ok": true, "request_id": request, "event_id": 201, "created": 1_800_000_100, "replayed": false,
                      "client": client, "recipient": fields["recipient"] ?? NSNull(), "attachments": [Int]()]
        case ("POST", "/ui/attachments"):
            let id = Self.files.withLock { $0 += 1; return $0 }
            answer = ["id": id, "name": name, "mime": mime, "size": body.count, "sha256": MessageAttachment.digest(body),
                      "created": 1_800_000_200, "kept": NSNull()]
        case ("POST", "/ui/tasks/\(Self.task)/control") where Self.refusals.withLock({ left in
            defer { left = max(0, left - 1) }
            return left > 0
        }):
            answer = ["error": "the task has ended", "status": 409]
        case ("POST", "/ui/tasks/\(Self.task)/control"):
            answer = ["ok": true, "request_id": request, "client": client, "replayed": false,
                      "hold": ["id": 9, "task": Self.task, "kind": fields["action"] ?? "", "state": "requested",
                               "attempt": 1]]
        default:
            answer = ["error": "not found"]
        }
        let status = answer["error"] == nil ? 200 : answer["status"] as? Int ?? 404
        guard let url = self.request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else { return }
        self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        self.client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: answer)) ?? Data())
        self.client?.urlProtocolDidFinishLoading(self)
    }

    /// The hub's compact read: the Manager and Theo, the two cards and Theo's task.
    private static var fleet: [String: Any] {
        func need(_ id: Int, _ title: String, _ options: [String], voice: Bool) -> [String: Any] {
            ["id": id, "by": "manager", "title": title, "why": "", "todo": "", "raised": 1_799_999_000,
             "answer": NSNull(), "answered": NSNull(), "options": options, "voice": voice]
        }
        return ["schema_version": 1, "db": database, "time": 1_800_000_000,
                "ui_features": ["mobile", "direct_chat", "need_options", "task_controls", "attachments", "voice_notes",
                                "voice_talk"],
                "agents": [["name": "manager", "role": "manager", "runtime": "claude", "open_tasks": 0, "usage": []],
                           ["name": "theo", "role": "worker", "runtime": "codex", "open_tasks": 1, "usage": [],
                            "direct_chat": true]],
                "needs": [need(card, "Move the export to another machine?", ["Move it to the VPS", "Wait for mini"],
                               voice: true),
                          need(moneyCard, "Buy a second server?", ["Buy it", "Not now"], voice: false)],
                "tasks": [["id": task, "title": "Fix the checkout error on iPhone", "state": "working", "owner": "theo",
                           "requester": "manager", "attempt": 1, "created": 1_799_990_000, "works": true]],
                "recent": [], "holds": [], "outcomes": []]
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

    /// **Runs `body` and puts back what a store that reads a hub writes to this phone**: the hub's address, the fleet
    /// and the chats that it keeps, the replies that it saw, the drafts, the staged files and their generations, the
    /// marks of spoken words and of a talk, and no request of this hub in the Outbox.
    @MainActor static func keepingThePhone(_ body: () async throws -> Void) async throws {
        seen.withLock { $0 = [] }
        cuts.withLock { $0 = 0 }
        refusals.withLock { $0 = 0 }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FleetMobile")
        let files = ["snapshot.json", "chats.json"].map { support.appendingPathComponent($0) }
        let kept = files.map { try? Data(contentsOf: $0) }
        let names = ["hubAddress", "mobileRepliesSeen", "composersPlace", "answerDraftsPlace", "agentDrafts",
                     "answerDrafts", "stagedFiles", VoiceMarks.composersKey, VoiceMarks.requestsKey, VoiceMarks.talksKey]
        let values = names.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        UserDefaults.standard.removeObject(forKey: "hubAddress")
        defer {
            // every request of this hub, from every lane (R23): the first alone left the others to the next check
            let outbox = Outbox(file: support.appendingPathComponent("pending.json"))
            let left = ((try? outbox.loadAll()) ?? []).filter { $0.hub.host == host }
            try? outbox.clear(matching: Set(left.map(\.requestID)))
            for (file, data) in zip(files, kept) {
                if let data { try? data.write(to: file, options: .atomic) }
                else { try? FileManager.default.removeItem(at: file) }
            }
            for (name, value) in values {
                if let value { UserDefaults.standard.set(value, forKey: name) }
                else { UserDefaults.standard.removeObject(forKey: name) }
            }
        }
        try await body()
    }
}
