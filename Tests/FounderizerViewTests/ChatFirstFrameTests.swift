import AppKit
import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **A chat's first frame lays out its newest rows, and all of its rows come right after** (`ManagerView.growing`; Hub
/// core's launch measure of 27 November 2026: the chat laid out its 60 entries in its first frame, and the first key
/// came about 420 ms later than with 15). He sees the chat at its end in its first frame, and a moment later it holds
/// all of its 60 entries, still at its end: a step that never came would leave him 15 messages and "Earlier messages".
@Suite(.serialized, .timeLimit(.minutes(10))) struct ChatFirstFrameTests {
    static let now = Double(Int(Date().timeIntervalSince1970))

    /// Words that take several lines in the chat, so that its newest 15 messages stand higher than the window and the
    /// rows that come after the first frame come over what shows.
    static let long = String(repeating: "Check the shop's orders of the week and the invoices that came with them. ", count: 5)

    /// A reading of the manager's chat with `count` messages of his, a minute apart, the newest a minute ago.
    static func reading(count: Int, long: Bool = true) throws -> Data {
        let agents: [[String: Any]] = [["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true]]
        let messages: [[String: Any]] = (1...count).map { n in
            ["request_id": "m\(n)", "recipient": "manager", "kind": "message", "text": "Message \(n) of the test chat." + (long ? " " + Self.long : ""),
             "event_id": n, "created": now - Double(count - n + 1) * 60, "client": "test", "asked": NSNull(),
             "need_id": NSNull(), "replaces_request_id": NSNull()]
        }
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": "first-frame-\(UUID().uuidString)", "time": now, "agents": agents, "tasks": [],
            "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": messages, "reports": []]
            as [String: Any])
    }

    /// The chat's scroll: the scroll view of the window with the tallest rows.
    @MainActor static func chatScroll(in view: NSView) -> NSScrollView? {
        var best: NSScrollView?
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView, let rows = scroll.documentView,
               rows.frame.height > (best?.documentView?.frame.height ?? 0) { best = scroll }
            for sub in view.subviews { walk(sub) }
        }
        walk(view)
        return best
    }

    /// Whether the scroll stands at the end of its rows.
    @MainActor static func atEnd(_ scroll: NSScrollView?) -> Bool {
        guard let scroll, let rows = scroll.documentView, rows.frame.height > scroll.contentView.bounds.height else { return false }
        let bounds = scroll.contentView.bounds
        return rows.isFlipped ? abs(bounds.maxY - rows.frame.height) < 2 : abs(bounds.minY) < 2
    }

    struct Seen: Sendable, Equatable {
        var firstDraw = 0, lastDraw = 0, atEndAfterAll = false
        /// The first draw's rows already stood higher than the window (the test's own premise).
        var overflowedAtFirst = false
    }

    @MainActor static func open(long: Bool, height: CGFloat) throws -> Seen {
        // the chat's entries come with a read of a hub, as the app's do
        let reading = try Self.reading(count: 80, long: long)
        let hub = try LoopbackHub(state: reading)
        defer { hub.stop() }
        _ = ViewHost.store(try HubState.decode(reading))         // the test's own defaults and folder
        AppDefaults.store.set(hub.address, forKey: "hubAddress")
        let store = FleetStore()
        Task { await store.refresh() }
        guard ViewHost.turn(10, until: { store.chatTimeline.count(for: "manager") == 80 }) else {
            throw ViewHost.Missing(description: "the loopback hub's reading did not reach the chat")
        }
        store.destination = .agent("manager")
        let window = ViewHost.window(store, size: NSSize(width: 1180, height: height))
        defer { ViewHost.close(window) }
        var seen = Seen()
        if let scroll = window.contentView.flatMap(Self.chatScroll), let rows = scroll.documentView {
            seen.overflowedAtFirst = rows.frame.height > scroll.contentView.bounds.height
        }
        ViewHost.turn(5) { store.chatDraws["manager"]?.last == 60 }
        ViewHost.turn(0.3)
        seen.firstDraw = store.chatDraws["manager"]?.first ?? 0
        seen.lastDraw = store.chatDraws["manager"]?.last ?? 0
        seen.atEndAfterAll = Self.atEnd(window.contentView.flatMap(Self.chatScroll))
        return seen
    }

    @Test func theFirstFrameHoldsTheNewestRowsAndAllComeRightAfterAtTheEnd() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { try Self.open(long: true, height: 900) }
        #expect(seen == Seen(firstDraw: ManagerView.firstRows, lastDraw: 60, atEndAfterAll: true, overflowedAtFirst: true))
        #expect(screen.stayedHis)
    }

    /// **Newest rows that do not fill the room take all the rows at once**: one-line messages in a tall window. The 15 would
    /// stand at the top of the chat's room and move down as the rest came; all 60 come at once, and the chat stands at
    /// its end, as it keeps its bottom while they come (a chat that let it go stood at its oldest rows).
    @Test func newestRowsThatDoNotFillTheRoomTakeAllAtOnce() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { try Self.open(long: false, height: 1600) }
        #expect(seen.lastDraw == 60 && seen.atEndAfterAll, "\(seen)")
        #expect(screen.stayedHis)
    }
}
