import AppKit
import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **A key draws the chat's composer alone** (`ComposerScope`; the owner, 26 November 2026, of typing and switching
/// chats while the fleet's readings come in): his words go into the box and its draft at each key, and the window's
/// body, with the sidebar's rows, the chat's panel and the page, does not run again for them. When it did, each key
/// worked out every agent's row and the panel's cards, and a key that came with a reading waited behind both.
@Suite(.serialized, .timeLimit(.minutes(10))) struct ComposerDrawsAloneTests {
    struct Seen: Sendable, Equatable {
        var draft = "", field: String?, windowDrawsForKeys = -1
    }

    @Test func hisKeysGoIntoTheBoxAndDrawNoWindow() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> Seen in
            let store = ViewHost.store(try OncePerReadingWorkTests.reading(db: "composer-\(UUID().uuidString)"))
            store.destination = .agent("manager")
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            // the chat that opens gives its box the keyboard
            guard ViewHost.turn(10, until: { ViewHost.fieldWords(in: window) != nil }) else {
                throw ViewHost.Missing(description: "the chat's box did not take the keyboard")
            }
            ViewHost.turn(0.5)
            let before = store.windowDraws
            for event in ViewHost.keys("hello", in: window) {
                NSApp.sendEvent(event)
                ViewHost.turn(0.05)
            }
            ViewHost.turn(2) { store.draft(for: "manager") == "hello" }
            ViewHost.turn(0.3)
            return Seen(draft: store.draft(for: "manager"), field: ViewHost.fieldWords(in: window),
                        windowDrawsForKeys: store.windowDraws - before)
        }
        #expect(seen == Seen(draft: "hello", field: "hello", windowDrawsForKeys: 0))
        #expect(screen.stayedHis)
    }

    struct Drafts: Sendable, Equatable {
        var manager = "", dev = ""
        /// After a turn, his next key goes into Dev's draft, and the box shows Dev's words.
        var nextInDev = false
    }

    /// **A key that comes before the other chat draws mixes no chats: no chat's words go into another's draft**:
    /// he presses another agent's row and types at once, and a busy Mac gives the app the press and the key with no draw
    /// between them. The box still held the first chat's words; read at the key, its chat was the second one, and the
    /// first chat's words went into the second chat's draft (the switch probe of item 7 saw it in 7 of 36 switches).
    @Test func aKeyRightAfterAnotherChatOpensMixesNoChats() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> Drafts in
            let reading = try OncePerReadingWorkTests.reading(db: "two-chats-\(UUID().uuidString)", features: ["direct_chat"])
            let store = ViewHost.store(reading)
            store.setDraft("words of the manager ", for: "manager")
            store.setDraft("words of dev ", for: "dev")
            store.destination = .agent("manager")
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            guard ViewHost.turn(10, until: { ViewHost.fieldWords(in: window) == "words of the manager " }) else {
                throw ViewHost.Missing(description: "the manager's box did not take the keyboard with its words")
            }
            guard let row = try ViewHost.middle(of: "Dev", in: window) else {
                throw ViewHost.Missing(description: "the sidebar has no row of Dev")
            }
            // the press on Dev's row and a key, with no turn of the app between them
            ViewHost.atOnce(ViewHost.click(row, in: window) + ViewHost.keys("k", in: window))
            ViewHost.turn(2) { store.destination == .agent("dev") }
            ViewHost.turn(0.5)
            var seen = Drafts(manager: store.draft(for: "manager"), dev: store.draft(for: "dev"))
            // the box drew Dev's chat: his next key goes there, and the box shows Dev's words
            let dev = store.draft(for: "dev")
            ViewHost.atOnce(ViewHost.keys("h", in: window))
            ViewHost.turn(2) { store.draft(for: "dev") == dev + "h" }
            seen.nextInDev = store.draft(for: "dev") == dev + "h" && ViewHost.fieldWords(in: window) == dev + "h"
            return seen
        }
        // the key goes into one chat, or into none when it came before the box drew either (with no turn between
        // the press and the key), and only the key: never one chat's words into the other chat's draft
        let unmixed = [Drafts(manager: "words of the manager k", dev: "words of dev ", nextInDev: true),
                       Drafts(manager: "words of the manager ", dev: "words of dev k", nextInDev: true),
                       Drafts(manager: "words of the manager ", dev: "words of dev ", nextInDev: true)]
        #expect(unmixed.contains(seen), "no chat's words in the other chat's draft: \(seen)")
        #expect(screen.stayedHis)
    }

    private static let keyText = "sk_test_" + "EXAMPLEexample0123456789"

    /// **A send checks the words that it sends** (`drawsOpenChat`): he presses Dev's row and Return with no draw between
    /// them. The box still held the manager's words, which the paste-a-key guard checked, and the store sent Dev's
    /// draft, a key in it, with no question. Nothing goes now; a Return after the draw is the guard's as before.
    @Test func aReturnRightAfterAnotherChatOpensSendsNothingUnchecked() async throws {
        let (sent, screen) = try await ViewHost.onMainLoop(limit: 90) { () -> Int in
            let reading = try OncePerReadingWorkTests.readingData(
                db: "two-chats-send-\(UUID().uuidString)", replied: true,
                features: ["direct_chat", SecretEntryView.feature, "secret_grants"])
            let hub = try LoopbackHub(state: reading)
            defer { hub.stop() }
            _ = ViewHost.store(try HubState.decode(reading))         // the test's own defaults and folder
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            AppDefaults.store.set("example-installation", forKey: "installationID")
            let store = FleetStore()
            Task { await store.refresh() }
            guard ViewHost.turn(20, until: { store.canWrite && store.state != nil }) else {
                throw ViewHost.Missing(description: "the loopback hub's reading did not reach the store")
            }
            defer { store.secretForm = nil; store.heldKey = nil }
            store.setDraft("Plan the week", for: "manager")
            store.setDraft("Use the staging account. Key: " + Self.keyText, for: "dev")
            store.destination = .agent("manager")
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            guard ViewHost.turn(10, until: { ViewHost.fieldWords(in: window) == "Plan the week" }) else {
                throw ViewHost.Missing(description: "the manager's box did not take the keyboard with its words")
            }
            guard let row = try ViewHost.middle(of: "Dev", in: window) else {
                throw ViewHost.Missing(description: "the sidebar has no row of Dev")
            }
            ViewHost.atOnce(ViewHost.click(row, in: window) + ViewHost.keys("\r", in: window))
            ViewHost.turn(2) { store.destination == .agent("dev") }
            ViewHost.turn(1)
            return hub.requests.filter { $0.method == "POST" && $0.path == "/ui/messages" }.count
        }
        #expect(sent == 0, "a message went before the box drew the chat that it sends from")
        #expect(screen.stayedHis)
    }
}
