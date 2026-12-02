@preconcurrency import AVFoundation
import FleetCore
import Foundation
import Synchronization
import Testing
@testable import FleetMobile

/// **Voice notes** (owner feature `voice_notes`; the owner's yes of 25 November 2026 to elements 1 to 5): where the
/// microphone stands and where it never does, which language the words come in, the recording's end at 15 minutes and
/// what a recording leaves in its composer. The recording here is a stand-in microphone and a stand-in transcriber, so
/// the checks run on any simulator and take no sound. What a voice note sends is checked with the store and a hub of
/// the check's own, in the sample fleet's suite (below), which runs one check at a time.
@Suite("A voice note")
struct VoiceNoteTests {
    private let features: Set<String> = ["mobile", "attachments", VoiceNote.feature]

    private func need(_ fields: [String: Any]) throws -> OwnerNeed {
        var all: [String: Any] = ["id": 7, "by": "manager", "title": "Move the export to another machine?",
                                  "why": "mini has been silent for 20 minutes.", "todo": "", "raised": 1_800_000_000,
                                  "voice": true]
        all.merge(fields) { _, new in new }
        return try JSONDecoder().decode(OwnerNeed.self, from: JSONSerialization.data(withJSONObject: all))
    }

    /// The bug that this stops: a microphone over his words (his Send gone), on a hub that takes no sound, on a phone
    /// that makes no words, beside a correction, in a chat that takes no message, or over a file that he means to send.
    @Test("the microphone stands in Send's place only while the chat's field is empty and a voice note can go")
    func microphoneInAChat() {
        func shows(_ features: Set<String>? = nil, ready: Bool = true, words: String = "", correcting: Bool = false,
                   canChat: Bool = true, staged: Bool = false) -> Bool {
            VoiceNote.showsInChat(features: features ?? self.features, phoneReady: ready, words: words,
                                  correcting: correcting, canChat: canChat, staged: staged)
        }
        #expect(shows())
        #expect(shows(words: "  \n"), "spaces alone are no words")
        #expect(!shows(words: "Move it"), "words in the field: Send")
        #expect(!shows(["mobile", "attachments"]), "a hub without voice notes")
        #expect(!shows(["mobile", VoiceNote.feature]), "a hub that takes no file")
        #expect(!shows(ready: false), "a phone before iOS 26")
        #expect(!shows(correcting: true), "a correction")
        #expect(!shows(canChat: false), "a chat that takes no message")
        #expect(!shows(staged: true), "a file that waits to be sent: Send")
    }

    /// The bug that this stops: a microphone on a card that the hub keeps from voice (a sign-in, a key swap, money),
    /// on one from a hub before that word, or on a card whose answer is a key, a take-over, access or a step that only
    /// the Mac starts, so such an answer could go by voice and its sound to the hub.
    @Test("a card's box has the microphone only where the hub says so, never on a key, a take-over, access or the Mac")
    func microphoneOnACard() throws {
        let plain = try need(["options": ["Move it to the VPS", "Wait for mini"]])
        #expect(VoiceNote.takesVoice(plain))
        #expect(VoiceNote.showsOnCard(plain, features: features, phoneReady: true, words: "", staged: false,
                                      answering: false))
        #expect(!VoiceNote.showsOnCard(plain, features: features, phoneReady: true, words: "VPS", staged: false,
                                       answering: false))
        #expect(!VoiceNote.showsOnCard(plain, features: features, phoneReady: true, words: "", staged: false,
                                       answering: true), "his answer waits or goes")
        #expect(!VoiceNote.showsOnCard(plain, features: ["mobile", "attachments"], phoneReady: true, words: "",
                                       staged: false, answering: false))
        let never: [(String, [String: Any])] = [
            ("a key or a login", ["kind": "secret"]),
            ("a take-over", ["kind": "takeover"]),
            ("Give", ["give": ["agent": "nova", "level": "write", "repos": ["example/web"]],
                      "options": ["Give Nova write access", "No"]]),
            ("a team card's yes", ["team": true, "options": ["Yes: add Ana Ruiz", "No"]]),
            ("the door's Run it once", ["door_call": String(repeating: "a", count: 64), "door_fleet": "fleet-1",
                                         "options": ["Run it once", "No"]]),
            ("the door's Full access", ["door_host": "web-1", "options": ["Run it once", "Full access on web-1", "No"]]),
            ("a GitHub App", ["github_app": "example", "options": ["Make the App", "Later"]]),
            ("the Add device picture", ["add_device": 1, "options": ["Show the picture", "Later"]]),
            ("a person's join", ["kind": "join"]),
            ("a conversation's question, which takes no file", ["kind": "question", "conversation": 4]),
            ("an answered card", ["answer": "Move it to the VPS", "answered": 1_800_000_100]),
            ("a card that the hub keeps from voice: a sign-in, a key swap or money", ["voice": false]),
            ("a card of a hub before the word", ["voice": NSNull()]),
        ]
        for (name, fields) in never {
            #expect(!VoiceNote.takesVoice(try need(fields)), "\(name)")
        }
    }

    /// The bug that this stops: the live words in a language that he did not speak last, or in one that the phone does
    /// not hold first, and a second hearing in a language that is no pair of English and Spanish.
    @Test("the live words come in the last note's language, else the phone's English or Spanish, else its language")
    func liveLanguage() {
        #expect(VoiceLanguage.live(last: nil, preferred: ["fr-FR", "es-ES", "en-GB"]) == ["es-ES", "en-US"])
        #expect(VoiceLanguage.live(last: "en-GB", preferred: ["es-ES"]) == ["en-GB", "es-ES", "en-US"])
        #expect(VoiceLanguage.live(last: nil, preferred: ["de-DE", "fr-FR"]) == ["de-DE", "en-US"])
        #expect(VoiceLanguage.live(last: nil, preferred: []) == ["en-US"])
        #expect(VoiceLanguage.other(of: "es-ES", preferred: ["es-ES", "en-GB"]) == "en-GB")
        #expect(VoiceLanguage.other(of: "en-US", preferred: ["en-US"]) == "es-ES")
        #expect(VoiceLanguage.other(of: "es_MX", preferred: ["es-MX"]) == "en-US")
        #expect(VoiceLanguage.other(of: "fr-FR", preferred: ["fr-FR", "en-GB"]) == nil)
    }

    /// The bug that this stops: a note kept in the language that the phone guessed, with its words misheard, when the
    /// other hearing reads as its own language and is surer of its words.
    @Test("of two hearings the better one stays: its language's probability times its words' confidence")
    func betterHearing() {
        let english = VoiceHeard(words: "Move the analytics export to the new server and tell me when it is done.",
                                 confidence: 0.82, locale: "en-US")
        let englishAsSpanish = VoiceHeard(words: "Muve de analíticos export tú de nuevo server and tel mi guen",
                                          confidence: 0.41, locale: "es-ES")
        #expect(VoiceLanguage.better(englishAsSpanish, english) == english)
        #expect(VoiceLanguage.better(english, englishAsSpanish) == english)
        let spanish = VoiceHeard(words: "Mueve la exportación de datos al servidor nuevo y avísame cuando esté hecho.",
                                 confidence: 0.85, locale: "es-ES")
        let spanishAsEnglish = VoiceHeard(words: "Move a la export a son the data al server new a bees a may when the stay",
                                          confidence: 0.48, locale: "en-US")
        #expect(VoiceLanguage.better(spanishAsEnglish, spanish) == spanish)
        // with the same confidence, the language of the words decides
        let sameWords = VoiceHeard(words: english.words, confidence: 0.7, locale: "es-ES")
        let right = VoiceHeard(words: english.words, confidence: 0.7, locale: "en-US")
        #expect(VoiceLanguage.better(sameWords, right) == right)
        #expect(VoiceLanguage.score(VoiceHeard(words: " ", confidence: 1, locale: "en-US")) == 0)
    }

    /// The bug that this stops: a recording that never ends by itself (a clock in the wrong unit), or one that ends
    /// before its 15 minutes.
    @MainActor @Test("a recording stops by itself at 15 minutes, not before, and its words and sound stay")
    func fifteenMinutes() async throws {
        let capture = StandInMicrophone(), composer = StandInComposer()
        let voice = VoiceNotes(capture: capture, words: StandInWords(installed: ["en"], live: ["en": Self.ship]),
                               defaults: Self.defaults("voice-check-longest"), tick: .milliseconds(5))
        capture.seconds = 15 * 60 - 1
        await voice.start(.chat("manager"), into: composer)
        try await Task.sleep(for: .milliseconds(100))
        #expect(voice.recording?.finishing == false && capture.stops == 0, "it stopped before its 15 minutes")
        capture.seconds = 15 * 60
        try await Self.until { voice.idle }
        #expect(capture.stops == 1 && composer.words == [Self.ship.words] && composer.sounds == [capture.sound])
    }

    /// The bug that this stops: the live language kept over a better hearing in the other language, the next note in
    /// the old language, or a wait on a download of the other language's words.
    @MainActor @Test("the better language stays and is the next note's; a missing one is downloaded for the next note")
    func languageOfTheNote() async throws {
        let defaults = Self.defaults("voice-check-language")
        let misheard = VoiceHeard(words: "Move a la export a son the data al server new a bees a may", confidence: 0.48,
                                  locale: "en-US")
        let spanish = VoiceHeard(words: "Mueve la exportación de datos al servidor nuevo y avísame.", confidence: 0.86,
                                 locale: "es-ES")
        let words = StandInWords(installed: ["en", "es"], live: ["en": misheard], file: ["es": spanish])
        let composer = StandInComposer()
        let voice = VoiceNotes(capture: StandInMicrophone(), words: words, defaults: defaults, tick: .milliseconds(5))
        await voice.start(.chat("manager"), into: composer)
        voice.stop()
        try await Self.until { voice.idle }
        #expect(composer.words == [spanish.words])
        #expect(VoiceLanguage.language(of: defaults.string(forKey: VoiceLanguage.kept) ?? "") == "es")
        // the next note's live words are Spanish
        await voice.start(.chat("manager"), into: composer)
        #expect(words.listened.map(VoiceLanguage.language(of:)) == ["en", "es"])
        voice.discard()

        // the other language's words are not on the phone: the first hearing stays, nothing waits, and their
        // download starts for the next note
        defaults.set("en-US", forKey: VoiceLanguage.kept)
        let english = VoiceHeard(words: "Move the export to the new server.", confidence: 0.8, locale: "en-US")
        let missing = StandInWords(installed: ["en"], live: ["en": english], file: ["es": spanish])
        let other = StandInComposer()
        let next = VoiceNotes(capture: StandInMicrophone(), words: missing, defaults: defaults, tick: .milliseconds(5))
        await next.start(.chat("manager"), into: other)
        next.stop()
        try await Self.until { next.idle }
        #expect(other.words == [english.words] && missing.transcribed.isEmpty)
        try await Self.until { missing.downloads.contains { VoiceLanguage.language(of: $0) == "es" } }
    }

    /// The bug that this stops: a sound staged with no words, words of a recording that he threw away, a refused
    /// permission that says nothing, a recording that waits on a download of its language, or one whose transcriber
    /// failed and that says nothing.
    @MainActor @Test("no words, the bin, a refused microphone, missing words of the language and a failing transcriber")
    func nothingLeft() async throws {
        let composer = StandInComposer(), target = VoiceTarget.chat("manager")
        let silent = VoiceNotes(capture: StandInMicrophone(), words: StandInWords(installed: ["en"], live: [:]),
                                defaults: Self.defaults("voice-check-nothing"), tick: .milliseconds(5))
        await silent.start(target, into: composer)
        silent.stop()
        try await Self.until { silent.idle }
        #expect(composer.words.isEmpty && composer.sounds.isEmpty)
        #expect(silent.note(for: target.composer) == "No words were heard.")
        silent.typed(in: target.composer)
        #expect(silent.note(for: target.composer) == nil, "his words in the field take the line away")

        let capture = StandInMicrophone()
        let thrown = VoiceNotes(capture: capture, words: StandInWords(installed: ["en"], live: ["en": Self.ship]),
                                defaults: Self.defaults("voice-check-bin"), tick: .milliseconds(5))
        await thrown.start(target, into: composer)
        thrown.discard()
        try await Task.sleep(for: .milliseconds(50))
        #expect(thrown.idle && capture.stops == 1 && composer.words.isEmpty && composer.sounds.isEmpty)

        let refused = StandInMicrophone()
        refused.allows = false
        let asked = VoiceNotes(capture: refused, words: StandInWords(installed: ["en"], live: ["en": Self.ship]),
                               defaults: Self.defaults("voice-check-refused"), tick: .milliseconds(5))
        await asked.start(target, into: composer)
        #expect(asked.idle && refused.started == nil)
        #expect(asked.note(for: target.composer) == "Founderizer may not use the microphone. Allow it in the iPhone's Settings.")

        // the words of the language are not on the phone: no recording, no wait, and their download for the next tap
        let notHere = StandInMicrophone(), missing = StandInWords(installed: [], live: ["en": Self.ship])
        let early = VoiceNotes(capture: notHere, words: missing, defaults: Self.defaults("voice-check-download"),
                               tick: .milliseconds(5))
        await early.start(target, into: composer)
        #expect(early.idle && notHere.started == nil && missing.listened.isEmpty)
        #expect(early.note(for: target.composer) == "This iPhone cannot make the words. Try again later.")
        try await Self.until { missing.downloads.contains { VoiceLanguage.language(of: $0) == "en" } }

        // a transcriber that fails says the same line, and the microphone does not start
        let quiet = StandInMicrophone(), failing = StandInWords(installed: ["en"], live: ["en": Self.ship])
        failing.listenFails = true
        let broken = VoiceNotes(capture: quiet, words: failing, defaults: Self.defaults("voice-check-failing"),
                                tick: .milliseconds(5))
        await broken.start(target, into: composer)
        #expect(broken.idle && quiet.started == nil && composer.words.isEmpty)
        #expect(broken.note(for: target.composer) == "This iPhone cannot make the words. Try again later.")

        // no live words, and the hearing of the file fails: the same line, not "No words were heard."
        let deaf = StandInWords(installed: ["en"], live: [:])
        deaf.transcribeFails = true
        let unheard = VoiceNotes(capture: StandInMicrophone(), words: deaf, defaults: Self.defaults("voice-check-file"),
                                 tick: .milliseconds(5))
        await unheard.start(target, into: composer)
        unheard.stop()
        try await Self.until { unheard.idle }
        #expect(composer.words.isEmpty && composer.sounds.isEmpty && !deaf.transcribed.isEmpty)
        #expect(unheard.note(for: target.composer) == "This iPhone cannot make the words. Try again later.")
    }

    /// The bug that this stops: a stop square, a leave of the chat or the app's move to the back while the recording
    /// still starts, after which the microphone starts anyway, with no recording line to stop it.
    @MainActor @Test("a stop or a leave while the recording starts leaves the microphone off and the live words cancelled")
    func stopWhileItStarts() async throws {
        let capture = StandInMicrophone(), composer = StandInComposer()
        let words = StandInWords(installed: ["en"], live: ["en": Self.ship])
        words.holdsListen = true
        let voice = VoiceNotes(capture: capture, words: words, defaults: Self.defaults("voice-check-early-stop"),
                               tick: .milliseconds(5))
        let starting = Task { await voice.start(.chat("manager"), into: composer) }
        try await Self.until { words.waits }
        voice.stop()
        words.release()
        await starting.value
        try await Self.until { voice.idle }
        #expect(capture.started == nil, "the microphone started after the stop")
        #expect(words.lastListening?.cancelled == true && composer.words.isEmpty && composer.sounds.isEmpty)

        // he leaves the chat while the phone still asks for the words' permission: nothing starts after it
        let asking = StandInWords(installed: ["en"], live: ["en": Self.ship])
        asking.holdsPermission = true
        let other = StandInMicrophone()
        let left = VoiceNotes(capture: other, words: asking, defaults: Self.defaults("voice-check-early-leave"),
                              tick: .milliseconds(5))
        let target = VoiceTarget.chat("manager")
        let begun = Task { await left.start(target, into: composer) }
        try await Self.until { asking.waits }
        left.left(target.composer)
        asking.release()
        await begun.value
        #expect(left.idle && other.started == nil && asking.listened.isEmpty && left.note(for: target.composer) == nil)

        // the stop square, or the app's move to the back, while the phone still asks: nothing starts after it either
        let held = StandInWords(installed: ["en"], live: ["en": Self.ship])
        held.holdsPermission = true
        let third = StandInMicrophone()
        let stopped = VoiceNotes(capture: third, words: held, defaults: Self.defaults("voice-check-early-back"),
                                 tick: .milliseconds(5))
        let asked = Task { await stopped.start(target, into: composer) }
        try await Self.until { held.waits }
        stopped.stop()
        held.release()
        await asked.value
        #expect(stopped.idle && third.started == nil && held.listened.isEmpty)
    }

    /// The bug that this stops: a spoken key that goes to the hub inside the sound file, where no key check reads it.
    @MainActor @Test("words with a key in them stand in the field for the key line, and their sound is not staged")
    func aKeyInTheWords() async throws {
        let key = "Use this one: " + "sk-" + "ant-api03-" + String(repeating: "EXAMPLE", count: 4)
        try #require(KeyInText.contains(key))
        let composer = StandInComposer()
        let voice = VoiceNotes(capture: StandInMicrophone(),
                               words: StandInWords(installed: ["en"], live: ["en": VoiceHeard(words: key, confidence: 0.9,
                                                                                               locale: "en-US")]),
                               defaults: Self.defaults("voice-check-key"), tick: .milliseconds(5))
        await voice.start(.chat("manager"), into: composer)
        voice.stop()
        try await Self.until { voice.idle }
        #expect(composer.words == [key] && composer.sounds.isEmpty)
    }

    /// The bug that this stops: his voice note drawn twice in his bubble, as its play line and again as a file row, or
    /// an agent's sound that loses its file row.
    @Test("his voice note plays in his bubble and is not drawn again as a file; an agent's sound stays a file")
    func soundAndRows() {
        func file(_ id: Int, _ mime: String) -> MessageAttachment {
            MessageAttachment(id: id, name: "file-\(id)", mime: mime, size: 4_000,
                              sha256: String(repeating: "a", count: 64), created: 1_800_000_000)
        }
        let picture = file(3, "image/png"), sound = file(4, VoiceNote.mime), pdf = file(5, "application/pdf")
        let his = VoiceNote.split([picture, sound, pdf], fromAgent: false)
        #expect(his.sound?.id == 4 && his.rows.map(\.id) == [3, 5])
        let agents = VoiceNote.split([picture, sound], fromAgent: true)
        #expect(agents.sound == nil && agents.rows.map(\.id) == [3, 4])
    }

    /// The bug that this stops: typed words that go marked as spoken (an option, a correction, the agent's own words,
    /// or the next message), or spoken words that lose the mark at an edit or between two sends of one request.
    @Test("spoken words keep their mark through an edit and every send of their request, and nothing else takes it")
    func marks() throws {
        let defaults = Self.defaults("voice-check-marks")
        let hub = try MobileClient.address("http://127.0.0.1:9")
        let chat = "agent:manager", card = "need:7"
        VoiceMarks.mark(chat, in: defaults)
        let message = PendingRequest(hub: hub, database: "gen-1", client: "c", recipient: "manager",
                                     attachments: [61], text: "Move the export to the new server today.")
        VoiceMarks.take(for: message, composer: chat, recommended: nil, in: defaults)
        #expect(VoiceMarks.spoken(message.requestID, in: defaults) && !VoiceMarks.isMarked(chat, in: defaults))
        // the body says so at each send of the request, and a body with no mark has no field
        for _ in 0..<2 {
            let body = try JSONSerialization.jsonObject(with: MobileClient.body(of: message, spoken: true)) as? [String: Any]
            #expect(body?["spoken"] as? Bool == true && body?["text"] as? String == message.text)
            #expect(body?["attachments"] as? [Int] == [61])
        }
        let plain = try JSONSerialization.jsonObject(with: MobileClient.body(of: message, spoken: nil)) as? [String: Any]
        #expect(plain?["spoken"] == nil)
        #expect(VoiceMarks.flag(of: message, in: defaults) == true)
        // the next message of the composer is typed
        let typed = PendingRequest(hub: hub, database: "gen-1", client: "c", recipient: "manager", text: "Thanks.")
        VoiceMarks.take(for: typed, composer: chat, recommended: nil, in: defaults)
        #expect(!VoiceMarks.spoken(typed.requestID, in: defaults) && VoiceMarks.flag(of: typed, in: defaults) == nil)
        // an option, the ticked options, the agent's recommended words and a correction never take the mark, and the
        // dictated words that stand in the field keep theirs
        let others = [
            PendingRequest(hub: hub, database: "gen-1", client: "c", needID: 7, choice: 0, text: "Move it to the VPS"),
            PendingRequest(hub: hub, database: "gen-1", client: "c", needID: 7, choices: [0, 1], text: "A; B"),
            PendingRequest(hub: hub, database: "gen-1", client: "c", needID: 7, text: "Move it to the VPS"),
            PendingRequest(hub: hub, database: "gen-1", client: "c", recipient: "manager", replacesRequestID: "r-1",
                           text: "Move it today."),
        ]
        for (index, request) in others.enumerated() {
            let composer = index == 3 ? chat : card
            VoiceMarks.mark(composer, in: defaults)
            VoiceMarks.take(for: request, composer: composer, recommended: "Move it to the VPS", in: defaults)
            #expect(!VoiceMarks.spoken(request.requestID, in: defaults), "\(request.text)")
            #expect(VoiceMarks.isMarked(composer, in: defaults), "the dictated words lost their mark: \(request.text)")
            VoiceMarks.clear(composer, in: defaults)
        }
        // a correction's words were typed: its body says so, and the hub drops the note of the message it replaces
        let correction = others[3]
        #expect(VoiceMarks.flag(of: correction, in: defaults) == false)
        let corrected = try JSONSerialization.jsonObject(with: MobileClient.body(of: correction, spoken: false))
            as? [String: Any]
        #expect(corrected?["spoken"] as? Bool == false && corrected?["replaces_request_id"] as? String == "r-1")
        // his own words to the card do take it
        VoiceMarks.mark(card, in: defaults)
        let answer = PendingRequest(hub: hub, database: "gen-1", client: "c", needID: 7, text: "Move it, then tell me.")
        VoiceMarks.take(for: answer, composer: card, recommended: "Move it to the VPS", in: defaults)
        #expect(VoiceMarks.spoken(answer.requestID, in: defaults))
    }

    static let ship = VoiceHeard(words: "Ship it on Monday.", confidence: 0.9, locale: "en-US")

    /// A settings file of the check's own, whose last note was in English: the live words come in English whatever the
    /// simulator's languages.
    static func defaults(_ name: String) -> UserDefaults {
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defaults.set("en-US", forKey: VoiceLanguage.kept)
        return defaults
    }

    @MainActor static func until(_ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(done(), "it did not happen in 5 seconds")
    }
}

extension SampleFleetTests {
    /// **A voice note goes as its words, marked as spoken, with its sound as a file of the message** (decisions D1
    /// and D2; `VoiceNotes`, `VoiceMarks`, `MobileClient.body(of:spoken:)`): in a chat and on a card, the words stand in
    /// the field and the sound goes up as "Voice note.m4a", `audio/mp4`; his Send sends `"spoken": true` with them, also
    /// after he fixed a word, and the same body again after a send that got no answer and a start of the app. Words
    /// that he typed in their place go with no mark. The bugs that this stops: spoken words that reach the agent with
    /// no word that they can be wrong, a mark lost from a request that waited in the Outbox, typed words marked as
    /// spoken, and a sound that the hub refuses for its name or its type. In this suite, which runs one check at a
    /// time: a store that reads a hub writes what the sample fleet's checks compare.
    @MainActor @Test("a voice note goes as its words marked spoken and its sound, also again, and typed words do not",
                     .timeLimit(.minutes(1)))
    func aVoiceNoteGoesSpoken() async throws {
        try await VoiceHub.keepingThePhone {
            let holder = DeviceKey(account: "device-key-voice-check")
            try holder.remove()
            defer { try? holder.remove() }
            @MainActor func store() -> MobileStore {
                MobileStore(deviceKey: holder, signingKey: DeviceSigningKey(account: "voice-check-signing"),
                            recoveryKey: DeviceRecoveryKey(account: "voice-check-recovery"),
                            recoveryCopy: RecoveryCodeCopy(account: "voice-check-copy"),
                            client: MobileClient(answering: VoiceHub.host, with: VoiceHub.self))
            }
            let first = store()
            try #require(first.pending == nil, "the simulator holds a request of its own")
            first.addressText = VoiceHub.address
            await first.connect()
            try #require(first.canWrite && first.canChat(with: "manager") && first.supportsVoiceNotes)
            let spoken = VoiceHeard(words: "Move the export to the new server.", confidence: 0.9, locale: "en-US")
            let defaults = VoiceNoteTests.defaults("voice-check-store")
            let voice = VoiceNotes(capture: StandInMicrophone(),
                                   words: StandInWords(installed: ["en"], live: ["en": spoken]),
                                   defaults: defaults, tick: .milliseconds(5))
            let chat = MobileStore.stageKey(agent: "manager")
            @MainActor func record(into store: MobileStore, _ target: VoiceTarget) async throws {
                await voice.start(target, into: store)
                voice.stop()
                try await VoiceNoteTests.until { voice.idle && store.readyFiles(for: target.composer).count == 1 }
            }

            // the words stand in the field, and the sound went up as the hub keeps a voice note
            try await record(into: first, .chat("manager"))
            #expect(first.draft(for: "manager") == spoken.words)
            let staged = try #require(first.stagedFiles(for: chat).first)
            #expect(staged.name == VoiceNote.name && staged.mime == "audio/mp4")
            let upload = try #require(VoiceHub.requests.last { $0.path == "/ui/attachments" })
            #expect(upload.headers["x-fleet-name"] == "Voice note.m4a" && upload.headers["content-type"] == "audio/mp4")
            // he takes the words out and types others: they go with the sound and no mark
            let firstSound = try #require(staged.attachmentID)
            first.setDraft("", for: "manager")
            first.setDraft("Ship it on Monday.", for: "manager")
            await first.send(to: "manager")
            let typed = try #require(VoiceHub.bodies("/ui/messages").last)
            #expect(typed["text"] as? String == "Ship it on Monday." && typed["spoken"] == nil)
            #expect(typed["attachments"] as? [Int] == [firstSound] && first.pending == nil)

            // he fixes a word of a new note: the mark stays; the hub cuts the send, and after a start of the app Try
            // again sends the same body
            try await record(into: first, .chat("manager"))
            let sound = try #require(first.readyFiles(for: chat).first)
            first.setDraft(spoken.words.replacingOccurrences(of: "server.", with: "server today."), for: "manager")
            VoiceHub.cuts.withLock { $0 = 1 }
            await first.send(to: "manager")
            let cut = try #require(first.pending)
            let next = store()
            #expect(next.pending?.requestID == cut.requestID)
            await next.refresh()
            await next.retry()
            #expect(next.pending == nil)
            let sent = VoiceHub.bodies("/ui/messages").suffix(2)
            try #require(sent.count == 2)
            #expect(NSDictionary(dictionary: sent.first!) == NSDictionary(dictionary: sent.last!))
            #expect(sent.last?["spoken"] as? Bool == true && sent.last?["attachments"] as? [Int] == [sound])
            #expect(sent.last?["text"] as? String == "Move the export to the new server today.")

            // a card's answer in words: the same
            try await record(into: next, .answer(VoiceHub.card))
            #expect(next.answerDraft(for: VoiceHub.card) == spoken.words)
            let answerSound = try #require(next.readyFiles(for: MobileStore.stageKey(need: VoiceHub.card)).first)
            await next.send(needID: VoiceHub.card)
            let answer = try #require(VoiceHub.bodies("/ui/needs/\(VoiceHub.card)").last)
            #expect(answer["answer"] as? String == spoken.words && answer["spoken"] as? Bool == true)
            #expect(answer["attachments"] as? [Int] == [answerSound] && next.pending == nil)
        }
    }
}

extension SampleFleetTests {
    /// A recording of the check's own in the sample, which hears `VoiceNoteTests.ship`.
    @MainActor private static func sampleVoice(_ microphone: StandInMicrophone, _ name: String) -> VoiceNotes {
        VoiceNotes(capture: microphone, words: StandInWords(installed: ["en"], live: ["en": VoiceNoteTests.ship]),
                   defaults: VoiceNoteTests.defaults(name), tick: .milliseconds(5))
    }

    /// **A voice note in the sample fleet, which App Review looks at** (`MobileStore.stageInSample`, `sampleSound`): the
    /// microphone stands in a chat, the words stand in the field, and at Send the sample refuses them as it refuses
    /// typed ones. The sound stays in this phone's memory: the chip and the message's bubble find it there. The bugs
    /// that this stops: a sample that sends a file to a server; a sample that keeps his voice, or a mark of spoken words
    /// ("agent:manager" is every fleet's), on the phone; a reviewer who finds no microphone, finds it only once (a sound
    /// left in the composer hides it, in a chat or on a card), or a bubble with no sound; a Discard that loses the sound,
    /// also of a voice note with no words; and old sounds that stay in memory with no bound.
    @MainActor @Test("a voice note in the sample is refused as typed words are, and its sound never leaves the phone",
                     .timeLimit(.minutes(1)))
    func aVoiceNoteInTheSample() async throws {
        try await VoiceHub.keepingThePhone {
            let store = SampleWatch.store()
            try #require(store.pending == nil, "the simulator holds a request of its own")
            store.startSample()
            defer { store.leaveSample() }
            await store.refresh()
            // a mark of his own fleet's chat: the sample neither takes it nor clears it
            VoiceMarks.mark(MobileStore.stageKey(agent: "manager"))
            let before = SampleWatch.onThisPhone()
            let chat = MobileStore.stageKey(agent: "manager"), words = VoiceNoteTests.ship.words
            @MainActor func microphoneShows() -> Bool {
                VoiceNote.showsInChat(features: store.features, phoneReady: true, words: store.draft(for: "manager"),
                                      correcting: false, canChat: store.canChat(with: "manager"),
                                      staged: !store.stagedFiles(for: chat).isEmpty)
            }
            #expect(microphoneShows(), "the sample has no microphone")
            let microphone = StandInMicrophone()
            let voice = Self.sampleVoice(microphone, "voice-check-sample")
            await voice.start(.chat("manager"), into: store)
            voice.stop()
            try await VoiceNoteTests.until { voice.idle && !store.stagedFiles(for: chat).isEmpty }

            // the words stand in the field, and the chip plays the sound from this phone
            #expect(store.draft(for: "manager") == words && store.fileError == nil)
            let chip = try #require(store.stagedFiles(for: chat).first)
            #expect(chip.name == VoiceNote.name && chip.mime == VoiceNote.mime && !store.filesAreWaiting(for: chat))
            #expect(store.stagedBytes(chip) == microphone.sound)

            // at Send the words are refused as typed ones, the bubble has the sound, and the microphone stands again
            await store.send(to: "manager")
            let refused = try #require(store.pending)
            #expect(refused.text == words && refused.notSentLine == "Not sent: This is a sample.")
            let sound = try #require(store.sampleSound(of: refused), "the bubble has no sound")
            #expect(store.heldBytes(of: sound) == microphone.sound)
            #expect(microphoneShows(), "the microphone does not come back")

            // Discard gives both back; a voice note that he sends with no words comes back too
            store.discardRefused()
            #expect(store.draft(for: "manager") == words)
            let back = try #require(store.stagedFiles(for: chat).first, "Discard lost the sound")
            #expect(store.stagedBytes(back) == microphone.sound)
            store.setDraft("", for: "manager")
            await store.send(to: "manager")
            let alone = try #require(store.pending)
            try #require(alone.text.isEmpty && alone.refusal != nil && store.sampleSound(of: alone) != nil)
            store.discardRefused()
            let again = try #require(store.stagedFiles(for: chat).first, "Discard lost a voice note with no words")
            #expect(store.stagedBytes(again) == microphone.sound && store.draft(for: "manager").isEmpty)

            // two voice Sends: the first sound leaves memory with its request, and the x takes the second out
            await store.send(to: "manager")
            let first = try #require(store.pending.flatMap { store.sampleSound(of: $0) })
            await voice.start(.chat("manager"), into: store)
            voice.stop()
            try await VoiceNoteTests.until { voice.idle && !store.stagedFiles(for: chat).isEmpty }
            await store.send(to: "manager")
            let second = try #require(store.pending.flatMap { store.sampleSound(of: $0) })
            #expect(second.id != first.id && store.heldBytes(of: first) == nil, "the first sound stays in memory")
            #expect(store.heldBytes(of: second) == microphone.sound)
            store.discardRefused()
            let last = try #require(store.stagedFiles(for: chat).first)
            store.removeStaged(last, for: chat)
            #expect(store.stagedFiles(for: chat).isEmpty && store.heldBytes(of: second) == nil)

            // a card's answer: its chip goes with the refused answer, so the card's microphone stands again
            let card = MobileStore.stageKey(need: 2)
            await store.stage(microphone.sound, name: VoiceNote.name, mime: VoiceNote.mime, for: card)
            try #require(store.readyFiles(for: card).count == 1 && store.answerDraft(for: 2).isEmpty)
            await store.send(needID: 2)
            #expect(store.pending?.needID == 2 && store.pending?.refusal != nil)
            #expect(store.stagedFiles(for: card).isEmpty, "the refused answer's chip hides the card's microphone")

            // no request carried the sound, and nothing of it is on the phone's disk
            let seen = SampleWatch.seen.withLock { $0 }
            #expect(seen.contains { $0.method == "POST" && $0.path == "/ui/messages" })
            #expect(!seen.contains { $0.path.hasPrefix("/ui/attachments") || $0.body.range(of: microphone.sound) != nil },
                    "the sample sent the sound")
            #expect(SampleWatch.onThisPhone() == before)
        }
    }

    /// **The sample's voice notes end with it** (`MobileStore.endSample`, `VoiceNotes.finish`): one that waits in a
    /// composer, and one whose words are still being made at Leave. The bug that this stops: a recording of the sample
    /// that stands in the composer of his own manager after he joined his fleet, and goes up to his hub.
    @MainActor @Test("a voice note of the sample ends with it, also one whose words are still being made",
                     .timeLimit(.minutes(1)))
    func aVoiceNoteEndsWithTheSample() async throws {
        try await VoiceHub.keepingThePhone {
            let store = SampleWatch.store()
            try #require(store.pending == nil, "the simulator holds a request of its own")
            let chat = MobileStore.stageKey(agent: "manager")
            let before = SampleWatch.onThisPhone(), draft = store.draft(for: "manager")
            let files = store.stagedFiles(for: chat)
            store.startSample()
            await store.refresh()
            let voice = Self.sampleVoice(StandInMicrophone(), "voice-check-sample-end")
            await voice.start(.chat("manager"), into: store)
            voice.stop()
            try await VoiceNoteTests.until { voice.idle && !store.stagedFiles(for: chat).isEmpty }
            let waits = try #require(store.stagedFiles(for: chat).first)
            store.setDraft("", for: "manager")
            await voice.start(.chat("manager"), into: store)
            voice.stop()
            #expect(!voice.idle)
            store.leaveSample()
            try await VoiceNoteTests.until { voice.idle }
            #expect(store.draft(for: "manager") == draft && store.stagedFiles(for: chat) == files)
            #expect(store.stagedBytes(waits) == nil, "the sound outlives the sample")
            #expect(SampleWatch.onThisPhone() == before)
        }
    }
}

/// The microphone of a check: it writes a few bytes as the sound, and says the seconds and the loudness it is given.
@MainActor private final class StandInMicrophone: VoiceCapture {
    var seconds: TimeInterval = 0
    var level: Float = 0.5
    var allows = true
    let sound = Data("the sound of a voice note".utf8)
    private(set) var started: URL?
    private(set) var stops = 0

    func allowed() async -> Bool { allows }
    func start(into file: URL, words format: AVAudioFormat?, take: (@Sendable (AVAudioPCMBuffer) -> Void)?) throws {
        try sound.write(to: file)
        started = file
    }
    func stop() { stops += 1 }
}

/// The transcriber of a check: what it hears live and in a file, by language, and which languages are on the phone.
private final class StandInWords: VoiceWords, @unchecked Sendable {
    private let lock = NSLock()
    private let installed: Set<String>
    private let live: [String: VoiceHeard]
    private let file: [String: VoiceHeard]
    private var heardLive: [String] = []
    private var heardFiles: [String] = []
    private var asked: [String] = []
    private var held: CheckedContinuation<Void, Never>?
    private var listenings: [StandInListening] = []
    /// The live hearing waits for `release()`, as a slow start of the transcriber does; or the question for the words'
    /// permission, as its alert does.
    var holdsListen = false
    var holdsPermission = false
    /// The live hearing fails, as a transcriber that does not start; the hearing of the file fails.
    var listenFails = false
    var transcribeFails = false

    init(installed: Set<String>, live: [String: VoiceHeard], file: [String: VoiceHeard] = [:]) {
        self.installed = installed
        self.live = live
        self.file = file
    }

    var listened: [String] { lock.withLock { heardLive } }
    var transcribed: [String] { lock.withLock { heardFiles } }
    var downloads: [String] { lock.withLock { asked } }
    /// A live hearing waits for its release now.
    var waits: Bool { lock.withLock { held != nil } }
    var lastListening: StandInListening? { lock.withLock { listenings.last } }

    func release() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { held = nil }
            return held
        }
        waiting?.resume()
    }

    func allowed() async -> Bool {
        if holdsPermission { await withCheckedContinuation { waiting in lock.withLock { held = waiting } } }
        return true
    }
    func locale(for identifier: String) async -> String? {
        VoiceLanguage.pair.contains(VoiceLanguage.language(of: identifier)) ? identifier : nil
    }
    func isInstalled(_ locale: String) async -> Bool { installed.contains(VoiceLanguage.language(of: locale)) }
    func install(_ locale: String) async -> Bool {
        lock.withLock { asked.append(locale) }
        return false
    }
    func listen(in locale: String, words: @escaping @MainActor @Sendable (String) -> Void) async throws -> any VoiceListening {
        lock.withLock { heardLive.append(locale) }
        if holdsListen { await withCheckedContinuation { waiting in lock.withLock { held = waiting } } }
        if listenFails { throw VoiceFault.noWords }
        let heard = live[VoiceLanguage.language(of: locale)] ?? VoiceHeard(words: "", confidence: nil, locale: locale)
        await words(heard.words)
        let listening = StandInListening(heard: heard)
        lock.withLock { listenings.append(listening) }
        return listening
    }
    func transcribe(_ file: URL, in locale: String) async throws -> VoiceHeard {
        lock.withLock { heardFiles.append(locale) }
        if transcribeFails { throw VoiceFault.noWords }
        return self.file[VoiceLanguage.language(of: locale)] ?? VoiceHeard(words: "", confidence: nil, locale: locale)
    }
}

private final class StandInListening: VoiceListening, @unchecked Sendable {
    let heard: VoiceHeard
    private let lock = NSLock()
    private var ended = false
    init(heard: VoiceHeard) { self.heard = heard }
    var format: AVAudioFormat? { nil }
    /// The recording cancelled this hearing.
    var cancelled: Bool { lock.withLock { ended } }
    func take(_ buffer: AVAudioPCMBuffer) {}
    func finish() async -> VoiceHeard { heard }
    func cancel() async { lock.withLock { ended = true } }
}

/// The composer of a check: the words and the sounds that a recording left in it.
@MainActor private final class StandInComposer: VoiceComposer {
    var words: [String] = []
    var sounds: [Data] = []
    func put(_ words: String, into target: VoiceTarget) { self.words.append(words) }
    func stage(_ sound: Data, into target: VoiceTarget) async { sounds.append(sound) }
    func takes(_ target: VoiceTarget) -> Bool { true }
}

/// **The sample fleet's address, as a check sees it**: `SampleHub` answers each request, and the check keeps it with its
/// body. The app that hosts the checks refuses every other host before a request goes (`MobileClient`).
private final class SampleWatch: URLProtocol {
    static let seen = Mutex<[VoiceHub.Seen]>([])

    /// A store whose sample is watched from now on.
    @MainActor static func store() -> MobileStore {
        seen.withLock { $0 = [] }
        return MobileStore(client: MobileClient(answering: SampleHub.host, with: SampleWatch.self))
    }

    /// What the store keeps on this phone of its composers: the drafts, the staged files with their bytes, and the marks
    /// of spoken words.
    static func onThisPhone() -> NSDictionary {
        let staged = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FleetMobile/staged")
        var kept: [String: Any] = ["bytes": ((try? FileManager.default.contentsOfDirectory(atPath: staged.path)) ?? []).sorted()]
        for name in ["agentDrafts", "answerDrafts", "stagedFiles", VoiceMarks.composersKey, VoiceMarks.requestsKey] {
            kept[name] = UserDefaults.standard.object(forKey: name) ?? "none"
        }
        return kept as NSDictionary
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.lowercased() == SampleHub.host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.seen.withLock {
            $0.append(VoiceHub.Seen(method: request.httpMethod ?? "GET", path: request.url?.path ?? "", headers: [:],
                                    body: VoiceHub.body(of: request)))
        }
        let answer = SampleHub.answer(request)
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1",
                                             headerFields: answer.headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// **A hub that takes voice notes, as a check sees it** (`SampleFleetTests.aVoiceNoteGoesSpoken`): the manager alone
/// and one open card of the manager's, on a hub that takes files and voice notes. It keeps each request with its body,
/// gives each file a number of its own, confirms each message and each answer with the numbers of their files, and cuts
/// as many writes as `cuts` says with no answer, as a lost network does. Its address is under `.invalid`, which no
/// network has: only this protocol answers it.
private final class VoiceHub: URLProtocol {
    static let host = "voice-check.founderizer.invalid"
    static let address = "http://\(host)"
    static let card = 7
    static let database = "gen-voice"

    struct Seen: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }
    static let seen = Mutex<[Seen]>([])
    static let cuts = Mutex(0)
    private static let files = Mutex(60)

    static var requests: [Seen] { seen.withLock { $0 } }

    /// The bodies of the writes to `path`, in order.
    static func bodies(_ path: String) -> [[String: Any]] {
        requests.filter { $0.method == "POST" && $0.path == path }
            .compactMap { (try? JSONSerialization.jsonObject(with: $0.body)) as? [String: Any] }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.lowercased() == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let method = request.httpMethod ?? "GET", path = request.url?.path ?? ""
        let headers = (request.allHTTPHeaderFields ?? [:])
            .reduce(into: [String: String]()) { $0[$1.key.lowercased()] = $1.value }
        let body = Self.body(of: request)
        Self.seen.withLock { $0.append(Seen(method: method, path: path, headers: headers, body: body)) }
        if method == "POST", path != "/ui/attachments", Self.cuts.withLock({ left in
            defer { left = max(0, left - 1) }
            return left > 0
        }) {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let (status, answer) = Self.answer(method, path, headers, body)
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                                    headerFields: ["Content-Type": "application/json"])
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func answer(_ method: String, _ path: String, _ headers: [String: String], _ body: Data) -> (Int, Data) {
        switch (method, path) {
        case ("GET", "/ui/mobile"):
            return (200, json(fleet))
        case ("GET", "/ui/mobile/chat/manager"):
            return (200, json(["db": database, "agent": "manager", "items": [Any](), "cursor": 0]))
        case ("POST", "/ui/attachments"):
            let id = files.withLock { $0 += 1; return $0 }
            return (200, json(["id": id, "name": headers["x-fleet-name"] ?? "file", "mime": headers["content-type"] ?? "",
                               "size": body.count, "sha256": MessageAttachment.digest(body), "created": 1_800_000_200,
                               "kept": NSNull()]))
        case ("POST", "/ui/messages"), ("POST", "/ui/needs/\(card)"):
            let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            var receipt: [String: Any] = ["ok": true, "request_id": fields["request_id"] ?? "", "event_id": 201,
                                          "created": 1_800_000_100, "replayed": false,
                                          "client": headers["x-fleet-client"] ?? ""]
            if let files = fields["attachments"] { receipt["attachments"] = files }
            return (200, json(receipt))
        default:
            return (404, json(["error": "not found"]))
        }
    }

    /// The hub's compact read: the manager, and its one open card.
    private static var fleet: [String: Any] {
        ["schema_version": 1, "db": database, "time": 1_800_000_000,
         "ui_features": ["mobile", "attachments", "need_options", VoiceNote.feature],
         "agents": [["name": "manager", "role": "manager", "runtime": "claude", "open_tasks": 0, "usage": []]],
         "needs": [["id": card, "by": "manager", "title": "Move the export to another machine?",
                    "why": "mini has been silent for 20 minutes.", "todo": "", "raised": 1_799_999_000,
                    "answer": NSNull(), "answered": NSNull(), "options": ["Move it to the VPS", "Wait for mini"],
                    "voice": true]],
         "tasks": [], "recent": [], "holds": [], "outcomes": []]
    }

    private static func json(_ value: Any) -> Data { (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8) }

    fileprivate static func body(of request: URLRequest) -> Data {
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
    /// marks of spoken words, and no request in the Outbox.
    @MainActor static func keepingThePhone(_ body: () async throws -> Void) async throws {
        seen.withLock { $0 = [] }
        cuts.withLock { $0 = 0 }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FleetMobile")
        let files = ["snapshot.json", "chats.json"].map { support.appendingPathComponent($0) }
        let kept = files.map { try? Data(contentsOf: $0) }
        let names = ["hubAddress", "mobileRepliesSeen", "composersPlace", "answerDraftsPlace", "agentDrafts",
                     "answerDrafts", "stagedFiles", VoiceMarks.composersKey, VoiceMarks.requestsKey]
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
