import AppKit
import FleetCore
import Testing
@testable import Founderizer

/// **A card with steps** (owner feature `need_steps`, owner API 1.404; the owner's "B: steps" of 28 November 2026 to
/// picture B, and his "Yes, build it" of the same day to the pictures of the card in a chat and in its own window): two
/// or three questions of one job on one card, answered one after the other, the change only at his last press (design
/// section 5, `founderizer-plans/team-card-words-2026-11-26/steps-build-design.md`). The tests read the marks through
/// the accessibility tree, the words through the window's picture (`ViewHost.middle`), and what the app sends through a
/// stand-in hub (`LoopbackHub`). Synthetic data only: the words are picture B's example.
@Suite(.serialized, .timeLimit(.minutes(10))) struct QuestionCardTests {
    private static let now = Int(Date().timeIntervalSince1970)
    private static let title = "Add an Android developer to the Founderizer team?"
    private static let yes = "Yes: add it on worker-1; also change the team policy"

    /// A reading with the manager, these requests, the features of a card's answers and `more`, and `db` and `token` as
    /// given.
    private static func reading(needs: [[String: Any]], db: String = "steps-\(UUID().uuidString)",
                                token: String = "boot.1.1", more: [String] = []) throws -> Data {
        let agents: [[String: Any]] = [["name": "manager", "role": "manager", "title": "Fleet Manager", "runtime": "claude",
                                        "can": [], "placed": true]]
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": db, "time": now, "token": token, "agents": agents, "tasks": [], "holds": [],
            "outcomes": [], "notes": [], "needs": needs, "permissions": [], "messages": [], "reports": [],
            "ui_features": [NeedRecommended.feature, NeedTalk.feature, NeedClarify.feature, AnsweredMark.feature,
                            AppDraws.needSteps] + more] as [String: Any])
    }

    /// Picture B's card: Add (Yes, No; No ends it), then Name (Nico, Tess, Bruno), and with `three` a third question,
    /// Server (worker-1, worker-2). `yes`: the words of its first option.
    private static func card(_ id: Int, three: Bool = false, yes: String = Self.yes) -> [String: Any] {
        var steps: [[String: Any]] = [
            ["label": "Add", "question": title, "options": [yes, "No"], "recommended": yes, "ends": ["No"]],
            ["label": "Name", "question": "Which name?", "options": ["Nico", "Tess", "Bruno"], "recommended": "Nico",
             "ends": [String]()]]
        if three {
            steps.append(["label": "Server", "question": "Which server?", "options": ["worker-1", "worker-2"],
                          "recommended": "worker-1", "ends": [String]()])
        }
        return ["id": id, "title": title,
                "why": "The Android app is now in the Teams launch, about 35 builder-days. The apps lane has no "
                    + "developer, and worker-1 has room for its reading and small tests.",
                "todo": "", "raised": now - 120, "by": "manager", "answered": NSNull(), "options": [yes, "No"],
                "recommended": yes, "clarify": true,
                "details": "Add a Founderizer Android Developer on worker-1\n- Server: worker-1, with 3 agents now and "
                    + "1.6 GB of memory free.\n- It reports to the manager. AI: Claude Code.\n\nChange the Founderizer "
                    + "team policy\n- It adds the Android lane.",
                "steps": steps]
    }

    /// A store with this reading in place of the hub's answer: no hub answers, so a press that goes on is all it does.
    @MainActor private static func store(_ reading: Data) throws -> FleetStore {
        ViewHost.store(try HubState.decode(reading))
    }

    /// A store of the app that reads `hub`, after the hub's first answer: it can write (`AnswerHoldTests`).
    @MainActor private static func store(on hub: LoopbackHub) throws -> FleetStore {
        try store(on: hub, Self.reading(needs: []))
    }

    @MainActor private static func store(on hub: LoopbackHub, _ first: Data) throws -> FleetStore {
        _ = ViewHost.store(try HubState.decode(first))      // the test's own defaults and folder
        AppDefaults.store.set(hub.address, forKey: "hubAddress")
        let store = FleetStore()
        if store.pending != nil {
            try? FileManager.default.removeItem(at: AppFolders.support.appendingPathComponent("Founderizer"))
            throw ViewHost.Missing(description: "an earlier test left its request in the outbox")
        }
        Task { await store.refresh() }
        ViewHost.turn(10) { store.canWrite }
        return store
    }

    /// No answer of a test stays held after it (`AnswerHoldTests.leaveNothingHeld`).
    @MainActor private static func leaveNothingHeld(_ store: FleetStore) {
        for need in store.state?.needs ?? [] { AnswerHolds.shared.undo(need, store: store) }
    }

    /// The indexes that he pressed on card `id`, as the app keeps them (`CardQuestions`).
    @MainActor private static func pressed(_ id: Int, in store: FleetStore) -> [Int] {
        CardQuestions.key(id, in: store).flatMap { CardQuestions.shared.pressed[$0] } ?? []
    }

    /// What VoiceOver reads of one mark: enabled, its value "Done", selected.
    struct Mark: Sendable, Equatable, CustomStringConvertible {
        let enabled: Bool
        let done: Bool
        let selected: Bool
        var description: String { "\(enabled ? "enabled" : "not enabled")\(done ? ", Done" : "")\(selected ? ", selected" : "")" }
        static let atHand = Mark(enabled: true, done: false, selected: true)
        static let isDone = Mark(enabled: true, done: true, selected: false)
        static let later = Mark(enabled: false, done: false, selected: false)
    }

    /// The marks of card `id`, by the accessibility tree; nil for a mark that is not there.
    @MainActor private static func marks(_ id: Int, count: Int, in window: NSWindow) -> [Mark?] {
        (0..<count).map { index -> Mark? in
            guard let object = element("need-question-\(id)-\(index)", in: window) else { return nil }
            func flag(_ getter: String, _ key: String, otherwise: Bool) -> Bool {
                object.responds(to: NSSelectorFromString(getter)) ? (object.value(forKey: key) as? Bool ?? otherwise) : otherwise
            }
            let value = object.responds(to: NSSelectorFromString("accessibilityValue"))
                ? object.perform(NSSelectorFromString("accessibilityValue"))?.takeUnretainedValue() as? String : nil
            return Mark(enabled: flag("isAccessibilityEnabled", "accessibilityEnabled", otherwise: true),
                        done: value == String(l10n: "Done"),
                        selected: flag("isAccessibilitySelected", "accessibilitySelected", otherwise: false))
        }
    }

    /// A press of the element with this identifier, at its middle; false where it is not drawn. `clicks` 2 is the second
    /// click of a double-click: its events go through the app's queue, as the window server's do, so the app's current
    /// event is that click while its press runs (`SecondClick` reads it).
    @MainActor @discardableResult
    private static func press(_ identifier: String, in window: NSWindow, clicks: Int = 1) -> Bool {
        guard let frame = frame(identifier, in: window) else { return false }
        let point = NSPoint(x: frame.midX, y: frame.midY)
        let events = [NSEvent.EventType.leftMouseDown, .leftMouseUp].compactMap { type in
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                               pressure: type == .leftMouseDown ? 1 : 0)
        }
        if clicks > 1 {
            for event in events { NSApp.postEvent(event, atStart: false) }
            ViewHost.turn(0.2)
        } else {
            ViewHost.atOnce(events)
        }
        return true
    }

    /// The window shows these words, within `seconds`.
    @MainActor private static func shows(_ words: String, in window: NSWindow, seconds: Double = 20) throws -> Bool {
        try ViewHost.middle(of: words, in: window, seconds: seconds) != nil
    }

    /// The accessibility tree reads, as every view test that reads it does: SwiftUI makes its elements only for an
    /// assistive app, and this sets it back at the end.
    @MainActor private static func withTree<T>(_ body: () throws -> T) rethrows -> T {
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApp.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
        return try body()
    }

    struct AtHand: Sendable {
        let before: [Mark?]
        let after: [Mark?]
        let question: Bool
        let pressed: [Int]
        let nothingSent: Bool
    }

    /// **The marks show the question at hand** (picture B; design section 5): on Needs you the card begins at its first
    /// question, whose mark is selected and the next not enabled; a press of Yes brings the second question in its place
    /// ("Which name?"), the first mark is done (VoiceOver: "Done") and goes back, the second is selected, and nothing
    /// is sent or held. Bug: marks that stay on the first question while the card shows the second.
    @Test func theMarksShowTheQuestionAtHand() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 90) { () -> AtHand in
            try Self.withTree {
                let store = try Self.store(Self.reading(needs: [Self.card(71)]))
                defer { Self.leaveNothingHeld(store) }
                store.destination = .needs
                store.selectedNeed = 71
                let window = ViewHost.window(store)
                defer { ViewHost.close(window) }
                ViewHost.turn(20) { Self.element("need-question-71-1", in: window) != nil }
                let before = Self.marks(71, count: 2, in: window)
                guard Self.press("need-option-71-0", in: window) else {
                    throw ViewHost.Missing(description: "the step's option Yes is not drawn")
                }
                let question = try Self.shows("Which name?", in: window)
                var after: [Mark?] = []
                ViewHost.turn(10) { after = Self.marks(71, count: 2, in: window); return after == [.isDone, .atHand] }
                return AtHand(before: before, after: after, question: question, pressed: Self.pressed(71, in: store),
                              nothingSent: AnswerHolds.shared.held[71] == nil && store.pending == nil)
            }
        }
        #expect(seen.before == [.atHand, .later], "at first: \(seen.before)")
        #expect(seen.question && seen.pressed == [0], "Yes brings the second question")
        #expect(seen.after == [.isDone, .atHand], "then: \(seen.after)")
        #expect(seen.nothingSent, "a press that goes on sends nothing and holds nothing")
        #expect(screen.stayedHis)
    }

    struct Back: Sendable {
        let third: [Mark?]
        let back: [Mark?]
        let first: Bool
        let pressedBack: [Int]
        let again: [Mark?]
        let pressedAgain: [Int]
    }

    /// **A done mark goes back and drops the later answers** (design section 5): at the third question, a press of the
    /// first mark brings the first question back, with the two marks after it not enabled; Yes again brings the second
    /// question, and the third mark is still not enabled: the name that he had pressed went. Bug: a mark that goes back
    /// one question too few, or a press after it that jumps over the question whose answer went.
    @Test func aDoneMarkGoesBackAndDropsTheLaterAnswers() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> Back in
            try Self.withTree {
                let store = try Self.store(Self.reading(needs: [Self.card(72, three: true)]))
                defer { Self.leaveNothingHeld(store) }
                store.destination = .needs
                store.selectedNeed = 72
                let window = ViewHost.window(store)
                defer { ViewHost.close(window) }
                ViewHost.turn(20) { Self.element("need-option-72-0", in: window) != nil }
                Self.press("need-option-72-0", in: window)
                guard try Self.shows("Which name?", in: window) else {
                    throw ViewHost.Missing(description: "Yes did not bring the second question")
                }
                Self.press("need-option-72-1", in: window)                  // Tess
                guard try Self.shows("Which server?", in: window) else {
                    throw ViewHost.Missing(description: "Tess did not bring the third question")
                }
                var third: [Mark?] = []
                ViewHost.turn(10) { third = Self.marks(72, count: 3, in: window); return third == [.isDone, .isDone, .atHand] }
                Self.press("need-question-72-0", in: window)
                let first = try Self.shows("Android developer", in: window)
                var back: [Mark?] = []
                ViewHost.turn(10) { back = Self.marks(72, count: 3, in: window); return back == [.atHand, .later, .later] }
                let pressedBack = Self.pressed(72, in: store)
                ViewHost.turn(10) { Self.frame("need-option-72-0", in: window) != nil }
                Self.press("need-option-72-0", in: window)
                _ = try Self.shows("Which name?", in: window)
                var again: [Mark?] = []
                ViewHost.turn(10) { again = Self.marks(72, count: 3, in: window); return again == [.isDone, .atHand, .later] }
                return Back(third: third, back: back, first: first, pressedBack: pressedBack, again: again,
                            pressedAgain: Self.pressed(72, in: store))
            }
        }
        #expect(seen.third == [.isDone, .isDone, .atHand], "at the third question: \(seen.third)")
        #expect(seen.first && seen.pressedBack.isEmpty, "the first mark brings the first question back")
        #expect(seen.back == [.atHand, .later, .later], "with the marks after it not enabled: \(seen.back)")
        #expect(seen.again == [.isDone, .atHand, .later] && seen.pressedAgain == [0],
                "Yes again: the second question, and the third mark not enabled (\(seen.again))")
        #expect(screen.stayedHis)
    }

    struct Sent: Sendable {
        let held: Bool
        let early: Bool
        let waited: Double?
        let body: String
        let fiveSeconds: Bool
    }

    /// The press of option `option` at the last question that a card in the manager's chat shows (after `before`, the
    /// presses that go on), what reaches the stand-in hub, and when. The hub refuses it (404), and the window's end
    /// removes the outbox.
    @MainActor private static func send(card id: Int, before: [Int], option: Int, hold: Duration) throws -> Sent {
        let hub = try LoopbackHub(state: Self.reading(needs: [Self.card(id)]))
        defer { hub.stop() }
        let holds = AnswerHolds.shared
        let fiveSeconds = holds.wait == .seconds(5)
        holds.wait = hold
        defer { holds.wait = .seconds(5) }
        let store = try Self.store(on: hub)
        defer { Self.leaveNothingHeld(store) }
        store.destination = .agent("manager")
        let window = ViewHost.window(store)
        defer { ViewHost.close(window) }
        let posts = { hub.requests.filter { $0.method == "POST" && $0.path == "/ui/needs/\(id)" } }
        ViewHost.turn(20) { Self.element("need-option-\(id)-0", in: window) != nil }
        for index in before {
            let at = Self.pressed(id, in: store).count
            Self.press("need-option-\(id)-\(index)", in: window)
            ViewHost.turn(10) { Self.pressed(id, in: store).count > at }
            ViewHost.turn(0.3)
        }
        guard Self.press("need-option-\(id)-\(option)", in: window) else {
            throw ViewHost.Missing(description: "the option \(option) is not drawn")
        }
        let pressed = Date()
        let held = holds.held[id] != nil
        // the stand-in hub is read again, as the app reads its hub: the store writes within 12 s of an answer
        Task { await store.refresh() }
        ViewHost.turn(0.5)
        let early = !posts().isEmpty
        ViewHost.turn(30) { !posts().isEmpty }
        let post = posts().first
        guard ViewHost.turn(10, until: { !store.sending }) else {
            throw ViewHost.Missing(description: "the store's send did not end in 10 s")
        }
        return Sent(held: held, early: early, waited: post.map { $0.at.timeIntervalSince(pressed) },
                    body: post?.body ?? "", fiveSeconds: fiveSeconds)
    }

    /// **No at the first question ends the card as one press** (design sections 2 and 5): it waits as every answer does,
    /// and then goes as `choice` 1, with no `steps`. Bug: No taken as a press that goes on, which brings the second
    /// question to a card that he said no to, or No sent as `steps`, which the hub refuses.
    @Test func noAtTheFirstQuestionSendsChoice() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 90) { () -> Sent in
            try Self.withTree { try Self.send(card: 73, before: [], option: 1, hold: .milliseconds(800)) }
        }
        #expect(seen.held && !seen.early, "No waits with Undo, and nothing reaches the hub meanwhile")
        #expect(seen.body.contains(#""choice":1"#) && !seen.body.contains(#""steps""#), "it goes as choice 1: \(seen.body)")
        #expect(screen.stayedHis)
    }

    /// **The last press sends his whole press, after the 5 seconds of Undo** (design section 5; `AnswerHolds`): Yes goes
    /// on, and Nico at the second question waits 5 seconds with nothing sent, then goes as `steps` [0, 0] with no
    /// `answer` and no `choice`. Bug: the last press sent at once, or as the press of one option, which the hub refuses
    /// on a card with steps.
    @Test func theLastPressSendsStepsAfterFiveSeconds() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> Sent in
            try Self.withTree { try Self.send(card: 74, before: [0], option: 0, hold: .seconds(5)) }
        }
        #expect(seen.fiveSeconds, "the app's hold is 5 seconds")
        #expect(seen.held && !seen.early, "his last press waits, and nothing reaches the hub meanwhile")
        #expect((seen.waited ?? 0) >= 4.9, "it reaches the hub once the 5 seconds are over: \(seen.waited ?? -1)")
        #expect(seen.body.contains(#""steps":[0,0]"#) && !seen.body.contains(#""answer""#)
                && !seen.body.contains(#""choice""#), "as his whole press: \(seen.body)")
        #expect(screen.stayedHis)
    }

    struct Clicked: Sendable {
        let second: Bool
        let held: Bool
        let pressed: [Int]
    }

    /// **The second click of a double-click on Yes sends nothing** (design section 5, `SecondClick`): in the manager's
    /// chat, Yes brings the second question, and the second click, which falls on its first option, Nico, presses
    /// nothing. Bug: a double-click on Yes that answers the whole card with the name that stood under the pointer.
    @Test func aDoubleClickOnYesSendsNothing() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 90) { () -> Clicked in
            try Self.withTree {
                let store = try Self.store(Self.reading(needs: [Self.card(75)]))
                defer { Self.leaveNothingHeld(store) }
                store.destination = .agent("manager")
                let window = ViewHost.window(store)
                defer { ViewHost.close(window) }
                ViewHost.turn(20) { Self.element("need-option-75-0", in: window) != nil }
                Self.press("need-option-75-0", in: window)
                ViewHost.turn(10) { Self.pressed(75, in: store) == [0] && Self.frame("need-option-75-2", in: window) != nil }
                let second = Self.press("need-option-75-0", in: window, clicks: 2)
                ViewHost.turn(1)
                return Clicked(second: second, held: AnswerHolds.shared.held[75] != nil, pressed: Self.pressed(75, in: store))
            }
        }
        #expect(seen.second, "the second question's first option stood where the second click fell")
        #expect(!seen.held && seen.pressed == [0], "the second click pressed nothing")
        #expect(screen.stayedHis)
    }

    struct Typed: Sendable {
        let question: Bool
        let pressed: [Int]
        let held: Bool
        let box: String
    }

    /// **"Yes" typed at the first question goes as the press of Yes** (design section 2: his own apps never show the
    /// hub's refusal of an option's words): on a card whose first option is "Yes", in the manager's chat, "yes" and
    /// Return in Your answer bring the second
    /// question, nothing waits to be sent, and the field is empty for the next question. Bug: typed words that close the
    /// card with half a decision, or that the hub refuses.
    @Test func typedYesAtTheFirstQuestionGoesAsThePress() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 90) { () -> Typed in
            try Self.withTree {
                let store = try Self.store(Self.reading(needs: [Self.card(76, yes: "Yes")]))
                defer { Self.leaveNothingHeld(store) }
                store.destination = .agent("manager")
                let window = ViewHost.window(store)
                defer { ViewHost.close(window) }
                ViewHost.turn(20) { Self.element("owner-answer", in: window) != nil }
                guard Self.press("owner-answer", in: window) else {
                    throw ViewHost.Missing(description: "the card's Your answer is not drawn")
                }
                ViewHost.turn(5) { window.firstResponder is NSTextView }
                ViewHost.atOnce(Self.keys("yes\r", in: window))
                let question = try Self.shows("Which name?", in: window)
                let need = try #require(store.state?.needs.first { $0.id == 76 })
                return Typed(question: question, pressed: Self.pressed(76, in: store),
                             held: AnswerHolds.shared.held[76] != nil, box: store.answerText(for: need))
            }
        }
        #expect(seen.question && seen.pressed == [0], "typed yes goes on to the second question")
        #expect(!seen.held, "and sends nothing")
        #expect(seen.box.isEmpty, "the field is empty for the second question: \(seen.box.debugDescription)")
        #expect(screen.stayedHis)
    }

    struct Places: Sendable {
        let says: Bool
        let needsYou: Bool
        let chat: Bool
        let window: Bool
    }

    /// **The build says `need_steps` only while each of its places draws the marks** (design section 6: the hub raises
    /// a card with steps only while each of his apps says it; `AppDraws`): the build says it, and the card's marks stand
    /// on Needs you, in the manager's chat and in the card's own window. With `FOUNDERIZER_PICTURES` set, a picture of
    /// each place at each question, in the dark look, for a person's look. Bug: one place that draws the card of before,
    /// whose press of Yes the hub refuses, while the build tells the hub that it draws steps.
    @Test func eachPlaceDrawsTheMarksWhileTheBuildSaysNeedSteps() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 180) { () -> Places in
            try Self.withTree {
                // FOUNDERIZER_PICTURES names their folder; on the test Mac, whose call folder goes at its end and whose
                // calls take no variable, a staged marker file (never committed) turns them on, and each picture goes
                // into the output too (`picture`)
                let printed = FileManager.default.fileExists(atPath: Self.marker.path)
                let pictures = ProcessInfo.processInfo.environment["FOUNDERIZER_PICTURES"]
                    ?? (printed ? NSTemporaryDirectory() + "steps-pictures" : nil)
                NSApp.appearance = NSAppearance(named: .darkAqua)
                defer { NSApp.appearance = nil }
                let store = try Self.store(Self.reading(needs: [Self.card(77)]))
                defer { Self.leaveNothingHeld(store) }
                let need = try #require(store.state?.needs.first { $0.id == 77 })
                // each place at the first question, and at the second as Yes brings it
                @MainActor func both(_ name: String, in window: NSWindow) throws {
                    guard let pictures else { return }
                    try Self.picture(of: window, to: pictures, as: "steps-\(name)-1.png", printed: printed)
                    CardQuestions.shared.set([0], on: need, in: store)
                    _ = try Self.shows("Which name?", in: window)
                    ViewHost.turn(0.5)
                    try Self.picture(of: window, to: pictures, as: "steps-\(name)-2.png", printed: printed)
                    CardQuestions.shared.set([], on: need, in: store)
                    _ = try Self.shows("Android developer", in: window)
                }
                store.destination = .needs
                store.selectedNeed = 77
                let window = ViewHost.window(store)
                defer { ViewHost.close(window) }
                let needsYou = ViewHost.turn(20) { Self.element("need-question-77-0", in: window) != nil }
                ViewHost.turn(0.5)
                try both("needs-you", in: window)
                store.destination = .agent("manager")
                let chat = ViewHost.turn(20) {
                    Self.element("need-question-77-0", in: window) != nil && Self.element("need-step-77", in: window) == nil
                }
                ViewHost.turn(0.5)
                try both("chat", in: window)
                // the card's window opens in a room off every screen, never on his screen
                NeedWindows.room = NSRect(x: -40000, y: -40000, width: 1440, height: 900)
                defer { NeedWindows.room = nil }
                NeedWindows.open(store: store, need: need)
                defer { NSApp.windows.first { $0.identifier?.rawValue == "need-window-77" }?.close() }
                ViewHost.turn(5) { NeedWindows.window(of: 77)?.isVisible == true }
                var own = false
                if let card = NeedWindows.window(of: 77) {
                    own = ViewHost.turn(20) { Self.element("need-question-77-0", in: card) != nil }
                    ViewHost.turn(0.5)
                    try both("window", in: card)
                }
                return Places(says: AppDraws.names.contains(AppDraws.needSteps) && AppDraws.value.contains("need_steps"),
                              needsYou: needsYou, chat: chat, window: own)
            }
        }
        #expect(seen.says, "the build says need_steps")
        #expect(seen.needsYou, "the marks stand on Needs you")
        #expect(seen.chat, "in the manager's chat")
        #expect(seen.window, "and in the card's own window")
        #expect(screen.stayedHis)
    }

    struct Kept: Sendable {
        let afterSave: Bool
        let pressedAfterSave: [Int]
        let first: Bool
        let pressedNewDatabase: [Int]
    }

    /// **The question at hand stays through his save elsewhere, and goes with a new database** (design section 5: the
    /// state is the hub's, its `db`'s and the card's, never what his writes change): in the manager's chat at the second
    /// question, a reading of the same database after his save of something else (a new change count, a new time and his
    /// answer to another card) keeps the second question; a reading of another database (a restore) with a card of the
    /// same number begins at its first question. Bug: his answer to another card takes him back to the first question.
    @Test func theQuestionAtHandStaysThroughHisSaveElsewhereAndGoesWithANewDatabase() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 90) { () -> Kept in
            try Self.withTree {
                let db = "steps-\(UUID().uuidString)"
                let other: [String: Any] = ["id": 79, "title": "Choose the day of the move", "why": "", "todo": "",
                                            "raised": Self.now - 600, "by": "manager", "options": ["Friday", "Monday"],
                                            "answered": NSNull()]
                let store = try Self.store(Self.reading(needs: [Self.card(78), other], db: db))
                defer { Self.leaveNothingHeld(store) }
                store.destination = .agent("manager")
                let window = ViewHost.window(store)
                defer { ViewHost.close(window) }
                ViewHost.turn(20) { Self.element("need-option-78-0", in: window) != nil }
                Self.press("need-option-78-0", in: window)
                guard try Self.shows("Which name?", in: window) else {
                    throw ViewHost.Missing(description: "Yes did not bring the second question")
                }
                // his answer to the other card, saved from another place: the same database, a new reading
                var answered = other
                answered["answer"] = "Monday"
                answered["answered"] = Self.now
                answered["chosen"] = 1
                store.state = try HubState.decode(Self.reading(needs: [Self.card(78), answered], db: db, token: "boot.2.5"))
                ViewHost.turn(1)
                let afterSave = try Self.shows("Which name?", in: window, seconds: 3)
                let pressedAfterSave = Self.pressed(78, in: store)
                // a restore: another database, whose card has the same number
                store.state = try HubState.decode(Self.reading(needs: [Self.card(78)], token: "boot2.1.1"))
                let first = try Self.shows("Android developer", in: window)
                return Kept(afterSave: afterSave, pressedAfterSave: pressedAfterSave, first: first,
                            pressedNewDatabase: Self.pressed(78, in: store))
            }
        }
        #expect(seen.afterSave && seen.pressedAfterSave == [0], "his save elsewhere keeps the second question")
        #expect(seen.first && seen.pressedNewDatabase.isEmpty, "a new database begins at the first question")
        #expect(screen.stayedHis)
    }

    struct Field: Sendable {
        let atSecond: String
        let draftAtSecond: String
        let typedAtSecond: String
        let back: String
        let draftBack: String
        let again: String
    }

    /// **Your answer is empty at each new question, and going back brings no later words** (design section 5; the PC's
    /// readers of 28 November 2026): in the manager's chat, "hello" typed at the first question goes with the press of
    /// Yes, and the second question's field is empty; "hello" typed there, then the first mark, gives the first question
    /// an empty field, and the app's kept draft holds none of the second question's words, so a restart brings none
    /// either; Yes again gives the second question an empty field. Bug: the second question's words in the kept draft,
    /// which stand at the first question as its answer, after a press of its mark or after a restart.
    @Test func theFieldIsEmptyAtEachQuestionAndGoingBackBringsNoLaterWords() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> Field in
            try Self.withTree {
                let store = try Self.store(Self.reading(needs: [Self.card(81)]))
                defer { Self.leaveNothingHeld(store) }
                let need = try #require(store.state?.needs.first { $0.id == 81 })
                store.destination = .agent("manager")
                let window = ViewHost.window(store)
                defer { ViewHost.close(window) }
                let field = { Self.value("owner-answer", in: window) }
                // he types at a question: a press in the field, then the words
                @MainActor func type(_ words: String) {
                    Self.press("owner-answer", in: window)
                    ViewHost.turn(5) { window.firstResponder is NSTextView }
                    ViewHost.atOnce(ViewHost.keys(words, in: window))
                    ViewHost.turn(5) { field() == words }
                }
                ViewHost.turn(20) { Self.element("owner-answer", in: window) != nil }
                type("hello")
                Self.press("need-option-81-0", in: window)
                _ = try Self.shows("Which name?", in: window)
                ViewHost.turn(3) { field().isEmpty }
                let atSecond = field(), draftAtSecond = store.answers["81"] ?? ""
                type("hello")
                let typedAtSecond = CardQuestions.shared.words(of: need, in: store)
                Self.press("need-question-81-0", in: window)
                ViewHost.turn(10) { Self.pressed(81, in: store).isEmpty }
                ViewHost.turn(3) { field().isEmpty }
                let back = field(), draftBack = store.answers["81"] ?? ""
                Self.press("need-option-81-0", in: window)
                _ = try Self.shows("Which name?", in: window)
                ViewHost.turn(3) { field().isEmpty }
                return Field(atSecond: atSecond, draftAtSecond: draftAtSecond, typedAtSecond: typedAtSecond, back: back,
                             draftBack: draftBack, again: field())
            }
        }
        #expect(seen.atSecond.isEmpty && seen.draftAtSecond.isEmpty, "the second question's field is empty: \(seen)")
        #expect(seen.typedAtSecond == "hello", "his words at the second question are that question's")
        #expect(seen.back.isEmpty && seen.draftBack.isEmpty,
                "the first question's field and the kept draft hold none of them: \(seen)")
        #expect(seen.again.isEmpty, "and Yes again gives an empty field: \(seen)")
        #expect(screen.stayedHis)
    }

    struct KeyHeld: Sendable {
        let asked: Bool
        let held: Bool
        let sent: Bool
    }

    /// **Words that look like a key wait for his choice at every question** (the key hold of Your answer, a security
    /// control of that box; the PC's readers of 28 November 2026): at the second question, a key put into the field asks
    /// its question (`KeyHoldBanner`), and Return sends nothing and holds nothing. Bug: a key hold only at the first
    /// question, so a key pasted at the second goes to the hub, which refuses it, or to the agent.
    @Test func aKeyAtALaterQuestionWaitsForHisChoice() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> KeyHeld in
            try Self.withTree {
                let hub = try LoopbackHub(state: Self.reading(needs: [Self.card(82)],
                                                              more: [SecretEntryView.feature, "secret_grants"]))
                defer { hub.stop() }
                let store = try Self.store(on: hub, Self.reading(needs: [], more: [SecretEntryView.feature, "secret_grants"]))
                defer { Self.leaveNothingHeld(store) }
                defer { store.heldKey = nil }
                let need = try #require(store.state?.needs.first { $0.id == 82 })
                store.destination = .agent("manager")
                let window = ViewHost.window(store)
                defer { ViewHost.close(window) }
                ViewHost.turn(20) { Self.element("need-option-82-0", in: window) != nil }
                Self.press("need-option-82-0", in: window)
                _ = try Self.shows("Which name?", in: window)
                Self.press("owner-answer", in: window)
                ViewHost.turn(5) { window.firstResponder is NSTextView }
                // a made-up key with the shape of a real one, in two parts so that no scan of the repository takes it
                // for a key, as a paste puts it into the field
                CardQuestions.shared.setWords("sk_test_" + "EXAMPLEexample0123456789", of: need, in: store)
                let asked = ViewHost.turn(5) { store.heldKey == HeldKey(composer: "need-answer-82", hold: .text) }
                // a reading of now, so that Return can send (the store writes within 12 s of the hub's answer)
                Task { await store.refresh() }
                ViewHost.turn(10) { store.canWrite }
                ViewHost.atOnce(ViewHost.keys("\r", in: window))
                ViewHost.turn(1)
                return KeyHeld(asked: asked, held: AnswerHolds.shared.held[82] != nil,
                               sent: store.pending != nil || hub.requests.contains { $0.method == "POST" })
            }
        }
        #expect(seen.asked, "the key in the second question's field asks its question")
        #expect(!seen.held && !seen.sent, "and Return sends nothing and holds nothing")
        #expect(screen.stayedHis)
    }

    // MARK: helpers

    /// What VoiceOver reads as the value of the element with this identifier (a field's words), or "".
    @MainActor private static func value(_ identifier: String, in window: NSWindow) -> String {
        guard let object = element(identifier, in: window),
              object.responds(to: NSSelectorFromString("accessibilityValue")) else { return "" }
        return object.perform(NSSelectorFromString("accessibilityValue"))?.takeUnretainedValue() as? String ?? ""
    }

    /// The keys of these words, a down and an up for each; "\r" is Return (`ViewHost.keys`, with the letters of yes).
    @MainActor private static func keys(_ words: String, in window: NSWindow) -> [NSEvent] {
        let codes: [Character: UInt16] = ["y": 16, "e": 14, "s": 1, "\r": 36]
        return words.flatMap { character -> [NSEvent] in
            guard let code = codes[character] else { preconditionFailure("no key code for \(character.debugDescription)") }
            return [NSEvent.EventType.keyDown, .keyUp].compactMap { type in
                NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                 context: nil, characters: String(character), charactersIgnoringModifiers: String(character),
                                 isARepeat: false, keyCode: code)
            }
        }
    }

    /// The element with this identifier in the window, by the accessibility tree (`AnswerHoldTests`).
    @MainActor private static func element(_ identifier: String, in window: NSWindow) -> NSObject? {
        var queue: [NSObject] = window.contentView.map { [$0] } ?? []
        while !queue.isEmpty {
            let object = queue.removeFirst()
            if object.responds(to: NSSelectorFromString("accessibilityIdentifier")),
               object.perform(NSSelectorFromString("accessibilityIdentifier"))?.takeUnretainedValue() as? String == identifier {
                return object
            }
            if object.responds(to: NSSelectorFromString("accessibilityChildren")),
               let kids = object.perform(NSSelectorFromString("accessibilityChildren"))?.takeUnretainedValue() as? [Any] {
                queue += kids.compactMap { $0 as? NSObject }
            }
        }
        return nil
    }

    /// The frame of the element with this identifier in the window's points; nil for none.
    @MainActor private static func frame(_ identifier: String, in window: NSWindow) -> NSRect? {
        guard let object = element(identifier, in: window),
              object.responds(to: NSSelectorFromString("accessibilityFrame")),
              let screen = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else { return nil }
        let frame = window.convertFromScreen(screen)
        return frame.width > 0 ? frame : nil
    }

    /// The marker file that turns the pictures on where no variable reaches the test (the test Mac): staged for such a
    /// run, never committed.
    private static let marker = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("test-support").appendingPathComponent("steps-pictures.on")

    /// The window's picture as it draws now, as a PNG file in the folder (`HubFaultReportsTests`); with `printed`, its
    /// bytes in the output too, as base64 lines between a start line and an end line, for a run whose folder goes.
    @MainActor private static func picture(of window: NSWindow, to folder: String, as name: String,
                                           printed: Bool = false) throws {
        guard let view = window.contentView, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw ViewHost.Missing(description: "no picture of the window")
        }
        view.cacheDisplay(in: view.bounds, to: picture)
        guard let png = picture.representation(using: .png, properties: [:]) else {
            throw ViewHost.Missing(description: "no PNG of the window")
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
        guard printed else { return }
        let text = png.base64EncodedString()
        let parts = stride(from: 0, to: text.count, by: 3000).map { start -> String in
            let from = text.index(text.startIndex, offsetBy: start)
            return String(text[from..<text.index(from, offsetBy: min(3000, text.count - start))])
        }
        print("STEPSPNG-START \(name) \(png.count) \(parts.count)")
        for (index, part) in parts.enumerated() { print("STEPSPNG \(name) \(index + 1)/\(parts.count) \(part)") }
        print("STEPSPNG-END \(name)")
    }
}
