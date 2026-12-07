import AppKit
import FleetCore
import SwiftUI
import Testing
@testable import Founderizer

/// **A person's page while the hub has not answered its save before** (`PersonPage`), on a stand-in hub that holds the
/// answer of Messages a day. The bugs that these catch: the words that the owner types in one field go away when the
/// save of another field lands; the new name is lost with no word, because its save read the field at its turn, after
/// the answer before it put the hub's old name back; Blocked waits for the other save, so the person can write
/// meanwhile; and a save that waited while the hub said nothing is dropped with no word. Example names only.
@Suite(.serialized, .timeLimit(.minutes(10))) struct PersonPageSavesTests {
    /// The one person of the stand-in hub, as its writes leave them.
    private final class Person: @unchecked Sendable {
        private let lock = NSLock()
        private var fields: [String: Any] = [
            "id": 1, "name": "Mia Example", "role": "customer", "note": "", "daily_set": NSNull(), "blocked": NSNull(),
            "agents": [[String: Any]](), "handles": [[String: Any]](), "conversations": [[String: Any]]()]

        /// One write of the app's: the hub keeps it and answers with its receipt.
        func take(_ sent: [String: Any], client: String) -> Data {
            lock.withLock {
                if let name = sent["name"] { fields["name"] = name }
                if let daily = sent["daily"] { fields["daily_set"] = daily }
                if let blocked = sent["blocked"] as? Bool { fields["blocked"] = blocked ? 1000.0 : NSNull() }
            }
            let receipt: [String: Any] = ["ok": true, "request_id": sent["request_id"] ?? "", "client": client]
            return (try? JSONSerialization.data(withJSONObject: receipt)) ?? Data()
        }

        func people(_ db: String) -> Data {
            let roles: [[String: Any]] = [["name": "customer", "prompt": "An outsider.", "tools": false, "daily": 30]]
            let all: [String: Any] = ["db": db, "owner": ["handles": [Any]()], "roles": roles,
                                      "people": [lock.withLock { fields }]]
            return (try? JSONSerialization.data(withJSONObject: all)) ?? Data()
        }
    }

    private static func fields(_ request: LoopbackHub.Request) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(request.body.utf8)) as? [String: Any]) ?? [:]
    }

    /// What the app wrote of this field of the person, in order.
    private static func written(_ field: String, _ hub: LoopbackHub) -> [String] {
        hub.requests.filter { $0.method == "POST" && $0.path == "/ui/people" }
            .compactMap { fields($0)[field].map { "\($0)" } }
    }

    /// The page's text field that holds these words.
    @MainActor private static func field(_ words: String, in window: NSWindow) -> NSTextField? {
        var views: [NSView] = [window.contentView].compactMap { $0 }
        while !views.isEmpty {
            let view = views.removeFirst()
            if let field = view as? NSTextField, field.isEditable, field.stringValue == words { return field }
            views += view.subviews
        }
        return nil
    }

    /// A click into the field, and typed words in place of its own; a click elsewhere comes later.
    @MainActor private static func type(_ words: String, into field: NSTextField, in window: NSWindow) {
        window.makeFirstResponder(field)
        ViewHost.turn(0.3)
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.selectAll(nil)
        editor.insertText(words, replacementRange: NSRange(location: NSNotFound, length: 0))
        ViewHost.turn(0.3)
    }

    /// The person's page, after the owner set Messages a day, whose answer the hub holds until `release`, and typed a
    /// new name and left its field.
    @MainActor private static func withWaitingName<Seen>(
        _ body: (LoopbackHub, FleetStore, NSWindow, NSTextField, DispatchSemaphore, Person) throws -> Seen) throws -> Seen {
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApp.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
        let state = try ViewHost.reading(needs: [], features: [People.feature])
        let db = state.db
        let json: [String: Any] = [
            "schema_version": 1, "db": db, "time": Int(Date().timeIntervalSince1970), "agents": [Any](),
            "tasks": [Any](),
            "holds": [Any](), "outcomes": [Any](), "notes": [Any](), "needs": [Any](), "permissions": [Any](),
            "messages": [Any](), "reports": [Any](), "ui_features": [People.feature]]
        let hub = try LoopbackHub(state: try JSONSerialization.data(withJSONObject: json))
        defer { hub.stop() }
        hub.answerApart()
        let release = DispatchSemaphore(value: 0), person = Person()
        defer { release.signal() }              // a test that stops halfway leaves no answer held
        _ = ViewHost.store(state)               // the test's own defaults and folder
        AppDefaults.store.set(hub.address, forKey: "hubAddress")
        let store = FleetStore(), client = store.installation
        hub.answer("GET", "/ui/people") { _ in (200, person.people(db)) }
        hub.answer("POST", "/ui/people") { request in
            let sent = Self.fields(request)
            if sent["daily"] != nil { _ = release.wait(timeout: .now() + 40) }
            return (200, person.take(sent, client: client))
        }
        Task { await store.refresh() }
        guard ViewHost.turn(10, until: { store.canWrite }) else {
            throw ViewHost.Missing(description: "the stand-in hub's reading did not reach the store")
        }
        let size = NSSize(width: 900, height: 900)
        let host = NSHostingView(rootView: PeoplePage(store: store, route: .constant([.person(1)]))
            .frame(width: size.width, height: size.height))
        host.sizingOptions = []
        let window = ViewHost.window(showing: host, size: size)
        defer { ViewHost.close(window) }
        guard ViewHost.turn(15, until: { field("Mia Example", in: window) != nil && field("", in: window) != nil }),
              let name = field("Mia Example", in: window), let daily = field("", in: window) else {
            throw ViewHost.Missing(description: "the person's page did not show its fields")
        }
        CompanyRowsTests.fresh(store)           // the app writes only within 12 seconds of the hub's last answer
        type("5", into: daily, in: window)
        type("Maria Example", into: name, in: window)
        guard ViewHost.turn(10, until: { written("daily", hub) == ["5"] }) else {
            throw ViewHost.Missing(description: "Messages a day did not reach the hub")
        }
        window.makeFirstResponder(nil)
        ViewHost.turn(0.5)
        return try body(hub, store, window, name, release, person)
    }

    struct Seen: Sendable {
        var blockedAtOnce = false, nameWaited = false, names: [String] = [], waiting = "", typing = ""
    }

    @Test func aNameThatWaitsForTheSaveBeforeItIsSavedAsItWasLeftAndBlockedGoesAtOnce() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> Seen in
            try Self.withWaitingName { hub, store, window, name, release, person in
                var seen = Seen()
                seen.nameWaited = Self.written("name", hub).isEmpty
                _ = person.take(["name": "Mia Elsewhere"], client: "phone")      // the next reading has it
                CompanyRowsTests.fresh(store)
                if let toggle = CompanyRowsTests.element("person-blocked", in: window) {
                    _ = toggle.perform(NSSelectorFromString("accessibilityPerformPress"))
                }
                seen.blockedAtOnce = ViewHost.turn(10) { !Self.written("blocked", hub).isEmpty }
                ViewHost.turn(2)                                    // the reading after Blocked
                seen.waiting = name.stringValue
                Self.type("Mari", into: name, in: window)           // the next words, not finished
                release.signal()
                ViewHost.turn(10) { !Self.written("name", hub).isEmpty }
                ViewHost.turn(2)                                    // the readings after the saves
                seen.names = Self.written("name", hub)
                seen.typing = name.stringValue
                return seen
            }
        }
        #expect(seen.nameWaited, "the name did not wait for the save before it: the test reads nothing")
        #expect(seen.blockedAtOnce, "Blocked waited for another field's save")
        #expect(seen.waiting == "Maria Example", "a reading changed a field whose save waits")
        #expect(seen.names == ["Maria Example"], "the new name that was left in the field was not saved as it was")
        #expect(seen.typing == "Mari", "a reading after a save changed the field with the cursor")
        #expect(screen.stayedHis)
    }

    @Test func aNameThatWaitedWhileTheHubSaidNothingStillGoes() async throws {
        let (names, _) = try await ViewHost.onMainLoop(limit: 120) { () -> [String] in
            try Self.withWaitingName { hub, store, _, _, release, _ in
                store.lastSuccess = Date(timeIntervalSinceNow: -20)
                release.signal()
                ViewHost.turn(10) { !Self.written("name", hub).isEmpty }
                return Self.written("name", hub)
            }
        }
        #expect(names == ["Maria Example"], "a save that waited was dropped with no word")
    }
}
