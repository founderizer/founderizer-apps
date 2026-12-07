import AppKit
import FleetCore
import Testing
@testable import Founderizer

/// **His words typed right after he presses Needs clarification go into the card's field** (the owner, 21 November
/// 2026: "I clicked on discuss and typed, dont remember where"; his words left as a chat message). On his busy Mac the
/// press and the keys come out of the queue one after the other, before the field is drawn: the chat put them in its
/// box, whose Return sent them to the manager, and a Needs you step took a digit of them as its option. These tests
/// send the press and the keys at once, as such a Mac does, and read where his words went. No hub answers here, so the
/// app sends nothing (it writes only after its hub's answer): the words must stand in the card's field, ready for his
/// Send, and none in the chat's box. **The field holds the chat's box back only until its first cursor**
/// (`FleetStore.clarifyHoldsBox`): a field left open that lost the cursor leaves the keys to the box when the window
/// comes back.
@Suite(.serialized, .timeLimit(.minutes(10))) struct NeedClarifyKeysTests {
    /// Where his words went: the field that has the keys, and the chat's box.
    struct Seen: Sendable {
        let field: String?
        let box: String
        /// The chat's box was held back for the field right after the press, before any draw, and after the field
        /// had the cursor (`FleetStore.clarifyHoldsBox`).
        var heldAtPress = false, heldAfter = false
    }

    /// A store whose reading holds one open item of the manager's, with this id: each test has its own, so that no
    /// wait of the app for an earlier test's card is this one's.
    @MainActor private static func store(item id: Int) throws -> FleetStore {
        ViewHost.store(try ViewHost.reading(
            needs: [["id": id, "title": "Choose the day of the move", "why": "", "todo": "Choose one",
                     "raised": Int(Date().timeIntervalSince1970) - 300, "by": "manager",
                     "options": ["Friday", "Monday"], "clarify": true, "answered": NSNull()]],
            features: [NeedTalk.feature, NeedClarify.feature]))
    }

    /// The press of the card's Needs clarification, then these words and Return, at once, on the page that the store
    /// shows. It waits until the field that has the keys holds the words and the chat's box holds none, for 20 s at most:
    /// the box's own field editor holds them too while the keys go there.
    @MainActor private static func pressAndType(_ words: String, on store: FleetStore) throws -> Seen {
        let window = ViewHost.window(store)
        defer { ViewHost.close(window) }
        guard let link = try ViewHost.middle(of: String(l10n: "Needs clarification"), in: window) else {
            throw ViewHost.Missing(description: "the card's Needs clarification is not drawn")
        }
        ViewHost.atOnce(ViewHost.click(link, in: window) + ViewHost.keys(words + "\r", in: window))
        let heldAtPress = store.clarifyHoldsBox(chat: "manager")
        ViewHost.turn(20) { ViewHost.fieldWords(in: window) == words && store.composerText(for: "manager").isEmpty }
        return Seen(field: ViewHost.fieldWords(in: window), box: store.composerText(for: "manager"),
                    heldAtPress: heldAtPress, heldAfter: store.clarifyHoldsBox(chat: "manager"))
    }

    /// In the manager's chat, where his card stands: a press of its Needs clarification, then "hello" and Return.
    @Test func wordsTypedRightAfterThePressInAChatGoIntoTheCardsField() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop {
            let store = try Self.store(item: 7)
            store.destination = .agent("manager")
            return try Self.pressAndType("hello", on: store)
        }
        #expect(seen.field == "hello", "his words, in the card's field")
        #expect(seen.box.isEmpty, "nothing of them in the chat's box")
        // the window that comes back or a correction that ends gives the box no keyboard while the field is not drawn
        #expect(seen.heldAtPress, "the field that the owner has just opened does not hold the chat's box back")
        #expect(!seen.heldAfter, "the field still holds the chat's box back after its first cursor")
        #expect(screen.stayedHis)
    }

    /// **A field left open that lost the cursor leaves the owner's keys to the chat's box when the window comes back**
    /// (the owner's rule of 16 November 2026: after ⌘Tab the box takes the keyboard). The owner opened the field, it
    /// had the cursor, then the owner clicked elsewhere, left the app and came back. The bug (a reader of T17): the box
    /// stayed back for any open field of the chat, so the owner's words went to the card, maybe out of view, and its
    /// Return sent them to the manager as a clarification.
    @Test func aFieldLeftOpenWithNoCursorLeavesTheKeysToTheBoxWhenTheWindowComesBack() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> Seen in
            let store = try Self.store(item: 9)
            store.destination = .agent("manager")
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            guard let link = try ViewHost.middle(of: String(l10n: "Needs clarification"), in: window) else {
                throw ViewHost.Missing(description: "the card's Needs clarification is not drawn")
            }
            ViewHost.atOnce(ViewHost.click(link, in: window))
            guard ViewHost.turn(20, until: { store.clarifying?.need == 9 && store.clarifyAwaitsCursor == nil }) else {
                throw ViewHost.Missing(description: "the field had no cursor, or held the box back after its cursor")
            }
            window.makeFirstResponder(nil)                  // a click elsewhere: no field has the cursor
            // ⌘Tab back, and again while the box has no cursor: the window's rule reads the Mac's real mouse buttons,
            // which a person at this Mac can hold at that moment. With the bug, the box takes it at no try.
            for _ in 0..<10 where ViewHost.fieldWords(in: window) == nil {
                NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
                ViewHost.turn(1) { ViewHost.fieldWords(in: window) != nil }
            }
            ViewHost.atOnce(ViewHost.keys("hello", in: window))
            ViewHost.turn(5) { store.composerText(for: "manager") == "hello" }
            return Seen(field: store.clarifying?.words, box: store.composerText(for: "manager"))
        }
        #expect(seen.box == "hello", "the owner's words, in the chat's box")
        #expect(seen.field?.isEmpty == true, "the card's field stays open, with none of the owner's words")
        #expect(screen.stayedHis)
    }

    /// **A card that goes right after the press of Needs clarification takes the chat's route to the field with it**:
    /// the owner presses Needs clarification and then opens another page, with no turn of the app between them, as on
    /// a busy Mac. The bug: the route and the hold-back stayed; back in the chat, the box took no keyboard after ⌘Tab,
    /// and each key typed with no cursor waited 2 s for a field that was not there, then ended. The test fails only
    /// when neither the field's nor the card's `.onDisappear` ends the route: here the field's comes too, also when no
    /// field had the cursor before the press. The card's is a guard for an order that no test here makes: a card that
    /// goes before its field came into the view.
    @Test func aCardThatGoesRightAfterThePressLeavesNoRouteToIt() async throws {
        let (left, screen) = try await ViewHost.onMainLoop { () -> Bool in
            let store = try Self.store(item: 10)
            store.destination = .agent("manager")
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            guard let link = try ViewHost.middle(of: String(l10n: "Needs clarification"), in: window) else {
                throw ViewHost.Missing(description: "the card's Needs clarification is not drawn")
            }
            ViewHost.atOnce(ViewHost.click(link, in: window))
            guard store.clarifyHoldsBox(chat: "manager") else {
                throw ViewHost.Missing(description: "the press opened no field for the chat's keys")
            }
            store.destination = .needs                      // another page, with no turn after the press
            return ViewHost.turn(5) { store.clarifying == nil && !store.clarifyHoldsBox(chat: "manager") }
        }
        #expect(left, "the chat's keys and its box still wait for the field of a card that went")
        #expect(screen.stayedHis)
    }

    /// **Both places where the chat's box takes the keyboard by itself ask the clarify rule first**: when the window
    /// comes back, and when a correction of the chat ends. The bug: one place reads only the wait of typed keys
    /// (`ComposerCaret.waits`), as a sketch of this rule did when a correction ends. A correction that the hub confirms
    /// after the owner opens a Needs clarification field, and before the field is drawn, then gives the box the
    /// keyboard: the owner's next words go to the box, and its Return sends them as a chat message. No view test can
    /// time a confirmation before a draw, so this reads the two places in the source.
    @Test func bothPlacesWhereTheBoxTakesTheKeyboardAskTheClarifyRule() throws {
        let text = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Founderizer/FleetView.swift"), encoding: .utf8)
        for place in [".windowCame) {", ".correctionEnded) {"] {
            let start = try #require(text.range(of: place), "FleetView has no wait \(place)")
            let end = try #require(text.range(of: "focusChat =", range: start.upperBound..<text.endIndex))
            #expect(text[start.upperBound..<end.lowerBound].contains("!boxLeavesKeys("),
                    "the wait \(place) gives the box the keyboard with no clarify rule")
        }
        let rule = try #require(text.range(of: "private func boxLeavesKeys("))
        let ruleEnd = try #require(text.range(of: "\n    }\n", range: rule.upperBound..<text.endIndex))
        #expect(text[rule.upperBound..<ruleEnd.lowerBound].contains("store.clarifyHoldsBox(chat:"),
                "the box's hold-back does not read the clarify rule")
    }

    /// On Needs you, with the card at hand: a press of its Needs clarification, then "ok 2" and Return. The step's own
    /// keys mark an option with its digit and send it with Return.
    @Test func wordsTypedRightAfterThePressOnAStepGoIntoTheCardsField() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop {
            let store = try Self.store(item: 8)
            store.destination = .needs
            store.selectedNeed = 8
            return try Self.pressAndType("ok 2", on: store)
        }
        #expect(seen.field == "ok 2", "his words, in the card's field, and none of them the step's keys")
        #expect(screen.stayedHis)
    }
}
