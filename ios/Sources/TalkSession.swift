@preconcurrency import AVFoundation
import FleetCore
import Foundation
import Observation

/// **The microphone of a talk**: the phone's own with its echo control (`TalkAudio`), and a stand-in in the tests.
@MainActor protocol TalkMicrophone: AnyObject {
    /// The owner lets the app use the microphone; the first call asks him.
    func allowed() async -> Bool
    /// Starts the talk's sound: the microphone, and the voice and the soft sound beside it.
    func start() throws
    /// The hearing that the microphone's sound goes to now, in its own format; nil: the sound goes nowhere.
    func feed(_ listening: (any VoiceListening)?)
    /// Mute: the sound goes nowhere and the microphone takes none, while the voice goes on.
    var muted: Bool { get set }
    /// How loud the last piece was, 0 to 1.
    var level: Float { get }
    /// A call or another app took the sound (true), or gave it back (false).
    var interrupted: (@MainActor (Bool) -> Void)? { get set }
    /// The app ends: the talk ends with it.
    var ended: (@MainActor () -> Void)? { get set }
    /// Stops all of it and gives the sound back to the other apps.
    func stop()
}

/// **The voice of a talk**: Apple's (`TalkAudio`), and a stand-in in the tests.
@MainActor protocol TalkSpeaker: AnyObject {
    /// Says the words one after the other, and calls `done` once when the last one has been said (never after `hush`).
    func say(_ speech: [TalkSpeech], done: @escaping @MainActor () -> Void)
    /// Stops the words at once.
    func hush()
    /// The soft sound of a wait plays, again and again.
    var waits: Bool { get set }
}

/// The time of a talk, from any start: the phone's clock, and a clock that a check moves itself.
@MainActor protocol TalkClock: AnyObject {
    var now: Duration { get }
}

/// The phone's own clock, from the talk's start.
@MainActor final class TalkTime: TalkClock {
    private let start = ContinuousClock.now
    var now: Duration { ContinuousClock.now - start }
}

/// What came of a write of a talk (`TalkFleet`).
enum TalkSent: Equatable, Sendable {
    /// The hub took it, with its request's number.
    case sent(UUID)
    /// Words with a key's shape: nothing went.
    case key
    /// It did not go, and why, in the words that the phone says.
    case refused(String)
    /// The hub did not answer: the connection is lost.
    case lost
}

/// What the agent's chat says of his words of a talk.
enum TalkReply: Equatable, Sendable {
    case waiting
    /// The agent's reply, as it wrote it.
    case reply(String)
    /// Something that is not the agent's work holds its answer: a usage limit, a server that does not answer.
    case blocked(String)
    /// The agent read the words and ended its turn with no reply.
    case over
}

/// One open task, as a talk names it.
struct TalkTask: Equatable, Sendable {
    let id: Int
    let title: String
    let agent: String
    /// Its agent works on it now.
    let works: Bool
}

/// **What a talk reads and writes of the fleet**: the store (`MobileStore`), the sample fleet's talk (`SampleTalk`), and
/// a stand-in in the tests. A write goes only after his words or his spoken yes (`TalkSession`).
@MainActor protocol TalkFleet: AnyObject {
    /// The open items of Needs you, and the tasks that only he can move, in their words.
    var talkNeeds: [OwnerNeed] { get }
    var talkOwnerTasks: [(title: String, words: String)] { get }
    /// The open tasks.
    var talkTasks: [TalkTask] { get }
    /// The agent's newest reply in its chat.
    func lastReply(of agent: String) -> String?
    /// What the agent's chat says of his words of request `request`.
    func reply(to request: UUID, from agent: String) -> TalkReply
    /// The hub answers.
    var reachable: Bool { get }
    /// His words, to the agent's chat, marked as words of a talk when `talk`.
    func say(_ words: String, to agent: String, talk: Bool) async -> TalkSent
    /// New work for the Manager, as the phone's goal route sends it.
    func work(_ words: String, talk: Bool) async -> TalkSent
    /// His answer to an open card.
    func answer(_ need: Int, _ press: MobileStore.WaitingPress) async -> TalkSent
    /// A task's Pause or Stop.
    func control(_ task: Int, _ action: ControlAction) async -> TalkSent
    /// This talk runs (nil: it ended): the reads and this phone's key stay while the screen is locked, as long as it
    /// is alive and not ended, and it hears the app's leave and return (`TalkSession.behind`).
    func keep(_ talk: TalkSession?)
}

/// **A talk with one agent** (owner feature `voice_talk`; the owner's yes of 25 November 2026 to elements 6, 7 and 8 of
/// the voice study, way A): it listens, sends his sentence when he stops, waits for the agent's reply with a soft
/// sound, reads it aloud, and listens again. The phone answers three questions itself (`TalkWords.Meaning`). An answer
/// to a card, new work and a task's Pause or Stop go only after the phone has said them back and he said yes or
/// pressed Yes (element 8). **Never by voice**: a key, and a card that takes no answer by voice (`TalkWords.neverGoes`,
/// `VoiceNote.answersByVoice`).
///
/// Its rules are here, with no sound: the microphone, the transcriber, the voice, the clock and the fleet are given to
/// it, and a check gives stand-ins. Each of its waits is a time that its clock reaches (`tick`). **End, a minute of
/// silence while it listens, and a connection lost for 15 seconds end it**, and then no microphone, no clock and no
/// task of it runs, and the fleet is told (`TalkFleet.keep`).
@MainActor @Observable final class TalkSession {
    /// What the talk does now.
    enum State: Equatable, Sendable { case starting, listening, sending, answering, speaking, asks, ended }

    /// **What the phone says back and waits for a yes on** (element 8).
    struct ReadBack: Equatable, Sendable {
        enum Act: Equatable, Sendable {
            case answer(Int, MobileStore.WaitingPress)
            case work(String)
            case control(Int, ControlAction)
        }
        let act: Act
        /// What the phone says and shows: "Answer Manager's question: “Move it to the VPS”?"
        let question: String
        /// The card's title, under it.
        let subject: String?
    }

    /// The end of a sentence: this long after its last word.
    static let sentenceEnd: Duration = .milliseconds(1200)
    /// A talk that hears nothing this long while it listens ends.
    static let silence: Duration = .seconds(60)
    /// The phone's own words that reach the transcriber this long after its voice ended are its late echo.
    static let lateEcho: Duration = .seconds(1)
    /// A read-back, or "Which one?", that hears nothing this long is a no.
    static let yesWait: Duration = .seconds(8)
    /// **The loop's bound**: a reply that does not come in this long, or a call that lasts this long, ends the talk.
    static let longest: Duration = .seconds(600)
    /// A hub that does not answer this long is a lost connection.
    static let lost: Duration = .seconds(15)
    /// The bars of the ring.
    static let bars = 6
    /// **The most that a talk runs after the screen locks** (the Vault area's bound of 25 November 2026): this phone's
    /// key stays in memory only so long, whatever is said near the phone. From the leave, on the talk's own clock.
    static let lockedMost: Duration = .seconds(600)

    /// The agent of the talk, and the agent that takes new work.
    let agent: String
    static let manager = "manager"
    /// The book by which the talk's words name each agent (`init`).
    @ObservationIgnored let names: AgentNames

    private(set) var state: State = .starting
    /// His last words, or what the phone asks him (a read-back, "Which one?", a key's line).
    private(set) var words = ""
    /// The agent's last reply as it was read, or the phone's own answer: "Before:".
    private(set) var before: String?
    /// Why the talk cannot run: a refused permission, words that this phone cannot make. It stands in the state's place.
    private(set) var problem: String?
    private(set) var readBack: ReadBack?
    private(set) var muted = false
    /// How loud the newest pieces were, the newest last.
    private(set) var levels: [Float] = Array(repeating: 0, count: bars)

    @ObservationIgnored private let fleet: any TalkFleet
    @ObservationIgnored private let microphone: any TalkMicrophone
    @ObservationIgnored private let speech: any VoiceWords
    @ObservationIgnored private let speaker: any TalkSpeaker
    @ObservationIgnored private let clock: any TalkClock
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let every: Duration?

    @ObservationIgnored private var locale: String?
    /// The hearing that runs, and its number: a word of an older one counts for nothing.
    @ObservationIgnored private var listening: (any VoiceListening)?
    @ObservationIgnored private var hearing = 0
    /// His words since the hearing began, and when they last changed.
    @ObservationIgnored private var heard = ""
    @ObservationIgnored private var heardAt: Duration?
    /// When the last thing happened while it listens: the minute of silence counts from it.
    @ObservationIgnored private var quietSince: Duration = .zero
    /// When the phone ended its question (a read-back, "Which one?"): the 8 seconds count from it.
    @ObservationIgnored private var askedAt: Duration?
    /// "Which one?": what he answers, and the ones that he chooses from.
    @ObservationIgnored private var choice: Choice?
    /// The words that the phone said while this hearing ran: their echo is no word of his.
    @ObservationIgnored private var echo = ""
    /// The transcriber's words of this hearing as they stand, and as they stood when the voice ended: only the words
    /// after these are his then, and the echo filter takes nothing of them (nil while the voice speaks).
    @ObservationIgnored private var raw = ""
    @ObservationIgnored private var cut: [String]?
    /// When the voice ended: the transcriber's words come a few hundred ms after the sound (`lateEcho`).
    @ObservationIgnored private var cutAt: Duration?
    /// The words that the voice says now, and their number.
    @ObservationIgnored private var saying: [TalkSpeech] = []
    @ObservationIgnored private var said = 0
    @ObservationIgnored private var afterSaying: After = .listen
    /// His words that wait for the agent's reply.
    @ObservationIgnored private var waitingFor: (request: UUID, since: Duration)?
    @ObservationIgnored private var lostSince: Duration?
    /// A call took the sound, since then.
    @ObservationIgnored private var pausedAt: Duration?
    /// A sentence is being finished, and nothing else is decided meanwhile.
    @ObservationIgnored private var finishing = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var work: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var works = 0
    /// **Since when the screen is locked**, on the talk's clock (the leave that `TalkFleet.keep` told): while it is,
    /// the talk answers no card and stops no task, a call ends it, and `lockedMost` after it, it ends.
    @ObservationIgnored private var lockedAt: Duration?
    /// The language of the replies when their words do not tell.
    @ObservationIgnored private var language = TalkWords.appLanguage

    /// What a choice answers.
    private enum Choice {
        case answer(String, [OwnerNeed])
        case control(ControlAction, [TalkTask])

        var titles: [String] {
            switch self {
            case .answer(_, let needs): needs.map(\.shownTitle)
            case .control(_, let tasks): tasks.map(\.title)
            }
        }
    }

    /// What follows the voice's words.
    private enum After { case listen, ask, answer }

    /// `every`: how often the talk looks at its clock; nil in a check, which calls `tick()` itself.
    /// `names`: the book of the agents' roles that the talk's words name them by: the app's one book, which the store
    /// fills from each reading; a check gives a book of its own, which no other check changes while the talk runs.
    /// Only here is the app's book the default: each function of the talk's words takes the book with no default, so
    /// a call that forgets it does not build.
    init(agent: String, fleet: any TalkFleet, microphone: any TalkMicrophone, speech: any VoiceWords,
         speaker: any TalkSpeaker, clock: any TalkClock, defaults: UserDefaults = .standard,
         every: Duration? = .milliseconds(100), names: AgentNames = .shared) {
        self.agent = agent
        self.names = names
        self.fleet = fleet
        self.microphone = microphone
        self.speech = speech
        self.speaker = speaker
        self.clock = clock
        self.defaults = defaults
        self.every = every
    }

    // MARK: What shows

    /// **The talk's Talk button** (element 6): on a hub that takes words of a talk, on a phone that makes the words
    /// itself, in a chat that takes messages.
    static func shows(features: Set<String>, phoneReady: Bool, canChat: Bool) -> Bool {
        features.contains("voice_talk") && phoneReady && canChat
    }

    /// The state in one word (element 7), or the line of what stops the talk.
    var stateWords: String {
        if let problem { return problem }
        // while the phone says a read-back, it asks him already (as drawn)
        if state == .speaking, readBack != nil { return Self.words(of: .asks, agent: agent, names: names) }
        return Self.words(of: state, agent: agent, names: names)
    }

    static func words(of state: State, agent: String, names: AgentNames) -> String {
        switch state {
        case .starting, .listening: String(l10n: "Listening")
        case .sending: String(l10n: "Sending")
        case .answering: String(l10n: "\(names.label(agent)) is answering")
        case .speaking: String(l10n: "Speaking")
        case .asks: String(l10n: "Asks you")
        case .ended: ""
        }
    }

    // MARK: Start and End

    /// **The press of Talk**: the permissions, the language of the words, the sound, and the first hearing. A refused
    /// permission, or words that this phone cannot make, say so in the state's place, and nothing runs.
    func start() async {
        guard state == .starting, problem == nil else { return }
        fleet.keep(self)
        guard await microphone.allowed() else {
            return refuse(String(l10n: "Founderizer may not use the microphone. Allow it in the iPhone's Settings."))
        }
        guard state != .ended else { return }
        guard await speech.allowed() else {
            return refuse(String(l10n: "Founderizer may not turn your speech into words. Allow it in the iPhone's Settings."))
        }
        var found: String?
        for identifier in VoiceLanguage.live(last: defaults.string(forKey: VoiceLanguage.kept),
                                             preferred: Locale.preferredLanguages) {
            if let locale = await speech.locale(for: identifier) { found = locale; break }
        }
        guard state != .ended else { return }
        guard let found, await speech.isInstalled(found) else {
            if let found { Task { [speech] in _ = await speech.install(found) } }
            return refuse(VoiceNotes.cannotMake)
        }
        guard state != .ended else { return }
        locale = found
        language = VoiceLanguage.language(of: found) == "es" ? "es" : "en"
        microphone.interrupted = { [weak self] began in self?.interrupt(began) }
        microphone.ended = { [weak self] in self?.end() }
        do { try microphone.start() } catch { return refuse(VoiceNotes.cannotMake) }
        state = .listening
        quietSince = clock.now
        if let every {
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: every)
                    guard let self, !Task.isCancelled else { return }
                    self.tick()
                }
            }
        }
        listen()
    }

    /// The talk cannot run: its line says why, and nothing of it stays but End.
    private func refuse(_ line: String) {
        guard state != .ended else { return }
        problem = line
        microphone.stop()
        fleet.keep(nil)
    }

    /// **End** (also a minute of silence, a lost connection and the loop's bound): the voice, the soft sound, the
    /// microphone, the hearing, the clock and every task of the talk stop, and the fleet lets the screen's lock take
    /// the reads and the key again.
    func end() {
        guard state != .ended else { return }
        state = .ended
        ticker?.cancel()
        ticker = nil
        for task in work.values { task.cancel() }
        work = [:]
        dropHearing()
        speaker.waits = false
        speaker.hush()
        microphone.interrupted = nil
        microphone.ended = nil
        microphone.stop()
        waitingFor = nil
        readBack = nil
        choice = nil
        lockedAt = nil
        fleet.keep(nil)
    }

    /// No task of the talk runs: a check asks it after End.
    var idle: Bool { ticker == nil && work.isEmpty && listening == nil }
    /// A sentence is being decided, or a task of the talk runs: a check waits for its end.
    var busy: Bool { finishing || !work.isEmpty }
    /// How many times the talk looked at its clock: a check sees its clock stop at End.
    @ObservationIgnored private(set) var ticks = 0

    // MARK: The lock

    /// The screen is locked, or another app is in front, while the key stays for the talk.
    var locked: Bool { lockedAt != nil }

    /// The app left (true) or came back (false): the lock's clock starts at the leave, and an unlock lifts its bounds.
    func behind(_ now: Bool) {
        guard state != .ended else { return }
        // **a talk that a call paused ends at the leave**: a paused talk has no bound that ends it while locked
        if now, pausedAt != nil { return end() }
        lockedAt = now ? (lockedAt ?? clock.now) : nil
    }

    /// **While locked, no card answer and no Stop** go, also after a yes that was asked before the lock: the line says
    /// where they wait. Words to a chat, new work and a Pause go.
    private func refusedWhileLocked(_ act: ReadBack.Act) -> String? {
        guard locked else { return nil }
        switch act {
        case .answer: return TalkWords.never
        case .control(_, .stop): return TalkWords.stopLocked
        case .work, .control: return nil
        }
    }

    // MARK: His presses

    /// **Mute**: the microphone only. The voice goes on, and so does a wait.
    func toggleMute() {
        guard state != .ended, problem == nil else { return }
        muted.toggle()
        microphone.muted = muted
        quietSince = clock.now
        if muted {
            heard = ""
            heardAt = nil
        } else if [.listening, .asks, .speaking].contains(state) {
            listen()
        }
    }

    /// **Yes or No of the read-back** (element 8): Yes is the one step that sends it.
    func press(yes: Bool) {
        guard state == .asks, readBack != nil else { return }
        if yes { confirm() } else { decline() }
    }

    // MARK: The clock

    /// **The talk looks at its clock**: the end of his sentence, the 8 seconds of a question, the minute of silence,
    /// the agent's reply, a lost connection and the loop's bound.
    func tick() {
        ticks += 1
        guard state != .ended, problem == nil else { return }
        let now = clock.now
        levels = Array((levels + [state == .listening && !muted ? microphone.level : 0]).suffix(Self.bars))
        // **10 minutes after the lock, the talk ends**, whatever it does (one tick early, so never later)
        if let lockedAt, now - lockedAt >= Self.lockedMost - (every ?? .zero) { return end() }
        if fleet.reachable { lostSince = nil } else {
            let since = lostSince ?? now
            lostSince = since
            if now - since >= Self.lost { return end() }
        }
        if let pausedAt {
            if now - pausedAt >= Self.longest { end() }
            return
        }
        guard !finishing else { return }
        switch state {
        case .listening, .asks:
            if let at = heardAt, now - at >= Self.sentenceEnd, !heard.isEmpty {
                // (decided once: no word and no tick counts until it is)
                finishing = true
                heardAt = nil
                run { await $0.endSentence() }
            } else if heardAt == nil, let asked = askedAt, readBack != nil || choice != nil,
                      now - asked >= Self.yesWait {
                // **8 seconds of silence are a no**
                if readBack != nil { decline() } else { choice = nil; askedAt = nil; say([TalkWords.phone(TalkWords.notSent)]) }
            } else if state == .listening, heardAt == nil, choice == nil, now - quietSince >= Self.silence {
                end()
            }
        case .answering:
            guard let waiting = waitingFor else { return }
            switch fleet.reply(to: waiting.request, from: agent) {
            case .waiting: if now - waiting.since >= Self.longest { end() }
            case .reply(let text):
                stopWaiting()
                let spoken = TalkWords.speech(of: text, else: language)
                before = spoken.map(\.words).joined(separator: " ")
                say(spoken)
            case .blocked(let line):
                stopWaiting()
                say([TalkWords.phone(line)])
            case .over:
                stopWaiting()
                listen()
            }
        default:
            break
        }
    }

    private func stopWaiting() {
        waitingFor = nil
        speaker.waits = false
    }

    // MARK: Hearing

    /// A new hearing, for his next words: the one before it ends.
    private func listen() {
        if state == .answering || state == .sending || state == .starting { state = .listening }
        if state == .listening { quietSince = clock.now }
        dropHearing()
        heard = ""
        heardAt = nil
        raw = ""
        cut = nil
        cutAt = nil
        // (the words that the voice says while this hearing runs: their echo is no word of his)
        echo = state == .speaking ? saying.map(\.words).joined(separator: " ") : ""
        guard !muted, pausedAt == nil, let locale else { return }
        hearing += 1
        let number = hearing
        run { session in
            guard let heard = try? await session.speech.listen(in: locale, words: { [weak session] words in
                session?.heard(words, in: number)
            }) else { return }
            guard session.hearing == number, session.state != .ended else { return await heard.cancel() }
            session.listening = heard
            session.microphone.feed(heard)
        }
    }

    private func dropHearing() {
        hearing += 1
        microphone.feed(nil)
        if let old = listening {
            listening = nil
            Task { await old.cancel() }
        }
    }

    /// **His words, as the transcriber gives them**: shown, and while the voice speaks, **they stop it** (barge-in): the
    /// voice's own echo is no word of his.
    func heard(_ words: String, in number: Int) {
        guard number == hearing, !muted, pausedAt == nil, !finishing,
              [.listening, .speaking, .asks].contains(state) else { return }
        raw = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let his = his(raw), his != heard else { return }
        if state == .speaking {
            speaker.hush()
            said += 1
            state = readBack != nil ? .asks : .listening
        }
        heard = his
        heardAt = clock.now
        quietSince = clock.now
        if readBack == nil { self.words = his }
    }

    /// **His words in what the transcriber gave**: after the voice ended, the words after those that stood then, by
    /// their words (the transcriber's last pass changes capitals and marks); while it spoke, the words without its echo,
    /// and only when most of them are not its own. nil: none of his.
    ///
    /// **A late echo is no yes** (both readers, fix round 3): the transcriber's words come a few hundred ms after the
    /// sound, so a first run of the phone's own words in the second after its end ("…question: Yes?") is its echo, and
    /// the cut takes it too.
    private func his(_ text: String) -> String? {
        if var cut {
            let all = TalkWords.tokens(text)
            if all.starts(with: cut) {
                var after = Array(all.dropFirst(cut.count))
                if let cutAt, clock.now - cutAt < Self.lateEcho {
                    let run = TalkWords.run(after, in: echo)
                    if run > 0 {
                        cut += after.prefix(run)
                        self.cut = cut
                        after.removeFirst(run)
                    }
                }
                return after.isEmpty ? nil : TalkWords.words(of: text, after: cut.count)
            }
        }
        let his = TalkWords.withoutEcho(text, of: echo)
        guard !his.isEmpty, echo.isEmpty || TalkWords.mostlyHis(his, of: echo) else { return nil }
        return his
    }

    /// **The end of his sentence**: its last words, then what they mean.
    private func endSentence() async {
        defer { finishing = false }
        let shown = heard, number = hearing, listening = listening
        self.listening = nil
        microphone.feed(nil)
        let final = await listening?.finish()
        guard number == hearing, state == .listening || state == .asks else { return }
        hearing += 1
        // what was heard while the phone spoke goes as his words only when it is mostly not the phone's
        let sentence = his((final?.words ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? shown
        heard = ""
        guard !sentence.isEmpty else { return listen() }
        if readBack != nil { return TalkWords.isYes(sentence) && !TalkWords.isNo(sentence) ? confirm() : decline() }
        words = sentence
        await take(sentence)
    }

    // MARK: What his words do

    /// **What a sentence does**: never a key; a pick of "Which one?"; the phone's own answer; a read-back; or words to
    /// the agent.
    private func take(_ sentence: String) async {
        if TalkWords.neverGoes(sentence) {
            choice = nil
            words = TalkWords.key
            return say([TalkWords.phone(TalkWords.key)])
        }
        if let choice { return pick(sentence, from: choice) }
        switch TalkWords.meaning(of: sentence) {
        case .needs:
            reply(TalkWords.needs(fleet.talkNeeds, tasks: fleet.talkOwnerTasks, names: names))
        case .running:
            reply(TalkWords.running(fleet.talkTasks.filter(\.works), names: names))
        case .lastReply:
            if let last = fleet.lastReply(of: agent) {
                let spoken = TalkWords.speech(of: last, else: language)
                before = spoken.map(\.words).joined(separator: " ")
                say(spoken)
            } else {
                reply(TalkWords.noReply)
            }
        case .answer(let words):
            // while locked, no card is answered (`refusedWhileLocked`)
            if locked { return refuse(sentence: TalkWords.never) }
            // **"answer"** goes to the open card of this agent; with none, his sentence goes to the agent as he said it
            let cards = fleet.talkNeeds.filter { $0.by == agent }
            if cards.isEmpty { return await send(sentence) }
            if cards.count == 1 { return answer(words, on: cards[0]) }
            ask(.answer(words, cards))
        case .work(let words):
            readBack(.work(words), TalkWords.work(words, for: Self.manager, names: names), subject: nil)
        case .control(let action, let words):
            if locked, action == .stop { return refuse(sentence: TalkWords.stopLocked) }
            // **"stop" or "pause" counts only for an open task that its words name**: else it goes to the agent
            let open = fleet.talkTasks
            let named = open.filter { TalkWords.names(words, $0.title) }
            let mine = open.filter { $0.agent == agent }
            let tasks = named.isEmpty && !TalkWords.namesAny(words) ? mine : named
            if tasks.isEmpty { return await send(sentence) }
            if tasks.count == 1 { return controlBack(action, tasks[0]) }
            ask(.control(action, tasks))
        case .words:
            await send(sentence)
        }
    }

    /// A line in the place of his words, which go nowhere.
    private func refuse(sentence line: String) {
        choice = nil
        words = line
        say([TalkWords.phone(line)])
    }

    /// The phone's own answer, said and shown as the agent's words are.
    private func reply(_ words: String) {
        before = words
        say([TalkWords.phone(words)])
    }

    /// "Which one?", with each by its number.
    private func ask(_ choice: Choice) {
        self.choice = choice
        words = TalkWords.which(choice.titles)
        say([TalkWords.phone(words)], then: .ask)
    }

    private func pick(_ sentence: String, from choice: Choice) {
        self.choice = nil
        askedAt = nil
        guard !TalkWords.isNo(sentence), let index = TalkWords.pick(sentence, from: choice.titles) else {
            return say([TalkWords.phone(TalkWords.notSent)])
        }
        switch choice {
        case .answer(let words, let needs): answer(words, on: needs[index])
        case .control(let action, let tasks): controlBack(action, tasks[index])
        }
    }

    /// **His answer to a card, said back**; a card that takes no answer by voice is named and left for Needs you.
    private func answer(_ words: String, on need: OwnerNeed) {
        guard !locked, VoiceNote.answersByVoice(need) else {
            self.words = TalkWords.never
            return say([TalkWords.phone(TalkWords.never)])
        }
        let press = TalkWords.press(words, on: need)
        readBack(.answer(need.id, press),
                 TalkWords.answer(TalkWords.words(of: press, on: need), to: need.by, names: names),
                 subject: need.shownTitle)
    }

    private func controlBack(_ action: ControlAction, _ task: TalkTask) {
        if let line = refusedWhileLocked(.control(task.id, action)) { return refuse(sentence: line) }
        readBack(.control(task.id, action), TalkWords.control(action, task.title), subject: nil)
    }

    /// **The read-back** (element 8): said and shown, with Yes and No; nothing goes before his yes.
    private func readBack(_ act: ReadBack.Act, _ question: String, subject: String?) {
        readBack = ReadBack(act: act, question: question, subject: subject)
        words = question
        // **the hint as the screen shows it, said last**: the phone's last words hold a no, so its late echo can only
        // decline, never confirm (fix round 3)
        say([TalkWords.phone(question), TalkWords.phone(TalkWords.hint)], then: .answer)
    }

    /// **His yes**: the one step that sends what was said back.
    private func confirm() {
        guard let back = readBack else { return }
        readBack = nil
        askedAt = nil
        if let line = refusedWhileLocked(back.act) {
            state = .listening
            return refuse(sentence: line)
        }
        dropHearing()
        state = .sending
        run { session in
            let sent: TalkSent
            switch back.act {
            case .answer(let need, let press): sent = await session.fleet.answer(need, press)
            case .work(let words): sent = await session.fleet.work(words, talk: session.agent == Self.manager)
            case .control(let task, let action): sent = await session.fleet.control(task, action)
            }
            guard session.state == .sending else { return }
            // new work in the Manager's own talk waits for its reply, as his words do
            if case .work = back.act, session.agent == Self.manager, case .sent(let request) = sent {
                return session.wait(for: request)
            }
            if case .sent = sent { return session.say([TalkWords.phone(TalkWords.sent)]) }
            session.done(sent)
        }
    }

    /// **His no, "cancel", or 8 seconds of silence**: nothing goes.
    private func decline() {
        readBack = nil
        askedAt = nil
        state = .listening
        say([TalkWords.phone(TalkWords.notSent)])
    }

    /// **His words to the agent** (no read-back: they show as he speaks, as in a conversation), then the wait for its
    /// reply.
    private func send(_ sentence: String) async {
        state = .sending
        dropHearing()
        let sent = await fleet.say(sentence, to: agent, talk: true)
        guard state == .sending else { return }
        if case .sent(let request) = sent { return wait(for: request) }
        done(sent)
    }

    private func wait(for request: UUID) {
        state = .answering
        waitingFor = (request, clock.now)
        speaker.waits = pausedAt == nil
    }

    /// A write that did not go: the key's line, its refusal, or a lost connection, which ends the talk.
    private func done(_ sent: TalkSent) {
        switch sent {
        case .sent: listen()
        case .key:
            words = TalkWords.key
            say([TalkWords.phone(TalkWords.key)])
        case .refused(let line): say([TalkWords.phone(line)])
        case .lost: end()
        }
    }

    // MARK: The voice

    /// The voice says the words; a hearing runs meanwhile, so that his words stop it. Then it listens again, or waits
    /// for his answer to a question.
    private func say(_ speech: [TalkSpeech], then after: After = .listen) {
        guard state != .ended else { return }
        said += 1
        let number = said
        saying = speech
        afterSaying = after
        state = .speaking
        speaker.waits = false
        listen()
        guard pausedAt == nil else { return }
        speaker.say(speech) { [weak self] in self?.spoke(number) }
    }

    /// **The voice ended: a fresh hearing**, with no echo filter, so that his short answer after it ("yes" to a "Yes"
    /// option, "2" or a title's words after "Which one?") counts though the phone said those words.
    private func spoke(_ number: Int) {
        guard number == said, state == .speaking else { return }
        switch afterSaying {
        case .listen: state = .listening
        case .ask:
            state = .listening
            askedAt = clock.now
        case .answer:
            state = .asks
            askedAt = clock.now
        }
        quietSince = clock.now
        // **the hearing goes on, with no gap for his first word**: what it heard up to now was the voice's time, and only
        // what comes after it is his, with no echo filter (his "yes" to a "Yes" option, a title after "Which one?")
        if muted || pausedAt != nil {
            listen()
        } else {
            cut = TalkWords.tokens(raw)
            cutAt = clock.now
        }
    }

    // MARK: A call

    /// **A call takes the sound: the talk pauses.** The voice stops and is said again after the call; a wait goes on
    /// with no soft sound; the hearing stops. The call's end gives it all back.
    private func interrupt(_ began: Bool) {
        guard state != .ended, problem == nil else { return }
        // **While locked, a call or another app that takes the sound ends the talk**, and the key goes with it
        if began, locked { return end() }
        if began {
            guard pausedAt == nil else { return }
            pausedAt = clock.now
            heard = ""
            heardAt = nil
            dropHearing()
            speaker.hush()
            speaker.waits = false
        } else {
            guard pausedAt != nil else { return }
            pausedAt = nil
            quietSince = clock.now
            if askedAt != nil { askedAt = clock.now }
            switch state {
            case .speaking:
                said += 1
                let number = said
                listen()
                speaker.say(saying) { [weak self] in self?.spoke(number) }
            case .answering: speaker.waits = true
            case .listening, .asks: listen()
            default: break
            }
        }
    }

    // MARK: Its tasks

    /// A task of the talk, which End cancels.
    private func run(_ body: @escaping @MainActor (TalkSession) async -> Void) {
        works += 1
        let number = works
        work[number] = Task { [weak self] in
            guard let self else { return }
            await body(self)
            self.work[number] = nil
        }
    }
}
