import AppKit
@testable import FleetCore
import Foundation
import os
import SwiftUI
import Testing
@testable import Founderizer

/// **A page or a chat that he opens draws the window once and stands whole in that frame, and a long chat that he reads
/// opens at its newest rows** (`BoxFocus`, `ReadChat.rows`, `AgentStatusPanel`, `ReadingPrep.chats`). The window's body
/// draws the sidebar's rows and the chat's panel: with the fade of a page that came as the window's own state, and the
/// box's keyboard too, each page that he opened ran it three times and each chat five, and a key that came meanwhile
/// waited behind all of them.
@Suite(.serialized, .timeLimit(.minutes(10))) struct ChatShellPerfTests {
    @Test func aPageOrAChatThatOpensDrawsTheWindowOnce() async throws {
        let (draws, screen) = try await ViewHost.onMainLoop { () -> [Int] in
            let reading = try OncePerReadingWorkTests.reading(db: "switch-\(UUID().uuidString)", features: ["direct_chat"])
            let store = ViewHost.store(reading)
            store.destination = .agent("manager")
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            guard ViewHost.turn(10, until: { ViewHost.fieldWords(in: window) != nil }) else {
                throw ViewHost.Missing(description: "the chat's box did not take the keyboard")
            }
            @MainActor func open(_ places: [Destination]) -> [Int] {
                places.map { place in
                    let before = store.windowDraws
                    store.destination = place
                    ViewHost.turn(0.5)
                    return store.windowDraws - before
                }
            }
            // the first visit of a place reads and marks what it shows once: the second visits are the measure
            _ = open([.agent("dev"), .agent("manager")])
            let chats = open([.agent("dev"), .agent("manager")])
            _ = open([.activity, .agents])
            return chats + open([.activity, .agents])
        }
        #expect(draws == [1, 1, 1, 1], "the window's body for two chats and two pages: \(draws)")
        #expect(screen.stayedHis)
    }

    struct Opened: Sendable, Equatable {
        var first = 0, last = 0, atEnd = false
    }

    /// **A conversation that he reads opens with its newest rows laid out, and holds all of them right after, at its
    /// end**: a step that never came would leave him its newest 15 messages and no way to the older ones.
    @Test func aLongConversationOpensAtItsNewestRowsAndThenHoldsThemAll() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> Opened in
            let store = ViewHost.store(try OncePerReadingWorkTests.reading(db: "read-chat-\(UUID().uuidString)"))
            let now = Date().timeIntervalSince1970
            let entries: [ReadChatEntry] = (1...40).map { n in
                let ours = n % 2 == 0
                let speaker: ReadChatSpeaker = .agent(ours ? "manager" : "dev")
                let body = "Message \(n) of the test conversation. " + ChatFirstFrameTests.long
                return .message(ReadChatMessage(id: "m\(n)", ours: ours, who: speaker, text: body, markdown: false,
                                                created: now - Double(40 - n) * 60))
            }
            let size = NSSize(width: 900, height: 700)
            let host = NSHostingView(rootView: ReadChat(entries: entries, store: store).frame(width: size.width, height: size.height))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: size)
            defer { ViewHost.close(window) }
            ViewHost.turn(5) { store.chatDraws[ReadChat.drawKey]?.last == 40 }
            ViewHost.turn(0.3)
            let draws = store.chatDraws[ReadChat.drawKey]
            return Opened(first: draws?.first ?? 0, last: draws?.last ?? 0,
                          atEnd: ChatFirstFrameTests.atEnd(window.contentView.flatMap(ChatFirstFrameTests.chatScroll)))
        }
        #expect(seen == Opened(first: ReadChat.firstRows, last: 40, atEnd: true))
        #expect(screen.stayedHis)
    }

    /// The panel beside a chat: the scroll view of the window's right half that stands furthest right.
    @MainActor static func panel(in window: NSWindow) -> NSScrollView? {
        guard let root = window.contentView else { return nil }
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView, root.convert(scroll.bounds, from: scroll).minX > root.bounds.midX {
                found.append(scroll)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found.max { root.convert($0.bounds, from: $0).minX < root.convert($1.bounds, from: $1).minX }
    }

    /// How light the window stands in `rect` of its view, as the mean of its pixels in sRGB: the panel's rail is 0.125,
    /// with its cards and words over it, and the window's canvas 0.098 where nothing stands.
    @MainActor static func lightness(of rect: NSRect, in window: NSWindow) -> Double {
        guard let root = window.contentView, let picture = root.bitmapImageRepForCachingDisplay(in: rect) else { return 0 }
        root.cacheDisplay(in: rect, to: picture)
        var sum = 0.0, count = 0
        for y in stride(from: 0, to: picture.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: picture.pixelsWide, by: 4) {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                sum += Double(color.redComponent + color.greenComponent + color.blueComponent) / 3
                count += 1
            }
        }
        return count == 0 ? 0 : sum / Double(count)
    }

    /// **Another agent's chat stands whole in the frame he opens it, beside the same panel** (the owner's decision A1 of
    /// 6 December 2026: "instant cut everywhere"). The bugs that this catches: a fade of the page from clear, where the
    /// panel stood as the bare window in its first frame; a panel made again for each agent (`.id` of the agent), with
    /// its scroll view and every card in it.
    @Test func anotherChatStandsWholeInItsFirstFrameBesideTheSamePanel() async throws {
        struct Seen: Sendable, Equatable { var samePanel = false, wholeAtOnce = false }
        let (seen, screen) = try await ViewHost.onMainLoop { () -> Seen in
            let reading = try OncePerReadingWorkTests.reading(db: "instant-\(UUID().uuidString)", features: ["direct_chat"])
            let store = ViewHost.store(reading)
            store.destination = .agent("manager")
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            guard ViewHost.turn(10, until: { ViewHost.fieldWords(in: window) != nil }), let before = Self.panel(in: window),
                  let root = window.contentView else { throw ViewHost.Missing(description: "the chat or its panel did not show") }
            ViewHost.turn(0.3)
            let rect = root.convert(before.bounds, from: before)
            let draws = store.windowDraws, end = Date().addingTimeInterval(5)
            store.destination = .agent("dev")
            // the update that draws the other chat, and no turn after it: its first frame
            while store.windowDraws == draws, Date() < end { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
            let first = Self.lightness(of: rect, in: window)
            ViewHost.turn(0.5)
            return Seen(samePanel: Self.panel(in: window) === before, wholeAtOnce: first > 0.112)
        }
        #expect(seen == Seen(samePanel: true, wholeAtOnce: true), "\(seen)")
        #expect(screen.stayedHis)
    }

    /// The manager and dev, with chats whose words hold `words`: his note to the manager, his two to dev, the second
    /// with a tag of the manager, and dev's two replies. `mask` is the logins' mark of the snapshot; `hidden` gives the
    /// same rows, ids and times with their words as new logins mask them.
    static func chats(db: String, words: String, seq: Int, mask: String, hidden: Bool = false) throws -> Data {
        let now = OncePerReadingWorkTests.now
        let agents: [[String: Any]] = ["manager", "dev"].map {
            ["name": $0, "role": $0 == "manager" ? "manager" : "worker", "runtime": "claude", "can": [], "placed": true]
        }
        func said(_ n: Int) -> String { hidden ? "[hidden \(n) of \(words)]" : "Note \(n) of **\(words)**, with `a step`." }
        let messages: [[String: Any]] = [(1, "manager"), (2, "dev"), (3, "dev")].map { n, to in
            var row: [String: Any] = ["request_id": "m\(n)", "recipient": to, "kind": "message", "event_id": n,
                                      "text": (n == 2 ? "@manager " : "") + said(n), "created": now - 100 + Double(n),
                                      "client": "test", "asked": NSNull(), "need_id": NSNull(), "replaces_request_id": NSNull()]
            if n == 2 { row["mentions"] = [["agent": "manager", "start": 0, "length": 8]] }
            return row
        }
        let reports: [[String: Any]] = [4, 5].map { n in
            ["id": n, "agent": "dev", "text": said(n), "about": "", "created": now - 90 + Double(n), "in_reply_to": "m3",
             "pushed": false, "turn": NSNull()]
        }
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": db, "seq": seq, "mask": mask, "time": now, "agents": agents, "tasks": [], "holds": [],
            "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": messages, "reports": reports,
            "ui_features": ["direct_chat"]] as [String: Any])
    }

    /// The words of each entry.
    static func words(_ entries: [ChatEntry]) -> [String] {
        entries.map { entry -> String in
            switch entry { case .message(let message): message.text; case .report(let report): report.text }
        }
    }

    /// **A reading reads every chat ahead, away from the main thread, and the chat that he opens next reads nothing**
    /// (`ReadingPrep.chats`, `MessageText.prewarm`, `ReadingPrep.workCards`): no page, no count, no Markdown of its first
    /// rows and no card Work on the main thread. **And nothing read ahead outlives a snapshot that masks it, or goes to
    /// another fleet.** The bugs that this catches: a reading that makes the timeline again with nothing in it (each chat
    /// read and decoded at its open); a text read ahead under another key than its draw's (his tags, his words as
    /// written); a panel that makes its card Work at the open; decoded rows carried by their chat's length or ids into a
    /// timeline whose words were edited under the same mark, or that new logins masked, or into a read of another fleet;
    /// a resync under the same mark that empties the cache of blocks; the blocks of the words before the mask, read
    /// ahead or drawn under a timeline that reads at its draws, still in memory after it (`FleetStore.settleWords`); the
    /// masked words' blocks read ahead and then taken by the clear, so their chat reads them at its draw.
    @Test func everyChatIsReadAheadAndNothingOfItOutlivesAMaskOrItsFleet() async throws {
        struct Seen: Sendable, Equatable {
            var readsAtOpen = -1, textsAtOpen = -1, cardsAtOpen = -1, edited = false, keptAtResync = false, masked = false
            var unmaskedInMemory = true, maskedReadsAtDraw = -1, carriedToAnotherFleet = true
        }
        let (seen, screen) = try await ViewHost.onMainLoop { () -> Seen in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chats-ahead-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let db = "ahead-\(UUID().uuidString)", words = "ahead-\(UUID().uuidString.prefix(8))"
            let data = try Self.chats(db: db, words: words, seq: 1, mask: "one")
            let store = ViewHost.store(try HubState.decode(data))
            defer { store.forgetOlder() }
            store.cursorCache = CursorCache(folder: folder, view: .desktop)
            let cache = try store.cache(at: store.hub)
            try cache.applySnapshot(data)
            // a read's work away from the main thread, as `readState` asks for it and takes it: the timeline, the state,
            // then the cache of blocks
            @MainActor func read(_ data: Data, carrying previous: ChatTimeline?) throws {
                let window = try HubState.decode(data), chats = ReadingPrep.Chats(previous: previous)
                let made = OSAllocatedUnfairLock<ReadingPrep??>(initialState: nil)
                Task.detached {
                    let prep = ReadingPrep.make(window: window, model: cache, previous: nil, changed: nil, chats: chats)
                    made.withLock { $0 = .some(prep) }
                }
                guard ViewHost.turn(10, until: { made.withLock { $0 } != nil }), let prep = made.withLock({ $0 }) ?? nil else {
                    throw ViewHost.Missing(description: "the read's work did not end, or made nothing")
                }
                store.updateTimeline(window, window: window, warmed: prep.chats?.timeline)
                store.pendingPrep = prep
                store.state = prep.fresh
                store.settleWords(db: window.db, whole: true, ahead: prep.chats)
            }
            try read(data, carrying: nil)
            store.destination = .agent("manager")
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            ViewHost.turn(10) { store.chatDraws["manager"] != nil }
            ViewHost.turn(0.3)
            var seen = Seen()
            let reads = cache.chatReads, cards = store.workedOut.workCards
            _ = MessageText.readsWatched(words)
            store.destination = .agent("dev")
            guard ViewHost.turn(10, until: { store.chatDraws["dev"]?.last == 4 }) else {
                throw ViewHost.Missing(description: "dev's chat did not draw its four entries")
            }
            ViewHost.turn(0.3)
            seen.readsAtOpen = cache.chatReads - reads
            seen.textsAtOpen = MessageText.readsWatched(nil)
            seen.cardsAtOpen = store.workedOut.workCards - cards
            // his words edited under the same mark, ids and count, in a whole window with the timeline before offered as
            // `readState` offers it: dev's chat is the new words, and the blocks of the words before stay in memory
            let edited = try Self.chats(db: db, words: "\(words)-e", seq: 2, mask: "one"), shown = try HubState.decode(edited)
            try cache.applySnapshot(edited)
            try read(edited, carrying: store.timelineCarries(shown, cache: cache))
            seen.edited = Self.words(store.chatTimeline.entries(for: "dev")).last == "Note 5 of **\(words)-e**, with `a step`."
            _ = MessageText.readsWatched("of **\(words)**")
            _ = MessageText(text: "Note 4 of **\(words)**, with `a step`.", chat: true).blocks
            seen.keptAtResync = MessageText.readsWatched(nil) == 0
            // a timeline that reads each chat at its draw, under which dev's newest reply was drawn
            store.updateTimeline(shown, window: shown)
            _ = MessageText(text: "Note 5 of **\(words)-e**, with `a step`.", chat: true).blocks
            // new logins mask his words: a snapshot under another mark, of the same rows, ids and times, with that
            // timeline offered to the next one
            let hidden = try Self.chats(db: db, words: words, seq: 3, mask: "two", hidden: true)
            try cache.applySnapshot(hidden)
            try read(hidden, carrying: store.timelineCarries(HubState.decode(hidden), cache: cache))
            // dev's replies of both marks before: read from their Markdown again, so no longer in memory; his masked one,
            // read ahead: from memory
            _ = MessageText.readsWatched("of **\(words)")
            _ = MessageText(text: "Note 4 of **\(words)**, with `a step`.", chat: true).blocks
            _ = MessageText(text: "Note 5 of **\(words)-e**, with `a step`.", chat: true).blocks
            seen.unmaskedInMemory = MessageText.readsWatched("[hidden 5 of \(words)]") != 2
            _ = MessageText(text: "[hidden 5 of \(words)]", chat: true).blocks
            seen.maskedReadsAtDraw = MessageText.readsWatched(nil)
            seen.masked = Self.words(store.chatTimeline.entries(for: "dev"))
                == [2, 3, 4, 5].map { ($0 == 2 ? "@manager " : "") + "[hidden \($0) of \(words)]" }
            let other = try HubState.decode(Self.chats(db: "other-\(UUID().uuidString)", words: words, seq: 2, mask: "two"))
            seen.carriedToAnotherFleet = store.timelineCarries(other, cache: cache) != nil
            return seen
        }
        #expect(seen == Seen(readsAtOpen: 0, textsAtOpen: 0, cardsAtOpen: 0, edited: true, keptAtResync: true, masked: true,
                             unmaskedInMemory: false, maskedReadsAtDraw: 0, carriedToAnotherFleet: false), "\(seen)")
        #expect(screen.stayedHis)
    }
}
